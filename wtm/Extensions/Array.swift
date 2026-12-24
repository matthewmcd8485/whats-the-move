//
//  Array.swift
//  wtm?
//
//  Created by Matthew McDonnell on 6/2/21.
//

import Foundation

extension Array where Element:Equatable {
    func removeDuplicates() -> [Element] {
        var result = [Element]()
        
        for value in self {
            if result.contains(value) == false {
                result.append(value)
            }
        }
        return result
    }
}

/// A navigation route that can say whether another route shows the same
/// screen, even when the two carry different incidental data (a display name,
/// a notification's answer).
protocol NavigationRoute: Hashable {
    func showsSameScreen(as other: Self) -> Bool
}

extension Array where Element: NavigationRoute {
    /// Pushes `route`, unless that screen is already further back on the
    /// stack, in which case it pops back to it. Profiles link to requests and
    /// requests link back to profiles, so without this you could keep pushing
    /// the same two screens forever.
    mutating func navigate(to route: Element) {
        if let index = lastIndex(where: { $0.showsSameScreen(as: route) }) {
            removeSubrange(index.advanced(by: 1)...)
        } else {
            append(route)
        }
    }

    /// Pops `route`'s screen and everything above it, if it's on the stack.
    mutating func pop(_ route: Element) {
        guard let index = lastIndex(where: { $0.showsSameScreen(as: route) }) else { return }
        removeSubrange(index...)
    }
}

extension Array {
    func filterDuplicates(includeElement: (_ lhs:Element, _ rhs:Element) -> Bool) -> [Element]{
        var results = [Element]()
        
        forEach { (element) in
            let existingElements = results.filter {
                return includeElement(element, $0)
            }
            if existingElements.count == 0 {
                results.append(element)
            }
        }
        return results
    }
}
