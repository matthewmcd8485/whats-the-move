//
//  ProfileHero.swift
//  wtm?
//
//  The profile card both profile screens are built on.
//
//  "my profile" and a friend's profile were two unrelated layouts of the same
//  four facts — picture, name, when they joined, how they're feeling. One drew
//  a dark blue card with the avatar on the left and a second card under it for
//  the status; the other centred a 180pt circle over a stack of labels and a
//  pale status card. Same information, nothing shared, and no reason for them
//  to disagree. This is that card, once.
//
//  It sits on the grouped card colour rather than the dark blue the profile
//  screen used to fill: at this size a solid blue block reads as a banner
//  laid over the page instead of a card belonging to it, and it left the
//  status pill — the one thing on here that's meant to be colourful — with
//  nothing to stand out against.
//

import SwiftUI

// MARK: - Tip stars

/// A star for every trip to the tip jar.
///
/// Capped at five drawn stars with the real total spelled out after them, so a
/// generous tipper can't push the rest of the card off the screen.
struct TipStarsView: View {
    let count: Int
    var size: CGFloat = 15

    private static let maxStars = 5

    var body: some View {
        if count > 0 {
            HStack(spacing: 3) {
                ForEach(0..<min(count, Self.maxStars), id: \.self) { _ in
                    Image(systemName: "star.fill")
                        .font(.system(size: size))
                }

                if count > Self.maxStars {
                    Text("×\(count)")
                        .font(.wtmBold(size, relativeTo: .caption))
                }
            }
            .foregroundStyle(Color.wtmTipStar)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(count == 1 ? "tipped once" : "tipped \(count) times")
        }
    }
}

// MARK: - Hero card

/// Avatar, name, tip stars, a line or two of detail and the current status,
/// on a grouped card.
///
/// The avatar is supplied by the caller because the two screens get it from
/// different places — your own comes off the disk cache, a friend's off a
/// download URL — but the framing, the clip and the ring are applied here so
/// they can't drift.
struct ProfileHeroCard<Avatar: View>: View {
    let name: String
    /// Small print under the name: a phone number, when they joined.
    var details: [String] = []
    /// Lines from `details` that can be long pressed and copied.
    var copyableDetails: Set<String> = []
    var tips: Int = 0
    /// `nil` while a profile is still loading, which draws no pill rather than
    /// asserting a status nobody chose.
    var status: Status?
    var substatus: String = ""
    var avatarSize: CGFloat = 120
    /// Supplied on your own profile, where the picture is tappable.
    var onTapAvatar: (() -> Void)?
    /// Supplied on your own profile, where the status is tappable.
    var onTapStatus: (() -> Void)?

    @ViewBuilder var avatar: Avatar

    private static var corner: CGFloat { 25 }

    var body: some View {
        VStack(spacing: 14) {
            avatarView
            identity
            statusStrip
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 22)
        // The grouped card colour the send options card already uses, rather
        // than the dark blue: a solid blue block that size reads as a banner
        // sitting on the page instead of a card belonging to it.
        .background(cardFill)
        .clipShape(RoundedRectangle(cornerRadius: Self.corner))
    }

    @Environment(\.colorScheme) private var colorScheme

    /// The grouped card colour is already a blue-grey in dark mode but plain
    /// white in light mode, where the card read as a blank slab. Tinting it
    /// here rather than in the asset leaves the other grouped cards white.
    private var cardFill: Color {
        colorScheme == .light
            // The app's dark blue, translucent over the grey page. Anything
            // pale and opaque sits at the page's own lightness and vanishes
            // into it; this always lands a step darker than whatever is
            // behind it, and stays light enough for the navy text on top.
            ? Color.wtmDarkBlue.opacity(0.12)
            : Color.wtmGroupedCard
    }

    // MARK: Avatar

    @ViewBuilder
    private var avatarView: some View {
        let framed = avatar
            .frame(width: avatarSize, height: avatarSize)
            .clipShape(.circle)
            // A faint ring so the picture reads as mounted on the card rather
            // than punched out of it — pale photos otherwise bleed into it.
            .overlay {
                Circle().strokeBorder(Color.wtmDarkBlue.opacity(0.15), lineWidth: 3)
            }

        if let onTapAvatar {
            Button(action: onTapAvatar) { framed }
                .buttonStyle(.plain)
                .accessibilityLabel("edit profile picture")
        } else {
            framed
        }
    }

    // MARK: Name and details

    private var identity: some View {
        VStack(spacing: 4) {
            Text(name)
                .font(.wtmBold(28, relativeTo: .title))
                .foregroundStyle(Color.wtmDarkBlue)
                // Names cap at 16 characters, so this only bites on the
                // largest text sizes.
                .lineLimit(2)
                .minimumScaleFactor(0.7)

            TipStarsView(count: tips)

            ForEach(details, id: \.self) { detail in
                let line = Text(detail)
                    .font(.wtmThin(15, relativeTo: .subheadline))
                    .foregroundStyle(Color.wtmSecondaryLabel)

                // Long press offers copy, so a friend's number can go
                // straight into messages or another app.
                if copyableDetails.contains(detail) {
                    line.textSelection(.enabled)
                } else {
                    line
                }
            }
        }
        .multilineTextAlignment(.center)
    }

    // MARK: Status

    @ViewBuilder
    private var statusStrip: some View {
        if let status {
            let pill = StatusPill(status: status, substatus: substatus)
                .frame(maxWidth: .infinity)
                .contentShape(.rect)

            if let onTapStatus {
                Button(action: onTapStatus) { pill }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("current status \(status.rawValue), \(substatus). edit status")
                    .accessibilityAddTraits(.isButton)
            } else {
                // Someone else's status, so it hides behind the gate when
                // it's explicit and you have explicit mode off.
                ExplicitGate(text: substatus) { shown in
                    StatusPill(status: status, substatus: shown)
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                }
            }
        }
    }
}

// MARK: - Status ink

extension Status {
    /// Text and symbol colour on a fill of `backgroundColorName`.
    ///
    /// White everywhere except busy in light mode, whose fill is a near-pure
    /// yellow that white disappears into. The status's own dark shade isn't
    /// used because it's the same hue as the fill and barely separates.
    func ink(in colorScheme: ColorScheme) -> Color {
        self == .busy && colorScheme == .light ? .black : .white
    }
}

// MARK: - Status pill

/// The status and what they had to say about it, as one pill.
///
/// The status name isn't written out: the pill's colour and the symbol beside
/// it already say "available", "busy" or "stfu!" — spelling it out as well
/// meant a "busy" label directly above "will be free later", which is the
/// same sentence twice. The substatus is the half that carries actual news,
/// so it gets the pill.
struct StatusPill: View {
    let status: Status
    let substatus: String

    /// Handed `ExplicitGate`'s placeholder: drawn purple with a warning
    /// glyph instead of the status's own look, so it reads as hidden rather
    /// than as something they actually said. Revealing swaps the real
    /// substatus back in, and with it the status's colours.
    private var isExplicitPlaceholder: Bool { substatus == ExplicitMode.placeholder }

    @Environment(\.colorScheme) private var colorScheme

    private var foreground: Color {
        isExplicitPlaceholder ? Color("darkPurpleOnLight") : status.ink(in: colorScheme)
    }

    /// Opaque, like the status pills, so a photo behind it can't wash it out.
    private var background: Color {
        Color(isExplicitPlaceholder ? "lightPurpleOnLight" : status.backgroundColorName)
    }

    var body: some View {
        HStack(spacing: 8) {
            if isExplicitPlaceholder {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 18, weight: .regular))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(foreground)
            } else {
                // Filled and flat rather than the hierarchical outline used in list
                // rows. Symbol and text share `Status.ink(in:)`.
                Image(systemName: status.iconName)
                    .font(.system(size: 18, weight: .regular))
                    .symbolVariant(.fill)
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(foreground)
            }

            // Falls back to the status name on the rare profile with no
            // substatus, so the pill is never a lone symbol.
            Text(substatus.isEmpty ? status.displayTitle : substatus.lowercased())
                .font(.wtmBold(18, relativeTo: .body))
                .foregroundStyle(foreground)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        // The same pale/dark pairing the old status card used, shrunk to a
        // pill so it belongs to the profile instead of competing with it.
        .background(background, in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("status \(status.rawValue), \(substatus)")
    }
}

#Preview("Hero") {
    VStack(spacing: 16) {
        ProfileHeroCard(
            name: "johnny appleseed",
            details: ["joined june 2021"],
            tips: 3,
            status: .available,
            substatus: "ready to mingle"
        ) {
            Image(systemName: "person.crop.circle")
                .resizable()
                .scaledToFit()
                .foregroundStyle(Color.wtmLightBlue)
        }

        ProfileHeroCard(
            name: "matt",
            details: ["+1 555 555 5555", "joined may 2026"],
            tips: 7,
            status: .doNotDisturb,
            substatus: "don't talk to me"
        ) {
            Image(systemName: "person.crop.circle")
                .resizable()
                .scaledToFit()
                .foregroundStyle(Color.wtmLightBlue)
        }
    }
    .padding()
    .background(Color.wtmBackground)
}
