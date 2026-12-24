//
//  GroupsTabView.swift
//  wtm?
//
//  The "groups" tab: the group list, a group's detail/member list, and picking
//  a friend to add. Replaces GroupDetailViewController, AddPeopleViewController
//  and the thin FriendGroupsViewController host.
//

import SwiftUI

// MARK: - Routes

enum GroupsRoute: Hashable {
    case detail(groupID: String)
    case friendDetail(uid: String, name: String)
    /// Someone in a shared group who isn't a friend yet.
    case verify(phoneNumber: String)
    /// An open request, opened from the group it went to or a member's profile.
    case request(requestID: String)

    // The bored flow, run here rather than in the home tab, so starting a
    // request from a group doesn't cost you your place in this one.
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

extension GroupsRoute: NavigationRoute {
    /// A profile is the same screen whatever name it was opened under.
    func showsSameScreen(as other: GroupsRoute) -> Bool {
        switch (self, other) {
        case (.friendDetail(let a, _), .friendDetail(let b, _)): a == b
        default: self == other
        }
    }
}

// MARK: - Root

struct GroupsTabView: View {
    @State private var path: [GroupsRoute] = []
    @Environment(DeepLinkRouter.self) private var deepLinks
    /// Open requests, for listing the ones a group or member is in.
    @State private var openRequests = OpenRequestsModel()

    var body: some View {
        NavigationStack(path: $path) {
            FriendGroupsView(
                onSelectGroup: { path.navigate(to: .detail(groupID: $0.groupID)) },
                onCreateGroup: createGroup
            )
            .navigationDestination(for: GroupsRoute.self) { route in
                destination(for: route)
            }
        }
        .tint(.wtmDarkBlue)
        .task(id: deepLinks.groupID) { openNotifiedGroup() }
    }

    /// Opens the group a "you were added" push pointed at.
    private func openNotifiedGroup() {
        guard let groupID = deepLinks.groupID else { return }

        // Replaces the stack so the group sits right on top of the list.
        path = [.detail(groupID: groupID)]

        // Cleared so coming back to this tab doesn't push it again.
        deepLinks.clearGroup()

        // The group is new to this device, so the cached list behind it won't
        // have it until it's refreshed. Its own task, because clearing the link
        // above cancels the `.task(id:)` this runs in.
        if let uid = SecureStorage.uid {
            Task { await LocalCacheManager.shared.refreshFromNetwork(myUID: uid) }
        }
    }

    @ViewBuilder
    private func destination(for route: GroupsRoute) -> some View {
        switch route {
        case .detail(let groupID):
            GroupDetailView(
                groupID: groupID,
                openRequests: openRequests,
                onOpenRequest: { path.navigate(to: .request(requestID: $0.id)) },
                onOpenFriend: { path.navigate(to: .friendDetail(uid: $0.uid, name: $0.name)) },
                onOpenStranger: { path.navigate(to: .verify(phoneNumber: $0.phoneNumber)) },
                onQuickBored: { group in
                    path.append(.boredActivity(.group(
                        groupID: group.groupID,
                        name: group.name,
                        people: group.people ?? []
                    )))
                }
            )
        case .friendDetail(let uid, let name):
            FriendDetailView(
                uid: uid,
                name: name,
                openRequests: openRequests,
                onOpenRequest: { path.navigate(to: .request(requestID: $0.id)) },
                onQuickBored: { user in
                    path.append(.boredActivity(.friend(uid: user.uid, name: user.name)))
                },
                onOpenGroup: { path.navigate(to: .detail(groupID: $0.groupID)) }
            )
        case .verify(let phoneNumber):
            FriendVerifyView(phoneNumber: phoneNumber, onFinished: { path.removeLast() })
        case .request(let requestID):
            if let item = openRequests.items.first(where: { $0.id == requestID }) {
                RequestDetailView(
                    group: item.group,
                    request: item.request,
                    onOpenFriend: { path.navigate(to: .friendDetail(uid: $0.uid, name: $0.name)) },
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

    /// Takes the bored flow's screens back off the stack, leaving the group or
    /// profile it was started from on screen.
    private func popBoredFlow() {
        while let last = path.last, last.isBoredStep {
            path.removeLast()
        }
    }

    private func createGroup(named name: String) {
        guard let uid = SecureStorage.uid else { return }
        Task {
            do {
                let groupID = try await DatabaseManager.shared.createGroup(name: name, ownerUID: uid)
                path.append(.detail(groupID: groupID))
            } catch {
                Log.database.error("error creating group: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

// MARK: - Group detail

@Observable
@MainActor
final class GroupDetailModel {
    var group: FriendGroup?
    var members: [User] = []
    var isLoading = true
    var failed = false
    var errorMessage: String?

    func load(groupID: String) async {
        defer { isLoading = false }
        do {
            let group = try await DatabaseManager.shared.loadGroup(groupID: groupID)
            self.group = group

            let uids = group.people ?? []
            guard !uids.isEmpty else { return }

            // Reads every member concurrently by document id, de-duplicated
            // in the helper rather than here.
            members = await DatabaseManager.shared.downloadUsers(uids: uids)
                .sorted { $0.name.sortsBefore($1.name) }

            if members.isEmpty { failed = true }
        } catch {
            Log.database.error("error loading group: \(error.localizedDescription, privacy: .public)")
            failed = true
        }
    }

    func rename(to name: String) async {
        guard let group else { return }
        do {
            try await DatabaseManager.shared.renameGroup(groupID: group.groupID, name: name)
            self.group = FriendGroup(
                name: name,
                groupID: group.groupID,
                people: group.people,
                isDirect: group.isDirectGroup
            )
        } catch {
            errorMessage = ExplicitMode.flair("something went wrong when we tried to save your new group name. please try again.", "the group name didn't save. maybe the group voted it down. try again.")
        }
    }

    /// Takes someone out of the group. The row is dropped locally on success so
    /// the list doesn't have to make a round trip to catch up.
    func remove(_ member: User) async {
        guard let group else { return }
        do {
            try await DatabaseManager.shared.removePersonFromGroup(groupID: group.groupID, uid: member.uid)
            members.removeAll { $0.uid == member.uid }
            self.group = FriendGroup(
                name: group.name,
                groupID: group.groupID,
                people: (group.people ?? []).filter { $0 != member.uid },
                isDirect: group.isDirectGroup
            )
        } catch {
            Log.database.error("error removing person from group: \(error.localizedDescription, privacy: .public)")
            errorMessage = ExplicitMode.flair("we couldn't remove them from this group. please try again.", "they're not going anywhere. like a barnacle, or herpes. try again.")
        }
    }

    /// Returns false when the person is already in the group.
    func leave() async -> Bool {
        guard let group, let uid = SecureStorage.uid else { return false }
        do {
            try await DatabaseManager.shared.removePersonFromGroup(groupID: group.groupID, uid: uid)
            // The refresh is what drops the group locally: the server no
            // longer lists this user among its people, so it prunes out.
            await LocalCacheManager.shared.refreshFromNetwork(myUID: uid)
            return true
        } catch {
            Log.database.error("error leaving group: \(error.localizedDescription, privacy: .public)")
            errorMessage = ExplicitMode.flair("we couldn't remove you from this group. please try again.", "you couldn't leave. they're not done with you yet. try again.")
            return false
        }
    }

    var peopleSummary: String {
        members.count == 1
            ? "you're the only one in this group!"
            : "\(members.count) people in this group"
    }
}

struct GroupDetailView: View {
    let groupID: String
    /// The tab's open requests, so the ones sent to this group can be listed
    /// above its members.
    var openRequests: OpenRequestsModel?
    var onOpenRequest: (OpenRequestsModel.Item) -> Void = { _ in }
    var onOpenFriend: (User) -> Void = { _ in }
    var onOpenStranger: (User) -> Void = { _ in }
    /// Starts a bored request aimed at this group.
    var onQuickBored: ((FriendGroup) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var model = GroupDetailModel()
    @State private var isRenaming = false
    @State private var draftName = ""
    @State private var showLeaveConfirm = false
    @State private var showProfanity = false
    @State private var notice: (title: String, message: String)?
    @State private var showNotice = false
    @State private var memberPendingRemoval: User?
    @State private var showAddPeople = false

    // The screen and its seven dialogs are spread over three expressions:
    // together in one chain they're more than the type-checker will take.
    var body: some View {
        screenWithGroupActions
            .wtmAlert(
                "ok, potty mouth",
                isPresented: $showProfanity,
                message: ExplicitMode.nameRejection(isGroup: true)
            )
            .wtmAlert(notice?.title ?? "", isPresented: $showNotice, message: notice?.message)
            .wtmAlert(
                "group members not found",
                isPresented: Bindable(model).failed,
                message: ExplicitMode.flair("we appear to be stuck inside a white void where your group members don't exist.\n\nor maybe you just don't have any friends?", "we appear to be stuck inside a white void where your group members don't exist.\n\nor this group is just you talking to yourself again."),
                actions: [WTMAlertAction(ExplicitMode.flair("rude, but okay", "ouch. fair, though."), style: .primary) { dismiss() }]
            )
    }

    private var screenWithGroupActions: some View {
        screen
            .tint(.wtmDarkBlue)
            .wtmAlert("remove from group", item: $memberPendingRemoval) { member in
                "\(member.uid == SecureStorage.uid ? "you" : member.name.lowercased()) will no longer get bored requests sent to this group."
            } actions: { member in
                [
                    WTMAlertAction(
                        "remove \(member.uid == SecureStorage.uid ? "you" : member.name.lowercased())",
                        style: .destructivePrimary
                    ) {
                        Task { await model.remove(member) }
                    },
                    WTMAlertAction("cancel")
                ]
            }
            // `errorMessage` was being set by `rename` and never shown anywhere.
            .wtmAlert("something went wrong", item: Bindable(model).errorMessage) { message in
                message
            } actions: { _ in
                [WTMAlertAction("okay", style: .primary)]
            }
            .wtmAlert(
                "change group name",
                isPresented: $isRenaming,
                message: "enter a new name for the group.",
                textField: WTMAlertTextField("ex. the dream team", text: $draftName),
                actions: [
                    WTMAlertAction("save", style: .primary) { rename() },
                    WTMAlertAction("cancel")
                ]
            )
            .wtmAlert(
                "leave group",
                isPresented: $showLeaveConfirm,
                message: "are you sure you want to leave this group?",
                actions: [
                    WTMAlertAction("leave", style: .destructivePrimary) {
                        Task { if await model.leave() { dismiss() } }
                    },
                    WTMAlertAction("cancel")
                ]
            )
    }

    private var screen: some View {
        ScreenScaffold(title: model.group?.name.lowercased() ?? "group", scrolls: false) {
            content
        }
        .toolbar {
            // Sending to the group you're looking at is the thing this screen
            // is for, so it gets a prominent button of its own rather than a
            // line in the overflow menu.
            if let onQuickBored, let group = model.group {
                ToolbarItem(placement: .topBarTrailing) {
                    ProminentToolbarButton(
                        systemImage: "plus.bubble",
                        label: "send a bored request to this group"
                    ) {
                        onQuickBored(group)
                    }
                }

                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }

            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("add people", systemImage: "person.badge.plus") { showAddPeople = true }
                    Button("change name", systemImage: "pencil") {
                        draftName = ""
                        isRenaming = true
                    }
                    // Its own section, so the destructive one gets a divider
                    // above it.
                    Section {
                        Button("leave group", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            showLeaveConfirm = true
                        }
                        // The destructive role reddens the title, but the glyph
                        // keeps inheriting the stack's `.tint(.wtmDarkBlue)` —
                        // tint is always respected, so it has to be overridden
                        // here for the icon to match the label.
                        .tint(.red)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .plainToolbarSymbol()
                .accessibilityLabel("group options")
            }
        }
        .task { await model.load(groupID: groupID) }
        .task { await openRequests?.load() }
        .sheet(isPresented: $showAddPeople) {
            AddPeopleView(
                groupID: groupID,
                existingUIDs: Set(model.group?.people ?? []),
                onAdded: { Task { await model.load(groupID: groupID) } }
            )
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading {
            CenteredMessage(text: "loading...", color: .wtmDarkBlue)
        } else {
            Text(model.peopleSummary)
                .font(.wtmThin(15, relativeTo: .subheadline))
                .foregroundStyle(Color.wtmSecondaryLabel)
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.top, 4)

            List {
                // Members first, on a card like a friend's details, so who's
                // in the group is the first thing you see.
                Section {
                    ForEach(model.members, id: \.uid) { member in
                        memberRow(member)
                    }
                }

                // In the list rather than below it, so the cards scroll with
                // everything else instead of squeezing the members.
                if let requests = openRequests?.items(inGroup: groupID), !requests.isEmpty {
                    Section {
                        ActiveRequestsSection(items: requests, onOpen: onOpenRequest)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .scrollContentBackground(.hidden)
        }
    }

    private func memberRow(_ member: User) -> some View {
        Button {
            open(member)
        } label: {
            CompactPersonRow(user: member)
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.wtmGroupedCard)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .swipeActions(edge: .trailing) {
            // Your own row is left alone — "leave group" in the overflow
            // menu is the same action with the right name on it.
            if member.uid != SecureStorage.uid {
                Button("remove", systemImage: "person.badge.minus", role: .destructive) {
                    memberPendingRemoval = member
                }
                // The destructive role alone leaves the swipe button
                // on the navigation stack's blue tint, which reads as
                // an ordinary action rather than a removal.
                .tint(Color.wtmDarkRed)
            }
        }
    }

    private func rename() {
        let trimmed = draftName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !ProfanityManager.shared.checkForProfanity(in: trimmed) else {
            showProfanity = true
            return
        }
        Task { await model.rename(to: trimmed) }
    }

    private func open(_ member: User) {
        guard member.name != "user deleted" else {
            return notify("user deleted", ExplicitMode.flair("sorry, we don't specialize in communicating with ghosts.", "they deleted their account.\n\nmaybe it was something you said."))
        }
        guard member.uid != SecureStorage.uid else {
            return notify("chill out, dude", ExplicitMode.flair("you can't stalk yourself, weirdo.", "you can't stalk yourself, weirdo.\n\nthat's what the front camera is for."))
        }
        if ReportingManager.shared.userIsBlocked(theirUID: member.uid)
            || ReportingManager.shared.userBlockedYou(theirUID: member.uid) {
            return notify("user blocked", ExplicitMode.flair("either you blocked this person, or they blocked you.\n\nquit it with these toxic friends!", "either you blocked this person, or they blocked you.\n\nwe don't ask questions. we just assume it was you."))
        }

        if LocalCacheManager.shared.isCachedFriend(uid: member.uid) {
            onOpenFriend(member)
        } else {
            onOpenStranger(member)
        }
    }

    private func notify(_ title: String, _ message: String) {
        notice = (title, message)
        showNotice = true
    }
}

// MARK: - Add people

/// Presented as a sheet so picking several people is one self-contained task
/// that either commits or is thrown away. It used to be a pushed screen where
/// each tap added one person and popped, so adding three people meant three
/// round trips through the navigation stack — and picking someone already in
/// the group got you told off instead of simply not being offered.
struct AddPeopleView: View {
    @Environment(\.explicitMode) private var explicit
    let groupID: String
    /// Already in the group, so they're listed as present rather than pickable.
    var existingUIDs: Set<String> = []
    var onAdded: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var friends: [User] = []
    @State private var selected: Set<String> = []
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScreenScaffold(title: "add people", subtitle: subtitle, scrolls: false) {
                content
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                    }
                    .plainToolbarSymbol()
                    .accessibilityLabel("cancel")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    if selected.isEmpty || isSaving {
                        Button {} label: {
                            Image(systemName: "checkmark")
                        }
                        .plainToolbarSymbol()
                        .disabled(true)
                        .accessibilityLabel("add")
                    } else {
                        // Filled blue once there's something to commit, matching
                        // the send button on the bored flow.
                        ProminentToolbarButton(
                            systemImage: "checkmark",
                            label: "add \(selected.count) \(selected.count == 1 ? "person" : "people")",
                            action: save
                        )
                    }
                }
            }
            .task { await load() }
            .tint(.wtmDarkBlue)
            .wtmAlert("error adding people", item: $errorMessage) { message in
                message
            } actions: { _ in
                [WTMAlertAction("okay", style: .primary)]
            }
        }
        .tint(.wtmDarkBlue)
    }

    private var subtitle: String {
        selected.isEmpty
            ? (explicit ? "pick the friends you'd like to drag into this mess." : "pick the friends you'd like to add to this group.")
            : "\(selected.count) selected."
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            CenteredMessage(text: "loading...", color: .wtmDarkBlue)
        } else if friends.isEmpty {
            CenteredMessage(
                text: (explicit ? "you don't have any friends to add.\n\nit's going to be a very intimate group." : "you don't have any friends to add.\n\nmaybe go make some first?"),
                font: .wtmRegular(15, relativeTo: .subheadline)
            )
        } else {
            List(friends, id: \.uid) { friend in
                let isPresent = existingUIDs.contains(friend.uid)

                Button {
                    toggle(friend.uid)
                } label: {
                    HStack(spacing: 8) {
                        CompactPersonRow(
                            user: friend,
                            accessory: isPresent ? .none : .checkbox(isOn: selected.contains(friend.uid))
                        )
                        if isPresent {
                            Text("already in")
                                .font(.wtmThin(12, relativeTo: .caption))
                                .foregroundStyle(Color.wtmTertiaryLabel)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(isPresent)
                .opacity(isPresent ? 0.45 : 1)
                .listRowBackground(Color.wtmBackground)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .scrollContentBackground(.hidden)
        }
    }

    private func load() async {
        defer { isLoading = false }
        // Read from the local cache rather than firing one Firestore query per
        // friend the way the old controller did.
        friends = LocalCacheManager.shared.cachedFriendUsers(excluding: nil)
            .filter {
                !ReportingManager.shared.userIsBlocked(theirUID: $0.uid)
                    && !ReportingManager.shared.userBlockedYou(theirUID: $0.uid)
            }
    }

    private func toggle(_ uid: String) {
        withAnimation(.snappy) {
            if selected.contains(uid) {
                selected.remove(uid)
            } else {
                selected.insert(uid)
            }
        }
    }

    private func save() {
        guard !selected.isEmpty else { return }
        isSaving = true
        Task {
            do {
                try await DatabaseManager.shared.addPeopleToGroup(groupID: groupID, uids: Array(selected))
                onAdded()
                dismiss()
            } catch {
                Log.database.error("error adding people to group: \(error.localizedDescription, privacy: .public)")
                errorMessage = ExplicitMode.flair("we couldn't add them to the group. please try again.", "we couldn't add them. maybe they sensed it coming. try again.")
                isSaving = false
            }
        }
    }
}

#Preview {
    GroupsTabView()
        .environment(DeepLinkRouter.shared)
}
