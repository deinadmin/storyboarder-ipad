import Foundation
import CoreGraphics
import CoreText

/// The three faces desktop's PDF uses (THICCCBOI), loaded from this package without
/// registering them app-wide.
enum PDFFace: Sendable {
    case thin, regular, bold

    private var file: String {
        switch self {
        case .thin: "THICCCBOI-Thin"
        case .regular: "THICCCBOI-Regular"
        case .bold: "THICCCBOI-Bold"
        }
    }

    nonisolated(unsafe) private static let graphicsFonts: [String: CGFont] = {   // immutable once built
        var fonts: [String: CGFont] = [:]
        for face in [PDFFace.thin, .regular, .bold] {
            guard let url = Bundle.module.url(forResource: face.file, withExtension: "ttf", subdirectory: "Fonts"),
                  let provider = CGDataProvider(url: url as CFURL),
                  let font = CGFont(provider) else { continue }
            fonts[face.file] = font
        }
        return fonts
    }()

    func font(size: CGFloat) -> CTFont {
        if let g = Self.graphicsFonts[file] {
            return CTFontCreateWithGraphicsFont(g, size, nil, nil)
        }
        let fallback: CGFloat = switch self { case .thin: -0.6; case .regular: 0; case .bold: 0.4 }
        let desc = CTFontDescriptorCreateWithAttributes([
            kCTFontTraitsAttribute: [kCTFontWeightTrait: fallback],
        ] as CFDictionary)
        return CTFontCreateWithFontDescriptor(desc, size, nil)
    }
}

/// pdfkit's text model, as desktop's generator relies on it: a cursor (`x`, `y`), a current
/// font, wrapping in a width with an optional height cap and ellipsis, baselines, and lines
/// that move the cursor down by the font's line height. Coordinates are top-down.
final class PDFTextDocument {
    let ctx: CGContext
    let pageSize: CGSize
    let margin: CGFloat
    var x: CGFloat = 0
    var y: CGFloat = 0
    var face: PDFFace = .thin
    var fontSize: CGFloat = 12
    var opacity: CGFloat = 1

    enum Align { case left, center, right }
    enum Baseline { case top, middle, bottom, alphabetic }

    init(ctx: CGContext, pageSize: CGSize, margin: CGFloat) {
        self.ctx = ctx
        self.pageSize = pageSize
        self.margin = margin
    }

    private var fontCache: [String: CTFont] = [:]
    private func ctFont(_ face: PDFFace, _ size: CGFloat) -> CTFont {
        let key = "\(face)-\(size)"
        if let f = fontCache[key] { return f }
        let f = face.font(size: size)
        fontCache[key] = f
        return f
    }
    var font: CTFont { ctFont(face, fontSize) }

    // MARK: Metrics (pdfkit: hhea ascent/descent/lineGap, per 1000 units)

    var ascender: CGFloat { CTFontGetAscent(font) }
    var descender: CGFloat { -CTFontGetDescent(font) }
    /// `currentLineHeight(true)`.
    var lineHeight: CGFloat { CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font) }

    private func attributed(_ s: String, face: PDFFace? = nil, size: CGFloat? = nil) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            kCTFontAttributeName as NSAttributedString.Key: ctFont(face ?? self.face, size ?? fontSize),
            kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(red: 0, green: 0, blue: 0, alpha: opacity),
        ])
    }

    func widthOfString(_ s: String) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        let line = CTLineCreateWithAttributedString(attributed(s))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    func heightOfString(_ s: String) -> CGFloat {
        // One line per paragraph, at most: what desktop measures ("M", one line of warning text).
        CGFloat(max(1, s.components(separatedBy: "\n").count)) * lineHeight
    }

    func moveDown(_ lines: CGFloat = 1) { y += lineHeight * lines }
    func moveUp(_ lines: CGFloat = 1) { y -= lineHeight * lines }

    /// Draws one run of text with its baseline placed per pdfkit's `_fragment`.
    private func fragment(_ s: String, at x: CGFloat, _ y: CGFloat, baseline: Baseline) {
        let text = s.replacingOccurrences(of: "\n", with: "")
        guard !text.isEmpty else { return }
        let dy: CGFloat = switch baseline {
        case .top: ascender
        case .middle: 0.5 * (descender + ascender)
        case .bottom: descender
        case .alphabetic: 0
        }
        let line = CTLineCreateWithAttributedString(attributed(text))
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: y + dy)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// One run that continues the line of a previous one (`continued: true`): drawn at the
    /// cursor, which then moves right by its width and stays on the line.
    func continuedText(_ s: String, baseline: Baseline = .top) {
        fragment(s, at: x, y, baseline: baseline)
        x += widthOfString(s)
    }

    /// `doc.text(text, x, y, { width, height, align, baseline, ellipsis })`. Without a width,
    /// text wraps at the right page margin, as in pdfkit.
    func text(_ s: String, x: CGFloat? = nil, y: CGFloat? = nil, width: CGFloat? = nil, height: CGFloat? = nil,
              align: Align = .left, baseline: Baseline = .top, ellipsis: String? = nil) {
        if let x { self.x = x }
        if let y { self.y = y }
        let lineWidth = max(width ?? (pageSize.width - self.x - margin), 0)
        var wrapper = LineWrapper(doc: self, lineWidth: lineWidth, height: height, ellipsis: ellipsis,
                                  align: align, baseline: baseline)
        wrapper.wrap(s)
    }

    fileprivate func drawLine(_ buffer: String, textWidth: CGFloat, lineWidth: CGFloat, align: Align, baseline: Baseline) {
        var lx = x
        switch align {
        case .left: break
        case .right:
            let trimmed = buffer.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            lx += lineWidth - widthOfString(trimmed)
        case .center:
            lx += lineWidth / 2 - textWidth / 2
        }
        fragment(buffer, at: lx, y, baseline: baseline)
        y += lineHeight
    }
}

/// pdfkit 0.13's `LineWrapper.wrap` for a single column, step for step: words keep their
/// trailing spaces, a word wider than the line is chopped by characters, the first line is
/// always set, and with a height and an ellipsis the last line that fits is cut to make room
/// for it.
private struct LineWrapper {
    let doc: PDFTextDocument
    let lineWidth: CGFloat
    let height: CGFloat?
    let ellipsis: String?
    let align: PDFTextDocument.Align
    let baseline: PDFTextDocument.Baseline
    let startX: CGFloat
    let maxY: CGFloat
    var spaceLeft: CGFloat

    init(doc: PDFTextDocument, lineWidth: CGFloat, height: CGFloat?, ellipsis: String?,
         align: PDFTextDocument.Align, baseline: PDFTextDocument.Baseline) {
        self.doc = doc
        self.lineWidth = lineWidth
        self.height = height
        self.ellipsis = ellipsis
        self.align = align
        self.baseline = baseline
        startX = doc.x
        maxY = height.map { doc.y + $0 } ?? (doc.pageSize.height - doc.margin)
        spaceLeft = lineWidth
    }

    /// Break opportunities: after runs of spaces (UAX #14's common case), and required ones at
    /// newlines.
    static func words(_ text: String) -> [(word: String, required: Bool)] {
        var result: [(String, Bool)] = []
        let paragraphs = text.components(separatedBy: "\n")
        for (i, p) in paragraphs.enumerated() {
            let isLast = i == paragraphs.count - 1
            var tokens: [String] = []
            var current = ""
            var inSpace = false
            for ch in p {
                if ch.isWhitespace {
                    current.append(ch); inSpace = true
                } else {
                    if inSpace { tokens.append(current); current = ""; inSpace = false }
                    current.append(ch)
                }
            }
            if !current.isEmpty { tokens.append(current) }
            if isLast {
                result += tokens.map { ($0, false) }
            } else {
                if tokens.isEmpty { tokens = [""] }
                for (j, t) in tokens.enumerated() { result.append((t, j == tokens.count - 1)) }
            }
        }
        return result
    }

    private func wordWidth(_ s: String) -> CGFloat { doc.widthOfString(s) }

    mutating func wrap(_ text: String) {
        var buffer = ""
        var textWidth: CGFloat = 0
        var wc = 0

        func emitLine() {
            doc.drawLine(buffer, textWidth: textWidth, lineWidth: lineWidth, align: align, baseline: baseline)
        }

        // Returns false to stop.
        func handle(_ word: String, _ w: CGFloat, required: Bool, lastRequired: Bool) -> Bool {
            if lastRequired { spaceLeft = lineWidth }
            if w <= spaceLeft {
                buffer += word; textWidth += w; wc += 1
            }
            if required || w > spaceLeft {
                let lh = doc.lineHeight
                if height != nil, let ellipsis, doc.y + lh * 2 > maxY {
                    buffer = buffer.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
                    textWidth = wordWidth(buffer + ellipsis)
                    while !buffer.isEmpty && textWidth > lineWidth {
                        buffer = String(buffer.dropLast()).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
                        textWidth = wordWidth(buffer + ellipsis)
                    }
                    if textWidth <= lineWidth { buffer += ellipsis }
                    textWidth = wordWidth(buffer)
                }
                if required, w > spaceLeft {
                    emitLine()
                    buffer = word; textWidth = w; wc = 1
                }
                emitLine()
                if height != nil, doc.y + lh > maxY {
                    wc = 0; buffer = ""
                    return false
                }
                if required {
                    spaceLeft = lineWidth; buffer = ""; textWidth = 0; wc = 0
                } else {
                    spaceLeft = lineWidth - w; buffer = word; textWidth = w; wc = 1
                }
            } else {
                spaceLeft -= w
            }
            return true
        }

        var lastRequired = true
        outer: for (word, required) in Self.words(text) {
            var w = wordWidth(word)
            if w > lineWidth {
                // Chop a word longer than the line into pieces that fit.
                var rest = Array(word)
                var pieceLastRequired = lastRequired
                while !rest.isEmpty {
                    var l: Int
                    var mightGrow = false
                    if w > spaceLeft {
                        l = Int((spaceLeft / (w / CGFloat(rest.count))).rounded(.up))
                        l = min(max(l, 0), rest.count)
                        w = wordWidth(String(rest[0..<l]))
                        mightGrow = w <= spaceLeft && l < rest.count
                    } else {
                        l = rest.count
                    }
                    var mustShrink = w > spaceLeft && l > 0
                    while mustShrink || mightGrow {
                        if mustShrink {
                            l -= 1
                            w = wordWidth(String(rest[0..<l]))
                            mustShrink = w > spaceLeft && l > 0
                        } else {
                            l += 1
                            w = wordWidth(String(rest[0..<l]))
                            mustShrink = w > spaceLeft && l > 0
                            mightGrow = w <= spaceLeft && l < rest.count
                        }
                    }
                    if l == 0 && spaceLeft == lineWidth { l = 1; w = wordWidth(String(rest[0..<1])) }
                    let pieceRequired = required || l < rest.count
                    let ok = handle(String(rest[0..<l]), w, required: pieceRequired, lastRequired: pieceLastRequired)
                    pieceLastRequired = false
                    rest.removeFirst(l)
                    w = wordWidth(String(rest))
                    if !ok { break outer }
                }
            } else {
                if !handle(word, w, required: required, lastRequired: lastRequired) { break outer }
            }
            lastRequired = required
        }
        if wc > 0 { emitLine() }
        doc.x = startX
    }
}
