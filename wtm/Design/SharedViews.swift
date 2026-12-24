//
//  SharedViews.swift
//  wtm?
//
//  Pieces that several rebuilt screens need. Most of the storyboard scenes were
//  variations on the same few things: a big title with optional body copy, a
//  circular profile image loaded from Firebase Storage, and a person row.
//  Defining them once keeps the screens short and consistent.
//
//  The profile card the two profile screens share lives next door in
//  `ProfileHero.swift`.
//

import SwiftUI
import FirebaseStorage

// MARK: - Screen scaffold

/// The heading treatment every non-onboarding screen shares: a 48pt title at
/// the top left with optional centred body copy beneath it.
struct ScreenScaffold<Content: View>: View {
    let title: String
    var subtitle: String?
    var scrolls: Bool = true

    @ViewBuilder var content: Content

    var body: some View {
        Group {
            if scrolls {
                ScrollView {
                    stack
                        .padding(.bottom, 24)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                stack
            }
        }
        .background(Color.wtmBackground)
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.wtmLargeTitle)
                .foregroundStyle(Color.wtmDarkBlue)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, WTMLayout.sideMargin)

            if let subtitle {
                // Aligned with the title rather than centred. The two were
                // disagreeing — a leading 48pt title with centred body copy
                // under it — which read as a mistake rather than a choice.
                Text(subtitle)
                    .font(.wtmSubtitle)
                    .foregroundStyle(Color.wtmSecondaryLabel)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, WTMLayout.sideMargin)
                    .padding(.top, 4)
                    // Most subtitles have a clean and an explicit version, so
                    // flipping explicit mode swaps the copy in place. A fade
                    // keeps that from looking like a glitch.
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.35), value: subtitle)
            }

            content
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Empty / loading states

/// The "loading..." and "nobody here" labels the storyboard scenes toggled with
/// `isHidden` and alpha animations.
struct CenteredMessage: View {
    let text: String
    var font: Font = .wtmBold(25, relativeTo: .title2)
    var color: Color = .wtmSecondaryLabel

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 32)
            // Takes whatever space is left and centres in it, rather than
            // sitting at the top of it. Callers used to follow this with a
            // lone `Spacer()`, which parked the message just under the
            // heading with the whole page empty beneath it.
            //
            // The minimum is for the couple of places this sits inside a
            // ScrollView, where "fill the space" resolves to the text's own
            // height and there'd be nothing to centre within.
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
    }
}

// MARK: - Cached image

/// A picture from `AvatarCache`, in the shape of `AsyncImage`.
///
/// The difference is the first frame. A face the cache already holds decoded
/// is handed to `content` as `.success` from `init`, before the view is on
/// screen, so a second visit shows the photo rather than a placeholder that
/// gets replaced a moment later. Anything not in memory arrives through the
/// same phases `AsyncImage` reports, off disk when it's been seen before and
/// off the network when it hasn't — so call sites read the same either way.
struct CachedImage<Content: View>: View {
    private let url: URL?
    private let transaction: Transaction
    private let content: (AsyncImagePhase) -> Content

    @State private var phase: AsyncImagePhase
    /// Which URL `phase` describes, so a row reused for someone else doesn't
    /// keep showing the last person's face.
    @State private var loadedURL: URL?

    init(
        url: URL?,
        transaction: Transaction = Transaction(),
        @ViewBuilder content: @escaping (AsyncImagePhase) -> Content
    ) {
        self.url = url
        self.transaction = transaction
        self.content = content

        // View initialisers run on the main actor; the cache is only
        // readable from there, and reading it here is what buys the
        // placeholder-free first frame.
        let hit = url.flatMap { cached in
            MainActor.assumeIsolated { AvatarCache.shared.cached(cached) }
        }
        _phase = State(initialValue: hit.map { .success(Image(uiImage: $0)) } ?? .empty)
        _loadedURL = State(initialValue: hit == nil ? nil : url)
    }

    var body: some View {
        // The load hangs off a layer of its own rather than off `content`,
        // because a caller is allowed to draw nothing at all for a phase and
        // the profile banner does exactly that for `.empty`. SwiftUI drops an
        // empty view out of the tree along with any `task` attached to it, so
        // the load that would have ended `.empty` never started: a face that
        // wasn't already in memory — anyone on a second device, or anyone who
        // has just changed their picture, since a new picture is a new URL —
        // sat on the placeholder forever.
        //
        // Zero-sized so it can't affect what the caller laid out. The stack
        // takes its size from `content` exactly as the bare content did.
        ZStack {
            Color.clear
                .frame(width: 0, height: 0)
                .task(id: url) { await load() }

            content(phase)
        }
    }

    private func load() async {
        guard let url else {
            phase = .empty
            loadedURL = nil
            return
        }

        // Not already showing this person — either a fresh view whose seed
        // missed, or a row that's been handed someone else.
        if loadedURL != url || phase.image == nil {
            if let hit = AvatarCache.shared.cached(url) {
                // Switching between two people the cache holds shouldn't
                // flash a placeholder in between.
                phase = .success(Image(uiImage: hit))
                loadedURL = url
            } else {
                phase = .empty
                loadedURL = url

                let loaded = await AvatarCache.shared.image(for: url)

                // A slow load for someone we've since navigated away from
                // mustn't overwrite whoever is on screen now.
                guard loadedURL == url else { return }
                withTransaction(transaction) {
                    phase = loaded.map { .success(Image(uiImage: $0)) }
                        ?? .failure(URLError(.cannotDecodeContentData))
                }
            }
        }

        // Whatever ended up on screen may have come out of a cache, so it
        // could be a picture they've since replaced. Ask the server, and
        // swap only if it has something newer — the check is free when the
        // copy is recent, and a 304 the rest of the time.
        guard let refreshed = await AvatarCache.shared.revalidate(url),
              loadedURL == url else { return }

        withTransaction(transaction) { phase = .success(Image(uiImage: refreshed)) }
    }
}

// MARK: - Avatar

/// A person's profile image.
///
/// Firestore already stores each account's download URL on the user document,
/// so when a caller has a `User` it passes `urlString` and this goes straight
/// to `AsyncImage` — no Storage round-trip at all. Only callers that have just
/// a uid (a friend request row, say) fall back to resolving it, and that result
/// is memoised for the process so revisiting a screen doesn't re-resolve.
///
/// Previously every appearance cleared the image, awaited `downloadURL()`, then
/// loaded — which is why reopening a profile flashed blank, then a spinner,
/// then the photo. Loading through `CachedImage`, a face that's been seen once
/// is on screen the instant this is created.
struct RemoteAvatarView: View {
    let uid: String
    /// The download URL from the user document, when the caller has it.
    var urlString: String?
    var size: CGFloat = 150
    var fallbackSymbol = "person.circle"

    @State private var resolved: URL?
    @State private var didFailToResolve = false

    /// Process-wide uid -> URL memo for the resolve fallback.
    @MainActor
    private static var resolvedURLs: [String: URL] = [:]
    /// uids known to have no stored picture, so misses aren't retried.
    @MainActor
    private static var unavailable: Set<String> = []

    /// The picture a stored URL string points at, or `nil` when it's one of
    /// the backend's "no picture" markers.
    ///
    /// Kept as an alias because the friend profile draws the photo full-bleed
    /// rather than in a circle, so it can't go through this view — but it has
    /// to read the same markers, or it shows a broken image where this shows
    /// a placeholder.
    static func pictureURL(from urlString: String?) -> URL? {
        AvatarCache.pictureURL(from: urlString)
    }

    private var directURL: URL? {
        Self.pictureURL(from: urlString)
    }

    var body: some View {
        Group {
            if let vibe = CustomVibe(profileImageURL: urlString) {
                // A vibe picture draws live rather than as its still copy.
                HomemadeArtwork(vibe: vibe, animated: true)
            } else if let url = directURL ?? resolved {
                CachedImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure:
                        placeholder
                    case .empty:
                        ProgressView()
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .task(id: uid) { await resolveIfNeeded() }
    }

    private var placeholder: some View {
        // Always the plain, symmetric symbol. The `.badge.questionmark`
        // variant this used for "no picture" has its badge hanging off the
        // bottom-left, so scaled to fit a circle its ring sat up and to the
        // right of the avatar's frame and read as an off-centre photo.
        Image(systemName: fallbackSymbol)
            .resizable()
            .symbolRenderingMode(.hierarchical)
            .scaledToFit()
            .foregroundStyle(Color.wtmDarkBlue)
    }

    private func resolveIfNeeded() async {
        // Nothing to do when the caller handed us a usable URL.
        guard directURL == nil else { return }

        // A caller that supplied one of the backend's "no picture" markers has
        // told us there's nothing to fetch — going to Storage would just 404
        // on every appearance. Only resolve when no string was supplied at all.
        if let urlString, AvatarCache.isPlaceholder(urlString) {
            didFailToResolve = true
            return
        }

        if let memoised = Self.resolvedURLs[uid] {
            resolved = memoised
            return
        }
        if Self.unavailable.contains(uid) {
            didFailToResolve = true
            return
        }

        let reference = Storage.storage().reference()
            .child("profile images")
            .child("\(uid) - profile image.png")

        guard let url = try? await reference.downloadURL() else {
            // Remember the miss so we don't re-request on every appearance.
            Self.unavailable.insert(uid)
            didFailToResolve = true
            return
        }
        Self.resolvedURLs[uid] = url
        resolved = url
    }
}

// MARK: - Primary button

/// The full-width dark blue action button used across the rebuilt screens.
struct PrimaryActionButton: View {
    let title: String
    var background: Color = .wtmDarkBlue
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.wtmBold(20, relativeTo: .title3))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .frame(minHeight: WTMLayout.ctaHeight)
                .background(background)
                .clipShape(RoundedRectangle(cornerRadius: WTMLayout.cornerRadius))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Write your own

/// The "write your own..." row at the top of the status and reply lists.
///
/// Looks and behaves like the canned rows around it. The writing itself
/// happens in an alert the caller presents, so the list never changes under
/// you.
struct WriteYourOwnRow: View {
    let action: () -> Void

    /// Short enough to sit in a status pill and a notification banner whole.
    static let characterLimit = 25

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "pencil")
                    .font(.system(size: 16, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.wtmDarkBlue)
                Text("write your own...")
                    .font(.wtmBold(18, relativeTo: .body))
                    .foregroundStyle(Color.wtmDarkBlue)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.gray)
            }
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // A list starts a row's divider under its first text, which put
        // this one's after the pencil and left it shorter than the rows
        // below. Pinned to the row's leading edge so they all match.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}

// MARK: - Report / block

/// Report-or-block, shared by the friend detail and add-friend screens. Both
/// previously carried three near-identical nested UIAlertControllers.
struct ReportUserButton: View {
    let uid: String
    let name: String
    /// Called after a successful report or block so the caller can navigate away.
    let onFinished: () -> Void

    @State private var showBlockConfirm = false
    @State private var showReportConfirm = false
    @State private var showBlocked = false
    @State private var failureMessage: String?
    @State private var showFailure = false

    var body: some View {
        Menu {
            Button("report user", systemImage: "flag") { showReportConfirm = true }
            // Its own section, so the destructive one gets a divider above it.
            Section {
                Button("block user", systemImage: "hand.raised.slash", role: .destructive) { showBlockConfirm = true }
                    // The destructive role reddens the title, but the glyph inherits
                    // `plainToolbarSymbol()`'s `.tint(.primary)`, so override it here.
                    .tint(.red)
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .plainToolbarSymbol()
        .accessibilityLabel("user options")
        .wtmAlert(
            "block user",
            isPresented: $showBlockConfirm,
            message: "are you sure?\n\nany groups you are in with this person will NOT be deleted.\n\nthis action cannot be undone.",
            actions: [
                WTMAlertAction("block user", style: .destructivePrimary) { block() },
                WTMAlertAction("oops, cancel")
            ]
        )
        .wtmAlert(
            "report user",
            isPresented: $showReportConfirm,
            message: "are you sure? this action cannot be undone.",
            actions: [
                WTMAlertAction("report user", style: .destructivePrimary) { report() },
                WTMAlertAction("oops, cancel")
            ]
        )
        .wtmAlert(
            "user blocked",
            isPresented: $showBlocked,
            message: ExplicitMode.flair("you have successfully blocked this person.\n\nsorry they were mean to you or whatever.", "you have successfully blocked this person.\n\nsorry they were a dick to you or whatever."),
            actions: [WTMAlertAction("yeah, me too", style: .primary) { onFinished() }]
        )
        .wtmAlert("something went wrong", isPresented: $showFailure, message: failureMessage)
    }

    private func block() {
        Task {
            if await DatabaseManager.shared.blockUser(uidToBlock: uid) {
                showBlocked = true
            } else {
                failureMessage = "there was an error when blocking the user. please try again."
                showFailure = true
            }
        }
    }

    private func report() {
        Task {
            let date = Date().toString(dateFormat: "yyyy-MM-dd 'at' HH:mm:ss")
            if await ReportingManager.shared.reportUser(uid: uid, name: name, date: date) {
                onFinished()
            } else {
                failureMessage = "something went wrong when reporting the user. please try again."
                showFailure = true
            }
        }
    }
}

// MARK: - Alphabetical sectioning

/// One A–Z bucket of a long list, used to drive `sectionIndexLabel`.
struct IndexedSection<Item>: Identifiable {
    /// The index letter, or "#" for names that don't start with one.
    let id: String
    let items: [Item]
}

/// Buckets items by the first letter of `name` so a list can offer the
/// Contacts-style index scrubber. Names that don't begin with a letter land in
/// a trailing "#" section.
func alphabeticalSections<Item>(
    _ items: [Item],
    name: (Item) -> String
) -> [IndexedSection<Item>] {
    let buckets = Dictionary(grouping: items) { item -> String in
        // Fold diacritics so "Émile" indexes under E rather than getting its
        // own É section, which is what Contacts does.
        let folded = name(item)
            .trimmingCharacters(in: .whitespaces)
            .folding(options: [.diacriticInsensitive], locale: .current)
        guard let first = folded.first, first.isLetter else { return "#" }
        return String(first).uppercased()
    }

    return buckets
        .map { IndexedSection(id: $0.key, items: $0.value) }
        .sorted { lhs, rhs in
            // "#" sorts last so the alphabet reads normally.
            if lhs.id == "#" { return false }
            if rhs.id == "#" { return true }
            return lhs.id < rhs.id
        }
}

/// Header for an alphabetical section.
struct SectionLetterHeader: View {
    let letter: String

    var body: some View {
        Text(letter)
            .font(.wtmBold(13, relativeTo: .caption))
            .foregroundStyle(Color.wtmSecondaryLabel)
    }
}

// MARK: - Compact person row

/// A single-line person row for the long friend and member lists.
///
/// The status used to be spelled out on a second line under the name, but the
/// leading icon already encodes it — available, busy, do-not-disturb, blocked
/// and deleted each have their own glyph — so the subtitle was saying the same
/// thing twice and doubling the row height.
struct CompactPersonRow: View {
    let user: User
    /// What sits at the trailing edge. Rows that push a screen get a chevron;
    /// rows in a multi-select picker get a checkbox instead.
    var accessory: Accessory = .chevron

    enum Accessory {
        case chevron
        case checkbox(isOn: Bool)
        case none
    }

    private var isBlocked: Bool {
        ReportingManager.shared.userIsBlocked(theirUID: user.uid)
            || ReportingManager.shared.userBlockedYou(theirUID: user.uid)
    }

    var body: some View {
        HStack(spacing: 10) {
            statusIcon
                .frame(width: 24, height: 24)

            Text(user.uid == SecureStorage.uid ? "you" : user.name.lowercased())
                .font(.wtmBold(18, relativeTo: .body))
                .foregroundStyle(Color.wtmDarkBlue)
                .lineLimit(1)

            Spacer(minLength: 8)

            trailingAccessory
        }
        .frame(minHeight: 38)
        .contentShape(.rect)
        // The glyph carries the status, so say it out loud for VoiceOver.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(accessibilityTraits)
    }

    @ViewBuilder
    private var trailingAccessory: some View {
        switch accessory {
        case .chevron:
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
        case .checkbox(let isOn):
            SelectionCheckmark(isOn: isOn)
        case .none:
            EmptyView()
        }
    }

    private var accessibilityTraits: AccessibilityTraits {
        if case .checkbox(let isOn) = accessory, isOn {
            return [.isButton, .isSelected]
        }
        return .isButton
    }

    @ViewBuilder
    private var statusIcon: some View {
        Group {
            if user.name == "user deleted" {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .foregroundStyle(.gray)
            } else if isBlocked {
                Image(systemName: "hand.raised.slash")
                    .foregroundStyle(.red)
            } else if let status = Status(loaded: user.status) {
                Image(systemName: status.iconName)
                    .foregroundStyle(Color(status.iconColorName))
            } else {
                // A profile that hasn't arrived yet. Previously this fell
                // through `Status(stored:)` onto do-not-disturb, so every list
                // flashed a red "not available" on every load before settling.
                Image(systemName: "circle")
                    .foregroundStyle(.gray)
            }
        }
        .font(.system(size: 19, weight: .regular))
        .symbolRenderingMode(.hierarchical)
        // Swaps the placeholder for the real glyph as the status lands, rather
        // than having it pop in.
        .contentTransition(.symbolEffect(.replace))
        .animation(.easeInOut(duration: 0.25), value: user.status)
    }

    private var accessibilityDescription: String {
        let name = user.uid == SecureStorage.uid ? "you" : user.name.lowercased()
        if user.name == "user deleted" { return "\(name), no status available" }
        if isBlocked { return "\(name), blocked" }
        guard let status = Status(loaded: user.status) else { return "\(name), loading status" }
        return "\(name), \(status.rawValue)"
    }
}

// MARK: - Toolbar tinting

extension View {
    /// Draws a bar button's symbol monochrome instead of in the app's blue.
    ///
    /// Toolbar buttons take their symbol colour from the inherited tint, and
    /// every navigation stack here sets that to `.wtmDarkBlue` — which is right
    /// for back chevrons and controls, but made every bar glyph blue where the
    /// system draws them in the label colour.
    ///
    /// Not for `.glassProminent` buttons: there the tint is the button's fill,
    /// and those are meant to be blue.
    func plainToolbarSymbol() -> some View {
        tint(.primary)
    }
}

// MARK: - Selection checkmark

/// The tick a multi-select row is marked with.
///
/// Drawn in palette mode rather than as a plain filled symbol: left to
/// itself, `checkmark.circle.fill` knocks the tick out of the circle and lets
/// whatever is behind show through, which on a dark page is a dark tick on a
/// pale blue disc. Naming both layers puts a white tick on a blue disc in
/// either appearance.
struct SelectionCheckmark: View {
    let isOn: Bool
    var size: CGFloat = 21

    var body: some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
            .font(.system(size: size, weight: .regular))
            .symbolRenderingMode(isOn ? .palette : .monochrome)
            .foregroundStyle(isOn ? .white : Color.wtmSecondaryLabel, Color.wtmDarkBlue)
    }
}

// MARK: - Profile banner placeholder

/// What a profile banner shows while the picture loads, and when there isn't
/// one: the app's blue running from the top of the display and dissolving
/// into the page.
///
/// No glyph. A person symbol blown up to banner size sat directly behind the
/// name and read as a rendering fault rather than as a placeholder — and
/// because it was also what showed for the second before a photo arrived,
/// every profile flashed it on the way in.
///
/// Everything laid over a profile banner: an even dim, extra darkening where
/// the caption sits, and the dissolve into the page.
///
/// Drawn at all times, over whatever the banner is showing. The dim and the
/// fade used to be applied to the photograph and a second set baked into the
/// placeholder, so the moment a picture arrived the gradient itself changed
/// shape underfoot. Keeping one copy of it, permanently, means a picture
/// landing only changes what's behind it.
struct ProfileBannerTreatment: View {
    var dim: Double = 0.35

    var body: some View {
        ZStack {
            // Heavy, because profile photos range from nearly black to
            // wide-open midday sky and the floor has to be dark enough for
            // the brightest of them.
            Color.black.opacity(dim)

            // Extra darkening in the band the caption occupies. Several
            // stops rather than two: a straight ramp over this distance
            // bands visibly.
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.25), location: 0),
                    .init(color: .black.opacity(0.08), location: 0.25),
                    .init(color: .black.opacity(0.3), location: 0.45),
                    .init(color: .black.opacity(0.38), location: 0.62),
                    .init(color: .black.opacity(0.2), location: 0.8)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            BannerFade.gradient
        }
    }
}

// MARK: - Prominent bar button

/// The filled blue bar button a screen's primary action gets.
///
/// The glyph is pinned to white rather than left to the button style to
/// decide. Left alone the style picks a dark glyph to sit on a pale fill, so
/// the same button that reads as white-on-blue in one appearance came out
/// near-black on pale blue in the other.
///
/// The fill is `darkBlueOnLight`: the deep navy in the light appearance and
/// the mid blue in the dark one, matching the blue the rest of the chrome uses.
struct ProminentToolbarButton: View {
    let systemImage: String
    /// Spoken by VoiceOver in place of the symbol's name.
    let label: String
    /// The fill. Has to stay dark in both appearances, or the white glyph
    /// washes out.
    var tint: Color = .wtmDarkBlue
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .foregroundStyle(.white)
        }
        .buttonStyle(.glassProminent)
        .tint(tint)
        .accessibilityLabel(label)
    }
}

// MARK: - Artwork dimming

extension View {
    /// The uniform dim laid over activity artwork that white text sits on.
    ///
    /// One lever for all three places the artwork appears — the activity
    /// picker, the requests list and a request's header — so they can't drift
    /// apart. It needs to be this heavy because the photos range from nearly
    /// black to wide-open midday sky, and the floor has to be dark enough for
    /// the brightest of them. Callers still add a gradient where their text
    /// actually sits; this is the base, not the whole job.
    func dimmedArtwork(_ opacity: Double = 0.5) -> some View {
        overlay { Color.black.opacity(opacity) }
    }

}

// MARK: - Activity artwork

/// The artwork behind a received bored request, looked up from the activity
/// string stored on it.
///
/// A request can come from a newer version of the app, with an activity this
/// build has never heard of. The caption is written from the raw string, so it
/// still reads correctly. Only the image would be missing, so those requests
/// get a plain card rather than borrowing some other activity's photo.
struct ActivityArtwork: View {
    let activity: String
    /// Set for a homemade request, whose picture lives in Storage rather
    /// than the asset catalogue. `nil` draws the activity's bundled image.
    var customImageURL: String?
    var isCustom = false
    /// The homemade request's colour theme, for when it has no picture.
    var vibe: CustomVibe = .purple

    var body: some View {
        if isCustom {
            // Purple until the photo lands, and for good if there isn't one,
            // so a homemade request always reads as one.
            CachedImage(url: customImageURL.flatMap { $0.hasPrefix("https://") ? URL(string: $0) : nil }) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .scaledToFill()
                        .accessibilityHidden(true)
                } else {
                    HomemadeArtwork(vibe: vibe, animated: true)
                }
            }
        } else if let mood = NotificationTitle(rawValue: activity) {
            // Decorative, so VoiceOver doesn't read the asset name ("sexy",
            // "drugs") off a request that's hidden behind explicit mode.
            Image(decorative: mood.imageName)
                .resizable()
                .scaledToFill()
        } else {
            Color.wtmSecondaryBackground
        }
    }
}

// MARK: - Homemade artwork

/// The gradient behind anything homemade: the "make your own" tile, the
/// composer's preview with no picture, and a custom request sent without one.
///
/// Built from the vibe's pinned colours so white type holds on it in both
/// appearances. `animated` drifts the middle of the mesh around; it's on
/// wherever a vibe is shown live (requests, vibe profile pictures) and always
/// off for anyone with Reduce Motion on.
struct HomemadeArtwork: View {
    var vibe: CustomVibe = .purple
    var animated = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if animated && !reduceMotion {
                TimelineView(.animation) { context in
                    mesh(at: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                mesh(at: 0)
            }
        }
        .accessibilityHidden(true)
    }

    private func mesh(at time: Double) -> MeshGradient {
        // Slow, out-of-step sines on each moving point, so the drift never
        // visibly loops.
        let centerX = Float(0.5 + 0.2 * sin(time * 0.6))
        let centerY = Float(0.5 + 0.2 * cos(time * 0.8))
        let edge = Float(0.5 + 0.15 * sin(time * 0.45))

        let deep = vibe.deep
        let vivid = vibe.vivid
        let shadow = vibe.shadow

        return MeshGradient(
            width: 3,
            height: 3,
            points: [
                [0, 0], [edge, 0], [1, 0],
                [0, 1 - edge], [centerX, centerY], [1, edge],
                [0, 1], [1 - edge, 1], [1, 1]
            ],
            colors: [
                shadow, deep, vivid,
                deep, vivid, shadow,
                vivid, shadow, deep
            ]
        )
    }
}

// MARK: - Vibe profile pictures

extension CustomVibe {
    /// Marks a profile picture's URL as a vibe rather than a photo.
    ///
    /// A fragment, so it never reaches the server: older builds, the backend
    /// and the notification extensions all fetch the still copy that was
    /// uploaded alongside it, while this build spots the tag and draws the
    /// live gradient instead. Riding on the URL means it reaches every place
    /// an avatar is shown without a new field to copy around.
    private static let urlTag = "#vibe="

    /// The vibe a stored profile picture URL was tagged with, if any.
    init?(profileImageURL: String?) {
        guard let profileImageURL,
              let range = profileImageURL.range(of: Self.urlTag, options: .backwards) else { return nil }
        self.init(rawValue: String(profileImageURL[range.upperBound...]))
    }

    /// The download URL with this vibe's tag on the end.
    func tagging(_ url: String) -> String {
        url + Self.urlTag + rawValue
    }
}

extension CustomVibe {
    /// The asset family the colours come from, e.g. "Purple" for
    /// `darkPurpleOnLight` and `lightPurpleOnLight`.
    private var family: String {
        switch self {
        case .purple: "Purple"
        case .blue: "Blue"
        case .green: "Green"
        case .red: "Red"
        case .brown: "Brown"
        case .yellow: "Yellow"
        }
    }

    /// How far the light appearance's dark shade gets pulled toward black.
    /// The green and yellow ones are too bright to carry text on the grey
    /// page (about 2.4:1 and 1.6:1); darkened like this they clear 4.5:1.
    private var darkening: CGFloat {
        switch self {
        case .green: 0.35
        case .yellow: 0.5
        default: 0
        }
    }

    /// The highlight colour on the page: text, rings and the caret. The dark
    /// shade in the light appearance and the bright one in the dark, like
    /// every `dark...OnLight` asset, so it reads on the page either way.
    var accent: Color {
        let name = "dark\(family)OnLight"
        let darkening = darkening
        return Color(uiColor: UIColor { traits in
            let resolved = (UIColor(named: name) ?? .tintColor).resolvedColor(with: traits)
            return traits.userInterfaceStyle == .dark ? resolved : resolved.towardBlack(darkening)
        })
    }

    /// The dark end of the gradient, pinned to the light appearance so white
    /// type holds on it, and so a white glyph holds on a button filled with
    /// it.
    var deep: Color {
        Color(uiColor: Self.pinnedLight("dark\(family)OnLight").towardBlack(darkening))
    }

    /// The bright middle of the gradient.
    var vivid: Color {
        Color(uiColor: Self.pinnedLight("light\(family)OnLight"))
    }

    /// The darkest corners: navy for most, the family's own deep shade taken
    /// further down for blue, which is navy already.
    var shadow: Color {
        let navy = Self.pinnedLight("darkBlueOnLight")
        return Color(uiColor: self == .blue ? navy.towardBlack(0.45) : navy)
    }

    private static func pinnedLight(_ name: String) -> UIColor {
        (UIColor(named: name) ?? .tintColor)
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
    }
}

private extension UIColor {
    /// Scales each channel down by `amount`, 0 leaving it alone.
    func towardBlack(_ amount: CGFloat) -> UIColor {
        guard amount > 0 else { return self }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return self }
        let keep = 1 - amount
        return UIColor(red: red * keep, green: green * keep, blue: blue * keep, alpha: alpha)
    }
}

// MARK: - Flow layout

/// Lays its children out left to right, starting a new line whenever the
/// next one wouldn't fit, like words in a paragraph. Each child keeps its
/// own size.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, maxWidth: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(subviews, maxWidth: bounds.width).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(_ subviews: Subviews, maxWidth: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + lineHeight))
    }
}

// MARK: - Banner fade

/// The page colour laid over a banner, dissolving it into the page it sits
/// on.
///
/// The ramp is deliberately uneven — barely moving through the top half,
/// where the caption sits, and doing most of its travelling in the last
/// third. Easing in slowly and finishing fast reads as a blend; an even ramp
/// shows a visible seam where it starts.
enum BannerFade {
    static let gradient = LinearGradient(
        stops: [
            .init(color: Color.wtmBackground.opacity(0), location: 0),
            .init(color: Color.wtmBackground.opacity(0.05), location: 0.22),
            .init(color: Color.wtmBackground.opacity(0.14), location: 0.42),
            .init(color: Color.wtmBackground.opacity(0.3), location: 0.58),
            .init(color: Color.wtmBackground.opacity(0.58), location: 0.74),
            .init(color: Color.wtmBackground.opacity(0.86), location: 0.88),
            .init(color: Color.wtmBackground, location: 1)
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

// MARK: - Status parsing

extension Status {
    /// Firestore stores the status as a free-form string; anything unexpected
    /// is treated as do-not-disturb, which is how the old controllers' if/else
    /// chains behaved.
    init(stored: String) {
        self = Status(rawValue: stored) ?? .doNotDisturb
    }

    /// The stored status, or `nil` when there isn't one to show yet.
    ///
    /// Use this anywhere a missing status has a sensible neutral rendering.
    /// `init(stored:)` folds everything unrecognised onto do-not-disturb, which
    /// is a fair reading of a value that's present but unexpected — but an
    /// empty string only means the profile hasn't loaded, and drawing that as
    /// "not available" is an assertion about someone that isn't true.
    init?(loaded stored: String) {
        self.init(rawValue: stored.trimmingCharacters(in: .whitespaces))
    }
}




// MARK: - Explicit content

/// Someone else's words, hidden behind "tap to reveal" when they're explicit
/// and you have explicit mode off.
///
/// `content` draws the text it's handed — the real words, or the placeholder
/// while they're hidden — so the hidden state keeps the look of wherever it
/// sits. Tapping the placeholder asks whether to show it just this once or
/// turn explicit mode on for good.
struct ExplicitGate<Content: View>: View {
    let text: String
    @ViewBuilder let content: (String) -> Content

    @AppStorage(ExplicitMode.defaultsKey) private var explicitOn = false
    @State private var revealedOnce = false
    @State private var showPrompt = false
    @State private var enableFailed = false

    private var isHidden: Bool {
        !explicitOn && !revealedOnce && ExplicitMode.isExplicit(text)
    }

    var body: some View {
        gated
            // "Just this once" covers the words that were revealed, not
            // whatever this row says next, so new text starts hidden again.
            .onChange(of: text) { revealedOnce = false }
    }

    @ViewBuilder
    private var gated: some View {
        if isHidden {
            Button {
                showPrompt = true
            } label: {
                content(ExplicitMode.placeholder)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("explicit content hidden")
            .accessibilityHint("shows options for revealing it")
            .wtmAlert(
                "explicit content",
                isPresented: $showPrompt,
                message: "this has some words you've chosen not to see.",
                actions: [
                    WTMAlertAction("show just this once", style: .primary) {
                        withAnimation(.snappy) { revealedOnce = true }
                    },
                    WTMAlertAction("turn on explicit mode") { enableExplicitMode() },
                    WTMAlertAction("cancel")
                ]
            )
            .wtmAlert(
                "couldn't save",
                isPresented: $enableFailed,
                message: "we couldn't turn on explicit mode. please try again."
            )
        } else {
            content(text)
        }
    }

    private func enableExplicitMode() {
        Task {
            do {
                // `explicitOn` follows the stored value, so this view and every
                // other gate open up by themselves once it's saved.
                try await ExplicitMode.set(true)
            } catch {
                Log.database.error("Failed to turn on explicit mode: \(error.localizedDescription, privacy: .public)")
                enableFailed = true
            }
        }
    }
}
