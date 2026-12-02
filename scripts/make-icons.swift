// Generates every Kiku icon from one vector mark (a geometric 耳, "ear").
// Run from the repo root:  swift scripts/make-icons.swift
import AppKit

let forest = NSColor(srgbRed: 0x1F / 255, green: 0x3B / 255, blue: 0x2D / 255, alpha: 1)
let forestLight = NSColor(srgbRed: 0x2E / 255, green: 0x5A / 255, blue: 0x42 / 255, alpha: 1)
let forestDark = NSColor(srgbRed: 0x16 / 255, green: 0x2E / 255, blue: 0x22 / 255, alpha: 1)
let cream = NSColor(srgbRed: 0xF1 / 255, green: 0xE9 / 255, blue: 0xDA / 255, alpha: 1)

/// The mark on a 24×24 grid, y pointing down: (from, to) line segments with round caps.
let strokes: [(CGPoint, CGPoint)] = [
    (CGPoint(x: 4, y: 4), CGPoint(x: 20, y: 4)),
    (CGPoint(x: 7.5, y: 4), CGPoint(x: 7.5, y: 17.3)),
    (CGPoint(x: 16, y: 4), CGPoint(x: 16, y: 20)),
    (CGPoint(x: 7.5, y: 8.5), CGPoint(x: 16, y: 8.5)),
    (CGPoint(x: 7.5, y: 12.5), CGPoint(x: 16, y: 12.5)),
    (CGPoint(x: 4.5, y: 18), CGPoint(x: 19.5, y: 14.5)),
]
let svgPaths = "M4 4H20M7.5 4V17.3M16 4V20M7.5 8.5H16M7.5 12.5H16M4.5 18L19.5 14.5"

/// Draws the mark so the 24-unit grid fills `box` (in a flipped, y-down context).
func drawMark(in box: CGRect, color: NSColor, weight: CGFloat) {
    let s = box.width / 24
    let path = NSBezierPath()
    for (a, b) in strokes {
        path.move(to: CGPoint(x: box.minX + a.x * s, y: box.minY + a.y * s))
        path.line(to: CGPoint(x: box.minX + b.x * s, y: box.minY + b.y * s))
    }
    path.lineWidth = weight * s
    path.lineCapStyle = .round
    color.setStroke()
    path.stroke()
}

func render(_ width: Int, _ height: Int, _ draw: (CGSize) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let cg = NSGraphicsContext.current!.cgContext
    cg.translateBy(x: 0, y: CGFloat(height)) // y-down, like the grid
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    draw(CGSize(width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func save(_ rep: NSBitmapImageRep, _ path: String) {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
}

/// Rounded tile with the mark. `inset` leaves room for the macOS icon grid and shadow.
func tile(_ px: Int, inset: CGFloat, radius: CGFloat, shadow: Bool) -> NSBitmapImageRep {
    render(px, px) { size in
        let side = size.width * (1 - 2 * inset)
        let rect = CGRect(x: size.width * inset, y: size.width * inset, width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        if shadow {
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.28)
            sh.shadowBlurRadius = size.width * 0.02
            sh.shadowOffset = NSSize(width: 0, height: size.width * 0.01) // flipped: positive = down
            sh.set()
        }
        let shape = NSBezierPath(roundedRect: rect, xRadius: side * radius, yRadius: side * radius)
        forest.setFill()
        shape.fill() // casts the outer shadow
        NSGraphicsContext.restoreGraphicsState()
        // Soft top-lit falloff, like the system icons; flat colour reads as dull next to them.
        NSGradient(starting: forestLight, ending: forestDark)!.draw(in: shape, angle: 90)

        let markSide = side * 0.86
        // The long right stem carries the weight, so centre the mark a little left of true centre.
        let markRect = CGRect(x: rect.midX - markSide / 2 - side * 0.012, y: rect.midY - markSide / 2,
                              width: markSide, height: markSide)
        // Small sizes get bolder strokes and no shadow so the bars don't blur together.
        let weight: CGFloat = px <= 32 ? 2.3 : 1.8
        NSGraphicsContext.saveGraphicsState()
        if px > 32 {
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.3)
            sh.shadowBlurRadius = side * 0.02
            sh.shadowOffset = NSSize(width: 0, height: side * 0.012)
            sh.set()
        }
        drawMark(in: markRect, color: cream, weight: weight)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Wide banner: mark + "Kiku" + tagline, for GitHub social preview and link previews.
func banner(_ w: Int, _ h: Int) -> NSBitmapImageRep {
    render(w, h) { size in
        forest.setFill()
        CGRect(origin: .zero, size: size).fill()
        let markSide = size.height * 0.42
        let x = size.width * 0.12
        drawMark(in: CGRect(x: x, y: (size.height - markSide) / 2, width: markSide, height: markSide), color: cream, weight: 1.9)
        let textX = x + markSide + size.height * 0.1
        let title = NSAttributedString(string: "Kiku", attributes: [
            .font: NSFont.systemFont(ofSize: size.height * 0.2, weight: .semibold), .foregroundColor: cream,
        ])
        let tagline = NSAttributedString(string: "Private meeting transcripts, on your Mac.", attributes: [
            .font: NSFont.systemFont(ofSize: size.height * 0.055, weight: .regular), .foregroundColor: cream.withAlphaComponent(0.8),
        ])
        title.draw(at: CGPoint(x: textX, y: size.height * 0.31))
        tagline.draw(at: CGPoint(x: textX + size.height * 0.008, y: size.height * 0.57))
    }
}

let fm = FileManager.default
let brand = "assets/brand"
try! fm.createDirectory(atPath: brand, withIntermediateDirectories: true)

// macOS app icon: Apple's grid puts an 824 px tile on a 1024 px canvas.
let iconset = NSTemporaryDirectory() + "AppIcon.iconset"
try? fm.removeItem(atPath: iconset)
try! fm.createDirectory(atPath: iconset, withIntermediateDirectories: true)
for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
    save(tile(pt * scale, inset: 100.0 / 1024, radius: 0.2245, shadow: pt * scale >= 64), "\(iconset)/\(name)")
}
let iconutil = Process()
iconutil.executableURL = URL(filePath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset, "-o", "Resources/AppIcon.icns"]
try! iconutil.run()
iconutil.waitUntilExit()

// Menu bar: black-on-transparent template image, 18 pt.
for scale in [1, 2] {
    let px = 18 * scale
    save(render(px, px) { s in drawMark(in: CGRect(origin: .zero, size: s), color: .black, weight: 2.0) },
         "Resources/MenuIcon\(scale == 2 ? "@2x" : "").png")
}

// Web + GitHub.
save(tile(1024, inset: 0, radius: 0.2245, shadow: false), "\(brand)/icon-1024.png")
save(tile(512, inset: 0, radius: 0.2245, shadow: false), "\(brand)/icon-512.png")
save(tile(32, inset: 0, radius: 0.2245, shadow: false), "\(brand)/favicon-32.png")
save(tile(180, inset: 0, radius: 0, shadow: false), "\(brand)/apple-touch-icon.png") // iOS rounds it itself
save(banner(1280, 640), "\(brand)/github-social-preview.png")
save(banner(1200, 630), "\(brand)/og-image.png")

let tileSVG = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><rect width="24" height="24" rx="5.4" fill="#1F3B2D"/>\
<path d="\(svgPaths)" transform="translate(2.64 2.64) scale(.78)" fill="none" stroke="#F1E9DA" stroke-width="1.9" stroke-linecap="round"/></svg>

"""
try! tileSVG.write(toFile: "\(brand)/logo.svg", atomically: true, encoding: .utf8)
try! tileSVG.write(toFile: "\(brand)/favicon.svg", atomically: true, encoding: .utf8)
try! """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="\(svgPaths)" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round"/></svg>

""".write(toFile: "\(brand)/mark.svg", atomically: true, encoding: .utf8)
print("Icons written to Resources/ and \(brand)/")
