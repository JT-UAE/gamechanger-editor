import XCTest
@testable import GCCore

final class CoreTests: XCTestCase {
    let lib = PresetLibrary.shared

    /// The preset library isn't in the repository (see README); tests that
    /// check its contents are skipped without it.
    func requireLibrary() throws {
        if lib.presets.isEmpty { throw XCTSkip("No library/library.json, so the preset library tests are skipped.") }
    }
    let hshp = InstrumentType.byID(5)!

    // Preset codes from the sample instrument files in edwillys/gamechanger.
    let samples = [
        "010000000061ffffffffffffffffffff", "02000000ffff0263ffffffffffffffff",
        "0300000000111263ffffffffffffffff", "0300000000610263ffffffffffffffff",
        "04000000ffffffff0465ffffffffffff", "06000000ffff02131465ffffffffffff",
        "1b00000000212263ffff68290a2bffff", "40000000ffffffffffffffffffffffff",
        "80000000ffffffffffffffffffffffff",
    ]

    func testSamplesRoundTrip() throws {
        for hex in samples { XCTAssertEqual(try Preset(hex: hex).hex, hex) }
    }

    func testReadmeExample() throws {
        let p = try Preset(hex: "1b00000000212263ffff68290a2bffff")
        XCTAssertEqual(p.coils.map { [$0.on ? 1 : 0, $0.a, $0.b] },
                       [[1, 0, 2], [1, 2, 6], [0, 0, 6], [1, 6, 2], [1, 0, 2], [0, 0, 6]])
        XCTAssertTrue(try Preset(hex: "40000000ffffffffffffffffffffffff").piezo)
        XCTAssertTrue(try Preset(hex: GC.muteCode).mute)
    }

    func testAllLibraryPresetsRoundTrip() throws {
        try requireLibrary()
        XCTAssertEqual(lib.presets.count, 328)
        for (_, hex) in lib.presets { XCTAssertEqual(try Preset(hex: hex).hex, hex) }
        XCTAssertEqual(lib.banks.count, 48)
        XCTAssertEqual(lib.schemes.count, 6)
    }

    func testOfficialBanksPassExceptKnownMistakes() throws {
        try requireLibrary()
        var bad: [String] = []
        for bank in lib.banks {
            let t = try XCTUnwrap(InstrumentType.byID(bank.model))
            for r in bank.presets where !(try Preset(hex: lib.presets[r]!).problems(for: t).isEmpty) {
                bad.append("\(bank.name)/\(r)")
            }
        }
        XCTAssertEqual(bad, ["Blues Saraceno Bank 1/175", "Blues Saraceno Bank 1/322", "Classic Rock Guitar/199"])
    }

    func testMajestyUsesPoint5() throws {
        try requireLibrary()
        let maj = InstrumentType.byID(6)!
        let p = try Preset(hex: lib.presets[339]!)
        XCTAssertEqual(p.problems(for: maj), [])
        XCTAssertEqual(p.notation(maj), "2p3")
        XCTAssertEqual(p.summary(maj), "Bridge 2 + Neck 1")
        // A standard library preset is converted to Output = 5
        let conv = try Preset(hex: lib.code(13, for: maj)!)
        XCTAssertEqual(conv.problems(for: maj), [])
    }

    func testNamesAndNotationMatchTheOfficialApp() throws {
        try requireLibrary()
        func p(_ r: Int) throws -> Preset { try Preset(hex: lib.presets[r]!) }
        XCTAssertEqual(try p(13).notation(hshp), "1s2")
        XCTAssertEqual(try p(41).notation(hshp), "1p5")
        XCTAssertEqual(try p(287).notation(hshp), "(1s2)p(4s5)")
        XCTAssertEqual(try p(73).notation(hshp), "2p4")
        XCTAssertEqual(try p(157).notation(hshp), "4s5")
        XCTAssertEqual(try p(262).notation(hshp), "MUTE")
        XCTAssertEqual(try p(261).notation(hshp), "Piezo")
        XCTAssertEqual(try p(13).summary(hshp), "Bridge HB")
        XCTAssertEqual(try p(17).summary(hshp), "Bridge HB (parallel)")
        XCTAssertEqual(try p(287).summary(hshp), "Bridge HB + Neck HB")
        XCTAssertEqual(try p(6).summary(hshp), "Middle ↺")
    }

    func testOfficialLeftToRightRule() {
        var p = Preset.empty
        func set(_ k: Int, _ a: Int, _ b: Int) { p.coils[k] = Coil(on: true, a: a, b: b) }
        set(3, 0, 2); set(4, 0, 2)      // Neck 1 and Neck 2 stop at point 2
        set(0, 0, 1); set(1, 1, 6)      // bridge humbucker in series
        XCTAssertEqual(p.liveCoils(output: 6), [true, true, false, false, false, false])
        XCTAssertEqual(p.pruned(output: 6).notation(hshp), "1s2")
        XCTAssertEqual(p.problems(for: hshp).filter { $0.level == .warning }.count, 2)
        set(2, 2, 6)                    // middle from 2 to Output completes the neck pair
        XCTAssertEqual(p.liveCoils(output: 6), [true, true, true, true, true, false])
    }

    func testShortedCoilIsAnError() {
        var p = Preset.empty
        p.coils[0] = Coil(on: true, a: 3, b: 3)
        XCTAssertTrue(p.problems(for: hshp).contains { $0.level == .error })
    }

    func testFactoryPresets() throws {
        try requireLibrary()
        let f = lib.factoryPresets(for: hshp)
        XCTAssertEqual(f.count, 25)
        XCTAssertEqual(f[2].code, lib.presets[287])   // A3 = (1s2)p(4s5), as on the official site
        let maj = lib.factoryPresets(for: InstrumentType.byID(6)!)
        XCTAssertEqual(maj[3], SlotPreset.mute)        // A4 isn't used on the Majesty
    }

    func testRequestLayout() {
        XCTAssertEqual(GC.buildRequest(.readPreset, [GC.slotPointer(0)]).prefix(3), [0x05, 0x01, 0x00])
        XCTAssertEqual(GC.writePresetIDPayload(slot: 24, id: 0x0123), [25, 0x23, 0x01])
        XCTAssertEqual(GC.auditionPayload(id: 13, bytes: Array(repeating: 0xaa, count: 16)).count, 20)
    }

    func testBackupRoundTrip() throws {
        let presets = lib.factoryPresets(for: hshp)
        let data = try Backup(type: 5, instrument: nil, presets: presets).json()
        let back = try Backup.parse(data)
        XCTAssertEqual(back.type, 5)
        XCTAssertEqual(back.presets, presets)
    }
}
