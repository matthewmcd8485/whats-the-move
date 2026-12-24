//
//  FriendsTabView.swift
//  wtm?
//
//  The "friends" tab: my friends, incoming requests, adding by handle or
//  phone number, importing from contacts, and the person detail screen.
//
//  Replaces RequestsViewController, AddFriendsViewController,
//  FriendVerifyViewController, ImportContactsViewController and
//  FriendViewController, plus the thin MyFriendsViewController host.
//

import SwiftUI
import PhoneNumberKit

// MARK: - Routes

enum FriendsRoute: Hashable {
    case requests
    case addFriends
    case importContacts
    /// Looking up someone by phone number before sending a request.
    case verify(phoneNumber: String)
    /// The same, by handle (stored without the "@").
    case verifyHandle(String)
    /// The same, for someone whose shared profile link was opened.
    case verifyUID(String)
    case detail(uid: String, name: String)
    /// An open request, opened from the profile of someone who's in it.
    case request(requestID: String)
    /// A group, opened from the profile of someone who's in it.
    case group(groupID: String)

    // The bored flow, run here rather than in the home tab. Starting a
    // request from a friend's profile shouldn't throw you across the tab bar
    // and lose your place in the friends list — so the same three screens are
    // pushed onto this stack, and finishing unwinds to the profile you
    // started from.
    case boredActivity(BoredPreselection)
    case boredCustom(BoredPreselection)
    case boredRecipients(mood: BoredActivity, preselection: BoredPreselection)
    case boredSending(SendRequest)

    /// Whether this is one of the bored flow's screens, so finishing a send
    /// knows how far to unwind.
    var isBoredStep: Bool {
        switch self {
        case .boredActivity, .boredCustom, .boredRecipients, .boredSending: true
        default: false
        }
    }
}

extension FriendsRoute: NavigationRoute {
    /// A profile is the same screen whatever name it was opened under.
    func showsSameScreen(as other: FriendsRoute) -> Bool {
        switch (self, other) {
        case (.detail(let a, _), .detail(let b, _)): a == b
        default: self == other
        }
    }
}

// MARK: - Root

struct FriendsTabView: View {
    @Environment(DeepLinkRouter.self) private var deepLinks
    @State private var path: [FriendsRoute] = []
    /// Open requests, for listing the ones a friend is in on their profile.
    @State private var openRequests = OpenRequestsModel()

    var body: some View {
        NavigationStack(path: $path) {
            MyFriendsView(
                onSelectFriend: { user in
                    path.navigate(to: .detail(uid: user.uid, name: user.name))
                },
                onTapRequests: { path.append(.requests) },
                onTapAddFriends: { path.append(.addFriends) }
            )
            .navigationDestination(for: FriendsRoute.self) { route in
                destination(for: route)
            }
        }
        .tint(.wtmDarkBlue)
        // Covers both a link opened while this tab exists and one parked
        // before it did: `task(id:)` runs on appear and again on every change.
        .task(id: deepLinks.profileUID) { openLinkedProfile() }
    }

    /// A friend's link opens their profile; anyone else's opens the
    /// add-friend screen. Replaces whatever was on the stack, since the link
    /// is where the person asked to be.
    private func openLinkedProfile() {
        guard let uid = deepLinks.profileUID else { return }
        deepLinks.clearProfile()
        // Your own link is handled by the tab bar, which shows you your tab.
        guard uid != SecureStorage.uid else { return }

        if let name = LocalCacheManager.shared.cachedName(forUID: uid) {
            path = [.detail(uid: uid, name: name)]
        } else {
            path = [.verifyUID(uid)]
        }
    }

    @ViewBuilder
    private func destination(for route: FriendsRoute) -> some View {
        switch route {
        case .requests:
            RequestsView()
        case .addFriends:
            AddFriendsView(
                onSearch: { path.append(.verify(phoneNumber: $0)) },
                onSearchHandle: { path.append(.verifyHandle($0)) },
                onImportContacts: { path.append(.importContacts) }
            )
        case .importContacts:
            ImportContactsView(onSelect: { path.append(.verifyUID($0)) })
        case .verify(let phoneNumber):
            FriendVerifyView(phoneNumber: phoneNumber, onFinished: { path.removeAll() })
        case .verifyHandle(let handle):
            FriendVerifyView(handle: handle, onFinished: { path.removeAll() })
        case .verifyUID(let uid):
            FriendVerifyView(uid: uid, onFinished: { path.removeAll() })
        case .detail(let uid, let name):
            FriendDetailView(
                uid: uid,
                name: name,
                openRequests: openRequests,
                onOpenRequest: { path.navigate(to: .request(requestID: $0.id)) },
                onQuickBored: { user in
                    path.append(.boredActivity(.friend(uid: user.uid, name: user.name)))
                },
                onOpenGroup: { path.navigate(to: .group(groupID: $0.groupID)) }
            )
        case .group(let groupID):
            GroupDetailView(
                groupID: groupID,
                openRequests: openRequests,
                onOpenRequest: { path.navigate(to: .request(requestID: $0.id)) },
                onOpenFriend: { path.navigate(to: .detail(uid: $0.uid, name: $0.name)) },
                onOpenStranger: { path.navigate(to: .verify(phoneNumber: $0.phoneNumber)) },
                onQuickBored: { group in
                    path.append(.boredActivity(.group(
                        groupID: group.groupID,
                        name: group.name,
                        people: group.people ?? []
                    )))
                }
            )
        case .request(let requestID):
            if let item = openRequests.items.first(where: { $0.id == requestID }) {
                RequestDetailView(
                    group: item.group,
                    request: item.request,
                    onOpenFriend: { path.navigate(to: .detail(uid: $0.uid, name: $0.name)) },
                    onOpenStranger: { path.navigate(to: .verify(phoneNumber: $0.phoneNumber)) },
                    // Popped before the item goes, so this destination isn't
                    // rebuilt against a request that no longer exists.
                    onExpired: {
                        path.pop(.request(requestID: requestID))
                        openRequests.remove(requestID: requestID)
                    },
                    onExtended: { openRequests.updateExpiry(requestID: requestID, to: $0) }
                )
            }
        case .boredActivity(let preselection):
            ActivityView(
                onSelect: { path.append(.boredRecipients(mood: $0, preselection: preselection)) },
                onMakeOwn: { path.append(.boredCustom(preselection)) }
            )
        case .boredCustom(let preselection):
            CustomRequestView(onNext: { path.append(.boredRecipients(mood: $0, preselection: preselection)) })
        case .boredRecipients(let mood, let preselection):
            FriendSelectionView(mood: mood, preselection: preselection) { groups, friends, options in
                path.append(.boredSending(SendRequest(
                    mood: mood,
                    groups: groups,
                    individuals: friends,
                    options: options
                )))
            }
        case .boredSending(let request):
            SwooshView(
                mood: request.mood,
                groups: request.groups,
                individuals: request.individuals,
                options: request.options,
                sendID: request.id,
                onFinished: popBoredFlow
            )
        }
    }

    /// Takes the bored flow's screens back off the stack, leaving the profile
    /// it was started from on screen.
    private func popBoredFlow() {
        while let last = path.last, last.isBoredStep {
            path.removeLast()
        }
    }
}

// MARK: - Requests

@Observable
@MainActor
final class RequestsModel {
    var requests: [FriendRequest] = []
    var isLoading = true

    func load() async {
        guard let uid = SecureStorage.uid else {
            isLoading = false
            return
        }
        defer { isLoading = false }
        do {
            let incoming = try await DatabaseManager.shared.downloadFriendRequests(uid: uid)
            requests = incoming
                .map { FriendRequest(name: $0.name.lowercased(), uid: $0.uid, profileImageURL: $0.profileImageURL) }
                .filter { !ReportingManager.shared.userIsBlocked(theirUID: $0.uid) }
        } catch {
            Log.database.error("error loading friend requests: \(error.localizedDescription, privacy: .public)")
        }
    }

    func accept(_ request: FriendRequest) async {
        guard let myUID = SecureStorage.uid,
              let myName = UserDefaults.standard.string(forKey: "name") else { return }
        do {
            try await DatabaseManager.shared.acceptFriendRequest(
                myUID: myUID,
                myName: myName,
                friendUID: request.uid,
                friendName: request.name
            )
            // Pull the new friendship into the local cache so the send flow
            // and the friends list see it without waiting for the next
            // screen's refresh.
            await LocalCacheManager.shared.refreshFromNetwork(myUID: myUID)
            requests.removeAll { $0.uid == request.uid }
        } catch {
            Log.database.error("error accepting friend request: \(error.localizedDescription, privacy: .public)")
        }
    }

    func decline(_ request: FriendRequest) {
        guard let myUID = SecureStorage.uid else { return }
        DatabaseManager.shared.deleteFriendRequest(forUID: myUID, fromUID: request.uid)
        // The old version cleared the whole list here, which wiped every other
        // pending request from the table.
        requests.removeAll { $0.uid == request.uid }
    }
}

struct RequestsView: View {
    @Environment(\.explicitMode) private var explicit
    @State private var model = RequestsModel()
    @State private var pending: FriendRequest?

    var body: some View {
        ScreenScaffold(title: "requests", scrolls: false) {
            content
        }
        .task { await model.load() }
        .tint(.wtmDarkBlue)
        .wtmAlert(ExplicitMode.flair("wow, you have friends!", "holy shit, you have friends!"), item: $pending) { request in
            "add \(request.name) as a friend?"
        } actions: { request in
            [
                WTMAlertAction("accept", style: .primary) {
                    Task { await model.accept(request) }
                },
                WTMAlertAction("delete", style: .destructive) { model.decline(request) },
                WTMAlertAction("cancel")
            ]
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading {
            CenteredMessage(text: "loading...", color: .wtmDarkBlue)
        } else if model.requests.isEmpty {
            CenteredMessage(
                text: (explicit ? "no pending requests.\n\nwe'd call it a slow day, but it's always like this for you." : "no pending requests.\n\nlooks like no one wants to be your friend.\n\ntragic."),
                font: .wtmRegular(18, relativeTo: .body)
            )
        } else {
            List(model.requests, id: \.uid) { request in
                Button {
                    pending = request
                } label: {
                    HStack(spacing: 12) {
                        RemoteAvatarView(uid: request.uid, urlString: request.profileImageURL, size: 36)
                        Text(request.name)
                            .font(.wtmBold(20, relativeTo: .body))
                            .foregroundStyle(Color.wtmDarkBlue)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.gray)
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.wtmBackground)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
    }
}

// MARK: - Add friends

struct AddFriendsView: View {
    /// What the search box is looking for.
    enum SearchMode: String, CaseIterable, Identifiable {
        case handle
        case phone

        var id: String { rawValue }

        var label: String {
            switch self {
            case .handle: "handle"
            case .phone: "phone number"
            }
        }
    }

    @Environment(\.explicitMode) private var explicit
    var onSearch: (String) -> Void = { _ in }
    var onSearchHandle: (String) -> Void = { _ in }
    var onImportContacts: () -> Void = {}

    @State private var mode: SearchMode = .handle
    @State private var phoneNumber = ""
    @State private var phoneRegion = PhoneNumbers.defaultRegion
    @State private var handle = ""
    @State private var errorTitle = ""
    @State private var errorMessage = ""
    @State private var showError = false

    var body: some View {
        ScreenScaffold(
            title: "add friends",
            subtitle: "find friends by their handle or phone number."
        ) {
            VStack(spacing: 24) {
                Picker("search by", selection: $mode) {
                    ForEach(SearchMode.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)

                switch mode {
                case .handle:
                    HStack(spacing: 2) {
                        Text(verbatim: "@")
                            .foregroundStyle(Color.wtmSecondaryLabel)
                            .accessibilityHidden(true)
                        TextField("joe-mama", text: $handle)
                            .multilineTextAlignment(.leading)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .submitLabel(.search)
                            .onSubmit(search)
                            .accessibilityLabel("friend's handle")
                    }
                    .frame(height: 40)
                    .onboardingField()
                case .phone:
                    PhoneNumberFieldView(text: $phoneNumber, region: $phoneRegion, onSubmit: search)
                        .frame(height: 40)
                        .onboardingField()
                        .accessibilityLabel("friend's phone number")
                }

                PrimaryActionButton(title: "search", action: search)

                Text((explicit ? "or skip the typing and let us snoop through your contacts. we won't tell anyone what we see." : "or, because you're lazy, you can look through your contacts to find friends."))
                    .font(.wtmSubtitle)
                    .foregroundStyle(Color.wtmSecondaryLabel)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)

                PrimaryActionButton(title: "import from contacts", action: onImportContacts)
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            .padding(.top, 24)
        }
        .contentShape(.rect)
        .onTapGesture(perform: dismissKeyboard)
        .tint(.wtmDarkBlue)
        .wtmAlert(errorTitle, isPresented: $showError, message: errorMessage)
    }

    private func search() {
        switch mode {
        case .handle: searchHandle()
        case .phone: searchPhone()
        }
    }

    private func searchHandle() {
        let entered = Handles.normalize(handle)
        guard !entered.isEmpty else {
            return fail("no handle entered", ExplicitMode.flair("type a handle before searching. we can't read minds.", "the box is empty. we're good, but we're not fucking psychic."))
        }
        guard entered != Handles.mine else {
            return fail("slow your roll", ExplicitMode.flair("that's your handle.\nmaybe try making real friends?", "that's your handle.\nwe know you're all you've got, but still."))
        }
        // Anything that couldn't be a handle can't belong to anyone, so say
        // so here rather than on the next screen.
        if let problem = Handles.problem(with: entered), problem != .explicit, problem != .reserved {
            return fail("that's not a handle", problem.message)
        }
        onSearchHandle(entered)
    }

    private func searchPhone() {
        let entered = phoneNumber.trimmingCharacters(in: .whitespaces)

        guard entered.contains(where: \.isNumber) else {
            return fail("no phone number entered", ExplicitMode.flair("please enter a number before continuing.", "the box is empty. we're good, but we're not psychic."))
        }
        // Asked of the numbering plan rather than of the string. The old
        // check was a "+" prefix, which passed "+" followed by anything and
        // failed a perfectly good number typed without a country code.
        // Read as a number from whichever country the field's flag shows.
        guard let e164 = PhoneNumbers.e164(entered, region: phoneRegion) else {
            return fail("incorrect formatting", "that doesn't look like a phone number we can reach. check the country and try again.")
        }
        guard !PhoneNumbers.same(e164, SecureStorage.phoneNumber ?? "") else {
            return fail("slow your roll", ExplicitMode.flair("you can't add yourself as a friend.\nmaybe try making real ones?", "you can't add yourself as a friend.\nwe know you're all you've got, but still."))
        }

        // Handed on in E.164 so the next screen searches for a number rather
        // than for the particular way this one was typed.
        onSearch(e164)
    }

    private func fail(_ title: String, _ message: String) {
        errorTitle = title
        errorMessage = message
        showError = true
    }
}

// MARK: - Verify a friend before adding

@Observable
@MainActor
final class FriendVerifyModel {
    var user: User?
    var isLoading = true
    /// Set when the flow can't continue; the view shows it then pops.
    var blockingMessage: (title: String, message: String)?

    /// Who to look for.
    enum Lookup {
        case phone(String)
        case handle(String)
        /// From a shared profile link.
        case uid(String)
    }

    func search(_ lookup: Lookup) async {
        switch lookup {
        case .phone(let number): await search(phoneNumber: number)
        case .handle(let handle): await search(handle: handle)
        case .uid(let uid): await search(uid: uid)
        }
    }

    private static var linkMissMessage: (String, String) {
        ("user not found", ExplicitMode.flair("that link doesn't lead to anyone.\nthey might have deleted their account.", "that link doesn't lead to anyone.\nthey deleted their account. maybe it was something you said."))
    }

    func search(uid: String) async {
        defer { isLoading = false }
        do {
            let found = try await DatabaseManager.shared.downloadUser(uid: uid)
            guard !found.name.isEmpty, found.name != "user deleted" else {
                blockingMessage = Self.linkMissMessage
                return
            }
            accept(found)
        } catch {
            blockingMessage = Self.linkMissMessage
        }
    }

    private static var handleMissMessage: (String, String) {
        ("user not found", ExplicitMode.flair("nobody's going by that handle.\ncheck the spelling and try again.", "nobody's going by that handle.\nyour friend might be imaginary. that's fine, but they can't use the app."))
    }

    func search(handle: String) async {
        defer { isLoading = false }
        do {
            let found = try await DatabaseManager.shared.findUser(handle: handle)
            guard !found.name.isEmpty else {
                blockingMessage = Self.handleMissMessage
                return
            }
            accept(found)
        } catch {
            blockingMessage = Self.handleMissMessage
        }
    }

    /// Takes a search result unless either of you has blocked the other.
    private func accept(_ found: User) {
        if ReportingManager.shared.userIsBlocked(theirUID: found.uid)
            || ReportingManager.shared.userBlockedYou(theirUID: found.uid) {
            blockingMessage = (
                "user is blocked",
                "either they blocked you or you blocked them.\nwe don't know, though.\nit's not really our business.\n\nsorry for any drama this may cause..."
            )
            return
        }
        user = found
    }

    func search(phoneNumber: String) async {
        defer { isLoading = false }
        do {
            // Goes through the `findUsersByPhone` function: the rules no
            // longer let the client query `users`, and this search matches on
            // the last 10 digits, so "+1..." and a bare number both find the
            // same account rather than only an exact string match.
            let found = try await DatabaseManager.shared.findUser(phoneNumber: phoneNumber)
            guard !found.name.isEmpty else {
                blockingMessage = ("user not found", ExplicitMode.flair("there were no matches given the phone number provided.", "nobody on here has that number.\nare you sure they gave you their real one?"))
                return
            }
            accept(found)
        } catch {
            blockingMessage = ("user not found", ExplicitMode.flair("there were no matches given the phone number provided.", "nobody on here has that number.\nare you sure they gave you their real one?"))
        }
    }

    /// Returns a message to show, or nil when the request went out.
    func sendRequest() async -> (title: String, message: String)? {
        guard let user,
              let uid = SecureStorage.uid,
              let name = UserDefaults.standard.string(forKey: "name"),
              let profileImageURL = UserDefaults.standard.string(forKey: "profileImageURL")
        else {
            return ("error adding friend", ExplicitMode.flair("don't worry.\nwe don't know what happened either.", "don't worry.\nwe have no fucking clue what happened either."))
        }

        guard !LocalCacheManager.shared.isCachedFriend(uid: user.uid) else {
            return ("already friends", "you can't send a friend request to someone you're already friends with.\n\nmaybe if you used the app how it was intended then you wouldn't be stuck here doing stupid stuff like trying to create duplicate friends.")
        }

        do {
            try await DatabaseManager.shared.sendFriendRequest(
                toUID: user.uid,
                fromName: name,
                fromUID: uid,
                profileImageURL: profileImageURL
            )
            return nil
        } catch {
            Log.database.error("error sending friend request: \(error.localizedDescription, privacy: .public)")
            return ("error adding friend", "we couldn't send the request. please try again.")
        }
    }
}

struct FriendVerifyView: View {
    let lookup: FriendVerifyModel.Lookup
    /// Called once a request has been sent, to unwind to the friends list.
    var onFinished: () -> Void = {}

    init(phoneNumber: String, onFinished: @escaping () -> Void = {}) {
        self.lookup = .phone(phoneNumber)
        self.onFinished = onFinished
    }

    init(handle: String, onFinished: @escaping () -> Void = {}) {
        self.lookup = .handle(handle)
        self.onFinished = onFinished
    }

    init(uid: String, onFinished: @escaping () -> Void = {}) {
        self.lookup = .uid(uid)
        self.onFinished = onFinished
    }

    @Environment(\.dismiss) private var dismiss
    @State private var model = FriendVerifyModel()
    @State private var alert: (title: String, message: String)?
    @State private var showAlert = false

    var body: some View {
        PersonDetailLayout(
            title: "add friend",
            user: model.user,
            isLoading: model.isLoading,
            footer: {
                if model.user != nil {
                    VStack(spacing: 8) {
                        Text("add this friend?")
                            .font(.wtmRegular(18, relativeTo: .body))
                            .foregroundStyle(Color.wtmSecondaryLabel)
                        PrimaryActionButton(title: "add friend", action: addFriend)
                    }
                }
            }
        )
        .toolbar {
            if let user = model.user {
                ToolbarItem(placement: .topBarTrailing) {
                    ReportUserButton(uid: user.uid, name: user.name) { dismiss() }
                }
            }
        }
        .task { await model.search(lookup) }
        .onChange(of: model.blockingMessage?.title) { _, _ in
            if let blocking = model.blockingMessage {
                alert = blocking
                showAlert = true
            }
        }
        .tint(.wtmDarkBlue)
        .wtmAlert(
            alert?.title ?? "",
            isPresented: $showAlert,
            message: alert?.message,
            actions: [
                WTMAlertAction("okay", style: .primary) {
                    // Every alert on this screen ends the flow one way or another.
                    if model.blockingMessage != nil { dismiss() } else { onFinished() }
                }
            ]
        )
    }

    private func addFriend() {
        Task {
            if let problem = await model.sendRequest() {
                alert = problem
                showAlert = true
            } else {
                onFinished()
            }
        }
    }
}

// MARK: - Friend detail

/// Somebody else's profile.
///
/// Not the card the "my profile" screen uses. That screen has three rows of
/// controls under its card to balance it; this one has nothing to put there,
/// so the same card left a small tile marooned at the top of an empty page.
/// This borrows the request screen's treatment instead — their picture run
/// full width, dimmed, dissolving into the page, with their name and status
/// over it — and puts the facts in a list underneath.
struct FriendDetailView: View {
    let uid: String
    let name: String
    /// The tab's open requests, so the ones this person is part of can be
    /// listed under their details. Absent where there's nowhere to open them.
    var openRequests: OpenRequestsModel?
    var onOpenRequest: (OpenRequestsModel.Item) -> Void = { _ in }
    /// Starts a bored request aimed at this person. Absent where there's
    /// nowhere to run the flow.
    var onQuickBored: ((User) -> Void)?
    /// Opens one of the groups you're both in. Absent where there's nowhere
    /// to open it, in which case the groups are still listed, just not
    /// tappable.
    var onOpenGroup: ((FriendGroup) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var user: User?
    /// The groups you share with them, read from the local cache.
    @State private var sharedGroups: [FriendGroup] = []
    @State private var isLoading = true
    @State private var alert: (title: String, message: String)?
    @State private var showAlert = false
    /// The side insets the scroll view gives up, handed back to everything
    /// but the picture.
    @State private var sideInsets = EdgeInsets()

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.wtmBackground)
            // Lets the picture run up behind the bar rather than starting
            // below it; the glass buttons float on the artwork.
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                // Sending to the person you're looking at is what you came
                // here to do, so it gets its own filled blue button — the
                // same one the group screen sends with.
                if let onQuickBored, let user {
                    ToolbarItem(placement: .topBarTrailing) {
                        ProminentToolbarButton(
                            systemImage: "plus.bubble",
                            label: "send \(user.name.lowercased()) a bored request"
                        ) {
                            onQuickBored(user)
                        }
                    }

                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }

                if let user {
                    ToolbarItem(placement: .topBarTrailing) {
                        ReportUserButton(uid: user.uid, name: user.name) { dismiss() }
                    }
                }
            }
        .task { await load() }
        .task { await openRequests?.load() }
        .task { loadSharedGroups() }
        .tint(.wtmDarkBlue)
        .wtmAlert(
            alert?.title ?? "",
            isPresented: $showAlert,
            message: alert?.message,
            actions: [WTMAlertAction(ExplicitMode.flair("rude, but okay", "ouch. fair, though."), style: .primary) { dismiss() }]
        )
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            CenteredMessage(text: "loading \(name.lowercased())...", color: .wtmDarkBlue)
        } else if let user {
            ScrollView {
                VStack(spacing: 0) {
                    FriendProfileHeader(user: user, sideInsets: sideInsets)
                    facts(about: user)
                        .padding(.leading, sideInsets.leading)
                        .padding(.trailing, sideInsets.trailing)

                    if let openRequests {
                        ActiveRequestsSection(items: openRequests.items(including: uid), onOpen: onOpenRequest)
                            .padding(.horizontal, WTMLayout.sideMargin)
                            .padding(.bottom, 24)
                            .padding(.leading, sideInsets.leading)
                            .padding(.trailing, sideInsets.trailing)
                    }

                    if !sharedGroups.isEmpty {
                        sharedGroupsSection
                            // Clear of the fade when there's no facts card
                            // above to hold it off.
                            .padding(.top, factRows(for: user).isEmpty ? 32 : 0)
                            .padding(.leading, sideInsets.leading)
                            .padding(.trailing, sideInsets.trailing)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // On the scroll view rather than on the picture inside it: a
            // scroll view insets its content below the bar and in from the
            // sides, and nothing the content does to its own safe area gets
            // it back out again — which left a band of bare background above
            // the photo, and beside it on iPhone Duo, where the status bar
            // and toolbar sit in a vertical bar along one edge.
            .ignoresSafeArea(edges: [.top, .horizontal])
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { sideInsets = $0 }
        }
    }

    /// The things about them that aren't on the picture, as a list under it.
    ///
    /// Tips aren't among them: the stars under their name already say it, and
    /// spelling it out again a few points below was the same fact twice. Tap
    /// the stars for what they mean.
    @ViewBuilder
    private func facts(about user: User) -> some View {
        let rows = factRows(for: user)
        // A hidden number can leave nothing to list, and an empty card reads
        // as a bug.
        if !rows.isEmpty {
            factsCard(rows)
        }
    }

    /// Built as a list first so the dividers only go between rows that are
    /// actually there, whichever of them someone has.
    private func factRows(for user: User) -> [(icon: String, text: String)] {
        var rows: [(icon: String, text: String)] = []
        if let handle = user.handle {
            // The "at" icon already says it's a handle, so no "@" in the text.
            rows.append(("at", handle))
        }
        if !user.hidesPhoneNumber {
            rows.append(("phone", user.phoneNumber))
        }
        if !user.joinedTime.isEmpty {
            rows.append(("calendar", "joined \(user.joinedTime.lowercased())"))
        }
        return rows
    }

    private func factsCard(_ rows: [(icon: String, text: String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                if index > 0 {
                    Divider().padding(.leading, 54)
                }
                factRow(icon: rows[index].icon, text: rows[index].text)
            }
        }
        .padding(.vertical, 4)
        .background(Color.wtmGroupedCard)
        .clipShape(RoundedRectangle(cornerRadius: WTMLayout.cardCornerRadius))
        .padding(.horizontal, WTMLayout.sideMargin)
        // Clear of the fade rather than butted against it: the picture
        // dissolves into the page, so a card starting right at the header's
        // edge looks like it's still part of the gradient.
        .padding(.top, 32)
        .padding(.bottom, 24)
    }

    private func factRow(icon: String, text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.wtmDarkBlue)
                .frame(width: 26)

            Text(text)
                .font(.wtmRegular(17, relativeTo: .body))
                .foregroundStyle(Color.wtmDarkBlue)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .accessibilityElement(children: .combine)
    }

    /// The groups you're both in, under the same small header the open
    /// requests use, as one card with a row per group.
    private var sharedGroupsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("groups you're both in")
                .font(.wtmBold(13, relativeTo: .caption))
                .foregroundStyle(Color.wtmSecondaryLabel)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(sharedGroups.indices, id: \.self) { index in
                    if index > 0 {
                        Divider().padding(.leading, 54)
                    }
                    sharedGroupRow(sharedGroups[index])
                }
            }
            .padding(.vertical, 4)
            .background(Color.wtmGroupedCard)
            .clipShape(RoundedRectangle(cornerRadius: WTMLayout.cardCornerRadius))
        }
        .padding(.horizontal, WTMLayout.sideMargin)
        .padding(.bottom, 24)
    }

    @ViewBuilder
    private func sharedGroupRow(_ group: FriendGroup) -> some View {
        if let onOpenGroup {
            Button { onOpenGroup(group) } label: {
                sharedGroupLabel(group, showsChevron: true)
            }
            .buttonStyle(.plain)
        } else {
            sharedGroupLabel(group, showsChevron: false)
        }
    }

    private func sharedGroupLabel(_ group: FriendGroup, showsChevron: Bool) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "person.3")
                .font(.system(size: 16, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.wtmDarkBlue)
                .frame(width: 26)

            Text(group.name.lowercased())
                .font(.wtmRegular(17, relativeTo: .body))
                .foregroundStyle(Color.wtmDarkBlue)
                .lineLimit(1)

            Spacer(minLength: 8)

            Text(peopleCountText(group))
                .font(.wtmThin(13, relativeTo: .footnote))
                .foregroundStyle(Color.wtmSecondaryLabel)

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func peopleCountText(_ group: FriendGroup) -> String {
        let count = group.people?.count ?? 0
        return count == 1 ? "1 person" : "\(count) people"
    }

    /// From the cache the groups tab keeps, so this costs no network trip.
    /// Direct groups are already left out of it; they're just the two of you.
    private func loadSharedGroups() {
        sharedGroups = LocalCacheManager.shared.cachedFriendGroups()
            .filter { $0.people?.contains(uid) == true }
    }

    private func load() async {
        defer { isLoading = false }

        if ReportingManager.shared.userIsBlocked(theirUID: uid)
            || ReportingManager.shared.userBlockedYou(theirUID: uid) {
            fail("user is blocked", "either they blocked you or you blocked them.\nwe don't know, though.\nit's not really our business.\n\nsorry for any drama this may cause...")
            return
        }

        do {
            let found = try await DatabaseManager.shared.downloadUser(uid: uid)
            guard !found.name.isEmpty else {
                fail("friend not found", ExplicitMode.flair("we appear to be stuck inside a white void where your friends don't exist.\n\nor maybe it's just real life?", "we appear to be stuck inside a white void where your friends don't exist.\n\nyou'd think you'd be used to that by now."))
                return
            }
            user = found
        } catch {
            fail("friend not found", ExplicitMode.flair("we appear to be stuck inside a white void where your friends don't exist.\n\nor maybe it's just real life?", "we appear to be stuck inside a white void where your friends don't exist.\n\nyou'd think you'd be used to that by now."))
        }
    }

    private func fail(_ title: String, _ message: String) {
        alert = (title, message)
        showAlert = true
    }
}

/// Their picture, run full width and dissolved into the page, with their name
/// and status sitting on it.
///
/// Same construction as the request screen's banner — sized and clipped
/// before anything is composited on top, an even dim for the photos that are
/// nearly white, a scrim concentrated where the text is, and a fade into the
/// background at the bottom.
private struct FriendProfileHeader: View {
    let user: User
    /// The side insets the scroll view gives up, so the caption stays clear
    /// of a side bar the picture runs under.
    var sideInsets = EdgeInsets()

    /// Taller than the caption needs so the picture reaches down into what
    /// would otherwise be empty page. It starts at the very top of the
    /// display, so the first ~60pt of this is behind the status bar and the
    /// toolbar buttons.
    private static let height: CGFloat = 450

    @State private var showTipExplainer = false

    var body: some View {
        banner
            .overlay(alignment: .bottomLeading) { caption }
            .tint(.wtmDarkBlue)
            .wtmAlert("gold stars", isPresented: $showTipExplainer, message: tipExplanation)
    }

    /// What the stars mean, in as many words as the person has stars.
    private var tipExplanation: String {
        let them = user.name.lowercased()
        let trips = user.tips == 1 ? "once" : "\(user.tips) times"
        return "a star for every time somebody's chipped in through the tip jar.\n\n\(them) has done it \(trips).\n\nif you'd like one of your own, the tip jar is in settings, under \"about this app\"."
    }

    /// Three layers: the blue floor, their picture once it's downloaded, and
    /// the treatment over both.
    ///
    /// Only the middle one ever changes. The gradients are drawn whether or
    /// not a photo has arrived, so one landing cross-dissolves behind a
    /// treatment that doesn't move.
    private var banner: some View {
        ZStack {
            Color.wtmDarkBlue
            photo
            ProfileBannerTreatment()
        }
        .frame(height: Self.height)
        .clipped()
    }

    /// Nothing at all until the picture lands, then a cross-dissolve — the
    /// transaction supplies the animation `CachedImage` otherwise runs its
    /// phase changes without. Someone whose face is already cached skips
    /// straight to `.success`, so there's nothing to dissolve.
    @ViewBuilder
    private var photo: some View {
        if let vibe = CustomVibe(profileImageURL: user.profileImageURL) {
            // A vibe picture draws live rather than as its still copy.
            HomemadeArtwork(vibe: vibe, animated: true)
        } else if let url = RemoteAvatarView.pictureURL(from: user.profileImageURL) {
            CachedImage(
                url: url,
                transaction: Transaction(animation: .easeInOut(duration: 0.45))
            ) { phase in
                if case .success(let image) = phase {
                    // The size comes from the clear layer, not from the
                    // picture: a `scaledToFill` image reports the size it
                    // grew to, and a frame around it takes the larger of
                    // that and what was proposed — which would anchor the
                    // caption to the overflowing photo rather than to the
                    // visible header, pushing it off the side of the screen.
                    Color.clear
                        .overlay { image.resizable().scaledToFill() }
                        .clipped()
                        .transition(.opacity)
                }
            }
        }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(user.name.lowercased())
                .font(.wtmBold(34, relativeTo: .largeTitle))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.7)

            // Tappable, because the stars are now the only thing on the screen
            // that says anything about tipping and a row of gold stars under
            // somebody's name doesn't explain itself.
            if user.tips > 0 {
                Button { showTipExplainer = true } label: {
                    TipStarsView(count: user.tips, size: 17)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("explains what the stars mean")
            }

            if let status = Status(loaded: user.status) {
                ExplicitGate(text: user.substatus) { shown in
                    StatusPill(status: status, substatus: shown)
                }
            }
        }
        .padding(.horizontal, WTMLayout.sideMargin)
        // Kept clear of a side bar the picture runs under.
        .padding(.leading, sideInsets.leading)
        .padding(.trailing, sideInsets.trailing)
        // Sits above the fade, so the text stays on the dark part of the
        // scrim and reads in both appearances.
        .padding(.bottom, 150)
    }

}

/// The profile card with a caller-supplied footer under it, used by the
/// add-friend screen — where the card is a preview of someone you haven't met
/// yet and the footer is the button that adds them.
private struct PersonDetailLayout<Footer: View>: View {
    let title: String
    let user: User?
    let isLoading: Bool
    @ViewBuilder let footer: Footer

    var body: some View {
        ScreenScaffold(title: title) {
            VStack(spacing: 16) {
                if isLoading {
                    CenteredMessage(text: "loading...", color: .wtmDarkBlue)
                } else if let user {
                    ProfileHeroCard(
                        name: user.name.lowercased(),
                        details: details(for: user),
                        copyableDetails: user.hidesPhoneNumber ? [] : [user.phoneNumber],
                        tips: user.tips,
                        status: Status(loaded: user.status),
                        substatus: user.substatus
                    ) {
                        RemoteAvatarView(uid: user.uid, urlString: user.profileImageURL, size: 120)
                    }

                    footer
                }
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            .padding(.top, 12)
            .frame(maxWidth: .infinity)
        }
    }

    /// The small print under the name. "joined" only appears on profiles
    /// fetched whole — the cached copies the friends list renders from don't
    /// carry it, and a bare "joined" with nothing after it reads as a bug.
    private func details(for user: User) -> [String] {
        var lines = user.hidesPhoneNumber ? [] : [user.phoneNumber]
        if let handle = user.handle {
            lines.insert(Handles.display(handle), at: 0)
        }
        if !user.joinedTime.isEmpty {
            lines.append("joined \(user.joinedTime.lowercased())")
        }
        return lines
    }
}

#Preview {
    FriendsTabView()
        .environment(DeepLinkRouter.shared)
}
