//
//  AlertManager.swift
//  wtm?
//
//  Created by Matthew McDonnell on 5/30/21.
//

import Foundation
import UIKit

// Presents UIKit alerts, so the whole type belongs on the main actor. It was
// previously nonisolated and reached into UIApplication.shared / window state
// from whatever thread the caller happened to be on.
@MainActor
final class AlertManager {
    static let shared = AlertManager()

    private init() {}

    /// Shows the app's branded alert from code that has no view to hang a
    /// `.wtmAlert` on. It draws in its own window, so there's no need to find
    /// the frontmost view controller.
    public func showAlert(title: String, message: String) {
        WTMAlertCenter.shared.present(WTMAlertRequest(
            id: UUID(),
            title: title,
            systemImage: nil,
            message: message,
            textField: nil,
            actions: [WTMAlertAction("okay", style: .primary)],
            onDismiss: {}
        ))
    }
}

extension UIAlertAction {
    var titleTextColor: UIColor? {
        get {
            return self.value(forKey: "titleTextColor") as? UIColor
        } set {
            self.setValue(newValue, forKey: "titleTextColor")
        }
    }
}
