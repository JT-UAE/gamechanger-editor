// Instrument information replies, and backup files.

import Foundation

public struct InstrumentInfo: Equatable, Codable {
    public var type: Int
    public var serial = ""
    public var hardware = ""
    public var firmware = ""
    public var eeprom = ""
    public var battery: Int?
    public var configHex: String?
    public var memoryHex: String?
    public var behaviorHex: String?
    public var schemeHex: String?

    public init(type: Int) { self.type = type }

    /// Builds the info from the replies to READ_CONFIG, READ_MEMORY etc.
    /// (each reply without its leading command byte).
    public init(config c: [UInt8], memory m: [UInt8], behavior: [UInt8], scheme: [UInt8], battery: Int?) {
        type = c.count > 1 ? Int(c[1]) : 0
        serial = c.count >= 10 ? Hex.ascii(c[2..<10]) : ""
        hardware = c.count >= 14 ? Hex.ascii(c[10..<14]) : ""
        eeprom = m.count >= 5 ? Hex.ascii(m[1..<5]) : ""
        firmware = m.count >= 9 ? Hex.ascii(m[5..<9]) : ""
        self.battery = battery
        configHex = Hex.string(c)
        memoryHex = Hex.string(m)
        behaviorHex = Hex.string(behavior)
        schemeHex = Hex.string(scheme)
    }
}

public enum Behavior {
    static let fields: [(String, [Int: String]?)] = [
        ("Bank A behaviour", nil),
        ("Bank B behaviour", nil),
        ("Bank Z behaviour", nil),
        ("Bank Z kick-out", nil),
        ("Output routing", [1: "Mono (everything on the tip)", 2: "Stereo (magnetic on tip, piezo separate)"]),
        ("Piezo knob", [1: "Blend magnetic/piezo + master volume", 2: "Separate volumes for magnetic and piezo"]),
        ("Piezo button", [1: "Depends on the preset", 2: "Independent of the preset"]),
        ("MIDI in slots", nil),
        ("MIDI out slots", nil),
        ("MIDI mode", nil),
        ("Bank Z size", nil),
        ("Bank Z switch", [1: "Up/down step through bank Z", 2: "Up = Z1, down = Z2", 3: "Up = Z1, down = back to A/B", 4: "Up/down send MIDI bank changes"]),
    ]

    /// (label, text) rows for the settings the instrument reported. Read only.
    public static func rows(_ b: [UInt8]) -> [(String, String)] {
        zip(fields, b).map { f, v in (f.0, f.1?[Int(v)] ?? String(v)) }
    }
}

// MARK: - Backup files

public struct Backup {
    public var type: Int
    public var instrument: InstrumentInfo?
    public var presets: [SlotPreset]

    public init(type: Int, instrument: InstrumentInfo?, presets: [SlotPreset]) {
        self.type = type; self.instrument = instrument; self.presets = presets
    }

    /// Reads this app's (and the web editor's) backups, and the
    /// edwillys/gamechanger JSON format.
    public static func parse(_ data: Data) throws -> Backup {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GCError.message("This file is not a Game Changer preset backup.")
        }
        if root["format"] as? String == "gamechanger-local-backup" {
            guard let list = root["presets"] as? [[String: Any]], list.count == 25 else {
                throw GCError.message("Backup must contain 25 presets.")
            }
            let inst = root["instrument"] as? [String: Any] ?? [:]
            let type = inst["type"] as? Int ?? 5
            var info = InstrumentInfo(type: type)
            info.serial = inst["serial"] as? String ?? ""
            info.hardware = inst["hardware"] as? String ?? ""
            info.firmware = inst["firmware"] as? String ?? ""
            info.eeprom = inst["eeprom"] as? String ?? ""
            info.battery = inst["battery"] as? Int
            info.configHex = inst["configHex"] as? String
            info.memoryHex = inst["memoryHex"] as? String
            info.behaviorHex = inst["behaviorHex"] as? String
            info.schemeHex = inst["schemeHex"] as? String
            let presets = list.map { p in
                SlotPreset(id: p["id"] as? Int ?? 0, code: String(describing: p["code"] ?? ""), name: p["name"] as? String ?? "")
            }
            for p in presets where (try? Preset(hex: p.code)) == nil {
                throw GCError.message("Backup has a preset code that isn't 16 bytes: \(p.code)")
            }
            return Backup(type: type, instrument: inst.isEmpty ? nil : info, presets: presets)
        }
        if let list = root["p_id"] as? [[String: Any]] {
            var presets: [SlotPreset?] = Array(repeating: nil, count: 25)
            func int(_ v: Any?) -> Int { (v as? Int) ?? Int(v as? String ?? "") ?? 0 }
            for p in list {
                let bank = int(p["bank_index"]), idx = int(p["preset_index"])
                let slot = bank == 0 ? idx : bank == 1 ? 5 + idx : 10 + idx
                if (0..<25).contains(slot) {
                    presets[slot] = SlotPreset(id: int(p["preset_id"]), code: String(describing: p["preset_code"] ?? ""), name: p["name"] as? String ?? "")
                }
            }
            var type = 5
            if let cfg = root["config"] as? String, let b = try? Hex.bytes(cfg), b.count > 1 { type = Int(b[1]) }
            var info = InstrumentInfo(type: type)
            info.configHex = root["config"] as? String
            info.memoryHex = root["memory"] as? String
            info.behaviorHex = root["behavior"] as? String
            return Backup(type: type, instrument: info,
                          presets: presets.map { $0 ?? SlotPreset(id: 0, code: Preset.empty.hex) })
        }
        throw GCError.message("This file is not a Game Changer preset backup.")
    }

    /// Same JSON format as the web editor, so backups work in both.
    public func json() throws -> Data {
        var inst: [String: Any] = ["type": type]
        if let i = instrument {
            inst["serial"] = i.serial; inst["hardware"] = i.hardware; inst["firmware"] = i.firmware; inst["eeprom"] = i.eeprom
            if let b = i.battery { inst["battery"] = b }
            if let v = i.configHex { inst["configHex"] = v }
            if let v = i.memoryHex { inst["memoryHex"] = v }
            if let v = i.behaviorHex { inst["behaviorHex"] = v }
            if let v = i.schemeHex { inst["schemeHex"] = v }
        }
        let root: [String: Any] = [
            "format": "gamechanger-local-backup",
            "version": 1,
            "savedAt": ISO8601DateFormatter().string(from: Date()),
            "instrument": inst,
            "presets": presets.enumerated().map { i, p in ["slot": GC.slots[i], "id": p.id, "code": p.code, "name": p.name] },
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }
}
