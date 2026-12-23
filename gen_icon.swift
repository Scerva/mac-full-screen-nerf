import Cocoa

// Option C: exaggerated waist, uniform weight, line top-left → bottom-right
// All coordinates in a 100×100 unit square, then scaled to target size.

func drawIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()

    let ctx = NSGraphicsContext.current!.cgContext
    ctx.clear(CGRect(origin: .zero, size: CGSize(width: size, height: size)))

    // Scale from 100-unit space to target size, with a small inset so strokes don't clip
    let inset: CGFloat = size * 0.04
    let scale = (size - inset * 2) / 100.0
    ctx.translateBy(x: inset, y: inset)
    ctx.scaleBy(x: scale, y: scale)
    // Flip Y so y=0 is top (SVG convention)
    ctx.translateBy(x: 0, y: 100)
    ctx.scaleBy(x: 1, y: -1)

    let green = NSColor(red: 0.204, green: 0.780, blue: 0.349, alpha: 1.0).cgColor
    let strokeWidth: CGFloat = 5.5

    // --- Pinched circle (Option C exaggerated waist, rotated 45° around 50,50) ---
    // Original path in 100-unit space (pre-rotation):
    // M50,8 C80,8 96,24 90,50 C96,76 80,92 50,92 C20,92 4,76 10,50 C4,24 20,8 50,8 Z
    // Rotate 45° around (50,50):  x'=cx+(x-cx)cosθ-(y-cy)sinθ, y'=cy+(x-cx)sinθ+(y-cy)cosθ
    let cx: CGFloat = 50, cy: CGFloat = 50
    let cos45: CGFloat = 0.70710678
    let sin45: CGFloat = 0.70710678

    func r(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let dx = x - cx, dy = y - cy
        return CGPoint(x: cx + dx * cos45 - dy * sin45,
                       y: cy + dx * sin45 + dy * cos45)
    }

    // Rotated anchor and control points
    let p0  = r(50,  8)
    let c0a = r(80,  8);  let c0b = r(96, 24)
    let p1  = r(90, 50)
    let c1a = r(96, 76);  let c1b = r(80, 92)
    let p2  = r(50, 92)
    let c2a = r(20, 92);  let c2b = r( 4, 76)
    let p3  = r(10, 50)
    let c3a = r( 4, 24);  let c3b = r(20,  8)

    let path = CGMutablePath()
    path.move(to: p0)
    path.addCurve(to: p1, control1: c0a, control2: c0b)
    path.addCurve(to: p2, control1: c1a, control2: c1b)
    path.addCurve(to: p3, control1: c2a, control2: c2b)
    path.addCurve(to: p0, control1: c3a, control2: c3b)
    path.closeSubpath()

    ctx.setStrokeColor(green)
    ctx.setLineWidth(strokeWidth)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(path)
    ctx.strokePath()

    // --- Line: top-left (29,29) → bottom-right (71,71), gaps from pinch points ---
    ctx.setLineCap(.round)
    ctx.setLineWidth(strokeWidth)
    ctx.move(to: CGPoint(x: 29, y: 29))
    ctx.addLine(to: CGPoint(x: 71, y: 71))
    ctx.strokePath()

    image.unlockFocus()
    return image
}

func savePNG(_ image: NSImage, to path: String) {
    guard let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff),
          let png = bitmap.representation(using: .png, properties: [:]) else {
        print("Failed to encode \(path)"); return
    }
    try! png.write(to: URL(fileURLWithPath: path))
    print("wrote \(path)")
}

// Build iconset
let iconsetPath = "/Users/scerva/Desktop/proj/mac-full-screen-change/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

let specs: [(String, CGFloat)] = [
    ("icon_16x16.png",       16),
    ("icon_16x16@2x.png",    32),
    ("icon_32x32.png",       32),
    ("icon_32x32@2x.png",    64),
    ("icon_128x128.png",    128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png",    256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png",    512),
    ("icon_512x512@2x.png",1024),
]

for (name, size) in specs {
    let img = drawIcon(size: size)
    savePNG(img, to: "\(iconsetPath)/\(name)")
}
