//
//  MyProfileView.swift
//  wtm?
//
//  Rebuilt from the `myProfileViewController` storyboard scene: a heading, a
//  profile card, a status card and three "customize" tiles.
//
//  The heading and both cards are now one banner — your picture full width,
//  dissolving into the page, with your name, stars and status on it — and the
//  tiles sit underneath. The friend screen does the same thing with its own
//  header; the two share the gradients and nothing else, because what they
//  have to say about a person is different.
//
//  The scene positioned all 22 subviews with absolute frames on a 390x844
//  canvas and rounded the cards by poking `layer.cornerRadius` in
//  `viewDidLoad`. This lays the same design out with stacks so it survives
//  other screen sizes and larger text, and the settings gear has moved into a
//  real navigation-bar item.
//

import SwiftUI

// MARK: - Model

@Observable
@MainActor
final class MyProfileModel {
    var name = ""
    var joined = ""
    var status: Status = .available
    var substatus = ""
    var profileImage: UIImage?
    /// Trips to the tip jar, drawn as stars on the card.
    var tips = 0

    /// Set when saving a new name fails, so the view can show an alert.
    var saveError: String?

    init() {
        // Read on creation, not on `onAppear`.
        //
        // This model is built the first time the profile tab is selected,
        // and `onAppear` doesn't run until after that first frame is on
        // screen — so anything filled in there arrives as a *change* to the
        // view, which is a change the banner animates. That's why switching
        // to the tab started blue and dissolved into the picture even though
        // launch had already decoded it. Everything here reads from
        // UserDefaults and an in-memory cache, so there's nothing to wait
        // for and no reason for the first frame to be the empty one.
        reload()
    }

    /// Reads the values the rest of the app keeps in UserDefaults. Called on
    /// every appearance because the edit screens write there and pop back.
    func reload() {
        let defaults = UserDefaults.standard
        name = defaults.string(forKey: "name") ?? "johnny appleseed"
        joined = defaults.string(forKey: "joinedTime") ?? Date().month
        substatus = defaults.string(forKey: "substatus") ?? "ready to mingle"
        // Mirrored out of the user document on launch, and bumped locally the
        // moment a tip goes through, so the star doesn't wait for a sync.
        tips = ProfileSyncManager.localTipCount

        let raw = defaults.string(forKey: "status") ?? Status.available.rawValue
        // Anything unrecognised is treated as do-not-disturb, matching the old
        // `configureStatusUI` which fell through to the red "nosign" state.
        status = Status(rawValue: raw) ?? .doNotDisturb

        // Launch warms the store, so on every visit after the first this has
        // the picture in hand before the view draws — the banner opens on the
        // photo instead of on blue and dissolving into it.
        //
        // Re-read every time rather than only when there's nothing to show.
        // This view is the navigation stack's root, so the model outlives a
        // trip to the picture editor: skipping the read when a picture was
        // already loaded meant coming back from saving a new one left the
        // old one on screen. `store` updates this cache as part of saving,
        // so the new picture is here by the time we pop back.
        if let stored = ImageStoreManager.shared.cachedImage(forKey: "profileImage") {
            profileImage = stored
        }
    }

    /// Loads the cached avatar, off the main thread when it isn't already in
    /// memory.
    ///
    /// Only assigns on a hit: a miss means the store has nothing yet, not
    /// that the picture on screen is wrong.
    func loadProfileImage() async {
        guard let loaded = await ImageStoreManager.shared.loadImage(forKey: "profileImage") else { return }
        profileImage = loaded
    }

    /// Validates and saves a new display name. Throws a user-facing message.
    func save(name newName: String) async throws {
        let trimmed = newName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else { return }
        guard trimmed.count <= 16 else {
            throw ProfileError("name is too long", "read the directions, dude.\nwe aren't trying to write a shakespeare play here.")
        }
        guard !ProfanityManager.shared.checkForProfanity(in: trimmed) else {
            throw ProfileError("ok, potty mouth", "there are some less-than-ideal words used in your name. please make sure it is appropriate.")
        }
        guard let uid = SecureStorage.uid else {
            throw ProfileError("error updating name", "there was an error loading your profile details. please try again.")
        }

        do {
            try await DatabaseManager.shared.updateUserName(uid: uid, name: trimmed)
        } catch {
            Log.database.error("Failed to save name: \(error.localizedDescription, privacy: .public)")
            throw ProfileError("error saving name", "something went wrong when we tried to save your new name. please try again.")
        }

        UserDefaults.standard.set(trimmed, forKey: "name")
        name = trimmed
    }
}

struct ProfileError: LocalizedError {
    let title: String
    let message: String

    init(_ title: String, _ message: String) {
        self.title = title
        self.message = message
    }

    var errorDescription: String? { message }
}

// MARK: - View

struct MyProfileView: View {
    var onOpenSettings: () -> Void = {}
    var onEditStatus: () -> Void = {}
    var onEditPicture: () -> Void = {}

    @State private var model = MyProfileModel()
    @State private var isEditingName = false
    @State private var draftName = ""
    @State private var errorTitle = ""
    @State private var showError = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                customizeSection
            }
        }
        .background(Color.wtmBackground)
        .scrollBounceBehavior(.basedOnSize)
        // On the scroll view rather than inside it: a scroll view insets its
        // content below the bar, and nothing the content does to its own safe
        // area gets it back out again.
        .ignoresSafeArea(edges: .top)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: onOpenSettings) {
                    Image(systemName: "gear")
                }
                .plainToolbarSymbol()
                .accessibilityLabel("settings")
            }
        }
        .onAppear { model.reload() }
        .task { await model.loadProfileImage() }
        // Restores the blue for everything above it, so only the alerts below
        // pick up the neutral tint `plainDialogButtons` puts in the environment.
        .tint(.wtmDarkBlue)
        .alert("change your name", isPresented: $isEditingName) {
            TextField("ex. joe schmoe", text: $draftName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("cancel", role: .cancel) {}
            Button("save") { saveName() }
        } message: {
            Text("16 characters max.\nremember to keep it PG, please.")
        }
        .alert(errorTitle, isPresented: $showError) {
            Button("okay", role: .cancel) {}
        } message: {
            Text(model.saveError ?? "")
        }
        .plainDialogButtons()
    }

    // MARK: Header

    /// Your own picture, run full width and dissolved into the page, with
    /// your name, stars and status on it.
    ///
    /// Its own view rather than the friend screen's: the two show different
    /// facts and this one's status is tappable. Only the gradients are
    /// shared, through `artworkBanner()`.
    private var header: some View {
        banner
            .overlay(alignment: .bottomLeading) { caption }
    }

    /// Three layers: the blue floor, your picture once it's off the disk,
    /// and the treatment over both.
    ///
    /// Only the middle one ever changes. The gradients are drawn whether or
    /// not there's a photo, so a picture arriving a moment after the screen
    /// does cross-dissolves behind a treatment that doesn't move.
    private var banner: some View {
        ZStack {
            Color.wtmDarkBlue

            if let image = model.profileImage {
                // The size comes from the clear layer, not from the picture.
                // A `scaledToFill` image reports the size it grew to, and a
                // frame around it takes the larger of that and what was
                // proposed — so a square photo filling a 450pt-tall frame
                // made the header 450pt *wide*, and the caption anchored to
                // that, starting off the left of the screen.
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .transition(.opacity)
            }

            ProfileBannerTreatment()
        }
        .frame(height: Self.headerHeight)
        .clipped()
        .animation(.easeInOut(duration: 0.45), value: model.profileImage != nil)
    }

    /// Taller than the caption needs so the picture reaches down the page.
    /// It starts at the very top of the display, so the first ~60pt of this
    /// sits behind the status bar and the settings button.
    private static let headerHeight: CGFloat = 450

    private var caption: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Your name is the heading now — a 48pt "my profile" above a
            // picture of you was saying what the tab bar already says.
            Text(model.name.lowercased())
                .font(.wtmBold(34, relativeTo: .largeTitle))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)

            TipStarsView(count: model.tips, size: 17)

            Text("joined \(model.joined.lowercased())")
                .font(.wtmThin(15, relativeTo: .subheadline))
                .foregroundStyle(.white.opacity(0.85))

            Button(action: onEditStatus) {
                StatusPill(status: model.status, substatus: model.substatus)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("current status \(model.status.rawValue), \(model.substatus). edit status")
        }
        .padding(.horizontal, WTMLayout.sideMargin)
        // Sits above the fade, so the text stays on the dark part of the
        // scrim and reads in both appearances.
        .padding(.bottom, 170)
    }

    // MARK: Tiles

    private var customizeSection: some View {
        VStack(spacing: 16) {
            Text("-- customize your profile --")
                .font(.wtmThin(15, relativeTo: .subheadline))
                .foregroundStyle(Color.wtmSecondaryLabel)
                .frame(maxWidth: .infinity)

            customizeTiles
        }
        .padding(.horizontal, WTMLayout.sideMargin)
        // Clear of the fade rather than butted against it: the picture
        // dissolves into the page, so starting the next thing right at the
        // header's edge makes it look like it's still part of the gradient.
        .padding(.top, 32)
        .padding(.bottom, 24)
    }

    private var customizeTiles: some View {
        HStack(alignment: .top, spacing: 12) {
            tile(icon: "quote.bubble", title: "edit status", action: onEditStatus)
            tile(icon: "camera.viewfinder", title: "edit picture", action: onEditPicture)
            tile(icon: "keyboard.badge.ellipsis", title: "edit name") {
                draftName = ""
                isEditingName = true
            }
        }
    }

    private func tile(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 42, weight: .regular))
                    // Hierarchical, so each tile reads as one tinted object
                    // with depth in it rather than a flat stamp — the same
                    // treatment the response glyphs get.
                    .symbolRenderingMode(.hierarchical)
                    // These sit on the plain background rather than on a
                    // card, so they keep the bright blue in dark mode instead
                    // of following the palette's light/dark swap.
                    .foregroundStyle(Color.wtmBrightBlue)
                    .frame(height: 50)
                Text(title)
                    .font(.wtmBold(15, relativeTo: .subheadline))
                    .foregroundStyle(Color.wtmTertiaryLabel)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: Actions

    private func saveName() {
        let entered = draftName
        Task {
            do {
                try await model.save(name: entered)
            } catch let error as ProfileError {
                errorTitle = error.title
                model.saveError = error.message
                showError = true
            } catch {
                errorTitle = "error saving name"
                model.saveError = error.localizedDescription
                showError = true
            }
        }
    }
}

#Preview {
    NavigationStack {
        MyProfileView()
    }
}
