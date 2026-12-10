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
        case .needsDecision: .orange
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

extension View {
    /// Icon + text in a toolbar button. Only the outer ends of a shared
    /// capsule need extra room; buttons inside it are already spaced apart.
    func toolbarLabel(first: Bool = true, last: Bool = true) -> some View {
        labelStyle(.titleAndIcon).padding(.leading, first ? 8 : 0).padding(.trailing, last ? 8 : 0)
    }
}

/// A row of filter buttons with even padding (segmented controls squeeze
/// long titles against their edges).
struct FilterBar<T: Hashable>: View {
    let options: [(value: T, title: String)]
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.value) { o in
                let on = o.value == selection
                Button { selection = o.value } label: {
                    Text(o.title).font(.callout.weight(.medium)).monospacedDigit().lineLimit(1)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.bottom, 4)
    }
}

/// A list heading without the gray band and cut-off line of a section header.
struct ListHeading: View {
    let title: String
    /// First in its list: no extra gap above.
    var first = false

    var body: some View {
        Text(title).font(.headline).foregroundStyle(.secondary)
            .padding(.top, first ? 0 : 8).padding(.bottom, 2)
            .listRowSeparator(.hidden)
            .selectionDisabled()
    }
}

/// A list with a detail pane beside it. Drag the divider to resize the pane;
/// its contents follow the width. Fixed limits, so live updates inside never
/// resize the split view mid-layout.
struct SideDetail<Main: View, Detail: View>: View {
    let showing: Bool
    var close: () -> Void
    @ViewBuilder var main: Main
    @ViewBuilder var detail: Detail

    var body: some View {
        HSplitView {
            main.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            if showing {
                ScrollView {
                    detail.frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .overlay(alignment: .topTrailing) {
                    Button(action: close) { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                        .keyboardShortcut(.cancelAction)
                        .help("Close")
                        .padding(10)
                }
                .frame(minWidth: 280, idealWidth: 360, maxWidth: 900, maxHeight: .infinity)
            }
        }
    }
}
