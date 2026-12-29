// Draws the app icon: an enamel ladle whose soup is a spectrum. Usage: swift icon.swift Ladle.iconset
import AppKit
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ h: UInt32, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a) }
func gradient(_ c: [(CGFloat, CGColor)]) -> CGGradient { CGGradient(colorsSpace: space, colors: c.map(\.1) as CFArray, locations: c.map(\.0))! }
let both: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
func draw(_ px: Int) -> Data {
    let g = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(px) / 1024, small = px <= 64; g.scaleBy(x: scale, y: scale)
    func clipped(_ p: CGPath, _ f: () -> Void) { g.saveGState(); g.addPath(p); g.clip(); f(); g.restoreGState() }
    func linear(_ c: [(CGFloat, CGColor)], _ a: CGPoint, _ b: CGPoint) { g.drawLinearGradient(gradient(c), start: a, end: b, options: both) }
    let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    let cx: CGFloat = 446, rim: CGFloat = 462, rx: CGFloat = 268, ry: CGFloat = 62, depth: CGFloat = 262
    let mouth = CGRect(x: cx - rx, y: rim - ry, width: 2 * rx, height: 2 * ry)

    // Plate, with a warm glow from the soup.
    g.saveGState(); g.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 22 * scale, color: color(0x000000, 0.35)); g.addPath(plate); g.setFillColor(color(0x16262E)); g.fillPath(); g.restoreGState()
    clipped(plate) {
        linear([(0, color(0x335264)), (0.55, color(0x1A2D37)), (1, color(0x0E191F))], CGPoint(x: 512, y: 924), CGPoint(x: 512, y: 100))
        g.drawRadialGradient(gradient([(0, color(0xE8572A, 0.42)), (1, color(0xE8572A, 0))]), startCenter: CGPoint(x: cx, y: rim + 90), startRadius: 0, endCenter: CGPoint(x: cx, y: rim + 90), endRadius: 430, options: [])
    }
    // Handle: rises from the back of the rim and hooks over.
    let line = CGMutablePath(), hx = cx + rx - 26
    line.move(to: CGPoint(x: hx, y: rim)); line.addLine(to: CGPoint(x: hx, y: 758)); line.addArc(center: CGPoint(x: hx + 62, y: 758), radius: 62, startAngle: .pi, endAngle: -0.25, clockwise: true)
    let handle = line.copy(strokingWithWidth: 50, lineCap: .round, lineJoin: .round, miterLimit: 1)
    g.saveGState(); g.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 18 * scale, color: color(0x000000, 0.4)); g.addPath(handle); g.setFillColor(color(0xDCE5E9)); g.fillPath(); g.restoreGState()
    clipped(handle) {   // light from the upper left, following the curve
        g.setFillColor(color(0xA9BAC4)); g.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
        for (width, shift, shade) in [(46, 4, 0xC3D0D7), (36, 7, 0xDDE6EA), (20, 10, 0xF8FAFB)] as [(CGFloat, CGFloat, UInt32)] {
            var move = CGAffineTransform(translationX: -shift, y: shift * 0.6)
            g.addPath(line.copy(using: &move)!); g.setLineWidth(width); g.setLineCap(.round); g.setStrokeColor(color(shade)); g.strokePath()
        }
    }
    // Bowl.
    let bowl = CGMutablePath(); bowl.move(to: CGPoint(x: cx - rx, y: rim))
    bowl.addCurve(to: CGPoint(x: cx, y: rim - depth), control1: CGPoint(x: cx - rx, y: rim - depth * 0.62), control2: CGPoint(x: cx - rx * 0.6, y: rim - depth))
    bowl.addCurve(to: CGPoint(x: cx + rx, y: rim), control1: CGPoint(x: cx + rx * 0.6, y: rim - depth), control2: CGPoint(x: cx + rx, y: rim - depth * 0.62)); bowl.closeSubpath()
    let body = CGMutablePath(); body.addPath(bowl); body.addEllipse(in: mouth)
    g.saveGState(); g.setShadow(offset: CGSize(width: 0, height: -18 * scale), blur: 34 * scale, color: color(0x000000, 0.5)); g.addPath(body); g.setFillColor(color(0xDCE5E9)); g.fillPath(); g.restoreGState()
    clipped(bowl) {
        linear([(0, color(0xFFFFFF)), (0.4, color(0xEDF2F4)), (1, color(0x9DB1BC))], CGPoint(x: cx - rx * 0.75, y: rim), CGPoint(x: cx + rx * 0.8, y: rim - depth))
        g.drawRadialGradient(gradient([(0, color(0xFFFFFF, 0.9)), (1, color(0xFFFFFF, 0))]), startCenter: CGPoint(x: cx - 130, y: rim - 118), startRadius: 0, endCenter: CGPoint(x: cx - 130, y: rim - 118), endRadius: 110, options: [])
    }
    // Rim and soup surface.
    g.setFillColor(color(0x1D4E70)); g.fillEllipse(in: mouth)
    let soup = mouth.insetBy(dx: 26, dy: 13)
    clipped(CGPath(ellipseIn: soup, transform: nil)) { linear([(0, color(0xF2682F)), (1, color(0xB92C12))], CGPoint(x: 0, y: soup.maxY), CGPoint(x: 0, y: soup.minY)) }
    // The spectrum, standing in the soup. Its foot follows the surface so it looks immersed.
    let left = soup.minX + 14, width = soup.width - 28
    func top(_ x: CGFloat) -> CGFloat {
        func bump(_ at: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGFloat { h * exp(-pow((x - at) / w, 2)) }
        return rim + (bump(0.40, 0.085, 292) + bump(0.70, 0.07, 158) + bump(0.15, 0.07, 82) + bump(0.55, 0.25, 26)) * min(1, 9 * min(x, 1 - x))
    }
    let points = (0...240).map { k -> CGPoint in let x = CGFloat(k) / 240; return CGPoint(x: left + x * width, y: top(x)) }
    let peaks = CGMutablePath(); peaks.addLines(between: points)
    for k in stride(from: 240, through: 0, by: -4) { let x = CGFloat(k) / 240; peaks.addLine(to: CGPoint(x: left + x * width, y: rim - 26 * (1 - pow(2 * x - 1, 2)).squareRoot())) }
    peaks.closeSubpath()
    clipped(peaks) { linear([(0, color(0xCF3A17)), (0.3, color(0xEE6426)), (0.65, color(0xF8AC42)), (1, color(0xFFF6DD))], CGPoint(x: 0, y: rim - 20), CGPoint(x: 0, y: rim + 290)) }
    if !small {
        let crest = CGMutablePath(); crest.addLines(between: points)
        clipped(crest.copy(strokingWithWidth: 7, lineCap: .round, lineJoin: .round, miterLimit: 1)) {
            linear([(0, color(0xFFF6DD, 0)), (0.14, color(0xFFF6DD, 0.9)), (0.8, color(0xFFF6DD, 0.9)), (0.97, color(0xFFF6DD, 0))], CGPoint(x: left, y: 0), CGPoint(x: left + width, y: 0))
        }
    }
    // Light along the front of the rim.
    g.saveGState(); g.clip(to: CGRect(x: 0, y: 0, width: 1024, height: rim - 6)); g.addEllipse(in: mouth.insetBy(dx: 5, dy: 5)); g.setStrokeColor(color(0x6FA6C8, 0.75)); g.setLineWidth(5); g.strokePath(); g.restoreGState()
    return NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!
}
let out = URL(fileURLWithPath: CommandLine.arguments[1])
for s in [16, 32, 128, 256, 512] {
    try draw(s).write(to: out.appendingPathComponent("icon_\(s)x\(s).png")); try draw(2 * s).write(to: out.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
