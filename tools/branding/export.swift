// SPDX-License-Identifier: MIT
// Run through generate_appicons.py on macOS. Only the development target has a badge.
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@main
enum Export {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 5, args.count % 2 == 1 else { fatalError("Expected pixel size and destination pairs") }
        let development = args[1] == "dev"
        // The optional flat mascot is a separate legacy image, independent of AppIcon.
        let mascot: CGImage?
        if args[2] == "-" {
            mascot = nil
        } else {
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[2]) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  image.width == image.height else { fatalError("Expected square artwork") }
            mascot = image
        }
        for index in stride(from: 3, to: args.count, by: 2) {
            guard let pixels = Int(args[index]), pixels > 0 else { fatalError("Invalid rendition") }
            let artwork = mascot ?? icon(pixels)
            write(artwork, pixels: pixels, development: development, to: URL(fileURLWithPath: args[index + 1]))
        }
    }

    static func icon(_ pixels: Int) -> CGImage {
        // Supersample even the smallest icon, with its own simplified composition.
        let renderer = ImageRenderer(content: OwlIcon(pixels: pixels).frame(width: 1024, height: 1024))
        renderer.isOpaque = true
        guard let image = renderer.cgImage else { fatalError("Could not render the owl") }
        return image
    }

    static func write(_ artwork: CGImage, pixels: Int, development: Bool, to url: URL) {
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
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
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fatalError("Cannot export icon") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { fatalError("Cannot write PNG") }
    }

    static func badge(_ pixels: Int) {
        // Use one letter at Finder list sizes so three tiny letters don't blur together.
        let compact = pixels <= 32
        let side = CGFloat(pixels)
        let height = (side * (compact ? 0.33 : 0.17)).rounded()
        let width = compact ? height : (side * 0.34).rounded()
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
}
