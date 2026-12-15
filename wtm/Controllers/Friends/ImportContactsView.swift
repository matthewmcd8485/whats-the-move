//
//  ImportContactsView.swift
//  wtm?
//
//  Replaces ImportContactsViewController: cross-references the device's
//  contacts against the app's user list and lists whoever matches.
//
//  The original matched numbers by running both sides through an AnyFormatKit
//  pattern formatter, which only worked for numbers that happened to fit the
//  pattern. Comparing the trailing digits instead handles the "+1", "1" and
//  bare-10-digit variants that actually show up in a contacts database.
//

import SwiftUI
import Contacts
import ContactsUI

// MARK: - Model

@Observable
@MainActor
final class ImportContactsModel {
    /// A contact who already has an account, ready to show in the list.
    struct Match: Identifiable {
        let id: String
        let name: String
        let phoneNumber: String
    }

    /// How much of the address book the screen was allowed to read.
    ///
    /// Without this the screen couldn't tell "nobody you know is on wtm" from
    /// "iOS only handed us four contacts", and said the former in both cases.
    enum Access {
        case full
        /// iOS 18's partial grant: only the contacts the person picked are
        /// visible, so a short list is expected rather than meaningful.
        case limited
        case denied
    }

    var matches: [Match] = []
    var access: Access = .full
    var isLoading = true
    var failed = false
    /// Contacts with accounts who are already friends. Counted rather than
    /// listed, so the empty state can say "nobody new" instead of implying
    /// none of your contacts are here.
    var alreadyFriends = 0

    func load() async {
        isLoading = true
        matches = []
        alreadyFriends = 0
        defer { isLoading = false }

        guard await resolveAccess() else { return }

        // Read off the main actor, and with it the parsing: an address book
        // is a few thousand numbers and each one has to be read against a
        // country's numbering plan before it can be compared to anything.
        let region = PhoneNumbers.defaultRegion
        let contacts = await Task.detached { () -> [ContactSnapshot] in
            let entries = PhoneContacts.getContacts(filter: .message).flatMap { contact in
                contact.phoneNumbers.compactMap { number -> (name: String, raw: String)? in
                    let raw = number.value.stringValue
                    guard raw.contains(where: \.isNumber) else { return nil }
                    let name = "\(contact.givenName) \(contact.familyName)"
                        .trimmingCharacters(in: .whitespaces)
                    return (name, raw)
                }
            }

            let keysByNumber = PhoneNumbers.matchKeys(forAll: entries.map(\.raw), region: region)
            return entries.compactMap { entry in
                guard let keys = keysByNumber[entry.raw], !keys.isEmpty else { return nil }
                return ContactSnapshot(name: entry.name, keys: keys)
            }
        }.value

        guard !contacts.isEmpty else { return }

        // The matching happens server-side now. This used to download every
        // account in the database and compare locally, which cost a read per
        // account per import; the `findUsersByPhone` function returns only the
        // numbers that actually belong to someone.
        let myKey = PhoneNumbers.key(from: SecureStorage.phoneNumber ?? "", region: region)
        let keys = Array(Set(contacts.flatMap(\.keys))).filter { $0 != myKey }

        guard !keys.isEmpty else { return }

        let accountsByKey: [String: User]
        do {
            let found = try await DatabaseManager.shared.findUsers(matchKeys: keys)
            accountsByKey = Dictionary(
                found.map { ($0.phoneKey, $0.profile) },
                uniquingKeysWith: { first, _ in first }
            )
        } catch {
            Log.database.error("error matching contacts: \(error.localizedDescription, privacy: .public)")
            failed = true
            return
        }

        // Walked in contact order rather than over the results, so each match
        // is labelled with the name from the person's own address book instead
        // of whatever the account calls itself.
        var seen = Set<String>()
        var found: [Match] = []

        for contact in contacts {
            // A contact carries more than one key while accounts are still
            // being moved onto the new scheme; whichever one the account
            // answered to identifies it.
            guard let key = contact.keys.first(where: { accountsByKey[$0] != nil }),
                  let account = accountsByKey[key],
                  seen.insert(account.uid).inserted
            else { continue }

            // The screen offers people to add, and the subtitle promises as
            // much, but every match was listed — so existing friends filled
            // the list and tapping one only led to "you're already friends".
            guard !LocalCacheManager.shared.isCachedFriend(uid: account.uid) else {
                alreadyFriends += 1
                continue
            }

            found.append(Match(id: account.uid, name: contact.name, phoneNumber: account.phoneNumber))
        }

        matches = found.sorted { $0.name.sortsBefore($1.name) }
    }

    /// Records what the address book will give us, and reports whether it's
    /// worth reading at all.
    ///
    /// Asked for explicitly instead of letting the first fetch trigger the
    /// prompt: the implicit one blocks the fetch, and a refusal came back
    /// looking identical to an address book where nobody has an account.
    private func resolveAccess() async -> Bool {
        var status = CNContactStore.authorizationStatus(for: .contacts)

        if status == .notDetermined {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
            status = CNContactStore.authorizationStatus(for: .contacts)
        }

        switch status {
        case .authorized:
            access = .full
        case .limited:
            access = .limited
        default:
            access = .denied
        }

        return access != .denied
    }

    /// Sendable snapshot so contact data can cross out of the detached task.
    ///
    /// Carries the keys rather than the number: parsing happens in the same
    /// pass that reads the address book, and nothing after that cares how the
    /// number was written.
    struct ContactSnapshot: Sendable {
        let name: String
        let keys: [String]
    }
}

// MARK: - View

struct ImportContactsView: View {
    @Environment(\.explicitMode) private var explicit
    var onSelect: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var model = ImportContactsModel()
    @State private var showAccessPicker = false

    var body: some View {
        ScreenScaffold(
            title: "add friends",
            subtitle: (explicit ? "people you know who are on here, but you haven't added. interesting choice." : "this list shows friends you do not have added yet."),
            scrolls: false
        ) {
            Text("imported contacts")
                .font(.wtmBold(22, relativeTo: .title3))
                .foregroundStyle(Color.wtmDarkBlue)
                .frame(maxWidth: .infinity)
                .padding(.top, 16)

            content

            if !model.isLoading, model.access == .limited {
                limitedAccessFooter
            }
        }
        .task { await model.load() }
        // Lets someone on a partial grant hand over more contacts without a
        // trip to Settings, which is the only other way to widen it.
        .contactAccessPicker(isPresented: $showAccessPicker) { _ in
            Task { await model.load() }
        }
        .tint(.wtmDarkBlue)
        .wtmAlert(
            "error loading contacts",
            isPresented: Bindable(model).failed,
            message: ExplicitMode.flair("something went wrong when loading your contacts.", "your contacts wouldn't load. maybe they're avoiding you too."),
            actions: [WTMAlertAction("okay", style: .primary) { dismiss() }]
        )
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading {
            CenteredMessage(text: "loading...", color: .wtmDarkBlue)
        } else if model.access == .denied {
            deniedState
        } else if model.matches.isEmpty {
            CenteredMessage(text: emptyMessage, font: .wtmRegular(15, relativeTo: .subheadline))
        } else {
            List(model.matches) { match in
                Button {
                    onSelect(match.phoneNumber)
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(match.name.lowercased())
                                .font(.wtmBold(20, relativeTo: .body))
                                .foregroundStyle(Color.wtmDarkBlue)
                            Text(match.phoneNumber)
                                .font(.wtmThin(13, relativeTo: .footnote))
                                .foregroundStyle(Color.wtmSecondaryLabel)
                        }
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

    private var deniedState: some View {
        VStack(spacing: 16) {
            CenteredMessage(
                text: "we can't see your contacts.\n\nlet us look at them in settings and we'll find your friends for you.",
                font: .wtmRegular(15, relativeTo: .subheadline)
            )

            PrimaryActionButton(title: "open settings") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            }
            .padding(.horizontal, WTMLayout.sideMargin)
            .padding(.bottom, 24)
        }
    }

    private var limitedAccessFooter: some View {
        VStack(spacing: 8) {
            Text("you've only shared some of your contacts with us, so this list isn't everyone.")
                .font(.wtmRegular(13, relativeTo: .footnote))
                .foregroundStyle(Color.wtmSecondaryLabel)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            PrimaryActionButton(title: "share more contacts") { showAccessPicker = true }
        }
        .padding(.horizontal, WTMLayout.sideMargin)
        .padding(.bottom, 24)
    }

    /// Told apart so the joke doesn't land on someone whose contacts are all
    /// already friends — the list is empty for opposite reasons.
    private var emptyMessage: String {
        if model.alreadyFriends > 0 {
            return (explicit ? "everyone in your contacts who's on wtm is already your friend.\n\nok, social butterfly. calm down." : "everyone in your contacts who's on wtm is already your friend.\n\nlook at you, all sociable.")
        }
        return (explicit ? "we couldn't find anyone from your contacts on here.\n\nit's probably just your mom and the pizza place anyway." : "we couldn't find any users in your contacts list.\n\ndon't worry, though. we won't judge you for having no friends.")
    }
}

#Preview {
    NavigationStack {
        ImportContactsView()
    }
}
