import AppKit
import SwiftUI

enum KeyCommand: Equatable {
    case leftArrow
    case rightArrow
    case upArrow
    case downArrow
    case space
    case returnKey
    case escape
    case character(String)
}

private struct KeyboardEventMonitorModifier: ViewModifier {
    let isEnabled: Bool
    let onKey: (KeyCommand) -> Bool

    @State private var monitorToken: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                installMonitorIfNeeded()
            }
            .onChange(of: isEnabled) { _, newValue in
                if newValue {
                    installMonitorIfNeeded()
                } else {
                    removeMonitor()
                }
            }
            .onDisappear {
                removeMonitor()
            }
    }

    private func installMonitorIfNeeded() {
        guard isEnabled, monitorToken == nil else { return }
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Do not intercept shortcuts while typing in any text field / editor
            if let responder = NSApp.keyWindow?.firstResponder,
               responder is NSTextView || responder is NSTextField
            {
                return event
            }

            // Do not hijack system shortcuts with Command, Control, or Option modifiers
            let disallowed: NSEvent.ModifierFlags = [.command, .control, .option]
            if !event.modifierFlags.intersection(disallowed).isEmpty {
                return event
            }

            guard let command = Self.mapEvent(event) else {
                return event
            }

            return onKey(command) ? nil : event
        }
    }

    private func removeMonitor() {
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
        }
    }

    private static func mapEvent(_ event: NSEvent) -> KeyCommand? {
        switch event.keyCode {
        case 123: return .leftArrow
        case 124: return .rightArrow
        case 126: return .upArrow
        case 125: return .downArrow
        case 49: return .space
        case 36, 76: return .returnKey
        case 53: return .escape
        default:
            if let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty {
                return .character(chars)
            }
            return nil
        }
    }
}

extension View {
    func onKeyboardCommand(enabled: Bool = true, perform handler: @escaping (KeyCommand) -> Bool) -> some View {
        modifier(KeyboardEventMonitorModifier(isEnabled: enabled, onKey: handler))
    }
}
