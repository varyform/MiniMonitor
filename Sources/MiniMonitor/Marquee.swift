import AppKit
import os

/// One line of text scrolling right to left through its bounds as a seamless loop
/// (a second copy follows the first); centred and still when it fits.
///
/// The text is drawn whole into one layer's contents and Core Animation slides that
/// layer, so the scroll costs nothing per frame here. (A text field won't do: AppKit
/// only draws the part of it inside the clipping bounds, so the rest scrolls in blank.)
final class MarqueeView: NSView {
    private let strip = CALayer()
    private let font = NSFont.systemFont(ofSize: 12)
    private let speed: CGFloat = 20  // points per second
    private let gap: CGFloat = 16  // between the end of the name and its next copy
    // The load chart shows through behind the name, so each letter gets an outline in
    // the menu bar's own tone (dark on a dark menu bar) to stay readable over it.
    private let halo: CGFloat = 1  // points beyond the letters' edges; thicker drowns them
    private var text = ""
    private var painted:
        (text: String, color: CGColor, haloColor: CGColor, scale: CGFloat, scrolls: Bool)?
    private var laidOut: (text: String, size: NSSize)?
    private let log = Logger(subsystem: "com.oleh.MiniMonitor", category: "marquee")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(strip)
    }

    required init?(coder: NSCoder) { nil }

    // Clicks go through to the status item's button underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String) {
        guard text != self.text else { return }
        self.text = text
        paint()
        layOut()
    }

    func clear() {
        strip.removeAllAnimations()
        strip.contents = nil
        text = ""
        painted = nil
        laidOut = nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        paint()
        layOut()
    }

    // The status bar re-sends these on every redraw of its button (every 2 s), so
    // they only repaint, and only when the colour or scale really changed: restarting
    // the scroll here made it jump back to the start every 2 seconds.
    override func viewDidChangeEffectiveAppearance() { paint() }
    override func viewDidChangeBackingProperties() { paint() }

    private var textWidth: CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
    private var scrolls: Bool { textWidth > bounds.width }
    private var period: CGFloat { textWidth + gap }  // one cycle moves exactly one copy

    /// The strip's contents: the name, and its second copy when it scrolls. Swapping
    /// contents doesn't touch the running animation.
    private func paint() {
        guard !text.isEmpty else { return }
        var color = NSColor.white.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor.labelColor.cgColor
        }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let haloColor = (dark ? NSColor.black : NSColor.white).withAlphaComponent(0.85).cgColor
        let scale = window?.backingScaleFactor ?? 2
        let scrolls = self.scrolls
        if let painted, painted.text == text, painted.color == color,
            painted.haloColor == haloColor, painted.scale == scale, painted.scrolls == scrolls,
            strip.contents != nil
        {
            return
        }
        painted = (text, color, haloColor, scale, scrolls)

        let fill: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor(cgColor: color) ?? .white,
        ]
        let name = text as NSString
        let letters = Self.outlines(of: text, font: font)
        let width = textWidth
        let height = ceil(name.size(withAttributes: fill).height)
        let baseline = halo + ceil(-font.descender)  // where NSString.draw(at:) puts it
        let period = self.period
        let halo = self.halo
        let image = NSImage(
            size: NSSize(
                width: (scrolls ? period + width : width) + 2 * halo, height: height + 2 * halo),
            flipped: false
        ) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let text = CGMutablePath()
            for x in scrolls ? [halo, halo + period] : [halo] {
                text.addPath(letters, transform: CGAffineTransform(translationX: x, y: baseline))
            }
            // The outline first, centred on the letters' edges (so twice the halo wide)
            // with round joins: text's own stroke mitres them, which shoots a spike out
            // of sharp tips like the y's tail. Then the letters over it.
            context.addPath(text)
            context.setLineWidth(2 * halo)
            context.setLineJoin(.round)
            context.setStrokeColor(haloColor)
            context.strokePath()
            context.addPath(text)
            context.setFillColor(color)
            context.fillPath()
            return true
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.contentsScale = scale
        strip.contents = image.layerContents(forContentsScale: scale)
        CATransaction.commit()
    }

    /// The letters of `text` as one path, baseline at y = 0.
    private static func outlines(of text: String, font: NSFont) -> CGPath {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: font]))
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            // A fallback font when the system font lacks a glyph (such as "›").
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = attributes[kCTFontAttributeName] as! CTFont? ?? font
            for (glyph, position) in zip(glyphs, positions) {
                guard let letter = CTFontCreatePathForGlyph(runFont, glyph, nil) else { continue }
                path.addPath(
                    letter, transform: CGAffineTransform(translationX: position.x, y: position.y))
            }
        }
        return path
    }

    /// Places the strip and starts the scroll: only for a new name or a new size.
    private func layOut() {
        guard !text.isEmpty, laidOut?.text != text || laidOut?.size != bounds.size else { return }
        laidOut = (text, bounds.size)
        log.info("scroll \(self.text, privacy: .public) restarts")
        strip.removeAllAnimations()

        let width = textWidth
        let height = ceil((text as NSString).size(withAttributes: [.font: font]).height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Starts with the name's beginning in view.
        // The strip's contents have the halo's margin all round.
        strip.frame = CGRect(
            x: (scrolls ? 0 : ((bounds.width - width) / 2).rounded()) - halo,
            y: ((bounds.height - height) / 2).rounded() - halo,
            width: (scrolls ? period + width : width) + 2 * halo, height: height + 2 * halo)
        CATransaction.commit()

        guard scrolls else { return }
        let scroll = CABasicAnimation(keyPath: "transform.translation.x")
        scroll.fromValue = 0
        scroll.toValue = -period
        scroll.duration = period / speed
        scroll.repeatCount = .infinity
        strip.add(scroll, forKey: "scroll")
    }
}
