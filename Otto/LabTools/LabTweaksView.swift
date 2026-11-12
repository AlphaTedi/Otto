#if DEBUG || OTTO_LAB
import SwiftUI

// MARK: - Tweaks: DialKit's live knobs, on Otto's design tokens
//
// Every knob is a token that reads `DSTweak.v` (DesignTokens.swift,
// DockExperiment.swift). Moving one overrides it and rebuilds the notch
// (LabRefresh), so the change is seen at once. Versions save a set of values
// under a name to flip between; Copy puts the differences from the design
// system's values on the clipboard, ready for the agent to apply.

struct LabTweak: Identifiable {
    let key: String
    let label: String
    let value: CGFloat
    let range: ClosedRange<CGFloat>
    var id: String { key }
}

enum LabTweakCatalog {
    static let groups: [(String, [LabTweak])] = [
        ("Spacing · DSSpace", [
            .init(key: "space.xxs", label: "xxs", value: 2, range: 0...8),
            .init(key: "space.xs", label: "xs", value: 4, range: 0...12),
            .init(key: "space.s", label: "s", value: 6, range: 0...16),
            .init(key: "space.m", label: "m", value: 8, range: 0...20),
            .init(key: "space.l", label: "l", value: 10, range: 0...24),
            .init(key: "space.xl", label: "xl", value: 12, range: 0...28),
            .init(key: "space.xxl", label: "xxl", value: 16, range: 0...36),
            .init(key: "space.section", label: "section", value: 24, range: 0...48),
        ]),
        ("Radius · DSRadius", [
            .init(key: "radius.checkbox", label: "checkbox", value: 3, range: 0...9),
            .init(key: "radius.chip", label: "chip", value: 7, range: 0...16),
            .init(key: "radius.control", label: "control", value: 10, range: 0...20),
            .init(key: "radius.button", label: "button", value: 10, range: 0...20),
            .init(key: "radius.buttonSmall", label: "buttonSmall", value: 8, range: 0...16),
            .init(key: "radius.buttonLarge", label: "buttonLarge", value: 12, range: 0...24),
            .init(key: "radius.row", label: "row", value: 14, range: 0...28),
            .init(key: "radius.bar", label: "bar", value: 16, range: 0...30),
            .init(key: "radius.menu", label: "menu", value: 20, range: 0...36),
            .init(key: "radius.block", label: "block", value: 24, range: 0...44),
            .init(key: "radius.card", label: "card", value: 32, range: 0...56),
        ]),
        ("Controls · DSSize", [
            .init(key: "size.controlXS", label: "control xs", value: 24, range: 16...36),
            .init(key: "size.controlSM", label: "control sm", value: 28, range: 20...40),
            .init(key: "size.controlMD", label: "control md", value: 32, range: 24...44),
            .init(key: "size.controlLG", label: "control lg", value: 36, range: 28...48),
            .init(key: "size.controlXL", label: "control xl", value: 40, range: 32...56),
            .init(key: "size.box", label: "checkbox box", value: 18, range: 12...28),
            .init(key: "size.hairline", label: "hairline", value: 1, range: 0...3),
        ]),
        ("Type · DSType", [
            .init(key: "type.rowTitleSizeContainer", label: "row title (notch)", value: 15, range: 11...22),
            .init(key: "type.rowTitleSizePanels", label: "row title (panels)", value: 14, range: 11...20),
            .init(key: "type.cardTitleSize", label: "card title", value: 15, range: 11...22),
            .init(key: "type.body", label: "body", value: 13, range: 10...18),
            .init(key: "type.label", label: "label", value: 13, range: 10...18),
        ]),
        ("Notch · NotchContainerMetrics", [
            .init(key: "notch.panelHeight", label: "panel height", value: 470, range: 300...700),
            .init(key: "notch.rowMinHeight", label: "row min height", value: 38, range: 28...56),
            .init(key: "notch.rowGap", label: "row gap", value: 12, range: 4...24),
            .init(key: "notch.dockItem", label: "dock item", value: 30, range: 22...40),
        ]),
    ]

    static var all: [LabTweak] { groups.flatMap(\.1) }
}

@MainActor
final class LabTweakStore: ObservableObject {
    static let shared = LabTweakStore()
    private static let versionsKey = "labTweakVersions"

    @Published private(set) var values: [String: CGFloat] = [:]
    /// Saved sets, by name, in the order made.
    @Published private(set) var versions: [(name: String, values: [String: CGFloat])] = []
    @Published var current: String?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.versionsKey),
           let saved = try? JSONDecoder().decode([[String: [String: Double]]].self, from: data) {
            versions = saved.compactMap { entry in
                entry.first.map { (name: $0.key, values: $0.value.mapValues { CGFloat($0) }) }
            }
        }
    }

    func value(_ tweak: LabTweak) -> CGFloat { values[tweak.key] ?? tweak.value }

    func set(_ tweak: LabTweak, _ value: CGFloat) {
        let rounded = (value * 2).rounded() / 2
        values[tweak.key] = abs(rounded - tweak.value) < 0.01 ? nil : rounded
        apply()
    }

    func reset(_ tweak: LabTweak? = nil) {
        if let tweak { values[tweak.key] = nil } else { values = [:]; current = nil }
        apply()
    }

    func saveVersion() {
        let name = "V\(versions.count + 1)"
        versions.append((name: name, values: values))
        current = name
        persist()
    }

    func load(_ name: String) {
        guard let version = versions.first(where: { $0.name == name }) else { return }
        values = version.values
        current = name
        apply()
    }

    func delete(_ name: String) {
        versions.removeAll { $0.name == name }
        if current == name { current = nil }
        persist()
    }

    /// The differences from the design system, as the agent should apply them.
    func copy() -> Int {
        let changed = LabTweakCatalog.all.filter { values[$0.key] != nil }
        let lines = ["Otto Lab tweaks — please apply these design-token values (design system default → new):", ""]
            + changed.map { tweak in
                let group = LabTweakCatalog.groups.first { $0.1.contains { $0.key == tweak.key } }?.0 ?? ""
                return "- \(group): \(tweak.label) (`\(tweak.key)`): \(fmt(tweak.value)) → \(fmt(values[tweak.key] ?? tweak.value))"
            }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        return changed.count
    }

    private func fmt(_ v: CGFloat) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }

    private func apply() {
        DSTweak.overrides = values
        LabRefresh.shared.bump()
        AppState.shared.objectWillChange.send()
    }

    private func persist() {
        let encoded = versions.map { [$0.name: $0.values.mapValues { Double($0) }] }
        if let data = try? JSONEncoder().encode(encoded) { UserDefaults.standard.set(data, forKey: Self.versionsKey) }
    }
}

struct LabTweaksView: View {
    @ObservedObject private var store = LabTweakStore.shared
    @ObservedObject private var tools = LabTools.shared
    @Environment(\.dsPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            versionsBar
                .padding(DSSpace.xl)
            Rectangle().fill(palette.hairline).frame(height: DSSize.hairline)
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpace.xxl) {
                    ForEach(LabTweakCatalog.groups, id: \.0) { group in
                        VStack(alignment: .leading, spacing: DSSpace.s) {
                            DSSectionLabel(text: group.0)
                            ForEach(group.1) { tweak in row(tweak) }
                        }
                    }
                }
                .padding(DSSpace.xl)
            }
        }
        .frame(minWidth: 300, minHeight: 400)
        .background(Color.black)
    }

    private var versionsBar: some View {
        VStack(alignment: .leading, spacing: DSSpace.s) {
            HStack(spacing: DSSpace.s) {
                Button("Save version") { store.saveVersion() }
                    .buttonStyle(DSButtonStyle(variant: .outline, size: .sm))
                Button("Copy values") {
                    let count = store.copy()
                    tools.flash(count == 0 ? "No tweaks to copy." : "Copied \(count) tweaks — paste them to Claude.")
                }
                .buttonStyle(DSButtonStyle(variant: .primary, size: .sm))
                Spacer()
                Button("Reset") { store.reset() }
                    .buttonStyle(DSButtonStyle(variant: .ghost, size: .sm))
            }
            if !store.versions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DSSpace.xs) {
                        ForEach(store.versions, id: \.name) { version in
                            Button(version.name) { store.load(version.name) }
                                .buttonStyle(DSButtonStyle(variant: store.current == version.name ? .secondary : .ghost, size: .xs))
                                .contextMenu { Button("Delete \(version.name)") { store.delete(version.name) } }
                        }
                    }
                }
            }
        }
    }

    private func row(_ tweak: LabTweak) -> some View {
        let value = store.value(tweak)
        let changed = abs(value - tweak.value) > 0.01
        return HStack(spacing: DSSpace.m) {
            Text(tweak.label)
                .font(DSType.meta)
                .foregroundStyle(changed ? palette.textPrimary : palette.textSecondary)
                .frame(width: 110, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { store.set(tweak, $0) }), in: tweak.range)
                .controlSize(.small)
            Text(value.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", value) : String(format: "%.1f", value))
                .font(DSType.meta)
                .monospacedDigit()
                .foregroundStyle(changed ? PanelMetrics.accent : palette.textTertiary)
                .frame(width: 34, alignment: .trailing)
            Button { store.reset(tweak) } label: { OttoIcon("arrow.counterclockwise", pointSize: 10) }
                .buttonStyle(DSButtonStyle(variant: .ghost, size: .xs, square: true))
                .opacity(changed ? 1 : 0)
                .disabled(!changed)
                .ottoTooltip("Back to \(Int(tweak.value))")
        }
    }
}
#endif
