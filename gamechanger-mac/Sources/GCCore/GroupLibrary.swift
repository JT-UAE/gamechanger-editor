// Saved groups: songs (or any group) taken out of the cue list and kept to
// add back later, plus the playhead folding groups it leaves.

import Foundation

extension CueTree {
    /// When the playhead moves from `old` to item `new`, folds the groups that
    /// held the old cue but don't hold the new one. Returns true if anything changed.
    @discardableResult
    public static func foldLeft(from old: Cue.ID?, to new: Int, in cues: inout [Cue]) -> Bool {
        guard let old, let o = cues.firstIndex(where: { $0.id == old }), cues.indices.contains(new) else { return false }
        let keep = Set(ancestors(of: new, in: cues))
        var changed = false
        for g in ancestors(of: o, in: cues) where !keep.contains(g) && !cues[g].collapsed {
            cues[g].collapsed = true
            changed = true
        }
        return changed
    }

    // MARK: where drops land

    /// Dropped on the bottom edge of item i (or "added after" it): inside an
    /// open group as its first item; inside a folded group as its last (its
    /// cues are hidden, so the drop lands after them); otherwise straight
    /// after it, in the same group. nil = the end of the list.
    public static func slot(after i: Int?, in cues: [Cue]) -> (index: Int, parent: UUID?) {
        guard let i, cues.indices.contains(i) else { return (cues.count, nil) }
        let c = cues[i]
        if c.isGroup { return c.collapsed ? (subtreeEnd(i, in: cues), c.id) : (i + 1, c.id) }
        return (i + 1, c.parent)
    }

    /// Dropped on the top edge of item i: just before it, in its group.
    public static func slot(before i: Int, in cues: [Cue]) -> (index: Int, parent: UUID?) {
        cues.indices.contains(i) ? (i, cues[i].parent) : (cues.count, nil)
    }

    /// Dropped on the middle of item i: a group takes it at its end; a cue
    /// gets it straight after.
    public static func slot(onto i: Int, in cues: [Cue]) -> (index: Int, parent: UUID?) {
        guard cues.indices.contains(i) else { return (cues.count, nil) }
        return cues[i].isGroup ? (subtreeEnd(i, in: cues), cues[i].id) : slot(after: i, in: cues)
    }

    /// Group i and everything inside it, as a stand-alone list: the group
    /// comes first and is at the top level.
    public static func extract(_ i: Int, from cues: [Cue]) -> [Cue] {
        var out = Array(cues[i..<subtreeEnd(i, in: cues)])
        out[0].parent = nil
        return out
    }

    /// Puts a saved group into the list at `index`, inside `parent`.
    ///
    /// The cues keep their ids if none of them is in the list already (so
    /// taking the same song out again updates its saved copy); otherwise they
    /// get new ones. Cue numbers already used in the list are replaced with a
    /// number between the cues either side, or left blank if none fits.
    /// Returns the inserted group's index range.
    @discardableResult
    public static func insert(saved: [Cue], at index: Int, parent: UUID?, in cues: inout [Cue]) -> Range<Int> {
        var items = saved
        guard !items.isEmpty else { return index..<index }
        let existing = Set(cues.map(\.id))
        if items.contains(where: { existing.contains($0.id) }) {
            var map: [UUID: UUID] = [:]
            for k in items.indices { let n = UUID(); map[items[k].id] = n; items[k].id = n }
            for k in items.indices { items[k].parent = items[k].parent.flatMap { map[$0] } }
        }
        items[0].parent = parent
        let at = min(max(index, 0), cues.count)
        cues.insert(contentsOf: items, at: at)
        let range = at..<(at + items.count)

        // Numbers: a cue in the new block whose number is used outside it, or
        // earlier in it, gets a new one between its neighbours.
        let after = cues[range.upperBound...].first { !$0.isGroup && !$0.number.isEmpty }?.number
        for k in range where !cues[k].number.trimmingCharacters(in: .whitespaces).isEmpty {
            let clash = cues.indices.contains { j in
                (j < k || !range.contains(j)) && j != k && CueNumbers.same(cues[j].number, cues[k].number)
            }
            guard clash else { continue }
            if cues[k].isGroup { cues[k].number = ""; continue }
            let prev = cues[..<k].last { !$0.isGroup && !$0.number.isEmpty }?.number
            cues[k].number = ""
            cues[k].number = CueNumbers.between(prev, after, avoiding: cues) ?? ""
        }
        repair(&cues)
        return range
    }
}

extension CueNumbers {
    /// A number between two cue numbers (halfway, then finer), or the next
    /// whole number when there's nothing after. Nil if none fits.
    public static func between(_ a: String?, _ b: String?, avoiding cues: [Cue]) -> String? {
        let lo = Double(a ?? "0") ?? 0
        let used = { (s: String) in cues.contains { same($0.number, s) } }
        func text(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(format: "%g", x) }
        guard let b else {
            var n = lo.rounded(.down) + 1
            while used(text(n)) { n += 1 }
            return text(n)
        }
        guard let hi = Double(b), hi > lo else { return nil }
        // Whole numbers first, then tenths, then hundredths.
        for step in [1.0, 0.1, 0.01] {
            var x = (lo / step).rounded(.down) * step + step
            while x < hi - step / 2 {
                if !used(text(x)) { return text(x) }
                x += step
            }
        }
        return nil
    }
}

/// The groups kept out of the cue list, saved beside it.
public struct SavedGroupsFile: Codable {
    public var format = "gamechanger-saved-groups"
    public var version = 1
    /// Each entry is a group followed by everything inside it.
    public var groups: [[Cue]]

    public init(groups: [[Cue]]) { self.groups = groups }

    public static func parse(_ data: Data) throws -> SavedGroupsFile {
        var f = try JSONDecoder().decode(SavedGroupsFile.self, from: data)
        guard f.format == "gamechanger-saved-groups" else { throw GCError.message("This file is not a list of saved groups.") }
        f.groups = f.groups.compactMap { g in
            guard var g = Optional(g), g.first?.isGroup == true else { return nil }
            g[0].parent = nil
            CueTree.repair(&g)
            // Anything that fell out of the group on repair is dropped.
            return Array(g[0..<CueTree.subtreeEnd(0, in: g)])
        }
        return f
    }

    public func json() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    /// Adds imported groups to a library. A group already there (same id,
    /// e.g. exported from this Mac earlier) is replaced by the imported copy;
    /// the rest are added at the end. Cue ids clashing with another saved
    /// group are renewed so every group stays separate.
    public static func merge(_ incoming: [[Cue]], into library: [[Cue]]) -> (groups: [[Cue]], added: Int, replaced: Int) {
        var out = library, added = 0, replaced = 0
        for g in incoming {
            guard let head = g.first?.id else { continue }
            if let k = out.firstIndex(where: { $0.first?.id == head }) {
                out[k] = g; replaced += 1
            } else {
                let taken = Set(out.flatMap { $0.map(\.id) })
                var g = g
                if g.contains(where: { taken.contains($0.id) }) {
                    var map: [UUID: UUID] = [:]
                    for i in g.indices { let n = UUID(); map[g[i].id] = n; g[i].id = n }
                    for i in g.indices { g[i].parent = g[i].parent.flatMap { map[$0] } }
                }
                out.append(g); added += 1
            }
        }
        return (out, added, replaced)
    }
}
