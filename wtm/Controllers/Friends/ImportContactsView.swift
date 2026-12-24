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

    /// What the last load worked out, kept for the life of the process so
    /// reopening the screen shows the previous list straight away and only
    /// redoes the expensive steps whose inputs actually moved.
    private struct Cache {
        let access: Access
        let myKey: String
        /// The address book's change token when it was read. Equal tokens
        /// mean nothing in Contacts changed, so the read and the parse can
        /// be skipped entirely.
        let historyToken: Data?
        let contacts: [ContactSnapshot]
        /// The keys sent to the server and what came back for them.
        let lookedUp: Set<String>
        let accountsByKey: [String: User]
        let fetchedAt: Date
    }

    private static var cache: Cache?

    /// How long a server answer is trusted when the address book hasn't
    /// changed. Short enough that someone who just joined shows up soon,
    /// long enough that bouncing in and out of the screen costs nothing.
    private static let lookupLifetime: TimeInterval = 5 * 60

    /// - Parameter force: skips both the change-token and lookup-age checks.
    ///   Used after the access picker, which can widen what's visible
    ///   without the address book itself changing.
    func load(force: Bool = false) async {
        guard await resolveAccess() else {
            matches = []
            alreadyFriends = 0
            isLoading = false
            return
        }

        let region = PhoneNumbers.defaultRegion
        let myKey = PhoneNumbers.key(from: SecureStorage.phoneNumber ?? "", region: region)

        // A cache from a different grant or a different account describes a
        // different list, so it's neither shown nor reused.
        let cached = Self.cache.flatMap { $0.access == access && $0.myKey == myKey ? $0 : nil }

        if let cached {
            // Show the last answer immediately; anything below only replaces
            // it if something changed.
            apply(contacts: cached.contacts, accountsByKey: cached.accountsByKey, myKey: myKey)
            isLoading = false
        } else {
            isLoading = true
            matches = []
            alreadyFriends = 0
        }
        defer { isLoading = false }

        // Taken before reading so an edit made mid-read leaves the stored
        // token behind, and the next visit reads again.
        let token = CNContactStore().currentHistoryToken

        let contacts: [ContactSnapshot]
        if !force, let cached, let token, cached.historyToken == token {
            contacts = cached.contacts
        } else {
            contacts = await Self.readContacts(region: region)
        }

        // The matching happens server-side now. This used to download every
        // account in the database and compare locally, which cost a read per
        // account per import; the `findUsersByPhone` function returns only the
        // numbers that actually belong to someone.
        //
        // Every key for your own number is left out, not just the canonical
        // one: the legacy last-10-digit key still matched your own account,
        // which is how you ended up listed as someone to add.
        let myKeys = PhoneNumbers.matchKeys(for: SecureStorage.phoneNumber ?? "", region: region)
        let keys = Set(contacts.flatMap(\.keys)).subtracting(myKeys)

        let accountsByKey: [String: User]
        let fetchedAt: Date
        if !force, let cached, cached.lookedUp == keys,
           Date().timeIntervalSince(cached.fetchedAt) < Self.lookupLifetime {
            accountsByKey = cached.accountsByKey
            fetchedAt = cached.fetchedAt
        } else if keys.isEmpty {
            accountsByKey = [:]
            fetchedAt = .now
        } else {
            do {
                let found = try await DatabaseManager.shared.findUsers(matchKeys: Array(keys))
                accountsByKey = Dictionary(
                    found.map { ($0.phoneKey, $0.profile) },
                    uniquingKeysWith: { first, _ in first }
                )
                fetchedAt = .now
            } catch {
                Log.database.error("error matching contacts: \(error.localizedDescription, privacy: .public)")
                // A list already on screen beats an error that dismisses it;
                // only a cold load with nothing to show reports the failure.
                if cached == nil { failed = true }
                return
            }
        }

        Self.cache = Cache(
            access: access,
            myKey: myKey,
            historyToken: token,
            contacts: contacts,
            lookedUp: keys,
            accountsByKey: accountsByKey,
            fetchedAt: fetchedAt
        )
        apply(contacts: contacts, accountsByKey: accountsByKey, myKey: myKey)
    }

    /// Reads and parses the address book off the main actor: it's a few
    /// thousand numbers and each one has to be read against a country's
    /// numbering plan before it can be compared to anything.
    private static func readContacts(region: String) async -> [ContactSnapshot] {
        await Task.detached { () -> [ContactSnapshot] in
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
    }

    /// Builds the visible list from contacts and the accounts they matched.
    /// Always rerun, even from cache, because the friends filter depends on
    /// who was added since the last load.
    private func apply(contacts: [ContactSnapshot], accountsByKey: [String: User], myKey: String) {
        alreadyFriends = 0

        let region = PhoneNumbers.defaultRegion
        let myUID = SecureStorage.uid

        // Friends are recognised by number as well as by uid, so someone who
        // re-made their account (new uid, same phone) doesn't reappear as a
        // stranger. Stored numbers come in mixed formats, hence the parse.
        let friends = LocalCacheManager.shared.cachedFriendUsers(excluding: myUID)
        let friendUIDs = Set(friends.map(\.uid))
        let friendKeys = Set(
            friends.map(\.phoneNumber)
                .filter { !$0.isEmpty }
                .map { PhoneNumbers.key(from: $0, region: region) }
        )

        // Walked in contact order rather than over the results, so each match
        // is labelled with the name from the person's own address book instead
        // of whatever the account calls itself.
        var seen = Set<String>()
        var found: [Match] = []

        for contact in contacts {
            // A contact carries more than one key while accounts are still
            // being moved onto the new scheme; whichever one the account
            // answered to identifies it.
            //
            // The first key is the contact's canonical one. A hit on the
            // legacy one can only be a document still keyed by its last ten
            // digits, which says nothing about its country, so the account's
            // own number has to agree before it's labelled as this contact.
            guard let canonical = contact.keys.first,
                  let key = contact.keys.first(where: { candidate in
                      guard let account = accountsByKey[candidate] else { return false }
                      return PhoneNumbers.confirms(
                          accountNumber: account.phoneNumber,
                          matchedKey: candidate,
                          canonical: canonical,
                          region: region
                      )
                  }),
                  let account = accountsByKey[key],
                  seen.insert(account.uid).inserted
            else { continue }

            let accountKey = PhoneNumbers.key(from: account.phoneNumber, region: region)

            // Yourself, if you're saved in your own contacts. Checked by uid
            // too, in case the stored number and the keychain one disagree.
            if account.uid == myUID || (!myKey.isEmpty && accountKey == myKey) { continue }

            // The screen offers people to add, and the subtitle promises as
            // much, so existing friends are counted rather than listed.
            if friendUIDs.contains(account.uid) || friendKeys.contains(accountKey) || friendKeys.contains(key) {
                alreadyFriends += 1
                continue
            }

            found.append(Match(
                id: account.uid,
                name: contact.name,
                phoneNumber: PhoneNumbers.display(account.phoneNumber, region: region)
            ))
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
    /// Called with the chosen account's uid.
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
            Task { await model.load(force: true) }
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
                    // By uid: the account is already known, and re-parsing
                    // its stored number for a fresh lookup is what failed on
                    // older accounts saved in a different format.
                    onSelect(match.id)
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
