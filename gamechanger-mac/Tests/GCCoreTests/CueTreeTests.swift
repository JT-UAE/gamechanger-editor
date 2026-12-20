import XCTest
@testable import GCCore

final class CueTreeTests: XCTestCase {
    let code = "0100000000000061ffffffffffffffff"

    func cue(_ n: String, in g: Cue? = nil) -> Cue {
        var c = Cue(number: n, name: "c\(n)", code: code)
        c.parent = g?.id
        return c
    }

    /// 1, [A: 2, 3, [B: 4]], 5
    func sample() -> (cues: [Cue], a: Cue, b: Cue) {
        let a = Cue.group(name: "A")
        let b = Cue.group(name: "B", parent: a.id)
        let list = [cue("1"), a, cue("2", in: a), cue("3", in: a), b, cue("4", in: b), cue("5")]
        return (list, a, b)
    }

    func names(_ cues: [Cue]) -> [String] { cues.map { $0.isGroup ? $0.name : $0.number } }

    func testStructure() {
        let (c, _, _) = sample()
        XCTAssertEqual(CueTree.subtreeEnd(1, in: c), 6)       // A holds 2, 3, B, 4
        XCTAssertEqual(CueTree.subtreeEnd(4, in: c), 6)       // B holds 4
        XCTAssertEqual(CueTree.subtreeEnd(0, in: c), 1)
        XCTAssertEqual(CueTree.depth(of: 5, in: c), 2)
        XCTAssertEqual(CueTree.playable(c), [0, 2, 3, 5, 6])
        XCTAssertEqual(CueTree.firstPlayable(in: 1, of: c), 2)
        XCTAssertEqual(CueTree.ancestors(of: 5, in: c), [1, 4])
    }

    func testFoldingHidesContents() {
        var (c, _, _) = sample()
        c[4].collapsed = true
        XCTAssertEqual(CueTree.visible(c), [0, 1, 2, 3, 4, 6])
        c[1].collapsed = true
        XCTAssertEqual(CueTree.visible(c), [0, 1, 6])
    }

    func testRepair() {
        var (c, a, _) = sample()
        // A cue claiming to be in A but placed after the group ends goes to the top level.
        c.append(cue("6", in: a))
        CueTree.repair(&c)
        XCTAssertNil(c.last?.parent)
        // A parent that isn't there any more.
        var lone = cue("7"); lone.parent = UUID()
        c.append(lone)
        CueTree.repair(&c)
        XCTAssertNil(c.last?.parent)
    }

    func testMoveIntoAndOutOfGroups() {
        var (c, a, b) = sample()
        // Move cue 5 to just after group A's heading → first cue in A.
        XCTAssertTrue(CueTree.move([c[6].id], to: 2, parent: a.id, in: &c))
        XCTAssertEqual(names(c), ["1", "A", "5", "2", "3", "B", "4"])
        XCTAssertEqual(c[2].parent, a.id)
        // Move group B (with 4) out to the top, at the end.
        CueTree.move([b.id], to: c.count, parent: nil, in: &c)
        XCTAssertEqual(names(c), ["1", "A", "5", "2", "3", "B", "4"])
        XCTAssertNil(c[5].parent)
        XCTAssertEqual(c[6].parent, b.id)
        // A group can't go inside itself.
        XCTAssertFalse(CueTree.move([a.id], to: 3, parent: a.id, in: &c))
    }

    func testGroupAndUngroup() {
        var c = [cue("1"), cue("2"), cue("3"), cue("4")]
        let g = Cue.group(name: "Song")
        CueTree.group([c[1].id, c[2].id], into: g, in: &c)
        XCTAssertEqual(names(c), ["1", "Song", "2", "3", "4"])
        XCTAssertEqual(c[2].parent, g.id)
        XCTAssertEqual(c[3].parent, g.id)
        XCTAssertNil(c[4].parent)
        CueTree.ungroup(g.id, in: &c)
        XCTAssertEqual(names(c), ["1", "2", "3", "4"])
        XCTAssertTrue(c.allSatisfy { $0.parent == nil })
    }

    func testGroupingAGroupMovesItsContents() {
        var (c, a, _) = sample()
        let outer = Cue.group(name: "Set")
        CueTree.group([a.id, c[6].id], into: outer, in: &c)
        XCTAssertEqual(names(c), ["1", "Set", "A", "2", "3", "B", "4", "5"])
        XCTAssertEqual(c[2].parent, outer.id)
        XCTAssertEqual(c[7].parent, outer.id)
        XCTAssertEqual(CueTree.depth(of: 6, in: c), 3)
    }

    func testOldFilesLoadAndGroupsSurviveSaving() throws {
        let old = #"{"format":"gamechanger-cue-list","version":1,"instrumentType":5,"cues":[{"id":"11111111-1111-1111-1111-111111111111","number":"1","name":"A","code":"\#(code)","note":""}]}"#
        let f = try CueListFile.parse(Data(old.utf8))
        XCTAssertFalse(f.cues[0].isGroup)
        XCTAssertNil(f.cues[0].parent)
        let (c, _, b) = sample()
        let back = try CueListFile.parse(try CueListFile(instrumentType: 5, cues: c).json())
        XCTAssertEqual(back.cues, c)
        XCTAssertEqual(back.cues[5].parent, b.id)
    }

    func testDragRowsJoinsTheGroupAbove() {
        // Rows: 1, A, 2, 3, B, 4, 5  (all open)
        var (c, a, b) = sample()
        // Drag "5" (row 6) to just under "3" (before row 4 = B) → inside A, after 3.
        XCTAssertTrue(CueTree.moveRows([6], to: 4, in: &c))
        XCTAssertEqual(names(c), ["1", "A", "2", "3", "5", "B", "4"])
        XCTAssertEqual(c[4].parent, a.id)
        // Drag "1" under group B's heading → first cue in B.
        CueTree.moveRows([0], to: 6, in: &c)
        XCTAssertEqual(names(c), ["A", "2", "3", "5", "B", "1", "4"])
        XCTAssertEqual(c[5].parent, b.id)
        // Fold A; rows are A, then nothing else (B is inside A). Drag A's heading to the end: no change.
        c[0].collapsed = true
        XCTAssertEqual(CueTree.visible(c), [0])
        XCTAssertFalse(CueTree.moveRows([0], to: 1, in: &c))
    }

    func testDragBelowAFoldedGroupJoinsItsEnd() {
        var c = [cue("1"), Cue.group(name: "G"), cue("9")]
        c.insert(cue("2", in: c[1]), at: 2)        // 1, G, 2, 9
        c[1].collapsed = true                      // rows: 1, G, 9
        CueTree.moveRows([0], to: 2, in: &c)       // drop "1" between G and 9
        XCTAssertEqual(names(c), ["G", "2", "1", "9"])
        XCTAssertEqual(c[2].parent, c[0].id)       // inside G, after 2
        XCTAssertTrue(c[0].collapsed)              // G stays folded

        // From below, to the very end of the list, under a folded group.
        var d = [Cue.group(name: "G"), cue("9")]
        d.insert(cue("2", in: d[0]), at: 1)        // G, 2, 9
        d[0].collapsed = true                      // rows: G, 9
        CueTree.moveRows([1], to: 1, in: &d)       // "9" dropped right under G
        XCTAssertEqual(names(d), ["G", "2", "9"])
        XCTAssertEqual(d[2].parent, d[0].id)

        // A folded group dropped under itself doesn't go into itself.
        var e = [Cue.group(name: "G"), cue("9")]
        e.insert(cue("2", in: e[0]), at: 1)
        e[0].collapsed = true
        XCTAssertFalse(CueTree.moveRows([0], to: 1, in: &e))
        XCTAssertEqual(names(e), ["G", "2", "9"])
    }

    func testMoveIntoGroupAbove() {
        var (c, a, _) = sample()
        XCTAssertTrue(CueTree.moveIntoGroupAbove(c[6].id, in: &c))   // "5" → end of A
        XCTAssertEqual(names(c), ["1", "A", "2", "3", "B", "4", "5"])
        XCTAssertEqual(c[6].parent, a.id)
        XCTAssertNil(CueTree.groupAbove(0, in: c))                    // "1" has nothing above
        XCTAssertFalse(CueTree.moveIntoGroupAbove(c[0].id, in: &c))
    }

    func testRevealUnfoldsEveryGroupAroundACue() {
        var (c, _, _) = sample()
        c[1].collapsed = true; c[4].collapsed = true         // fold A and B
        XCTAssertEqual(names(CueTree.visible(c).map { c[$0] }), ["1", "A", "5"])
        XCTAssertTrue(CueTree.reveal(5, in: &c))               // cue 4, inside B inside A
        XCTAssertFalse(c[1].collapsed); XCTAssertFalse(c[4].collapsed)
        XCTAssertEqual(names(CueTree.visible(c).map { c[$0] }), ["1", "A", "2", "3", "B", "4", "5"])
        XCTAssertFalse(CueTree.reveal(5, in: &c))              // already open
        XCTAssertFalse(CueTree.reveal(0, in: &c))              // top-level cue: nothing to open
    }
}
