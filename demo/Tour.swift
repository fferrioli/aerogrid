// Compose the offline panels into a silent, looping product tour. Coordinates are top-down.
import AppKit

let canvas = CGRect(x: 0, y: 0, width: 1440, height: 810)
let chapters = [
    ("Your windows,\none map.", "Open AeroGrid from the menu bar\nto see your spaces side by side."),
    ("Move a\nwindow.", "Drag Music to an empty space.\nThe other windows stay put."),
    ("Search both\nscreens.", "Press ⌘F and type Atlas.\nUse ↓ to preview the other match."),
    ("Try a swipe.", "Open Ajustes → Gestos.\nTest 3 fingers for one screen\nor 4 for both.")
]

func color(_ rgb: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16)/255, green: CGFloat((rgb >> 8)&255)/255, blue: CGFloat(rgb&255)/255, alpha: 1)
}
func label(_ text: String, _ origin: CGPoint, _ pt: CGFloat, _ weight: NSFont.Weight, _ ink: NSColor, _ line: CGFloat) {
    for (i, part) in text.components(separatedBy: "\n").enumerated() {
        (part as NSString).draw(at: CGPoint(x: origin.x, y: origin.y + CGFloat(i)*line),
            withAttributes: [.font: NSFont.systemFont(ofSize: pt, weight: weight), .foregroundColor: ink,
                             .kern: pt > 50 ? -2.6 : -0.3])
    }
}
func pill(_ rect: CGRect, _ radius: CGFloat, _ ink: NSColor) {
    ink.setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
}
func bitmap(_ body: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1440, pixelsHigh: 810, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 5760, bitsPerPixel: 32)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    context.translateBy(x: 0, y: canvas.height)
    context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    NSGraphicsContext.current?.imageInterpolation = .high
    body()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func backdrop() {
    NSGradient(colors: [0x141733, 0x35315f, 0x795891, 0xf29786].map(color),
               atLocations: [0, 0.46, 0.69, 0.88], colorSpace: .sRGB)!.draw(in: canvas, angle: 90)
    for i in 1...115 {
        let x = (i*557) % 1440, y = (i*i*13) % 465
        let d = 1 + i%3
        pill(CGRect(x: x, y: y, width: d, height: d), 2, .white.withAlphaComponent(0.18))
    }
    pill(CGRect(x: 404, y: 579, width: 120, height: 120), 60, color(0xffd79e))
    for (i, rgb) in [0xa36587, 0x794b7b, 0x4e3966, 0x302950, 0x1b1c3a].enumerated() {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: 0, y: 810))
        for x in stride(from: 0, through: 1440, by: 3) {
            let a = Double(x), b = Double(i)
            let wave = 39*sin(a/101 + b*1.8) + 12*cos(a/41 + b) + 3*sin(a/9 + b*3)
            path.line(to: CGPoint(x: a, y: 647 + 33*b + wave))
        }
        path.line(to: CGPoint(x: 1440, y: 810))
        color(rgb).setFill()
        path.fill()
    }
    let mark = NSBezierPath(roundedRect: CGRect(x: 72, y: 84, width: 60, height: 60), xRadius: 16, yRadius: 16)
    NSGradient(starting: color(0xff89c8), ending: color(0xf51f70))!.draw(in: mark, angle: 65)
    for i in 0..<9 {
        pill(CGRect(x: 84 + i%3*13, y: 96 + i/3*13, width: 10, height: 10), 2.5, .white)
    }
    label("AeroGrid", CGPoint(x: 149, y: 92), 36, .bold, .white, 0)
}

func place(_ image: NSImage, in rect: CGRect, opacity: CGFloat = 1) {
    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true, hints: nil)
}
func ease(_ value: CGFloat) -> CGFloat {
    let t = min(1, max(0, value))
    return t*t*(3-2*t)
}
func cursor(_ point: CGPoint, click: CGFloat = -1) {
    if click >= 0 && click < 0.42 {
        let r = 8 + 70*click
        let ring = NSBezierPath(ovalIn: CGRect(x: point.x-r, y: point.y-r, width: 2*r, height: 2*r))
        ring.lineWidth = 4
        color(0xff519a).withAlphaComponent(1-click/0.42).setStroke()
        ring.stroke()
    }
    let arrow = NSBezierPath()
    arrow.move(to: point)
    for (x,y) in [(1,32),(9,24),(16,39),(23,36),(16,21),(27,21)] {
        arrow.line(to: CGPoint(x: point.x+CGFloat(x), y: point.y+CGFloat(y)))
    }
    arrow.close()
    arrow.lineWidth = 3
    arrow.lineJoinStyle = .round
    NSColor.black.setFill()
    arrow.fill()
    NSColor.white.setStroke()
    arrow.stroke()
}

let panels = Dictionary(uniqueKeysWithValues: ["map","moved","search","searchA","searchAt","searchAtl",
    "searchAtla","searchAtlas","selected","gestures0","gestures1","gestures2"].map {
        ($0, NSImage(contentsOfFile: "demo/build/\($0).png")!)
    })
let music = NSImage(contentsOfFile: "demo/assets/icons/Music.png")!
let sky = NSImage(size: canvas.size)
sky.addRepresentation(bitmap(backdrop))

func frame(at t: CGFloat) -> NSBitmapImageRep {
    let chapter = min(3, Int(t/5))
    let s = t.truncatingRemainder(dividingBy: 5)
    let title = chapters[chapter].0
    let opacity = min(chapter == 0 ? 1 : ease(s/0.25), ease((5-s)/0.25))
    return bitmap {
        place(sky, in: canvas)
        label(title, CGPoint(x: 69, y: 218 + 10*(1-opacity)), 69, .bold, .white.withAlphaComponent(opacity), 73)
        let y: CGFloat = title.contains("\n") ? 402 : 340
        label(chapters[chapter].1, CGPoint(x: 72, y: y), 26, .medium, color(0xfaf3ff).withAlphaComponent(opacity), 37)
        for i in chapters.indices {
            let rect = CGRect(x: 72 + i*63, y: 548, width: 52, height: 6)
            pill(rect, 3, .white.withAlphaComponent(0.28))
            if i <= chapter {
                pill(CGRect(x: rect.minX, y: rect.minY, width: i == chapter ? 52*s/5 : 52, height: 6), 3, .white)
            }
        }
        let panel: String
        switch chapter {
        case 0: panel = "map"
        case 1: panel = s < 2.9 ? "map" : "moved"
        case 2:
            let count = max(0, min(5, Int((s-0.65)*5)))
            panel = s < 3.1 ? "search" + "Atlas".prefix(count) : "selected"
        default: panel = s < 1.45 ? "gestures0" : (s < 3.1 ? "gestures1" : "gestures2")
        }
        let alpha = chapter == 0 ? 1 : (chapter == 1 ? ease((5-s)/0.2) : opacity)
        let rect: CGRect
        switch chapter {
        case 0,1: rect = CGRect(x: 563, y: 52, width: 826, height: 706)
        case 2: rect = CGRect(x: 529, y: 181, width: 880, height: 448)
        default: rect = CGRect(x: 530, y: 96, width: 870, height: 619)
        }
        let shape = NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 28
        shadow.shadowOffset = CGSize(width: 0, height: -13)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.set()
        color(0x222222).withAlphaComponent(alpha).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        place(panels[panel]!, in: rect, opacity: alpha)
        NSGraphicsContext.restoreGraphicsState()
        if chapter == 1 && s > 0.25 && s < 4.15 {
            let p = ease((s-1.2)/1.7)
            let approach = ease((s-0.25)/0.7)
            let point = CGPoint(x: 1240 - 475*p + 135*(1-approach), y: 438 + 157*p - 85*sin(p*CGFloat.pi) + 95*(1-approach))
            if p > 0 && p < 1 { place(music, in: CGRect(x: point.x-40, y: point.y-40, width: 68, height: 68)) }
            cursor(point, click: s < 2.9 ? s-1 : s-2.9)
        }
        if chapter == 3 && s > 0.32 && s < 2.2 {
            let u = ease((s-0.32)/0.92)
            cursor(CGPoint(x: 1130 + 170*u, y: 300 - 157*u), click: s-1.45)
        }
    }
}

for i in 0..<(20*24) {
    autoreleasepool {
        let rep = frame(at: CGFloat(i)/24)
        FileHandle.standardOutput.write(Data(bytes: rep.bitmapData!, count: rep.bytesPerRow * rep.pixelsHigh))
    }
}
