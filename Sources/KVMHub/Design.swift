import SwiftUI

/// Shared look for the menu bar panel and the main window.
///
/// Everything is clear Liquid Glass: cards, tiles and slider tracks use `Glass.clear` so the desktop
/// shows through, and controls use the `.glass` button styles. Groups sit in a `GlassEffectContainer`
/// so neighbouring glass shapes render and blend as one layer.
enum Design {
    static let cardRadius: CGFloat = 20
    static let innerRadius: CGFloat = 12
    static let cardPadding: CGFloat = 14
    static let spacing: CGFloat = 12
    static let sliderHeight: CGFloat = 22
}

// MARK: - Brand

/// The SetupBar "Ø" mark (ring + slash poking out), drawn as a shape so it stays crisp at any size
/// and takes the current foreground style. Matches the app and menu bar icons.
struct BrandMark: View {
    var size: CGFloat = 16
    var lineWidth: CGFloat? = nil

    var body: some View {
        let line = lineWidth ?? max(1.2, size * 0.11)
        let radius = size * 0.3
        let d = radius * 1.45 / sqrt(2)
        ZStack {
            Circle()
                .stroke(lineWidth: line)
                .frame(width: radius * 2, height: radius * 2)
            Path { p in
                p.move(to: CGPoint(x: size / 2 - d, y: size / 2 + d))
                p.addLine(to: CGPoint(x: size / 2 + d, y: size / 2 - d))
            }
            .stroke(style: StrokeStyle(lineWidth: line, lineCap: .round))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("SetupBar")
    }
}

/// "SetupBar by MidZero" signature.
struct BrandSignature: View {
    var markSize: CGFloat = 16

    var body: some View {
        HStack(spacing: 8) {
            BrandMark(size: markSize)
            VStack(alignment: .leading, spacing: 0) {
                Text("SetupBar").font(.system(size: 13, weight: .semibold))
                Text("by MidZero").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Accent setting

/// User-selectable accent (Ayarlar → Görünüm). `.system` follows System Settings.
enum AccentChoice: String, CaseIterable, Identifiable {
    case system, blue, purple, pink, red, orange, yellow, green, graphite
    var id: String { rawValue }

    static let key = "ui.accent"
    static var current: AccentChoice { AccentChoice(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system }

    var title: String {
        switch self {
        case .system: String(localized: "Sistem")
        case .blue: String(localized: "Mavi")
        case .purple: String(localized: "Mor")
        case .pink: String(localized: "Pembe")
        case .red: String(localized: "Kırmızı")
        case .orange: String(localized: "Turuncu")
        case .yellow: String(localized: "Sarı")
        case .green: String(localized: "Yeşil")
        case .graphite: String(localized: "Grafit")
        }
    }

    var nsColor: NSColor {
        switch self {
        case .system: .controlAccentColor
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .pink: .systemPink
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .graphite: .systemGray
        }
    }

    var color: Color { Color(nsColor: nsColor) }
}

private struct KVMAccentKey: EnvironmentKey {
    static let defaultValue: Color = .accentColor
}

extension EnvironmentValues {
    /// The app's accent: the user's choice, or the system accent. Set once at each root.
    var kvmAccent: Color {
        get { self[KVMAccentKey.self] }
        set { self[KVMAccentKey.self] = newValue }
    }
}

/// Applied at each root (panel, window): tints system controls and hands the accent down through
/// the environment, so a change re-renders only what uses it — no tree rebuild mid-click.
struct KVMAccentRoot: ViewModifier {
    @AppStorage(AccentChoice.key) private var accentRaw = AccentChoice.system.rawValue

    func body(content: Content) -> some View {
        let color = (AccentChoice(rawValue: accentRaw) ?? .system).color
        content
            .tint(color)
            .environment(\.kvmAccent, color)
    }
}

extension View {
    func kvmAccentRoot() -> some View { modifier(KVMAccentRoot()) }
}

// MARK: - Glass setting

/// User-selectable surface material (Ayarlar → Görünüm).
enum GlassStyle: String, CaseIterable, Identifiable {
    case clear, regular, solid
    var id: String { rawValue }
    var title: String {
        switch self {
        case .clear: String(localized: "Şeffaf")
        case .regular: String(localized: "Buzlu")
        case .solid: String(localized: "Opak")
        }
    }

    static let key = "ui.glassStyle"
    static let tintKey = "ui.glassAccentTint"
    static var current: GlassStyle { GlassStyle(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .clear }
}

/// Applies the chosen material to a surface: Liquid Glass (clear or regular) or a quiet solid fill.
struct KVMGlass<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color?
    var interactive: Bool

    @AppStorage(GlassStyle.key) private var styleRaw = GlassStyle.clear.rawValue
    @AppStorage(GlassStyle.tintKey) private var accentTint = false
    @Environment(\.kvmAccent) private var accent

    private var effectiveTint: Color? { tint ?? (accentTint ? accent.opacity(0.14) : nil) }

    func body(content: Content) -> some View {
        switch GlassStyle(rawValue: styleRaw) ?? .clear {
        case .solid:
            content
                .background(shape.fill(Color.primary.opacity(0.06)))
                .background(shape.fill(effectiveTint ?? .clear))
                .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        case .clear:
            content.glassEffect(glass(.clear), in: shape)
        case .regular:
            content.glassEffect(glass(.regular), in: shape)
        }
    }

    private func glass(_ base: Glass) -> Glass {
        var g = base
        if let effectiveTint { g = g.tint(effectiveTint) }
        if interactive { g = g.interactive() }
        return g
    }
}

extension View {
    func kvmGlass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(KVMGlass(shape: shape, tint: tint, interactive: interactive))
    }
}

// MARK: - Card grid

/// Responsive grid whose cards in a row share one height; a short last row can stretch to full width.
/// A real `Layout`, so columns come straight from the proposed width — no measuring, no overflow.
struct CardGrid<Content: View>: View {
    var minColumnWidth: CGFloat = 300
    var spacing: CGFloat = Design.spacing
    /// When false, a short last row keeps normal-width cells (used for charts).
    var stretchLastRow = true
    @ViewBuilder var content: Content

    var body: some View {
        EqualHeightGridLayout(minColumnWidth: minColumnWidth, spacing: spacing, stretchLastRow: stretchLastRow) {
            content
        }
    }
}

/// Masonry layout for cards of very different heights (the overview): each card keeps its natural
/// height and goes into the currently shortest column, so nothing is stretched or left empty.
struct MasonryGrid<Content: View>: View {
    var minColumnWidth: CGFloat = 300
    var spacing: CGFloat = Design.spacing
    @ViewBuilder var content: Content

    var body: some View {
        MasonryLayout(minColumnWidth: minColumnWidth, spacing: spacing) { content }
    }
}

private func columnCount(width: CGFloat, minColumnWidth: CGFloat, spacing: CGFloat, items: Int) -> Int {
    max(1, min(items, Int((width + spacing) / (minColumnWidth + spacing))))
}

/// A measured cell. `natural` means the view is shown at the height it measured, so it is placed with
/// the same proposal (height nil) and SwiftUI reuses that measurement instead of laying it out again.
struct LayoutCell {
    var rect: CGRect
    var natural = true
}

/// Measured frames for the last few widths. SwiftUI asks a layout for several widths in one pass
/// (actual, ideal, minimum); keeping only one made each ask re-measure every card.
struct LayoutFrameCache {
    private var entries: [(width: CGFloat, frames: [LayoutCell])] = []

    mutating func frames(width: CGFloat, count: Int, compute: () -> [LayoutCell]) -> [LayoutCell] {
        if let hit = entries.first(where: { $0.width == width && $0.frames.count == count }) { return hit.frames }
        let frames = compute()
        entries.append((width, frames))
        if entries.count > 3 { entries.removeFirst() }
        return frames
    }
}

struct EqualHeightGridLayout: Layout {
    func makeCache(subviews: Subviews) -> LayoutFrameCache { LayoutFrameCache() }

    /// Frames are measured once per width and reused by both layout passes.
    private func frames(width: CGFloat, subviews: Subviews, cache: inout LayoutFrameCache) -> [LayoutCell] {
        cache.frames(width: width, count: subviews.count) { cells(width: width, subviews: subviews) }
    }

    var minColumnWidth: CGFloat
    var spacing: CGFloat
    var stretchLastRow: Bool

    private func cells(width: CGFloat, subviews: Subviews) -> [LayoutCell] {
        guard !subviews.isEmpty else { return [] }
        let cols = columnCount(width: width, minColumnWidth: minColumnWidth, spacing: spacing, items: subviews.count)
        let colWidth = (width - spacing * CGFloat(cols - 1)) / CGFloat(cols)
        var frames: [LayoutCell] = []
        var y: CGFloat = 0
        var start = 0
        while start < subviews.count {
            let end = min(start + cols, subviews.count)
            let count = end - start
            // A short last row shares the full width when stretching.
            let cellWidth = (stretchLastRow && count < cols)
                ? (width - spacing * CGFloat(count - 1)) / CGFloat(count) : colWidth
            let heights = (start..<end).map {
                subviews[$0].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height
            }
            let rowHeight = heights.max() ?? 0
            for k in 0..<count {
                frames.append(LayoutCell(rect: CGRect(x: CGFloat(k) * (cellWidth + spacing), y: y,
                                                      width: cellWidth, height: rowHeight),
                                         natural: heights[k] >= rowHeight))
            }
            y += rowHeight + spacing
            start = end
        }
        return frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout LayoutFrameCache) -> CGSize {
        // Minimum-size probes (width 0) would measure every card one character wide: answer directly.
        if let w = proposal.width, w < minColumnWidth / 2 { return CGSize(width: w, height: 0) }
        let width = proposal.width.map { $0.isFinite ? $0 : minColumnWidth * 2 } ?? minColumnWidth * 2
        return CGSize(width: width, height: frames(width: width, subviews: subviews, cache: &cache).map(\.rect.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout LayoutFrameCache) {
        if bounds.width < minColumnWidth / 2 {
            for sub in subviews { sub.place(at: bounds.origin, proposal: .zero) }
            return
        }
        for (i, cell) in frames(width: bounds.width, subviews: subviews, cache: &cache).enumerated() {
            let f = cell.rect
            subviews[i].place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY),
                              proposal: ProposedViewSize(width: f.width, height: cell.natural ? nil : f.height))
        }
    }
}

struct MasonryLayout: Layout {
    func makeCache(subviews: Subviews) -> LayoutFrameCache { LayoutFrameCache() }

    /// Frames are measured once per width and reused by both layout passes.
    private func frames(width: CGFloat, subviews: Subviews, cache: inout LayoutFrameCache) -> [LayoutCell] {
        cache.frames(width: width, count: subviews.count) { cells(width: width, subviews: subviews) }
    }

    var minColumnWidth: CGFloat
    var spacing: CGFloat

    private func cells(width: CGFloat, subviews: Subviews) -> [LayoutCell] {
        guard !subviews.isEmpty else { return [] }
        let cols = columnCount(width: width, minColumnWidth: minColumnWidth, spacing: spacing, items: subviews.count)
        let colWidth = (width - spacing * CGFloat(cols - 1)) / CGFloat(cols)
        var heights = Array(repeating: CGFloat(0), count: cols)
        var lastInColumn = Array(repeating: -1, count: cols)
        var cells: [LayoutCell] = subviews.indices.map { i in
            let c = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            let h = subviews[i].sizeThatFits(ProposedViewSize(width: colWidth, height: nil)).height
            let frame = CGRect(x: CGFloat(c) * (colWidth + spacing), y: heights[c], width: colWidth, height: h)
            heights[c] += h + spacing
            lastInColumn[c] = i
            return LayoutCell(rect: frame)
        }
        // Symmetry: the last card of each column grows to the tallest column, so the section ends on
        // one straight line instead of a ragged edge.
        let bottom = cells.map(\.rect.maxY).max() ?? 0
        for i in lastInColumn where i >= 0 && cells[i].rect.maxY < bottom - 0.5 {
            cells[i].rect.size.height = bottom - cells[i].rect.minY
            cells[i].natural = false
        }
        return cells
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout LayoutFrameCache) -> CGSize {
        // Minimum-size probes (width 0) would measure every card one character wide: answer directly.
        if let w = proposal.width, w < minColumnWidth / 2 { return CGSize(width: w, height: 0) }
        let width = proposal.width.map { $0.isFinite ? $0 : minColumnWidth * 2 } ?? minColumnWidth * 2
        return CGSize(width: width, height: frames(width: width, subviews: subviews, cache: &cache).map(\.rect.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout LayoutFrameCache) {
        if bounds.width < minColumnWidth / 2 {
            for sub in subviews { sub.place(at: bounds.origin, proposal: .zero) }
            return
        }
        for (i, cell) in frames(width: bounds.width, subviews: subviews, cache: &cache).enumerated() {
            let f = cell.rect
            // Natural cells get the measuring proposal, so SwiftUI reuses that measurement instead of
            // laying the card (and every grid nested in it) out again.
            subviews[i].place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY),
                              proposal: ProposedViewSize(width: f.width, height: cell.natural ? nil : f.height))
        }
    }
}

// MARK: - Card

struct Card<Content: View>: View {
    var padding: CGFloat = Design.cardPadding
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(padding)
            // Fill the grid cell so cards in a row line up.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .kvmGlass(RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous))
    }
}

struct CardHeader<Trailing: View>: View {
    let title: String
    let symbol: String
    var tint: Color = .secondary
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18)
            Text(title).font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension CardHeader where Trailing == EmptyView {
    init(title: String, symbol: String, tint: Color = .secondary) {
        self.init(title: title, symbol: symbol, tint: tint) { EmptyView() }
    }
}

// MARK: - Sliders

/// Labelled slider: caption and value above, icon to the left.
struct ValueSlider: View {
    let title: String
    let symbol: String
    var valueText: String? = nil
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...100
    var onSymbolTap: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Text(valueText ?? String(localized: "%\(Int(value.rounded()))"))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            HStack(spacing: 10) {
                Group {
                    if let onSymbolTap {
                        Button(action: onSymbolTap) { Image(systemName: symbol) }
                            .buttonStyle(.plain)
                    } else {
                        Image(systemName: symbol)
                    }
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .contentTransition(.symbolEffect(.replace))
                // Fixed height: the macOS 26 slider grows into a glass lens while dragged, which
                // would otherwise ripple through the equal-height card rows.
                Slider(value: $value, in: range).frame(height: Design.sliderHeight)
            }
        }
    }
}

// MARK: - Rows

struct StatRow: View {
    let label: String
    let value: String
    var secondary: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).monospacedDigit()
            if let secondary {
                Text(secondary).monospacedDigit().foregroundStyle(.secondary)
                    .frame(minWidth: 52, alignment: .trailing)
            }
        }
        .font(.callout)
    }
}

struct SwitchRow: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 20)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

/// Lightweight 0–100 slider drawn with shapes. Used in long lists (per-app volume), where a system
/// slider per row made the list slow to appear.
struct MiniSlider: View {
    let value: Double
    let onChange: (Double) -> Void
    @Environment(\.kvmAccent) private var accent
    private let knob: CGFloat = 16

    var body: some View {
        GeometryReader { geo in
            let travel = max(1, geo.size.width - knob)
            let x = travel * CGFloat(min(max(value, 0), 100) / 100)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.14)).frame(height: 4)
                Capsule().fill(accent).frame(width: x + knob / 2, height: 4)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .frame(width: knob, height: knob)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                onChange(min(max(Double((g.location.x - knob / 2) / travel) * 100, 0), 100))
            })
        }
        .frame(height: Design.sliderHeight)
        .accessibilityElement()
        .accessibilityValue("\(Int(value.rounded()))")
        .accessibilityAdjustableAction { dir in onChange(min(max(value + (dir == .increment ? 5 : -5), 0), 100)) }
    }
}

/// Segmented choice with fixed metrics. The system segmented control re-measures its labels after
/// some re-renders (e.g. after the window is reopened) and grows wider, pushing its card out of the
/// grid cell; it also replays its selection animation on every update. This one always fills the
/// width it is given and never animates on its own.
struct SegmentedChoice<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    let selection: Value
    /// 300 keeps it compact next to a label; pass .infinity when it stands alone in a card.
    var maxWidth: CGFloat = 300
    let select: (Value) -> Void
    @Environment(\.kvmAccent) private var accent
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let option = options[i]
                let on = option.value == selection
                Button {
                    if !on { select(option.value) }
                } label: {
                    Text(option.title)
                        .font(.callout.weight(.medium).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .background(Capsule().fill(on ? accent : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
        .opacity(isEnabled ? 1 : 0.5)
        .frame(maxWidth: maxWidth)
    }
}

/// A selectable row (output device, input device, …).
struct SelectableRow: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.kvmAccent) private var accent

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : Color.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(selected ? accent : Color.primary.opacity(0.08)))
                Text(title).lineLimit(1)
                Spacer()
                if selected {
                    Image(systemName: "checkmark").font(.callout.weight(.bold)).foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: Design.innerRadius, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.06 : 0))
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Control Center-style pieces

/// Large capsule slider in the style of Control Center: the fill *is* the value, the icon sits inside.
struct ControlSlider: View {
    let symbol: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...100
    var onSymbolTap: (() -> Void)? = nil
    var height: CGFloat = 34

    @State private var dragStart: Double?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.kvmAccent) private var accent

    private var light: Bool { colorScheme == .light }
    private var fraction: Double { (value - range.lowerBound) / (range.upperBound - range.lowerBound) }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.clear).kvmGlass(Capsule())
                // White on the dark panel, as Control Center does. On the light one white would vanish
                // (a full slider most of all), so the fill takes the accent over a grey track.
                if light { Capsule().fill(Color.black.opacity(0.1)) }
                Capsule()
                    .fill(light ? accent : Color.white)
                    .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                    .frame(width: max(height, w * fraction))
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    // The fill is never narrower than the icon, so the icon always sits on it.
                    .foregroundStyle(light ? Color.white : Color.black.opacity(0.7))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: height, height: height)
                    .contentShape(Rectangle())
                    .onTapGesture { onSymbolTap?() }
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        // Tapping the icon area shouldn't jump the value.
                        if dragStart == nil {
                            if g.startLocation.x < height, onSymbolTap != nil { return }
                            dragStart = value
                        }
                        let span = range.upperBound - range.lowerBound
                        let v = range.lowerBound + Double(g.location.x / w) * span
                        value = min(max(v, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in dragStart = nil }
            )
        }
        .frame(height: height)
        .animation(.smooth(duration: 0.15), value: value)
        .accessibilityElement()
        .accessibilityValue("\(Int(value.rounded()))")
        .accessibilityAdjustableAction { dir in
            value = min(max(value + (dir == .increment ? 5 : -5), range.lowerBound), range.upperBound)
        }
    }
}

/// Control Center-style tile look: round icon (tinted when active), title, subtitle. Not a button,
/// so it can also serve as a `Menu` label.
struct TileLabel: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    var active = false
    var tint: Color? = nil
    @Environment(\.kvmAccent) private var accent

    var body: some View {
        let tint = self.tint ?? accent
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(active ? tint : Color.primary.opacity(0.1)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.68)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kvmGlass(RoundedRectangle(cornerRadius: 16, style: .continuous),
                  tint: active ? tint.opacity(0.25) : nil, interactive: true)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Tappable Control Center-style tile.
struct ControlTile: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    var active = false
    var tint: Color? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            TileLabel(symbol: symbol, title: title, subtitle: subtitle, active: active, tint: tint)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Battery

/// Ring gauge for the charge level with a tick at the charge limit.
struct BatteryRing: View {
    let percent: Int
    let limit: Int
    var tint: Color = .green
    var size: CGFloat = 30
    var lineWidth: CGFloat = 3.5

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(percent) / 100)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if limit < 100 {
                Capsule()
                    .fill(Color.primary.opacity(0.7))
                    .frame(width: 1.5, height: lineWidth + 3)
                    .offset(y: -size / 2)
                    .rotationEffect(.degrees(Double(limit) / 100 * 360))
            }
        }
        .frame(width: size, height: size)
        .animation(.smooth, value: percent)
    }
}

/// Slim level track with a marker at the charge limit.
struct BatteryBar: View {
    let percent: Int
    let limit: Int
    var tint: Color = .green
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(tint).frame(width: max(height, w * CGFloat(percent) / 100))
                if limit < 100 {
                    Capsule()
                        .fill(Color.primary)
                        .frame(width: 2, height: height + 8)
                        .offset(x: w * CGFloat(limit) / 100 - 1)
                }
            }
        }
        .frame(height: height + 8)
        .animation(.smooth, value: percent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pil yüzde \(percent), şarj sınırı yüzde \(limit)")
    }
}

/// Where the Mac's power comes from right now: one bar split between adapter and battery,
/// plus what goes into the battery when it charges.
struct PowerSplitBar: View {
    let adapter: Double
    let battery: Double   // + into battery, - out of battery
    let system: Double
    @Environment(\.kvmAccent) private var accent

    private var fromBattery: Double { max(-battery, 0) }
    private var fromAdapter: Double { max(system - fromBattery, 0) }
    private var total: Double { max(fromAdapter + fromBattery, 0.01) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Mac").font(.callout).foregroundStyle(.secondary)
                Text(String(format: "%.1f W", locale: .ui, system)).font(.callout.weight(.semibold).monospacedDigit())
                Spacer()
                if battery > 0.05 {
                    Label(String(format: String(localized: "Pile %.1f W"), locale: .ui, battery), systemImage: "arrow.down.to.line")
                        .font(.callout.monospacedDigit()).foregroundStyle(.green)
                }
            }
            GeometryReader { geo in
                HStack(spacing: 2) {
                    if fromAdapter > 0.05 {
                        Capsule().fill(accent).frame(width: geo.size.width * fromAdapter / total)
                    }
                    if fromBattery > 0.05 {
                        Capsule().fill(Color.orange)
                    }
                }
            }
            .frame(height: 8)
            HStack(spacing: 12) {
                legend(color: accent, text: String(format: String(localized: "Adaptör %.1f W"), locale: .ui, fromAdapter))
                legend(color: .orange, text: String(format: String(localized: "Pil %.1f W"), locale: .ui, fromBattery))
            }
        }
        .animation(.smooth, value: system)
    }

    private func legend(color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Small pieces

struct StatusChip: View {
    let text: String
    let symbol: String
    var tint: Color = .secondary

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.callout.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .kvmGlass(Capsule(), tint: tint.opacity(0.15))
    }
}

extension View {
    /// Glass pill button look used across the panel.
    func pillButton(prominent: Bool = false) -> some View {
        Group {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass).tint(.primary) }
        }
        .controlSize(.regular)
    }
}
