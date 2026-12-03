import GravityCore
import SwiftUI

/// One place for radii, spacing and card styling, so the window looks like a
/// single product instead of a pile of controls.
enum Theme {
    static let corner: CGFloat = 20
    static let smallCorner: CGFloat = 14
    static let padding: CGFloat = 22
    static let gap: CGFloat = 14
}

extension View {
    /// A calm, elevated card: soft material, hairline border, gentle shadow.
    func cardSurface(_ tint: Color? = nil) -> some View {
        modifier(CardSurface(tint: tint))
    }
}

private struct CardSurface: ViewModifier {
    let tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
        content
            .background {
                if let tint {
                    shape.fill(LinearGradient(colors: [tint.opacity(0.20), tint.opacity(0.05)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(shape.strokeBorder(tint.opacity(0.28), lineWidth: 1))
                } else {
                    shape.fill(.regularMaterial)
                        .overlay(shape.strokeBorder(.separator.opacity(0.6), lineWidth: 1))
                }
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.10), radius: 14, y: 6)
    }
}

extension AppState {
    var tint: Color {
        switch self {
        case .modified, .profileAvailable: .accentColor
        case .partiallyModified, .updateDetected: .orange
        case .integrityMismatch, .restoreRequired, .signatureError: .red
        case .networkError, .unsupported: .orange
        case .original, .notInstalled, .operationInProgress: .secondary
        }
    }
}
