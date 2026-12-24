//
//  PictureEditView.swift
//  wtm?
//
//  Replaces PictureEditViewController and PictureEditHandlers.
//
//  The old screen used `UIImagePickerController` with `allowsEditing` for the
//  crop step. `PhotosPicker` is the supported route now, and it doesn't need a
//  delegate, a representable, or the photo-library usage prompt that
//  UIImagePickerController triggered. The image is still squared off before
//  upload so it fills the circular frame the way the editing crop used to.
//

import SwiftUI
import PhotosUI

// MARK: - Model

@Observable
@MainActor
final class PictureEditModel {
    enum SaveState: Equatable {
        case idle
        case saving
        case saved
        case failed(String)
    }

    var image: UIImage?
    var state: SaveState = .idle

    /// Loads whatever is already cached on device.
    func loadExisting() async {
        vibe = CustomVibe(profileImageURL: UserDefaults.standard.string(forKey: "profileImageURL"))
        if let warm = ImageStoreManager.shared.cachedImage(forKey: "profileImage") {
            image = warm
            return
        }
        guard let loaded = await ImageStoreManager.shared.loadImage(forKey: "profileImage") else { return }
        image = loaded
    }

    func apply(pickerItem: PhotosPickerItem?) async {
        guard let pickerItem else { return }
        guard let data = try? await pickerItem.loadTransferable(type: Data.self),
              let picked = UIImage(data: data) else {
            state = .failed(ExplicitMode.flair("we couldn't read that photo. try another one?", "we couldn't open that photo. if it's a selfie, maybe that's for the best."))
            return
        }
        image = picked.squaredForAvatar()
        vibe = nil
        state = .idle
    }

    /// The vibe picked in place of a photo, if any. Ringed on its swatch.
    var vibe: CustomVibe?

    /// Paints the vibe's gradient into a square image, so it uploads and
    /// shows up for friends exactly the way a photo does.
    func apply(vibe: CustomVibe) {
        let renderer = ImageRenderer(
            content: HomemadeArtwork(vibe: vibe)
                .frame(width: 400, height: 400)
        )
        renderer.scale = 1
        guard let rendered = renderer.uiImage else {
            state = .failed("we couldn't paint that vibe. try another one?")
            return
        }
        image = rendered
        self.vibe = vibe
        state = .idle
    }

    func save() async {
        guard let image, let uid = SecureStorage.uid else { return }

        // Shrunk and re-encoded before it goes anywhere. The picker hands
        // over a photo around 3000px square; as a PNG that's fifteen-odd
        // megabytes, which every friend then had to download in full to
        // draw at 120pt. At display size as a JPEG it's under a hundred
        // kilobytes, and that single change is most of why profiles open
        // without a placeholder now.
        let sized = image.avatarSized()
        guard let data = sized.jpegData(compressionQuality: 0.85) else {
            state = .failed("we couldn't prepare that photo for upload.")
            return
        }

        state = .saving
        do {
            let uploadedURL = try await StorageManager.shared.uploadProfilePicture(
                with: data,
                fileName: "\(uid) - profile image.png"
            )
            // A vibe still uploads its still copy, for older builds and
            // notifications, but the stored URL is tagged so this build
            // draws it animated everywhere.
            let url = vibe?.tagging(uploadedURL) ?? uploadedURL
            UserDefaults.standard.set(url, forKey: "profileImageURL")
            DatabaseManager.shared.updateUserProfileImageURL(uid: uid, url: url)
            ImageStoreManager.shared.store(image: sized, forKey: "profileImage")
            // File it under the URL it was just uploaded to as well, so
            // anything that draws your own avatar from the server — the copy
            // a friend request carries, say — doesn't fetch back a picture
            // that never left this device.
            if let uploaded = URL(string: url) {
                AvatarCache.shared.store(sized, for: uploaded)
            }
            // The copy on disk is this URL's, so the launch refresh has no
            // reason to pull it back down again.
            ProfileSyncManager.shared.noteLocalImage(url: url)
            state = .saved
        } catch {
            Log.storage.error("Error uploading profile picture: \(error.localizedDescription, privacy: .public)")
            state = .failed(ExplicitMode.flair("there was an error saving your new image. please try again.", "your new pic didn't save. we're choosing to see that as mercy. try again."))
        }
    }
}

// MARK: - View

struct PictureEditView: View {
    @Environment(\.explicitMode) private var explicit
    /// Called once the new image is stored, so the caller can pop.
    var onSaved: () -> Void = {}

    @State private var model = PictureEditModel()
    @State private var pickerItem: PhotosPickerItem?

    var body: some View {
        ScreenScaffold(
            title: "edit your\nprofile picture",
            subtitle: (explicit ? "jeez, you're ugly." : "give us your best.\n\nlet's be real, though, your best is probably still pretty bad.")
        ) {
            VStack(spacing: 20) {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    avatar
                }
                .buttonStyle(.plain)
                .accessibilityLabel("choose a photo")

                statusLine

                vibeRow

                PrimaryActionButton(title: "save") {
                    Task { await model.save() }
                }
                .disabled(model.image == nil || model.state == .saving)
                .opacity(model.image == nil ? 0.4 : 1)
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            .padding(.top, 24)
            .frame(maxWidth: .infinity)
        }
        .task { await model.loadExisting() }
        .onChange(of: pickerItem) { _, newValue in
            Task { await model.apply(pickerItem: newValue) }
        }
        .onChange(of: model.state) { _, newValue in
            // Give the "image saved!" confirmation a beat before popping, the
            // way the old 0.5s delay did.
            guard newValue == .saved else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                onSaved()
            }
        }
    }

    private static let avatarSize: CGFloat = 220

    private var avatar: some View {
        Group {
            if let vibe = model.vibe {
                HomemadeArtwork(vibe: vibe, animated: true)
                    .frame(width: Self.avatarSize, height: Self.avatarSize)
                    .clipShape(.circle)
            } else if let image = model.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: Self.avatarSize, height: Self.avatarSize)
                    .clipShape(.circle)
            } else {
                placeholder
                    .frame(width: Self.avatarSize, height: Self.avatarSize)
            }
        }
    }

    /// The empty state.
    ///
    /// This was a single `person.crop.circle.badge.plus`, which sat visibly
    /// left of centre: the badge is part of that symbol's bounding box, so
    /// fitting the whole glyph into a square frame shifts the circle over to
    /// make room for it. There's no alignment guide for "centre the base
    /// glyph" — the two are one piece of artwork as far as SwiftUI is
    /// concerned — so the badge is composed on instead, which leaves the
    /// circle on the frame's centre line.
    private var placeholder: some View {
        Image(systemName: "person.crop.circle")
            .resizable()
            .scaledToFit()
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "plus.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)
                    // Overhangs the circle the way the badge does in the
                    // combined symbol, into the padding below.
                    .offset(x: 6, y: 6)
            }
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(Color.wtmDarkBlue)
            .padding(30)
    }

    // MARK: - Vibes

    private static let swatchSize: CGFloat = 42

    /// The homemade-request gradients, offered as a profile pic for anyone
    /// who'd rather not show their face. Same swatches as the composer.
    private var vibeRow: some View {
        VStack(spacing: 10) {
            Text(explicit ? "or hide that face behind a vibe" : "or pick a vibe instead")
                .font(.wtmBold(15, relativeTo: .subheadline))
                .foregroundStyle(Color.wtmDarkBlue)

            HStack(spacing: 0) {
                ForEach(CustomVibe.allCases) { option in
                    let isSelected = model.vibe == option
                    Button {
                        pickerItem = nil
                        withAnimation(.snappy(duration: 0.25)) { model.apply(vibe: option) }
                    } label: {
                        VStack(spacing: 6) {
                            HomemadeArtwork(vibe: option)
                                .frame(width: Self.swatchSize, height: Self.swatchSize)
                                .clipShape(.circle)
                                .padding(4)
                                .overlay {
                                    Circle()
                                        .strokeBorder(option.accent, lineWidth: isSelected ? 2.5 : 0)
                                }
                                .scaleEffect(isSelected ? 1 : 0.9)
                            Text(vibeName(option))
                                .font(.wtmBold(11, relativeTo: .caption2))
                                .foregroundStyle(isSelected ? option.accent : Color.wtmSecondaryLabel)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(vibeName(option))
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: model.vibe)
    }

    /// The composer's names are explicit ("piss", "red flag"), so everyone
    /// else just gets the colour.
    private func vibeName(_ vibe: CustomVibe) -> String {
        explicit ? vibe.label : vibe.rawValue
    }

    @ViewBuilder
    private var statusLine: some View {
        switch model.state {
        case .idle:
            Text("tap the photo to pick a new one")
                .font(.wtmThin(13, relativeTo: .footnote))
                .foregroundStyle(Color.wtmSecondaryLabel)
        case .saving:
            HStack(spacing: 8) {
                ProgressView()
                Text("saving...")
                    .font(.wtmBold(15, relativeTo: .subheadline))
                    .foregroundStyle(Color.wtmSecondaryLabel)
            }
        case .saved:
            Text("image saved!")
                .font(.wtmBold(15, relativeTo: .subheadline))
                .foregroundStyle(.green)
        case .failed(let message):
            Text(message)
                .font(.wtmRegular(13, relativeTo: .footnote))
                .foregroundStyle(Color.wtmDarkRed)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Squaring

private extension UIImage {
    /// Centre-crops to a square so the picked photo fills the circular avatar
    /// rather than being letterboxed. `UIImagePickerController.allowsEditing`
    /// used to do this interactively.
    func squaredForAvatar() -> UIImage {
        let side = min(size.width, size.height)
        let origin = CGPoint(x: (size.width - side) / 2, y: (size.height - side) / 2)
        let square = CGRect(origin: origin, size: CGSize(width: side, height: side))

        guard let cropped = cgImage?.cropping(to: square) else { return self }
        return UIImage(cgImage: cropped, scale: scale, orientation: imageOrientation)
    }
}

#Preview {
    NavigationStack {
        PictureEditView()
    }
}
