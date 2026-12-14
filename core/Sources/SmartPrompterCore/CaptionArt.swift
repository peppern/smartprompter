import CoreImage
import CoreText
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Burned-in captions for portrait video: heavy rounded white type with a dark outline and shadow, centred about 70%
/// of the way down the frame, at most two lines.
enum CaptionArt {
    /// `text` drawn once, placed where it belongs in a frame of `size`, ready to lay over every video frame it spans.
    static func image(_ text: String, frame size: CGSize) -> CIImage? {
        var width = (size.width * 0.86).rounded()
        var fontSize = size.width * 0.075
        var fit = lines(text, fontSize: fontSize, width: width)
        // Shrink a long caption until it fits on two lines.
        while fit.count > 2 && fontSize > size.width * 0.035 {
            fontSize *= 0.9
            fit = lines(text, fontSize: fontSize, width: width)
        }
        // Balance two lines by narrowing the box for as long as the text still takes two lines.
        while fit.count == 2 {
            let narrower = lines(text, fontSize: fontSize, width: (width * 0.95).rounded())
            guard narrower.count == 2 else { break }
            width = (width * 0.95).rounded()
            fit = narrower
        }
        let pad = (fontSize * 0.4).rounded(.up)
        let textBox = CGRect(x: pad, y: pad, width: width, height: fit.height.rounded(.up))
        let canvas = CGSize(width: width + 2 * pad, height: textBox.height + 2 * pad)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        // The outline first, with a soft shadow under it, then the white letters on top.
        context.setLineJoin(.round)
        context.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.05), blur: fontSize * 0.15, color: CGColor(gray: 0, alpha: 0.6))
        draw(text, fontSize: fontSize, in: textBox, context: context, outline: true)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        draw(text, fontSize: fontSize, in: textBox, context: context, outline: false)

        guard let picture = context.makeImage() else { return nil }
        let origin = CGPoint(x: ((size.width - canvas.width) / 2).rounded(), y: (size.height * 0.30 - canvas.height / 2).rounded())
        return CIImage(cgImage: picture).transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    private static func draw(_ text: String, fontSize: CGFloat, in box: CGRect, context: CGContext, outline: Bool) {
        let setter = CTFramesetterCreateWithAttributedString(styled(text, fontSize: fontSize, outline: outline))
        let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box, transform: nil), nil)
        CTFrameDraw(frame, context)
    }

    /// How many lines `text` wraps to at `width`, and how tall they are.
    private static func lines(_ text: String, fontSize: CGFloat, width: CGFloat) -> (count: Int, height: CGFloat) {
        let setter = CTFramesetterCreateWithAttributedString(styled(text, fontSize: fontSize, outline: false))
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: CGRect(x: 0, y: 0, width: width, height: size.height.rounded(.up)), transform: nil), nil)
        return (CFArrayGetCount(CTFrameGetLines(frame)), size.height)
    }

    private static func styled(_ text: String, fontSize: CGFloat, outline: Bool) -> CFAttributedString {
        var alignment = CTTextAlignment.center
        var spacing = fontSize * 0.12
        let paragraph = withUnsafeBytes(of: &alignment) { alignment in
            withUnsafeBytes(of: &spacing) { spacing in
                CTParagraphStyleCreate([
                    CTParagraphStyleSetting(spec: .alignment, valueSize: alignment.count, value: alignment.baseAddress!),
                    CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: spacing.count, value: spacing.baseAddress!),
                ], 2)
            }
        }
        var attributes: [CFString: Any] = [
            kCTFontAttributeName: font(fontSize),
            kCTParagraphStyleAttributeName: paragraph,
            kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1),
        ]
        if outline {
            // A positive width strokes without filling; the stroke is centred on the letter edge, so half shows outside.
            attributes[kCTStrokeWidthAttributeName] = 24
            attributes[kCTStrokeColorAttributeName] = CGColor(gray: 0, alpha: 0.85)
        }
        return CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)
    }

    private static func font(_ size: CGFloat) -> CTFont {
        #if canImport(UIKit)
        let system = UIFont.systemFont(ofSize: size, weight: .heavy)
        let font = system.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? system
        #else
        let system = NSFont.systemFont(ofSize: size, weight: .heavy)
        let font = system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        #endif
        return font as CTFont
    }
}
