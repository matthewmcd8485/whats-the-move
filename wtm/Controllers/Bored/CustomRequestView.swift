//
//  CustomRequestView.swift
//  wtm?
//
//  Making a request from scratch, in explicit mode: your own words, your own
//  picture, your own colours and your own reply.
//
//  The top of the screen is a lock screen with the notification your friends
//  will get sitting on it, and typing fills in the blank in its title. So
//  there's no "preview" step: what you type is already the finished push,
//  in the system font it'll arrive in, over the picture it'll arrive with.
//

import SwiftUI
import PhotosUI
import ImageIO

struct CustomRequestView: View {
    /// Called with the finished request, to move on to picking recipients.
    var onNext: (BoredActivity) -> Void = { _ in }

    @State private var lead: CustomLead = .wantsTo
    @State private var blank = ""
    @State private var artwork: CustomArtwork = .gradient
    @State private var vibe: CustomVibe = .purple
    @State private var reply = CustomActivity.defaultReply
    @State private var replyCategory: BoredResponseCategory = .available

    @State private var pickerItem: PhotosPickerItem?
    @State private var isLoadingPhoto = false
    @State private var photoFailed = false
    @State private var isEditingReply = false
    @FocusState private var blankFocused: Bool

    /// How the push names you. Read from the same place the send does, so the
    /// preview can't disagree with what actually goes out.
    private let name = UserDefaults.standard.string(forKey: "name") ?? "you"

    /// Everything on the page that's highlighted follows the chosen vibe.
    private var accent: Color { vibe.accent }

    var body: some View {
        ScreenScaffold(
            title: "custom",
            subtitle: "none of our ideas were good enough for you? fine. build your own damn request."
        ) {
            VStack(alignment: .leading, spacing: 28) {
                VStack(spacing: 10) {
                    stage
                    stageCaption
                }
                .padding(.horizontal, WTMLayout.sideMargin)

                leadSection
                VStack(alignment: .leading, spacing: 20) {
                    pictureSection
                    // Only matters while there's no picture to look at, so
                    // it folds away as soon as one is picked.
                    if artwork == .gradient {
                        vibeSection
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .animation(.snappy(duration: 0.3), value: artwork == .gradient)
                replySection
                everyoneElseSection
            }
            .padding(.top, 20)
        }
        .scrollDismissesKeyboard(.interactively)
        // A tap anywhere that isn't a control puts the keyboard away. The
        // banner, chips and tiles handle their own taps first, so tapping
        // the banner still brings it up.
        .contentShape(.rect)
        .onTapGesture { blankFocused = false }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isReady {
                    ProminentToolbarButton(systemImage: "arrow.right", label: "next", tint: vibe.deep, action: next)
                } else {
                    Button(action: next) {
                        Image(systemName: "arrow.right")
                    }
                    .plainToolbarSymbol()
                    .disabled(true)
                    .accessibilityLabel("next")
                }
            }
        }
        .tint(accent)
        .animation(.smooth(duration: 0.35), value: vibe)
        .sensoryFeedback(.selection, trigger: lead)
        .sensoryFeedback(.selection, trigger: vibe)
        .navigationDestination(isPresented: $isEditingReply) {
            // The same reply editor as answering anyone else's request, so
            // there's nothing new to learn and every category is on offer.
            ResponseEditorView(category: replyCategory) { category, message in
                replyCategory = category
                reply = message
            }
        }
        .onChange(of: pickerItem) { _, item in
            Task { await loadPhoto(item) }
        }
        .task {
            // After the push lands, so the keyboard doesn't race the
            // navigation animation up the screen.
            try? await Task.sleep(for: .milliseconds(500))
            if blank.isEmpty { blankFocused = true }
        }
        .wtmAlert(
            "that photo's a no",
            isPresented: $photoFailed,
            message: "we couldn't open it. pick another one, or go without and let the vibes do the talking."
        )
    }

    // MARK: - Lock screen

    /// The lock screen: your picture as the wallpaper, the clock, and the
    /// notification you're writing.
    private var stage: some View {
        Color.clear
            // Short enough that the banner stays above the keyboard while
            // you type into it.
            .frame(height: 290)
            .background { wallpaper }
            .overlay {
                // Darker behind the clock and the banner, clear in between,
                // so the picture still shows through the middle.
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.4), location: 0),
                        .init(color: .black.opacity(0.08), location: 0.35),
                        .init(color: .black.opacity(0.08), location: 0.6),
                        .init(color: .black.opacity(0.35), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .overlay(alignment: .top) {
                lockClock
                    .padding(.top, 18)
            }
            .overlay(alignment: .bottom) {
                editableBanner
                    .padding(12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 36, style: .continuous)
                    .strokeBorder(.white.opacity(0.15), lineWidth: 1)
            }
            .shadow(color: vibe.deep.opacity(0.3), radius: 24, y: 12)
            .animation(.smooth(duration: 0.45), value: artwork)
    }

    /// Always the vibe's gradient, never the request's picture: a real lock
    /// screen keeps its own wallpaper, and the picture only ever shows up as
    /// the notification's thumbnail.
    private var wallpaper: some View {
        HomemadeArtwork(vibe: vibe, animated: true)
    }

    private var lockClock: some View {
        TimelineView(.everyMinute) { context in
            VStack(spacing: -4) {
                Text(context.date, format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.system(size: 15, weight: .semibold))
                Text(context.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                    .font(.system(size: 64, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            .foregroundStyle(.white.opacity(0.92))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
        }
        .accessibilityHidden(true)
    }

    /// The notification, with the blank filled in from a field hidden behind
    /// it.
    ///
    /// The title is one run of text rather than a label beside a text field,
    /// which is what lets the blank carry on from the end of "wants to" and
    /// wrap under the name the way the real banner does. The field only
    /// takes the typing; the caret is drawn into the title itself.
    private var editableBanner: some View {
        NotificationPreview(thumbnail: thumbnail) {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let tick = Int(context.date.timeIntervalSinceReferenceDate * 2)
                Text(composedTitle(caretVisible: blankFocused && tick.isMultiple(of: 2)))
            }
        }
        .background { hiddenField }
        .contentShape(.rect)
        .onTapGesture { blankFocused = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(blank.isEmpty ? "\(name) \(lead.rawValue), blank" : "\(name) \(CustomActivity(lead: lead, blank: blank, artwork: artwork, vibe: vibe, reply: reply, replyCategory: replyCategory).phrase)")
        .accessibilityHint("fills in the blank")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { blankFocused = true }
    }

    private var hiddenField: some View {
        TextField("what do you want to do", text: $blank)
            .focused($blankFocused)
            .textInputAutocapitalization(.never)
            .submitLabel(.done)
            .onSubmit { blankFocused = false }
            .onChange(of: blank) { _, newValue in
                if newValue.count > CustomActivity.characterLimit {
                    blank = String(newValue.prefix(CustomActivity.characterLimit))
                }
            }
            .opacity(0)
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// "jane doe wants to " then the blank (or the underscores standing in
    /// for it) and the caret.
    private func composedTitle(caretVisible: Bool) -> AttributedString {
        var title = AttributedString("\(name) \(lead.rawValue) ")

        // A word joiner ahead of the caret keeps it from wrapping onto a line
        // of its own.
        var caret = AttributedString("\u{2060}|")
        caret.foregroundColor = caretVisible ? accent : .clear
        caret.font = .system(size: 15, weight: .light)

        if blank.isEmpty {
            var placeholder = AttributedString("______")
            placeholder.foregroundColor = accent
            title += caret
            title += placeholder
        } else {
            title += AttributedString(Self.hyphenatable(blank))
            title += caret
        }
        return title
    }

    /// Lets a long word break across lines with a hyphen.
    ///
    /// Left alone, a word too long for the banner gets chopped at whatever
    /// letter hits the edge, with nothing to say it carries on. Soft hyphens
    /// between its letters give the layout places to break that draw a "-"
    /// when used and nothing when not. Only long words get them, so a
    /// short one still moves down whole.
    private static func hyphenatable(_ text: String) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false)
            .map { word in
                word.count > 10
                    ? word.map(String.init).joined(separator: "\u{00AD}")
                    : String(word)
            }
            .joined(separator: " ")
    }

    private var stageCaption: some View {
        HStack {
            Label("exactly what they'll see", systemImage: "eye")
                .labelStyle(CaptionLabelStyle())
            Spacer()
            Text("\(blank.count)/\(CustomActivity.characterLimit)")
                .font(.wtmRegular(13, relativeTo: .footnote))
                .foregroundStyle(blank.count >= CustomActivity.characterLimit ? Color.wtmDarkRed : Color.wtmSecondaryLabel)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.15), value: blank.count)
                .accessibilityLabel("\(blank.count) of \(CustomActivity.characterLimit) characters")
        }
        .padding(.horizontal, 6)
    }

    private var thumbnail: Image? {
        switch artwork {
        case .gradient: nil
        case .preset(let mood): Image(decorative: mood.imageName)
        case .photo(let image): Image(uiImage: image)
        }
    }

    // MARK: - The setup

    private var leadSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("the setup")
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                ForEach(CustomLead.allCases) { option in
                    Button {
                        withAnimation(.snappy(duration: 0.25)) { lead = option }
                    } label: {
                        Text("\(option.rawValue) ___")
                            .chip(isSelected: lead == option, accent: accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.rawValue)
                    .accessibilityAddTraits(lead == option ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.horizontal, WTMLayout.sideMargin)
        }
    }

    // MARK: - The vibe

    private static let swatchSize: CGFloat = 42

    private var vibeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("the vibe")
            HStack(spacing: 0) {
                ForEach(CustomVibe.allCases) { option in
                    Button {
                        withAnimation(.snappy(duration: 0.25)) { vibe = option }
                    } label: {
                        VStack(spacing: 6) {
                            HomemadeArtwork(vibe: option)
                                .frame(width: Self.swatchSize, height: Self.swatchSize)
                                .clipShape(.circle)
                                .padding(4)
                                .overlay {
                                    Circle()
                                        .strokeBorder(option.accent, lineWidth: vibe == option ? 2.5 : 0)
                                }
                                .scaleEffect(vibe == option ? 1 : 0.9)
                            Text(option.label)
                                .font(.wtmBold(11, relativeTo: .caption2))
                                .foregroundStyle(vibe == option ? option.accent : Color.wtmSecondaryLabel)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.label)
                    .accessibilityAddTraits(vibe == option ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.horizontal, WTMLayout.sideMargin)

            Text("no pic? pick a vibe. it colors the background and everything on this page.")
                .font(.wtmRegular(13, relativeTo: .footnote))
                .foregroundStyle(Color.wtmSecondaryLabel)
                .padding(.horizontal, WTMLayout.sideMargin + 4)
        }
    }

    // MARK: - The pic

    private static let tileSize: CGFloat = 76

    private var pictureSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("the pic")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        uploadTile
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isPhotoChosen ? "your photo, selected. tap to choose another" : "choose a photo")

                    artworkTile(isSelected: artwork == .gradient, label: "just the vibe") {
                        artwork = .gradient
                    } content: {
                        HomemadeArtwork(vibe: vibe)
                            .overlay {
                                Text("vibes")
                                    .font(.wtmBold(14, relativeTo: .caption))
                                    .foregroundStyle(.white)
                            }
                    }

                    // Every built-in picture, free to steal.
                    ForEach(NotificationTitle.allCases) { mood in
                        artworkTile(isSelected: artwork == .preset(mood), label: mood.label) {
                            artwork = .preset(mood)
                        } content: {
                            Image(decorative: mood.imageName)
                                .resizable()
                                .scaledToFill()
                        }
                    }
                }
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.vertical, 3)
            }
            .scrollClipDisabled()
            .sensoryFeedback(.selection, trigger: artwork)
        }
    }

    private var isPhotoChosen: Bool {
        if case .photo = artwork { return true }
        return false
    }

    private var uploadTile: some View {
        ZStack {
            if case .photo(let image) = artwork {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .overlay { Color.black.opacity(0.3) }
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 18, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
            } else if isLoadingPhoto {
                Color.wtmGroupedCard
                ProgressView()
            } else {
                Color.wtmGroupedCard
                VStack(spacing: 4) {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 22, weight: .regular))
                        .symbolRenderingMode(.hierarchical)
                    Text("pick...")
                        .font(.wtmBold(12, relativeTo: .caption))
                }
                .foregroundStyle(accent)
            }
        }
        .frame(width: Self.tileSize, height: Self.tileSize)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { tileBorder(isSelected: isPhotoChosen, dashed: !isPhotoChosen) }
        .scaleEffect(isPhotoChosen ? 1.04 : 1)
        .animation(.snappy(duration: 0.2), value: isPhotoChosen)
    }

    private func artworkTile<Content: View>(
        isSelected: Bool,
        label: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            content()
                .frame(width: Self.tileSize, height: Self.tileSize)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay { tileBorder(isSelected: isSelected, dashed: false) }
                .scaleEffect(isSelected ? 1.04 : 1)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func tileBorder(isSelected: Bool, dashed: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if isSelected {
            shape.strokeBorder(accent, lineWidth: 3)
        } else if dashed {
            shape.strokeBorder(accent.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        }
    }

    // MARK: - Your reply

    /// Your row exactly as it'll sit on the request. Tapping it opens the
    /// usual reply editor.
    private var replySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("your reply")

            Button {
                blankFocused = false
                isEditingReply = true
            } label: {
                HStack(spacing: 12) {
                    BoredResponseSymbol(category: replyCategory, size: 24)
                        .frame(width: 30)
                        .contentTransition(.symbolEffect(.replace))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("you")
                            .font(.wtmBold(20, relativeTo: .body))
                            .foregroundStyle(Color.wtmDarkBlue)
                        Text(reply)
                            .font(.wtmThin(12, relativeTo: .caption))
                            .foregroundStyle(Color.wtmSecondaryLabel)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.gray)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color.wtmGroupedCard, in: RoundedRectangle(cornerRadius: WTMLayout.cardCornerRadius))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, WTMLayout.sideMargin)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("your reply: \(replyCategory.shortLabel), \(reply)")
            .accessibilityHint("changes your reply")
        }
    }

    // MARK: - Everyone else

    /// The censored push: what a friend with explicit mode off gets instead.
    private var everyoneElseSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("without explicit mode")
            Text("this is what people will see if they don't have explicit mode enabled. they don't see any of the slop you're creating unless they turn it on.")
                .font(.wtmRegular(13, relativeTo: .footnote))
                .foregroundStyle(Color.wtmSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, WTMLayout.sideMargin + 4)

            NotificationPreview(
                message: "explicit mode only. tap to see your options.",
                thumbnail: nil
            ) {
                Text("\(name) \(NotificationTitle.censoredPhrase)")
            }
            .padding(10)
            .background {
                HomemadeArtwork(vibe: vibe)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Pieces

    /// Dark blue and a step up in size, so the headings read as headings
    /// against the grey captions beneath them.
    private func sectionHeading(_ text: String) -> some View {
        Text(text)
            .font(.wtmBold(17, relativeTo: .headline))
            .foregroundStyle(Color.wtmDarkBlue)
            .padding(.horizontal, WTMLayout.sideMargin + 4)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Actions

    private var trimmedBlank: String {
        blank.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isReady: Bool {
        trimmedBlank.count >= 2 && !isLoadingPhoto
    }

    private func next() {
        guard isReady else { return }
        blankFocused = false
        onNext(.custom(CustomActivity(
            lead: lead,
            blank: trimmedBlank,
            artwork: artwork,
            vibe: vibe,
            reply: reply,
            replyCategory: replyCategory
        )))
    }

    private func loadPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        isLoadingPhoto = true
        defer { isLoadingPhoto = false }

        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = await Self.shrink(data) else {
            photoFailed = true
            return
        }
        withAnimation(.smooth(duration: 0.4)) { artwork = .photo(image) }
    }

    /// Scales a camera roll photo down to what a request header and a
    /// notification can use. A 4000px original is several megabytes that
    /// every recipient would have to download, for a 400pt banner.
    /// Decoding straight to the smaller size means the full one never sits
    /// in memory.
    @concurrent
    nonisolated private static func shrink(_ data: Data) async -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1400,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - Notification preview

/// A notification banner drawn the way iOS draws one: app icon, a bold title,
/// the body under it, "now" and the picture down the right. In the system
/// font on purpose, since that's what the real one arrives in.
///
/// The title wraps within the column beside the icon, never wider, so a long
/// one grows the banner downward rather than pushing the page sideways.
private struct NotificationPreview<Title: View>: View {
    var message = "tap to respond"
    let thumbnail: Image?
    @ViewBuilder let title: Title

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image("AppIcon-Marketing")
                .resizable()
                .scaledToFill()
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(message)
                    .font(.system(size: 15))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                Text("now")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                if let thumbnail {
                    thumbnail
                        .resizable()
                        .scaledToFill()
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

// MARK: - Chips

private extension View {
    /// A choice in the setup grid: card-coloured at rest, tinted with the
    /// vibe and ringed once picked, the way the reply editor marks its tabs.
    func chip(isSelected: Bool, accent: Color) -> some View {
        self
            .font(.wtmBold(15, relativeTo: .callout))
            .foregroundStyle(isSelected ? accent : Color.wtmDarkBlue)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(isSelected ? accent.opacity(0.16) : Color.wtmGroupedCard, in: .capsule)
            .overlay {
                Capsule().strokeBorder(isSelected ? accent : .clear, lineWidth: 2)
            }
            .contentShape(.capsule)
            .animation(.snappy(duration: 0.2), value: isSelected)
    }
}

/// The small grey line under the lock screen.
private struct CaptionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
                .font(.system(size: 12, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
            configuration.title
                .font(.wtmRegular(13, relativeTo: .footnote))
        }
        .foregroundStyle(Color.wtmSecondaryLabel)
    }
}

#Preview {
    NavigationStack {
        CustomRequestView()
    }
}
