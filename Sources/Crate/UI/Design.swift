import SwiftUI
import CrateCore

extension SourceKind {
    var tint: Color {
        switch self {
        case .spotify: Color(red: 0.11, green: 0.73, blue: 0.33)
        case .soundcloud: Color(red: 1.0, green: 0.42, blue: 0.0)
        case .appleMusic: Color(red: 0.98, green: 0.26, blue: 0.36)
        case .youtube: Color(red: 0.9, green: 0.1, blue: 0.1)
        case .bandcamp: Color(red: 0.11, green: 0.6, blue: 0.69)
        }
    }

    var symbol: String {
        switch self {
        case .spotify: "dot.radiowaves.left.and.right"
        case .soundcloud: "cloud.fill"
        case .appleMusic: "music.note"
        case .youtube: "play.rectangle.fill"
        case .bandcamp: "music.note.house.fill"
        }
    }
}

extension Stage {
    var tint: Color {
        switch self {
        case .ready: .green
        case .alreadyInLibrary: .secondary
        case .needsAttention: .orange
        case .needsDecision: .yellow
        case .cancelled: .secondary
        case .queued: .secondary
        default: .accentColor
        }
    }
}

/// Liquid Glass on macOS 26+, a material on earlier systems.
struct GlassPanel: ViewModifier {
    var cornerRadius: CGFloat = 16
    var tint: Color? = nil

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(tint.map { .regular.tint($0.opacity(0.15)) } ?? .regular,
                                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

extension View {
    func glassPanel(cornerRadius: CGFloat = 16, tint: Color? = nil) -> some View {
        modifier(GlassPanel(cornerRadius: cornerRadius, tint: tint))
    }
}

/// Small capsule label used for source, quality, and stage.
struct Pill: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = .secondary
    var filled = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).font(.caption.weight(.medium)).monospacedDigit()
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .foregroundStyle(filled ? Color.white : tint)
        .background(filled ? tint : tint.opacity(0.13), in: Capsule())
        .fixedSize()
    }
}
