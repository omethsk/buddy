// Draws the Timetable app icon: a week of coloured blocks on a deep navy squircle, with today's column lit.
// Run: swift scripts/make-icon.swift <out-dir>
import AppKit

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func draw(_ s: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s), bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    let u = s / 1024
    // macOS icon grid: 824pt body centred in 1024 with a soft shadow.
    let body = CGRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    let squircle = CGPath(roundedRect: body, cornerWidth: 185 * u, cornerHeight: 185 * u, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * u), blur: 28 * u, color: rgb(0x000000, 0.35))
    c.addPath(squircle); c.setFillColor(rgb(0x1B2340)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(squircle); c.clip()
    let bg = CGGradient(colorsSpace: nil, colors: [rgb(0x2A3560), rgb(0x161C33)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(bg, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])

    // Seven day columns of blocks; the middle one is "today".
    let cols: [[(UInt32, CGFloat)]] = [
        [(0x5B86D1, 2), (0x6DAF62, 1), (0xD9A04C, 2)],
        [(0x8B73D1, 3), (0x4FAE9C, 1)],
        [(0x5B86D1, 2), (0xD46A6A, 1), (0x6DAF62, 1)],
        [(0x8B73D1, 1), (0xD9A04C, 2), (0x45A5C4, 1)],
        [(0x5B86D1, 3), (0x6DAF62, 1)],
        [(0xD46A6A, 2), (0xD9A04C, 1)],
        [(0x4FAE9C, 1), (0x6A729E, 2)],
    ]
    let left = body.minX + 120 * u, top = body.maxY - 250 * u, colW = 70 * u, gap = 13 * u, unit = 92 * u, vgap = 13 * u
    // Header bar like a calendar's top.
    c.setFillColor(rgb(0xFFFFFF, 0.92))
    c.addPath(CGPath(roundedRect: CGRect(x: left, y: top + 40 * u, width: 7 * colW + 6 * gap, height: 46 * u), cornerWidth: 23 * u, cornerHeight: 23 * u, transform: nil))
    c.fillPath()
    for (i, col) in cols.enumerated() {
        let x = left + CGFloat(i) * (colW + gap)
        if i == 3 {
            c.setFillColor(rgb(0xFFFFFF, 0.08))
            c.addPath(CGPath(roundedRect: CGRect(x: x - 6 * u, y: body.minY + 96 * u, width: colW + 12 * u, height: top - body.minY - 96 * u + 14 * u), cornerWidth: 20 * u, cornerHeight: 20 * u, transform: nil))
            c.fillPath()
        }
        var y = top
        for (hex, h) in col {
            let hh = h * unit + (h - 1) * vgap
            let r = CGRect(x: x, y: y - hh, width: colW, height: hh)
            let g = CGGradient(colorsSpace: nil, colors: [rgb(hex), rgb(hex, 0.78)] as CFArray, locations: [0, 1])!
            c.saveGState()
            c.addPath(CGPath(roundedRect: r, cornerWidth: 16 * u, cornerHeight: 16 * u, transform: nil)); c.clip()
            c.drawLinearGradient(g, start: CGPoint(x: 0, y: r.maxY), end: CGPoint(x: 0, y: r.minY), options: [])
            c.restoreGState()
            y -= hh + vgap
        }
    }
    // A check badge in the corner: things get done.
    let badge = CGRect(x: body.maxX - 300 * u, y: body.minY + 70 * u, width: 230 * u, height: 230 * u)
    c.setShadow(offset: CGSize(width: 0, height: -6 * u), blur: 20 * u, color: rgb(0x000000, 0.4))
    c.setFillColor(rgb(0xFFFFFF)); c.fillEllipse(in: badge)
    c.setShadow(offset: .zero, blur: 0, color: nil)
    c.setStrokeColor(rgb(0x3E9E5A)); c.setLineWidth(30 * u); c.setLineCap(.round); c.setLineJoin(.round)
    c.move(to: CGPoint(x: badge.minX + 62 * u, y: badge.midY + 2 * u))
    c.addLine(to: CGPoint(x: badge.minX + 100 * u, y: badge.midY - 38 * u))
    c.addLine(to: CGPoint(x: badge.maxX - 58 * u, y: badge.midY + 44 * u))
    c.strokePath()
    c.restoreGState()
    NSGraphicsContext.current = nil
    return rep
}

let out = CommandLine.arguments[1]
var images: [[String: String]] = []
for (pt, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for sc in scales {
        let name = "icon_\(pt)x\(pt)\(sc == 2 ? "@2x" : "").png"
        try! draw(CGFloat(pt * sc)).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name)"))
        images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(sc)x", "filename": name])
    }
}
let json: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: "\(out)/Contents.json"))
