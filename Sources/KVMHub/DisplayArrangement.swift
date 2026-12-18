import AppKit
import ImageIO
import SwiftUI

/// Desktop arrangement for the main window: displays drawn to scale, dragged into place like in
/// System Settings (they snap flush against a neighbour), plus the selected display's settings.
struct DisplayArrangementCard: View {
    @ObservedObject var display: DisplayManager
    @State private var selection: CGDirectDisplayID?
    @State private var dragging: CGDirectDisplayID?
    @State private var drag: CGSize = .zero
    /// Where a dropped display was let go, shown until the new arrangement arrives.
    @State private var landed: [CGDirectDisplayID: CGPoint] = [:]

    var body: some View {
        let screens = display.screenFrames()
        let current = screens.first { $0.id == selection }
            ?? screens.first { $0.id == display.selectedID } ?? screens.first
        Card {
            CardHeader(title: String(localized: "Ekran düzeni"), symbol: "rectangle.3.group") {
                if display.canMirror {
                    HStack(spacing: 8) {
                        Text("Ekran modu").font(.callout).foregroundStyle(.secondary)
                        MirrorMenu(display: display).controlSize(.small)
                    }
                }
            }
            canvas(screens, selected: current?.id)
                .frame(height: 230)
            Text(hint(screens.count))
                .font(.callout).foregroundStyle(.secondary)
            if let current {
                Divider().opacity(0.5)
                ScreenSettings(display: display, screen: current)
            }
        }
        .onChange(of: screens) { landed.removeAll() }
    }

    private func hint(_ count: Int) -> String {
        if display.isMirroring {
            return String(localized: "Ekranlar yansıtılıyor. Görüntü, seçtiğiniz ekranın çözünürlüğüne göre en iyi hale getirilir; diğer ekran onu ölçekleyerek gösterir. Her ekranda ayrı masaüstü için Ekran modu menüsünden Genişlet'i seçin.")
        }
        if count > 1 { return String(localized: "Ekranları sürükleyip bırakarak masaüstündeki yerlerini ayarlayın. Menü çubuğu olan ekran ana ekrandır.") }
        return String(localized: "Tek ekran bağlı.")
    }

    private func select(_ s: DisplayManager.ScreenFrame) {
        selection = s.id
        // The cards below follow the selected external monitor.
        if !s.isBuiltin { display.selectedID = s.id }
    }

    private func canvas(_ screens: [DisplayManager.ScreenFrame], selected: CGDirectDisplayID?) -> some View {
        GeometryReader { geo in
            let union = screens.reduce(CGRect.null) { $0.union($1.frame) }
            let pad: CGFloat = 20
            let scale = union.isNull ? 1 : min((geo.size.width - pad * 2) / union.width,
                                               (geo.size.height - pad * 2) / union.height)
            let ox = (geo.size.width - union.width * scale) / 2
            let oy = (geo.size.height - union.height * scale) / 2
            ZStack(alignment: .topLeading) {
                ForEach(screens) { s in
                    let origin = landed[s.id] ?? s.frame.origin
                    let moving = dragging == s.id
                    ScreenTile(screen: s, selected: s.id == selected, lifted: moving)
                        .frame(width: s.frame.width * scale, height: s.frame.height * scale)
                        .offset(x: ox + (origin.x - union.minX) * scale + (moving ? drag.width : 0),
                                y: oy + (origin.y - union.minY) * scale + (moving ? drag.height : 0))
                        .zIndex(moving ? 1 : 0)
                        .onTapGesture { select(s) }
                        .gesture(
                            DragGesture(minimumDistance: 4)
                                .onChanged { g in
                                    dragging = s.id
                                    drag = g.translation
                                }
                                .onEnded { g in
                                    let dropped = CGPoint(x: s.frame.minX + g.translation.width / scale,
                                                          y: s.frame.minY + g.translation.height / scale)
                                    landed[s.id] = dropped
                                    dragging = nil
                                    drag = .zero
                                    select(s)
                                    display.moveDisplay(s.id, to: dropped)
                                    // If nothing changed (dropped back in place) no update arrives.
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { landed[s.id] = nil }
                                },
                            including: screens.count > 1 ? .all : .subviews
                        )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(RoundedRectangle(cornerRadius: Design.innerRadius, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// One display in the arrangement, drawn like System Settings does: its own wallpaper, a menu bar
/// on the main display, and a small glass label.
private struct ScreenTile: View {
    let screen: DisplayManager.ScreenFrame
    let selected: Bool
    var lifted = false
    @Environment(\.kvmAccent) private var accent
    @State private var image: NSImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                wallpaper
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                if screen.isMain {
                    menuBar(width: geo.size.width, height: max(5, geo.size.height * 0.045))
                }
                label
                    .padding(6)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .bottomLeading)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(selected ? accent : Color.white.opacity(0.18), lineWidth: selected ? 3 : 1))
        .shadow(color: selected ? accent.opacity(0.45) : .black.opacity(0.3), radius: lifted ? 14 : (selected ? 8 : 4), y: lifted ? 6 : 2)
        .scaleEffect(lifted ? 1.03 : 1)
        .animation(.smooth(duration: 0.18), value: lifted)
        .animation(.smooth(duration: 0.18), value: selected)
        // A hairline gap so neighbouring displays read as two screens, not one block.
        .padding(1.5)
        .contentShape(shape)
        .task(id: screen.id) {
            guard let url = Wallpaper.url(for: screen.id) else { image = nil; return }
            image = Wallpaper.cached(url)
            if image == nil {
                image = await Task.detached(priority: .utility) { Wallpaper.load(url) }.value
            }
        }
    }

    @ViewBuilder
    private var wallpaper: some View {
        if let image {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
            // Wallpaper-like stand-in built from the accent color.
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.6, 0.45], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ], colors: [
                accent, .indigo, accent.opacity(0.75),
                .purple.opacity(0.85), accent.opacity(0.9), .blue,
                .indigo.opacity(0.9), accent.opacity(0.7), .purple.opacity(0.7),
            ])
        }
    }

    private func menuBar(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(.ultraThinMaterial)
            HStack(spacing: height * 0.7) {
                Capsule().fill(Color.primary.opacity(0.7)).frame(width: height * 0.7, height: height * 0.45)
                ForEach(0..<3, id: \.self) { _ in
                    Capsule().fill(Color.primary.opacity(0.45)).frame(width: height * 1.6, height: height * 0.3)
                }
            }
            .padding(.leading, height)
        }
        .frame(width: width, height: height)
    }

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: screen.isBuiltin ? "laptopcomputer" : "display")
                .font(.system(size: 12, weight: .semibold))
            VStack(alignment: .leading, spacing: 0) {
                Text(screen.name).font(.callout.weight(.semibold)).lineLimit(1)
                Text(verbatim: "\(Int(screen.frame.width)) × \(Int(screen.frame.height))")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Small, cached copies of each display's desktop picture.
enum Wallpaper {
    private static var cache: [String: NSImage] = [:]
    private static let lock = NSLock()

    /// Desktop picture file for a display, unless it lives in a privacy-protected place: reading
    /// from Desktop, Documents, Downloads, iCloud Drive or other volumes makes macOS ask the user
    /// for access (and blocks the reading thread until they answer). Those fall back to a gradient.
    static func url(for displayID: CGDirectDisplayID) -> URL? {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }), let url = NSWorkspace.shared.desktopImageURL(for: screen), url.isFileURL else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let protected = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"]
            .map { home + "/" + $0 + "/" } + ["/Volumes/"]
        let path = url.standardizedFileURL.path
        return protected.contains(where: { path.hasPrefix($0) }) ? nil : url
    }

    static func cached(_ url: URL) -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        return cache[url.path]
    }

    /// Decodes a small thumbnail (desktop pictures are large HEICs). Call off the main thread.
    static func load(_ url: URL) -> NSImage? {
        if let hit = cached(url) { return hit }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 640,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary)
        else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        lock.lock(); cache[url.path] = image; lock.unlock()
        return image
    }
}

/// Settings of the display picked in the arrangement.
private struct ScreenSettings: View {
    @ObservedObject var display: DisplayManager
    let screen: DisplayManager.ScreenFrame

    var body: some View {
        let modes = display.modeOptions(for: screen.id)
        HStack(spacing: 8) {
            Image(systemName: screen.isBuiltin ? "laptopcomputer" : "display").foregroundStyle(.secondary)
            Text(screen.name).font(.headline).lineLimit(1)
            if screen.isMain {
                StatusChip(text: String(localized: "Ana ekran"), symbol: "menubar.rectangle", tint: .blue)
            }
            Spacer(minLength: 8)
        }
        MainDisplayPicker(display: display)
        if screen.isBuiltin && display.selected?.id != screen.id {
            // External monitors have the resolution, brightness and input cards below; the MacBook
            // panel's resolution lives here (its brightness is in the brightness card). With no
            // external monitor the cards below already show the MacBook panel.
            HStack {
                Text("Çözünürlük")
                Spacer(minLength: 8)
                Picker("Çözünürlük", selection: Binding(get: { modes.current ?? "" },
                                                        set: { display.applyMode($0, to: screen.id) })) {
                    ForEach(modes.options) { Text($0.label).tag($0.id) }
                }
                .labelsHidden()
                .tint(.primary)
                .fixedSize()
            }
        } else if !screen.isBuiltin {
            Text("Bu monitörün parlaklık, ses ve giriş ayarları aşağıdaki kartlarda.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
