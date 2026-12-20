// Wiring rules and plain-language names for presets.

import Foundation

public struct Problem: Equatable, Hashable {
    public enum Level { case error, warning }
    public let level: Level
    public let text: String
}

extension Preset {
    /// Which coils are part of a complete circuit, using the official app's
    /// rule: with each coil running from its lower point to its higher point,
    /// a coil is live if it reaches Ground through coils ending where it
    /// starts, and reaches Output through coils starting where it ends.
    public func liveCoils(output: Int) -> [Bool] {
        let spans: [(Int, Int)?] = coils.map { c in
            guard c.on, c.a != c.b, c.a <= output, c.b <= output else { return nil }
            return (c.low, c.high)
        }
        func reach(_ k: Int, toGround: Bool, _ seen: inout Set<Int>) -> Bool {
            let s = spans[k]!
            if toGround ? s.0 == GC.ground : s.1 == output { return true }
            seen.insert(k)
            for i in spans.indices where !seen.contains(i) {
                guard let o = spans[i] else { continue }
                if toGround ? o.1 == s.0 : o.0 == s.1 {
                    if reach(i, toGround: toGround, &seen) { return true }
                }
            }
            return false
        }
        return spans.indices.map { k in
            guard spans[k] != nil else { return false }
            var s1 = Set<Int>(), s2 = Set<Int>()
            return reach(k, toGround: true, &s1) && reach(k, toGround: false, &s2)
        }
    }

    /// The preset as it will be written: coils that aren't live are switched off.
    public func pruned(output: Int) -> Preset {
        let live = liveCoils(output: output)
        var q = self
        for k in q.coils.indices where q.coils[k].on && !live[k] {
            q.coils[k].on = false
            q.coils[k].raw = nil
        }
        return q
    }

    /// Wiring problems on a given model. Errors block writing; warnings don't.
    public func problems(for t: InstrumentType) -> [Problem] {
        var out: [Problem] = []
        var active: [Int] = []
        for c in 0..<GC.maxCoils {
            let coil = coils[c]
            guard coil.on else { continue }
            if c >= t.coils.count {
                out.append(Problem(level: .warning, text: "Uses coil \(c + 1), which this instrument does not have."))
                continue
            }
            let name = t.coils[c]
            if coil.a == coil.b {
                out.append(Problem(level: .error, text: "\(name): both ends are on point \(coil.a), so it is shorted out."))
                continue
            }
            if coil.a > t.output || coil.b > t.output {
                out.append(Problem(level: .error, text: "\(name): uses a connection point beyond Output (point \(t.output)) for this instrument."))
                continue
            }
            active.append(c)
        }
        if active.isEmpty {
            if !piezo && !mute { out.append(Problem(level: .warning, text: "No pickups are on, so this preset is silent.")) }
            return out
        }
        let live = liveCoils(output: t.output)
        for c in active where !live[c] {
            out.append(Problem(level: .warning, text: "\(t.coils[c]) isn’t connected through from Ground to Output, so it’s greyed out and will be left off when you write (the official app does the same)."))
        }
        return out
    }

    struct Link { let c: Int; let rev: Bool }

    /// Splits a wiring into series chains from Ground to Output, which are in
    /// parallel with each other. nil for circuits that aren't simple
    /// series/parallel combinations.
    func chains(_ t: InstrumentType) -> [[Link]]? {
        let out = t.output
        let active = (0..<GC.maxCoils).filter { coils[$0].on }
        if active.contains(where: { $0 >= t.coils.count }) { return nil }
        var used = Set<Int>(), result: [[Link]] = []
        let starts = active.filter { coils[$0].a == GC.ground || coils[$0].b == GC.ground }
        for start in starts where !used.contains(start) {
            var node = GC.ground, coil = start, chain: [Link] = []
            while true {
                let k = coils[coil]
                used.insert(coil)
                let rev = k.a != node
                chain.append(Link(c: coil, rev: rev))
                node = rev ? k.a : k.b
                if node == out { break }
                if node == GC.ground { return nil }
                let next = active.filter { !used.contains($0) && (coils[$0].a == node || coils[$0].b == node) }
                let joined = active.filter { coils[$0].a == node || coils[$0].b == node }
                if next.count != 1 || joined.count != 2 { return nil }
                coil = next[0]
            }
            result.append(chain)
        }
        if active.contains(where: { !used.contains($0) }) { return nil }
        return result
    }

    static func humbucker(_ a: Int, _ b: Int, _ t: InstrumentType) -> String? {
        let hbs: [(Int, Int, String)] = t.coils.count == 5
            ? [(0, 1, "Bridge HB"), (3, 4, "Neck HB")]
            : [(0, 1, "Bridge HB"), (2, 3, "Neck HB")]
        return hbs.first { ($0.0 == a && $0.1 == b) || ($0.0 == b && $0.1 == a) }?.2
    }

    /// Plain-language name, e.g. "Bridge HB + Middle", "Neck HB (parallel)",
    /// with ↺ marking a reversed coil.
    public func summary(_ t: InstrumentType) -> String {
        if mute { return "Mute" }
        let names = t.shortCoilNames
        let active = (0..<GC.maxCoils).filter { coils[$0].on }
        if active.isEmpty { return piezo ? "Piezo" : "Silent" }
        func label(_ c: Int, _ rev: Bool) -> String { (c < names.count ? names[c] : "Coil \(c + 1)") + (rev ? " ↺" : "") }
        guard let chains = chains(t) else {
            return "Custom: " + active.map { label($0, coils[$0].a > coils[$0].b) }.joined(separator: ", ") + (piezo ? " + Piezo" : "")
        }
        func anyRev(_ ch: [Link]) -> Bool { ch.contains { $0.rev } }
        var parts: [String]
        if chains.count == 2, chains[0].count == 1, chains[1].count == 1, !anyRev(chains[0]), !anyRev(chains[1]),
           let hb = Preset.humbucker(chains[0][0].c, chains[1][0].c, t) {
            parts = [hb + " (parallel)"]
        } else {
            parts = chains.map { ch in
                if ch.count == 1 { return label(ch[0].c, ch[0].rev) }
                if ch.count == 2, !anyRev(ch), let hb = Preset.humbucker(ch[0].c, ch[1].c, t) { return hb }
                return ch.map { label($0.c, $0.rev) }.joined(separator: "–") + " series"
            }
        }
        if piezo { parts.append("Piezo") }
        return parts.joined(separator: " + ")
    }

    /// The official app's short notation: s = series, p = parallel, e.g.
    /// "1s2", "(1s2)p(4s5)". ' after a number marks a reversed coil (unofficial).
    public func notation(_ t: InstrumentType) -> String {
        if mute { return "MUTE" }
        if !coils.contains(where: { $0.on }) { return piezo ? "Piezo" : "—" }
        var txt = "?"
        if let chains = chains(t) {
            var parts = chains.map { ch in ch.map { "\($0.c + 1)" + ($0.rev ? "'" : "") }.sorted() }
            parts.sort { $0[0] < $1[0] }
            txt = parts.map { ch in
                let j = ch.joined(separator: "s")
                return ch.count > 1 && parts.count > 1 ? "(\(j))" : j
            }.joined(separator: "p")
        }
        return piezo ? txt + " + Piezo" : txt
    }

    /// Library presets are wired for Output = point 6. On a model whose
    /// output is another point (Majesty: 5), move the output connections
    /// there, as Ernie Ball's own Majesty presets do.
    public func adapted(to t: InstrumentType) -> Preset {
        let out = t.output
        if out == GC.defaultOutput { return self }
        let on = coils.filter { $0.on }
        if on.contains(where: { $0.a == out || $0.b == out }) { return self }
        var q = self
        for k in q.coils.indices where q.coils[k].on {
            if q.coils[k].a == GC.defaultOutput { q.coils[k].a = out }
            if q.coils[k].b == GC.defaultOutput { q.coils[k].b = out }
        }
        return q
    }
}
