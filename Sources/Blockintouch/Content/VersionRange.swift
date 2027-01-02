// Version requirements as mods write them: Fabric's and Quilt's semantic version predicates, and
// Maven ranges from Forge and NeoForge. What can't be read answers nil, and counts as fitting.

import Foundation

/// A version such as "1.21.1", "26.4" or "1.21-rc.1".
struct MinecraftVersion: Comparable, Sendable {
    var numbers: [Int]
    /// Nil for a release. Empty sorts before every pre-release ("26.4-").
    var pre: [String]?

    /// Nil for what isn't numbers and dots, such as a snapshot "24w14a".
    init?(_ text: String) {
        var body = Substring(text.trimmingCharacters(in: .whitespaces))
        if let plus = body.firstIndex(of: "+") { body = body[..<plus] }
        var tail: Substring?
        if let dash = body.firstIndex(of: "-") {
            tail = body[body.index(after: dash)...]
            body = body[..<dash]
        }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false).map { part -> Int? in
            part.allSatisfy(\.isNumber) ? Int(part) : nil
        }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        numbers = parts.compactMap { $0 }
        pre = tail.map { $0.split(separator: ".").map(String.init) }
    }

    /// Minecraft's own names for pre-releases, the way Fabric writes them.
    static func normalized(_ id: String) -> String {
        var text = id
        for (pattern, replacement) in [(#"-pre-?(\d+)$"#, "-beta.$1"), (#" Pre-Release (\d+)$"#, "-beta.$1"),
                                       (#"-rc-?(\d+)$"#, "-rc.$1"), (#"-snapshot-(\d+)$"#, "-alpha.$1")] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text
    }

    func number(_ index: Int) -> Int { index < numbers.count ? numbers[index] : 0 }

    static func == (a: Self, b: Self) -> Bool { compare(a, b) == 0 }
    static func < (a: Self, b: Self) -> Bool { compare(a, b) < 0 }

    private static func compare(_ a: Self, _ b: Self) -> Int {
        for index in 0..<max(a.numbers.count, b.numbers.count) where a.number(index) != b.number(index) {
            return a.number(index) < b.number(index) ? -1 : 1
        }
        switch (a.pre, b.pre) {
        case (nil, nil): return 0
        case (nil, _): return 1
        case (_, nil): return -1
        case let (x?, y?):
            for (left, right) in zip(x, y) where left != right {
                switch (Int(left), Int(right)) {
                case let (m?, n?): return m < n ? -1 : 1
                case (_?, nil): return -1
                case (nil, _?): return 1
                default: return left < right ? -1 : 1
                }
            }
            return x.count == y.count ? 0 : x.count < y.count ? -1 : 1
        }
    }
}

enum VersionRange {
    // MARK: Fabric and Quilt

    /// Any one of `predicates` (a Fabric array means "or").
    static func fabric(_ predicates: [String], contains version: MinecraftVersion) -> Bool? {
        var unknown = false
        for predicate in predicates {
            switch fabric(predicate, contains: version) {
            case true?: return true
            case nil: unknown = true
            case false?: break
            }
        }
        return unknown ? nil : predicates.isEmpty
    }

    /// Space-separated conditions that must all hold: ">=1.20 <1.21", "~26.4-", "1.21.x", "*".
    static func fabric(_ predicate: String, contains version: MinecraftVersion) -> Bool? {
        var terms = predicate.split(whereSeparator: \.isWhitespace).map(String.init)
        // ">= 1.20": an operator on its own belongs to what follows
        var index = 0
        while index < terms.count - 1 {
            if [">=", "<=", ">", "<", "=", "~", "^"].contains(terms[index]) {
                terms[index] += terms.remove(at: index + 1)
            } else {
                index += 1
            }
        }
        var unknown = false
        for term in terms {
            switch holds(term, version) {
            case false?: return false
            case nil: unknown = true
            case true?: break
            }
        }
        return unknown ? nil : true
    }

    private static func holds(_ term: String, _ version: MinecraftVersion) -> Bool? {
        if term == "*" { return true }
        let operators = [">=", "<=", ">", "<", "=", "~", "^"]
        let sign = operators.first { term.hasPrefix($0) } ?? ""
        let text = String(term.dropFirst(sign.count))

        // "1.21.x": the numbers before the wildcard must be the same
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        if let wild = parts.firstIndex(where: { ["x", "X", "*"].contains($0) }) {
            guard sign.isEmpty || sign == "=" || sign == "~" || sign == "^",
                  parts[wild...].allSatisfy({ ["x", "X", "*"].contains($0) }) else { return nil }
            if wild == 0 { return true }
            guard let prefix = MinecraftVersion(parts[..<wild].joined(separator: ".")), prefix.pre == nil else { return nil }
            return (0..<wild).allSatisfy { version.number($0) == prefix.number($0) }
        }

        guard let wanted = MinecraftVersion(text) else { return nil }
        switch sign {
        case ">=": return version >= wanted
        case "<=": return version <= wanted
        case ">": return version > wanted
        case "<": return version < wanted
        // Fabric: ~ keeps major and minor, ^ keeps major
        case "~": return version >= wanted && version.number(0) == wanted.number(0) && version.number(1) == wanted.number(1)
        case "^": return version >= wanted && version.number(0) == wanted.number(0)
        default: return version == wanted
        }
    }

    // MARK: Maven

    /// "[1.20.1,1.21)", "[1.20,)", "[1.20.1]", several joined by commas. A bare version is only a wish.
    static func maven(_ range: String, contains version: MinecraftVersion) -> Bool? {
        var rest = Substring(range.filter { !$0.isWhitespace })
        if rest.isEmpty || rest == "*" { return true }
        guard rest.first == "[" || rest.first == "(" else { return MinecraftVersion(String(rest)) == nil ? nil : true }
        var found = false
        var unknown = false
        while !rest.isEmpty {
            guard let open = rest.first, open == "[" || open == "(",
                  let end = rest.firstIndex(where: { $0 == "]" || $0 == ")" }) else { return nil }
            let close = rest[end]
            let inside = rest[rest.index(after: rest.startIndex)..<end].split(separator: ",", omittingEmptySubsequences: false)
            rest = rest[rest.index(after: end)...]
            if rest.first == "," { rest = rest.dropFirst() }

            func bound(_ text: Substring) -> MinecraftVersion? { MinecraftVersion(String(text)) }
            if inside.count == 1 {
                guard open == "[", close == "]", let only = bound(inside[0]) else { return nil }
                if version == only { found = true }
            } else if inside.count == 2 {
                var fits = true
                if !inside[0].isEmpty {
                    guard let low = bound(inside[0]) else { unknown = true; continue }
                    fits = open == "[" ? version >= low : version > low
                }
                if !inside[1].isEmpty {
                    guard let high = bound(inside[1]) else { unknown = true; continue }
                    fits = fits && (close == "]" ? version <= high : version < high)
                }
                if fits { found = true }
            } else {
                return nil
            }
        }
        return found ? true : unknown ? nil : false
    }
}
