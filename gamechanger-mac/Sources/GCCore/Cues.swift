// Cue list: an ordered list of pickup settings, fired by GO / BACK / jump,
// from the app, keys and pedals, MIDI, MIDI Show Control or OSC.

import Foundation

// MARK: - Cues

public struct Cue: Identifiable, Equatable, Hashable, Codable {
    public var id = UUID()
    /// Free text so "12.5" and "4A" work, as in QLab and lighting desks.
    public var number: String
    public var name: String
    /// 16-byte preset code (hex).
    public var code: String
    public var note: String = ""
    /// The preset ID it came from (library number), if any. Sent with the
    /// audition command.
    public var presetID: Int?
    /// A group holds the cues after it whose `parent` chain leads to it, like
    /// a QLab group cue. It has no preset of its own: firing it fires its
    /// first cue.
    public var isGroup = false
    /// The group this cue is inside (nil = top level).
    public var parent: UUID?
    /// For groups: folded up, so its cues are hidden in the list.
    public var collapsed = false

    public init(number: String, name: String, code: String, note: String = "", presetID: Int? = nil) {
        self.number = number; self.name = name; self.code = code.lowercased(); self.note = note; self.presetID = presetID
    }

    public static func group(number: String = "", name: String = "Group", parent: UUID? = nil) -> Cue {
        var g = Cue(number: number, name: name, code: "")
        g.isGroup = true
        g.parent = parent
        return g
    }

    // Lists saved before groups existed have none of the group keys.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        number = try c.decodeIfPresent(String.self, forKey: .number) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        code = (try c.decodeIfPresent(String.self, forKey: .code) ?? "").lowercased()
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        presetID = try c.decodeIfPresent(Int.self, forKey: .presetID)
        isGroup = try c.decodeIfPresent(Bool.self, forKey: .isGroup) ?? false
        parent = try c.decodeIfPresent(UUID.self, forKey: .parent)
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
    }
}

/// Group structure for a flat cue list. The list is stored in playing order;
/// everything inside a group comes straight after it.
public enum CueTree {
    /// True if `cue` is inside the group with id `group`, at any depth.
    public static func isInside(_ cue: Cue, _ group: UUID, parents: [UUID: UUID]) -> Bool {
        var p = cue.parent
        var guardCount = 0
        while let x = p, guardCount < 64 {
            if x == group { return true }
            p = parents[x]; guardCount += 1
        }
        return false
    }

    public static func parentMap(_ cues: [Cue]) -> [UUID: UUID] {
        var m: [UUID: UUID] = [:]
        for c in cues { if let p = c.parent { m[c.id] = p } }
        return m
    }

    public static func depth(of i: Int, in cues: [Cue]) -> Int {
        let ids = Dictionary(uniqueKeysWithValues: cues.map { ($0.id, $0) })
        var d = 0, p = cues[i].parent
        while let x = p, d < 64 { d += 1; p = ids[x]?.parent }
        return d
    }

    /// The index just past the last cue inside item i (i + 1 for a plain cue).
    public static func subtreeEnd(_ i: Int, in cues: [Cue]) -> Int {
        guard cues[i].isGroup else { return i + 1 }
        let parents = parentMap(cues)
        var j = i + 1
        while j < cues.count, isInside(cues[j], cues[i].id, parents: parents) { j += 1 }
        return j
    }

    /// Indexes of the playable (non-group) cues, in playing order.
    public static func playable(_ cues: [Cue]) -> [Int] {
        cues.indices.filter { !cues[$0].isGroup }
    }

    /// Indexes of the rows to show: everything except the inside of folded groups.
    public static func visible(_ cues: [Cue]) -> [Int] {
        var out: [Int] = []
        var i = 0
        while i < cues.count {
            out.append(i)
            i = cues[i].isGroup && cues[i].collapsed ? subtreeEnd(i, in: cues) : i + 1
        }
        return out
    }

    /// The first playable cue inside item i (item i itself if it's a cue).
    public static func firstPlayable(in i: Int, of cues: [Cue]) -> Int? {
        (i..<subtreeEnd(i, in: cues)).first { !cues[$0].isGroup }
    }

    /// Indexes of the groups that contain item i, outermost first.
    public static func ancestors(of i: Int, in cues: [Cue]) -> [Int] {
        let index = Dictionary(uniqueKeysWithValues: cues.enumerated().map { ($1.id, $0) })
        var out: [Int] = [], p = cues[i].parent
        while let x = p, let k = index[x], out.count < 64 { out.insert(k, at: 0); p = cues[k].parent }
        return out
    }

    /// Unfolds every group that contains item i, so it shows in the list.
    /// Returns true if anything changed.
    @discardableResult
    public static func reveal(_ i: Int, in cues: inout [Cue]) -> Bool {
        var changed = false
        for g in ancestors(of: i, in: cues) where cues[g].collapsed {
            cues[g].collapsed = false
            changed = true
        }
        return changed
    }

    /// Makes the structure valid: every cue's parent is a group that is still
    /// open at that point in the list; anything else moves to the top level.
    public static func repair(_ cues: inout [Cue]) {
        var stack: [UUID] = []
        for i in cues.indices {
            if let p = cues[i].parent, let k = stack.lastIndex(of: p) {
                stack.removeSubrange((k + 1)...)
            } else {
                cues[i].parent = nil
                stack.removeAll()
            }
            if cues[i].isGroup { stack.append(cues[i].id) } else { cues[i].collapsed = false }
        }
    }

    /// The whole items (with their contents) that `ids` names, outermost only.
    public static func blocks(_ ids: Set<UUID>, in cues: [Cue]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 0
        while i < cues.count {
            if ids.contains(cues[i].id) {
                let e = subtreeEnd(i, in: cues)
                out.append(i..<e); i = e
            } else { i += 1 }
        }
        return out
    }

    /// Moves the named items (and everything inside them) so they start at
    /// `index` (an index into the list as it is now) inside group `parent`.
    /// Moving a group into itself does nothing.
    @discardableResult
    public static func move(_ ids: Set<UUID>, to index: Int, parent: UUID?, in cues: inout [Cue]) -> Bool {
        let bs = blocks(ids, in: cues)
        guard !bs.isEmpty else { return false }
        let moving = Set(bs.flatMap { $0 }.map { cues[$0].id })
        if let parent, moving.contains(parent) { return false }
        let heads = Set(bs.map { cues[$0.lowerBound].id })
        var taken: [Cue] = []
        var rest: [Cue] = []
        var at = index
        for (i, c) in cues.enumerated() {
            if moving.contains(c.id) {
                var c = c
                if heads.contains(c.id) { c.parent = parent }
                taken.append(c)
                if i < index { at -= 1 }
            } else { rest.append(c) }
        }
        rest.insert(contentsOf: taken, at: min(max(at, 0), rest.count))
        repair(&rest)
        let changed = rest.map(\.id) != cues.map(\.id) || rest.map(\.parent) != cues.map(\.parent)
        cues = rest
        return changed
    }

    /// Puts the named items into a new group, placed where the first of them was.
    public static func group(_ ids: Set<UUID>, into g: Cue, in cues: inout [Cue]) {
        var g = g
        g.isGroup = true
        let bs = blocks(ids, in: cues)
        let at = bs.first?.lowerBound ?? cues.count
        g.parent = bs.first.map { cues[$0.lowerBound].parent } ?? g.parent
        cues.insert(g, at: at)
        move(ids, to: at + 1, parent: g.id, in: &cues)
    }

    /// A drag-reorder in the list as shown: `offsets` are visible rows, `dest`
    /// the visible row they're dropped before. The moved items join the group
    /// of the row above the drop. Dropped under a group heading they go inside
    /// it: first if it's open, last if it's folded (its cues are hidden, so
    /// the drop lands after them).
    @discardableResult
    public static func moveRows(_ offsets: IndexSet, to dest: Int, in cues: inout [Cue]) -> Bool {
        let vis = visible(cues)
        let ids = Set(offsets.filter { $0 < vis.count }.map { cues[vis[$0]].id })
        let index = dest < vis.count ? vis[dest] : cues.count
        var parent: UUID? = nil
        if dest > 0 {
            let above = cues[vis[dest - 1]]
            parent = above.isGroup ? above.id : above.parent
        }
        return move(ids, to: index, parent: parent, in: &cues)
    }

    /// The group just above item i at the same level, if there is one.
    public static func groupAbove(_ i: Int, in cues: [Cue]) -> Int? {
        guard let k = cues[..<i].lastIndex(where: { $0.parent == cues[i].parent }), cues[k].isGroup else { return nil }
        return k
    }

    /// Moves item i into the group just above it, at the end.
    @discardableResult
    public static func moveIntoGroupAbove(_ id: UUID, in cues: inout [Cue]) -> Bool {
        guard let i = cues.firstIndex(where: { $0.id == id }), let g = groupAbove(i, in: cues) else { return false }
        return move([id], to: subtreeEnd(g, in: cues), parent: cues[g].id, in: &cues)
    }

    /// Removes a group, keeping its cues where they are, one level up.
    public static func ungroup(_ id: UUID, in cues: inout [Cue]) {
        guard let i = cues.firstIndex(where: { $0.id == id && $0.isGroup }) else { return }
        let up = cues[i].parent
        for k in cues.indices where cues[k].parent == id { cues[k].parent = up }
        cues.remove(at: i)
        repair(&cues)
    }
}

public struct CueListFile: Codable {
    public var format = "gamechanger-cue-list"
    public var version = 1
    public var instrumentType: Int
    public var cues: [Cue]

    public init(instrumentType: Int, cues: [Cue]) { self.instrumentType = instrumentType; self.cues = cues }

    public static func parse(_ data: Data) throws -> CueListFile {
        let f = try JSONDecoder().decode(CueListFile.self, from: data)
        guard f.format == "gamechanger-cue-list" else { throw GCError.message("This file is not a Game Changer cue list.") }
        for c in f.cues where !c.isGroup && (try? Preset(hex: c.code)) == nil {
            throw GCError.message("Cue \(c.number) has a preset code that isn’t 16 bytes.")
        }
        var f2 = f
        CueTree.repair(&f2.cues)
        return f2
    }

    public func json() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }
}

public enum CueNumbers {
    /// Cue numbers match if the text matches, or if both are numbers with
    /// the same value ("5" and "5.0").
    public static func same(_ a: String, _ b: String) -> Bool {
        let x = a.trimmingCharacters(in: .whitespaces), y = b.trimmingCharacters(in: .whitespaces)
        if x.caseInsensitiveCompare(y) == .orderedSame { return true }
        if let dx = Double(x), let dy = Double(y) { return dx == dy }
        return false
    }

    public static func index(of number: String, in cues: [Cue]) -> Int? {
        cues.firstIndex { same($0.number, number) }
    }

    /// The next whole number after the highest numeric cue number.
    public static func next(after cues: [Cue]) -> String {
        let top = cues.compactMap { Double($0.number) }.max() ?? 0
        return String(Int(top.rounded(.down)) + 1)
    }
}

// MARK: - Commands

public enum CueCommand: Equatable {
    case go
    case back
    /// Jump to and fire the cue with this number.
    case cue(String)
    /// Jump to and fire the cue at this position (0-based), e.g. from Program Change.
    case position(Int)
    /// Send this preset code straight to the guitar (not part of the list).
    case preset(String)
}

public struct Trigger: Equatable {
    public let command: CueCommand
    /// Human-readable description of what arrived, for the status line and log.
    public let source: String
}

// MARK: - MIDI

/// How a number arriving over MIDI (a Program Change, or the value of the
/// "select" CC) picks a cue.
public enum CueSelectMode: String, Codable, CaseIterable, Equatable {
    /// 0 = the first cue in the list, 1 = the second, …
    case position
    /// 0 = cue number 1, 1 = cue number 2, … (how scenes and patches are
    /// usually numbered on a pedalboard: scene 1 sends 0).
    case numberPlusOne
    /// The number is the cue number itself.
    case number

    public func command(for n: Int) -> CueCommand {
        switch self {
        case .position: return .position(n)
        case .numberPlusOne: return .cue(String(n + 1))
        case .number: return .cue(String(n))
        }
    }
}

public struct MIDITriggerSettings: Codable, Equatable {
    /// 0 = any channel (omni), 1–16 = that channel only.
    public var channel = 0
    /// Program Change n (plus optional bank CC0/CC32) picks a cue, per `programChangeMode`.
    public var programChange = true
    public var programChangeMode = CueSelectMode.position
    public var goCC = 80
    public var backCC = 81
    /// A controller whose value picks a cue, e.g. a modeler's scene CC.
    /// Every value counts, including 0.
    public var selectCCEnabled = false
    public var selectCC = 34
    public var selectMode = CueSelectMode.numberPlusOne
    public var msc = true
    /// MIDI Show Control device ID to answer to (0–126); 127 = answer to all.
    public var mscDeviceID = 127

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MIDITriggerSettings()
        channel = try c.decodeIfPresent(Int.self, forKey: .channel) ?? d.channel
        programChange = try c.decodeIfPresent(Bool.self, forKey: .programChange) ?? d.programChange
        programChangeMode = try c.decodeIfPresent(CueSelectMode.self, forKey: .programChangeMode) ?? d.programChangeMode
        goCC = try c.decodeIfPresent(Int.self, forKey: .goCC) ?? d.goCC
        backCC = try c.decodeIfPresent(Int.self, forKey: .backCC) ?? d.backCC
        selectCCEnabled = try c.decodeIfPresent(Bool.self, forKey: .selectCCEnabled) ?? d.selectCCEnabled
        selectCC = try c.decodeIfPresent(Int.self, forKey: .selectCC) ?? d.selectCC
        selectMode = try c.decodeIfPresent(CueSelectMode.self, forKey: .selectMode) ?? d.selectMode
        msc = try c.decodeIfPresent(Bool.self, forKey: .msc) ?? d.msc
        mscDeviceID = try c.decodeIfPresent(Int.self, forKey: .mscDeviceID) ?? d.mscDeviceID
    }
}

/// Turns MIDI 1.0 messages into cue commands.
public struct MIDITriggerParser {
    public var settings: MIDITriggerSettings
    /// Bank select per channel: (CC0 MSB, CC32 LSB).
    private var bank = Array(repeating: (msb: 0, lsb: 0), count: 16)
    /// The last controller number seen, for "Learn".
    public private(set) var lastCC: (channel: Int, number: Int, value: Int)?

    public init(settings: MIDITriggerSettings) { self.settings = settings }

    /// One complete MIDI message (status byte first; SysEx F0…F7).
    public mutating func handle(_ m: [UInt8], from source: String) -> Trigger? {
        guard let status = m.first else { return nil }
        if status == 0xF0 { return settings.msc ? msc(m, source) : nil }
        guard status >= 0x80, status < 0xF0 else { return nil }
        let ch = Int(status & 0x0F)
        let chName = "ch \(ch + 1)"
        if settings.channel != 0 && settings.channel - 1 != ch { return nil }
        switch status & 0xF0 {
        case 0xB0 where m.count >= 3:
            let num = Int(m[1]), val = Int(m[2])
            lastCC = (ch, num, val)
            if num == 0 { bank[ch].msb = val; return nil }
            if num == 32 { bank[ch].lsb = val; return nil }
            // Select CC: the value picks the cue, so 0 counts too.
            if settings.selectCCEnabled && num == settings.selectCC {
                return Trigger(command: settings.selectMode.command(for: val), source: "MIDI CC \(num) value \(val) (\(chName)) from \(source)")
            }
            // Press-style: a value above 0 is the press; 0 (release) is ignored.
            if num == settings.goCC && val > 0 { return Trigger(command: .go, source: "MIDI CC \(num) (\(chName)) from \(source)") }
            if num == settings.backCC && val > 0 { return Trigger(command: .back, source: "MIDI CC \(num) (\(chName)) from \(source)") }
        case 0xC0 where m.count >= 2 && settings.programChange:
            let pos = (bank[ch].msb * 128 + bank[ch].lsb) * 128 + Int(m[1])
            return Trigger(command: settings.programChangeMode.command(for: pos), source: "MIDI Program Change \(m[1])\(pos > 127 ? " (bank \(bank[ch].msb)/\(bank[ch].lsb))" : "") (\(chName)) from \(source)")
        default:
            break
        }
        return nil
    }

    /// MIDI Show Control: F0 7F <device> 02 <format> <command> <cue> [00 <list> …] F7
    private func msc(_ m: [UInt8], _ source: String) -> Trigger? {
        guard m.count >= 6, m[1] == 0x7F, m[3] == 0x02 else { return nil }
        let device = Int(m[2])
        if settings.mscDeviceID != 127 && device != 127 && device != settings.mscDeviceID { return nil }
        let command = m[5]
        let data = m[6...].prefix { $0 != 0xF7 }
        let cueBytes = data.prefix { $0 != 0x00 }
        let number = String(bytes: cueBytes, encoding: .ascii) ?? ""
        switch command {
        case 0x01: // GO
            return number.isEmpty ? Trigger(command: .go, source: "MSC GO from \(source)")
                                  : Trigger(command: .cue(number), source: "MSC GO cue \(number) from \(source)")
        default:
            return nil
        }
    }
}

/// Converts Universal MIDI Packets (as CoreMIDI delivers them for MIDI 1.0
/// protocol) back into MIDI 1.0 byte messages, reassembling SysEx.
public struct UMPDecoder {
    private var sysex: [UInt8] = []

    public init() {}

    public mutating func decode(_ words: [UInt32]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var i = 0
        while i < words.count {
            let w = words[i]
            let type = Int(w >> 28)
            let size = [1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4][type]
            switch type {
            case 0x1: // system real time / common
                let st = UInt8((w >> 16) & 0xFF)
                out.append([st, UInt8((w >> 8) & 0x7F), UInt8(w & 0x7F)].prefix(st == 0xF1 || st == 0xF3 ? 2 : st == 0xF2 ? 3 : 1).map { $0 })
            case 0x2: // MIDI 1.0 channel voice
                let st = UInt8((w >> 16) & 0xFF)
                let d1 = UInt8((w >> 8) & 0x7F), d2 = UInt8(w & 0x7F)
                let kind = st & 0xF0
                out.append(kind == 0xC0 || kind == 0xD0 ? [st, d1] : [st, d1, d2])
            case 0x3 where i + 1 < words.count: // 7-bit SysEx, up to 6 bytes per packet
                let w2 = words[i + 1]
                let status = Int((w >> 20) & 0xF), n = Int((w >> 16) & 0xF)
                let bytes: [UInt8] = [UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF),
                                      UInt8(w2 >> 24), UInt8((w2 >> 16) & 0xFF), UInt8((w2 >> 8) & 0xFF), UInt8(w2 & 0xFF)]
                let data = Array(bytes.prefix(min(n, 6)))
                switch status {
                case 0: out.append([0xF0] + data + [0xF7])         // complete in one packet
                case 1: sysex = data                                // start
                case 2: sysex += data                               // continue
                case 3: out.append([0xF0] + sysex + data + [0xF7]); sysex = []  // end
                default: break
                }
            default:
                break
            }
            i += size
        }
        return out
    }
}

// MARK: - OSC

public enum OSCValue: Equatable {
    case int(Int32), float(Float), string(String), bool(Bool)

    public var text: String? {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .float(let f): return f == f.rounded() ? String(Int(f)) : String(f)
        case .bool: return nil
        }
    }
}

public struct OSCMessage: Equatable {
    public let address: String
    public let args: [OSCValue]
}

public enum OSC {
    /// Parses an OSC packet (a message or a bundle) into messages.
    public static func parse(_ data: [UInt8]) -> [OSCMessage] {
        var r = Reader(data)
        guard let first = r.string() else { return [] }
        if first == "#bundle" {
            r.skip(8) // timetag
            var out: [OSCMessage] = []
            while let size = r.int32(), size > 0, let chunk = r.bytes(Int(size)) { out += parse(chunk) }
            return out
        }
        guard first.hasPrefix("/") else { return [] }
        var args: [OSCValue] = []
        if let tags = r.string(), tags.hasPrefix(",") {
            for t in tags.dropFirst() {
                switch t {
                case "i": if let v = r.int32() { args.append(.int(v)) }
                case "f": if let v = r.int32() { args.append(.float(Float(bitPattern: UInt32(bitPattern: v)))) }
                case "s": if let v = r.string() { args.append(.string(v)) }
                case "T": args.append(.bool(true))
                case "F": args.append(.bool(false))
                case "h", "d", "t": r.skip(8)
                default: break
                }
            }
        }
        return [OSCMessage(address: first, args: args)]
    }

    /// Builds an OSC message (used by tests and for sending feedback).
    public static func message(_ address: String, _ args: [OSCValue] = []) -> [UInt8] {
        func pad(_ s: String) -> [UInt8] {
            var b = Array(s.utf8) + [0]
            while b.count % 4 != 0 { b.append(0) }
            return b
        }
        var out = pad(address)
        out += pad("," + args.map { a -> String in
            switch a { case .int: return "i"; case .float: return "f"; case .string: return "s"; case .bool(let v): return v ? "T" : "F" }
        }.joined())
        for a in args {
            switch a {
            case .int(let v): out += withUnsafeBytes(of: v.bigEndian, Array.init)
            case .float(let v): out += withUnsafeBytes(of: v.bitPattern.bigEndian, Array.init)
            case .string(let s): out += pad(s)
            case .bool: break
            }
        }
        return out
    }

    /// Maps an OSC message to a cue command. Accepted addresses:
    ///   /gc/go, /gc/back            (also /go, /back, /gc/next, /gc/prev)
    ///   /gc/cue/{number}            (or /gc/cue with the number as an argument)
    ///   /cue/{number}/start         (QLab-style)
    ///   /gc/preset "hex"            send a preset code straight to the guitar
    /// A message with a single argument of 0 or false is ignored, so buttons
    /// that send 1 on press and 0 on release (TouchOSC) fire once.
    public static func command(_ m: OSCMessage) -> CueCommand? {
        if m.args.count == 1 {
            switch m.args[0] {
            case .int(0), .bool(false): return nil
            case .float(let f) where f == 0: return nil
            default: break
            }
        }
        let parts = m.address.split(separator: "/").map(String.init)
        let p = parts.first?.lowercased() == "gc" ? Array(parts.dropFirst()) : parts
        guard let head = p.first?.lowercased() else { return nil }
        switch head {
        case "go", "next": return p.count == 1 ? .go : nil
        case "back", "prev", "previous": return p.count == 1 ? .back : nil
        case "cue":
            if p.count >= 2 {
                if p.count == 3 && p[2].lowercased() != "start" { return nil }
                return .cue(p[1])
            }
            if let n = m.args.first?.text { return .cue(n) }
            return nil
        case "preset":
            if case .string(let hex)? = m.args.first, (try? Preset(hex: hex)) != nil { return .preset(hex.lowercased()) }
            return nil
        default:
            return nil
        }
    }

    struct Reader {
        let d: [UInt8]
        var i = 0
        init(_ d: [UInt8]) { self.d = d }
        mutating func skip(_ n: Int) { i = min(d.count, i + n) }
        mutating func bytes(_ n: Int) -> [UInt8]? {
            guard n >= 0, i + n <= d.count else { return nil }
            defer { i += n }
            return Array(d[i..<(i + n)])
        }
        mutating func int32() -> Int32? {
            guard let b = bytes(4) else { return nil }
            return Int32(bitPattern: UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
        }
        mutating func string() -> String? {
            guard i < d.count, let end = d[i...].firstIndex(of: 0) else { return nil }
            let s = String(decoding: d[i..<end], as: UTF8.self)
            i = (end + 4) & ~3
            return s
        }
    }
}

// MARK: - Drag and drop

/// A preset being dragged (from the library or a slot) onto the cue list.
/// Carried as plain text so it works with SwiftUI's built-in String drag.
public struct PresetDrag: Codable, Equatable {
    public var code: String
    public var name: String
    public var presetID: Int?

    public init(code: String, name: String, presetID: Int?) {
        self.code = code.lowercased(); self.name = name; self.presetID = presetID
    }

    static let prefix = "gamechanger-preset:"

    public var text: String {
        let json = (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return Self.prefix + json
    }

    /// Accepts this app's drag text, or a bare 32-digit preset code.
    public init?(text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix(Self.prefix) {
            guard let d = try? JSONDecoder().decode(PresetDrag.self, from: Data(t.dropFirst(Self.prefix.count).utf8)),
                  (try? Preset(hex: d.code)) != nil else { return nil }
            self = d
        } else if t.count == 32, (try? Preset(hex: t)) != nil {
            self.init(code: t, name: "", presetID: nil)
        } else {
            return nil
        }
    }
}
