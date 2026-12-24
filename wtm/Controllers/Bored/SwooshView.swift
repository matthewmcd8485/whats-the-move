//
//  SwooshView.swift
//  wtm?
//

import SwiftUI
import FirebaseFirestore

struct SwooshView: View {
    let mood: BoredActivity
    let groups: [SelectableGroup]
    let individuals: [Friend]
    let options: BoredSendOptions
    /// Identifies this one send. Request IDs are derived from it so running the
    /// flow twice overwrites the same documents instead of creating a second
    /// set — the Cloud Function triggers on create, so a repeat write doesn't
    /// fan out a duplicate push either.
    let sendID: UUID
    var onFinished: () -> Void = {}

    @State private var ringProgress: CGFloat = 0
    @State private var sent = false
    @State private var didTimeOut = false
    @State private var didFinish = false
    /// `onAppear` can fire more than once for the same screen. Sending twice
    /// would write duplicate requests — and so deliver duplicate pushes.
    @State private var didStartSending = false
    /// Set by the failure paths so the timeout doesn't stack a second alert on
    /// top of the one already on screen.
    @State private var didReportFailure = false
    @State private var titleText = "sending..."
    @State private var subtitleText = "entering the matrix..."

    private let databaseManager = DatabaseManager.shared

    var body: some View {
        ZStack {
            Color("backgroundColors").ignoresSafeArea()

            VStack(spacing: 0) {
                // Both lines are keyed on their copy so a change swaps the
                // whole line: the old one drifts up and blurs out while the
                // new one rises into place. The ZStacks let the two overlap
                // mid-swap instead of stacking, and their heights ease to fit
                // the new line count.
                ZStack(alignment: .top) {
                    Text(titleText)
                        .font(.custom("SuperBasic-Bold", size: 48))
                        .foregroundStyle(Color("darkBlueOnLight"))
                        .id(titleText)
                        .transition(.textSwap)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 41)

                ZStack(alignment: .top) {
                    Text(subtitleText)
                        .font(.custom("SuperBasic-Regular", size: 20))
                        .foregroundStyle(Color("secondaryLabelColors"))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .id(subtitleText)
                        .transition(.textSwap)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.horizontal, 16)

                Spacer()

                ZStack {
                    Circle()
                        .trim(from: 0, to: ringProgress)
                        .stroke(Color(red: 93 / 255, green: 138 / 255, blue: 166 / 255), style: StrokeStyle(lineWidth: 15, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 240, height: 240)

                    // Drawn on stroke-by-stroke once the ring has filled.
                    //
                    // Gated on `if` with an insertion transition rather than
                    // `.symbolEffect(.drawOn, isActive:)`: with `isActive` the
                    // tick was visible for the whole ring animation and drew
                    // *off* at the end — exactly backwards. The symbol only
                    // existing once we're done makes the direction impossible
                    // to get wrong.
                    if didFinish {
                        Image(systemName: "checkmark")
                            .font(.system(size: 100, weight: .bold))
                            .foregroundStyle(Color("tertiaryLabelColors"))
                            .transition(.symbolEffect(.drawOn))
                    }
                }

                Spacer()
                Spacer()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .onAppear {
            guard !didStartSending else { return }
            didStartSending = true

            withAnimation(.easeInOut(duration: 1.5)) {
                ringProgress = 1
            }
            startSending()
        }
    }

    private func startSending() {
        Task { @MainActor in
            // A homemade request's photo has to upload before anything is
            // written, so it gets longer before we call it a failure.
            try? await Task.sleep(for: .seconds(mood.needsUpload ? 20 : 7))
            guard !sent, !didReportFailure else { return }
            didTimeOut = true
            fail(title: "error sending notifications", message: ExplicitMode.flair("check your internet connection and try again.", "your internet is giving dial-up. fix it and try again."))
        }

        Task {
            await runSendFlow()
        }
    }

    /// Reports a send failure exactly once, then hands control back.
    @MainActor
    private func fail(title: String, message: String) {
        guard !didReportFailure else { return }
        didReportFailure = true
        AlertManager.shared.showAlert(title: title, message: message)
        onFinished()
    }

    @MainActor
    private func runSendFlow() async {
        guard let uid = SecureStorage.uid,
              let name = UserDefaults.standard.string(forKey: "name") else { return }

        // Resolve the activity artwork before writing anything. The URL gets
        // stored on each bored request so the push fan-out can attach it to the
        // notification without having to reach into Storage itself.
        //
        // The artwork is a nice-to-have, so a missing or unreachable image
        // sends the request without one rather than not at all. The server
        // only attaches an https URL, so an empty string means "no picture".
        let imageURL = await resolveImageURL(uid: uid)

        var didCreateRequest = false

        for selectableGroup in groups {
            let requestID = requestID(forGroup: selectableGroup.group.groupID)
            let postedTime = Date()
            let expiresAt = Date(timeIntervalSinceNow: options.duration.seconds)
            do {
                try await databaseManager.createBoredRequest(
                    requestID: requestID,
                    groupID: selectableGroup.group.groupID,
                    // Frozen here rather than resolved from the group when the
                    // request is read, so someone added to the group later
                    // doesn't find a request they weren't sent.
                    recipients: selectableGroup.group.people ?? [],
                    initiatedBy: name,
                    postedTime: postedTime,
                    expiresAt: expiresAt,
                    activity: mood.phrase,
                    initiatorUID: uid,
                    initiatorSubstatus: mood.senderReply,
                    initiatorAvailability: mood.senderAvailability.rawValue,
                    timeSensitive: options.timeSensitive,
                    imageURL: imageURL,
                    custom: mood.isCustom,
                    vibe: mood.vibe?.rawValue
                )
                didCreateRequest = true
            } catch {
                print("error uploading Firestore bored request for group: \(selectableGroup.group.groupID): \(error)")
            }
        }

        for friend in individuals {
            guard friend.uid != uid,
                  !ReportingManager.shared.userBlockedYou(theirUID: friend.uid),
                  !ReportingManager.shared.userIsBlocked(theirUID: friend.uid)
            else { continue }

            do {
                let groupID = try await databaseManager.ensureDirectGroup(myUID: uid, friendUID: friend.uid)
                let requestID = requestID(forGroup: groupID)
                let postedTime = Date()
                let expiresAt = Date(timeIntervalSinceNow: options.duration.seconds)
                try await databaseManager.createBoredRequest(
                    requestID: requestID,
                    groupID: groupID,
                    recipients: [uid, friend.uid],
                    initiatedBy: name,
                    postedTime: postedTime,
                    expiresAt: expiresAt,
                    activity: mood.phrase,
                    initiatorUID: uid,
                    initiatorSubstatus: mood.senderReply,
                    initiatorAvailability: mood.senderAvailability.rawValue,
                    timeSensitive: options.timeSensitive,
                    imageURL: imageURL,
                    custom: mood.isCustom,
                    vibe: mood.vibe?.rawValue
                )
                didCreateRequest = true
            } catch {
                print("error uploading Firestore bored request for friend: \(friend.uid): \(error)")
            }
        }

        // Recipient resolution — blocked pairs, "do not disturb" and stale
        // device tokens — is the Cloud Function's job now. Writing the request
        // documents is the whole of the client's work, so succeeding here is
        // what "sent" means.
        guard didCreateRequest else {
            print("no bored requests were created")
            fail(title: "couldn't send", message: ExplicitMode.flair("there was a problem sending your bored request. please try again.", "your bored request shit the bed. try again."))
            return
        }

        sent = true
        if !didTimeOut { finishUp() }
    }

    /// The artwork's download URL, or "" to send without one.
    @MainActor
    private func resolveImageURL(uid: String) async -> String {
        let builtIn: NotificationTitle
        switch mood {
        case .preset(let preset):
            builtIn = preset
        case .custom(let custom):
            switch custom.artwork {
            case .gradient:
                return ""
            case .preset(let preset):
                builtIn = preset
            case .photo(let image):
                withAnimation(.smooth(duration: 0.5)) {
                    subtitleText = ExplicitMode.flair("uploading your masterpiece...", "uploading your filthy little masterpiece...")
                }
                guard let data = image.jpegData(compressionQuality: 0.8) else { return "" }
                do {
                    return try await StorageManager.shared.uploadRequestImage(data, uid: uid, fileName: sendID.uuidString)
                } catch {
                    Log.storage.error("custom request photo didn't upload, sending without it: \(error.localizedDescription, privacy: .public)")
                    return ""
                }
            }
        }

        do {
            return try await StaticImageURLCache.shared.url(imageName: builtIn.rawValue, collection: "mood images")
        } catch {
            Log.database.error("no artwork for \(builtIn.rawValue, privacy: .public), sending without it: \(error.localizedDescription, privacy: .public)")
            return ""
        }
    }

    /// Stable per send-and-group, so a repeated run lands on the same document.
    private func requestID(forGroup groupID: String) -> String {
        "\(sendID.uuidString)-\(groupID)"
    }

    @MainActor
    private func finishUp() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            withAnimation(.smooth(duration: 0.5)) {
                titleText = "done!"
            }
            // A beat behind the title so the two don't land as one jolt.
            withAnimation(.smooth(duration: 0.5).delay(0.12)) {
                subtitleText = ExplicitMode.flair("your boredom might be cured", "your boredom might be cured. no promises, your friends kind of suck.")
            }
            // The transition needs an animation in scope to run; the draw-on
            // effect supplies its own stroke timing within it.
            withAnimation { didFinish = true }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            onFinished()
        }
    }
}

private extension AnyTransition {
    /// The old text drifts up and blurs out; the new text rises in from just
    /// below and sharpens.
    static var textSwap: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: TextSwapEffect(offset: 10, blur: 6, opacity: 0),
                identity: TextSwapEffect(offset: 0, blur: 0, opacity: 1)
            ),
            removal: .modifier(
                active: TextSwapEffect(offset: -10, blur: 6, opacity: 0),
                identity: TextSwapEffect(offset: 0, blur: 0, opacity: 1)
            )
        )
    }
}

/// The in-between states of a text swap: nudged vertically, blurred and
/// faded.
private struct TextSwapEffect: ViewModifier {
    let offset: CGFloat
    let blur: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .offset(y: offset)
            .blur(radius: blur)
            .opacity(opacity)
    }
}

