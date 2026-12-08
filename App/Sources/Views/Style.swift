import SwiftUI

// The app's look in one place: one brand color (AccentColor, a deep blue), red only for
// recording, Liquid Glass buttons and calm cards. Everything grows with Dynamic Type, and rows
// stack instead of squeezing at the accessibility sizes Dad uses.

/// A full-width action button. `.primary` is the one main action on a screen (brand-colored
/// glass); `.secondary` is plain glass.
struct ActionButton: View {
    enum Kind { case primary, secondary }

    let title: String
    let systemImage: String
    var kind: Kind = .secondary
    var busy = false
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            Group {
                if busy { ProgressView() } else { Label(title, systemImage: systemImage) }
            }
            .actionLabel()
            // On the brand-colored button the icon would otherwise take the same blue and vanish.
            .foregroundStyle(kind == .primary ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        }
        switch kind {
        case .primary: button.buttonStyle(.glassProminent)
        case .secondary: button.buttonStyle(.glass)
        }
    }
}

extension View {
    /// Text and size shared by every action button, so they line up.
    func actionLabel() -> some View {
        labelStyle(ActionLabelStyle())
            .font(.title3.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 52)
    }
}

/// Icon and words with a steady gap, so they don't crowd when the words wrap at large sizes.
struct ActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.icon
            configuration.title
        }
    }
}

/// Side by side when there's room, one above the other at large text sizes.
struct AdaptiveStack<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if size.isAccessibilitySize {
            VStack(spacing: spacing) { content }
        } else {
            HStack(spacing: spacing) { content }
        }
    }
}

/// A softly tinted box around the client name or address: reads as something to tap without
/// looking like one of the action buttons. Each kind of box has its own color so they're easy
/// to tell apart. The text wraps inside it at large sizes.
struct FieldBoxStyle: ButtonStyle {
    var tint: Color = .accentColor

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "pencil")
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(tint.opacity(configuration.isPressed ? 0.22 : 0.12),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// The colors of the job screen's boxes.
enum BoxColor {
    static let client = Color.accentColor
    static let address = Color.green
}

/// A white (or dark) rounded card on the grouped background.
extension View {
    func card() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
