//
//  DeleteAccountView.swift
//  wtm?
//

import SwiftUI
import FirebaseAuth

struct DeleteAccountView: View {
    @Environment(\.explicitMode) private var explicit
    var onDeleted: () -> Void = {}

    @Environment(\.dismiss) private var dismiss

    @State private var isWorking = false
    @State private var verificationID: String?
    @State private var verificationCode = ""
    @State private var showReauthAlert = false
    @State private var errorMessage: String?
    @State private var showErrorAlert = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color("backgroundColors").ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                Text("woah, dude!")
                    .font(.custom("SuperBasic-Bold", size: 48))
                    .foregroundStyle(Color("darkBlueOnLight"))

                Text((explicit ? "are you sure? this is your last chance to turn back.\n\nwe'll tell everyone you died." : "are you sure you want to do this? this is your last chance to turn back."))
                    .font(.custom("SuperBasic-Regular", size: 15))
                    .foregroundStyle(Color("secondaryLabelColors"))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)

                Spacer(minLength: 0)

                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .symbolRenderingMode(.hierarchical)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 250, height: 250)
                    .foregroundStyle(Color("darkRedOnLight"))
                    .frame(maxWidth: .infinity)

                Spacer(minLength: 0)

                if isWorking {
                    workingFooter
                } else {
                    buttonsFooter
                }
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            .padding(.top, 8)
            .padding(.bottom, 20)

        }
        // The navigation bar's back button is hidden while the deletion is in
        // flight so the flow can't be abandoned midway through.
        .navigationBarBackButtonHidden(isWorking)
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "check your messages",
            isPresented: $showReauthAlert,
            message: "you need to verify your identity before we can delete your account.\n\nenter the verification code we sent to the phone number associated with your account.",
            textField: WTMAlertTextField("ex. 123456", text: $verificationCode, keyboardType: .numberPad),
            actions: [
                WTMAlertAction("continue", style: .primary) { continueReauthentication() },
                WTMAlertAction("cancel") {
                    verificationCode = ""
                    isWorking = false
                }
            ]
        )
        .wtmAlert(
            "error",
            isPresented: $showErrorAlert,
            message: errorMessage ?? (explicit ? "something broke. not you, for once." : "something went wrong.")
        )
    }

    private var workingFooter: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(Color("darkBlueOnLight"))
            Text("working...")
                .font(.custom("SuperBasic-Thin", size: 15))
                .foregroundStyle(Color("secondaryLabelColors"))
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 20)
    }

    private var buttonsFooter: some View {
        VStack(spacing: 16) {
            Button { dismiss() } label: {
                Text((explicit ? "oh shit, my bad, cancel" : "oh my bad, cancel"))
                    .font(.custom("SuperBasic-Bold", size: 20))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 61)
                    .background(Color("darkBlueOnLight"))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            Button(action: startDelete) {
                Text((explicit ? "i hate this goddamn app, delete my account this instant" : "i hate this dumb app, delete my account this instant"))
                    .font(.custom("SuperBasic-Bold", size: 20))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .padding(.horizontal, 16)
                    .background(Color("darkRedOnLight"))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func startDelete() {
        guard let phoneNumber = SecureStorage.phoneNumber else {
            errorMessage = "we couldn't find your phone number."
            showErrorAlert = true
            return
        }
        isWorking = true
        // Normalized on the way out: an install that signed in before numbers
        // were stored as E.164 still has the formatted version in its
        // Keychain, and this is the one call that can't be retried a
        // different way.
        let verifying = PhoneNumbers.e164(phoneNumber) ?? phoneNumber
        PhoneAuthProvider.provider().verifyPhoneNumber(verifying, uiDelegate: nil) { id, error in
            DispatchQueue.main.async {
                if let error = error {
                    print(error.localizedDescription)
                    isWorking = false
                    errorMessage = error.localizedDescription
                    showErrorAlert = true
                    return
                }
                verificationID = id
                verificationCode = ""
                showReauthAlert = true
            }
        }
    }

    private func continueReauthentication() {
        guard let verificationID, !verificationCode.isEmpty else {
            isWorking = false
            return
        }
        let credential = PhoneAuthProvider.provider().credential(withVerificationID: verificationID, verificationCode: verificationCode)
        Auth.auth().currentUser?.reauthenticate(with: credential) { _, error in
            if let error {
                print("Error reauthenticating user: \(error)")
                DispatchQueue.main.async {
                    isWorking = false
                    errorMessage = (explicit ? "that code didn't work. are you even you? try again." : "verification failed. please try again.")
                    showErrorAlert = true
                }
                return
            }
            removeFirestoreData()
        }
    }

    private func removeFirestoreData() {
        guard let uid = SecureStorage.uid else {
            fail("we couldn't find your account.", nil)
            return
        }

        // Each stage keeps its own message so the user is told what actually
        // failed, but the flow is now linear instead of three nested callbacks.
        Task { @MainActor in
            // Frees the handle for someone else. Best-effort: deletion
            // shouldn't stall on it, and handle search already skips deleted
            // accounts, so one left behind only means nobody else can take it.
            // Asked even when this device thinks there's no handle, since one
            // may have been picked on another device since the last sync.
            do {
                try await DatabaseManager.shared.setHandle(nil)
            } catch {
                Log.auth.error("Couldn't release handle during deletion: \(error.localizedDescription, privacy: .public)")
            }

            do {
                try await DatabaseManager.shared.softDeleteUserProfile(uid: uid)
            } catch {
                fail("we couldn't delete your profile. please try again.", error)
                return
            }

            do {
                try await DatabaseManager.shared.softDeleteFriendReferences(toUID: uid)
            } catch {
                fail("we couldn't fully clean up your data. please try again.", error)
                return
            }

            do {
                try await Auth.auth().currentUser?.delete()
                onDeleted()
            } catch {
                fail("we couldn't delete your account. please try again.", error)
            }
        }
    }

    private func fail(_ message: String, _ error: Error?) {
        if let error {
            Log.auth.error("Account deletion failed: \(error.localizedDescription, privacy: .public)")
        }
        isWorking = false
        errorMessage = message
        showErrorAlert = true
    }
}


#Preview {
    NavigationStack {
        DeleteAccountView()
    }
}
