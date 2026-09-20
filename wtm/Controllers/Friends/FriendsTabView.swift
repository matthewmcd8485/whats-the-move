//
//  FriendsTabView.swift
//  wtm?
//
//  The "friends" tab: my friends, incoming requests, adding by phone number,
//  importing from contacts, and the person detail screen.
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
    case detail(uid: String, name: String)

    // The bored flow, run here rather than in the home tab. Starting a
    // request from a friend's profile shouldn't throw you across the tab bar
    // and lose your place in the friends list — so the same three screens are
    // pushed onto this stack, and finishing unwinds to the profile you
    // started from.
    case boredActivity(BoredPreselection)
    case boredRecipients(mood: NotificationTitle, preselection: BoredPreselection)
    case boredSending(SendRequest)

    /// Whether this is one of the bored flow's screens, so finishing a send
    /// knows how far to unwind.
    var isBoredStep: Bool {
        switch self {
        case .boredActivity, .boredRecipients, .boredSending: true
        default: false
        }
    }
}

// MARK: - Root

struct FriendsTabView: View {
    @State private var path: [FriendsRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            MyFriendsView(
                onSelectFriend: { user in
                    path.append(.detail(uid: user.uid, name: user.name))
                },
                onTapRequests: { path.append(.requests) },
                onTapAddFriends: { path.append(.addFriends) }
            )
            .navigationDestination(for: FriendsRoute.self) { route in
                destination(for: route)
            }
        }
        .tint(.wtmDarkBlue)
    }

    @ViewBuilder
    private func destination(for route: FriendsRoute) -> some View {
        switch route {
        case .requests:
            RequestsView()
        case .addFriends:
            AddFriendsView(
                onSearch: { path.append(.verify(phoneNumber: $0)) },
                onImportContacts: { path.append(.importContacts) }
            )
        case .importContacts:
            ImportContactsView(onSelect: { path.append(.verify(phoneNumber: $0)) })
        case .verify(let phoneNumber):
            FriendVerifyView(phoneNumber: phoneNumber, onFinished: { path.removeAll() })
        case .detail(let uid, let name):
            FriendDetailView(uid: uid, name: name) { user in
                path.append(.boredActivity(.friend(uid: user.uid, name: user.name)))
            }
        case .boredActivity(let preselection):
            ActivityView(onSelect: { path.append(.boredRecipients(mood: $0, preselection: preselection)) })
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
    @State private var model = RequestsModel()
    @State private var pending: FriendRequest?

    var body: some View {
        ScreenScaffold(title: "requests", scrolls: false) {
            content
        }
        .task { await model.load() }
        // Restores the blue for everything above it, so only the dialog below
        // picks up the neutral tint `plainDialogButtons` puts in the environment.
        .tint(.wtmDarkBlue)
        .confirmationDialog(
            "wow, you have friends!",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { request in
            Button("accept") {
                Task { await model.accept(request) }
            }
            Button("delete", role: .destructive) { model.decline(request) }
            Button("cancel", role: .cancel) {}
        } message: { request in
            Text("add \(request.name) as a friend?")
        }
        .plainDialogButtons()
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading {
            CenteredMessage(text: "loading...", color: .wtmDarkBlue)
        } else if model.requests.isEmpty {
            CenteredMessage(
                text: "no pending requests.\n\nlooks like no one wants to be your friend.\n\ntragic.",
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
    var onSearch: (String) -> Void = { _ in }
    var onImportContacts: () -> Void = {}

    @State private var phoneNumber = ""
    @State private var errorTitle = ""
    @State private var errorMessage = ""
    @State private var showError = false

    var body: some View {
        ScreenScaffold(
            title: "add friends",
            subtitle: "add friends by phone number using the search bar above."
        ) {
            VStack(spacing: 24) {
                PhoneNumberFieldView(text: $phoneNumber, onSubmit: search)
                    .frame(height: 40)
                    .onboardingField()
                    .accessibilityLabel("friend's phone number")

                PrimaryActionButton(title: "search", action: search)

                Text("or, because you're lazy, you can look through your contacts to find friends.")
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
        // Restores the blue for everything above it, so only the alert below
        // picks up the neutral tint `plainDialogButtons` puts in the environment.
        .tint(.wtmDarkBlue)
        .alert(errorTitle, isPresented: $showError) {
            Button("okay", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .plainDialogButtons()
    }

    private func search() {
        let entered = phoneNumber.trimmingCharacters(in: .whitespaces)

        guard entered.contains(where: \.isNumber) else {
            return fail("no phone number entered", "please enter a number before continuing.")
        }
        // Asked of the numbering plan rather than of the string. The old
        // check was a "+" prefix, which passed "+" followed by anything and
        // failed a perfectly good number typed without a country code.
        guard PhoneNumbers.isValid(entered) else {
            return fail("incorrect formatting", "that doesn't look like a phone number we can reach. check the country and try again.")
        }
        guard !PhoneNumbers.same(entered, SecureStorage.phoneNumber ?? "") else {
            return fail("slow your roll", "you can't add yourself as a friend.\nmaybe try making real ones?")
        }

        // Handed on in E.164 so the next screen searches for a number rather
        // than for the particular way this one was typed.
        onSearch(PhoneNumbers.e164(entered) ?? entered)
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

    func search(phoneNumber: String) async {
        defer { isLoading = false }
        do {
            // Goes through the `findUsersByPhone` function: the rules no
            // longer let the client query `users`, and this search matches on
            // the last 10 digits, so "+1..." and a bare number both find the
            // same account rather than only an exact string match.
            let found = try await DatabaseManager.shared.findUser(phoneNumber: phoneNumber)
            guard !found.name.isEmpty else {
                blockingMessage = ("user not found", "there were no matches given the phone number provided.")
                return
            }
            if ReportingManager.shared.userIsBlocked(theirUID: found.uid)
                || ReportingManager.shared.userBlockedYou(theirUID: found.uid) {
                blockingMessage = (
                    "user is blocked",
                    "either they blocked you or you blocked them.\nwe don't know, though.\nit's not really our business.\n\nsorry for any drama this may cause..."
                )
                return
            }
            user = found
        } catch {
            blockingMessage = ("user not found", "there were no matches given the phone number provided.")
        }
    }

    /// Returns a message to show, or nil when the request went out.
    func sendRequest() async -> (title: String, message: String)? {
        guard let user,
              let uid = SecureStorage.uid,
              let name = UserDefaults.standard.string(forKey: "name"),
              let profileImageURL = UserDefaults.standard.string(forKey: "profileImageURL")
        else {
            return ("error adding friend", "don't worry.\nwe don't know what happened either.")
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
    let phoneNumber: String
    /// Called once a request has been sent, to unwind to the friends list.
    var onFinished: () -> Void = {}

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
        .task { await model.search(phoneNumber: phoneNumber) }
        .onChange(of: model.blockingMessage?.title) { _, _ in
            if let blocking = model.blockingMessage {
                alert = blocking
                showAlert = true
            }
        }
        // Restores the blue for everything above it, so only the alert below
        // picks up the neutral tint `plainDialogButtons` puts in the environment.
        .tint(.wtmDarkBlue)
        .alert(alert?.title ?? "", isPresented: $showAlert) {
            Button("okay") {
                // Every alert on this screen ends the flow one way or another.
                if model.blockingMessage != nil { dismiss() } else { onFinished() }
            }
        } message: {
            Text(alert?.message ?? "")
        }
        .plainDialogButtons()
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
    /// Starts a bored request aimed at this person. Absent where there's
    /// nowhere to run the flow.
    var onQuickBored: ((User) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var user: User?
    @State private var isLoading = true
    @State private var alert: (title: String, message: String)?
    @State private var showAlert = false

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
        // Restores the blue for everything above it, so only the alert below
        // picks up the neutral tint `plainDialogButtons` puts in the environment.
        .tint(.wtmDarkBlue)
        .alert(alert?.title ?? "", isPresented: $showAlert) {
            Button("rude, but okay") { dismiss() }
        } message: {
            Text(alert?.message ?? "")
        }
        .plainDialogButtons()
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            CenteredMessage(text: "loading \(name.lowercased())...", color: .wtmDarkBlue)
        } else if let user {
            ScrollView {
                VStack(spacing: 0) {
                    FriendProfileHeader(user: user)
                    facts(about: user)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // On the scroll view rather than on the picture inside it: a
            // scroll view insets its content below the bar, and nothing the
            // content does to its own safe area gets it back out again —
            // which left a band of bare background above the photo.
            .ignoresSafeArea(edges: .top)
        }
    }

    /// The things about them that aren't on the picture, as a list under it.
    ///
    /// Tips aren't among them: the stars under their name already say it, and
    /// spelling it out again a few points below was the same fact twice. Tap
    /// the stars for what they mean.
    private func facts(about user: User) -> some View {
        VStack(spacing: 0) {
            factRow(icon: "phone", text: user.phoneNumber)

            if !user.joinedTime.isEmpty {
                Divider().padding(.leading, 54)
                factRow(icon: "calendar", text: "joined \(user.joinedTime.lowercased())")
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
                fail("friend not found", "we appear to be stuck inside a white void where your friends don't exist.\n\nor maybe it's just real life?")
                return
            }
            user = found
        } catch {
            fail("friend not found", "we appear to be stuck inside a white void where your friends don't exist.\n\nor maybe it's just real life?")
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
            .alert("gold stars", isPresented: $showTipExplainer) {
                Button("okay", role: .cancel) {}
            } message: {
                Text(tipExplanation)
            }
            .plainDialogButtons()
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
        if let url = RemoteAvatarView.pictureURL(from: user.profileImageURL) {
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
                StatusPill(status: status, substatus: user.substatus)
            }
        }
        .padding(.horizontal, WTMLayout.sideMargin)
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
        var lines = [user.phoneNumber]
        if !user.joinedTime.isEmpty {
            lines.append("joined \(user.joinedTime.lowercased())")
        }
        return lines
    }
}

#Preview {
    FriendsTabView()
}
