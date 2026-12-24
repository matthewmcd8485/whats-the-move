//
//  SettingsView.swift
//  wtm?
//

import SwiftUI
import FirebaseAuth

struct SettingsView: View {
    var onAbout: () -> Void = {}
    var onExplicitMode: () -> Void = {}
    var onPhonePrivacy: () -> Void = {}
    var onDeleteAccount: () -> Void = {}
    /// Called after Firebase sign-out succeeds; the caller resets the app root.
    var onSignedOut: () -> Void = {}

    @State private var showLogOutConfirm = false
    @State private var showLogOutFailed = false
    @State private var showDeleteConfirm = false
    /// Only read for the "on" / "off" beside the row; the switch itself lives
    /// on `ExplicitModeSettingsView`.
    @AppStorage(ExplicitMode.defaultsKey) private var explicit = false
    /// Same again for hiding your number; the switch is on
    /// `PhonePrivacySettingsView`.
    @AppStorage(PhoneNumberPrivacy.defaultsKey) private var hidesPhoneNumber = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header

                preferencesSection.padding(.top, 16)
                infoSection.padding(.top, 22)
                logOutSection.padding(.top, 22)
                deleteSection
                    .padding(.top, 22)
                    .padding(.bottom, 40)
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            .padding(.top, 8)
        }
        .background(Color.wtmBackground)
        .scrollBounceBehavior(.basedOnSize)
        .symbolRenderingMode(.hierarchical)
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "log out",
            isPresented: $showLogOutConfirm,
            message: ExplicitMode.flair("are you sure you want to log out?", "leaving so soon? we were just starting to tolerate you."),
            actions: [
                WTMAlertAction("log out", style: .destructivePrimary) { performLogOut() },
                WTMAlertAction("cancel")
            ]
        )
        .wtmAlert(
            "delete account",
            isPresented: $showDeleteConfirm,
            message: ExplicitMode.flair("are you sure you want to delete your account?\n\nthis action cannot be undone.", "are you sure you want to delete your account?\n\nthis is permanent. like, tattoo-of-your-ex permanent."),
            actions: [
                WTMAlertAction("delete account", style: .destructivePrimary) { onDeleteAccount() },
                WTMAlertAction("cancel")
            ]
        )
        .wtmAlert(
            "sign out failed",
            isPresented: $showLogOutFailed,
            message: ExplicitMode.flair("there was an error logging you out. please try again.", "we couldn't log you out. guess you live here now. try again.")
        )
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("settings")
                .font(.wtmLargeTitle)
                .foregroundStyle(Color.wtmDarkBlue)
                .accessibilityAddTraits(.isHeader)

            Text("make your changes to the space-time continuum here.")
                .font(.wtmSubtitle)
                .foregroundStyle(Color.wtmSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Just the state of each switch and a way in: the switches and what they
    /// do are screens of their own, so the explanations don't crowd the rest
    /// of settings.
    private var preferencesSection: some View {
        card {
            VStack(spacing: 0) {
                switchRow(icon: "exclamationmark.bubble", title: "explicit mode", isOn: explicit, action: onExplicitMode)
                rowDivider
                switchRow(icon: "phone", title: "hide my number", isOn: hidesPhoneNumber, action: onPhonePrivacy)
            }
        }
    }

    /// A row that shows whether a setting is on and opens the screen with
    /// its switch.
    private func switchRow(icon: String, title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 24)
                Text(title)
                    .font(.wtmBold(18, relativeTo: .body))
                Spacer(minLength: 0)
                Text(isOn ? "on" : "off")
                    .font(.wtmRegular(17, relativeTo: .body))
                    .foregroundStyle(Color.wtmSecondaryLabel)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.gray)
            }
            .foregroundStyle(Color.wtmDarkBlue)
            .padding(.horizontal, 16)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(CardRowButtonStyle())
    }

    private var infoSection: some View {
        card {
            VStack(spacing: 0) {
                linkRow(icon: "lock.shield", title: "privacy policy") {
                    open("https://matthewdevteam.weebly.com/privacy.html")
                }
                rowDivider
                linkRow(icon: "doc.text", title: "terms & conditions") {
                    open("https://matthewdevteam.weebly.com/terms-and-conditions.html")
                }
                rowDivider
                linkRow(icon: "gearshape", title: "view iOS settings") {
                    open(UIApplication.openSettingsURLString)
                }
                rowDivider
                linkRow(icon: "info.circle", title: "about", action: onAbout)
            }
        }
    }

    private var logOutSection: some View {
        card {
            linkRow(icon: "rectangle.portrait.and.arrow.right", title: "log out") {
                showLogOutConfirm = true
            }
        }
    }

    private var deleteSection: some View {
        card {
            linkRow(icon: "trash.fill", title: "delete account", color: .wtmDarkRed) {
                showDeleteConfirm = true
            }
        }
    }

    private func linkRow(
        icon: String,
        title: String,
        color: Color = .wtmDarkBlue,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                    .frame(width: 24)
                Text(title)
                    .font(.wtmBold(18, relativeTo: .body))
                Spacer(minLength: 0)
            }
            .foregroundStyle(color)
            .padding(.horizontal, 16)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(CardRowButtonStyle())
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.wtmSecondaryLabel.opacity(0.18))
            .frame(height: 0.5)
            .padding(.leading, 54)
    }

    @ViewBuilder
    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.wtmGroupedCard)
            .clipShape(RoundedRectangle(cornerRadius: WTMLayout.cardCornerRadius))
    }

    private func open(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        UIApplication.shared.open(url)
    }

    private func performLogOut() {
        do {
            try Auth.auth().signOut()
            onSignedOut()
        } catch {
            Log.auth.error("Sign out failed: \(error.localizedDescription, privacy: .public)")
            showLogOutFailed = true
        }
    }
}

private struct CardRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.white.opacity(0.06) : Color.clear)
    }
}

// MARK: - Explicit mode

/// The explicit mode switch and what it does, a screen down from settings.
///
/// Switching it off can turn into a conversation — explicit things you've
/// already said have to be fixed or starred out first — so that all lives
/// here alongside the switch.
struct ExplicitModeSettingsView: View {
    /// Read through `AppStorage` so the switch follows along when explicit
    /// mode is turned on from a potty-mouth alert elsewhere.
    @AppStorage(ExplicitMode.defaultsKey) private var explicit = false
    @State private var isUpdatingExplicit = false
    /// Explicit things you've said, found when switching explicit mode off;
    /// non-nil while asking whether to clean them up.
    @State private var pendingCleanUp: ExplicitMode.Leftovers?
    /// Set to walk through those things one at a time instead of starring them.
    @State private var fixing: FixSession?
    @State private var showExplicitSaveError = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("explicit mode")
                    .font(.wtmLargeTitle)
                    .foregroundStyle(Color.wtmDarkBlue)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    explicitToggleRow
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.wtmGroupedCard)
                        .clipShape(RoundedRectangle(cornerRadius: WTMLayout.cardCornerRadius))

                    Text("let your true colors shine. \n\nthis mode unlocks additional content and allows you to speak freely in your status and replies.\n\nif you have explicit mode turned on, but a friend doesn't, your potty mouth words will be hidden unless they also enable explicit mode.")
                        .font(.wtmRegular(13, relativeTo: .footnote))
                        .foregroundStyle(Color.wtmSecondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                }
                .padding(.top, 16)
                .padding(.bottom, 40)
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            .padding(.top, 8)
        }
        .background(Color.wtmBackground)
        .scrollBounceBehavior(.basedOnSize)
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "couldn't save",
            isPresented: $showExplicitSaveError,
            message: "we couldn't update your explicit mode setting. please try again."
        )
        .wtmAlert(
            "are you sure?",
            item: $pendingCleanUp,
            message: { leftovers in
                "\(leftovers.summary) still \(leftovers.isPlural ? "have" : "has") some explicit words in \(leftovers.isPlural ? "them" : "it").\n\nfix \(leftovers.isPlural ? "them" : "it") up now, or we'll star those words out."
            },
            actions: { leftovers in
                [
                    WTMAlertAction("fix \(leftovers.isPlural ? "them" : "it") now", style: .primary) {
                        fixing = FixSession(leftovers: leftovers)
                    },
                    WTMAlertAction("just star them out", style: .destructive) { cleanUpAndTurnOff(leftovers) },
                    WTMAlertAction("cancel")
                ]
            }
        )
        .sheet(item: $fixing) { session in
            ExplicitCleanupView(leftovers: session.leftovers)
        }
    }

    /// One run of the walk-through, so `sheet(item:)` has something to key on.
    private struct FixSession: Identifiable {
        let id = UUID()
        let leftovers: ExplicitMode.Leftovers
    }

    private var explicitToggleRow: some View {
        HStack(spacing: 14) {
            Image(systemName: "exclamationmark.bubble")
                .font(.system(size: 18, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.wtmDarkBlue)
                .frame(width: 24)
            Text("explicit mode")
                .font(.wtmBold(18, relativeTo: .body))
                .foregroundStyle(Color.wtmDarkBlue)
            Spacer()
            if isUpdatingExplicit {
                ProgressView()
            }
            // Not bound straight to storage: switching off has to look for
            // leftovers (and maybe ask) before it's allowed to take effect.
            Toggle("explicit mode", isOn: Binding(
                get: { explicit },
                set: { setExplicit($0) }
            ))
                .labelsHidden()
                .tint(.wtmDarkBlue)
                .disabled(isUpdatingExplicit)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
    }

    /// Switching on saves straight away. Switching off first looks for
    /// anything explicit you've said, and if there is any, asks before
    /// cleaning it up — the toggle stays on until that's settled.
    private func setExplicit(_ newValue: Bool) {
        guard newValue != explicit, !isUpdatingExplicit else { return }
        isUpdatingExplicit = true
        Task {
            defer { isUpdatingExplicit = false }
            do {
                if !newValue {
                    let leftovers = try await ExplicitMode.findLeftovers()
                    guard leftovers.isEmpty else {
                        pendingCleanUp = leftovers
                        return
                    }
                }
                // `ExplicitMode.set` puts the stored value back on failure, and
                // the toggle reads it, so it rolls back by itself.
                try await ExplicitMode.set(newValue)
            } catch {
                Log.database.error("Failed to update explicit mode: \(error.localizedDescription, privacy: .public)")
                showExplicitSaveError = true
            }
        }
    }

    private func cleanUpAndTurnOff(_ leftovers: ExplicitMode.Leftovers) {
        isUpdatingExplicit = true
        Task {
            defer { isUpdatingExplicit = false }
            do {
                // Cleaned first: if that fails part-way, explicit mode stays
                // on and the next attempt finds whatever is left.
                try await ExplicitMode.cleanUp(leftovers)
                try await ExplicitMode.set(false)
            } catch {
                Log.database.error("Failed to clean up explicit content: \(error.localizedDescription, privacy: .public)")
                showExplicitSaveError = true
            }
        }
    }
}

// MARK: - Phone number privacy

/// The switch for hiding your number from your profile, a screen down from
/// settings like explicit mode.
struct PhonePrivacySettingsView: View {
    /// Read through `AppStorage` so the switch follows a profile sync that
    /// lands while this is open.
    @AppStorage(PhoneNumberPrivacy.defaultsKey) private var hidesPhoneNumber = false
    @State private var isUpdating = false
    @State private var showSaveError = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("hide my number")
                    .font(.wtmLargeTitle)
                    .foregroundStyle(Color.wtmDarkBlue)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    toggleRow
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.wtmGroupedCard)
                        .clipShape(RoundedRectangle(cornerRadius: WTMLayout.cardCornerRadius))

                    Text("don't show your phone number on your profile, friends included. smart, given some of the people you've added.\n\nyou will still be searchable by phone number.")
                        .font(.wtmRegular(13, relativeTo: .footnote))
                        .foregroundStyle(Color.wtmSecondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                }
                .padding(.top, 16)
                .padding(.bottom, 40)
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            .padding(.top, 8)
        }
        .background(Color.wtmBackground)
        .scrollBounceBehavior(.basedOnSize)
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "couldn't save",
            isPresented: $showSaveError,
            message: ExplicitMode.flair("we couldn't update your phone number setting. please try again.", "we couldn't update your phone number setting. the internet's being a dick. try again.")
        )
    }

    private var toggleRow: some View {
        HStack(spacing: 14) {
            Image(systemName: "phone")
                .font(.system(size: 18, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.wtmDarkBlue)
                .frame(width: 24)
            Text("hide my number")
                .font(.wtmBold(18, relativeTo: .body))
                .foregroundStyle(Color.wtmDarkBlue)
            Spacer()
            if isUpdating {
                ProgressView()
            }
            Toggle("hide my number", isOn: Binding(
                get: { hidesPhoneNumber },
                set: { setHidden($0) }
            ))
                .labelsHidden()
                .tint(.wtmDarkBlue)
                .disabled(isUpdating)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
    }

    private func setHidden(_ hidden: Bool) {
        guard hidden != hidesPhoneNumber, !isUpdating else { return }
        isUpdating = true
        Task {
            defer { isUpdating = false }
            do {
                // `PhoneNumberPrivacy.set` puts the stored value back on
                // failure, and the toggle reads it, so it rolls back by itself.
                try await PhoneNumberPrivacy.set(hidden: hidden)
            } catch {
                Log.database.error("Failed to update phone privacy: \(error.localizedDescription, privacy: .public)")
                showSaveError = true
            }
        }
    }
}

// MARK: - Explicit clean-up walk-through

/// Shown when you switch explicit mode off with explicit things still out
/// there. Walks through each one — your status, then your answers on open
/// requests — and lets you rewrite it, pick a clean canned message, or fall
/// back to starring the words out. Explicit mode goes off once the last one is
/// dealt with; backing out part-way leaves it on, keeping whatever you fixed.
struct ExplicitCleanupView: View {
    let leftovers: ExplicitMode.Leftovers
    /// Called once everything is clean and explicit mode is off.
    var onFinished: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var draft = ""
    @State private var isSaving = false
    @State private var saveFailed = false
    @State private var turnOffFailed = false
    @State private var showCancelConfirm = false
    @FocusState private var isWriting: Bool

    /// Same cap as the status and response editors.
    private static let characterLimit = 50

    private var item: ExplicitMode.Leftover { leftovers.items[index] }
    private var isLast: Bool { index == leftovers.items.count - 1 }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var draftIsNaughty: Bool {
        ExplicitMode.isExplicit(trimmedDraft)
    }

    private var canSave: Bool { !trimmedDraft.isEmpty && !draftIsNaughty && !isSaving }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header

                    originalCard
                        .padding(.top, 20)

                    editor
                        .padding(.top, 20)

                    if !item.suggestions.isEmpty {
                        suggestions
                            .padding(.top, 16)
                    }

                    PrimaryActionButton(title: isLast ? "save & finish" : "save & next") {
                        finishItem(with: trimmedDraft)
                    }
                    .opacity(canSave ? 1 : 0.4)
                    .disabled(!canSave)
                    .padding(.top, 24)

                    Button {
                        finishItem(with: ExplicitMode.starredOut(item.said))
                    } label: {
                        Text("just star it out")
                            .font(.wtmRegular(17, relativeTo: .body))
                            .foregroundStyle(Color.wtmSecondaryLabel)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(isSaving)
                    .padding(.top, 8)
                }
                .padding(.horizontal, WTMLayout.sideMargin)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.wtmBackground)
            .tint(.wtmDarkBlue)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel", systemImage: "xmark", role: .cancel) {
                        showCancelConfirm = true
                    }
                    .disabled(isSaving)
                }
            }
            .wtmAlert(
                "couldn't save",
                isPresented: $saveFailed,
                message: "we couldn't update that. please try again."
            )
            .wtmAlert(
                "are you sure?",
                isPresented: $showCancelConfirm,
                message: "explicit mode will stay on. anything you've already fixed stays fixed.",
                actions: [
                    WTMAlertAction("stop cleaning up", style: .destructivePrimary) { dismiss() },
                    WTMAlertAction("keep going")
                ]
            )
            .wtmAlert(
                "almost there",
                isPresented: $turnOffFailed,
                message: "everything's cleaned up, but we couldn't turn explicit mode off. try the switch in settings again.",
                actions: [WTMAlertAction("okay", style: .primary) { dismiss() }]
            )
        }
        // Only the xmark ends it, so backing out always goes through the
        // confirmation rather than a stray swipe.
        .interactiveDismissDisabled()
        .onAppear { load(index) }
    }

    // MARK: - Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("clean it up")
                .font(.wtmScreenTitle)
                .foregroundStyle(Color.wtmDarkBlue)
                .accessibilityAddTraits(.isHeader)

            Text(subtitle)
                .font(.wtmSubtitle)
                .foregroundStyle(Color.wtmSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.numericText())
        }
        .animation(.snappy, value: index)
    }

    private var subtitle: String {
        let position = leftovers.items.count > 1 ? "\(index + 1) of \(leftovers.items.count) · " : ""
        switch item.kind {
        case .status:
            return position + "your status"
        case .response(_, _, let context):
            return position + "your reply to \(context)"
        }
    }

    /// What you said, word for word, with the words that have to go struck
    /// through in red — so it's clear exactly what needs replacing.
    private var originalCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("you said")
                .font(.wtmFootnote)
                .foregroundStyle(Color.wtmSecondaryLabel)
            Text(markedOriginal)
                .font(.wtmRegular(18, relativeTo: .body))
                .foregroundStyle(Color.wtmDarkBlue)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.wtmGroupedCard, in: RoundedRectangle(cornerRadius: WTMLayout.cornerRadius))
        .accessibilityElement(children: .combine)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("say something cleaner", text: $draft, axis: .vertical)
                .font(.wtmRegular(18, relativeTo: .body))
                .foregroundStyle(Color.wtmDarkBlue)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(1...3)
                .focused($isWriting)
                .submitLabel(.done)
                .onSubmit { if canSave { finishItem(with: trimmedDraft) } }
                .padding(14)
                .background(Color.wtmGroupedCard, in: RoundedRectangle(cornerRadius: WTMLayout.cornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: WTMLayout.cornerRadius)
                        .strokeBorder(draftIsNaughty ? Color.wtmDarkRed : .clear, lineWidth: 1.5)
                }
                .onChange(of: draft) { oldValue, newValue in
                    // These rewrite a status or reply, so they stay on one
                    // line too: return saves, pasted line breaks become spaces.
                    if newValue.isReturnKeystroke(after: oldValue) {
                        draft = oldValue
                        if canSave { finishItem(with: trimmedDraft) }
                        return
                    }
                    if newValue.contains(where: \.isNewline) {
                        draft = newValue.flattenedToOneLine
                        return
                    }
                    if newValue.count > Self.characterLimit {
                        draft = String(newValue.prefix(Self.characterLimit))
                    }
                }

            HStack {
                if draftIsNaughty {
                    Text("still a little naughty")
                        .font(.wtmFootnote)
                        .foregroundStyle(Color.wtmDarkRed)
                        .transition(.opacity)
                }
                Spacer()
                Text("\(draft.count)/\(Self.characterLimit)")
                    .font(.wtmFootnote)
                    .foregroundStyle(Color.wtmSecondaryLabel)
                    .monospacedDigit()
            }
            .animation(.snappy(duration: 0.2), value: draftIsNaughty)
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("or pick one")
                .font(.wtmFootnote)
                .foregroundStyle(Color.wtmSecondaryLabel)

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(item.suggestions, id: \.self) { suggestion in
                        Button {
                            draft = suggestion
                        } label: {
                            Text(suggestion)
                                .font(.wtmRegular(15, relativeTo: .subheadline))
                                .foregroundStyle(draft == suggestion ? .white : Color.wtmDarkBlue)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    draft == suggestion ? Color.wtmDarkBlue : Color.wtmGroupedCard,
                                    in: .capsule
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(draft == suggestion ? [.isButton, .isSelected] : .isButton)
                    }
                }
            }
            .scrollIndicators(.hidden)
            // Lets the chips run to the screen edge rather than being cut off
            // at the margin.
            .contentMargins(.horizontal, WTMLayout.sideMargin, for: .scrollContent)
            .padding(.horizontal, -WTMLayout.sideMargin)
        }
    }

    // MARK: - Actions

    /// `item.said` with each blocked word red and struck through.
    private var markedOriginal: AttributedString {
        let said = item.said
        var marked = AttributedString(said)
        for range in ProfanityManager.shared.blockedRanges(in: said) {
            guard let lower = AttributedString.Index(range.lowerBound, within: marked),
                  let upper = AttributedString.Index(range.upperBound, within: marked) else { continue }
            marked[lower..<upper].foregroundColor = .wtmDarkRed
            marked[lower..<upper].strikethroughStyle = .single
        }
        return marked
    }

    /// Starts each item with an empty box: the card above already shows what
    /// you wrote, and pre-filling it just opened on a red "still naughty".
    private func load(_ newIndex: Int) {
        index = newIndex
        draft = ""
    }

    private func finishItem(with text: String) {
        guard !isSaving else { return }
        isWriting = false
        isSaving = true
        let current = item
        Task {
            do {
                try await ExplicitMode.replace(current, with: text)
            } catch {
                Log.database.error("Failed to replace explicit content: \(error.localizedDescription, privacy: .public)")
                isSaving = false
                saveFailed = true
                return
            }

            guard isLast else {
                isSaving = false
                withAnimation(.snappy) { load(index + 1) }
                return
            }

            do {
                try await ExplicitMode.set(false)
                isSaving = false
                onFinished()
                dismiss()
            } catch {
                Log.database.error("Failed to turn off explicit mode: \(error.localizedDescription, privacy: .public)")
                isSaving = false
                turnOffFailed = true
            }
        }
    }
}

#Preview {
    NavigationStack {
        SettingsView()
    }
}
