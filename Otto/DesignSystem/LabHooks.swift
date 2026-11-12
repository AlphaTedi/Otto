import SwiftUI

// MARK: - Hooks for Otto Lab's review tools (Otto/LabTools)
//
// The design-review toolbar (inspect, measure, rulers, annotate, Break UI,
// tweaks) needs four small doors into the app. They live here, in the
// design system, because the components are what they read and bend:
//
//   • `.dsInspect(_:_:)` — a component reports its frame and tokens, so the
//     inspector can name "Button · primary md" rather than a bare rectangle.
//   • `DSTweak.v(_:_:)` — a token reads a live override (the Tweaks panel).
//   • `BreakUI.pseudo` — every UI string lengthened (L10n.t).
//   • `LabPin.isOn` — the notch stays open while a tool is in use.
//
// Outside Debug and Otto Lab each one compiles to its plain value and does
// nothing.

/// A live override for a design token, for the Tweaks panel.
enum DSTweak {
    #if DEBUG || OTTO_LAB
    /// Written on the main thread by the Tweaks panel only.
    nonisolated(unsafe) static var overrides: [String: CGFloat] = [:]
    #endif

    @inline(__always)
    nonisolated static func v(_ key: String, _ value: CGFloat) -> CGFloat {
        #if DEBUG || OTTO_LAB
        return overrides[key] ?? value
        #else
        return value
        #endif
    }
}

/// Break UI: strings stretched to test the layout's limits.
enum BreakUI {
    #if DEBUG || OTTO_LAB
    nonisolated(unsafe) static var pseudo = false

    /// "Add to Work…" → "[Àdd tö Wörk… ·········]": accented and about 40 %
    /// longer, the usual pseudo-localisation, so clipping and wrapping show.
    nonisolated static func stretch(_ text: String) -> String {
        guard pseudo, !text.isEmpty else { return text }
        let accents: [Character: Character] = ["a": "à", "e": "ë", "i": "ï", "o": "ö", "u": "ü",
                                               "A": "Å", "E": "É", "O": "Ø", "c": "ç", "n": "ñ"]
        let swapped = String(text.map { accents[$0] ?? $0 })
        let pad = String(repeating: "·", count: max(3, text.count * 2 / 5))
        return "[" + swapped + " " + pad + "]"
    }
    #else
    nonisolated static func stretch(_ text: String) -> String { text }
    #endif
}

/// Keeps the notch open while a review tool is being used on it.
enum LabPin {
    #if DEBUG || OTTO_LAB
    nonisolated(unsafe) static var isOn = false
    #else
    static let isOn = false
    #endif
}

// MARK: Inspect

#if DEBUG || OTTO_LAB
/// What the inspector knows about one component on screen.
struct DSInspectEntry {
    let name: String
    let detail: String
    /// In the notch window's SwiftUI space (top-left origin).
    var frame: CGRect
}

/// The components on screen, by id. Written from layout, read by the overlay.
enum DSInspectRegistry {
    nonisolated(unsafe) static var isOn = false
    nonisolated(unsafe) static var entries: [UUID: DSInspectEntry] = [:]
}

/// Off inside Otto Lab's own panels: their components live in other windows
/// and must not be mistaken for the notch's.
private struct DSInspectSilencedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var dsInspectSilenced: Bool {
        get { self[DSInspectSilencedKey.self] }
        set { self[DSInspectSilencedKey.self] = newValue }
    }
}

private struct DSInspectReporter: ViewModifier {
    let name: String
    let detail: String
    @State private var id = UUID()
    @Environment(\.dsInspectSilenced) private var silenced

    func body(content: Content) -> some View {
        if DSInspectRegistry.isOn && !silenced {
            content.background(GeometryReader { proxy in
                Color.clear
                    .onAppear { report(proxy.frame(in: .global)) }
                    .onChange(of: proxy.frame(in: .global)) { report($0) }
                    .onDisappear { DSInspectRegistry.entries[id] = nil }
            })
        } else {
            content
        }
    }

    private func report(_ frame: CGRect) {
        DSInspectRegistry.entries[id] = DSInspectEntry(name: name, detail: detail, frame: frame)
    }
}
#endif

extension View {
    /// Names this component for Otto Lab's inspector: `name` is what it is
    /// ("Button · primary md"), `detail` its tokens ("radius 8 · font 12").
    @ViewBuilder
    func dsInspect(_ name: String, _ detail: String = "") -> some View {
        #if DEBUG || OTTO_LAB
        modifier(DSInspectReporter(name: name, detail: detail))
        #else
        self
        #endif
    }
}

// MARK: Refresh

#if DEBUG || OTTO_LAB
/// Rebuilds the notch's view tree when a tweak or Break UI changes, so values
/// read as `static` tokens are read again.
@MainActor
final class LabRefresh: ObservableObject {
    static let shared = LabRefresh()
    @Published private(set) var generation = 0
    func bump() { generation += 1 }
}

private struct LabRefreshable: ViewModifier {
    @ObservedObject private var refresh = LabRefresh.shared
    func body(content: Content) -> some View { content.id(refresh.generation) }
}
#endif

extension View {
    /// Otto Lab: rebuilt whenever a tweak changes (LabRefresh).
    @ViewBuilder
    func labRefreshable() -> some View {
        #if DEBUG || OTTO_LAB
        modifier(LabRefreshable())
        #else
        self
        #endif
    }
}
