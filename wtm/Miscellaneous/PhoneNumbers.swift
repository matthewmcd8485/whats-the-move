//
//  PhoneNumbers.swift
//  wtm?
//
//  One place that decides what a phone number *is*, so the same person
//  written three different ways is recognised as one person.
//
//  Every screen used to do its own thing. Onboarding accepted anything that
//  started with a "+", the add-friend screen compared what you typed against
//  the stored string character by character, and matching compared the last
//  ten digits. That last one is a US assumption — ten digits is the length of
//  a US national number and nothing else guarantees it — while the field
//  people type into has always been an international one, flag and all. So
//  "+1 (630) 870-6109" and "6308706109" were the same person by luck, and
//  "+44 7911 123456" and "07911 123456" were two different ones.
//
//  PhoneNumberKit already knows every country's numbering plan; this is the
//  thin layer that says which of its answers the app stores and compares.
//

import Foundation
import PhoneNumberKit

enum PhoneNumbers {
    /// Reading the metadata is the expensive part of this library and it's
    /// immutable once loaded, so one instance is shared. Parsing doesn't
    /// mutate it — the library's own batch parser runs `concurrentPerform`
    /// against a single instance. Also handed to the phone number field, which
    /// would otherwise load its own copy every time one appears.
    nonisolated(unsafe) static let utility = PhoneNumberKit()

    // MARK: - Region

    /// The country assumed for a number written without one, like a contact
    /// saved as "(630) 870-6109".
    ///
    /// The signed-in number comes first: an address book is mostly numbers
    /// from wherever its owner lives, which is a better guess than the device
    /// region for anyone travelling or carrying a foreign SIM. The device
    /// region is the fallback for the onboarding screens, where we don't know
    /// their number yet — that's the whole point of those screens.
    static var defaultRegion: String {
        if let mine = SecureStorage.phoneNumber,
           let region = parse(mine, region: deviceRegion)?.regionID {
            return region
        }
        return deviceRegion
    }

    /// The device's region, read straight from the locale.
    ///
    /// `PhoneNumberKit.defaultRegionCode()` asks CoreTelephony for the SIM's
    /// country first, but `CTCarrier` has returned nothing since iOS 16, so it
    /// always ends up at the locale anyway. Going via CoreTelephony only cost
    /// an XPC round-trip per call, which on the simulator (no telephony
    /// service at all) logged a burst of connection errors every time.
    private static let deviceRegion = Locale.current.region?.identifier ?? "US"

    // MARK: - Reading a number

    /// Whether `raw` is a number that could actually be dialled, read as a
    /// number from `region` when it doesn't say which country it belongs to.
    static func isValid(_ raw: String, region: String = defaultRegion) -> Bool {
        parse(raw, region: region) != nil
    }

    /// E.164 — "+16308706109" — the only form Firebase Auth accepts and the
    /// only one that survives a round trip through anything else.
    static func e164(_ raw: String, region: String = defaultRegion) -> String? {
        parse(raw, region: region).map { utility.format($0, toType: .e164) }
    }

    /// How a number is written when it's shown to someone: "+1 630-870-6109".
    ///
    /// Falls back to what it was given, so a number this library can't make
    /// sense of still displays as the person wrote it rather than vanishing.
    static func display(_ raw: String, region: String = defaultRegion) -> String {
        guard let number = parse(raw, region: region) else { return raw }
        return utility.format(number, toType: .international)
    }

    // MARK: - Comparing numbers

    /// The value accounts are matched on: E.164 without the "+".
    ///
    /// Mirrors the key written by `createUser` and the one `findUsersByPhone`
    /// queries in `functions/index.js`. All three have to agree, or contact
    /// matching silently finds nobody.
    static func key(from raw: String, region: String = defaultRegion) -> String {
        guard let e164 = e164(raw, region: region) else {
            // Not a number any country claims. Digits only, which at least
            // matches another copy of the same odd number instead of nothing.
            return raw.filter(\.isNumber)
        }
        return String(e164.dropFirst())
    }

    /// Whether two numbers, however each one was written, reach the same phone.
    static func same(_ lhs: String, _ rhs: String, region: String = defaultRegion) -> Bool {
        let left = key(from: lhs, region: region)
        return !left.isEmpty && left == key(from: rhs, region: region)
    }

    /// Every key worth asking the database about for one number.
    ///
    /// See `candidates(for:)` for why there can be two.
    static func matchKeys(for raw: String, region: String = defaultRegion) -> [String] {
        candidates(for: key(from: raw, region: region))
    }

    /// `matchKeys(for:)` across a whole address book, keyed by the number it
    /// came from.
    ///
    /// Parsing a few thousand numbers one at a time is slow enough to be felt
    /// on the import screen, so the library's batch parser — which splits the
    /// work across cores — does it in one pass instead.
    static func matchKeys(forAll raws: [String], region: String = defaultRegion) -> [String: [String]] {
        guard !raws.isEmpty else { return [:] }

        // `shouldReturnFailedEmptyNumbers` keeps the result index-aligned with
        // the input; without it the failures are dropped and every number
        // after the first bad one pairs with the wrong contact.
        let parsed = utility.parse(
            raws,
            withRegion: region,
            ignoreType: true,
            shouldReturnFailedEmptyNumbers: true
        )

        var keys: [String: [String]] = [:]
        for (raw, number) in zip(raws, parsed) {
            let canonical = number.notParsed()
                ? raw.filter(\.isNumber)
                : String(utility.format(number, toType: .e164).dropFirst())

            let candidates = candidates(for: canonical)
            guard !candidates.isEmpty else { continue }
            keys[raw] = candidates
        }
        return keys
    }

    /// Whether an account the database returned really owns the number that
    /// was asked about.
    ///
    /// A hit on the canonical key is exact. A hit on the legacy last-10-digit
    /// key is only a hint: those ten digits mean different numbers in
    /// different countries (Mexico City's +52 55 1234 5678 and New Jersey's
    /// +1 551-234-5678 share them), so the account's own number has to agree
    /// before it's treated as the same person.
    static func confirms(
        accountNumber: String,
        matchedKey: String,
        canonical: String,
        region: String = defaultRegion
    ) -> Bool {
        guard !canonical.isEmpty else { return false }
        if matchedKey == canonical { return true }
        return key(from: accountNumber, region: region) == canonical
    }

    // MARK: -

    /// The canonical key, plus the last ten digits when those differ.
    ///
    /// That second one is the scheme every account was keyed by before this,
    /// and it's what keeps matching working against documents that
    /// `functions/scripts/migrate.js` hasn't rewritten yet. Once the migration
    /// has run everywhere it matches nothing and can be dropped.
    private static func candidates(for canonical: String) -> [String] {
        // Shorter than any country's number plus its dialling code, so it's a
        // shortcode or an extension rather than someone to find. The same
        // floor is applied in `candidateKeys` in `functions/index.js`; asking
        // about these only wastes room in the query.
        guard canonical.count >= 7 else { return [] }

        let legacy = String(canonical.suffix(10))
        return legacy == canonical ? [canonical] : [canonical, legacy]
    }

    private static func parse(_ raw: String, region: String) -> PhoneNumber? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // `ignoreType` skips working out whether it's a mobile, a landline or
        // a premium-rate line. That's the expensive half of a parse and this
        // app has no use for the answer — an SMS code either arrives or it
        // doesn't, and refusing a landline here would only refuse the
        // occasional misclassified mobile.
        return try? utility.parse(trimmed, withRegion: region, ignoreType: true)
    }
}

// MARK: - Privacy

/// Whether your number is left off your profile when other people look at it,
/// friends included. Mirrored in UserDefaults so settings can draw the switch
/// without a round trip, same as explicit mode.
enum PhoneNumberPrivacy {
    static let defaultsKey = "hidesPhoneNumber"

    static var isHidden: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    /// Saves the preference locally and to your profile. The local copy is put
    /// back if the write fails, so the two never disagree.
    static func set(hidden: Bool) async throws {
        let previous = isHidden
        UserDefaults.standard.set(hidden, forKey: defaultsKey)
        guard let uid = SecureStorage.uid else { return }
        do {
            try await DatabaseManager.shared.updateUserHidesPhoneNumber(uid: uid, hidden: hidden) { error in
                // Rejected after we'd already called it saved. Put the switch
                // back, unless it's been flipped again since.
                Log.database.error("Phone privacy write rejected late: \(error.localizedDescription, privacy: .public)")
                Task { @MainActor in
                    guard isHidden == hidden else { return }
                    UserDefaults.standard.set(previous, forKey: defaultsKey)
                }
            }
        } catch {
            UserDefaults.standard.set(previous, forKey: defaultsKey)
            throw error
        }
    }
}
