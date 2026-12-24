//
//  PhoneNumberFieldView.swift
//  wtm?
//
//  Wraps PhoneNumberKit's `PhoneNumberTextField` for SwiftUI.
//
//  The onboarding phone step relies on that class for the country flag, the
//  dialling prefix, the country-specific example placeholder, and live
//  reformatting as digits are typed. Reimplementing that on a plain `TextField`
//  would mean reimplementing international phone formatting, so the UIKit view
//  is kept and bridged instead.
//

import SwiftUI
import PhoneNumberKit

struct PhoneNumberFieldView: UIViewRepresentable {
    @Binding var text: String
    /// The country the field is reading the number as. Whatever is typed
    /// without a "+" belongs to this country, so it has to be parsed with it:
    /// someone who picks the UK and types "07911 123456" means +44, not a
    /// malformed US number.
    @Binding var region: String
    /// Called when the keyboard's return key is pressed.
    var onSubmit: () -> Void = {}

    init(text: Binding<String>, region: Binding<String>, onSubmit: @escaping () -> Void = {}) {
        _text = text
        _region = region
        self.onSubmit = onSubmit
    }

    func makeUIView(context: Context) -> RegionField {
        // Presented as a sheet rather than pushed. Pushing a UIKit controller
        // onto the navigation controller behind a SwiftUI NavigationStack
        // leaves the stack's path out of step with what's on screen.
        PhoneNumberKit.CountryCodePicker.forceModalPresentation = true
        PhoneNumberKit.CountryCodePicker.alwaysShowsSearchBar = true

        let field = RegionField(region: region)

        // Matches the previous storyboard configuration.
        field.withPrefix = true
        field.withFlag = true
        field.withExamplePlaceholder = true
        // Tapping the flag opens a searchable country list. Without it the
        // only way to enter a non-local number was to know to delete the
        // prefilled "+1" and type the right dialling code by hand.
        field.withDefaultPickerUI = true

        field.font = UIFont(name: Font.WTM.thin, size: 25)
        field.textColor = UIColor(named: "darkBlueOnLight")
        field.tintColor = UIColor(named: "darkBlueOnLight")
        field.backgroundColor = .clear
        field.borderStyle = .none
        // The storyboard field was textAlignment="center" across its full width.
        field.textAlignment = .center
        field.keyboardType = .phonePad
        field.textContentType = .telephoneNumber
        field.adjustsFontForContentSizeCategory = true

        field.delegate = context.coordinator
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.editingChanged(_:)),
            for: .editingChanged
        )
        // Picking a country rewrites the text in code, which UIKit doesn't
        // report as an edit, so the binding would keep the old number.
        field.onProgrammaticChange = { [weak coordinator = context.coordinator] field in
            coordinator?.editingChanged(field)
        }
        return field
    }

    func updateUIView(_ field: RegionField, context: Context) {
        context.coordinator.parent = self
        // Only write back when the values genuinely differ, otherwise assigning
        // `text` fights the field's own live formatting and moves the caret.
        if field.text != text {
            field.isApplyingBinding = true
            field.text = text
            field.isApplyingBinding = false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PhoneNumberFieldView

        init(parent: PhoneNumberFieldView) {
            self.parent = parent
        }

        @objc func editingChanged(_ field: UITextField) {
            let newText = field.text ?? ""
            if parent.text != newText { parent.text = newText }

            if let field = field as? PhoneNumberTextField, parent.region != field.currentRegion {
                parent.region = field.currentRegion
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            parent.onSubmit()
            return false
        }
    }

    /// `PhoneNumberTextField` with a starting country of our choosing and a
    /// hook for text it changes itself.
    final class RegionField: PhoneNumberTextField {
        private let initialRegion: String
        var onProgrammaticChange: ((RegionField) -> Void)?
        /// Set while `updateUIView` copies the binding in, so that write
        /// isn't echoed straight back into the binding mid-update.
        var isApplyingBinding = false

        init(region: String) {
            initialRegion = region
            // Shares the app's already-loaded metadata instead of parsing
            // the whole numbering plan database again for every field.
            super.init(frame: .zero, phoneNumberKit: PhoneNumbers.utility)
        }

        @available(*, unavailable)
        required init(coder aDecoder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        /// The field otherwise starts from `PhoneNumberKit.defaultRegionCode()`,
        /// which asks CoreTelephony first and, since iOS 16, gets nothing back.
        /// Only read once, to seed the formatter; the country picker takes
        /// over from there.
        override var defaultRegion: String {
            get { initialRegion }
            // Nothing here sets it, and the library has deprecated doing so
            // in favour of exactly this override.
            set {}
        }

        override var text: String? {
            didSet {
                guard !isApplyingBinding else { return }
                onProgrammaticChange?(self)
            }
        }
    }
}
