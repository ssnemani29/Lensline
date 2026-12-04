import AppKit
import QuartzCore
import SwiftUI

/// Look and behavior of the scrolling text.
struct PrompterTextConfig: Equatable {
    var font: NSFont
    var textColor: NSColor
    var highlightColor: NSColor
    var lineSpacing: CGFloat
    var centered: Bool
    var rightToLeft: Bool
    var mirror: Bool
    var dimRead: Bool
    var highlightNext: Bool
    var readingLine: CGFloat      // 0 top ... 1 bottom
    var responsiveness: Double    // 0 smooth ... 1 tight
    var lightBeam: Bool
    var horizontalInset: CGFloat = 18

    @MainActor static func from(_ p: Prefs, mode: ScrollMode, fontScale: CGFloat = 1) -> PrompterTextConfig {
        PrompterTextConfig(font: p.font(size: p.fontSize * Double(fontScale)), textColor: p.textColor, highlightColor: p.highlightColor,
                           lineSpacing: CGFloat(p.lineSpacing), centered: p.alignment == .center,
                           rightToLeft: p.rightToLeft, mirror: p.mirror, dimRead: p.dimReadText,
                           highlightNext: mode == .voice, readingLine: CGFloat(p.readingLine),
                           responsiveness: p.responsiveness, lightBeam: p.style == .lightBeam)
    }
}

/// Anything that can drive the text view: the notch prompter, rehearsal, onboarding demo.
@MainActor
protocol PrompterTextSource: AnyObject {
    var position: Double { get }
    var tokens: [Token] { get }
    /// Word to highlight as "next". In voice mode this is the heard place, not the scroll guess.
    var highlightWord: Int { get }
    func advance(by dt: Double)
    func userScrolled(toWord w: Int)
    /// 0...1, for the Light Beam style.
    var beamLevel: Double { get }
}

extension PrompterController: PrompterTextSource {
    var beamLevel: Double { voice.level }
    var highlightWord: Int { currentWord }
}

/// Draws the script with TextKit and scrolls it smoothly to the reading line.
final class PrompterTextNSView: NSView, PrompterLayout {
    weak var source: PrompterTextSource?
    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container = NSTextContainer()
    private var config: PrompterTextConfig?
    private var textVersion = -1
    private var text = ""
    private var offset: CGFloat = 0
    private var lastTimestamp: CFTimeInterval = 0
    private var link: CADisplayLink?
    private var highlightedWord = -1
    private var userScrollUntil = Date.distantPast
    private let fadeMask = CAGradientLayer()
    private var snapNextFrame = true

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        layoutManager.allowsNonContiguousLayout = false
        wantsLayer = true
        layer?.mask = fadeMask
        fadeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fadeMask.locations = [0, 0.18, 0.82, 1]
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        if window != nil {
            let l = displayLink(target: self, selector: #selector(frame(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = bounds
        CATransaction.commit()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        if old.width != newSize.width { updateContainer(); snapNextFrame = true }
    }

    // MARK: Updates from SwiftUI

    func apply(text newText: String, version: Int, config newConfig: PrompterTextConfig) {
        var relayout = false
        if version != textVersion || newText != text {
            textVersion = version
            text = newText
            relayout = true
        }
        if newConfig != config {
            let fontChanged = newConfig.font != config?.font || newConfig.lineSpacing != config?.lineSpacing
                || newConfig.centered != config?.centered || newConfig.rightToLeft != config?.rightToLeft
            config = newConfig
            relayout = relayout || fontChanged
            highlightedWord = -1
        }
        if relayout {
            storage.setAttributedString(NSAttributedString(string: text, attributes: baseAttributes()))
            highlightedWord = -1
            updateContainer()
            // Keep the same line in view after a text, size or font change.
            snapNextFrame = true
        }
        needsDisplay = true
    }

    private func baseAttributes() -> [NSAttributedString.Key: Any] {
        guard let c = config else { return [:] }
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = c.lineSpacing
        p.paragraphSpacing = c.font.pointSize * 0.35
        p.baseWritingDirection = c.rightToLeft ? .rightToLeft : .leftToRight
        p.alignment = c.centered ? .center : .natural
        return [.font: c.font, .foregroundColor: c.textColor, .paragraphStyle: p]
    }

    private func updateContainer() {
        let inset = config?.horizontalInset ?? 18
        container.size = NSSize(width: max(bounds.width - inset * 2, 40), height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
    }

    // MARK: Geometry

    private var tokens: [Token] { source?.tokens ?? [] }

    private func lineRect(forWord i: Int) -> NSRect? {
        let toks = tokens
        guard !toks.isEmpty, storage.length > 0 else { return nil }
        let idx = min(max(i, 0), toks.count - 1)
        let r = toks[idx].range
        guard NSMaxRange(r) <= storage.length else { return nil }
        let g = layoutManager.glyphIndexForCharacter(at: r.location)
        var rect = layoutManager.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        if i >= toks.count { rect.origin.y += rect.height }  // past the end
        return rect
    }

    /// y (in text coordinates) that should sit on the reading line for a fractional word position.
    private func anchorY(for position: Double) -> CGFloat? {
        let i = Int(position.rounded(.down))
        guard let a = lineRect(forWord: i) else { return nil }
        let frac = CGFloat(position - Double(i))
        if frac > 0.001, let b = lineRect(forWord: i + 1) {
            return a.midY + (b.midY - a.midY) * frac
        }
        return a.midY
    }

    private var readingY: CGFloat { bounds.height * (config?.readingLine ?? 0.45) }

    private func wordIndex(atTextY y: CGFloat) -> Int {
        let toks = tokens
        guard !toks.isEmpty, storage.length > 0 else { return 0 }
        let used = layoutManager.usedRect(for: container)
        let cy = min(max(y, 0), max(used.maxY - 1, 0))
        let g = layoutManager.glyphIndex(for: NSPoint(x: 1, y: cy), in: container)
        var lineRange = NSRange()
        layoutManager.lineFragmentRect(forGlyphAt: g, effectiveRange: &lineRange)
        let charStart = layoutManager.characterIndexForGlyph(at: lineRange.location)
        // First word that starts on or after the line start.
        var lo = 0, hi = toks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if toks[mid].range.location < charStart { lo = mid + 1 } else { hi = mid }
        }
        return min(lo, toks.count)
    }

    func wordIndex(movingLines lines: Int, from word: Int) -> Int {
        guard let r = lineRect(forWord: word) else { return word }
        let lineH = config.map { layoutManager.defaultLineHeight(for: $0.font) * $0.lineSpacing } ?? r.height
        return wordIndex(atTextY: r.midY + CGFloat(lines) * lineH)
    }

    // MARK: Frame loop

    @objc private func frame(_ l: CADisplayLink) {
        let now = l.timestamp
        let dt = lastTimestamp == 0 ? 1.0 / 60 : min(now - lastTimestamp, 0.1)
        lastTimestamp = now
        guard let source else { return }
        source.advance(by: dt)

        updateHighlight(word: source.highlightWord)

        guard Date() > userScrollUntil, let y = anchorY(for: source.position) else {
            if config?.lightBeam == true { needsDisplay = true }
            return
        }
        let target = y - readingY
        if snapNextFrame {
            offset = target
            snapNextFrame = false
            needsDisplay = true
            return
        }
        let diff = target - offset
        if abs(diff) < 0.25 {
            if diff != 0 { offset = target; needsDisplay = true }
            if config?.lightBeam == true { needsDisplay = true }
            return
        }
        // Critically damped approach. Higher responsiveness = faster catch-up.
        let r = config?.responsiveness ?? 0.5
        let speed = 3.0 + 14.0 * r
        let k = CGFloat(1 - exp(-speed * dt))
        offset += diff * k
        needsDisplay = true
    }

    private func updateHighlight(word: Int) {
        guard word != highlightedWord, let c = config else { return }
        highlightedWord = word
        let full = NSRange(location: 0, length: storage.length)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
        let toks = tokens
        guard !toks.isEmpty else { return }
        if c.dimRead, word > 0 {
            let end = word >= toks.count ? storage.length : toks[word].range.location
            layoutManager.addTemporaryAttribute(.foregroundColor, value: c.textColor.withAlphaComponent(0.38),
                                                forCharacterRange: NSRange(location: 0, length: end))
        }
        if c.highlightNext, word < toks.count {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: c.highlightColor, forCharacterRange: toks[word].range)
        }
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let c = config else { return }
        if c.lightBeam, let level = source?.beamLevel {
            let lineH = layoutManager.defaultLineHeight(for: c.font) * c.lineSpacing
            let beam = NSRect(x: 0, y: readingY - lineH * 0.75, width: bounds.width, height: lineH * 1.5)
            let alpha = 0.10 + 0.22 * level
            let g = NSGradient(colors: [c.highlightColor.withAlphaComponent(0), c.highlightColor.withAlphaComponent(alpha),
                                        c.highlightColor.withAlphaComponent(0)])
            g?.draw(in: beam, angle: 90)
        }
        ctx.saveGState()
        if c.mirror {
            ctx.translateBy(x: bounds.width, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        let origin = NSPoint(x: c.horizontalInset, y: -offset)
        let visible = NSRect(x: 0, y: offset, width: container.size.width, height: bounds.height)
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        if glyphs.length > 0 {
            layoutManager.drawBackground(forGlyphRange: glyphs, at: origin)
            layoutManager.drawGlyphs(forGlyphRange: glyphs, at: origin)
        }
        ctx.restoreGState()
    }

    // MARK: Input

    override func scrollWheel(with event: NSEvent) {
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        offset -= event.scrollingDeltaY * factor
        let used = layoutManager.usedRect(for: container)
        offset = min(max(offset, -readingY), max(used.maxY - readingY, -readingY))
        userScrollUntil = Date().addingTimeInterval(0.35)
        source?.userScrolled(toWord: wordIndex(atTextY: offset + readingY))
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// SwiftUI wrapper.
struct PrompterTextView: NSViewRepresentable {
    let source: PrompterTextSource
    let text: String
    let version: Int
    let config: PrompterTextConfig
    var registerLayout: ((PrompterLayout) -> Void)?

    func makeNSView(context: Context) -> PrompterTextNSView {
        let v = PrompterTextNSView(frame: .zero)
        v.source = source
        registerLayout?(v)
        return v
    }

    func updateNSView(_ v: PrompterTextNSView, context: Context) {
        v.source = source
        v.apply(text: text, version: version, config: config)
    }
}
