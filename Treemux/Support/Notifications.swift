//
//  Notifications.swift
//  Treemux

import Foundation

extension Notification.Name {
    /// Posted when the active theme changes. `object` is the new `Theme`.
    static let themeDidChange = Notification.Name("treemux.themeDidChange")
}
