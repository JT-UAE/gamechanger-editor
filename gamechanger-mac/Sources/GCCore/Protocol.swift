// Game Changer USB protocol and preset encoding.
//
// Ported from the web editor (js/protocol.js), which was written from the
// protocol notes at https://github.com/edwillys/gamechanger. Nothing here has
// been tested against a real instrument yet; guesses are marked UNVERIFIED.

import Foundation

public enum GC {
    public static let reportSize = 64
    public static let vendorID = 0x237e
    public static let productID = 0x0001

    /// Request bytes. The reply to a request starts with `request | 0x80`.
    public enum Command: UInt8 {
        case readConfig = 0x00
        case readMemory = 0x01
        case readBehavior = 0x02
        case readSchemeBanks = 0x03
        case readPresetID = 0x04
        case readPreset = 0x05
        case readBattery = 0x0a
        case writePresetID = 0x0f
        case writePreset = 0x10
        case audition = 0x15
        case muteOn = 0x16
        case muteOff = 0x17
    }

    /// UNVERIFIED: the published README says slots are 0-24, but the read
    /// code its author actually used sends 1-25. We follow the code.
    public static let slotBase = 1

    public static let ground = 0
    public static let defaultOutput = 6
    public static let maxCoils = 6

    static let maskPiezo: UInt8 = 0x40
    static let maskMute: UInt8 = 0x80

    /// Terminal ids of each coil's two ends (low nibble of each coil byte).
    static let coilTerminals: [(UInt8, UInt8)] = [(0x0, 0x1), (0x2, 0x3), (0x4, 0x5), (0x8, 0x9), (0xa, 0xb), (0xc, 0xd)]
    /// Byte offset of each coil's 2-byte entry in the 16-byte preset.
    static let coilOffsets = [4, 6, 8, 10, 12, 14]

    /// 25 slots: A1-A5, B1-B5, Z1-Z15.
    public static let slots: [String] = (1...5).map { "A\($0)" } + (1...5).map { "B\($0)" } + (1...15).map { "Z\($0)" }

    public static let muteCode = "80000000ffffffffffffffffffffffff"
    public static let muteID = 262

    public static func slotPointer(_ slot: Int) -> UInt8 { UInt8(slot + slotBase) }

    public static func buildRequest(_ cmd: Command, _ payload: [UInt8] = []) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: reportSize)
        buf[0] = cmd.rawValue
        for (i, b) in payload.enumerated() where i + 1 < reportSize { buf[i + 1] = b }
        return buf
    }

    public static func writePresetIDPayload(slot: Int, id: Int) -> [UInt8] {
        [slotPointer(slot), UInt8(id & 0xff), UInt8((id >> 8) & 0xff)]
    }

    public static func writePresetPayload(slot: Int, bytes: [UInt8]) -> [UInt8] {
        [slotPointer(slot)] + bytes.prefix(16)
    }

    public static func auditionPayload(id: Int, bytes: [UInt8]) -> [UInt8] {
        [UInt8(id & 0xff), UInt8((id >> 8) & 0xff), 0, 0] + bytes.prefix(16)
    }
}

// MARK: - Instrument models

public struct InstrumentType: Identifiable, Hashable {
    public let id: Int
    public let name: String
    public let coils: [String]
    public let piezo: Bool
    /// Connection point used as Output (the Majesty uses 5).
    public let output: Int
    /// Presets per bank A/B on the selector.
    public let bankSize: Int
    public let bankZ: Bool

    static let hh = ["Bridge humbucker, coil 1", "Bridge humbucker, coil 2", "Neck humbucker, coil 1", "Neck humbucker, coil 2"]
    static let hsh = ["Bridge humbucker, coil 1", "Bridge humbucker, coil 2", "Middle single coil", "Neck humbucker, coil 1", "Neck humbucker, coil 2"]

    public static let all: [InstrumentType] = [
        InstrumentType(id: 1, name: "Reflex Bass HH", coils: hh, piezo: false, output: 6, bankSize: 5, bankZ: true),
        InstrumentType(id: 2, name: "Reflex Guitar HH", coils: hh, piezo: false, output: 6, bankSize: 5, bankZ: true),
        InstrumentType(id: 3, name: "Reflex Guitar HH + piezo", coils: hh, piezo: true, output: 6, bankSize: 5, bankZ: true),
        InstrumentType(id: 4, name: "Reflex Guitar HSH", coils: hsh, piezo: false, output: 6, bankSize: 5, bankZ: true),
        InstrumentType(id: 5, name: "Reflex Guitar HSH + piezo", coils: hsh, piezo: true, output: 6, bankSize: 5, bankZ: true),
        InstrumentType(id: 6, name: "Majesty Guitar HH + piezo", coils: hh, piezo: true, output: 5, bankSize: 3, bankZ: false),
    ]

    public static func byID(_ id: Int) -> InstrumentType? { all.first { $0.id == id } }
    public static let fallback = all[4]

    /// Short coil names for the grid ("Bridge 1", "Middle", ...).
    public var shortCoilNames: [String] {
        coils.count == 5 ? ["Bridge 1", "Bridge 2", "Middle", "Neck 1", "Neck 2"] : ["Bridge 1", "Bridge 2", "Neck 1", "Neck 2"]
    }

    /// Slot indexes a bank letter covers on this model.
    public func bankSlots(_ letter: Character) -> [Int] {
        switch letter {
        case "A": return Array(0..<bankSize)
        case "B": return Array(5..<(5 + bankSize))
        case "Z": return bankZ ? Array(10..<25) : []
        default: return []
        }
    }

    public func slotUsed(_ i: Int) -> Bool {
        bankSlots("A").contains(i) || bankSlots("B").contains(i) || bankSlots("Z").contains(i)
    }
}

// MARK: - Hex

public enum Hex {
    public static func string(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func bytes(_ hex: String) throws -> [UInt8] {
        let clean = hex.filter { $0.isHexDigit }
        guard clean.count % 2 == 0 else { throw GCError.message("Hex string has an odd length") }
        var out: [UInt8] = []
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            out.append(UInt8(clean[idx..<next], radix: 16)!)
            idx = next
        }
        return out
    }

    static func ascii(_ bytes: ArraySlice<UInt8>) -> String {
        String(bytes.compactMap { $0 >= 32 && $0 < 127 ? Character(UnicodeScalar($0)) : nil })
    }
}

public enum GCError: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}

// MARK: - Preset model

public struct Coil: Equatable, Hashable {
    public var on: Bool
    /// Point the coil's first terminal is wired to; normal polarity is a < b.
    public var a: Int
    public var b: Int
    /// Bytes of a coil that is switched off, kept so they survive a round trip.
    public var raw: [UInt8]?

    public init(on: Bool, a: Int, b: Int, raw: [UInt8]? = nil) {
        self.on = on; self.a = a; self.b = b; self.raw = raw
    }

    public var reversed: Bool { on && a > b }
    public var low: Int { min(a, b) }
    public var high: Int { max(a, b) }
}

public struct Preset: Equatable, Hashable {
    public var coils: [Coil]
    public var piezo: Bool
    public var mute: Bool
    /// Bytes 1-3, meaning unknown; kept as read.
    public var extra: [UInt8]

    public static var empty: Preset {
        Preset(coils: Array(repeating: Coil(on: false, a: GC.ground, b: GC.defaultOutput), count: GC.maxCoils),
               piezo: false, mute: false, extra: [0, 0, 0])
    }

    public init(coils: [Coil], piezo: Bool, mute: Bool, extra: [UInt8]) {
        self.coils = coils; self.piezo = piezo; self.mute = mute; self.extra = extra
    }

    public init(bytes b: [UInt8]) throws {
        guard b.count == 16 else { throw GCError.message("A preset is 16 bytes, got \(b.count)") }
        let mask = b[0]
        var coils: [Coil] = []
        for c in 0..<GC.maxCoils {
            let x = b[GC.coilOffsets[c]], y = b[GC.coilOffsets[c] + 1]
            let on = mask & (1 << c) != 0
            if x == 0xff && y == 0xff {
                coils.append(Coil(on: false, a: GC.ground, b: GC.defaultOutput))
            } else {
                coils.append(Coil(on: on, a: Int(x >> 4), b: Int(y >> 4), raw: on ? nil : [x, y]))
            }
        }
        self.init(coils: coils, piezo: mask & GC.maskPiezo != 0, mute: mask & GC.maskMute != 0, extra: [b[1], b[2], b[3]])
    }

    public init(hex: String) throws { try self.init(bytes: Hex.bytes(hex)) }

    public var bytes: [UInt8] {
        var b = [UInt8](repeating: 0xff, count: 16)
        var mask: UInt8 = 0
        b[1] = extra[0]; b[2] = extra[1]; b[3] = extra[2]
        for c in 0..<GC.maxCoils {
            let coil = coils[c], o = GC.coilOffsets[c]
            if !coil.on {
                if let raw = coil.raw { b[o] = raw[0]; b[o + 1] = raw[1] }
                continue
            }
            mask |= 1 << c
            b[o] = UInt8((coil.a & 0xf) << 4) | GC.coilTerminals[c].0
            b[o + 1] = UInt8((coil.b & 0xf) << 4) | GC.coilTerminals[c].1
        }
        if piezo { mask |= GC.maskPiezo }
        if mute { mask |= GC.maskMute }
        b[0] = mask
        return b
    }

    public var hex: String { Hex.string(bytes) }
}
