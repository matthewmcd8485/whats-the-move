//
//  DesignTokens.swift
//  wtm?
//
//  Central definitions for the app's type ramp and palette.
//
//  Two reasons this exists:
//
//  1. Dynamic Type. `.custom(_:size:)` produces a fixed-size font that ignores
//     the user's text-size setting. `.custom(_:size:relativeTo:)` scales with it.
//     Every font here is declared relative to a system text style, so text grows
//     for people who need it without each view hardcoding a point size.
//
//  2. Compile-time checked colors. `Color("darkBlueOnLight")` fails silently at
//     runtime if the asset is renamed or misspelled. Naming them once here means
//     a typo is a build error instead of an invisible black rectangle.
//
//  New screens should use these rather than inline `.custom(...)` / `Color("...")`.
//

import SwiftUI
import UIKit

// MARK: - Typography

extension Font {
    /// The app's display face, in its three shipped weights.
    enum WTM {
        static let bold = "SuperBasic-Bold"
        static let regular = "SuperBasic-Regular"
        static let thin = "SuperBasic-Thin"
    }

    static func wtmBold(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
        .custom(WTM.bold, size: size, relativeTo: style)
    }

    static func wtmRegular(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
        .custom(WTM.regular, size: size, relativeTo: style)
    }

    static func wtmThin(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
        .custom(WTM.thin, size: size, relativeTo: style)
    }

    // MARK: Semantic roles
    //
    // Sizes match the existing storyboard/SwiftUI screens so the app looks the
    // same; the `relativeTo:` anchor is what's new.

    /// Oversized hero wordmark, e.g. "wtm?" on the welcome screen.
    static let wtmHero = wtmBold(100, relativeTo: .largeTitle)
    /// Standard screen heading, e.g. "enter your phone number".
    static let wtmScreenTitle = wtmBold(35, relativeTo: .largeTitle)
    /// Heading on screens that already use a 48pt title (friends, settings).
    static let wtmLargeTitle = wtmBold(48, relativeTo: .largeTitle)
    /// Explanatory copy under a title.
    static let wtmSubtitle = wtmRegular(15, relativeTo: .subheadline)
    /// Lighter variant of the subtitle used on some onboarding steps.
    static let wtmSubtitleThin = wtmThin(13, relativeTo: .footnote)
    /// Small print under an input, e.g. character limits.
    static let wtmFootnote = wtmThin(14, relativeTo: .caption)
    /// Primary call-to-action label.
    static let wtmAction = wtmBold(25, relativeTo: .title3)
    /// Secondary action / large tappable row label.
    static let wtmActionSecondary = wtmBold(28, relativeTo: .title3)
    /// Text entered by the person using the app.
    static let wtmInput = wtmThin(25, relativeTo: .title3)
    /// Welcome-screen tagline.
    static let wtmTagline = wtmThin(22, relativeTo: .title3)
    /// Emphasised end of the welcome-screen tagline.
    static let wtmTaglineStrong = wtmBold(29, relativeTo: .title2)
}

// MARK: - Palette

extension Color {
    static let wtmBackground = Color("backgroundColors")
    static let wtmSecondaryBackground = Color("secondaryBackgroundColors")
    static let wtmGroupedCard = Color("groupedCardBackground")

    static let wtmDarkBlue = Color("darkBlueOnLight")
    static let wtmLightBlue = Color("lightBlueOnLight")

    /// The bright blue, pinned to that value in both appearances.
    ///
    /// `lightBlueOnLight` and `darkBlueOnLight` swap places in dark mode, which
    /// is right where one sits on the other. Some elements — the profile
    /// screen's customize tiles, for one — sit on the plain background in both
    /// schemes and want the bright blue either way, so this resolves the asset
    /// against the light appearance rather than repeating its components here.
    static let wtmBrightBlue = Color(
        uiColor: (UIColor(named: "lightBlueOnLight") ?? .tintColor)
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
    )

    /// A control's symbol where it sits on a card: dark blue in the light
    /// appearance, white in the dark one.
    ///
    /// `darkBlueOnLight` swaps to the light blue in dark mode, which on the
    /// dark card reads as decoration rather than as part of the control it
    /// belongs to. White holds the weight the dark blue has in light mode.
    static let wtmCardSymbol = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .white
            : (UIColor(named: "darkBlueOnLight") ?? .tintColor)
    })

    static let wtmSecondaryLabel = Color("secondaryLabelColors")
    static let wtmTertiaryLabel = Color("tertiaryLabelColors")

    /// The fill of a `wtmAlert`'s primary button.
    ///
    /// The dark blue holds up on the light alert glass; in dark mode it would
    /// sink into the dark glass, so the pinned bright blue takes over there.
    static let wtmDialogProminent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(Color.wtmBrightBlue)
            : (UIColor(named: "darkBlueOnLight") ?? .tintColor)
    })

    /// The gold a tip jar star is drawn in.
    ///
    /// A literal rather than an asset because the same gold works in both
    /// appearances: deep enough to hold its own on the white grouped card in
    /// light mode, bright enough to read on the dark one.
    static let wtmTipStar = Color(red: 0.92, green: 0.68, blue: 0.13)

    /// The "important" charm's fill: a vivid orange, the same punch as the
    /// red "explicit only" charm beside it. Deeper than the system orange so
    /// its white label holds about 3:1, but not so deep it reads as brown.
    static let wtmImportantOrange = Color(red: 0.96, green: 0.43, blue: 0)

    static let wtmDarkGreen = Color("darkGreenOnLight")
    static let wtmDarkYellow = Color("darkYellowOnLight")
    static let wtmDarkRed = Color("darkRedOnLight")
}

// MARK: - Layout

/// Shared spacing so screens line up with each other. The storyboard used a
/// 16pt side margin on a 390pt canvas (a 358pt content width); keeping the
/// margin and letting the width flex reproduces the design on every device.
enum WTMLayout {
    static let sideMargin: CGFloat = 16
    static let ctaHeight: CGFloat = 53
    static let cornerRadius: CGFloat = 10
    static let cardCornerRadius: CGFloat = 14
}
