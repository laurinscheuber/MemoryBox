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

enum KeyboardFocusHelper {
    /// Resigns first-responder focus from any active text field (e.g. search bar or note editor)
    /// so arrow keys, Spacebar, and single-key shortcuts immediately reach the grid or lightbox.
    @MainActor
    static func resignTextFocus() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if let responder = window.firstResponder,
           responder is NSTextView || responder is NSTextField
        {
            window.makeFirstResponder(nil)
        }
    }
}

@MainActor
private final class KeyHandlerBox {
    var onKey: (KeyCommand) -> Bool = { _ in false }
}

private struct KeyboardEventMonitorModifier: ViewModifier {
    let isEnabled: Bool
    let onKey: (KeyCommand) -> Bool

    @State private var monitorToken: Any?
    @State private var handlerBox = KeyHandlerBox()

    func body(content: Content) -> some View {
        // Keep the reference box updated on every SwiftUI render so the NSEvent monitor
        // never executes a stale closure captured from an earlier render pass.
        handlerBox.onKey = onKey

        return content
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
        let box = handlerBox
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Do not intercept shortcuts when a modal sheet or the native Settings window is active
            if let keyWindow = NSApp.keyWindow {
                if keyWindow.sheetParent != nil {
                    return event
                }
                let winID = keyWindow.identifier?.rawValue.lowercased() ?? ""
                if winID.contains("settings") {
                    return event
                }
                if let responder = keyWindow.firstResponder,
                   responder is NSTextView || responder is NSTextField
                {
                    // Pressing Escape while inside a text field (e.g. Search) cleanly exits text editing
                    // so grid/lightbox keyboard navigation works right away.
                    if event.keyCode == 53 {
                        keyWindow.makeFirstResponder(nil)
                        return nil
                    }
                    return event
                }
            }

            // Do not hijack system shortcuts with Command, Control, or Option modifiers
            let disallowed: NSEvent.ModifierFlags = [.command, .control, .option]
            if !event.modifierFlags.intersection(disallowed).isEmpty {
                return event
            }

            guard let command = Self.mapEvent(event) else {
                return event
            }

            return box.onKey(command) ? nil : event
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
