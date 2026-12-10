import Foundation

/// A port of the Fountain tokenizer desktop Storyboarder uses (fountain-js 0.1.10), so scripts
/// split into the same scenes, with the same IDs and timings, on both.
public enum Fountain {
    public struct Token: Sendable, Hashable {
        public enum Kind: String, Sendable {
            case title, credit, author, authors, format, source, notes, draftDate = "draft_date", date, contact, copyright
            case sceneHeading = "scene_heading", centered, transition, character, parenthetical, dialogue
            case dialogueBegin = "dialogue_begin", dialogueEnd = "dialogue_end"
            case dualDialogueBegin = "dual_dialogue_begin", dualDialogueEnd = "dual_dialogue_end"
            case section, synopsis, note, pageBreak = "page_break", lineBreak = "line_break", action
        }
        public var kind: Kind
        public var text: String = ""
        public var sceneNumber: String?
        public var depth = 0
        public var page = 1
    }

    // MARK: Regexes (same patterns as fountain.js)

    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: o)
    }

    nonisolated(unsafe) private static let titlePage = re(#"^((?:title|credit|author[s]?|format|source|notes|draft date|date|contact|copyright|Title|Credit|Author[s]?|Format|Source|Notes|Draft date|Draft Date|Date|Contact|Copyright)\:)"#, .anchorsMatchLines)
    nonisolated(unsafe) static let sceneHeading = re(#"^((?:\*{0,3}_?)?(?:(?:int|ext|est|i\/e)[. ]).+)|^(?:\.(?!\.+))(.+)"#, .caseInsensitive)
    nonisolated(unsafe) static let sceneNumber = re(#"( *#(.+)# *)"#)
    nonisolated(unsafe) private static let transition = re(#"^((?:FADE (?:TO BLACK|OUT)|CUT TO BLACK)\.|.+ TO\:)|^(?:> *)(.+)"#)
    nonisolated(unsafe) private static let dialogue = re(#"^([A-Z*_]+[0-9A-Z (._\-'’,)]*)(\^?)?(?:\n(?!\n+))([\s\S]+)"#)
    nonisolated(unsafe) private static let parenthetical = re(#"^(\(.+\))$"#)
    nonisolated(unsafe) private static let centered = re(#"^(?:> *)(.+)(?: *<)(\n.+)*"#)
    nonisolated(unsafe) private static let section = re(#"^(#+)(?: *)(.*)"#)
    nonisolated(unsafe) private static let synopsis = re(#"^(?:\=(?!\=+) *)(.*)"#)
    nonisolated(unsafe) private static let note = re(#"^(?:\[{2}(?!\[+))(.+)(?:\]{2}(?!\[+))$"#)
    nonisolated(unsafe) private static let noteInline = re(#"(?:\[{2}(?!\[+))([\s\S]+?)(?:\]{2}(?!\[+))"#)
    nonisolated(unsafe) private static let boneyard = re(#"\/\*[\s\S]*?\*\/|([^:]|^)\/\/.*$"#, .anchorsMatchLines)
    nonisolated(unsafe) private static let pageBreak = re(#"^\={3,}$"#)
    nonisolated(unsafe) private static let lineBreak = re(#"^ {2}$"#)
    nonisolated(unsafe) private static let splitter = re(#"\n{2,}"#)
    nonisolated(unsafe) private static let whitespacer = re(#"^\t+|^ {3,}"#, .anchorsMatchLines)
    nonisolated(unsafe) private static let emphasis = re(#"(\*{1,3}|_)(?=\S)(.+?)(?<=\S)\1"#)

    // MARK: Tokenizing

    public static func tokenize(_ script: String) -> [Token] {
        var src = replace(boneyard, in: script, with: "")
        src = src.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        src = cleaned(src)
        src = replace(whitespacer, in: src, with: "")
        let blocks = split(src, by: splitter)

        var tokens: [Token] = []
        var dual = false
        // fountain-js walks the blocks bottom-up (dual dialogue depends on it), then reverses.
        for line in blocks.reversed() {
            if let m = first(titlePage, line) , m.range.location != NSNotFound {
                let marked = replace(titlePage, in: line, with: "\n$1")
                for part in split(marked, by: splitter).reversed() {
                    let pieces = cleaned(part).components(separatedBy: ":")
                    guard pieces.count > 1 else { continue }
                    let key = pieces[0].trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "_")
                    let value = pieces[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if let kind = Token.Kind(rawValue: key) { tokens.append(Token(kind: kind, text: value)) }
                }
                continue
            }
            if let m = first(sceneHeading, line) {
                var text = group(m, 1, line) ?? group(m, 2, line) ?? ""
                if !text.hasSuffix("  ") || text.count < 2 {
                    var number: String?
                    if let n = first(sceneNumber, text) {
                        number = group(n, 2, text)
                        text = replace(sceneNumber, in: text, with: "")
                    }
                    tokens.append(Token(kind: .sceneHeading, text: text, sceneNumber: number))
                }
                continue
            }
            if let m = first(centered, line) {
                let t = (group(m, 0, line) ?? "").replacingOccurrences(of: ">", with: "").replacingOccurrences(of: "<", with: "")
                tokens.append(Token(kind: .centered, text: t))
                continue
            }
            if let m = first(transition, line) {
                tokens.append(Token(kind: .transition, text: group(m, 1, line) ?? group(m, 2, line) ?? ""))
                continue
            }
            if let m = first(dialogue, line), let name = group(m, 1, line), !name.hasSuffix("  ") {
                let isDual = !(group(m, 2, line) ?? "").isEmpty
                if isDual { tokens.append(Token(kind: .dualDialogueEnd)) }
                tokens.append(Token(kind: .dialogueEnd))
                let body = group(m, 3, line) ?? ""
                for part in splitKeepingParentheticals(body).reversed() where !part.isEmpty {
                    tokens.append(Token(kind: first(parenthetical, part) != nil ? .parenthetical : .dialogue, text: part))
                }
                tokens.append(Token(kind: .character, text: name.trimmingCharacters(in: .whitespaces)))
                tokens.append(Token(kind: .dialogueBegin))
                if dual { tokens.append(Token(kind: .dualDialogueBegin)) }
                dual = isDual
                continue
            }
            if let m = first(section, line) {
                tokens.append(Token(kind: .section, text: group(m, 2, line) ?? "", depth: (group(m, 1, line) ?? "").count))
                continue
            }
            if let m = first(synopsis, line) {
                tokens.append(Token(kind: .synopsis, text: group(m, 1, line) ?? ""))
                continue
            }
            if let m = first(note, line) {
                tokens.append(Token(kind: .note, text: group(m, 1, line) ?? ""))
                continue
            }
            if first(pageBreak, line) != nil { tokens.append(Token(kind: .pageBreak)); continue }
            if first(lineBreak, line) != nil { tokens.append(Token(kind: .lineBreak)); continue }
            tokens.append(Token(kind: .action, text: line))
        }
        tokens.reverse()
        for i in tokens.indices { tokens[i].text = plain(tokens[i].text) }
        paginate(&tokens)
        return tokens
    }

    /// Inline markup removed: notes, emphasis markers and escapes. Line breaks stay.
    public static func plain(_ s: String) -> String {
        var t = replace(noteInline, in: s, with: "")
        t = t.replacingOccurrences(of: "\\*", with: "\u{1}").replacingOccurrences(of: "\\_", with: "\u{2}")
        for _ in 0..<3 { t = replace(emphasis, in: t, with: "$2") }
        return t.replacingOccurrences(of: "\u{1}", with: "*").replacingOccurrences(of: "\u{2}", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Scene IDs

    /// Appends `#<n>-<uid>#` to every scene heading without a scene number, like desktop.
    /// Storyboards are matched to scenes by these IDs, so they must be written back to the file.
    public static func insertSceneIDs(_ script: String, uid: () -> String = { UID.make() }) -> (script: String, added: Bool) {
        var lines = script.components(separatedBy: "\n")
        var count = 0
        var added = false
        for i in lines.indices {
            let line = lines[i]
            guard let m = first(sceneHeading, line) else { continue }
            count += 1
            let text = group(m, 1, line) ?? group(m, 2, line) ?? ""
            guard !text.hasSuffix("  ") else { continue }
            if first(sceneNumber, text) == nil {
                let hasCR = line.hasSuffix("\r")
                let body = hasCR ? String(line.dropLast()) : line
                lines[i] = body + " #\(count)-\(uid())#" + (hasCR ? "\r" : "")
                added = true
            }
        }
        return (lines.joined(separator: "\n"), added)
    }

    /// What changed when a new version of a script replaced the old one.
    public struct SceneIDMerge: Sendable, Equatable {
        /// Scenes that still carry their scene ID.
        public var kept: Int
        /// Scenes without an ID, matched to an earlier scene by their heading.
        public var matched: Int
        /// Scenes that are new to the script.
        public var added: Int
        /// Earlier scenes that are no longer in the script. Their storyboards stay on disk.
        public var removed: Int
    }

    /// Whether a script has any scene headings (INT., EXT., …) at all.
    public static func containsSceneHeadings(_ script: String) -> Bool { !sceneHeadings(script).isEmpty }

    /// A scene heading in a script: its line, its heading text normalized for matching, and its
    /// scene number (`3-K7Q2X`) if it has one.
    static func sceneHeadings(_ script: String) -> [(line: Int, key: String, id: String?)] {
        var result: [(Int, String, String?)] = []
        for (i, line) in script.components(separatedBy: "\n").enumerated() {
            guard let m = first(sceneHeading, line) else { continue }
            var text = group(m, 1, line) ?? group(m, 2, line) ?? ""
            if text.hasSuffix("\r") { text.removeLast() }
            guard !text.hasSuffix("  ") else { continue }
            var id: String?
            if let n = first(sceneNumber, text) {
                id = group(n, 2, text)
                text = replace(sceneNumber, in: text, with: "")
            }
            let key = text.uppercased()
                .replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "_", with: "")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            result.append((i, key, id))
        }
        return result
    }

    /// Gives a new version of a script the scene IDs of the old one, so every scene keeps its
    /// storyboards. Headings that already carry an ID keep it. A heading without one takes the ID
    /// of the next unclaimed earlier scene with the same heading, in script order (a script
    /// re-exported from an editor that dropped the IDs). Everything else gets a new ID.
    public static func mergeSceneIDs(_ script: String, previous: String,
                                     uid: () -> String = { UID.make() }) -> (script: String, merge: SceneIDMerge) {
        let oldHeads = sceneHeadings(previous).filter { $0.id != nil }
        let oldIDs = Set(oldHeads.compactMap(\.id))
        let newHeads = sceneHeadings(script)
        let claimed = Set(newHeads.compactMap(\.id))
        var pool = oldHeads.filter { !claimed.contains($0.id!) }
        var lines = script.components(separatedBy: "\n")
        var kept = 0, matched = 0
        for h in newHeads {
            if let id = h.id {
                if oldIDs.contains(id) { kept += 1 }
                continue
            }
            guard let j = pool.firstIndex(where: { $0.key == h.key }) else { continue }
            let line = lines[h.line]
            let hasCR = line.hasSuffix("\r")
            lines[h.line] = (hasCR ? String(line.dropLast()) : line) + " #\(pool[j].id!)#" + (hasCR ? "\r" : "")
            pool.remove(at: j)
            matched += 1
        }
        let result = insertSceneIDs(lines.joined(separator: "\n"), uid: uid).script
        let finalIDs = sceneHeadings(result).compactMap(\.id)
        let added = finalIDs.filter { !oldIDs.contains($0) }.count
        let removed = oldIDs.subtracting(finalIDs).count
        return (result, SceneIDMerge(kept: kept, matched: matched, added: added, removed: removed))
    }

    // MARK: Pagination (fountain-data-parser.js)

    private static func paginate(_ tokens: inout [Token]) {
        var page = 0, line = 0, req = 0
        var inDialogue = false
        for i in tokens.indices {
            let t = tokens[i]
            if !inDialogue { req = 0 }
            switch t.kind {
            case .sceneHeading: req += 3
            case .action: req += linesFor(t.text, width: 63) + 1
            case .dialogueBegin, .dualDialogueBegin: inDialogue = true
            case .character, .parenthetical: req += 1
            case .dialogue: req += linesFor(t.text, width: 35)
            case .dialogueEnd, .dualDialogueEnd: req += 1; inDialogue = false
            case .centered, .transition: req += 2
            default: break
            }
            if !inDialogue {
                if line + req < 55 {
                    line += req
                } else {
                    page += 1
                    line = req
                    switch t.kind {
                    case .sceneHeading, .action, .centered, .transition, .dialogueEnd, .dualDialogueEnd: line -= 1
                    default: break
                    }
                }
            }
            tokens[i].page = page + 1
        }
    }

    private static func linesFor(_ text: String, width: Int) -> Int {
        guard !text.isEmpty else { return 0 }
        var lines = 0, cursor = 0
        for word in text.replacingOccurrences(of: "\n", with: " <br /> ").split(separator: " ", omittingEmptySubsequences: false) {
            if word.contains("/>") { lines += 1; cursor = word.count - 1 }
            else if word.contains("<br") { cursor = 0 }
            else if cursor + word.count < width { cursor += word.count + 1 }
            else { lines += 1; cursor = word.count + 1 }
        }
        return lines + 1
    }

    // MARK: Regex helpers

    private static func first(_ r: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }

    private static func group(_ m: NSTextCheckingResult, _ i: Int, _ s: String) -> String? {
        guard i < m.numberOfRanges, let r = Range(m.range(at: i), in: s) else { return nil }
        return String(s[r])
    }

    private static func replace(_ r: NSRegularExpression, in s: String, with template: String) -> String {
        r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    private static func split(_ s: String, by r: NSRegularExpression) -> [String] {
        var parts: [String] = []
        var start = s.startIndex
        for m in r.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let range = Range(m.range, in: s) else { continue }
            parts.append(String(s[start..<range.lowerBound]))
            start = range.upperBound
        }
        parts.append(String(s[start...]))
        return parts
    }

    /// `/^\n+|\n+$/` without the g flag: strips leading newlines, or trailing ones if there are none.
    private static func cleaned(_ s: String) -> String {
        if s.hasPrefix("\n") { return String(s.drop { $0 == "\n" }) }
        var t = s
        while t.hasSuffix("\n") { t.removeLast() }
        return t
    }

    /// `split(/(\(.+\))(?:\n+)/)`: dialogue lines with parentheticals kept as their own parts.
    private static func splitKeepingParentheticals(_ s: String) -> [String] {
        let r = re(#"(\(.+\))(?:\n+)"#)
        var parts: [String] = []
        var start = s.startIndex
        for m in r.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let whole = Range(m.range, in: s), let paren = Range(m.range(at: 1), in: s) else { continue }
            parts.append(String(s[start..<whole.lowerBound]))
            parts.append(String(s[paren]))
            start = whole.upperBound
        }
        parts.append(String(s[start...]))
        return parts
    }
}
