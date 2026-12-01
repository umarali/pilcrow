import AppKit
import CoreText
import PilcrowCore

final class LiveWordsPanel: OverlayPanel, CaptionHolding {
    private static let gap: CGFloat = 8
    private let caption: LiveWordsView
    private var holds = 0
    private var hiding = false
    private var visibilityRevision = 0

    init(colour: PilcrowColour) {
        caption = LiveWordsView(colour: colour)
        super.init(frame: .zero)
        ignoresMouseEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        contentView = caption
    }

    override var canBecomeKey: Bool { false }

    func contains(_ pointer: NSPoint, beside pill: NSRect) -> Bool {
        NSMouseInRect(pointer, frame(beside: pill, width: LiveWordsView.maxWidth), false)
    }

    func update(_ presentation: LiveWords.Presentation, beside pill: NSRect) {
        switch presentation {
        case .hidden(let immediately):
            hide(immediately: immediately)
        case .showing(let content):
            guard holds == 0 else { return }
            let target = frame(beside: pill, width: caption.setContent(content))
            if frame != target { setFrame(target, display: isVisible) }
            guard !isVisible || hiding else { return }
            visibilityRevision += 1
            hiding = false
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if !isVisible {
                alphaValue = reduceMotion ? 1 : 0
                orderFrontRegardless()
            }
            if reduceMotion {
                alphaValue = 1
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.15
                    animator().alphaValue = 1
                }
            }
        }
    }

    /// A still that can't leave the caption out keeps it hidden until the still is done.
    func holdHidden() -> () -> Void {
        holds += 1
        hide(immediately: true)
        return { [weak self] in self?.holds -= 1 }
    }

    func hide(immediately: Bool) {
        guard isVisible else { return }
        if immediately || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            visibilityRevision += 1
            hiding = false
            orderOut(nil)
            return
        }
        guard !hiding else { return }
        hiding = true
        visibilityRevision += 1
        let revision = visibilityRevision
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            // AppKit invokes animation completion handlers on the main thread.
            MainActor.assumeIsolated {
                guard let self, self.visibilityRevision == revision else { return }
                self.orderOut(nil)
                self.hiding = false
            }
        }
    }

    private func frame(beside pill: NSRect, width: CGFloat) -> NSRect {
        NSRect(x: pill.minX - Self.gap - width, y: pill.minY, width: width, height: LiveWordsView.height)
    }
}

final class LiveWordsView: NSView {
    static let height: CGFloat = 26
    static let maxWidth: CGFloat = 230
    private static let padding: CGFloat = 11
    private static let maxLineWidth = maxWidth - 2 * padding
    private static let font = NSFont.systemFont(ofSize: 12)
    private static let badgeHeight: CGFloat = 15
    private static let badgeGap: CGFloat = 4
    private static let textGap: CGFloat = 6
    private static let leadingFade = CGGradient(colorsSpace: nil, colors: [
        CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 1)
    ] as CFArray, locations: [0, 1])!

    private let colour: PilcrowColour
    private var content: LiveWords.Content?
    private var line: CTLine?
    private var lineWidth: CGFloat = 0
    private enum FadeEdge { case left, right }
    private var fadeEdge: FadeEdge?
    private var badges: [(mark: MarkID, frame: CGRect)] = []
    private var overflow: (line: CTLine, x: CGFloat)?
    private var badgesWidth: CGFloat = 0

    init(colour: PilcrowColour) {
        self.colour = colour
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    func setContent(_ content: LiveWords.Content) -> CGFloat {
        if content != self.content {
            self.content = content
            switch content {
            case .live(let words):
                badges.removeAll()
                overflow = nil
                badgesWidth = 0
                let volatileOpacity = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.72 : 0.5
                let text = NSMutableAttributedString()
                var measured: CGFloat = 0
                for word in words.reversed() {
                    let token = Self.text(word.text + (text.length == 0 ? "" : " "),
                                          alpha: word.isFinal ? 1 : volatileOpacity)
                    text.insert(token, at: 0)
                    measured += Self.width(CTLineCreateWithAttributedString(token))
                    if measured >= Self.maxLineWidth + 24 { break }
                }
                let full = CTLineCreateWithAttributedString(text)
                let width = Self.width(full)
                lineWidth = min(Self.maxLineWidth, ceil(width))
                if width > Self.maxLineWidth {
                    // Truncate the logical start. In mixed text the newest word can be in the
                    // middle of the original visual line, so clipping either edge can lose it.
                    let empty = CTLineCreateWithAttributedString(Self.text(""))
                    line = CTLineCreateTruncatedLine(full, Double(lineWidth), .start, empty)
                    fadeEdge = line.flatMap(Self.leadingEdge)
                } else {
                    line = full
                    fadeEdge = nil
                }
            case .landed(let landing):
                setBadges(landing.marks)
                let full = CTLineCreateWithAttributedString(Self.text(landing.words))
                lineWidth = min(Self.maxLineWidth - badgesWidth, ceil(Self.width(full)))
                let ellipsis = CTLineCreateWithAttributedString(Self.text("…"))
                line = Self.width(full) <= lineWidth ? full : CTLineCreateTruncatedLine(full, Double(lineWidth), .end, ellipsis) ?? ellipsis
                fadeEdge = nil
            }
            needsDisplay = true
        }
        return 2 * Self.padding + badgesWidth + lineWidth
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let line else { return }
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        NSColor(white: 0.16, alpha: highContrast ? 1 : 0.88).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 13, yRadius: 13).fill()
        for badge in badges {
            MarkRenderer.drawNumberedBadge(badge.mark, in: badge.frame, context: context, colour: colour)
        }
        if let overflow { draw(overflow.line, at: overflow.x, in: context) }

        let textRect = CGRect(x: Self.padding + badgesWidth, y: 0, width: lineWidth, height: bounds.height)
        context.saveGState()
        context.clip(to: textRect)
        if fadeEdge != nil { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        let lineX = fadeEdge == .left ? textRect.maxX - Self.width(line) : textRect.minX
        draw(line, at: lineX, in: context)
        if let fadeEdge {
            let edge = fadeEdge == .left ? lineX : lineX + Self.width(line)
            let inside = edge + (fadeEdge == .left ? 24 : -24)
            let fade = CGRect(x: min(edge, inside), y: 0, width: 24, height: textRect.height)
            context.saveGState()
            context.clip(to: fade)
            context.setBlendMode(.destinationIn)
            context.drawLinearGradient(Self.leadingFade, start: CGPoint(x: edge, y: 0),
                                       end: CGPoint(x: inside, y: 0), options: [])
            context.restoreGState()
            context.endTransparencyLayer()
        }
        context.restoreGState()
    }

    /// Core Text returns runs in visual order. Fade only when the logical start of the
    /// remaining text is at a visual edge. A mixed-direction line can put it inside.
    private static func leadingEdge(_ line: CTLine) -> FadeEdge? {
        let runs = CTLineGetGlyphRuns(line) as! [CTRun]
        guard let first = runs.indices.min(by: {
            CTRunGetStringRange(runs[$0]).location < CTRunGetStringRange(runs[$1]).location
        }) else { return nil }
        if CTRunGetStatus(runs[first]).contains(.rightToLeft) {
            return first == runs.indices.last ? .right : nil
        }
        return first == runs.startIndex ? .left : nil
    }

    private func setBadges(_ marks: [MarkID]) {
        badges.removeAll()
        overflow = nil
        var x = Self.padding
        let limit = Self.padding + Self.maxLineWidth - 30
        for mark in marks.prefix(3) {
            let width = MarkBadgeGeometry.numberedBadgeWidth(id: mark, height: Self.badgeHeight)
            let remaining = marks.count - badges.count - 1
            let overflowWidth = remaining > 0 ? ceil(Self.width(Self.overflowLine(remaining))) + Self.badgeGap : 0
            guard x + width + overflowWidth + Self.textGap <= limit else { break }
            let frame = CGRect(x: x, y: (Self.height - Self.badgeHeight) / 2, width: width, height: Self.badgeHeight)
            badges.append((mark, frame))
            x = frame.maxX + Self.badgeGap
        }
        let remaining = marks.count - badges.count
        if remaining > 0 {
            let line = Self.overflowLine(remaining)
            overflow = (line, x)
            badgesWidth = x + ceil(Self.width(line)) + Self.textGap - Self.padding
        } else {
            badgesWidth = badges.last.map { $0.frame.maxX + Self.textGap - Self.padding } ?? 0
        }
    }

    private func draw(_ line: CTLine, at x: CGFloat, in context: CGContext) {
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: (bounds.height - Self.font.ascender - Self.font.descender) / 2)
        CTLineDraw(line, context)
    }

    private static func overflowLine(_ remaining: Int) -> CTLine {
        CTLineCreateWithAttributedString(text("+\(remaining)"))
    }

    private static func width(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }

    private static func text(_ string: String, alpha: CGFloat = 1) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: alpha)
        ])
    }
}
