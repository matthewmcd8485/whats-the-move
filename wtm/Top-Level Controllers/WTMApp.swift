//
//  WTMApp.swift
//  wtm?
//
//  The app entry point.
//
//  This replaces Main.storyboard, SceneDelegate, LoadingViewController and
//  TabBarController. AppDelegate stays — Firebase Messaging and the
//  notification categories are registered through it — but it's now attached
//  with `UIApplicationDelegateAdaptor` rather than being `@main` itself.
//

import SwiftUI

@main
struct WTMApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// Drives which of the three top-level states is on screen.
    @State private var session = SessionModel()
    /// Shared with `AppDelegate`, which is where notification responses land.
    @State private var deepLinks = DeepLinkRouter.shared
    /// Observed here so every screen's copy changes the moment it's toggled.
    @AppStorage(ExplicitMode.defaultsKey) private var explicit = false

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(deepLinks)
                .environment(\.explicitMode, explicit)
                .tint(.wtmDarkBlue)
                // Shared profile links. Parked on the router so one opened
                // before sign-in is still waiting once the tabs exist.
                .onOpenURL { deepLinks.handle(url: $0) }
        }
    }
}

extension EnvironmentValues {
    /// Whether explicit mode is on, for views that swap in saltier copy.
    @Entry var explicitMode = false
}

// MARK: - Session state

@Observable
@MainActor
final class SessionModel {
    enum Phase: Equatable {
        case launching
        case onboarding
        case signedIn
    }

    var phase: Phase = .launching {
        didSet {
            guard phase != oldValue else { return }
            phaseChanges += 1
        }
    }

    /// How many handovers have happened. `RootView` stacks the screens by this
    /// so the one on its way out stays above the one arriving.
    private(set) var phaseChanges = 0

    /// Set once launch work has been running long enough that the connection is
    /// probably the problem, so the launch screen can offer a retry instead of
    /// spinning at someone indefinitely.
    var launchDidTimeOut = false

    /// How long to wait before assuming the network isn't coming back. Long
    /// enough to cover a slow-but-working connection — launch still makes
    /// several Firestore round-trips — short enough not to feel like a hang.
    private static let launchTimeout: Duration = .seconds(12)

    private var launchTask: Task<Void, Never>?

    /// Decides where to send the person on launch and warms the caches the
    /// signed-in screens expect. Replaces LoadingViewController.
    ///
    /// Safe to call again: a retry abandons the attempt already in flight
    /// rather than racing it.
    func start() async {
        launchTask?.cancel()
        launchDidTimeOut = false

        let work = Task { await self.applyResolvedPhase() }
        launchTask = work

        let timeout = Task {
            try? await Task.sleep(for: Self.launchTimeout)
            guard !Task.isCancelled else { return }
            Log.ui.info("launch work timed out; offering a retry")
            launchDidTimeOut = true
        }

        await work.value
        timeout.cancel()
    }

    private func applyResolvedPhase() async {
        let resolved = await resolvePhase()
        // An abandoned attempt finishing late mustn't move the app: the
        // Firestore calls below don't answer to cancellation, so a retry's
        // predecessor can still come back long after it was replaced.
        guard !Task.isCancelled else { return }
        phase = resolved
    }

    private func resolvePhase() async -> Phase {
        // A missing uid means signed out even if the flag says otherwise; that
        // can happen when the Keychain migration couldn't read the legacy
        // UserDefaults value.
        guard UserDefaults.standard.bool(forKey: "loggedIn"),
              let uid = SecureStorage.uid else {
            return .onboarding
        }

        // `refreshFromNetwork` is the only friends/groups fetch here now. It
        // used to run alongside `refreshFriends` and `refreshGroups`, which
        // called the same two Firestore methods over again purely to mirror
        // the uid lists into UserDefaults — so every launch downloaded the
        // friends and groups collections twice. The screens that wanted those
        // lists read them from the SwiftData cache instead.
        async let cache: Void = LocalCacheManager.shared.refreshFromNetwork(myUID: uid)
        async let blockedSynced = DatabaseManager.shared.updateBlockedUsersList(uid: uid)
        // The signed-in user's own profile. Nothing outside onboarding used
        // to fetch this, so a fresh install of an existing account was stuck
        // with whatever that one sign-in managed to pull down — and if the
        // status or the avatar didn't make it then, nothing ever went back
        // for them.
        async let profile: Void = ProfileSyncManager.shared.refresh(uid: uid)

        let (_, synced, _) = await (cache, blockedSynced, profile)

        guard synced else {
            // Without the block lists we can't filter content correctly, so
            // treat it as signed out rather than showing unfiltered people.
            UserDefaults.standard.set(false, forKey: "loggedIn")
            return .onboarding
        }

        await PushManager.refreshRegistration(uid: uid)
        // Not awaited: none of it is needed to put the app on screen, and
        // launch is already waiting on three round-trips.
        AvatarCache.warmFriendAvatars(myUID: uid)
        return .signedIn
    }

    /// Clears credentials and returns to onboarding.
    func signOut() {
        // Detach this device from the account being left, or its document goes
        // on holding this device's token and keeps receiving that account's
        // pushes after someone else signs in here.
        if let uid = SecureStorage.uid {
            DatabaseManager.shared.updateFCMToken(uid: uid, newToken: "")
        }
        // Throw the token away too, so the next account gets a fresh one
        // instead of inheriting this one.
        PushManager.discardToken()
        UserDefaults.resetDefaults()
        UserDefaults.standard.set(true, forKey: "launchedBefore")
        LocalCacheManager.shared.wipe()
        // Faces belong to the account that was signed in, not to the device.
        AvatarCache.shared.wipe()
        phase = .onboarding
    }

}

// MARK: - Root

struct RootView: View {
    @Environment(SessionModel.self) private var session

    /// Long enough to read as a deliberate handover, short enough that it
    /// doesn't sit between someone and the app they just opened.
    private static let phaseFade: TimeInterval = 0.35

    /// The screen on its way out dissolves over the one arriving, which is
    /// already sitting fully drawn underneath it.
    ///
    /// Fading both at once — an `.opacity` transition on each branch — isn't
    /// a crossfade: two half-transparent screens don't add up to an opaque
    /// one, so the window behind them showed through the middle of every
    /// handover as a flash of white. Only the outgoing screen animates now,
    /// which keeps something opaque on screen the whole way across.
    private static let crossfade: AnyTransition = .asymmetric(
        insertion: .identity,
        removal: .opacity
    )

    /// Each screen is laid down behind the last, so whichever one is leaving
    /// is the one on top — which is the half of the crossfade that moves.
    private var depth: Double { -Double(session.phaseChanges) }

    var body: some View {
        // A ZStack rather than a bare switch so the outgoing and incoming
        // screens overlap for the length of the fade. A switch on its own
        // replaces one with the other in place, which no transition can
        // cross-dissolve.
        ZStack {
            switch session.phase {
            case .launching:
                LaunchView(
                    showsRetry: session.launchDidTimeOut,
                    onRetry: { Task { await session.start() } }
                )
                .task { await session.start() }
                .transition(Self.crossfade)
                .zIndex(depth)
            case .onboarding:
                OnboardingFlowView(onFinished: { session.phase = .signedIn })
                    .transition(Self.crossfade)
                    .zIndex(depth)
            case .signedIn:
                MainTabView()
                    .transition(Self.crossfade)
                    .zIndex(depth)
            }
        }
        // Keyed on the phase so this animates the handover and nothing else
        // inside the three screens. Covers signing out too, which is just
        // another phase change.
        .animation(.easeInOut(duration: Self.phaseFade), value: session.phase)
    }
}

/// The screen shown while launch work runs.
///
/// This is what's on screen either side of the handover from the real launch
/// screen, so it's laid out to match `LaunchScreen.storyboard` exactly — same
/// two images, same background colour, same positions — and there's no visible
/// swap. It used to draw "wtm?" in 100pt type with a spinner under it, which
/// shared nothing with the storyboard but the background.
struct LaunchView: View {
    /// Launch work has been running too long to keep waiting silently.
    var showsRetry = false
    var onRetry: () -> Void = {}

    /// The storyboard pinned both images to fixed frames on a 414×896 canvas.
    /// Expressing them as fractions of the height reproduces that layout and
    /// keeps it in the same place on every screen size.
    private enum Storyboard {
        static let sideMargin: CGFloat = 20
        static let logoTop: CGFloat = 144 / 896
        static let logoHeight: CGFloat = 252 / 896
        static let wordmarkTop: CGFloat = 630 / 896
        static let wordmarkHeight: CGFloat = 95 / 896
    }

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height

            ZStack(alignment: .top) {
                Color.wtmLightBlue

                // scaleAspectFill in the storyboard: the artwork is 4:3 and the
                // frame is wider than that, so it crops rather than letterboxes.
                Image("wtm-darkBlueOnLight")
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: height * Storyboard.logoHeight)
                    .clipped()
                    .padding(.horizontal, Storyboard.sideMargin)
                    .offset(y: height * Storyboard.logoTop)

                Image("textTitle-darkBlueOnLight")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(height: height * Storyboard.wordmarkHeight)
                    .padding(.horizontal, Storyboard.sideMargin)
                    .offset(y: height * Storyboard.wordmarkTop)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // In the empty band under the wordmark, so nothing the storyboard
            // draws has to move to make room for it.
            .overlay(alignment: .bottom) {
                status
                    .padding(.horizontal, 32)
                    .padding(.bottom, 64)
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private var status: some View {
        VStack(spacing: 14) {
            if showsRetry {
                Text(ExplicitMode.flair("this is taking a while.\ncheck your connection?", "this is taking forever.\nare you on airplane wifi or something?"))
                    .font(.wtmSubtitle)
                    .foregroundStyle(Color.wtmDarkBlue)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                RetryButton(action: onRetry)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            } else {
                ProgressView()
                    .controlSize(.large)
                    .tint(Color.wtmDarkBlue)
                    .transition(.opacity)
            }
        }
        .animation(.spring(duration: 0.45, bounce: 0.35), value: showsRetry)
    }
}

/// Takes the spinner's place when launch work stalls.
///
/// It breathes while it waits so it reads as the thing to press, and the arrow
/// turns a full rotation on each tap — a retry that goes on to stall again
/// still has to feel like it did something.
private struct RetryButton: View {
    let action: () -> Void

    @State private var rotations = 0
    @State private var isBreathing = false

    var body: some View {
        Button {
            rotations += 1
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 17, weight: .bold))
                    .rotationEffect(.degrees(Double(rotations) * 360))
                Text("try again")
                    .font(.wtmBold(20, relativeTo: .title3))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .frame(minHeight: WTMLayout.ctaHeight)
            .background(Color.wtmDarkBlue, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .animation(.spring(duration: 0.7, bounce: 0.3), value: rotations)
        .scaleEffect(isBreathing ? 1.04 : 1)
        .animation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true), value: isBreathing)
        .onAppear { isBreathing = true }
    }
}

// MARK: - Tabs

struct MainTabView: View {
    /// Not called `Tab` — that would shadow SwiftUI's `Tab` view inside this
    /// type, and the tab builders below need it.
    enum TabID: Hashable {
        case friends, groups, home, notifications, me
    }

    @State private var selection: TabID = .home
    /// Set once the notifications ask is out of the way, so the handle ask
    /// doesn't land on top of it.
    @State private var notificationNudgeDone = false
    @Environment(DeepLinkRouter.self) private var deepLinks

    var body: some View {
        // All five use `Tab(_:systemImage:value:)`. A photo in the "me" item
        // doesn't work: the bar extracts a plain image out of the tab's label
        // and draws it as a template, so the picture came through as a solid
        // black square no matter what rendering mode was asked for.
        TabView(selection: $selection) {
            Tab("friends", systemImage: "person.fill", value: TabID.friends) {
                FriendsTabView()
            }
            Tab("groups", systemImage: "person.2.fill", value: TabID.groups) {
                GroupsTabView()
            }
            Tab("home", systemImage: "house.fill", value: TabID.home) {
                HomeTabView()
            }
            Tab("requests", systemImage: "bubble.left.and.bubble.right.fill", value: TabID.notifications) {
                RequestsTabView()
            }
            Tab("me", systemImage: "person.crop.square.fill", value: TabID.me) {
                ProfileTabView()
            }
        }
        .onAppear { UIApplication.resetBadgeCount() }
        // A push's destination is a request, which lives in this tab. Select it
        // and let the tab do the pushing — it's the only place that knows
        // whether the request is still open.
        //
        // Both hooks are needed: a warm launch changes the target while this
        // view is on screen, and a cold launch from a notification has already
        // parked one before this view exists.
        .onChange(of: deepLinks.boredRequest) { _, target in
            if target != nil { selection = .notifications }
        }
        .task {
            if deepLinks.boredRequest != nil { selection = .notifications }
            if deepLinks.groupID != nil { selection = .groups }
            openLinkedProfile(deepLinks.profileUID)
        }
        .onChange(of: deepLinks.profileUID) { _, uid in
            openLinkedProfile(uid)
        }
        // Same idea for a group someone added you to: select the tab and let
        // `GroupsTabView` push the group.
        .onChange(of: deepLinks.groupID) { _, groupID in
            if groupID != nil { selection = .groups }
        }
        .notificationNudge { notificationNudgeDone = true }
        .handleNudge(isReady: notificationNudgeDone)
    }

    /// A shared profile opens in the friends tab, which decides between their
    /// profile and the add-friend screen. Your own link just shows you yours.
    private func openLinkedProfile(_ uid: String?) {
        guard let uid else { return }
        if uid == SecureStorage.uid {
            deepLinks.clearProfile()
            selection = .me
        } else {
            selection = .friends
        }
    }
}

// MARK: - Notification nudge

/// Offers to turn notifications on when they're off.
///
/// Its own modifier rather than more links in `MainTabView.body`: that chain
/// already carries five tabs and three modifiers, and folding an alert with
/// branching actions into it pushed the type-checker past its budget — which
/// surfaces as a "unable to type-check this expression in reasonable time"
/// error and, because the checker then gives up on the file, a cascade of
/// bogus "cannot find X in scope" errors for everything else in it.
private struct NotificationNudge: ViewModifier {
    /// Called once there's nothing more to show: no ask was needed, or the
    /// alert was answered.
    var onFinished: () -> Void = {}

    @State private var reason: PushManager.PromptReason?
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .task { await offerIfNeeded() }
            .onChange(of: isPresented) { _, showing in
                if !showing { onFinished() }
            }
            .tint(.wtmDarkBlue)
            .wtmAlert(reason?.title ?? "", isPresented: $isPresented, message: reason?.message, actions: actions)
    }

    private var actions: [WTMAlertAction] {
        var actions: [WTMAlertAction] = []
        if let reason {
            actions.append(WTMAlertAction(reason.actionTitle, style: .primary) { accept(reason) })
        }
        actions.append(WTMAlertAction("not now") { PushManager.notePromptDeclined() })
        actions.append(WTMAlertAction("don't ask again", style: .destructive) { PushManager.suppressPrompts() })
        return actions
    }

    private func accept(_ reason: PushManager.PromptReason) {
        switch reason {
        case .neverAsked:
            Task { await PushManager.requestAuthorization(uid: SecureStorage.uid) }
        case .blockedInSettings:
            PushManager.openSystemSettings()
        }
    }

    /// Someone who skipped the step during sign-up, or signed into an existing
    /// account on a fresh install, has never seen the system prompt — and the
    /// app has no other moment where it would notice. `PushManager` decides
    /// whether the ask is welcome: not within a few days of a "not now", and
    /// never after a "don't ask again".
    private func offerIfNeeded() async {
        // A beat, so the ask doesn't land on top of the launch transition.
        try? await Task.sleep(for: .seconds(2))
        guard let reason = await PushManager.promptReason() else {
            onFinished()
            return
        }
        self.reason = reason
        isPresented = true
    }
}

// MARK: - Handle nudge

/// Asks an account without a handle to pick one, once.
///
/// For accounts from before handles existed, and anyone logging in to one on
/// a new install; new accounts are asked during onboarding instead, which
/// marks this as handled either way. "Pick one" opens the edit screen in a
/// sheet; either answer means it doesn't come back.
private struct HandleNudge: ViewModifier {
    let isReady: Bool

    @State private var isPresented = false
    @State private var showEditor = false
    @State private var hasChecked = false

    func body(content: Content) -> some View {
        content
            .task(id: isReady) { await offerIfNeeded() }
            .tint(.wtmDarkBlue)
            .wtmAlert(
                "get yourself a handle",
                isPresented: $isPresented,
                message: ExplicitMode.flair(
                    "friends can find you by handle now, no phone number required.\n\npick one before someone else takes yours.",
                    "friends can find you by handle now, no phone number required.\n\npick one before some asshole takes yours."
                ),
                actions: [
                    WTMAlertAction("pick one", style: .primary) {
                        Handles.promptHandled = true
                        showEditor = true
                    },
                    WTMAlertAction("not now") { Handles.promptHandled = true }
                ]
            )
            .sheet(isPresented: $showEditor) {
                NavigationStack {
                    EditHandleView(onSaved: { showEditor = false })
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("close", systemImage: "xmark") { showEditor = false }
                            }
                        }
                }
            }
    }

    private func offerIfNeeded() async {
        guard isReady, !hasChecked else { return }
        hasChecked = true
        guard !Handles.promptHandled, Handles.mine == nil, let uid = SecureStorage.uid else { return }

        // A beat after whatever came before, a system prompt included.
        try? await Task.sleep(for: .seconds(1))

        // Asked of the server rather than trusted from the local copy: a
        // launch that couldn't sync the profile leaves `mine` nil for someone
        // who does have one. No answer means no ask this time.
        guard let user = try? await DatabaseManager.shared.downloadUser(uid: uid) else { return }
        if let handle = user.handle {
            Handles.mine = handle
            Handles.promptHandled = true
            return
        }
        isPresented = true
    }
}

private extension View {
    func notificationNudge(onFinished: @escaping () -> Void) -> some View {
        modifier(NotificationNudge(onFinished: onFinished))
    }

    func handleNudge(isReady: Bool) -> some View {
        modifier(HandleNudge(isReady: isReady))
    }
}
