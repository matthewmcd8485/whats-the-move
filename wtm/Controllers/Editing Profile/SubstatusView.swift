//
//  SubstatusView.swift
//  wtm?
//
//  The second step of editing your status: either a canned substatus for the
//  traffic light you picked, or one you write yourself. Laid out like the
//  response editors on the requests tab so the two flows read as one family.
//

import SwiftUI

// MARK: - Saving

/// The one write both status screens share.
enum StatusEditing {
    /// Writes the status to Firestore and mirrors it into UserDefaults, where
    /// the profile screen reads it on reappearing.
    static func save(_ status: Status, substatus: String) async throws {
        guard let uid = SecureStorage.uid else { return }
        try await DatabaseManager.shared.updateUserStatus(
            uid: uid,
            status: status.rawValue,
            substatus: substatus
        )
        UserDefaults.standard.set(substatus, forKey: "substatus")
        UserDefaults.standard.set(status.rawValue, forKey: "status")
    }
}

// MARK: - Shared pieces

/// A status's glyph, hierarchical like `BoredResponseSymbol`.
struct StatusSymbol: View {
    let status: Status
    var size: CGFloat = 24

    var body: some View {
        Image(systemName: status.iconName)
            .font(.system(size: size, weight: .regular))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(Color(status.iconColorName))
    }
}

/// The icon-and-title heading both status screens share.
struct StatusHeading: View {
    let status: Status

    var body: some View {
        HStack(spacing: 12) {
            StatusSymbol(status: status, size: 40)
                .contentTransition(.symbolEffect(.replace))
            Text(status.headline)
                .font(.wtmBold(28, relativeTo: .title))
                .foregroundStyle(Color.wtmDarkBlue)
                .contentTransition(.numericText())
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.horizontal, WTMLayout.sideMargin)
        .padding(.top, 8)
        .animation(.snappy(duration: 0.25), value: status)
    }
}

// MARK: - Preset substatus

struct SubstatusView: View {
    @Environment(\.explicitMode) private var explicit
    let status: Status
    /// Called once the substatus has been saved, so the caller can unwind the
    /// whole editing flow rather than popping a single screen.
    var onFinished: () -> Void = {}

    @State private var isSaving = false
    @State private var saveFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StatusHeading(status: status)

            Text((explicit ? "pick a substatus. it won't fix your personality, but it's a start." : "pick a substatus to further personalize your rather lame profile."))
                .font(.wtmSubtitle)
                .foregroundStyle(Color.wtmSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.top, 8)

            List(status.substatuses, id: \.self) { substatus in
                Button {
                    save(substatus)
                } label: {
                    HStack {
                        Text(substatus)
                            .font(.wtmRegular(18, relativeTo: .body))
                            .foregroundStyle(Color.wtmDarkBlue)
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
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.wtmBackground)
        // Block a second tap while the write is in flight; the old version let
        // you queue up several.
        .disabled(isSaving)
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "couldn't save",
            isPresented: $saveFailed,
            message: ExplicitMode.flair("we couldn't update your status. please try again.", "your status didn't save. the universe read it and said no. try again.")
        )
    }

    private func save(_ substatus: String) {
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await StatusEditing.save(status, substatus: substatus)
                onFinished()
            } catch {
                Log.database.error("Failed to update status: \(error.localizedDescription, privacy: .public)")
                saveFailed = true
            }
        }
    }
}

// MARK: - Custom status

/// Write your own status, then pick a traffic light for it — or leave it on
/// the purple "no category", which is `Status.custom`.
struct CustomStatusView: View {
    var onFinished: () -> Void = {}

    @State private var status: Status = .custom
    @State private var message = ""
    @State private var isSaving = false
    @State private var saveFailed = false
    @State private var showProfanityWarning = false
    @State private var explicitSaveFailed = false
    @FocusState private var isWriting: Bool

    /// Matches the custom response limit, and keeps it inside the status pill.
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
                StatusHeading(status: status)

                Text(ExplicitMode.isOn ? "say whatever the hell you want, then pick how free you are." : "say whatever you want, then pick how free you are.")
                    .font(.wtmSubtitle)
                    .foregroundStyle(Color.wtmSecondaryLabel)
                    .padding(.horizontal, WTMLayout.sideMargin)
                    .padding(.top, 8)

                statusPicker
                    .padding(.horizontal, WTMLayout.sideMargin)
                    .padding(.top, 20)

                messageField
                    .padding(.horizontal, WTMLayout.sideMargin)
                    .padding(.top, 20)

                PrimaryActionButton(title: "save it") { save() }
                    .padding(.horizontal, WTMLayout.sideMargin)
                    .padding(.top, 20)
                    .opacity(trimmedMessage.isEmpty ? 0.4 : 1)
                    .disabled(trimmedMessage.isEmpty)

                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isSaving)
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "ok, potty mouth",
            isPresented: $showProfanityWarning,
            message: "there are some less-than-ideal words in there.\n\nyour friends can see your status, so keep it clean, or turn on explicit mode.",
            actions: [
                WTMAlertAction("turn on explicit mode", style: .primary) { enableExplicitAndSave() },
                WTMAlertAction("fine, i'll fix it")
            ]
        )
        .wtmAlert(
            "couldn't save",
            isPresented: $explicitSaveFailed,
            message: "we couldn't turn on explicit mode. please try again."
        )
        .wtmAlert(
            "couldn't save",
            isPresented: $saveFailed,
            message: ExplicitMode.flair("we couldn't update your status. please try again.", "your status didn't save. the universe read it and said no. try again.")
        )
        .onAppear { isWriting = true }
    }

    private var statusPicker: some View {
        HStack(spacing: 8) {
            ForEach(Status.allCases) { option in
                let color = Color(option.iconColorName)
                Button {
                    status = option
                } label: {
                    VStack(spacing: 6) {
                        StatusSymbol(status: option, size: 24)
                            // Filled once chosen, matching the tinted card behind it.
                            .symbolVariant(status == option ? .fill : .none)
                        Text(option.shortLabel)
                            .font(.wtmRegular(12, relativeTo: .caption))
                            .foregroundStyle(color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background {
                        RoundedRectangle(cornerRadius: WTMLayout.cornerRadius)
                            .fill(status == option ? color.opacity(0.18) : Color.wtmGroupedCard)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: WTMLayout.cornerRadius)
                            .strokeBorder(status == option ? color : .clear, lineWidth: 2)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.shortLabel)
                .accessibilityAddTraits(status == option ? [.isButton, .isSelected] : .isButton)
            }
        }
        .animation(.snappy(duration: 0.2), value: status)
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
                .onSubmit { save() }
                .padding(14)
                .background(Color.wtmGroupedCard, in: RoundedRectangle(cornerRadius: WTMLayout.cornerRadius))
                .onChange(of: message) { _, newValue in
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

    private func save() {
        let text = trimmedMessage
        guard !text.isEmpty, !isSaving else { return }

        // Same rule as custom responses: explicit mode is the opt-out.
        if !ExplicitMode.isOn,
           ProfanityManager.shared.checkForProfanity(in: text) {
            showProfanityWarning = true
            return
        }

        isWriting = false
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await StatusEditing.save(status, substatus: text)
                onFinished()
            } catch {
                Log.database.error("Failed to update status: \(error.localizedDescription, privacy: .public)")
                saveFailed = true
            }
        }
    }

    /// The potty-mouth alert's shortcut: switch explicit mode on, then carry
    /// on with the save that was just refused.
    private func enableExplicitAndSave() {
        isSaving = true
        Task {
            do {
                try await ExplicitMode.set(true)
                isSaving = false
                save()
            } catch {
                isSaving = false
                Log.database.error("Failed to turn on explicit mode: \(error.localizedDescription, privacy: .public)")
                explicitSaveFailed = true
            }
        }
    }
}

#Preview {
    NavigationStack {
        SubstatusView(status: .available)
    }
}

#Preview("Custom") {
    NavigationStack {
        CustomStatusView()
    }
}
