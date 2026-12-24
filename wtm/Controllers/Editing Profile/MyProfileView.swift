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
    /// Set when your picture is a vibe, so the banner draws it live.
    var vibe: CustomVibe?
    /// Trips to the tip jar, drawn as stars on the card.
    var tips = 0
    /// Your handle, without the "@". Nil until you pick one.
    var handle: String?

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
        handle = Handles.mine
        vibe = CustomVibe(profileImageURL: defaults.string(forKey: "profileImageURL"))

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
            throw ProfileError("name is too long", ExplicitMode.flair("read the directions, dude.\nwe aren't trying to write a shakespeare play here.", "it's a name, not your fucking memoir.\nshorten it."))
        }
        guard !ProfanityManager.shared.checkForProfanity(in: trimmed) else {
            throw ProfileError("ok, potty mouth", ExplicitMode.nameRejection(isGroup: false))
        }
        guard let uid = SecureStorage.uid else {
            throw ProfileError("error updating name", ExplicitMode.flair("there was an error loading your profile details. please try again.", "your profile won't load. honestly, same. try again."))
        }

        do {
            try await DatabaseManager.shared.updateUserName(uid: uid, name: trimmed)
        } catch {
            Log.database.error("Failed to save name: \(error.localizedDescription, privacy: .public)")
            throw ProfileError("error saving name", ExplicitMode.flair("something went wrong when we tried to save your new name. please try again.", "your new name didn't save. maybe it's a sign. try again."))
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
    var onEditHandle: () -> Void = {}

    @State private var model = MyProfileModel()
    @State private var isEditingName = false
    @State private var draftName = ""
    @State private var errorTitle = ""
    @State private var showError = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Fits on one screen. Only when it can't (the largest text sizes, a
        // short device) does it fall back to scrolling.
        ViewThatFits(in: .vertical) {
            content
            ScrollView {
                content
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        // Nothing on this page takes typing; the keyboard only ever comes up
        // for the name alert, which handles it itself. Left to avoid it, the
        // page squeezed and the photo slid down behind the alert.
        .ignoresSafeArea(.keyboard)
        .background(Color.wtmBackground)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if let uid = SecureStorage.uid, let link = ProfileLink.url(forUID: uid) {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(
                        item: link,
                        subject: Text("add me on wtm?"),
                        message: Text(shareMessage),
                        preview: SharePreview(
                            model.name.isEmpty ? "add me on wtm?" : "add \(model.name.lowercased()) on wtm?",
                            image: model.profileImage.map { Image(uiImage: $0) } ?? Self.appIcon
                        )
                    ) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .plainToolbarSymbol()
                    .accessibilityLabel("share your profile")
                }

                // Splits the bar into two glass groups, so sharing doesn't
                // read as part of settings.
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }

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
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "change your name",
            isPresented: $isEditingName,
            message: "16 characters max.\nremember to keep it PG, please.",
            textField: WTMAlertTextField("ex. joe schmoe", text: $draftName),
            actions: [
                WTMAlertAction("save", style: .primary) { saveName() },
                WTMAlertAction("cancel")
            ]
        )
        .wtmAlert(errorTitle, isPresented: $showError, message: model.saveError)
    }

    /// Goes out alongside the link, in your voice rather than the app's.
    private var shareMessage: String {
        ExplicitMode.flair(
            "add me on wtm? so we can stop saying \"we should hang out\" and actually do it.",
            "add me on wtm? so we can stop saying \"we should hang out\" like a couple of liars."
        )
    }

    /// The app icon, for the share sheet's preview when you have no picture.
    ///
    /// A full-size copy kept as an ordinary image: the app icon set itself
    /// can't be loaded by name, and the only compiled icon the bundle exposes
    /// is 60pt, which the sheet shrinks into the middle of a white tile.
    private static let appIcon = Image("AppIcon-Marketing")

    // MARK: Layout

    /// The picture is a fixed height and fades out fully before the cards
    /// start. Whatever room is left over goes below the cards rather than
    /// into the picture.
    private var content: some View {
        VStack(spacing: 0) {
            header
            customizeCards
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.top, 8)
            Spacer(minLength: 16)
        }
    }

    // MARK: Header

    /// Your picture with your name on it. Tapping anywhere on it opens the
    /// picture editor, which is why there's no separate picture card.
    private var header: some View {
        Button(action: onEditPicture) {
            HStack(alignment: .bottom) {
                caption
                Spacer(minLength: 12)
                Image(systemName: "camera")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.black.opacity(0.3), in: .circle)
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            // Kept above the fade so the white text stays on the photo.
            .padding(.bottom, Self.fadeHeight + 8)
            .frame(maxWidth: .infinity, minHeight: Self.headerHeight, alignment: .bottomLeading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(alignment: .bottom) {
            banner
                .mask {
                    // Solid, then a fixed-height fade at the foot. A fixed
                    // height rather than a share of the banner, so the fade
                    // lands under the cards on every screen size.
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(
                            colors: [.black, .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: Self.fadeHeight)
                    }
                }
                .ignoresSafeArea(edges: [.top, .horizontal])
        }
        .accessibilityLabel(model.profileImage == nil ? "add a picture" : "edit picture")
    }

    private static let fadeHeight: CGFloat = 64
    /// Measured from under the toolbar; the picture also runs up behind the
    /// status bar and toolbar, so it reads about 100pt taller than this.
    /// Grows past it only when large text needs the room.
    private static let headerHeight: CGFloat = 300

    /// Three layers: the blue floor, your picture once it's off the disk,
    /// and a dim over both.
    ///
    /// Only the middle one ever changes, so a picture arriving a moment
    /// after the screen does cross-dissolves behind a dim that doesn't move.
    private var banner: some View {
        ZStack {
            Color.wtmDarkBlue

            if let vibe = model.vibe {
                HomemadeArtwork(vibe: vibe, animated: true)
                    .transition(.opacity)
            } else if let image = model.profileImage {
                // The size comes from the clear layer, not from the picture.
                // A `scaledToFill` image reports the size it grew to, and a
                // frame around it takes the larger of that and what was
                // proposed, which pushes the whole header off screen.
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .transition(.opacity)
            }

            // A flat dim so bright photos don't fight the white caption,
            // darker toward the bottom where the caption sits and at the top
            // under the status bar and toolbar buttons.
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.45), location: 0),
                    .init(color: .black.opacity(0.2), location: 0.3),
                    .init(color: .black.opacity(0.25), location: 0.6),
                    .init(color: .black.opacity(0.5), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .clipped()
        .animation(.easeInOut(duration: 0.45), value: model.profileImage != nil)
    }

    /// Name, stars and join date.
    private var caption: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.name.lowercased())
                .font(.wtmBold(38, relativeTo: .largeTitle))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                .accessibilityAddTraits(.isHeader)

            TipStarsView(count: model.tips, size: 17)

            Text("joined \(model.joined.lowercased())")
                .font(.wtmThin(15, relativeTo: .subheadline))
                .foregroundStyle(.white.opacity(0.9))
                .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        }
    }

    // MARK: Cards

    /// Full-width cards, one on top of the other. "Add a photo" only shows
    /// up when there isn't one; once there is, the banner is the way in.
    private var customizeCards: some View {
        VStack(spacing: 14) {
            card(
                icon: model.status.iconName,
                title: statusLine,
                value: model.substatus.isEmpty ? model.status.displayTitle : model.substatus.lowercased(),
                fill: Color(model.status.backgroundColorName),
                // Matches the status pill.
                ink: model.status.ink(in: colorScheme),
                accessibilityTitle: "status",
                action: onEditStatus
            )

            if model.profileImage == nil {
                card(
                    icon: "camera",
                    title: "picture",
                    value: "add a photo",
                    fill: .wtmGroupedCard,
                    ink: .wtmCardSymbol,
                    action: onEditPicture
                )
            }

            card(
                icon: "character.cursor.ibeam",
                title: "name",
                value: model.name.lowercased(),
                fill: .wtmBrightBlue,
                ink: .white
            ) {
                draftName = ""
                isEditingName = true
            }

            card(
                icon: "at",
                title: "handle",
                value: model.handle.map(Handles.display) ?? "pick one",
                fill: Color("lightPurpleOnLight"),
                ink: pairedInk,
                action: onEditHandle
            )
        }
    }

    /// Text colour for a card filled with one of the status-style colours.
    ///
    /// The colour's own dark half is the same hue as the fill, so it never
    /// stands out far enough from it. Plain white on the muted dark-mode
    /// fill and black on the pale light-mode one read clearly.
    private var pairedInk: Color {
        colorScheme == .dark ? .white : .black
    }

    /// Spelled out on the status card so it reads as a sentence about you.
    private var statusLine: String {
        switch model.status {
        case .available: "you are currently available"
        case .busy: "you are currently busy"
        case .doNotDisturb: "you are currently on do not disturb"
        }
    }

    /// A full-width coloured card: symbol, a small title over the current
    /// value, and a pencil at the end.
    private func card(
        icon: String,
        title: String,
        value: String,
        fill: Color,
        ink: Color,
        accessibilityTitle: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(ink)
                    .frame(width: 34)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.wtmRegular(14, relativeTo: .subheadline))
                        .foregroundStyle(ink.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(value)
                        .font(.wtmBold(20, relativeTo: .title3))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                Spacer(minLength: 0)

                Image(systemName: "pencil")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.8))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: .rect(cornerRadius: WTMLayout.cardCornerRadius))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
            .contentShape(.rect(cornerRadius: WTMLayout.cardCornerRadius))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("edit \(accessibilityTitle ?? title), currently \(value)")
        .accessibilityAddTraits(.isButton)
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
