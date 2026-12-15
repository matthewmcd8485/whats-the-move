//
//  EditHandleView.swift
//  wtm?
//
//  Picking, changing or dropping your handle.
//
//  Checks as you type: the format and the blocked list locally, then whether
//  anyone holds it with a read of `handles/{handle}`. None of that is the final
//  word. Saving goes through the `setHandle` function, which runs the same
//  checks again and claims the handle in a transaction, so two people racing
//  for one can't both get it and a client that skips these checks gets nowhere.
//

import SwiftUI

// MARK: - Model

@Observable
@MainActor
final class EditHandleModel {
    enum Availability: Equatable {
        /// Nothing typed, or the lookup couldn't be made. Saving will tell.
        case idle
        case checking
        case available
        /// What's typed is what you already have.
        case unchanged
        case unavailable(Handles.Problem)
    }

    var draft: String
    var availability: Availability = .idle
    var isSaving = false
    /// What the account holds now.
    private(set) var current: String?

    /// `current` is nil during onboarding, where there's no account to
    /// hold one yet.
    init(current: String? = Handles.mine) {
        self.current = current
        draft = current ?? ""
    }

    var normalized: String { Handles.normalize(draft) }

    var canSave: Bool {
        !isSaving && (availability == .available || availability == .idle) && !normalized.isEmpty
    }

    /// Everything but the server round trip, so a bad handle is flagged the
    /// moment it's typed rather than after the debounce.
    func checkLocally() {
        let handle = normalized
        if handle.isEmpty {
            availability = .idle
        } else if handle == current {
            availability = .unchanged
        } else if let problem = Handles.problem(with: handle) {
            // Every handle is too short on its way to being long enough, so
            // that one waits for a save instead of greeting the first letter.
            availability = problem == .tooShort ? .idle : .unavailable(problem)
        } else {
            availability = .checking
        }
    }

    /// Asks who holds the handle, if the local checks passed.
    func checkServer() async {
        guard availability == .checking else { return }
        let handle = normalized
        do {
            let owner = try await DatabaseManager.shared.handleOwner(handle)
            // Typing moved on while this was out.
            guard handle == normalized else { return }
            availability = owner == nil || owner == SecureStorage.uid ? .available : .unavailable(.taken)
        } catch {
            guard handle == normalized else { return }
            Log.database.error("handle lookup failed: \(error.localizedDescription, privacy: .public)")
            availability = .idle
        }
    }

    /// Claims the typed handle, or gives the current one up when `remove`.
    /// Returns a message for an alert when it failed for a reason the line
    /// under the field can't show.
    func save(remove: Bool = false) async -> String? {
        let handle = remove ? nil : normalized
        if let handle, let problem = Handles.problem(with: handle) {
            availability = .unavailable(problem)
            return nil
        }

        isSaving = true
        defer { isSaving = false }
        do {
            let held = try await DatabaseManager.shared.setHandle(handle)
            Handles.mine = held
            Handles.promptHandled = true
            current = held
            draft = held ?? ""
            availability = held == nil ? .idle : .unchanged
            return nil
        } catch HandleClaimError.rejected(let problem) {
            availability = .unavailable(problem)
            return nil
        } catch {
            return ExplicitMode.flair(
                "we couldn't save your handle. check your connection and try again.",
                "your handle didn't save. the internet's being a dick. try again."
            )
        }
    }
}

// MARK: - View

struct EditHandleView: View {
    var onSaved: () -> Void = {}

    @State private var model = EditHandleModel()
    @State private var confirmRemove = false
    @State private var failure: String?
    @State private var showFailure = false

    var body: some View {
        ScreenScaffold(
            title: "your handle",
            subtitle: "how people find you without your number. \(Handles.minLength) to \(Handles.maxLength) letters, numbers, periods, dashes or underscores. keep it clean, it's public."
        ) {
            VStack(spacing: 16) {
                HandleField(model: model, autofocus: model.current == nil) {
                    if model.canSave { save() }
                }

                PrimaryActionButton(
                    title: model.isSaving ? "saving..." : (model.current == nil ? "claim it" : "save"),
                    action: save
                )
                .disabled(!model.canSave)
                .opacity(model.canSave ? 1 : 0.45)
                .padding(.top, 8)

                if model.current != nil {
                    Button("remove my handle") { confirmRemove = true }
                        .font(.wtmBold(16, relativeTo: .body))
                        .foregroundStyle(Color.wtmDarkRed)
                        .disabled(model.isSaving)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            .padding(.top, 24)
        }
        .contentShape(.rect)
        .onTapGesture(perform: dismissKeyboard)
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "drop your handle?",
            isPresented: $confirmRemove,
            message: "people will only be able to find you by your number.\n\nanyone can grab it once it's gone.",
            actions: [
                WTMAlertAction("drop it", style: .destructivePrimary) { remove() },
                WTMAlertAction("keep it")
            ]
        )
        .wtmAlert("couldn't save handle", isPresented: $showFailure, message: failure)
    }

    private func save() {
        dismissKeyboard()
        Task {
            if let message = await model.save() {
                failure = message
                showFailure = true
            } else if model.availability == .unchanged {
                onSaved()
            }
        }
    }

    private func remove() {
        Task {
            if let message = await model.save(remove: true) {
                failure = message
                showFailure = true
            } else if model.current == nil {
                onSaved()
            }
        }
    }
}

// MARK: - Field

/// The "@" box and the line under it saying whether the handle can be had.
/// Shared by this screen and the onboarding step, so both check the same way.
struct HandleField: View {
    @Bindable var model: EditHandleModel
    /// Centred to sit in onboarding, rather than leading like the edit screen.
    var centered = false
    var autofocus = false
    var onSubmit: () -> Void = {}

    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            field
            statusLine
        }
        .onAppear { fieldFocused = autofocus }
        .onChange(of: model.normalized, initial: true) { _, _ in model.checkLocally() }
        // Restarted on every keystroke, so the lookup only goes out once
        // typing pauses.
        .task(id: model.normalized) {
            guard model.availability == .checking else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await model.checkServer()
        }
    }

    private var field: some View {
        HStack(spacing: 2) {
            Text(verbatim: "@")
                .foregroundStyle(Color.wtmSecondaryLabel)
                .accessibilityHidden(true)
            TextField("joe-mama", text: $model.draft)
                .multilineTextAlignment(.leading)
                // Centred, the field hugs what's typed so the "@" stays
                // beside it instead of out at the left edge.
                .fixedSize(horizontal: centered, vertical: false)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .textContentType(.username)
                .submitLabel(.done)
                .focused($fieldFocused)
                .onSubmit(onSubmit)
                .accessibilityLabel("handle")
        }
        .frame(maxWidth: .infinity)
        .onboardingField()
    }

    /// One line under the field saying whether the handle can be had.
    private var statusParts: (icon: String?, text: String, color: Color) {
        switch model.availability {
        case .idle: (nil, " ", .clear)
        case .checking: ("ellipsis", "checking...", .wtmSecondaryLabel)
        case .available: ("checkmark.circle.fill", "\(Handles.display(model.normalized)) is all yours.", .wtmDarkGreen)
        case .unchanged: ("person.crop.circle.badge.checkmark", "that's you already.", .wtmSecondaryLabel)
        case .unavailable(let problem): ("xmark.circle.fill", problem.message, .wtmDarkRed)
        }
    }

    private var statusLine: some View {
        let (icon, text, color) = statusParts
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .symbolRenderingMode(.hierarchical)
            }
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.wtmRegular(15, relativeTo: .subheadline))
        .foregroundStyle(color)
        .multilineTextAlignment(centered ? .center : .leading)
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        .frame(minHeight: 22)
        .animation(.easeInOut(duration: 0.2), value: model.availability)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        EditHandleView()
    }
}
