import Foundation
import Observation
import SwiftUI

enum ToastStyle: Sendable, Equatable {
    case info
    case success
    case warning

    var iconColor: Color {
        switch self {
        case .info: return .accentColor
        case .success: return .green
        case .warning: return .orange
        }
    }
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let icon: String
    let message: String
    let style: ToastStyle
    let actionTitle: String?

    static func == (lhs: ToastMessage, rhs: ToastMessage) -> Bool {
        lhs.id == rhs.id
    }
}

@MainActor
@Observable
final class ToastManager {
    private(set) var currentToast: ToastMessage?
    private var actionHandler: (@MainActor () -> Void)?
    private var dismissTask: Task<Void, Never>?

    func show(
        _ message: String,
        icon: String = "checkmark.circle.fill",
        style: ToastStyle = .success,
        duration: Duration = .seconds(3.6),
        actionTitle: String? = nil,
        action: (@MainActor () -> Void)? = nil
    ) {
        dismissTask?.cancel()
        let toast = ToastMessage(
            icon: icon,
            message: message,
            style: style,
            actionTitle: actionTitle
        )
        currentToast = toast
        actionHandler = action

        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.dismiss(id: toast.id)
        }
    }

    func performCurrentAction() {
        let handler = actionHandler
        dismiss()
        handler?()
    }

    func dismiss(id: UUID? = nil) {
        if let id, currentToast?.id != id {
            return
        }
        dismissTask?.cancel()
        dismissTask = nil
        currentToast = nil
        actionHandler = nil
    }
}

struct ToastBannerView: View {
    let toast: ToastMessage
    let onAction: () -> Void
    let onDismiss: () -> Void

    @Environment(\.memoryBoxTheme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(toast.style == .info ? theme.accent : toast.style.iconColor)

            Text(toast.message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)

            if let actionTitle = toast.actionTitle {
                Button(actionTitle) {
                    onAction()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .help("Hinweis schliessen")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThickMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(theme.border.opacity(0.95), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
    }
}
