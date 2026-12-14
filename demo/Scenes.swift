// Compile against the same debug module as the UI tests. Never start AeroGridMain.
import AppKit
import SwiftUI
import GridCore
@testable import AeroGrid

@main @MainActor
enum Scenes {
    static let apps = ["Messages", "Mail", "Safari", "Calendar", "Music", "Terminal", "Numbers", "Notes"]
    static let titles = ["Field trip", "Route updates", "Atlas • West Coast", "April", "Afterglow", "Build", "Forecast", "Atlas • Packing list"]

    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        let config = Configuration(backendPath: "/usr/bin/false")
        let wide = Display(id: "screen", monitor: 1, name: "Studio", builtin: false, width: 2560, height: 1440)
        let mac = Display(id: "laptop", monitor: 2, name: "MacBook", builtin: true, width: 1512, height: 982)
        let cells = config.grids[1].cells
        let notes = config.grids[0].cells[4].workspace
        var desktop = Desktop(displays: [wide, mac], visible: [1: cells[2].workspace, 2: notes], focusedMonitor: 1)
        desktop.nativeVisible = [:]
        desktop.windows = apps.enumerated().map { i, name in
            let workspace = i == 7 ? notes : cells[min(i, 5)].workspace
            let window = WindowInfo(id: UInt32(i + 1), pid: -1, workspace: workspace, title: titles[i],
                                    appName: name, bundleID: "example.demo." + name)
            let icon = NSImage(contentsOfFile: "demo/assets/icons/\(name).png")!
            ApplicationIcon.cache.setObject(icon, forKey: "\(window.bundleID):-1" as NSString)
            return window
        }
        var map = SpaceMap(configuration: config)
        try map.migrateSpatial(configuration: config, desktop: desktop)
        let frames = [SpaceRect(row: 0, column: 0), SpaceRect(row: 1, column: 0),
                      SpaceRect(row: 0, column: 1, height: 2), SpaceRect(row: 0, column: 2),
                      SpaceRect(row: 1, column: 2), SpaceRect(row: 2, column: 1, width: 2)]
        for (index, frame) in frames.enumerated() {
            let pos = map.spaces.firstIndex { $0.id == cells[index].id }!
            map.spaces[pos].rect = frame
            map.spaces[pos].userCreated = true
        }
        let model = try AppModel(preview: desktop, previewConfiguration: config, previewMap: map)
        defer { try? FileManager.default.removeItem(at: model.directory) }
        var empty = Space(name: "Vacío", row: 2, column: 0, workspace: "blank", preferredRole: "external")
        empty.userCreated = true
        model.state.dynamicMap?.spaces.append(empty)
        model.showSettings = {}
        model.inputReady = true
        model.message = "2 pantallas conectadas"
        let suite = "AeroGrid.Demo." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        model.previewPreferences = PreviewPreferences(defaults: UserDefaults(suiteName: suite), access: { true })
        let images = apps.map(artwork)
        model.previewSource = { { key, _ in images[Int(key.id) - 1] } }
        model.previewPreferences.setEnabled(true)

        let size = MapPresentation.panelSize(displays: [wide], model: model, editable: true)
        try save(OverviewView(model: model), size, "map")
        model.desktop?.windows?[4].workspace = empty.workspace
        try save(OverviewView(model: model), size, "moved")
        model.beginSearch()
        for q in ["", "A", "At", "Atl", "Atla", "Atlas"] {
            model.organizerSearch = OrganizerSearch(query: q)
            try save(OverviewView(model: model), MapPresentation.searchWithPreview, "search" + q)
        }
        var search = OrganizerSearch(query: "Atlas")
        search.step(1, in: search.results(in: model))
        try save(OverviewView(model: model), MapPresentation.searchWithPreview, "selected") {
            model.organizerSearch = search
        }
        precondition(model.organizerSearch?.selected?.window?.id == 8)
        model.organizerSearch = nil
        for (i, fingers) in [0, 3, 4].enumerated() {
            if fingers != 0 {
                model.testGestures(using: config)
                model.handleContact(.step(RecognizedSwipe(direction: .right, fingers: fingers, modifiers: 0, displayID: wide.id)))
            }
            try save(SettingsView(model: model, page: .gestures), CGSize(width: 900, height: 640), "gestures\(i)")
        }
    }

    // Draw only the detached view's contents, never screen pixels or the window list.
    static func save<V: View>(_ content: V, _ size: CGSize, _ name: String, afterFocus: (() -> Void)? = nil) throws {
        let view = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        if let afterFocus {
            afterFocus()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width)*2, pixelsHigh: Int(size.height)*2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "demo/build/\(name).png"))
    }

    // Invented window contents. No live applications or document files are consulted.
    static func artwork(_ name: String) -> CGImage {
        let tall = name == "Safari"
        let size = CGSize(width: 600, height: tall ? 720 : 280)
        let image = NSImage(size: size, flipped: true) { _ in
            func color(_ rgb: Int) -> NSColor {
                NSColor(srgbRed: CGFloat(rgb >> 16)/255, green: CGFloat((rgb >> 8)&255)/255,
                        blue: CGFloat(rgb&255)/255, alpha: 1)
            }
            func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ rgb: Int, _ r: CGFloat = 0) {
                color(rgb).set()
                NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill()
            }
            func text(_ str: String, _ x: Int, _ y: Int, _ pt: CGFloat, _ rgb: Int) {
                let font = NSFont.systemFont(ofSize: pt, weight: .semibold)
                (str as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color(rgb)])
            }
            box(0, 0, 600, 720, 0xf7f6fa)
            switch name {
            case "Safari":
                NSGradient(starting: NSColor(red: 0.27, green: 0.38, blue: 0.76, alpha: 1),
                           ending: NSColor(red: 1, green: 0.7, blue: 0.51, alpha: 1))!.draw(in: CGRect(origin: .zero, size: size), angle: 90)
                box(377, 280, 128, 128, 0xffdf9a, 64)
                for (i, ridge) in [0x9963a1, 0x694f91, 0x334170, 0x142845].enumerated() {
                    color(ridge).set()
                    let path = NSBezierPath()
                    path.move(to: NSPoint(x: 0, y: 720))
                    for x in stride(from: 0, through: 600, by: 4) {
                        let y = Double(380 + 74*i) + 53*sin(Double(x)/107 + Double(i)*1.8) + 13*cos(Double(x)/29)
                        path.line(to: NSPoint(x: Double(x), y: y))
                    }
                    path.line(to: NSPoint(x: 600, y: 720))
                    path.fill()
                }
                text("ATLAS    /    TRAVEL JOURNAL", 46, 88, 20, 0xffffff)
                text("West Coast", 42, 132, 85, 0xffffff)
                text("01    —    Pacific trails", 46, 587, 26, 0xffffff)
            case "Messages":
                box(0, 0, 600, 280, 0x202330)
                box(36, 61, 324, 55, 0x404452, 24)
                text("Where should we start?", 56, 73, 25, 0xffffff)
                box(264, 132, 306, 54, 0x277eff, 24)
                text("Meet at the trailhead", 286, 144, 25, 0xffffff)
                box(30, 211, 540, 38, 0x3c404b, 19)
            case "Calendar":
                text("April", 24, 43, 30, 0xd64c48)
                for i in 0..<28 {
                    let x = 22 + i%7*80, y = 90 + i/7*45
                    if [2, 15, 16, 24].contains(i) { box(x, y, 74, 38, 0xc5d5ff, 5) }
                    text(String(i+1), x+10, y+5, 20, 0x28273b)
                }
            case "Music":
                box(0, 0, 600, 280, 0x39132d)
                box(35, 58, 186, 186, 0xff7d63, 10)
                for i in 0..<6 { box(44+i*12, 69+i*12, 166-i*24, 166-i*24, i%2 == 0 ? 0x992657 : 0xffcb8e, 88) }
                text("Afterglow", 253, 76, 46, 0xfff5ed)
                text("Evening mix", 256, 138, 25, 0xffa8ad)
                text("◀◀      ▶      ▶▶", 256, 191, 24, 0xffffff)
            case "Terminal":
                box(0, 0, 600, 280, 0x101522)
                for (i, line) in ["$ swift build", "  Building Atlas", "  Linking TrailKit", "Build complete."].enumerated() {
                    text(line, 32, 60+i*44, 26, i%3 == 0 ? 0x72e2c2 : 0xadb8df)
                }
            case "Numbers":
                text("Trail elevation", 32, 48, 29, 0x243443)
                for (i, h) in [60, 90, 76, 120, 87, 114, 146, 131, 78, 40].enumerated() {
                    box(38+i*53, 246-h, 38, h, i == 6 ? 0x216485 : 0x60c7ab, 4)
                }
            case "Mail":
                box(0, 0, 180, 280, 0xdbe4f3)
                for i in 0..<5 { box(18, 48+i*41, 142, 30, i == 1 ? 0x5e8fe6 : 0xc4d1e6, 6) }
                text("Route updates", 207, 65, 34, 0x222642)
                for i in 0..<4 { box(210, 134+i*24, i == 3 ? 193 : 338, 9, 0xdadce4, 4) }
            default:
                box(0, 0, 600, 280, 0xfffbee)
                text("Atlas • Packing list", 46, 57, 37, 0x312d24)
                for (i, item) in ["Trail map", "Water bottle", "Camera"].enumerated() {
                    box(50, 125+i*42, 26, 26, 0xffbf31, 13)
                    text(item, 94, 122+i*42, 25, 0x423c34)
                }
            }
            box(0, 0, 600, 34, 0x32323c)
            for (i, color) in [0xff635c, 0xffc047, 0x36cf59].enumerated() { box(16+i*20, 11, 12, 12, color, 6) }
            return true
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
}
