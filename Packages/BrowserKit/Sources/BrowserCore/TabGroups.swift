import Foundation

/// Sorting tabs into groups without a model: by site, for sites with several tabs.
public enum TabGroups {
    public static func bySite(_ hosts: [String?], atLeast: Int = 2) -> [(site: String, indices: [Int])] {
        var order: [String] = [], groups: [String: [Int]] = [:]
        for (i, host) in hosts.enumerated() {
            guard let host, !host.isEmpty else { continue }
            if groups[host] == nil { order.append(host) }
            groups[host, default: []].append(i)
        }
        return order.compactMap { site in groups[site].flatMap { $0.count >= atLeast ? (site, $0) : nil } }
    }

    /// A model's answer made safe: each tab once, only ones that exist, groups of two or more, short names.
    public static func checked(_ groups: [(name: String, indices: [Int])], count: Int) -> [(name: String, indices: [Int])] {
        var used = Set<Int>()
        return groups.compactMap { g in
            let name = String(g.name.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).replacingOccurrences(of: "\n", with: " ").prefix(32))
            let mine = g.indices.filter { (0..<count).contains($0) && !used.contains($0) }.reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
            guard !name.isEmpty, mine.count >= 2 else { return nil }
            used.formUnion(mine)
            return (name, mine)
        }
    }
}
