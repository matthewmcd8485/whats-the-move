//
//  WTMAlert.swift
//  wtm?
//
//  The app's own alert, used everywhere in place of the system one.
//
//  The system alert can't be styled per button: it tints every button the
//  same, fills its default button black whatever the tint, adds its own
//  "Cancel" unless a button has the cancel role (which then can't be red),
//  and only ever draws in the system font. This one takes the brand font and
//  colours and lets each button say how prominent it should be.
//

import SwiftUI
import UIKit

// MARK: - Model

/// One button in a `wtmAlert`.
struct WTMAlertAction: Identifiable {
    enum Style {
        /// Filled brand blue: the action the alert is asking for.
        case primary
        /// Filled red: the alert is confirming something destructive.
        case destructivePrimary
        /// Neutral capsule with label-coloured text.
        case secondary
        /// Neutral capsule with red text: backing out, but pointedly.
        case destructive
    }

    let id = UUID()
    let title: String
    let systemImage: String?
    let style: Style
    /// Colours the text and icon of a `.secondary` button, e.g. a response
    /// choice in its traffic-light colour. Ignored by the other styles.
    let color: Color?
    /// Links that hand off to Safari leave the alert up so the person can
    /// still answer it when they come back.
    let dismissesAlert: Bool
    let handler: () -> Void

    init(
        _ title: String,
        systemImage: String? = nil,
        style: Style = .secondary,
        color: Color? = nil,
        dismissesAlert: Bool = true,
        handler: @escaping () -> Void = {}
    ) {
        self.title = title
        self.systemImage = systemImage
        self.style = style
        self.color = color
        self.dismissesAlert = dismissesAlert
        self.handler = handler
    }
}

/// A single-line text field shown between an alert's message and its buttons.
struct WTMAlertTextField {
    let placeholder: String
    let text: Binding<String>
    let keyboardType: UIKeyboardType
    /// Caps the text as it's typed and shows a running count under the
    /// field. `nil` for no limit.
    let characterLimit: Int?

    init(
        _ placeholder: String,
        text: Binding<String>,
        keyboardType: UIKeyboardType = .default,
        characterLimit: Int? = nil
    ) {
        self.placeholder = placeholder
        self.text = text
        self.keyboardType = keyboardType
        self.characterLimit = characterLimit
    }
}

/// Everything the presenter needs to draw one alert, captured at the moment
/// it was asked for.
struct WTMAlertRequest: Identifiable {
    let id: UUID
    let title: String
    /// Optional SF Symbol drawn before the title, hierarchical.
    let systemImage: String?
    let message: String?
    let textField: WTMAlertTextField?
    let actions: [WTMAlertAction]
    /// Puts the presenting binding back to `false`.
    let onDismiss: () -> Void
}

// MARK: - View modifiers

extension View {
    /// Presents a branded alert while `isPresented` is true.
    ///
    /// List the actions most important first. Two short actions sit side by
    /// side with the first on the right, where iOS puts the confirming one.
    /// With no actions given, a single filled "okay" acknowledges it.
    func wtmAlert(
        _ title: String,
        systemImage: String? = nil,
        isPresented: Binding<Bool>,
        message: String? = nil,
        textField: WTMAlertTextField? = nil,
        actions: [WTMAlertAction] = [WTMAlertAction("okay", style: .primary)]
    ) -> some View {
        modifier(WTMAlertModifier(
            title: title,
            systemImage: systemImage,
            message: message,
            textField: textField,
            isPresented: isPresented,
            actions: actions
        ))
    }

    /// Presents a branded alert while `item` is non-nil, building its message
    /// and actions from the item.
    func wtmAlert<Item>(
        _ title: String,
        item: Binding<Item?>,
        message: (Item) -> String?,
        actions: (Item) -> [WTMAlertAction]
    ) -> some View {
        let value = item.wrappedValue
        return wtmAlert(
            title,
            isPresented: Binding(
                get: { item.wrappedValue != nil },
                set: { if !$0 { item.wrappedValue = nil } }
            ),
            message: value.flatMap(message),
            actions: value.map(actions) ?? []
        )
    }
}

private struct WTMAlertModifier: ViewModifier {
    let title: String
    let systemImage: String?
    let message: String?
    let textField: WTMAlertTextField?
    @Binding var isPresented: Bool
    let actions: [WTMAlertAction]

    /// Fresh for every presentation, so the presenter can tell this showing
    /// apart from an earlier one that's still animating out.
    @State private var presentedID: UUID?

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { _, shown in
                if shown {
                    present()
                } else {
                    withdraw()
                }
            }
            // A system alert goes away with the screen that raised it.
            .onDisappear {
                guard presentedID != nil else { return }
                withdraw()
                isPresented = false
            }
    }

    private func present() {
        guard presentedID == nil else { return }
        let id = UUID()
        presentedID = id
        let binding = $isPresented
        WTMAlertCenter.shared.present(WTMAlertRequest(
            id: id,
            title: title,
            systemImage: systemImage,
            message: message,
            textField: textField,
            actions: actions,
            onDismiss: { binding.wrappedValue = false }
        ))
    }

    private func withdraw() {
        guard let id = presentedID else { return }
        presentedID = nil
        WTMAlertCenter.shared.withdraw(id: id)
    }
}

// MARK: - Presenter

/// Shows one alert at a time, queueing the rest, in a window of its own above
/// the app's.
///
/// A window rather than a sheet or overlay on the presenting view: it dims and
/// blocks the tab bar like a system alert, works from views that are already
/// presenting a sheet, and can be reached from non-view code (`AlertManager`).
@MainActor
@Observable
final class WTMAlertCenter {
    static let shared = WTMAlertCenter()

    /// The alert that should be on screen. The host animates toward it.
    private(set) var current: WTMAlertRequest?

    @ObservationIgnored private var queue: [WTMAlertRequest] = []
    @ObservationIgnored private var window: UIWindow?
    @ObservationIgnored private weak var previousKeyWindow: UIWindow?

    private init() {}

    func present(_ request: WTMAlertRequest) {
        guard current?.id != request.id, !queue.contains(where: { $0.id == request.id }) else { return }
        if current == nil {
            show(request)
        } else {
            queue.append(request)
        }
    }

    /// The presenting binding went false on its own, so the alert goes too.
    func withdraw(id: UUID) {
        if current?.id == id {
            advance()
        } else {
            queue.removeAll { $0.id == id }
        }
    }

    func choose(_ action: WTMAlertAction, in request: WTMAlertRequest) {
        guard action.dismissesAlert else {
            action.handler()
            return
        }
        // Ignores a second tap while the card is animating out.
        guard current?.id == request.id else { return }
        advance()
        request.onDismiss()
        action.handler()
    }

    /// Called by the host once the last card has finished animating out.
    fileprivate func hostDidClear() {
        guard current == nil, let window, !window.isHidden else { return }
        window.isHidden = true
        previousKeyWindow?.makeKey()
        previousKeyWindow = nil
    }

    private func advance() {
        show(queue.isEmpty ? nil : queue.removeFirst())
    }

    private func show(_ request: WTMAlertRequest?) {
        if request != nil { attachWindow() }
        current = request
    }

    private func attachWindow() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            return
        }

        let window = self.window ?? makeWindow(in: scene)
        self.window = window
        guard window.isHidden else { return }

        if let key = scene.keyWindow, key !== window {
            previousKeyWindow = key
        }
        // Key so a text field in the alert can take the keyboard.
        window.makeKeyAndVisible()
    }

    private func makeWindow(in scene: UIWindowScene) -> UIWindow {
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        window.backgroundColor = .clear
        let host = UIHostingController(rootView: WTMAlertHost(center: self))
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = true
        return window
    }
}

// MARK: - Drawing

private struct WTMAlertHost: View {
    let center: WTMAlertCenter

    /// Trails `center.current` so changes to it can be animated: the first
    /// alert would otherwise be part of the window's first frame and pop in.
    @State private var displayed: WTMAlertRequest?

    var body: some View {
        ZStack {
            if displayed != nil {
                Color.black.opacity(0.25)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }

            if let displayed {
                WTMAlertCard(request: displayed) { action in
                    center.choose(action, in: displayed)
                }
                .id(displayed.id)
                .transition(.scale(scale: 1.08).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: center.current?.id, initial: true) {
            let next = center.current
            let animation: Animation = next == nil ? .easeOut(duration: 0.15) : .spring(duration: 0.3)
            withAnimation(animation) {
                displayed = next
            } completion: {
                if center.current == nil { center.hostDidClear() }
            }
        }
    }
}

private struct WTMAlertCard: View {
    let request: WTMAlertRequest
    let onChoose: (WTMAlertAction) -> Void

    @State private var text = ""
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Scrolls only when a long message at a large text size would
            // otherwise push the buttons off screen.
            ViewThatFits(in: .vertical) {
                header
                ScrollView { header }
                    .scrollBounceBehavior(.basedOnSize)
            }

            if let field = request.textField {
                textField(field)
            }

            buttons
        }
        .padding(18)
        .frame(maxWidth: 340)
        .glassEffect(.regular, in: .rect(cornerRadius: 34))
        .padding(.horizontal, 24)
        .padding(.vertical, 40)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Centred on the whole title, so a title that wraps keeps its
            // symbol in the middle rather than pinned to the first line.
            HStack(alignment: .center, spacing: 8) {
                if let systemImage = request.systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 20, weight: .regular))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                }
                Text(request.title)
                    .font(.wtmBold(22, relativeTo: .headline))
                    .foregroundStyle(.primary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if let message = request.message, !message.isEmpty {
                Text(message)
                    .font(.wtmRegular(16, relativeTo: .subheadline))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 6)
    }

    private func textField(_ field: WTMAlertTextField) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextField(field.placeholder, text: $text)
                .font(.wtmRegular(17, relativeTo: .body))
                .keyboardType(field.keyboardType)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isFieldFocused)
                .padding(.horizontal, 18)
                .frame(minHeight: 48)
                .background(Color.primary.opacity(0.08), in: .capsule)
                .onAppear {
                    text = field.text.wrappedValue
                    isFieldFocused = true
                }
                .onChange(of: text) { _, newValue in
                    // Trimmed as you type rather than refused on save, so
                    // you see it stop instead of losing the end later.
                    if let limit = field.characterLimit, newValue.count > limit {
                        text = String(newValue.prefix(limit))
                        return
                    }
                    field.text.wrappedValue = newValue
                }

            if let limit = field.characterLimit {
                Text("\(text.count)/\(limit)")
                    .font(.wtmFootnote)
                    .foregroundStyle(text.count >= limit ? Color.wtmDarkRed : Color.wtmSecondaryLabel)
                    .monospacedDigit()
                    .padding(.horizontal, 12)
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if request.actions.count == 2 {
            ViewThatFits(in: .horizontal) {
                // Most important on the right, where iOS puts the confirming
                // action of a two-button alert. Only when both labels fit in
                // their half whole; otherwise the stack below takes over.
                EqualWidthRow(spacing: 10) {
                    ForEach(request.actions.reversed()) { button(for: $0) }
                }
                VStack(spacing: 10) {
                    ForEach(request.actions) { button(for: $0) }
                }
            }
        } else {
            VStack(spacing: 10) {
                ForEach(request.actions) { button(for: $0) }
            }
        }
    }

    private func button(for action: WTMAlertAction) -> some View {
        Button {
            onChoose(action)
        } label: {
            label(for: action)
                .font(isFilled(action.style) ? .wtmBold(18, relativeTo: .body) : .wtmRegular(18, relativeTo: .body))
                .foregroundStyle(foreground(for: action))
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(background(for: action.style), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func label(for action: WTMAlertAction) -> some View {
        if let systemImage = action.systemImage {
            Label(action.title, systemImage: systemImage)
        } else {
            Text(action.title)
        }
    }

    private func isFilled(_ style: WTMAlertAction.Style) -> Bool {
        style == .primary || style == .destructivePrimary
    }

    private func foreground(for action: WTMAlertAction) -> Color {
        switch action.style {
        case .primary, .destructivePrimary: .white
        case .secondary: action.color ?? .primary
        case .destructive: .red
        }
    }

    private func background(for style: WTMAlertAction.Style) -> Color {
        switch style {
        case .primary: .wtmDialogProminent
        case .destructivePrimary: .red
        case .secondary, .destructive: Color.primary.opacity(0.08)
        }
    }
}

/// Lays its buttons out side by side at equal widths, and reports a width too
/// big to fit whenever the widest one wouldn't fit in its share untruncated.
///
/// A plain `HStack` doesn't do that: inside `ViewThatFits` it only has to fit
/// in total, then splits the room evenly, so a long label beside a short one
/// got cut off ("oops, canc…") instead of the buttons stacking.
private struct EqualWidthRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
        let widest = ideals.map(\.width).max() ?? 0
        let tallest = ideals.map(\.height).max() ?? 0
        let gaps = spacing * CGFloat(max(subviews.count - 1, 0))
        let needed = widest * CGFloat(subviews.count) + gaps
        // Never claims less than it needs, so `ViewThatFits` rejects it when
        // the offered width is too narrow.
        return CGSize(width: max(proposal.width ?? needed, needed), height: tallest)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let width = (bounds.width - gaps) / CGFloat(subviews.count)
        var x = bounds.minX
        for subview in subviews {
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                proposal: ProposedViewSize(width: width, height: bounds.height)
            )
            x += width + spacing
        }
    }
}
