// SPDX-License-Identifier: MIT
// Run through generate_appicons.py on macOS. Only the development target has a badge.
import AppKit
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 5, args.count % 2 == 1,
      let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
      artwork.width == artwork.height else { fatalError("Expected square artwork") }
let development = args[2] == "dev"
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func badge(_ pixels: Int) {
    // Use one letter at Finder list sizes so three tiny letters don't blur together.
    let compact = pixels <= 32
    let side = CGFloat(pixels)
    let height = (side * (compact ? 0.42 : 0.205)).rounded()
    let width = compact ? height : (side * 0.405).rounded()
    let inset = (side * (compact ? 0.0625 : 0.075)).rounded()
    let frame = CGRect(x: side - inset - width, y: inset, width: width, height: height)
    let path = NSBezierPath(roundedRect: frame, xRadius: height * 0.32, yRadius: height * 0.32)
    NSColor(srgbRed: 0.09, green: 0.06, blue: 0.25, alpha: 1).setFill()
    path.fill()
    NSColor.white.setStroke()
    path.lineWidth = max(0.8, side * 0.009)
    path.stroke()
    let font = NSFont.systemFont(ofSize: height * (compact ? 0.74 : 0.60), weight: .heavy)
    let label = NSAttributedString(string: compact ? "D" : "DEV",
                                   attributes: [.font: font, .foregroundColor: NSColor.white])
    label.draw(at: CGPoint(x: frame.midX - label.size().width / 2,
                           y: frame.midY + font.capHeight / 2 - font.ascender))
}

for index in stride(from: 3, to: args.count, by: 2) {
    guard let pixels = Int(args[index]), pixels > 0,
          let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { fatalError("Invalid rendition") }
    context.interpolationQuality = .high
    context.draw(artwork, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    if development {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        badge(pixels)
        NSGraphicsContext.restoreGraphicsState()
    }
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[index + 1]) as CFURL,
                                                             UTType.png.identifier as CFString, 1, nil)
    else { fatalError("Cannot export icon") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Cannot write PNG") }
}
