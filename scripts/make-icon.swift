// Draws the app icon: a dark rounded square with a green border, "LCC" in the middle,
// the notch at the top with its green status dot, and an outline pointer hovering over
// the letters. Writes a 1024 x 1024 PNG; scripts/make-icon.sh turns it into AppIcon.icns.
//
//   swift scripts/make-icon.swift <output.png>
import AppKit
import CoreText

let size: CGFloat = 1024
let output = CommandLine.arguments.dropFirst().first ?? "AppIcon.png"

// The panel's colors: its success green (the live status dot) on a near-black green.
let accent = CGColor(srgbRed: 0.45, green: 0.90, blue: 0.55, alpha: 1)
let backgroundTop = CGColor(srgbRed: 0.075, green: 0.15, blue: 0.11, alpha: 1)
let backgroundBottom = CGColor(srgbRed: 0.035, green: 0.075, blue: 0.055, alpha: 1)
let pointerInk = CGColor(srgbRed: 0.96, green: 0.98, blue: 0.97, alpha: 1)

let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError("no context") }
// Top-left origin, like the design grid.
context.translateBy(x: 0, y: size)
context.scaleBy(x: 1, y: -1)

// macOS icon grid: an 824 pt body centered on the 1024 canvas.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let corner: CGFloat = 185
let bodyPath = CGPath(roundedRect: body, cornerWidth: corner, cornerHeight: corner, transform: nil)

// Shadow under the body, as macOS icons have.
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: CGColor(gray: 0, alpha: 0.38))
context.addPath(bodyPath)
context.setFillColor(backgroundBottom)
context.fillPath()
context.restoreGState()

// Background: a quiet vertical gradient, clipped to the body.
context.saveGState()
context.addPath(bodyPath)
context.clip()
let gradient = CGGradient(colorsSpace: space, colors: [backgroundTop, backgroundBottom] as CFArray, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.maxY), options: [])
context.restoreGState()

// The border, inside the body's edge, in the accent.
let borderWidth: CGFloat = 18
let borderRect = body.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
context.addPath(CGPath(roundedRect: borderRect, cornerWidth: corner - borderWidth / 2, cornerHeight: corner - borderWidth / 2, transform: nil))
context.setStrokeColor(accent)
context.setLineWidth(borderWidth)
context.strokePath()

// The notch, hanging from the top edge like the MacBook's, cutting the border, with
// curved flares where it meets the edge and the green status dot in it.
let notchWidth: CGFloat = 292, notchHeight: CGFloat = 84, flare: CGFloat = 22, bottomRadius: CGFloat = 40
let notchLeft = body.midX - notchWidth / 2, notchRight = body.midX + notchWidth / 2
let top = body.minY
let notch = CGMutablePath()
notch.move(to: CGPoint(x: notchLeft - flare, y: top))
notch.addQuadCurve(to: CGPoint(x: notchLeft, y: top + flare), control: CGPoint(x: notchLeft, y: top))
notch.addLine(to: CGPoint(x: notchLeft, y: top + notchHeight - bottomRadius))
notch.addQuadCurve(to: CGPoint(x: notchLeft + bottomRadius, y: top + notchHeight), control: CGPoint(x: notchLeft, y: top + notchHeight))
notch.addLine(to: CGPoint(x: notchRight - bottomRadius, y: top + notchHeight))
notch.addQuadCurve(to: CGPoint(x: notchRight, y: top + notchHeight - bottomRadius), control: CGPoint(x: notchRight, y: top + notchHeight))
notch.addLine(to: CGPoint(x: notchRight, y: top + flare))
notch.addQuadCurve(to: CGPoint(x: notchRight + flare, y: top), control: CGPoint(x: notchRight, y: top))
notch.addLine(to: CGPoint(x: notchLeft - flare, y: top - 2))
notch.closeSubpath()
context.addPath(notch)
context.setFillColor(CGColor(gray: 0, alpha: 1))
context.fillPath()
let dot: CGFloat = 26
context.setFillColor(accent)
context.fillEllipse(in: CGRect(x: body.midX - dot / 2, y: top + notchHeight / 2 - dot / 2 + 4, width: dot, height: dot))

// "LCC" in the middle, the way Ps and Ai sit in theirs.
// SF Pro Rounded, heavy: friendly, and as soft as the notch's curves.
let heavy = NSFont.systemFont(ofSize: 280, weight: .heavy)
let rounded = heavy.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 280) } ?? heavy
let attributes: [NSAttributedString.Key: Any] = [
    NSAttributedString.Key(kCTFontAttributeName as String): rounded,
    NSAttributedString.Key(kCTForegroundColorAttributeName as String): accent,
    NSAttributedString.Key(kCTKernAttributeName as String): 8,
]
let line = CTLineCreateWithAttributedString(NSAttributedString(string: "LCC", attributes: attributes))
let bounds = CTLineGetImageBounds(line, context)
let textCenterY: CGFloat = 520
context.saveGState()
// Text draws with a bottom-left origin: flip back around the baseline.
context.translateBy(x: body.midX - bounds.width / 2 - bounds.minX, y: textCenterY + bounds.height / 2 + bounds.minY)
context.scaleBy(x: 1, y: -1)
context.textPosition = .zero
CTLineDraw(line, context)
context.restoreGState()

// The pointer: the classic arrow, as an outline, hovering over the last C. Its inside
// is the background, so the letters do not show through, and a soft shadow lifts it.
let pointerHeight: CGFloat = 228
let tip = CGPoint(x: 712, y: 598)
let shape: [CGPoint] = [(0, 0), (0, 78), (19, 61), (31, 89), (44, 83), (32, 56), (56, 56)].map {
    CGPoint(x: tip.x + $0.0 / 100 * pointerHeight, y: tip.y + $0.1 / 100 * pointerHeight)
}
let pointer = CGMutablePath()
pointer.addLines(between: shape)
pointer.closeSubpath()
context.saveGState()
context.setShadow(offset: CGSize(width: 10, height: 16), blur: 22, color: CGColor(gray: 0, alpha: 0.55))
context.addPath(pointer)
context.setFillColor(backgroundBottom)
context.fillPath()
context.restoreGState()
context.addPath(pointer)
context.setStrokeColor(pointerInk)
context.setLineWidth(22)
context.setLineJoin(.round)
context.strokePath()

guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: output) as CFURL, "public.png" as CFString, 1, nil) else {
    fatalError("could not write \(output)")
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("could not write \(output)") }
print("wrote \(output)")
