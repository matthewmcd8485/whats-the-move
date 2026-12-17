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
    @State private var notice: (title: String, message: String)?
    @State private var showNotice = false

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
        .wtmAlert(
            "something naughty",
            item: $gatedItem,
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

    /// Opens a request, unless it's explicit-only and you have explicit mode
    /// off, in which case it asks first. Both ways in (the list and a push)
    /// come through here, so neither can skip the question.
    private func open(_ item: OpenRequestsModel.Item, notifiedResponse: BoredResponseChoice? = nil) {
        let presentation = RequestPresentation(group: item.group, request: item.request, explicit: explicit)
        guard !presentation.isHidden else {
            gatedItem = item
            return
        }
        path.append(.detail(requestID: item.id, notifiedResponse: notifiedResponse))
    }

    private func enableExplicitMode(thenOpen item: OpenRequestsModel.Item) {
        Task {
            do {
                try await ExplicitMode.set(true)
                // Done before opening, so the request screen loads you as
                // "no response" rather than still opted out.
                await clearOptOut(on: item)
                path.append(.detail(requestID: item.id))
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
                    onOpenFriend: { path.append(.friendDetail(uid: $0.uid, name: $0.name)) },
                    onOpenStranger: { path.append(.verify(phoneNumber: $0.phoneNumber)) },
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
            FriendDetailView(uid: uid, name: name)
        case .verify(let phoneNumber):
            FriendVerifyView(phoneNumber: phoneNumber, onFinished: { path.removeLast() })
        }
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
    /// Drink, drugs or sexy time, whoever's looking. Gets the "explicit only"
    /// pill on its card.
    let isExplicitOnly: Bool

    /// `explicit` is the viewer's explicit mode setting: with it off, an
    /// explicit-only activity reads as `NotificationTitle.censoredPhrase`.
    init(group: FriendGroup, request: BoredRequest, explicit: Bool) {
        isMine = request.isMine
        isExplicitOnly = NotificationTitle(rawValue: request.activity)?.isExplicitOnly ?? false
        isHidden = !isMine && NotificationTitle.isHidden(activity: request.activity, explicit: explicit)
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

    var body: some View {
        Text(text)
            .font(.wtmBold(11, relativeTo: .caption2))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.white.opacity(0.22), in: .capsule)
            .overlay {
                Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5)
            }
    }
}

/// Marks an explicit-only request on its card. The do not disturb status
/// pill's colours (pale red behind, bold dark red on top) so it reads as a
/// warning without shouting over the artwork.
struct ExplicitOnlyCharm: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.bubble.fill")
                .font(.system(size: 11, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
            Text("explicit only")
                .font(.wtmBold(12, relativeTo: .caption2))
        }
        .foregroundStyle(Color.wtmDarkRed)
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
        // The image is sized and clipped *before* anything is composited on
        // top. It used to sit in a `ZStack(alignment: .bottomLeading)`, which
        // takes its size from the overflowing `scaledToFill` image — so the
        // gradient's dark end and the text were both laid out past the visible
        // 150pt and clipped away, leaving a bare undimmed photo.
        ActivityArtwork(activity: request.activity)
            .blur(radius: presentation.isHidden ? 24 : 0, opaque: true)
            .frame(maxWidth: .infinity)
            .frame(height: 150)
            .clipped()
            .dimmedArtwork()
            .overlay {
                // On top of the uniform dim, a little extra at the two edges
                // where the text sits. Several stops so the ramp doesn't band.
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
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(presentation.title.lowercased())
                        .font(.wtmBold(24, relativeTo: .title2))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if presentation.directionCharm != nil || presentation.isExplicitOnly {
                        HStack(spacing: 6) {
                            if let charm = presentation.directionCharm {
                                RequestCharm(text: charm)
                            }
                            if presentation.isExplicitOnly {
                                ExplicitOnlyCharm()
                            }
                        }
                    }
                }
                .padding(14)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(presentation.detail.lowercased())
                        .font(.wtmRegular(15, relativeTo: .subheadline))
                    Text("expires at \(request.expiresAt.toString(dateFormat: "h:mm a"))")
                        .font(.wtmThin(13, relativeTo: .footnote))
                }
                .foregroundStyle(.white)
                .padding(14)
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

    /// Which response editor is open, one level deeper than this screen.
    enum ResponseEdit: Hashable {
        /// The canned messages for a category.
        case presets(BoredResponseCategory)
        /// Pick a category and write your own message.
        case custom
    }

    @Environment(\.dismiss) private var dismiss
    @State private var model = RequestDetailModel()
    @State private var showStatusChoice = false
    @State private var responseEdit: ResponseEdit?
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
            ExtendRequestView(currentExpiry: request.expiresAt) { newExpiry in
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
                responseEdit = .presets(category)
            }
        } + [
            // The uncategorised purple, which is what the custom screen opens in.
            WTMAlertAction(
                "custom...",
                systemImage: BoredResponseCategory.uncategorized.compactIconName,
                color: BoredResponseCategory.uncategorized.color
            ) { responseEdit = .custom }
        ]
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
            // blue next to red text.
            .tint(Color.wtmDarkRed)
        }
    }

    /// The response choices in the toolbar menu. `responseActions` mirrors
    /// these for the alert the "you" row opens.
    @ViewBuilder
    private var responseOptions: some View {
        ForEach(BoredResponseCategory.presetCategories) { category in
            Button(category.menuLabel, systemImage: category.compactIconName) {
                responseEdit = .presets(category)
            }
        }
        Button("custom...", systemImage: BoredResponseCategory.uncategorized.compactIconName) { responseEdit = .custom }
    }

    @ViewBuilder
    private var responseEditor: some View {
        switch responseEdit {
        case .presets(let category):
            ChangeResponseView(category: category) { substatus in
                submit(category: category, substatus: substatus)
            }
        case .custom:
            CustomResponseView { category, substatus in
                submit(category: category, substatus: substatus)
            }
        case nil:
            EmptyView()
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
        responseEdit = .presets(category)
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
        ActivityArtwork(activity: request.activity)
            .blur(radius: presentation.isHidden ? 40 : 0, opaque: true)
            .frame(maxWidth: .infinity)
            // Taller than the content needs, so the artwork reaches down into
            // what was empty page rather than stopping short of the list.
            .frame(height: 400)
            .clipped()
            .dimmedArtwork()
            .overlay { legibilityScrim }
            .overlay(alignment: .bottom) { pageFade }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(presentation.title.lowercased())
                        .font(.wtmBold(34, relativeTo: .largeTitle))

                    if let charm = presentation.directionCharm {
                        RequestCharm(text: charm)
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
            }
            .ignoresSafeArea(edges: .top)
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

    private func setExpiry(to newExpiry: Date, isEnding: Bool) {
        guard !isChangingExpiry else { return }
        isChangingExpiry = true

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

// MARK: - Change response

struct ChangeResponseView: View {
    @Environment(\.explicitMode) private var explicit
    let category: BoredResponseCategory
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showExclusiveHelp = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ResponseCategoryHeading(category: category)

            Text((explicit ? "pick a message. feel free to choose violence." : "pick a message to go with your response."))
                .font(.wtmSubtitle)
                .foregroundStyle(Color.wtmSecondaryLabel)
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.top, 8)

            // Ahead of the list, so the bubble is explained before you meet it.
            if hasExclusives {
                exclusiveLegend
                    .padding(.horizontal, WTMLayout.sideMargin)
            }

            List(category.offeredMessages, id: \.self) { option in
                row(for: option)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.wtmBackground)
        .wtmAlert(
            "explicit mode exclusive",
            systemImage: "exclamationmark.bubble.fill",
            isPresented: $showExclusiveHelp,
            message: "replies marked with this bubble only show up because you have explicit mode on.\n\nfriends who have it off won't see the words. they get a \"tap to reveal\" instead, and their notification just says you said something naughty.",
            actions: [WTMAlertAction("got it", style: .primary)]
        )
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
            onPick(option)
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

/// The icon-and-title heading both response editors share.
struct ResponseCategoryHeading: View {
    let category: BoredResponseCategory

    var body: some View {
        HStack(spacing: 12) {
            BoredResponseSymbol(category: category, size: 40)
                .contentTransition(.symbolEffect(.replace))
            Text(category.headline)
                .font(.wtmBold(28, relativeTo: .title))
                .foregroundStyle(Color.wtmDarkBlue)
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

// MARK: - Custom response

/// Pick a category — including the uncategorised purple one — and write your
/// own message instead of taking one off the canned list.
struct CustomResponseView: View {
    /// Called with the chosen category and the trimmed message.
    let onSend: (BoredResponseCategory, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var category: BoredResponseCategory = .uncategorized
    @State private var message = ""
    @State private var showProfanityWarning = false
    @State private var explicitSaveFailed = false
    @FocusState private var isWriting: Bool

    /// Short because it has to survive a notification banner, where anything
    /// longer is truncated mid-word anyway.
    private static let characterLimit = 50

    private var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            // Bottom layer, so a tap on any empty part of the screen puts the
            // keyboard away.
            Color.wtmBackground
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { isWriting = false }

            VStack(alignment: .leading, spacing: 0) {
                ResponseCategoryHeading(category: category)

                Text(ExplicitMode.isOn ? "say whatever the hell you want, then pick how free you are." : "say whatever you want, then pick how free you are.")
                    .font(.wtmSubtitle)
                    .foregroundStyle(Color.wtmSecondaryLabel)
                    .padding(.horizontal, WTMLayout.sideMargin)
                    .padding(.top, 8)

                categoryPicker
                    .padding(.horizontal, WTMLayout.sideMargin)
                    .padding(.top, 20)

                messageField
                    .padding(.horizontal, WTMLayout.sideMargin)
                    .padding(.top, 20)

                PrimaryActionButton(title: "send it") { send() }
                    .padding(.horizontal, WTMLayout.sideMargin)
                    .padding(.top, 20)
                    .opacity(trimmedMessage.isEmpty ? 0.4 : 1)
                    .disabled(trimmedMessage.isEmpty)

                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(.wtmDarkBlue)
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
        .onAppear { isWriting = true }
    }

    private var categoryPicker: some View {
        HStack(spacing: 8) {
            ForEach(BoredResponseCategory.customCategories) { option in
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

    private var messageField: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextField("say something", text: $message, axis: .vertical)
                .font(.wtmRegular(18, relativeTo: .body))
                .foregroundStyle(Color.wtmDarkBlue)
                .tint(Color.wtmDarkBlue)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(1...3)
                .focused($isWriting)
                .submitLabel(.done)
                .onSubmit { send() }
                .padding(14)
                .background(Color.wtmGroupedCard, in: RoundedRectangle(cornerRadius: WTMLayout.cornerRadius))
                .onChange(of: message) { _, newValue in
                    // Trimmed as you type rather than refused on send: the cap
                    // is about what fits in a banner, and silently losing the
                    // end of a sentence at submit time is worse than seeing it
                    // stop.
                    if newValue.count > Self.characterLimit {
                        message = String(newValue.prefix(Self.characterLimit))
                    }
                }

            Text("\(message.count)/\(Self.characterLimit)")
                .font(.wtmFootnote)
                .foregroundStyle(
                    message.count >= Self.characterLimit ? Color.wtmDarkRed : Color.wtmSecondaryLabel
                )
                .monospacedDigit()
        }
    }

    private func send() {
        let text = trimmedMessage
        guard !text.isEmpty else { return }

        // Explicit mode is exactly the switch for opting out of this, so it's
        // the one thing that skips the check. Everyone else's message is
        // filtered, because it goes out to the whole group as a push.
        if !ExplicitMode.isOn,
           ProfanityManager.shared.checkForProfanity(in: text) {
            showProfanityWarning = true
            return
        }

        isWriting = false
        onSend(category, text)
        dismiss()
    }

    /// The potty-mouth alert's shortcut: switch explicit mode on, then send
    /// the message that was just refused.
    private func enableExplicitAndSend() {
        Task {
            do {
                try await ExplicitMode.set(true)
                send()
            } catch {
                Log.database.error("Failed to turn on explicit mode: \(error.localizedDescription, privacy: .public)")
                explicitSaveFailed = true
            }
        }
    }
}

#Preview {
    RequestsTabView()
}
