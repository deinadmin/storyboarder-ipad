import Foundation
import CoreGraphics
import ImageIO
import StoryboardKit

/// What goes into a PDF: the project title (script projects) and its scenes in order.
public struct PDFProject: Sendable {
    public struct Scene: Sendable {
        /// The scene heading, or the storyboard's file name for a plain project.
        public var title: String
        public var file: ProjectFile
        public var store: ProjectStore

        public init(title: String, file: ProjectFile, store: ProjectStore) {
            self.title = title
            self.file = file
            self.store = store
        }
    }

    public var title: String?
    public var scenes: [Scene]
    /// The name exports are saved under (desktop `getExportFilename`): the script's for a
    /// multi-scene script, the storyboard's otherwise.
    public var baseName: String

    public init(title: String?, scenes: [Scene], baseName: String) {
        self.title = title
        self.scenes = scenes
        self.baseName = baseName
    }
}

/// Desktop Storyboarder's "Print or Export to PDF" (`exporters/pdf/generate.js`), drawn with
/// Core Graphics: the same page geometry, grid, header, board cells, borders and footer.
public enum PDFExporter {
    struct Page {
        var index: Int
        var scene: Int
        var boards: Range<Int>
    }

    /// Desktop `groupByPage`: pages never mix scenes.
    static func pages(_ project: PDFProject, boardsPerPage: Int) -> [Page] {
        var pages: [Page] = []
        for (s, scene) in project.scenes.enumerated() {
            var start = 0
            while start < scene.file.boards.count {
                let end = min(start + boardsPerPage, scene.file.boards.count)
                pages.append(Page(index: pages.count, scene: s, boards: start..<end))
                start = end
            }
        }
        return pages
    }

    public static func pageCount(_ project: PDFProject, config: PDFExportConfig) -> Int {
        pages(project, boardsPerPage: config.boardsPerPage).count
    }

    /// Renders the PDF. `pages` limits it to some page indices (the preview draws one).
    public static func generate(_ project: PDFProject, config: PDFExportConfig,
                                pages range: ClosedRange<Int>? = nil, date: Date = .now) -> Data {
        var project = project
        for i in project.scenes.indices { Timing.renumber(&project.scenes[i].file) }

        let data = NSMutableData()
        let size = config.pageSize
        var mediaBox = CGRect(origin: .zero, size: size)
        let info: [CFString: Any] = [
            kCGPDFContextTitle: project.title ?? project.scenes.first?.title ?? "",
            kCGPDFContextCreator: "Storyboarder",
        ]
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary) else { return Data() }

        let all = pages(project, boardsPerPage: config.boardsPerPage)
        let selected = range.map { r in all.filter { r.contains($0.index) } } ?? all
        for page in selected {
            ctx.beginPDFPage([kCGPDFContextMediaBox: NSData(bytes: &mediaBox, length: MemoryLayout<CGRect>.size)] as CFDictionary)
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            let doc = PDFTextDocument(ctx: ctx, pageSize: size, margin: 22)
            draw(page, total: all.count, project: project, config: config, doc: doc, date: date)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    // MARK: Page

    private static func draw(_ page: Page, total: Int, project: PDFProject, config cfg: PDFExportConfig,
                             doc: PDFTextDocument, date: Date) {
        let scene = project.scenes[page.scene]
        let margin: CGFloat = 22
        let pg = CGRect(x: margin, y: margin, width: doc.pageSize.width - 2 * margin, height: doc.pageSize.height - 2 * margin)

        let header = CGRect(x: pg.minX, y: pg.minY, width: pg.width, height: pg.height / 12)
        var footer = CGRect(x: pg.minX, y: pg.minY, width: pg.width, height: pg.height / 24)
        var grid = pg
        grid.size.height = pg.height - header.height - footer.height
        grid.origin.y = header.minY + header.height
        footer.origin.y = grid.minY + grid.height

        let boards = scene.file.boards
        let stats = HeaderStats(
            boards: boards.count,
            shots: boards.enumerated().filter { $0.offset == 0 || $0.element.newShot }.count,
            sceneDuration: boards.map { $0.time + scene.file.playbackDuration(of: $0) }.max() ?? 0,
            aspectRatio: scene.file.aspectRatio,
            date: date)
        drawHeader(doc, rect: header, project: project.title, scene: scene.title, stats: stats,
                   page: page.index, total: total, cfg: cfg)
        if !cfg.hideWatermark { drawFooter(doc, rect: footer) }

        let columns = CGFloat(cfg.columns), rows = CGFloat(cfg.rows)
        var template = CGRect(origin: grid.origin, size: CGSize(width: grid.width / columns, height: grid.height / rows))

        // Center the grid on what the boards actually take up (desktop's "very HACKY" sums).
        let imageSize = boardFileImageSize(scene.file.aspectRatio)
        if cfg.direction == .column {
            var boardSize = CGSize(width: template.width - rowBoardMargin, height: template.height - 10)
            boardSize = fit(imageSize, CGSize(width: boardSize.width, height: boardSize.height * 0.6))
            let drawingWidth = template.width * (columns - 1) + boardSize.width
            template.origin.x += (grid.width - drawingWidth) / 2
        } else {
            let boardWidth = template.width - 10
            let drawingWidth = template.width * (columns - 1) + boardWidth
            template.origin.x += (grid.width - drawingWidth) / 2
        }

        for (n, b) in page.boards.enumerated() {
            let board = boards[b]
            let i, j: Int
            if cfg.direction == .row {
                i = n / cfg.rows; j = n % cfg.rows
            } else {
                i = n % cfg.columns; j = n / cfg.columns
            }
            let cell = CGRect(x: template.minX + template.width * CGFloat(i), y: template.minY + template.height * CGFloat(j),
                              width: template.width, height: template.height)
            let image = posterframe(board, scene: scene)
            if cfg.direction == .column {
                drawBoardColumn(doc, rect: cell, container: template, board: board, file: scene.file, image: image, cfg: cfg)
            } else {
                drawBoardRow(doc, rect: cell, board: board, file: scene.file, image: image, cfg: cfg)
                let border = CGRect(x: cell.minX + 1, y: cell.minY, width: cell.width - 10, height: cell.height)
                drawBoardBordersRow(doc, n: n, j: j, lastBoardIndex: page.boards.count - 1, rect: border, cfg: cfg)
            }
        }
    }

    // MARK: Header and footer

    struct HeaderStats {
        var boards: Int
        var shots: Int
        var sceneDuration: Double
        var aspectRatio: Double
        var date: Date
    }

    private static func drawHeader(_ doc: PDFTextDocument, rect: CGRect, project: String?, scene: String,
                                   stats: HeaderStats, page: Int, total: Int, cfg: PDFExportConfig) {
        let between: CGFloat = 0.25
        let separator = " / "

        // Project and scene titles, on one line sitting on pos.y + 20.
        doc.x = rect.minX
        doc.y = rect.minY + 20
        doc.fontSize = 20
        if let project {
            doc.face = .thin
            doc.continuedText(project + " / ", baseline: .bottom)
        }
        doc.face = .bold
        doc.continuedText(scene, baseline: .bottom)
        doc.x = rect.minX
        // (A full line down, then .moveUp(): back on the title line.)
        doc.fontSize = 7
        doc.face = .thin
        doc.moveDown(between)

        // Stats.
        doc.fontSize = 6
        doc.opacity = 0.8
        var entries: [(String, String)] = []
        if cfg.header.stats.boards { entries.append(("Boards", "\(stats.boards)")) }
        if cfg.header.stats.shots { entries.append(("Shots", "\(stats.shots)")) }
        if cfg.header.stats.sceneDuration { entries.append(("Duration", formatMsecs(stats.sceneDuration))) }
        if cfg.header.stats.aspectRatio { entries.append(("Aspect Ratio", humanizeAspectRatio(stats.aspectRatio))) }
        for (index, (name, value)) in entries.enumerated() {
            doc.face = .thin
            doc.continuedText("\(name) ")
            doc.face = .regular
            doc.continuedText(value)
            doc.face = .thin
            if index < entries.count - 1 { doc.continuedText(separator) }
        }
        if !entries.isEmpty {
            doc.x = rect.minX
            doc.moveDown()
        }
        if cfg.header.stats.dateExported {
            if !entries.isEmpty { doc.moveDown(between) }
            doc.face = .thin
            doc.continuedText("DRAFT ")
            doc.face = .regular
            doc.continuedText(formatDate(stats.date).uppercased())
            doc.x = rect.minX
            doc.moveDown()
        }
        doc.opacity = 1

        // Pagination.
        doc.face = .thin
        doc.fontSize = 7
        doc.text("\(page + 1) / \(total)", x: rect.minX, y: rect.minY, width: rect.width, align: .right)
    }

    static let watermark = "Storyboarder by \\\\ wonder unit"

    private static func drawFooter(_ doc: PDFTextDocument, rect: CGRect) {
        doc.face = .thin
        doc.fontSize = 8
        doc.opacity = 0.6
        doc.text(watermark, x: rect.minX, y: rect.minY + rect.height, width: rect.width, height: rect.height,
                 align: .right, baseline: .alphabetic)
        doc.opacity = 1
    }

    // MARK: Boards

    static let rowBoardMargin: CGFloat = 15
    static let ellipses = "[…]"

    /// "Place Text: Below".
    private static func drawBoardColumn(_ doc: PDFTextDocument, rect: CGRect, container: CGRect, board: Board,
                                        file: ProjectFile, image: CGImage?, cfg: PDFExportConfig) {
        let minimal = cfg.boardBorderStyle == .minimal
        let borderLineWidth: CGFloat = 0.1
        let ctx = doc.ctx
        let textSize = CGFloat(cfg.boardTextSize)

        var inner = rect
        inner.size.width -= rowBoardMargin
        inner.size.height -= 10

        // At most 60% of the height for the image.
        var imageR = inner
        imageR.size = fit(boardFileImageSize(file.aspectRatio), CGSize(width: inner.width, height: inner.height * 0.6))
        inner.size.width = imageR.width
        let remainingH = inner.height - imageR.height

        // Upper: 30% of what's left, at most three lines of text size.
        var upperR = inner
        upperR.size.height = min(textSize * 3, remainingH * 0.3)
        if !minimal { upperR = upperR.insetBy(dx: 5, dy: 0) }
        var lowerR = inner
        lowerR.size.height = remainingH - upperR.height

        upperR.origin.y = inner.minY
        imageR.origin.y = upperR.minY + upperR.height
        lowerR.origin.y = imageR.minY + imageR.height
        lowerR = lowerR.insetBy(dx: 3, dy: 3)

        drawImageOrPlaceholder(doc, image: image, rect: imageR, textSize: textSize)

        if board.newShot {
            var marker = minimal ? imageR : inner
            marker.size.width = 2
            marker.origin.x -= 2
            fillAndStroke(ctx, marker, lineWidth: borderLineWidth)
        }

        // Upper: shot number left, time right.
        let upperY = minimal ? upperR.minY + upperR.height * 0.875 : upperR.minY + upperR.height * 0.5
        let upperBaseline: PDFTextDocument.Baseline = minimal ? .bottom : .middle
        doc.fontSize = textSize
        if cfg.enableShotNumber {
            doc.face = board.newShot ? .bold : .thin
            doc.text(board.shot, x: upperR.minX, y: upperY, baseline: upperBaseline)
            doc.face = .thin
        }
        if cfg.boardTimeDisplay != .none {
            let time = cfg.boardTimeDisplay == .sceneTime ? formatMsecs(board.time) : formatMsecs(file.duration(of: board))
            doc.fontSize = textSize - 1
            doc.text(time, x: upperR.minX, y: upperY, width: upperR.width, align: .right, baseline: upperBaseline)
            doc.fontSize = textSize
        }

        // Lower: dialogue, action, notes.
        let entries: [(String, PDFFace)?] = [
            cfg.enableDialogue && !board.dialogue.isEmpty ? (board.dialogue, .bold) : nil,
            cfg.enableAction && !board.action.isEmpty ? (board.action, .regular) : nil,
            cfg.enableNotes && !board.notes.isEmpty ? (board.notes, .thin) : nil,
        ]
        ctx.saveGState()
        if minimal {
            // One centered field, as wide as the cell, rounded up to whole lines and "M"s.
            var field = CGRect(x: lowerR.minX + lowerR.width / 2, y: lowerR.minY,
                               width: container.width - 10, height: lowerR.height + 5)
            field.origin.x -= field.width / 2
            doc.fontSize = textSize
            doc.face = .thin
            doc.x = field.minX
            doc.y = field.minY
            let tw = doc.widthOfString("M"), th = doc.heightOfString("M")
            field.size.width = (field.width / tw).rounded(.up) * tw
            field.size.height = (field.height / th).rounded(.up) * th
            for case let (text, face)? in entries {
                let entryR = CGRect(x: doc.x, y: doc.y, width: field.width,
                                    height: max(0, field.height - (doc.y - field.minY)))
                ctx.saveGState()
                ctx.clip(to: entryR)
                doc.face = face
                doc.text(text, width: entryR.width, height: entryR.height, align: .center)
                doc.face = .thin
                ctx.restoreGState()
            }
        } else {
            ctx.clip(to: lowerR)
            for (e, entry) in entries.enumerated() {
                var cell = lowerR
                cell.size.height /= CGFloat(entries.count)
                cell.origin.y += cell.height * CGFloat(e)
                guard let (text, face) = entry else { continue }
                doc.face = face
                doc.fontSize = textSize
                doc.text(text, x: cell.minX, y: cell.minY, width: cell.width, height: cell.height, ellipsis: ellipses)
                doc.face = .thin
            }
        }
        ctx.restoreGState()

        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.setLineWidth(borderLineWidth)
        if !minimal { ctx.stroke(inner) }
        ctx.stroke(imageR)
    }

    /// "Place Text: Right".
    private static func drawBoardRow(_ doc: PDFTextDocument, rect: CGRect, board: Board, file: ProjectFile,
                                     image: CGImage?, cfg: PDFExportConfig) {
        let ctx = doc.ctx
        let imageBorderSize: CGFloat = 1
        let borderLineWidth: CGFloat = 0.1
        let textSize = CGFloat(cfg.boardTextSize)

        var inner = rect
        inner.size.width -= 10

        var imageR = inner.insetBy(dx: imageBorderSize, dy: imageBorderSize)
        // At most 3/5 of the row's width, leaving room for text on both sides.
        imageR.size = fit(boardFileImageSize(file.aspectRatio), CGSize(width: imageR.width * 0.6, height: imageR.height))

        var cellA = inner
        cellA.size.width = min(textSize * 4, cellA.width * 0.1) - 1
        imageR.origin.x += cellA.width + 1
        let imageB = imageR.insetBy(dx: -imageBorderSize, dy: -imageBorderSize)

        var cellB = inner
        cellB.origin.x = imageR.minX + imageR.width + 1
        cellB.size.width -= cellA.width + 1 + imageR.width + 1

        let cellAinner = cellA.insetBy(dx: 5, dy: 5)
        var cellBinner = cellB.insetBy(dx: 5, dy: 5)
        cellBinner.size.width += 5

        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(imageB)
        drawImageOrPlaceholder(doc, image: image, rect: imageR, textSize: textSize)

        if board.newShot {
            var marker = inner
            marker.size.width = 2
            marker.origin.x -= 1 + borderLineWidth
            fillAndStroke(ctx, marker, lineWidth: borderLineWidth)
        }

        doc.fontSize = textSize
        if cfg.enableShotNumber {
            doc.face = board.newShot ? .bold : .thin
            doc.text(board.shot, x: cellAinner.minX, y: cellAinner.minY)
            doc.face = .thin
        }

        struct Entry { var text: String; var face: PDFFace; var right = false; var size: CGFloat? = nil }
        var entries: [Entry] = []
        if cfg.enableDialogue { entries.append(Entry(text: board.dialogue, face: .bold)) }
        if cfg.enableAction { entries.append(Entry(text: board.action, face: .regular)) }
        if cfg.enableNotes { entries.append(Entry(text: board.notes, face: .thin)) }
        switch cfg.boardTimeDisplay {
        case .duration: entries.append(Entry(text: formatMsecs(file.duration(of: board)), face: .thin, right: true, size: textSize - 1))
        case .sceneTime: entries.append(Entry(text: formatMsecs(board.time), face: .thin, right: true, size: textSize - 1))
        case .none: break
        }

        let narrowTimeWidth = textSize * 4
        let hasNarrowTime = entries.contains { $0.right } && entries.count > 1
        var containerR = cellBinner
        if hasNarrowTime { containerR.size.width -= narrowTimeWidth }
        var rects: [CGRect] = []
        var xpos: CGFloat = 0
        for e in entries.indices {
            var r = containerR
            if e == entries.count - 1 && hasNarrowTime {
                r.size.width = narrowTimeWidth
            } else {
                r.size.width = containerR.width / CGFloat(entries.count - (hasNarrowTime ? 1 : 0))
            }
            r.origin.x = containerR.minX + xpos
            xpos += r.width
            r.size.width -= 5   // right-side margin
            rects.append(r)
        }

        for (e, entry) in entries.enumerated() {
            var textR = rects[e]
            textR.size.height += 5   // let text reach the bottom edge
            if !entry.text.isEmpty {
                ctx.saveGState()
                ctx.clip(to: textR)
                doc.face = entry.face
                doc.fontSize = entry.size ?? textSize
                doc.text(entry.text, x: textR.minX, y: textR.minY, width: textR.width, height: textR.height,
                         align: entry.right ? .right : .left, ellipsis: ellipses)
                doc.face = .thin
                doc.fontSize = textSize
                ctx.restoreGState()
            }
            if cfg.boardBorderStyle != .minimal, e != entries.count - 1 {
                var borderR = rects[e]
                borderR.origin.y = cellB.minY
                borderR.size.height = cellB.height
                borderR.origin.x += 2.5
                ctx.saveGState()
                ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.25))
                ctx.setLineWidth(borderLineWidth)
                ctx.move(to: CGPoint(x: borderR.maxX, y: borderR.minY))
                ctx.addLine(to: CGPoint(x: borderR.maxX, y: borderR.maxY))
                ctx.strokePath()
                ctx.restoreGState()
            }
        }
    }

    private static func drawBoardBordersRow(_ doc: PDFTextDocument, n: Int, j: Int, lastBoardIndex: Int,
                                            rect: CGRect, cfg: PDFExportConfig) {
        guard cfg.boardBorderStyle != .minimal else { return }
        let ctx = doc.ctx
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.25))
        ctx.setLineWidth(0.1)
        func line(_ a: CGPoint, _ b: CGPoint) {
            ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
        }
        let first = j == 0
        let last = j == cfg.rows - 1 || n == lastBoardIndex
        if first { line(CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)) }
        if last { line(CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)) }
        line(CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY))
        line(CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.minX, y: rect.maxY))
        ctx.restoreGState()
    }

    private static func fillAndStroke(_ ctx: CGContext, _ rect: CGRect, lineWidth: CGFloat) {
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.setLineWidth(lineWidth)
        ctx.addRect(rect)
        ctx.drawPath(using: .fillStroke)
    }

    // MARK: Images

    /// The board's posterframe JPEG, embedded as is; boards without one (never saved by
    /// desktop) are flattened from their layers instead of showing desktop's red error box.
    static func posterframe(_ board: Board, scene: PDFProject.Scene) -> CGImage? {
        let name = Filenames.posterframe(boardURL: board.url)
        if scene.store.exists(name), let provider = CGDataProvider(url: scene.store.imageURL(name) as CFURL),
           let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            return image
        }
        return BoardRenderer.flatten(board: board, store: scene.store, aspectRatio: scene.file.aspectRatio, maxPixel: 1800)
    }

    private static func drawImageOrPlaceholder(_ doc: PDFTextDocument, image: CGImage?, rect: CGRect, textSize: CGFloat) {
        let ctx = doc.ctx
        if let image {
            // pdfkit `fit`: scaled to fit, top-left aligned.
            let s = fit(CGSize(width: image.width, height: image.height), rect.size)
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.minY + s.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(origin: .zero, size: s))
            ctx.restoreGState()
        } else {
            let warning = "Error: Missing Posterframe"
            ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            ctx.fill(rect)
            doc.fontSize = textSize
            doc.face = .thin
            doc.text(warning, x: rect.minX, y: rect.minY + (rect.height - doc.heightOfString(warning)) / 2,
                     width: rect.width, align: .center)
        }
    }

    // MARK: Helpers

    static func fit(_ image: CGSize, _ space: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0 else { return .zero }
        return space.width / space.height > image.width / image.height
            ? CGSize(width: image.width * space.height / image.height, height: space.height)
            : CGSize(width: space.width, height: image.height * space.width / image.width)
    }

    static func boardFileImageSize(_ aspectRatio: Double) -> CGSize {
        aspectRatio >= 1 ? CGSize(width: 900 * aspectRatio, height: 900) : CGSize(width: 900, height: 900 / aspectRatio)
    }

    /// Desktop `format-msecs.js`: rounded seconds, "m:ss" or "h:mm:ss".
    public static func formatMsecs(_ msecs: Double) -> String {
        let t = Int((max(0, msecs) / 1000).rounded(.toNearestOrAwayFromZero))
        let h = t / 3600, m = (t / 60) % 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func humanizeAspectRatio(_ ratio: Double) -> String {
        let key = String(format: "%.3f", ratio)
        let names = ["2.390": "2.39:1", "2.000": "2.00:1", "1.850": "1.85:1", "1.778": "16:9",
                     "0.563": "9:16", "1.000": "1:1", "1.334": "4:3"]
        return names[key] ?? key
    }

    /// moment's "D MMM YYYY".
    static func formatDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM yyyy"
        return f.string(from: date)
    }

    /// Desktop `getExportFilename`: "<name> YYYY-MM-DD hh.mm.ss.pdf" (12-hour clock, as moment's hh).
    public static func exportFilename(_ project: PDFProject, date: Date = .now) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd hh.mm.ss"
        return "\(project.baseName) \(f.string(from: date)).pdf"
    }
}
