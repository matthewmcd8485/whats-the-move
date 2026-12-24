//
//  RequestsTabView.swift
//  wtm?
//
//  The "requests" tab: open bored requests, the responses to one, and
//  picking your own response. Replaces BoredRequestsViewController,
//  BoredRequestResponseViewController and ChangeResponseViewController.
//

import SwiftUI
import FirebaseFirestore

// MARK: - Routes

/// Routes carry identifiers rather than models. `BoredRequest` and
/// `FriendGroup` aren't Hashable, and making them so would mean giving `User` a
/// `hash(into:)` consistent with its existing `==` — which compares phone
/// numbers only. Keying off the request id and looking the pair back up avoids
/// putting that oddity on a navigation path.
enum RequestsTabRoute: Hashable {
    /// `notifiedResponse` is set only when a notification's response button got
    /// here first, so the detail screen can show that answer before Firestore
    /// has confirmed it.
    case detail(requestID: String, notifiedResponse: BoredResponseChoice? = nil)
    case friendDetail(uid: String, name: String)
    case verify(phoneNumber: String)
    /// A group, opened from the profile of someone who's in it.
    case group(groupID: String)
}

extension RequestsTabRoute: NavigationRoute {
    /// A request is the same screen whatever answer came with it, and a
    /// profile is the same screen whatever name it was opened under.
    func showsSameScreen(as other: RequestsTabRoute) -> Bool {
        switch (self, other) {
        case (.detail(let a, _), .detail(let b, _)): a == b
        case (.friendDetail(let a, _), .friendDetail(let b, _)): a == b
        default: self == other
        }
    }
}

// MARK: - Root

struct RequestsTabView: View {
    @State private var model = OpenRequestsModel()
    @State private var path: [RequestsTabRoute] = []
    @Environment(DeepLinkRouter.self) private var deepLinks
    @Environment(\.explicitMode) private var explicit
    /// A hidden explicit-only request that was just tapped, while asking
    /// whether to turn explicit mode on or pass on it.
    @State private var gatedItem: OpenRequestsModel.Item?

    var body: some View {
        NavigationStack(path: $path) {
            OpenRequestsView(
                model: model,
                onSelect: { open($0) }
            )
            .navigationDestination(for: RequestsTabRoute.self) { route in
                destination(for: route)
            }
        }
        .tint(.wtmDarkBlue)
        .task(id: deepLinks.boredRequest) { await openNotifiedRequest() }
        .explicitRequestGate(item: $gatedItem) { path.navigate(to: .detail(requestID: $0.id)) }
    }

    /// Opens a request, unless it's explicit-only and you have explicit mode
    /// off, in which case it asks first. Both ways in (the list and a push)
    /// come through here, so neither can skip the question.
    private func open(_ item: OpenRequestsModel.Item, notifiedResponse: BoredResponseChoice? = nil) {
        let presentation = RequestPresentation(group: item.group, request: item.request, explicit: explicit)
        guard !presentation.isHidden else {
            gatedItem = item
            return
        }
        path.navigate(to: .detail(requestID: item.id, notifiedResponse: notifiedResponse))
    }

    /// Opens the request a notification pointed at.
    ///
    /// The list may not have loaded yet — tapping a push launches the app
    /// straight into this — so fetch before concluding the request isn't there.
    private func openNotifiedRequest() async {
        guard let target = deepLinks.boredRequest else { return }

        if !model.items.contains(where: { $0.id == target.requestID }) {
            await model.load()
        }

        // Found or not, the link has been acted on. Leaving it set would push
        // the same request again on every return to this tab.
        deepLinks.clearBoredRequest()

        guard let item = model.items.first(where: { $0.id == target.requestID }) else {
            Log.push.info("the request a notification pointed at is no longer open")
            return
        }

        // Clears the stack rather than appending to it: a second push
        // shouldn't stack requests on top of each other.
        path = []
        open(item, notifiedResponse: target.chosenResponse)
    }

    @ViewBuilder
    private func destination(for route: RequestsTabRoute) -> some View {
        switch route {
        case .detail(let requestID, let notifiedResponse):
            if let item = model.items.first(where: { $0.id == requestID }) {
                RequestDetailView(
                    group: item.group,
                    request: item.request,
                    notifiedResponse: notifiedResponse,
                    onOpenFriend: { path.navigate(to: .friendDetail(uid: $0.uid, name: $0.name)) },
                    onOpenStranger: { path.navigate(to: .verify(phoneNumber: $0.phoneNumber)) },
                    // Popped before the item goes, so this destination isn't
                    // rebuilt against a request that no longer exists.
                    onExpired: {
                        path.removeAll()
                        model.remove(requestID: requestID)
                    },
                    onExtended: { model.updateExpiry(requestID: requestID, to: $0) }
                )
            }
        case .friendDetail(let uid, let name):
            FriendDetailView(
                uid: uid,
                name: name,
                openRequests: model,
                onOpenRequest: { path.navigate(to: .detail(requestID: $0.id)) },
                onOpenGroup: { path.navigate(to: .group(groupID: $0.groupID)) }
            )
        case .verify(let phoneNumber):
            FriendVerifyView(phoneNumber: phoneNumber, onFinished: { path.removeLast() })
        case .group(let groupID):
            GroupDetailView(
                groupID: groupID,
                openRequests: model,
                onOpenRequest: { path.navigate(to: .detail(requestID: $0.id)) },
                onOpenFriend: { path.navigate(to: .friendDetail(uid: $0.uid, name: $0.name)) },
                onOpenStranger: { path.navigate(to: .verify(phoneNumber: $0.phoneNumber)) }
            )
        }
    }
}

// MARK: - Explicit gate

/// Stands between an explicit-only request and someone with explicit mode off:
/// rather than opening it, asks whether to turn explicit mode on or pass on it.
/// Shared by everywhere a request can be opened from, so none of them can skip
/// the question.
private struct ExplicitRequestGate: ViewModifier {
    /// The hidden request that was tapped, while the question is up.
    @Binding var item: OpenRequestsModel.Item?
    /// Opens the request, once explicit mode is on.
    let onOpen: (OpenRequestsModel.Item) -> Void

    @State private var notice: (title: String, message: String)?
    @State private var showNotice = false

    func body(content: Content) -> some View {
        content
            .wtmAlert(
                "something naughty",
                item: $item,
                message: { item in
                    "\(item.request.initiatedBy.lowercased()) sent you something that's explicit mode only.\n\nturn it on to see what they're up to, or pass and send them a little something back."
                },
                actions: { item in
                    [
                        WTMAlertAction("turn on explicit mode", style: .primary) { enableExplicitMode(thenOpen: item) },
                        WTMAlertAction("not my thing", systemImage: BoredResponseCategory.optedOut.compactIconName, color: BoredResponseCategory.optedOut.color) {
                            optOut(of: item)
                        },
                        WTMAlertAction("cancel")
                    ]
                }
            )
            .wtmAlert(notice?.title ?? "", isPresented: $showNotice, message: notice?.message)
    }

    private func enableExplicitMode(thenOpen item: OpenRequestsModel.Item) {
        Task {
            do {
                try await ExplicitMode.set(true)
                // Done before opening, so the request screen loads you as
                // "no response" rather than still opted out.
                await clearOptOut(on: item)
                onOpen(item)
            } catch {
                Log.database.error("Failed to turn on explicit mode: \(error.localizedDescription, privacy: .public)")
                notify("couldn't save", "we couldn't turn on explicit mode. please try again.")
            }
        }
    }

    /// If you'd passed on this request before turning explicit mode on, takes
    /// that answer back. Any other answer is left alone. A failure here isn't
    /// worth stopping for: the worst case is the old "opted out" still showing.
    private func clearOptOut(on item: OpenRequestsModel.Item) async {
        guard let uid = SecureStorage.uid else { return }
        do {
            let data = try await DatabaseManager.shared.downloadBoredRequestResponses(requestID: item.request.requestID)
            guard data[FirestoreKeys.BoredRequest.availabilityField(forUID: uid)] as? String == BoredResponseCategory.optedOut.rawValue else { return }
            try await DatabaseManager.shared.clearBoredRequestResponse(requestID: item.request.requestID, uid: uid)
        } catch {
            Log.database.error("couldn't clear opt-out: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Passes on the request without opening it. Answers it as `optedOut`
    /// with one of the canned comebacks, which the server relays to the
    /// sender only.
    private func optOut(of item: OpenRequestsModel.Item) {
        guard let uid = SecureStorage.uid else { return }
        let comeback = BoredResponseCategory.optOutMessages.randomElement() ?? "you must think you're so cool"
        Task {
            do {
                try await DatabaseManager.shared.updateBoredRequestResponse(
                    requestID: item.request.requestID,
                    uid: uid,
                    status: BoredResponseCategory.optedOut.rawValue,
                    substatus: comeback
                )
                notify("you'll sit this one out", "we let \(item.request.initiatedBy.lowercased()) know:\n\n\"\(comeback)\"")
            } catch {
                Log.database.error("error passing on explicit request: \(error.localizedDescription, privacy: .public)")
                notify("couldn't send", "there was a problem passing on this request. please try again.")
            }
        }
    }

    private func notify(_ title: String, _ message: String) {
        notice = (title, message)
        showNotice = true
    }
}

extension View {
    /// Puts up the explicit-mode question while `item` is set, and calls
    /// `onOpen` with it if explicit mode gets turned on.
    func explicitRequestGate(
        item: Binding<OpenRequestsModel.Item?>,
        onOpen: @escaping (OpenRequestsModel.Item) -> Void
    ) -> some View {
        modifier(ExplicitRequestGate(item: item, onOpen: onOpen))
    }
}

// MARK: - Requests on a profile

/// The open requests a friend or group is part of, as cards under a small
/// heading. Draws nothing at all when there aren't any.
struct ActiveRequestsSection: View {
    @Environment(\.explicitMode) private var explicit
    let items: [OpenRequestsModel.Item]
    var onOpen: (OpenRequestsModel.Item) -> Void

    @State private var gatedItem: OpenRequestsModel.Item?

    var body: some View {
        Group {
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("open requests")
                        .font(.wtmBold(13, relativeTo: .caption))
                        .foregroundStyle(Color.wtmSecondaryLabel)
                        .padding(.leading, 4)
                        .accessibilityAddTraits(.isHeader)

                    ForEach(items) { item in
                        Button {
                            open(item)
                        } label: {
                            RequestCardView(group: item.group, request: item.request)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .explicitRequestGate(item: $gatedItem, onOpen: onOpen)
    }

    private func open(_ item: OpenRequestsModel.Item) {
        let presentation = RequestPresentation(group: item.group, request: item.request, explicit: explicit)
        guard !presentation.isHidden else {
            gatedItem = item
            return
        }
        onOpen(item)
    }
}

// MARK: - Open requests list

@Observable
@MainActor
final class OpenRequestsModel {
    /// A request paired with the group it belongs to.
    struct Item: Identifiable {
        let group: FriendGroup
        var request: BoredRequest
        var id: String { request.requestID }
    }

    var items: [Item] = []
    var isLoading = true

    func load() async {
        defer { isLoading = false }
        guard let uid = SecureStorage.uid else { return }

        do {
            // Two queries regardless of how many groups there are. Requests
            // used to be fetched one group at a time — and because every 1:1
            // request creates a lasting two-person "direct" group, that count
            // grew by one per friend ever pinged. The groups are still loaded,
            // because a request is titled and captioned from the group it
            // belongs to.
            async let groupsFetch = DatabaseManager.shared.downloadAllGroups(uid: uid)
            async let requestsFetch = DatabaseManager.shared.downloadBoredRequests(
                forUID: uid,
                expiringAfter: Timestamp(date: Date())
            )

            let (groups, requests) = try await (groupsFetch, requestsFetch)

            // Index the groups so pairing is a lookup rather than the old
            // nested loop over both collections.
            let groupsByID = Dictionary(
                groups.map { ($0.groupID, $0) },
                uniquingKeysWith: { first, _ in first }
            )

            items = requests
                // The query already excludes expired requests, but Firestore
                // will serve this read from its cache when the network is
                // unreachable — and a cached answer was filtered against
                // whatever "now" meant when it was cached.
                .filter { !$0.hasExpired }
                .compactMap { request in
                    groupsByID[request.groupID].map { Item(group: $0, request: request) }
                }
                .sorted { $0.request.postedTime > $1.request.postedTime }
        } catch {
            Log.database.error("error loading bored requests: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The open requests someone is part of: any whose group they're in.
    func items(including uid: String) -> [Item] {
        items.filter { ($0.group.people ?? []).contains(uid) }
    }

    /// The open requests sent to one group.
    func items(inGroup groupID: String) -> [Item] {
        items.filter { $0.request.groupID == groupID }
    }

    /// Drops a request the sender has just ended, so the list reflects it
    /// without waiting on a refetch.
    func remove(requestID: String) {
        items.removeAll { $0.id == requestID }
    }

    /// Records a request's new expiry after the sender extends it, so the card
    /// and the request's own header show the new time straight away.
    func updateExpiry(requestID: String, to newExpiry: Date) {
        guard let index = items.firstIndex(where: { $0.id == requestID }) else { return }
        items[index].request.expiresAt = newExpiry
    }
}

struct OpenRequestsView: View {
    @Environment(\.explicitMode) private var explicit
    let model: OpenRequestsModel
    var onSelect: (OpenRequestsModel.Item) -> Void = { _ in }

    var body: some View {
        ScreenScaffold(title: "requests", subtitle: (explicit ? "your friends are bored, and somehow you're the best they've got." : "your friends are bored. fix that!"), scrolls: false) {
            content
        }
        .task { await model.load() }
        .refreshable { await model.load() }
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading {
            CenteredMessage(text: "loading...", color: .wtmDarkBlue)
        } else if model.items.isEmpty {
            CenteredMessage(
                text: (explicit ? "no one is bored right now.\n\nor they're all hanging out without you. who's to say." : "no one is bored right now.\n\nenjoy the peace and quiet, i guess."),
                font: .wtmRegular(18, relativeTo: .body)
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(model.items) { item in
                        Button {
                            onSelect(item)
                        } label: {
                            RequestCardView(group: item.group, request: item.request)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
        }
    }
}

/// How a request is titled, which works differently for a direct one.
///
/// A direct group's stored `name` isn't anything a person chose — it's the
/// literal "direct" — and the request document records only the *sender's*
/// name. So a direct request read as your own name on the ones you sent, and as
/// "direct" anywhere the group name was used. Both ends should name the person
/// on the *other* end of it, with a charm saying which way it went.
@MainActor
struct RequestPresentation {
    let title: String
    /// "direct to you" / "direct to them". `nil` for a group request, which
    /// needs no explaining.
    let directionCharm: String?
    /// The line under the title: who wants what.
    let detail: String
    /// Whether you sent this one, which decides both which way a direct
    /// request reads and whether the expire button is yours to press.
    let isMine: Bool
    /// An explicit-only request someone else sent you while you have explicit
    /// mode off: blurred, captioned as "something naughty", and behind a
    /// prompt until you opt in or pass on it. Never your own, since you know
    /// what you sent.
    let isHidden: Bool
    /// Drink, drugs, sexy time or anything homemade, whoever's looking. Gets
    /// the "explicit only" pill on its card.
    let isExplicitOnly: Bool

    /// `explicit` is the viewer's explicit mode setting: with it off, an
    /// explicit-only activity reads as `NotificationTitle.censoredPhrase`.
    init(group: FriendGroup, request: BoredRequest, explicit: Bool) {
        isMine = request.isMine
        isExplicitOnly = request.isExplicitOnly
        isHidden = !isMine && !explicit && request.isExplicitOnly
        let activity = isHidden ? NotificationTitle.censoredPhrase : request.activity

        guard group.isDirectGroup else {
            title = group.name
            directionCharm = nil
            detail = "\(request.initiatedBy) \(activity)"
            return
        }

        guard isMine else {
            // The title is already the sender's name, so repeating it in the
            // line beneath would just read "jane doe / jane doe is hungry".
            detail = activity
            title = request.initiatedBy
            directionCharm = "direct to you"
            return
        }

        // On one you sent, the title is the person it went *to* — which left
        // the activity with no subject at all ("is hungry"). Naming yourself
        // here matches how a group request reads.
        detail = "\(request.initiatedBy) \(activity)"

        // I sent it, so the other member of the pair is who it's addressed to.
        let otherUID = (group.people ?? []).first { $0 != SecureStorage.uid }
        title = otherUID.flatMap { LocalCacheManager.shared.cachedName(forUID: $0) } ?? "your friend"
        directionCharm = "direct to them"
    }
}

/// A small pill under a title on the artwork, e.g. which way a direct request
/// was sent.
struct RequestCharm: View {
    let text: String
    /// Outline only, so it doesn't read as heavier than the words beside it.
    var systemImage: String?
    /// A solid fill in place of the frosted white, for a charm that has to
    /// stand out from the others.
    var fill: Color?

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.wtmBold(11, relativeTo: .caption2))
        }
        .lineLimit(1)
        .fixedSize()
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(fill ?? .white.opacity(0.22), in: .capsule)
        .overlay {
            Capsule().strokeBorder(.white.opacity(fill == nil ? 0.35 : 0), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Marks a request the sender flagged with "this is important": white on
/// orange, so it jumps out from the frosted charms beside it. The triangle
/// matches the toggle it was set with.
struct ImportantCharm: View {
    var body: some View {
        RequestCharm(text: "important", systemImage: "exclamationmark.triangle", fill: .wtmImportantOrange)
    }
}

/// Every charm a request carries, wrapping onto a second line rather than
/// squeezing four pills into one.
struct RequestCharms: View {
    let request: BoredRequest
    let presentation: RequestPresentation
    /// The request header leaves "explicit only" off; it says so already.
    var showsExplicitOnly = true

    var hasAny: Bool {
        request.isTimeSensitive || request.isCustom || presentation.directionCharm != nil
            || (showsExplicitOnly && presentation.isExplicitOnly)
    }

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            if request.isTimeSensitive {
                ImportantCharm()
            }
            if request.isCustom {
                HomemadeCharm()
            }
            if let charm = presentation.directionCharm {
                RequestCharm(text: charm)
            }
            if showsExplicitOnly && presentation.isExplicitOnly {
                ExplicitOnlyCharm()
            }
        }
    }
}

/// Marks a request the sender made from scratch rather than picking off the
/// list, with the same wand as the "make your own" tile.
struct HomemadeCharm: View {
    var body: some View {
        RequestCharm(text: "custom", systemImage: "wand.and.stars")
    }
}

/// Marks an explicit-only request on its card: white on red so it reads as a
/// warning. The fill is pure red in light mode, which swallowed the dark red
/// text it used to have, so the text is white in both appearances.
struct ExplicitOnlyCharm: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.bubble")
                .font(.system(size: 11, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
            Text("explicit only")
                .font(.wtmBold(12, relativeTo: .caption2))
        }
        .lineLimit(1)
        .fixedSize()
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color("lightRedOnLight"), in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("explicit only")
    }
}

/// The artwork card `BoredRequestTableViewCell` used to draw.
struct RequestCardView: View {
    @Environment(\.explicitMode) private var explicit
    let group: FriendGroup
    let request: BoredRequest

    private var presentation: RequestPresentation {
        RequestPresentation(group: group, request: request, explicit: explicit)
    }

    var body: some View {
        // The text drives the height, with the artwork behind it, so a
        // second row of charms or a long homemade activity grows the card
        // instead of running into the lines below. 150pt is still the floor.
        //
        // The artwork sits in a clear layer's overlay: a bare `scaledToFill`
        // image reports the size it grew to, which used to lay the scrim and
        // the text out past the visible card.
        VStack(alignment: .leading, spacing: 5) {
            Text(presentation.title.lowercased())
                .font(.wtmBold(24, relativeTo: .title2))
                .lineLimit(1)

            let charms = RequestCharms(request: request, presentation: presentation)
            if charms.hasAny {
                charms
            }

            Spacer(minLength: 14)

            VStack(alignment: .leading, spacing: 1) {
                Text(presentation.detail.lowercased())
                    .font(.wtmRegular(15, relativeTo: .subheadline))
                    .fixedSize(horizontal: false, vertical: true)
                Text("expires at \(request.expiresAt.toString(dateFormat: "h:mm a"))")
                    .font(.wtmThin(13, relativeTo: .footnote))
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background {
            Color.clear
                .overlay {
                    ActivityArtwork(activity: request.activity, customImageURL: request.imageURL, isCustom: request.isCustom, vibe: request.vibe ?? .purple)
                        .blur(radius: presentation.isHidden ? 24 : 0, opaque: true)
                }
                .clipped()
                .dimmedArtwork()
                .overlay {
                    // On top of the uniform dim, a little extra at the two
                    // edges where the text sits. Several stops so the ramp
                    // doesn't band.
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.3), location: 0),
                            .init(color: .black.opacity(0.08), location: 0.3),
                            .init(color: .black.opacity(0.08), location: 0.55),
                            .init(color: .black.opacity(0.28), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
        }
            .clipShape(RoundedRectangle(cornerRadius: WTMLayout.cornerRadius))
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
    }
}

// MARK: - Request detail

@Observable
@MainActor
final class RequestDetailModel {
    var people: [BoredRequestUser] = []
    var isLoading = true
    var failed = false

    func load(
        group: FriendGroup,
        request: BoredRequest,
        notifiedResponse: BoredResponseChoice? = nil
    ) async {
        defer { isLoading = false }
        let uids = group.people ?? []
        guard !uids.isEmpty else { return }

        // Reads every member concurrently by document id. One shared helper
        // rather than a task group spelled out here, and one that can't return
        // two documents for the same person.
        let users = await DatabaseManager.shared.downloadUsers(uids: uids)

        guard !users.isEmpty else {
            failed = true
            return
        }

        await applyResponses(to: users, request: request)

        // An answer given from the notification won't have reached Firestore by
        // the time this read comes back, so show what was actually chosen
        // rather than the "no response" the document still says.
        if let notifiedResponse {
            apply(notifiedResponse)
        }
    }

    /// Writes a response into your own row without going near the network.
    private func apply(_ choice: BoredResponseChoice) {
        guard let uid = SecureStorage.uid,
              let index = people.firstIndex(where: { $0.user.uid == uid }) else { return }
        people[index].responseStatus = choice.status
        people[index].responseSubstatus = choice.substatus
    }

    /// A direct document read, where this was a query on `Request Identifier`
    /// — whose value is the document's own id.
    private func applyResponses(to users: [User], request: BoredRequest) async {
        do {
            let data = try await DatabaseManager.shared.downloadBoredRequestResponses(
                requestID: request.requestID
            )

            people = users
                .sorted { $0.name.sortsBefore($1.name) }
                .map { user in
                    let status = data[FirestoreKeys.BoredRequest.availabilityField(forUID: user.uid)] as? String ?? BoredResponseCategory.noResponse
                    let substatus = data[FirestoreKeys.BoredRequest.substatusField(forUID: user.uid)] as? String ?? BoredResponseCategory.noResponse
                    return BoredRequestUser(user: user, responseStatus: status, responseSubstatus: substatus)
                }
        } catch {
            Log.database.error("error downloading responses: \(error.localizedDescription, privacy: .public)")
            failed = true
        }
    }

    func submit(status: String, substatus: String, group: FriendGroup, request: BoredRequest) async {
        guard let uid = SecureStorage.uid else { return }
        do {
            try await DatabaseManager.shared.updateBoredRequestResponse(
                requestID: request.requestID,
                uid: uid,
                status: status,
                substatus: substatus
            )
            // Reflect it locally so the list updates without a refetch.
            apply(BoredResponseChoice(status: status, substatus: substatus))
        } catch {
            Log.database.error("error updating response: \(error.localizedDescription, privacy: .public)")
        }
    }
}

struct RequestDetailView: View {
    @Environment(\.explicitMode) private var explicit
    let group: FriendGroup
    let request: BoredRequest
    /// The answer already given from a notification's response button, if this
    /// screen was opened by one.
    var notifiedResponse: BoredResponseChoice?
    var onOpenFriend: (User) -> Void = { _ in }
    var onOpenStranger: (User) -> Void = { _ in }
    /// Called once the request has been ended, so the list behind this screen
    /// can drop it.
    var onExpired: () -> Void = {}
    /// Called with the new expiry once the request has been given longer.
    var onExtended: (Date) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var model = RequestDetailModel()
    @State private var showStatusChoice = false
    /// The tab the reply editor is open on, one level deeper than this
    /// screen, or `nil` while it's closed.
    @State private var responseEdit: BoredResponseCategory?
    /// So arriving back from the editor doesn't re-open it.
    @State private var didFollowNotifiedResponse = false
    @State private var notice: (title: String, message: String)?
    @State private var showNotice = false
    @State private var showEndConfirm = false
    @State private var showExtend = false
    /// Keeps a second tap from firing a second write while the first is still
    /// in flight, and from pressing the button after ending has succeeded.
    @State private var isChangingExpiry = false

    private var presentation: RequestPresentation {
        RequestPresentation(group: group, request: request, explicit: explicit)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            list
        }
        .background(Color.wtmBackground)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            // A Menu rather than a button driving the dialog, so the options
            // unfold from the button itself instead of being thrown into the
            // middle of the screen.
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section("change your response...") {
                        responseOptions
                    }
                } label: {
                    Image(systemName: "bubble.and.pencil")
                }
                .plainToolbarSymbol()
                .accessibilityLabel("reply")
            }

            // Only the sender's to change, and declared after the reply button
            // so adding it doesn't shift reply out from under the thumb.
            if presentation.isMine {
                // Its own glass group rather than sharing reply's capsule:
                // these actions change the request itself, not your answer to
                // it, and one of them ends it for everybody.
                ToolbarSpacer(.fixed, placement: .topBarTrailing)

                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        expiryOptions
                    } label: {
                        Image(systemName: "timer")
                    }
                    .plainToolbarSymbol()
                    .disabled(isChangingExpiry)
                    .accessibilityLabel("change when this expires")
                }
            }
        }
        .navigationDestination(
            isPresented: Binding(get: { responseEdit != nil }, set: { if !$0 { responseEdit = nil } })
        ) {
            responseEditor
        }
        .task { await model.load(group: group, request: request, notifiedResponse: notifiedResponse) }
        .onAppear(perform: followNotifiedResponse)
        .sheet(isPresented: $showExtend) {
            ExtendRequestView(currentExpiry: request.expiresAt, latestExpiry: request.latestExpiry) { newExpiry in
                setExpiry(to: newExpiry, isEnding: false)
            }
        }
        .tint(.wtmDarkBlue)
        // Still here for the other way in — tapping your own row, which can't
        // open a Menu programmatically.
        .wtmAlert(
            "change your response",
            isPresented: $showStatusChoice,
            message: ExplicitMode.flair("are you free today?", "are you free today, or are you going to make this weird?"),
            actions: responseActions + [WTMAlertAction("oops, cancel")]
        )
        .wtmAlert(
            "error loading request",
            isPresented: Bindable(model).failed,
            message: ExplicitMode.flair("there was an error loading this request. please try again later.", "this request is being a little bitch. try again later."),
            actions: [WTMAlertAction("okay", style: .primary) { dismiss() }]
        )
        .wtmAlert(notice?.title ?? "", isPresented: $showNotice, message: notice?.message)
        // Extending is harmless and happens straight off the menu; ending it
        // takes the request off everyone else's list too, so it asks first.
        .wtmAlert(
            "end this request?",
            isPresented: $showEndConfirm,
            message: ExplicitMode.flair("this expires it right now and takes it off everyone's list.\n\nthere's no undoing it.", "this ends it for everyone, right now.\n\nlike your last relationship, there's no undoing it."),
            actions: [
                WTMAlertAction("end it", style: .destructivePrimary) { endNow() },
                WTMAlertAction("nevermind")
            ]
        )
    }

    /// `responseOptions` as alert actions, for the dialog the "you" row opens.
    private var responseActions: [WTMAlertAction] {
        BoredResponseCategory.presetCategories.map { category in
            WTMAlertAction(category.menuLabel, systemImage: category.compactIconName, color: category.color) {
                responseEdit = category
            }
        }
    }

    /// The expiry actions, in the order they're most likely to be wanted:
    /// giving a request longer, then calling it off.
    @ViewBuilder
    private var expiryOptions: some View {
        Button("extend", systemImage: "clock.arrow.trianglehead.clockwise.rotate.90.path.dotted") {
            showExtend = true
        }

        // Its own section, so the destructive one doesn't sit flush against
        // the additive one.
        Section {
            Button("end it now", systemImage: "clock.badge.xmark", role: .destructive) {
                showEndConfirm = true
            }
            // The destructive role reddens the title but leaves the glyph on
            // whatever tint it inherits, which is what had it coming through
            // blue next to red text. Plain `.red` matches the system's
            // destructive title color.
            .tint(.red)
        }
    }

    /// The response choices in the toolbar menu. `responseActions` mirrors
    /// these for the alert the "you" row opens.
    @ViewBuilder
    private var responseOptions: some View {
        ForEach(BoredResponseCategory.presetCategories) { category in
            Button(category.menuLabel, systemImage: category.compactIconName) {
                responseEdit = category
            }
        }
    }

    /// The reply editor, open on the tab that was picked. Writing your own is
    /// offered on every tab, so there's no separate custom choice.
    @ViewBuilder
    private var responseEditor: some View {
        if let responseEdit {
            ResponseEditorView(category: responseEdit) { category, substatus in
                submit(category: category, substatus: substatus)
            }
        }
    }

    private func submit(category: BoredResponseCategory, substatus: String) {
        Task {
            await model.submit(
                status: category.rawValue,
                substatus: substatus,
                group: group,
                request: request
            )
            responseEdit = nil
        }
    }

    /// A notification's response button already answered the category, so land
    /// on that category's message list — one level deeper than the request —
    /// so the reply can be refined in a single tap.
    private func followNotifiedResponse() {
        guard !didFollowNotifiedResponse,
              let notifiedResponse,
              let category = BoredResponseCategory(rawValue: notifiedResponse.status),
              BoredResponseCategory.presetCategories.contains(category) else { return }

        didFollowNotifiedResponse = true
        responseEdit = category
    }

    /// Artwork banner with the group name, activity and expiry, fading into the
    /// background. The storyboard achieved this with two CAGradientLayer masks
    /// applied in `viewDidLoad`.
    private var header: some View {
        // Sized and clipped before compositing, for the same reason as the
        // cards: a ZStack around an overflowing `scaledToFill` image anchors
        // its other children to the image's bounds rather than the visible
        // frame, which is why only the group name showed and the gradient
        // ended in a hard edge instead of fading out.
        VStack(alignment: .leading, spacing: 4) {
            Text(presentation.title.lowercased())
                .font(.wtmBold(34, relativeTo: .largeTitle))

            let charms = RequestCharms(request: request, presentation: presentation, showsExplicitOnly: false)
            if charms.hasAny {
                charms
                    .padding(.bottom, 2)
            }

            Text(presentation.detail.lowercased())
                .font(.wtmRegular(18, relativeTo: .body))
            Text("this request expires at \(request.expiresAt.toString(dateFormat: "h:mm a"))")
                .font(.wtmThin(13, relativeTo: .footnote))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, WTMLayout.sideMargin)
        // Sits above the fade, so the text stays on the dark part of
        // the scrim and reads in both light and dark appearance.
        .padding(.bottom, 170)
        // Room for the status bar and the toolbar buttons. A fixed height
        // with the text pinned to the bottom meant every extra line (a long
        // homemade activity wrapping, a second row of charms) pushed the
        // title up under the buttons; now extra lines grow the header down.
        .padding(.top, 120)
        // Taller than the content usually needs, so the artwork reaches down
        // into what was empty page rather than stopping short of the list.
        .frame(maxWidth: .infinity, minHeight: 400, alignment: .bottomLeading)
        // A background rather than the base of the stack, so the picture can
        // run under a side status bar (iPhone Duo) while the caption above it
        // stays inside the safe area.
        .background { artwork.ignoresSafeArea(edges: .horizontal) }
        .ignoresSafeArea(edges: .top)
    }

    /// The activity's picture with its dim, scrim and fade. The clear layer
    /// sets the size, since a `scaledToFill` image reports the size it grew to.
    private var artwork: some View {
        Color.clear
            .overlay {
                ActivityArtwork(activity: request.activity, customImageURL: request.imageURL, isCustom: request.isCustom, vibe: request.vibe ?? .purple)
                    .blur(radius: presentation.isHidden ? 40 : 0, opaque: true)
            }
            .clipped()
            .dimmedArtwork()
            .overlay { legibilityScrim }
            .overlay(alignment: .bottom) { pageFade }
    }

    /// Extra darkening on top of the uniform dim, concentrated in the band the
    /// three lines of text occupy — roughly 0.38 to 0.62 down the header, given
    /// a 400pt frame and 170pt of bottom padding. The previous version put its
    /// darkest stops at the very top and bottom instead, which is exactly where
    /// there is no text, and left "the does" sitting on open sky.
    ///
    /// Several stops rather than two: a straight ramp over this distance bands.
    private var legibilityScrim: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.3), location: 0),
                .init(color: .black.opacity(0.1), location: 0.2),
                .init(color: .black.opacity(0.32), location: 0.36),
                .init(color: .black.opacity(0.38), location: 0.5),
                .init(color: .black.opacity(0.32), location: 0.64),
                .init(color: .black.opacity(0.1), location: 0.82)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Dissolves the bottom of the artwork into the page. The opacity ramp is
    /// deliberately uneven — easing it in slowly and finishing fast reads as a
    /// smooth blend, where an even ramp shows a visible seam where it starts.
    private var pageFade: some View {
        LinearGradient(
            stops: [
                .init(color: Color.wtmBackground.opacity(0), location: 0),
                .init(color: Color.wtmBackground.opacity(0.12), location: 0.28),
                .init(color: Color.wtmBackground.opacity(0.4), location: 0.52),
                .init(color: Color.wtmBackground.opacity(0.75), location: 0.72),
                .init(color: Color.wtmBackground.opacity(0.95), location: 0.88),
                .init(color: Color.wtmBackground, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 220)
    }

    @ViewBuilder
    private var list: some View {
        if model.isLoading {
            CenteredMessage(text: "loading...", color: .wtmDarkBlue)
        } else {
            List(model.people, id: \.user.uid) { person in
                Button {
                    open(person.user)
                } label: {
                    ResponseRowView(person: person)
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.wtmBackground)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
            // `.insetGrouped` reserves room for a section header above the
            // first row, which is what left a band of empty page between the
            // artwork and the names. `.plain` plus a zeroed top margin puts
            // the first row directly under the header.
            .listStyle(.plain)
            .contentMargins(.top, 0, for: .scrollContent)
            .scrollContentBackground(.hidden)
        }
    }

    private func open(_ user: User) {
        if user.uid == SecureStorage.uid {
            showStatusChoice = true
            return
        }
        guard user.name != "user deleted" else {
            return notify("user deleted", ExplicitMode.flair("sorry, we don't specialize in communicating with ghosts.", "they deleted their account.\n\nmaybe it was something you said."))
        }
        if ReportingManager.shared.userIsBlocked(theirUID: user.uid)
            || ReportingManager.shared.userBlockedYou(theirUID: user.uid) {
            return notify("user blocked", ExplicitMode.flair("either you blocked this person, or they blocked you.\n\nquit it with these toxic friends!", "either you blocked this person, or they blocked you.\n\nwe don't ask questions. we just assume it was you."))
        }

        if LocalCacheManager.shared.isCachedFriend(uid: user.uid) {
            onOpenFriend(user)
        } else {
            onOpenStranger(user)
        }
    }

    private func notify(_ title: String, _ message: String) {
        notice = (title, message)
        showNotice = true
    }

    private func endNow() {
        setExpiry(to: Date(), isEnding: true)
    }

    private func setExpiry(to requestedExpiry: Date, isEnding: Bool) {
        guard !isChangingExpiry else { return }
        isChangingExpiry = true
        // The extend screen already keeps within the ceiling; this is the
        // backstop so nothing that reaches the write can go past it.
        let newExpiry = min(requestedExpiry, request.latestExpiry)

        Task {
            do {
                try await DatabaseManager.shared.setBoredRequestExpiry(
                    requestID: request.requestID,
                    to: newExpiry
                )
                // Ending it pops this screen, so the flag deliberately stays
                // set — there's nothing left here to press.
                guard !isEnding else { return onExpired() }
                isChangingExpiry = false
                onExtended(newExpiry)
            } catch {
                Log.database.error("error changing bored request expiry: \(error.localizedDescription, privacy: .public)")
                isChangingExpiry = false
                notify(
                    isEnding ? "couldn't end it" : "couldn't extend it",
                    ExplicitMode.flair("there was a problem changing when this request expires. please try again.", "time is a construct, and so, apparently, is this button. try again.")
                )
            }
        }
    }
}

/// One person's response, as `BoredResponseTableViewCell` drew it.
struct ResponseRowView: View {
    let person: BoredRequestUser

    private var category: BoredResponseCategory? {
        BoredResponseCategory(rawValue: person.responseStatus)
    }

    var body: some View {
        HStack(spacing: 12) {
            BoredResponseSymbol(category: category, size: 24)
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text(person.user.uid == SecureStorage.uid ? "you" : person.user.name.lowercased())
                    .font(.wtmBold(20, relativeTo: .body))
                    .foregroundStyle(Color.wtmDarkBlue)
                    .lineLimit(1)
                // Someone who passed on an explicit-only request gets the
                // category's own line here. The comeback they sent was for
                // the sender's notification.
                ExplicitGate(text: category == .optedOut ? BoredResponseCategory.optedOut.headline : person.responseSubstatus) { shown in
                    Text(shown)
                        .font(.wtmThin(12, relativeTo: .caption))
                        .foregroundStyle(Color.wtmSecondaryLabel)
                        .lineLimit(1)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.gray)
        }
        .contentShape(.rect)
    }
}

// MARK: - Reply editor

/// Pick how free you are from the tabs along the top, then a canned message
/// for it or one you write yourself. Whatever you write goes under the tab
/// that's showing when you send it, so every reply says where you stand.
struct ResponseEditorView: View {
    @Environment(\.explicitMode) private var explicit
    /// Called with the chosen category and the message.
    let onSend: (BoredResponseCategory, String) -> Void

    @Environment(\.dismiss) private var dismiss
    /// The tab showing. Starts on whichever choice opened the screen.
    @State private var category: BoredResponseCategory
    /// Kept if the alert is cancelled, so reopening it picks up the draft.
    @State private var message = ""
    @State private var isWritingOwn = false
    @State private var showExclusiveHelp = false
    @State private var showProfanityWarning = false
    @State private var explicitSaveFailed = false

    init(category: BoredResponseCategory, onSend: @escaping (BoredResponseCategory, String) -> Void) {
        _category = State(initialValue: category)
        self.onSend = onSend
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ResponseCategoryHeading(category: category)

            Text((explicit ? "pick a message or write your own. feel free to choose violence." : "pick a message or write your own to go with your response."))
                .font(.wtmSubtitle)
                .foregroundStyle(Color.wtmSecondaryLabel)
                // Wraps instead of being squeezed to one truncated line
                // when the screen is short.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.top, 8)

            categoryTabs
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.top, 20)

            // Ahead of the list, so the bubble is explained before you meet it.
            if hasExclusives {
                exclusiveLegend
                    .padding(.horizontal, WTMLayout.sideMargin)
            }

            List {
                // First, so it's never scrolled out of reach under a long list.
                WriteYourOwnRow { isWritingOwn = true }
                .listRowBackground(Color.wtmBackground)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))

                ForEach(category.offeredMessages, id: \.self) { option in
                    row(for: option)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .padding(.top, hasExclusives ? 0 : 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.wtmBackground)
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "write your own",
            systemImage: "pencil",
            isPresented: $isWritingOwn,
            message: "it'll go out as a \"\(category.shortLabel)\".",
            textField: WTMAlertTextField(
                "say something",
                text: $message,
                characterLimit: WriteYourOwnRow.characterLimit
            ),
            actions: [
                WTMAlertAction("send it", style: .primary) { sendOwn() },
                WTMAlertAction("cancel")
            ]
        )
        .wtmAlert(
            "explicit mode exclusive",
            systemImage: "exclamationmark.bubble.fill",
            isPresented: $showExclusiveHelp,
            message: "replies marked with this bubble only show up because you have explicit mode on.\n\nfriends who have it off won't see the words. they get a \"tap to reveal\" instead, and their notification just says you said something naughty.",
            actions: [WTMAlertAction("got it", style: .primary)]
        )
        .wtmAlert(
            "ok, potty mouth",
            isPresented: $showProfanityWarning,
            message: "there are some less-than-ideal words in there.\n\nyour friends get this as a notification, so keep it clean, or turn on explicit mode.",
            actions: [
                WTMAlertAction("turn on explicit mode", style: .primary) { enableExplicitAndSend() },
                WTMAlertAction("fine, i'll fix it")
            ]
        )
        .wtmAlert(
            "couldn't save",
            isPresented: $explicitSaveFailed,
            message: "we couldn't turn on explicit mode. please try again."
        )
    }

    private var categoryTabs: some View {
        HStack(spacing: 8) {
            ForEach(BoredResponseCategory.presetCategories) { option in
                Button {
                    category = option
                } label: {
                    VStack(spacing: 6) {
                        BoredResponseSymbol(category: option, size: 24)
                            // Filled once chosen, matching the tinted card behind it.
                            .symbolVariant(category == option ? .fill : .none)
                        Text(option.shortLabel)
                            .font(.wtmRegular(12, relativeTo: .caption))
                            .foregroundStyle(option.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background {
                        RoundedRectangle(cornerRadius: WTMLayout.cornerRadius)
                            .fill(category == option ? option.color.opacity(0.18) : Color.wtmGroupedCard)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: WTMLayout.cornerRadius)
                            .strokeBorder(category == option ? option.color : .clear, lineWidth: 2)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.shortLabel)
                .accessibilityAddTraits(category == option ? [.isButton, .isSelected] : .isButton)
            }
        }
        .animation(.snappy(duration: 0.2), value: category)
    }

    private func sendOwn() {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        // Explicit mode is exactly the switch for opting out of this, so it's
        // the one thing that skips the check. Everyone else's message is
        // filtered, because it goes out to the whole group as a push.
        // `isExplicit` rather than the word list alone, so the explicit
        // canned substatuses can't be typed out here either.
        if !ExplicitMode.isOn, ExplicitMode.isExplicit(text) {
            showProfanityWarning = true
            return
        }

        onSend(category, text)
        dismiss()
    }

    /// The potty-mouth alert's shortcut: switch explicit mode on, then send
    /// the message that was just refused.
    private func enableExplicitAndSend() {
        Task {
            do {
                try await ExplicitMode.set(true)
                sendOwn()
            } catch {
                Log.database.error("Failed to turn on explicit mode: \(error.localizedDescription, privacy: .public)")
                explicitSaveFailed = true
            }
        }
    }

    /// Whether this list includes any of the explicit-mode-only messages.
    private var hasExclusives: Bool {
        category.offeredMessages.contains(where: isExclusive)
    }

    private func isExclusive(_ option: String) -> Bool {
        category.explicitPresetMessages.contains(option)
    }

    private func row(for option: String) -> some View {
        Button {
            onSend(category, option)
            dismiss()
        } label: {
            HStack(spacing: 8) {
                Text(option)
                    .font(.wtmRegular(18, relativeTo: .body))
                    .foregroundStyle(Color.wtmDarkBlue)
                if isExclusive(option) {
                    ExplicitExclusiveSymbol(size: 15)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.gray)
            }
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.wtmBackground)
        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
        .accessibilityLabel(isExclusive(option) ? "\(option), explicit mode exclusive" : option)
    }

    /// Says what the bubble means, with a way to find out more.
    private var exclusiveLegend: some View {
        HStack(spacing: 6) {
            ExplicitExclusiveSymbol(size: 13)
            Text("explicit mode exclusive")
                .font(.wtmRegular(13, relativeTo: .footnote))
                .foregroundStyle(Color.wtmSecondaryLabel)
            Button {
                showExclusiveHelp = true
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 14, weight: .regular))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.wtmSecondaryLabel)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("what's explicit mode exclusive?")
        }
    }
}

/// Marks a canned reply that's only offered with explicit mode on. The same
/// bubble as the explicit mode row in settings, filled.
struct ExplicitExclusiveSymbol: View {
    var size: CGFloat = 15

    var body: some View {
        Image(systemName: "exclamationmark.bubble.fill")
            .font(.system(size: size, weight: .regular))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(Color.wtmDarkBlue)
            .accessibilityHidden(true)
    }
}

/// A response category's glyph.
///
/// One view for every place a category is drawn — the response list, both
/// editor headings and the category picker — so the rendering mode can't drift
/// between them. Hierarchical, so each glyph reads as one tinted object with
/// depth in it rather than a flat stamp.
struct BoredResponseSymbol: View {
    /// `nil` for someone who hasn't answered, which isn't a category.
    let category: BoredResponseCategory?
    var size: CGFloat = 24

    var body: some View {
        // No answer yet gets a dotted ring rather than a question mark, which
        // now means "maybe".
        Image(systemName: category?.iconName ?? "circle.dotted")
            .font(.system(size: size, weight: .regular))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(category?.color ?? Color.gray)
    }
}

/// The icon-and-title heading on the reply editor.
struct ResponseCategoryHeading: View {
    let category: BoredResponseCategory

    var body: some View {
        HStack(spacing: 12) {
            BoredResponseSymbol(category: category, size: 40)
                .contentTransition(.symbolEffect(.replace))
            Text(category.headline)
                .font(.wtmBold(28, relativeTo: .title))
                .foregroundStyle(Color.wtmDarkBlue)
                // Wraps to a second line before it shrinks, and shrinks
                // before it truncates. Fixed vertically so a short screen
                // (the outer iPhone Duo display, with the keyboard up) can't
                // squeeze it back down to one cut-off line.
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                // Rolls over rather than cross-fading, so the wording turns
                // over in step with the symbol swapping beside it.
                .contentTransition(.numericText())
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.horizontal, WTMLayout.sideMargin)
        .padding(.top, 8)
        // Both halves change together when the category does, so the animation
        // belongs here rather than on whichever screen is driving it.
        .animation(.snappy(duration: 0.25), value: category)
    }
}

#Preview {
    RequestsTabView()
}
