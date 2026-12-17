//
//  SubstatusView.swift
//  wtm?
//
//  The second step of editing your status. One screen with a tab for each
//  traffic light; each tab lists its canned substatuses under a "write your
//  own..." row. The big buttons on the screen before just open this one on
//  the matching tab. Laid out like the reply editor on the requests tab so
//  the two flows read as one family.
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

/// The icon-and-title heading the status editor uses.
struct StatusHeading: View {
    let status: Status

    var body: some View {
        HStack(spacing: 12) {
            StatusSymbol(status: status, size: 40)
                .contentTransition(.symbolEffect(.replace))
            Text(status.headline)
                .font(.wtmBold(28, relativeTo: .title))
                .foregroundStyle(Color.wtmDarkBlue)
                // Wraps to a second line before it shrinks, and shrinks
                // before it truncates. Fixed vertically so a short screen
                // (the outer iPhone Duo display, with the keyboard up) can't
                // squeeze it back down to one cut-off line.
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.numericText())
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.horizontal, WTMLayout.sideMargin)
        .padding(.top, 8)
        .animation(.snappy(duration: 0.25), value: status)
    }
}

// MARK: - Status editor

/// Pick a traffic light from the tabs along the top, then a canned substatus
/// for it or one you write yourself. Whatever you write goes under the tab
/// that's showing when you save it.
struct SubstatusView: View {
    @Environment(\.explicitMode) private var explicit
    /// Called once the status has been saved, so the caller can unwind the
    /// whole editing flow rather than popping a single screen.
    var onFinished: () -> Void = {}

    /// The tab showing. Starts on whichever big button opened the screen.
    @State private var status: Status
    /// Kept if the alert is cancelled, so reopening it picks up the draft.
    @State private var message = ""
    @State private var isWritingOwn = false
    @State private var isSaving = false
    @State private var saveFailed = false
    @State private var showProfanityWarning = false
    @State private var explicitSaveFailed = false

    init(status: Status, onFinished: @escaping () -> Void = {}) {
        _status = State(initialValue: status)
        self.onFinished = onFinished
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StatusHeading(status: status)

            Text((explicit ? "pick a substatus or write your own. it won't fix your personality, but it's a start." : "pick a substatus or write your own to further personalize your rather lame profile."))
                .font(.wtmSubtitle)
                .foregroundStyle(Color.wtmSecondaryLabel)
                // Wraps instead of being squeezed to one truncated line
                // when the screen is short.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.top, 8)

            statusTabs
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.top, 20)

            list
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.wtmBackground)
        // Block a second tap while the write is in flight.
        .disabled(isSaving)
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "write your own",
            systemImage: "pencil",
            isPresented: $isWritingOwn,
            message: "it'll show up under \(status.shortLabel).",
            textField: WTMAlertTextField(
                "say something",
                text: $message,
                characterLimit: WriteYourOwnRow.characterLimit
            ),
            actions: [
                WTMAlertAction("save it", style: .primary) { saveOwn() },
                WTMAlertAction("cancel")
            ]
        )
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
    }

    // MARK: Tabs

    private var statusTabs: some View {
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

    // MARK: List

    /// "Write your own..." first, so it's never scrolled out of reach, then
    /// this tab's canned substatuses. Tapping a canned one saves it straight
    /// away.
    private var list: some View {
        List {
            WriteYourOwnRow { isWritingOwn = true }
            .listRowBackground(Color.wtmBackground)
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))

            ForEach(status.offeredSubstatuses(explicit: explicit), id: \.self) { substatus in
                Button {
                    commit(substatus)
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
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .padding(.top, 8)
    }

    // MARK: Saving

    private func saveOwn() {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        // Same rule as written replies: explicit mode is the opt-out.
        if !ExplicitMode.isOn, ExplicitMode.isExplicit(text) {
            showProfanityWarning = true
            return
        }

        commit(text)
    }

    /// Saves `substatus` under whichever tab is showing.
    private func commit(_ substatus: String) {
        guard !isSaving else { return }
        isSaving = true
        let status = status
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

    /// The potty-mouth alert's shortcut: switch explicit mode on, then carry
    /// on with the save that was just refused.
    private func enableExplicitAndSave() {
        isSaving = true
        Task {
            do {
                try await ExplicitMode.set(true)
                isSaving = false
                saveOwn()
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
