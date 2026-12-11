// The Stream-Deck-style action library (the editor window's right-hand panel, ~280 pt).
//
// FOR THE EDITOR WINDOW:
//   - `ActionLibraryView()` takes no arguments. It needs `ProfileStore` as an environment
//     object (for "Go to <profile>" presets) — MainWindow already injects it.
//   - Drag and drop: key rows are `.draggable(PresetDrag.payload(KeyPreset))` ("cutpad-preset:<id>"),
//     knob rows `.draggable(PresetDrag.payload(KnobPreset))` ("cutpad-knob:<id>"). Resolve a
//     dropped string with `PresetCatalog.shared.keyPreset(id:)` / `.knobPreset(id:)` (handles
//     the dynamic "app:<bundleID>" and "profile:<id>" ids too).
//   - Double-click / "+" / Return in search apply a preset to the selected slot through the
//     `\.libraryApply` environment value (LibraryApply.swift):
//
//       ActionLibraryView()
//           .libraryApply(key: { p in … }, knob: { p in … }, template: { t in … }, target: "Key B3")
//
//     Pass nil for closures that don't apply right now (e.g. `key: nil` while the knob is
//     selected); their "+" buttons are then hidden. The "Profiles" tab (ProfileTemplate) only
//     shows when `template` is set.
import AppKit
import SwiftUI

struct ActionLibraryView: View {
    @ObservedObject private var catalog = PresetCatalog.shared
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.libraryApply) private var apply
    @State private var query = ""
    @State private var tab: LibraryTab = .keys
    @State private var collapsed: Set<String> = []
    @State private var showAllApps = false

    enum LibraryTab: String, CaseIterable, Identifiable {
        case keys = "Keys", knob = "Knob", profiles = "Profiles"
        var id: String { rawValue }
    }

    /// `ActionLibraryView()` is the normal use; the arguments are for renders/tests.
    init(initialTab: LibraryTab = .keys, initialQuery: String = "") {
        _tab = State(initialValue: initialTab)
        _query = State(initialValue: initialQuery)
    }

    private var tabs: [LibraryTab] { apply.template == nil ? [.keys, .knob] : LibraryTab.allCases }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content.frame(maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(minWidth: 250, idealWidth: 280, maxWidth: 340)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { syncProfiles(force: true) }
        .onChange(of: profileSignature) { _, _ in syncProfiles(force: false) }
        .onChange(of: apply.template == nil) { _, noTemplates in if noTemplates && tab == .profiles { tab = .keys } }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            Picker("", selection: $tab) {
                ForEach(tabs) { t in Text(t.rawValue).tag(t) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(searchPrompt, text: $query)
                    .textFieldStyle(.plain)
                    .onSubmit(applyFirst)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).help("Clear search")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.secondary.opacity(0.25)))
        }
        .padding(10)
    }

    private var searchPrompt: String {
        switch tab {
        case .keys: return "Search \(catalog.keyPresets.count) actions"
        case .knob: return "Search knob actions"
        case .profiles: return "Search profile templates"
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch tab {
        case .keys: keyList
        case .knob: knobList
        case .profiles: templateList
        }
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    private var keyGroups: [(category: String, items: [KeyPreset])] {
        let found = catalog.search(trimmedQuery)
        let byCat = Dictionary(grouping: found, by: \.category)
        return PresetCategory.all.compactMap { c in byCat[c].map { (c, $0) } }
    }

    @ViewBuilder private var keyList: some View {
        let groups = keyGroups
        if catalog.keyPresets.isEmpty {
            ContentUnavailableView("No actions yet", systemImage: "square.grid.3x2",
                                   description: Text("The library is loading."))
        } else if groups.isEmpty {
            ContentUnavailableView.search(text: trimmedQuery)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(groups, id: \.category) { g in
                        Section {
                            if trimmedQuery.isEmpty && collapsed.contains(g.category) {
                                EmptyView()
                            } else {
                                let shown = visibleItems(g)
                                ForEach(shown) { p in LibraryKeyRow(preset: p, onApply: apply.key) }
                                if shown.count < g.items.count {
                                    Button { showAllApps = true } label: {
                                        Label("Show all \(g.items.count - 1) apps", systemImage: "chevron.down")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.borderless)
                                    .padding(.horizontal, 14).padding(.vertical, 6)
                                }
                            }
                        } header: {
                            LibrarySectionHeader(title: g.category, count: g.items.count,
                                                 collapsed: trimmedQuery.isEmpty && collapsed.contains(g.category)) {
                                if collapsed.contains(g.category) { collapsed.remove(g.category) } else { collapsed.insert(g.category) }
                            }
                        }
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    /// Apps can be hundreds: show a handful until "Show all" (search always shows every match).
    private func visibleItems(_ g: (category: String, items: [KeyPreset])) -> [KeyPreset] {
        guard g.category == "Apps", trimmedQuery.isEmpty, !showAllApps, g.items.count > 13 else { return g.items }
        return Array(g.items.prefix(13))
    }

    private var knobResults: [KnobPreset] {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return catalog.knobPresets }
        return catalog.knobPresets.filter { "\($0.title) \($0.subtitle) \($0.knob.label)".lowercased().contains(q) }
    }

    @ViewBuilder private var knobList: some View {
        let list = knobResults
        if list.isEmpty {
            ContentUnavailableView.search(text: trimmedQuery)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    LibrarySectionHeader(title: "Knob", count: list.count, collapsed: false, toggle: nil)
                    ForEach(list) { p in LibraryKnobRow(preset: p, onApply: apply.knob) }
                }
                .padding(.bottom, 8)
            }
        }
    }

    private var templateResults: [ProfileTemplate] {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return catalog.templates }
        return catalog.templates.filter { "\($0.title) \($0.summary)".lowercased().contains(q) }
    }

    @ViewBuilder private var templateList: some View {
        let list = templateResults
        if list.isEmpty {
            ContentUnavailableView.search(text: trimmedQuery)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    LibrarySectionHeader(title: "Fill this profile with", count: list.count, collapsed: false, toggle: nil)
                    ForEach(list) { t in LibraryTemplateRow(template: t, onApply: apply.template) }
                }
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.draw").foregroundStyle(.secondary)
            Text(footerText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
    }

    private var footerText: String {
        let canApply: Bool
        switch tab {
        case .keys: canApply = apply.key != nil
        case .knob: canApply = apply.knob != nil
        case .profiles: canApply = apply.template != nil
        }
        if tab == .profiles { return "Replaces all 6 keys and the knob of the selected profile." }
        let what = tab == .knob ? "the knob" : "a key"
        if canApply && tab == .knob { return "Drag onto the knob, or double-click to use it." }
        if canApply, let t = apply.target { return "Drag onto \(what), or double-click to put it on \(t)." }
        if canApply { return "Drag onto \(what), or double-click to use it." }
        return "Drag an action onto \(what) on the pad."
    }

    // MARK: Actions

    private func applyFirst() {
        switch tab {
        case .keys: if let f = keyGroups.first?.items.first { apply.key?(f) }
        case .knob: if let f = knobResults.first { apply.knob?(f) }
        case .profiles: break
        }
    }

    private var profileSignature: [String] { store.doc.profiles.map { "\($0.id)\u{1}\($0.name)" } }

    private func syncProfiles(force: Bool) {
        if LibraryProfiles.update(store.doc.profiles) || (force && catalog.keyPresets.allSatisfy { !$0.id.hasPrefix("profile:") }) {
            catalog.reload()
        }
    }
}

// MARK: - Rows

enum LibraryStyle {
    static func color(_ category: String) -> Color {
        switch category {
        case "Media": return .pink
        case "System": return .gray
        case "Screenshots": return .teal
        case "Apps": return .blue
        case "Web": return .indigo
        case "Editing": return .orange
        case "Meetings": return .green
        case "Video": return .purple
        case "Photo": return Color(red: 0.85, green: 0.6, blue: 0.0)
        case "Code & AI": return Color(red: 0.1, green: 0.6, blue: 0.55)
        case "Text & Macros": return .brown
        case "Pad": return .cyan
        case "Knob": return Color(red: 0.35, green: 0.4, blue: 0.95)
        default: return .secondary
        }
    }
}

struct LibrarySectionHeader: View {
    let title: String
    let count: Int
    let collapsed: Bool
    let toggle: (() -> Void)?

    var body: some View {
        Button { toggle?() } label: {
            HStack(spacing: 6) {
                if toggle != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                }
                Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(count)").font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(toggle == nil)
        .background(.bar)
    }
}

/// The icon tile: an app's icon, or the SF Symbol on a category-coloured rounded square.
struct LibraryIcon: View {
    let symbol: String
    let color: Color
    var appID: String? = nil
    var size: CGFloat = 24

    var body: some View {
        if let appID {
            Image(nsImage: LibraryApps.icon(forPathOrID: appID, points: size))
                .resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.26)
                .fill(color.gradient)
                .frame(width: size, height: size)
                .overlay(Image(systemName: symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
        }
    }
}

struct LibraryKeyRow: View {
    let preset: KeyPreset
    let onApply: ((KeyPreset) -> Void)?
    @State private var hover = false

    private var appID: String? {
        preset.id.hasPrefix("app:") ? String(preset.id.dropFirst(4)) : nil
    }

    var body: some View {
        HStack(spacing: 9) {
            LibraryIcon(symbol: preset.symbol, color: LibraryStyle.color(preset.category), appID: appID)
            VStack(alignment: .leading, spacing: 1) {
                Text(preset.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                if !preset.subtitle.isEmpty {
                    Text(preset.subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if hover, let onApply {
                Button { onApply(preset) } label: { Image(systemName: "plus.circle.fill").font(.system(size: 15)) }
                    .buttonStyle(.borderless).help("Put on the selected key")
            } else if !preset.key.label.isEmpty {
                LibraryLabelChip(label: preset.key.label)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Color.accentColor.opacity(0.10) : .clear).padding(.horizontal, 4))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { onApply?(preset) }
        .draggable(PresetDrag.payload(preset)) {
            LibraryKeycapPreview(label: preset.key.label, symbol: preset.symbol, color: LibraryStyle.color(preset.category), appID: appID)
        }
        .help(preset.subtitle.isEmpty ? preset.title : "\(preset.title) — \(preset.subtitle)")
    }
}

struct LibraryKnobRow: View {
    let preset: KnobPreset
    let onApply: ((KnobPreset) -> Void)?
    @State private var hover = false

    var body: some View {
        HStack(spacing: 9) {
            LibraryIcon(symbol: preset.symbol, color: LibraryStyle.color("Knob"))
            VStack(alignment: .leading, spacing: 1) {
                Text(preset.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Text(preset.subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if hover, let onApply {
                Button { onApply(preset) } label: { Image(systemName: "plus.circle.fill").font(.system(size: 15)) }
                    .buttonStyle(.borderless).help("Use for the knob")
            } else if !preset.knob.label.isEmpty {
                LibraryLabelChip(label: preset.knob.label)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Color.accentColor.opacity(0.10) : .clear).padding(.horizontal, 4))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { onApply?(preset) }
        .draggable(PresetDrag.payload(preset)) { LibraryKnobPreview(label: preset.knob.label) }
        .help("\(preset.title) — \(preset.subtitle)")
    }
}

struct LibraryTemplateRow: View {
    let template: ProfileTemplate
    let onApply: ((ProfileTemplate) -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            LibraryIcon(symbol: template.symbol, color: .accentColor, size: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(template.title).font(.system(size: 12.5, weight: .semibold))
                Text(template.summary).font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                LibraryMiniGrid(keys: template.keys)
            }
            Spacer(minLength: 4)
            if let onApply {
                Button("Use") { onApply(template) }.controlSize(.small)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
    }
}

/// A 3×2 thumbnail of a template's key labels.
struct LibraryMiniGrid: View {
    let keys: [Key]
    var body: some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            ForEach(0..<2, id: \.self) { r in
                GridRow {
                    ForEach(0..<3, id: \.self) { c in
                        let i = r * 3 + c
                        Text(i < keys.count && !keys[i].label.isEmpty ? keys[i].label : "·")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 44, height: 18)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.16)))
                    }
                }
            }
        }
    }
}

/// The key's OLED label, as a small dark chip.
struct LibraryLabelChip: View {
    let label: String
    var body: some View {
        Text(label)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.18)))
    }
}

/// Drag preview: a mini keycap with the label it will get.
struct LibraryKeycapPreview: View {
    let label: String
    let symbol: String
    let color: Color
    var appID: String? = nil

    var body: some View {
        VStack(spacing: 3) {
            LibraryIcon(symbol: symbol, color: color, appID: appID, size: 18)
            Text(label.isEmpty ? "—" : label)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
        }
        .frame(width: 66, height: 52)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color(white: 0.12)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.25)))
        .shadow(radius: 4, y: 2)
    }
}

struct LibraryKnobPreview: View {
    let label: String
    var body: some View {
        ZStack {
            Circle().fill(Color(white: 0.15)).frame(width: 52, height: 52)
            Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 2).frame(width: 52, height: 52)
            Text(label.isEmpty ? "—" : label).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundStyle(.white)
        }
        .shadow(radius: 4, y: 2)
    }
}
