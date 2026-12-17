//
//  HomeScreenView.swift
//  wtm?
//

import SwiftUI
import FirebaseRemoteConfig

struct HomeScreenView: View {
    var onBoredTapped: () -> Void = {}

    @State private var showNoRecipientsAlert = false
    @State private var showTimeoutAlert = false
    /// Set when Remote Config reports a newer App Store version than this build.
    @State private var newVersionString: String?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color("lightBlueOnLight").ignoresSafeArea()

                Text("wtm?")
                    .font(.custom("SuperBasic-Bold", size: 100))
                    .foregroundStyle(Color("darkBlueOnLight"))
                    .multilineTextAlignment(.center)
                    .frame(width: 358)
                    .position(x: proxy.size.width / 2, y: 107 + 77.5)

                Button(action: handleBoredTap) {
                    Image("boredButton")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 275, height: 275)
                        .clipShape(Circle())
                }
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2 + 55)

                // Centered vertically between the bottom of the 275pt bored button
                // (center + half its height) and the bottom of the safe area,
                // which is the top of the tab bar.
                if let newVersionString {
                    let buttonBottom = proxy.size.height / 2 + 55 + 137.5
                    updateAvailableButton(version: newVersionString)
                        .position(x: proxy.size.width / 2, y: (buttonBottom + proxy.size.height) / 2)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.4), value: newVersionString)
        }
        .toolbar(.hidden, for: .navigationBar)
        .task { await checkForNewRelease() }
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "no friends yet",
            isPresented: $showNoRecipientsAlert,
            message: ExplicitMode.flair("you need at least one friend or friend group before you can send requests.\n\ngo to the \"friends\" tab to add someone.", "you can't send requests to nobody.\n\nwell, you can, but that's called a diary. go add someone in the \"friends\" tab.")
        )
        .wtmAlert(
            ExplicitMode.flair("nice try, dingbat", "nice try, dumbass"),
            isPresented: $showTimeoutAlert,
            message: "you're still in timeout from when you sent a mass notification to all of your friends. \n\nwe understand how sad and lonely you must be. but if your friends actually cared about you, we wouldn't be in this predicament, would we?\n\nthink about that while you wait until your timeout is over.",
            actions: [WTMAlertAction("yeah, i'm sad and lonely", style: .primary)]
        )
    }

    /// White pill that links to the App Store listing.
    private func updateAvailableButton(version: String) -> some View {
        Button {
            guard let url = URL(string: "https://apps.apple.com/us/app/whats-the-move/id1574130925") else { return }
            UIApplication.shared.open(url)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle")
                    .symbolRenderingMode(.hierarchical)
                Text("v\(version) is out. tap to update")
            }
            .font(.wtmBold(18, relativeTo: .headline))
            // Inverted from the bored button (white fill, dark blue text) so the
            // two don't read as one blob. `darkBlueOnLight` is the same in both
            // appearances, so this contrast holds in dark mode too.
            .foregroundStyle(Color.wtmDarkBlue)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Capsule().fill(.white))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("version \(version) is available. tap to open the app store")
    }

    private func handleBoredTap() {
        guard LocalCacheManager.shared.hasAnyRecipients() else {
            showNoRecipientsAlert = true
            return
        }

        if let sendAllDate = UserDefaults.standard.object(forKey: "sendToAllDate") as? Date,
           let diff = Calendar.current.dateComponents([.hour], from: sendAllDate, to: Date()).hour,
           diff < 2 {
            showTimeoutAlert = true
            return
        }

        onBoredTapped()
    }

    /// Shows the update pill when a newer version has been published.
    ///
    /// The fetch is the point. This used to read `configValue` straight off
    /// `RemoteConfig.remoteConfig()` without ever fetching, and nothing else in
    /// the app fetches either — so it was reading a local store that had never
    /// been populated and no defaults registered. `latestVersion` came back
    /// empty every time, the `isEmpty` guard returned, and this alert could
    /// never appear at all.
    private func checkForNewRelease() async {
        let config = RemoteConfig.remoteConfig()
        #if DEBUG
        // Debug builds skip the 12-hour throttle so console changes show up on
        // the next launch instead of half a day later.
        let settings = RemoteConfigSettings()
        settings.minimumFetchInterval = 0
        config.configSettings = settings
        #endif
        do {
            // Release builds keep the default 12-hour minimum interval, so this
            // is at most one request per launch and usually zero.
            _ = try await config.fetchAndActivate()
        } catch {
            Log.ui.error("couldn't fetch remote config: \(error.localizedDescription, privacy: .public)")
            return
        }

        let latestVersion = config.configValue(forKey: "latestVersion").stringValue
        guard !latestVersion.isEmpty,
              UIApplication.appVersion().compare(latestVersion, options: .numeric) == .orderedAscending else { return }

        newVersionString = latestVersion
    }
}

