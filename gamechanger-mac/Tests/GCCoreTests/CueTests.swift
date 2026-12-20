import XCTest
@testable import GCCore

final class CueTests: XCTestCase {
    func parser(_ edit: (inout MIDITriggerSettings) -> Void = { _ in }) -> MIDITriggerParser {
        var s = MIDITriggerSettings()
        edit(&s)
        return MIDITriggerParser(settings: s)
    }

    func testProgramChangeJumpsToPosition() {
        var p = parser()
        XCTAssertEqual(p.handle([0xC0, 4], from: "x")?.command, .position(4))
        // Bank select LSB 1 → positions 128…
        XCTAssertNil(p.handle([0xB0, 32, 1], from: "x"))
        XCTAssertEqual(p.handle([0xC0, 2], from: "x")?.command, .position(130))
        // Bank belongs to channel 1 only
        XCTAssertEqual(p.handle([0xC1, 2], from: "x")?.command, .position(2))
    }

    func testGoBackCCArePressStyle() {
        var p = parser()
        XCTAssertEqual(p.handle([0xB0, 80, 127], from: "x")?.command, .go)
        XCTAssertNil(p.handle([0xB0, 80, 0], from: "x"))           // release ignored
        XCTAssertEqual(p.handle([0xB3, 81, 1], from: "x")?.command, .back)
        XCTAssertNil(p.handle([0xB0, 7, 100], from: "x"))          // other CC
        XCTAssertEqual(p.lastCC?.number, 7)
    }

    func testChannelFilter() {
        var p = parser { $0.channel = 2 }
        XCTAssertNil(p.handle([0xC0, 1], from: "x"))
        XCTAssertEqual(p.handle([0xC1, 1], from: "x")?.command, .position(1))
        var off = parser { $0.programChange = false }
        XCTAssertNil(off.handle([0xC0, 1], from: "x"))
    }

    func testSelectCCValuePicksCue() {
        // Off by default: a scene CC does nothing.
        var off = parser()
        XCTAssertNil(off.handle([0xB0, 34, 2], from: "x"))
        // Fractal-style scene CC: value 0 = scene 1 → cue 1, and 0 counts.
        var p = parser { $0.selectCCEnabled = true }
        XCTAssertEqual(p.handle([0xB0, 34, 0], from: "x")?.command, .cue("1"))
        XCTAssertEqual(p.handle([0xB0, 34, 7], from: "x")?.command, .cue("8"))
        var pos = parser { $0.selectCCEnabled = true; $0.selectMode = .position; $0.selectCC = 69 }
        XCTAssertEqual(pos.handle([0xB0, 69, 3], from: "x")?.command, .position(3))
        XCTAssertNil(pos.handle([0xB0, 34, 3], from: "x"))
        var num = parser { $0.selectCCEnabled = true; $0.selectMode = .number }
        XCTAssertEqual(num.handle([0xB0, 34, 12], from: "x")?.command, .cue("12"))
        // GO still works alongside it.
        XCTAssertEqual(num.handle([0xB0, 80, 127], from: "x")?.command, .go)
    }

    func testProgramChangeModes() {
        var p = parser { $0.programChangeMode = .numberPlusOne }
        XCTAssertEqual(p.handle([0xC0, 0], from: "x")?.command, .cue("1"))
        var q = parser { $0.programChangeMode = .number }
        XCTAssertEqual(q.handle([0xC0, 5], from: "x")?.command, .cue("5"))
    }

    func testOldMIDISettingsStillLoad() throws {
        let old = #"{"channel":3,"programChange":false,"goCC":20,"backCC":21,"msc":true,"mscDeviceID":127}"#
        let s = try JSONDecoder().decode(MIDITriggerSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.channel, 3)
        XCTAssertEqual(s.goCC, 20)
        XCTAssertFalse(s.selectCCEnabled)
        XCTAssertEqual(s.programChangeMode, .position)
    }

    func testMIDIShowControl() {
        var p = parser()
        // GO cue 1 in list 2 (ETC's example)
        XCTAssertEqual(p.handle([0xF0, 0x7F, 0x01, 0x02, 0x01, 0x01, 0x31, 0x00, 0x32, 0xF7], from: "x")?.command, .cue("1"))
        // GO cue 5.6, all-types format
        XCTAssertEqual(p.handle([0xF0, 0x7F, 0x7F, 0x02, 0x7F, 0x01, 0x35, 0x2E, 0x36, 0xF7], from: "x")?.command, .cue("5.6"))
        // Plain GO (QLab)
        XCTAssertEqual(p.handle([0xF0, 0x7F, 0x00, 0x02, 0x7F, 0x01, 0xF7], from: "x")?.command, .go)
        // STOP is not a cue command
        XCTAssertNil(p.handle([0xF0, 0x7F, 0x00, 0x02, 0x7F, 0x02, 0xF7], from: "x"))
        // Device ID filter: answers to its own ID and all-call only
        var q = parser { $0.mscDeviceID = 5 }
        XCTAssertNil(q.handle([0xF0, 0x7F, 0x01, 0x02, 0x01, 0x01, 0xF7], from: "x"))
        XCTAssertEqual(q.handle([0xF0, 0x7F, 0x05, 0x02, 0x01, 0x01, 0xF7], from: "x")?.command, .go)
        XCTAssertEqual(q.handle([0xF0, 0x7F, 0x7F, 0x02, 0x01, 0x01, 0xF7], from: "x")?.command, .go)
        // Other SysEx ignored
        XCTAssertNil(p.handle([0xF0, 0x7E, 0x00, 0x06, 0x01, 0xF7], from: "x"))
    }

    func testUMPDecoding() {
        var d = UMPDecoder()
        // MIDI 1.0 channel voice: program change 5 on ch 1, CC 80=127 on ch 2
        XCTAssertEqual(d.decode([0x20C0_0500, 0x20B1_507F]), [[0xC0, 5], [0xB1, 80, 127]])
        // SysEx over two packets: F0 7F 7F 02 7F 01 35 2E 36 F7
        let start: [UInt32] = [0x3016_7F7F, 0x027F_0135]
        let end: [UInt32] = [0x3032_2E36, 0x0000_0000]
        XCTAssertEqual(d.decode(start + end), [[0xF0, 0x7F, 0x7F, 0x02, 0x7F, 0x01, 0x35, 0x2E, 0x36, 0xF7]])
        // Complete in one packet
        XCTAssertEqual(d.decode([0x3006_7F00, 0x027F_0100]), [[0xF0, 0x7F, 0x00, 0x02, 0x7F, 0x01, 0x00, 0xF7]])
    }

    func testOSCRoundTripAndCommands() {
        func cmd(_ a: String, _ args: [OSCValue] = []) -> CueCommand? {
            let msgs = OSC.parse(OSC.message(a, args))
            XCTAssertEqual(msgs, [OSCMessage(address: a, args: args)])
            return msgs.first.flatMap(OSC.command)
        }
        XCTAssertEqual(cmd("/gc/go"), .go)
        XCTAssertEqual(cmd("/go"), .go)
        XCTAssertEqual(cmd("/gc/back"), .back)
        XCTAssertEqual(cmd("/gc/cue/12.5"), .cue("12.5"))
        XCTAssertEqual(cmd("/cue/4A/start"), .cue("4A"))
        XCTAssertEqual(cmd("/gc/cue", [.int(3)]), .cue("3"))
        XCTAssertEqual(cmd("/gc/cue", [.string("7.1")]), .cue("7.1"))
        XCTAssertEqual(cmd("/gc/go", [.float(1)]), .go)
        XCTAssertNil(cmd("/gc/go", [.float(0)]))                   // TouchOSC release
        XCTAssertNil(cmd("/gc/go", [.int(0)]))
        XCTAssertNil(cmd("/gc/volume"))
        XCTAssertNil(cmd("/cue/3/stop"))
        XCTAssertEqual(cmd("/gc/preset", [.string("0300000000111263FFFFFFFFFFFFFFFF")]), .preset("0300000000111263ffffffffffffffff"))
        XCTAssertNil(cmd("/gc/preset", [.string("nonsense")]))
    }

    func testOSCBundle() {
        let a = OSC.message("/gc/go"), b = OSC.message("/gc/cue/2")
        var bundle = OSC.message("#bundle").prefix(8).map { $0 }   // "#bundle\0"
        bundle += [0, 0, 0, 0, 0, 0, 0, 1]                           // timetag
        for m in [a, b] { bundle += withUnsafeBytes(of: Int32(m.count).bigEndian, Array.init) + m }
        XCTAssertEqual(OSC.parse(bundle).compactMap(OSC.command), [.go, .cue("2")])
        XCTAssertEqual(OSC.parse([1, 2, 3]), [])
    }

    func testCueNumbersAndFile() throws {
        let cues = [Cue(number: "1", name: "Intro", code: "0300000000111263ffffffffffffffff"),
                    Cue(number: "2.5", name: "Verse", code: "010000000061ffffffffffffffffffff"),
                    Cue(number: "4A", name: "Solo", code: "40000000ffffffffffffffffffffffff")]
        XCTAssertEqual(CueNumbers.index(of: "2.50", in: cues), 1)
        XCTAssertEqual(CueNumbers.index(of: "4a", in: cues), 2)
        XCTAssertNil(CueNumbers.index(of: "3", in: cues))
        XCTAssertEqual(CueNumbers.next(after: cues), "3")
        XCTAssertEqual(CueNumbers.next(after: []), "1")

        let data = try CueListFile(instrumentType: 5, cues: cues).json()
        XCTAssertEqual(try CueListFile.parse(data).cues, cues)
        var bad = CueListFile(instrumentType: 5, cues: cues)
        bad.cues[0].code = "00"
        XCTAssertThrowsError(try CueListFile.parse(try bad.json()))
    }
}

final class PresetDragTests: XCTestCase {
    func testRoundTripAndBareCode() {
        let d = PresetDrag(code: "0300000000111263FFFFFFFFFFFFFFFF", name: "Bridge HB", presetID: 13)
        XCTAssertEqual(PresetDrag(text: d.text), d)
        XCTAssertEqual(PresetDrag(text: " 0300000000111263ffffffffffffffff\n")?.code, "0300000000111263ffffffffffffffff")
        XCTAssertNil(PresetDrag(text: "hello"))
        XCTAssertNil(PresetDrag(text: "gamechanger-preset:{\"code\":\"00\",\"name\":\"\"}"))
    }
}
