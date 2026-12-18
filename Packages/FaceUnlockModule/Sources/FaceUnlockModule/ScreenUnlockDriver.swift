import AppKit
import ApplicationServices
import Foundation

public enum ScreenUnlockResult: Equatable, Sendable {
    case submitted
    case blocked(reason: String)
}

@MainActor
public protocol ScreenUnlockDriver: Sendable {
    var driverName: String { get }
    func submitPassword(_ password: String) async -> ScreenUnlockResult
}

@MainActor
public final class UserSpaceCGEventUnlockDriver: ScreenUnlockDriver {
    public let driverName = "User-Space CGEvent (Accessibility)"

    public init() {}

    public func submitPassword(_ password: String) async -> ScreenUnlockResult {
        guard AXIsProcessTrusted() else {
            return .blocked(reason: "Accessibility permission required.")
        }

        // Wake display / focus lock screen password field, type password, press Return
        let src = CGEventSource(stateID: .hidSystemState)
        for utf16Unit in password.utf16 {
            var char = utf16Unit
            let keyDown = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true)
            keyDown?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &char)
            let keyUp = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)
            keyUp?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &char)
            keyDown?.post(tap: .cghidEventTap)
            keyUp?.post(tap: .cghidEventTap)
        }

        let returnDown = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: true)
        let returnUp = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: false)
        returnDown?.post(tap: .cghidEventTap)
        returnUp?.post(tap: .cghidEventTap)

        return .submitted
    }
}
