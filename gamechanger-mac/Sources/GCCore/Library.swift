// Ernie Ball's official preset library, bundled so the app works offline.

import Foundation

public struct SlotPreset: Equatable, Hashable, Codable {
    public var id: Int
    public var code: String
    public var name: String

    public init(id: Int, code: String, name: String = "") {
        self.id = id; self.code = code.lowercased(); self.name = name
    }

    public static var mute: SlotPreset { SlotPreset(id: GC.muteID, code: GC.muteCode) }
}

public struct LibraryBank: Identifiable, Hashable {
    public let id: Int
    public let name: String
    public let model: Int
    public let isZ: Bool
    public let presets: [Int]
}

public struct LibraryScheme: Hashable {
    public let model: Int
    public let banks: [Int]   // A, B, Z bank ids
}

public final class PresetLibrary {
    public static let shared = PresetLibrary()

    /// Preset id -> 16-byte code (hex).
    public let presets: [Int: String]
    /// Preset id -> (name, note).
    public let names: [Int: (String, String)]
    public let banks: [LibraryBank]
    public let schemes: [LibraryScheme]

    init() {
        let data = Data(libraryJSON.utf8)
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        var p: [Int: String] = [:]
        for (k, v) in root["presets"] as? [String: String] ?? [:] { if let i = Int(k) { p[i] = v.lowercased() } }
        presets = p
        var n: [Int: (String, String)] = [:]
        for (k, v) in root["names"] as? [String: [String]] ?? [:] {
            if let i = Int(k) { n[i] = (v.first ?? "", v.count > 1 ? v[1] : "") }
        }
        names = n
        banks = (root["banks"] as? [[String: Any]] ?? []).map {
            LibraryBank(id: $0["r"] as? Int ?? 0, name: $0["name"] as? String ?? "", model: $0["model"] as? Int ?? 0,
                        isZ: ($0["z"] as? Int ?? 0) != 0, presets: $0["presets"] as? [Int] ?? [])
        }
        schemes = (root["schemes"] as? [[String: Any]] ?? []).map {
            LibraryScheme(model: $0["model"] as? Int ?? 0, banks: $0["banks"] as? [Int] ?? [])
        }
    }

    public func bank(_ id: Int) -> LibraryBank? { banks.first { $0.id == id } }

    /// A library preset's code, converted for the model (Majesty output).
    public func code(_ id: Int, for t: InstrumentType) -> String? {
        guard let hex = presets[id], let p = try? Preset(hex: hex) else { return nil }
        return p.adapted(to: t).hex
    }

    public func slotPreset(_ id: Int, for t: InstrumentType, fallbackName: String = "") -> SlotPreset? {
        guard let code = code(id, for: t) else { return nil }
        let n = names[id]?.0 ?? ""
        return SlotPreset(id: id, code: code, name: n.isEmpty ? fallbackName : n)
    }

    /// The factory set-up for a model, as 25 slots. Unused slots are mute.
    public func factoryPresets(for t: InstrumentType) -> [SlotPreset] {
        var out = Array(repeating: SlotPreset.mute, count: 25)
        guard let scheme = schemes.first(where: { $0.model == t.id }) else { return out }
        for (k, letter) in ["A", "B", "Z"].enumerated() where k < scheme.banks.count {
            guard let bank = bank(scheme.banks[k]) else { continue }
            for (j, slot) in t.bankSlots(Character(letter)).enumerated() where j < bank.presets.count {
                if let sp = slotPreset(bank.presets[j], for: t) { out[slot] = sp }
            }
        }
        return out
    }

    /// True if the preset has no wiring problems at all on this model.
    public func compatible(_ id: Int, with t: InstrumentType) -> Bool {
        guard let c = code(id, for: t), let p = try? Preset(hex: c) else { return false }
        return p.problems(for: t).isEmpty
    }
}
