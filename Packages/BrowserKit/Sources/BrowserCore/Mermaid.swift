import Foundation

/// Boxes with lines between them, read from and written as Mermaid code. Flowcharts and mind maps; other kinds of
/// Mermaid diagram aren't boxes with lines, so they give nil.
public struct BoxDiagram: Equatable, Sendable {
    public enum Look: String, Sendable { case box, rounded, circle, diamond, hexagon }
    public struct Box: Equatable, Sendable {
        public var text: String, look: Look
        public init(_ text: String, _ look: Look = .box) { self.text = text; self.look = look }
    }
    public struct Line: Equatable, Sendable {
        public var from: Int, to: Int, text: String, isDashed: Bool, hasHead: Bool
        public init(_ from: Int, _ to: Int, text: String = "", isDashed: Bool = false, hasHead: Bool = true) {
            self.from = from; self.to = to; self.text = text; self.isDashed = isDashed; self.hasHead = hasHead
        }
    }
    public var boxes: [Box], lines: [Line], isAcross: Bool
    public init(boxes: [Box], lines: [Line], isAcross: Bool = false) { self.boxes = boxes; self.lines = lines; self.isAcross = isAcross }

    public static let mostBoxes = 200

    // MARK: Reading

    public init?(mermaid code: String) {
        var rows = code.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
            .filter { let t = $0.trimmingCharacters(in: .whitespaces); return !t.isEmpty && !t.hasPrefix("%%") && !t.hasPrefix("```") }
        // Settings between two lines of dashes.
        if rows.first?.trimmingCharacters(in: .whitespaces) == "---", let end = rows.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) { rows.removeSubrange(0...end) }
        guard let first = rows.first?.trimmingCharacters(in: .whitespaces) else { return nil }
        let words = first.split(whereSeparator: { $0 == " " || $0 == ";" }).map(String.init)
        switch words.first {
        case "graph", "flowchart":
            self.init(boxes: [], lines: [], isAcross: words.count > 1 && ["LR", "RL"].contains(words[1]))
            // A quote mark in a label is written with a semicolon of its own.
            readFlow(rows.dropFirst().flatMap { $0.replacingOccurrences(of: "#quot;", with: "\u{1}").components(separatedBy: ";") })
        case "mindmap":
            self.init(boxes: [], lines: [], isAcross: true)
            readMindMap(Array(rows.dropFirst()))
        default: return nil
        }
        if boxes.isEmpty { return nil }
    }

    private mutating func readFlow(_ rows: [String]) {
        var ids: [String: Int] = [:]
        for row in rows {
            var s = Substring(row.trimmingCharacters(in: .whitespaces))
            let word = s.prefix { !$0.isWhitespace }
            if ["subgraph", "end", "style", "classDef", "class", "click", "linkStyle", "direction"].contains(word) { continue }
            var last = boxes(&s, &ids)
            while !last.isEmpty, let line = Self.arrow(&s) {
                let next = boxes(&s, &ids)
                for a in last { for b in next where a != b { lines.append(Line(a, b, text: line.text, isDashed: line.isDashed, hasHead: line.hasHead)) } }
                last = next
            }
        }
    }

    /// One, or several with & between them.
    private mutating func boxes(_ s: inout Substring, _ ids: inout [String: Int]) -> [Int] {
        var all: [Int] = []
        while true {
            Self.skip(&s)
            let name = String(s.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
            guard !name.isEmpty else { return all }
            s = s.dropFirst(name.count)
            let shape = Self.shape(&s)
            if let i = ids[name] { if let shape { boxes[i] = shape }; all.append(i) } else {
                guard boxes.count < Self.mostBoxes else { return all }
                ids[name] = boxes.count; all.append(boxes.count)
                boxes.append(shape ?? Box(name))
            }
            if s.hasPrefix(":::") { s = s.dropFirst(3).drop { $0.isLetter || $0.isNumber || $0 == "_" } }
            Self.skip(&s)
            guard s.hasPrefix("&") else { return all }
            s = s.dropFirst()
        }
    }

    private static func skip(_ s: inout Substring) { s = s.drop { $0.isWhitespace } }

    private static let shapes: [(String, String, Look)] = [("((", "))", .circle), ("([", "])", .rounded), ("[[", "]]", .box), ("[(", ")]", .rounded), ("{{", "}}", .hexagon),
                                                          ("[", "]", .box), ("(", ")", .rounded), ("{", "}", .diamond), (">", "]", .box)]
    private static func shape(_ s: inout Substring) -> Box? {
        for (open, close, look) in shapes where s.hasPrefix(open) {
            let rest = s.dropFirst(open.count)
            guard let end = rest.range(of: close) else { continue }
            s = rest[end.upperBound...]
            return Box(clean(rest[..<end.lowerBound]), look)
        }
        return nil
    }

    private static func clean(_ s: some StringProtocol) -> String {
        s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\"/\\`")).replacingOccurrences(of: "#quot;", with: "\"").replacingOccurrences(of: "\u{1}", with: "\"")
    }

    private static func arrow(_ s: inout Substring) -> (text: String, isDashed: Bool, hasHead: Bool)? {
        skip(&s)
        let parts = s.prefix { "-=.<>ox".contains($0) }
        guard parts.count >= 2, let c = parts.first, "-=<ox".contains(c) else { return nil }
        // "-- words -->": the words are between the two halves.
        s = s.dropFirst(parts.count)
        var text = "", all = String(parts)
        if !(all.hasSuffix(">") || all.hasSuffix("---") || all.hasSuffix("===") || all.hasSuffix("-.-") || all.hasSuffix("x") || all.hasSuffix("o")) {
            guard let end = s.range(of: "(-{2,}|={2,}|\\.+-)[>xo]?", options: .regularExpression) else { return nil }
            text = clean(s[..<end.lowerBound]); all += s[end]; s = s[end.upperBound...]
        }
        skip(&s)
        if s.hasPrefix("|"), let end = s.dropFirst().firstIndex(of: "|") { text = clean(s[s.index(after: s.startIndex)..<end]); s = s[s.index(after: end)...] }
        return (text, all.contains("."), all.hasSuffix(">"))
    }

    private mutating func readMindMap(_ rows: [String]) {
        var above: [(depth: Int, box: Int)] = []
        for row in rows.prefix(Self.mostBoxes) {
            let depth = row.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            var s = Substring(row.trimmingCharacters(in: .whitespaces))
            if s.hasPrefix(":::") || s.hasPrefix("::icon") { continue }
            let name = s.prefix { !"([{".contains($0) }, whole = s
            s = s.dropFirst(name.count)
            let box = Self.shape(&s) ?? Box(Self.clean(whole), .rounded)
            while let l = above.last, l.depth >= depth { above.removeLast() }
            boxes.append(box)
            if let l = above.last { lines.append(Line(l.box, boxes.count - 1, hasHead: false)) }
            above.append((depth, boxes.count - 1))
        }
    }

    // MARK: Writing

    public var mermaid: String {
        let marks: [Look: (String, String)] = [.box: ("[", "]"), .rounded: ("(", ")"), .circle: ("((", "))"), .diamond: ("{", "}"), .hexagon: ("{{", "}}")]
        func safe(_ s: String) -> String { s.replacingOccurrences(of: "\"", with: "#quot;").replacingOccurrences(of: "\n", with: "<br>") }
        var out = ["flowchart " + (isAcross ? "LR" : "TD")]
        for (i, b) in boxes.enumerated() { let m = marks[b.look]!; out.append("    n\(i)\(m.0)\"\(safe(b.text.isEmpty ? " " : b.text))\"\(m.1)") }
        for l in lines {
            let arrow = l.isDashed ? (l.hasHead ? "-.->" : "-.-") : (l.hasHead ? "-->" : "---")
            out.append("    n\(l.from) \(arrow)\(l.text.isEmpty ? "" : "|\"\(safe(l.text))\"|") n\(l.to)")
        }
        return out.joined(separator: "\n")
    }

    // MARK: Placing

    /// Where each box goes: in rows by how far it is from a start, each row centred. In a circle, a box counts once.
    public func places(width w: Double, height h: Double, gap: Double = 60) -> [(x: Double, y: Double)] {
        var level = [Int](repeating: -1, count: boxes.count)
        let into = Set(lines.map(\.to))
        var next = Dictionary(grouping: lines, by: \.from).mapValues { $0.map(\.to) }
        next = next.mapValues { $0.filter { boxes.indices.contains($0) } }
        func walk(from starts: [Int]) {
            var now = starts.filter { level[$0] < 0 }
            now.forEach { level[$0] = 0 }
            while !now.isEmpty {
                var then: [Int] = []
                for a in now { for b in next[a] ?? [] where level[b] < 0 { level[b] = level[a] + 1; then.append(b) } }
                now = then
            }
        }
        walk(from: boxes.indices.filter { !into.contains($0) })
        for i in boxes.indices where level[i] < 0 { walk(from: [i]) }
        var rows: [Int: [Int]] = [:]
        for i in boxes.indices { rows[level[i], default: []].append(i) }
        let along = isAcross ? h : w, down = isAcross ? w : h
        // A tree: each is in the middle of what comes from it, so no lines cross.
        let ins = Dictionary(grouping: lines, by: \.to).mapValues(\.count)
        if ins.values.allSatisfy({ $0 == 1 }), into.count < boxes.count, boxes.indices.allSatisfy({ into.contains($0) == (level[$0] > 0) }) {
            var out = [(x: Double, y: Double)](repeating: (0, 0), count: boxes.count), free = 0.0
            func set(_ i: Int) -> Double {
                let under = next[i] ?? []
                var a = free
                if under.isEmpty { free += along + gap / 3 } else { let all = under.map(set); a = (all[0] + all[all.count - 1]) / 2; free += under.count > 1 ? gap / 3 : 0 }
                let d = Double(level[i]) * (down + gap * 1.4)
                out[i] = isAcross ? (d, a) : (a, d)
                return a
            }
            for i in boxes.indices where level[i] == 0 { _ = set(i) }
            return out
        }
        var out = [(x: Double, y: Double)](repeating: (0, 0), count: boxes.count)
        for (l, row) in rows {
            let size = Double(row.count) * along + Double(row.count - 1) * gap / 2
            for (n, i) in row.enumerated() {
                let a = -size / 2 + Double(n) * (along + gap / 2), d = Double(l) * (down + gap * 1.4)
                out[i] = isAcross ? (d, a) : (a, d)
            }
        }
        return out
    }
}
