import Foundation

/// Sort keys for ordered lists ("fractional indexing"), as the server orders them: strings of `0-9A-Za-z`
/// compared byte by byte, ties broken by id (sync/PROTOCOL.md, "place").
///
/// `between(_:_:)` is a port of `generateKeyBetween` from the `fractional-indexing` JavaScript package (base 62),
/// so keys made here and keys made by any other client using that package interleave correctly.
public enum Position {
    static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    static let smallestInteger = "A" + String(repeating: "0", count: 26)

    public enum Failure: Error, Equatable { case invalidKey(String), outOfOrder, exhausted }

    /// A key that sorts after `a` and before `b`. Nil means the start or the end of the list.
    public static func between(_ a: String?, _ b: String?) throws -> String {
        if let a { try validate(a) }
        if let b { try validate(b) }
        if let a, let b, a >= b { throw Failure.outOfOrder }
        guard let a else {
            guard let b else { return "a0" }
            let ib = try integerPart(b)
            let fb = String(b.dropFirst(ib.count))
            if ib == smallestInteger { return ib + (try midpoint("", fb)) }
            if ib < b { return ib }
            guard let res = try decrement(ib) else { throw Failure.exhausted }
            return res
        }
        guard let b else {
            let ia = try integerPart(a)
            let fa = String(a.dropFirst(ia.count))
            if let i = try increment(ia) { return i }
            return ia + (try midpoint(fa, nil))
        }
        let ia = try integerPart(a), fa = String(a.dropFirst(ia.count))
        let ib = try integerPart(b), fb = String(b.dropFirst(ib.count))
        if ia == ib { return ia + (try midpoint(fa, fb)) }
        guard let i = try increment(ia) else { throw Failure.exhausted }
        if i < b { return i }
        return ia + (try midpoint(fa, nil))
    }

    /// `n` keys in order between `a` and `b` (`generateNKeysBetween`).
    public static func between(_ a: String?, _ b: String?, count n: Int) throws -> [String] {
        if n <= 0 { return [] }
        if n == 1 { return [try between(a, b)] }
        if b == nil {
            var c = try between(a, b)
            var out = [c]
            for _ in 0..<(n - 1) { c = try between(c, b); out.append(c) }
            return out
        }
        if a == nil {
            var c = try between(a, b)
            var out = [c]
            for _ in 0..<(n - 1) { c = try between(a, c); out.append(c) }
            return out.reversed()
        }
        let mid = n / 2
        let c = try between(a, b)
        return try between(a, c, count: mid) + [c] + between(c, b, count: n - mid - 1)
    }

    /// Whether `key` is a key this scheme can work with (other clients could send anything of `0-9A-Za-z`).
    public static func isValid(_ key: String) -> Bool { (try? validate(key)) != nil }

    /// Keys for a list in the order given, keeping every key in `existing` that still sorts in that order (the
    /// longest run of them that is strictly increasing) and making new keys only for the rest. Moving one item
    /// therefore changes only that item's key.
    public static func keys(for ids: [String], existing: [String: String]) -> [String: String] {
        // Keys that can be kept: valid ones only.
        let candidates: [String?] = ids.map { id in existing[id].flatMap { isValid($0) ? $0 : nil } }
        let keep = longestIncreasing(candidates)
        var out: [String: String] = [:]
        var i = 0
        while i < ids.count {
            if keep.contains(i) { out[ids[i]] = candidates[i]!; i += 1; continue }
            // A run of items that need new keys, between the kept keys either side.
            var j = i
            while j < ids.count, !keep.contains(j) { j += 1 }
            let lower = i > 0 ? out[ids[i - 1]] : nil
            let upper = j < ids.count ? candidates[j] : nil
            let made = (try? between(lower, upper, count: j - i)) ?? fallback(lower, upper, count: j - i)
            for (k, key) in made.enumerated() { out[ids[i + k]] = key }
            i = j
        }
        return out
    }

    /// The order a list of keyed items sorts in: by key, then by id.
    public static func sorted<T>(_ items: [T], key: (T) -> String, id: (T) -> String) -> [T] {
        items.sorted { (key($0), id($0)) < (key($1), id($1)) }
    }

    // MARK: Internals (as in the JavaScript package)

    /// Indexes of the longest strictly increasing run of non-nil keys.
    static func longestIncreasing(_ keys: [String?]) -> Set<Int> {
        var tails: [Int] = []              // index into keys of the smallest tail for each length
        var previous = Array(repeating: -1, count: keys.count)
        for (i, key) in keys.enumerated() {
            guard let key else { continue }
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if keys[tails[mid]]! < key { lo = mid + 1 } else { hi = mid }
            }
            // An equal key ties with one already kept: the earlier item keeps it.
            if lo < tails.count, keys[tails[lo]]! == key { continue }
            if lo > 0 { previous[i] = tails[lo - 1] }
            if lo == tails.count { tails.append(i) } else { tails[lo] = i }
        }
        var out = Set<Int>()
        var k = tails.last ?? -1
        while k >= 0 { out.insert(k); k = previous[k] }
        return out
    }

    /// Told whenever `fallback` has to be used, which should never happen with keys made by this scheme.
    nonisolated(unsafe) public static var onFallback: (@Sendable (String) -> Void)? = { print("Position: \($0)") }

    /// When keys can't be made between the neighbours (which only keys written by something else could cause),
    /// make them after the lower one, or before the upper one, and keep only what still sorts inside both bounds.
    /// Whatever happens it is reported loudly: the run may then sort at the end of its list.
    static func fallback(_ lower: String?, _ upper: String?, count: Int) -> [String] {
        onFallback?("couldn't make \(count) keys between \(lower ?? "start") and \(upper ?? "end")")
        let after = lower.flatMap { try? between($0, nil, count: count) }
        if let after, upper == nil || after.allSatisfy({ $0 < upper! }) { return after }
        let before = upper.flatMap { try? between(nil, $0, count: count) }
        if let before, lower == nil || before.allSatisfy({ $0 > lower! }) { return before }
        return (try? between(lower.flatMap { isValid($0) ? $0 : nil }, nil, count: count)) ?? (try? between(nil, nil, count: count)) ?? []
    }

    static func validate(_ key: String) throws {
        guard !key.isEmpty, key.allSatisfy({ digits.contains($0) }) else { throw Failure.invalidKey(key) }
        if key == smallestInteger { throw Failure.invalidKey(key) }
        let i = try integerPart(key)
        let f = key.dropFirst(i.count)
        if f.last == digits[0] { throw Failure.invalidKey(key) }
    }

    static func integerLength(_ head: Character) throws -> Int {
        guard let v = head.asciiValue else { throw Failure.invalidKey(String(head)) }
        if v >= 97, v <= 122 { return Int(v) - 97 + 2 }
        if v >= 65, v <= 90 { return 90 - Int(v) + 2 }
        throw Failure.invalidKey(String(head))
    }

    static func integerPart(_ key: String) throws -> String {
        guard let head = key.first else { throw Failure.invalidKey(key) }
        let n = try integerLength(head)
        guard n <= key.count else { throw Failure.invalidKey(key) }
        return String(key.prefix(n))
    }

    static func validateInteger(_ x: String) throws {
        guard let head = x.first, x.count == (try integerLength(head)) else { throw Failure.invalidKey(x) }
    }

    static func index(_ c: Character) -> Int { digits.firstIndex(of: c) ?? 0 }

    static func midpoint(_ a: String, _ b: String?) throws -> String {
        let zero = digits[0]
        if let b, a >= b { throw Failure.outOfOrder }
        if a.last == zero || b?.last == zero { throw Failure.invalidKey(a) }
        let ac = Array(a)
        if let b {
            let bc = Array(b)
            var n = 0
            while n < bc.count, (n < ac.count ? ac[n] : zero) == bc[n] { n += 1 }
            if n > 0 {
                return String(bc.prefix(n)) + (try midpoint(String(ac.dropFirst(n)), String(bc.dropFirst(n))))
            }
        }
        let digitA = ac.first.map(index) ?? 0
        let digitB = b.flatMap { $0.first.map(index) } ?? digits.count
        if digitB - digitA > 1 {
            // Math.round(0.5 * (a + b)), which rounds halves up.
            let mid = Int((0.5 * Double(digitA + digitB)).rounded(.toNearestOrAwayFromZero))
            return String(digits[mid])
        }
        if let b, b.count > 1 { return String(b.prefix(1)) }
        return String(digits[digitA]) + (try midpoint(String(ac.dropFirst()), nil))
    }

    static func increment(_ x: String) throws -> String? {
        try validateInteger(x)
        var chars = Array(x)
        let head = chars.removeFirst()
        var digs = chars
        var carry = true
        var i = digs.count - 1
        while carry, i >= 0 {
            let d = index(digs[i]) + 1
            if d == digits.count { digs[i] = digits[0] } else { digs[i] = digits[d]; carry = false }
            i -= 1
        }
        if carry {
            if head == "Z" { return "a" + String(digits[0]) }
            if head == "z" { return nil }
            let h = Character(UnicodeScalar(head.asciiValue! + 1))
            if h > "a" { digs.append(digits[0]) } else { digs.removeLast() }
            return String(h) + String(digs)
        }
        return String(head) + String(digs)
    }

    static func decrement(_ x: String) throws -> String? {
        try validateInteger(x)
        var chars = Array(x)
        let head = chars.removeFirst()
        var digs = chars
        var borrow = true
        var i = digs.count - 1
        while borrow, i >= 0 {
            let d = index(digs[i]) - 1
            if d == -1 { digs[i] = digits[digits.count - 1] } else { digs[i] = digits[d]; borrow = false }
            i -= 1
        }
        if borrow {
            if head == "a" { return "Z" + String(digits[digits.count - 1]) }
            if head == "A" { return nil }
            let h = Character(UnicodeScalar(head.asciiValue! - 1))
            if h < "Z" { digs.append(digits[digits.count - 1]) } else { digs.removeLast() }
            return String(h) + String(digs)
        }
        return String(head) + String(digs)
    }
}
