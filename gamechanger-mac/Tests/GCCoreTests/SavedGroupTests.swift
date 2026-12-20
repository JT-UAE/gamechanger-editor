import XCTest
@testable import GCCore

final class SavedGroupTests: XCTestCase {
    let code = "0100000000000061ffffffffffffffff"

    func cue(_ n: String, in g: Cue? = nil) -> Cue {
        var c = Cue(number: n, name: "c\(n)", code: code)
        c.parent = g?.id
        return c
    }

    func names(_ cues: [Cue]) -> [String] { cues.map { $0.isGroup ? $0.name : $0.number } }

    /// 1, [A: 2, 3, [B: 4]], [C: 5], 6
    func sample() -> [Cue] {
        let a = Cue.group(name: "A"), b = Cue.group(name: "B", parent: a.id), c = Cue.group(name: "C")
        return [cue("1"), a, cue("2", in: a), cue("3", in: a), b, cue("4", in: b), c, cue("5", in: c), cue("6")]
    }

    func testLeavingAGroupFoldsIt() {
        var c = sample()
        // From 3 (in A) to 5 (in C): A folds, C is left alone (it's where we are).
        XCTAssertTrue(CueTree.foldLeft(from: c[3].id, to: 7, in: &c))
        XCTAssertTrue(c[1].collapsed); XCTAssertFalse(c[6].collapsed)
        // From 4 (in B in A) to 3 (in A): only B folds.
        c = sample()
        CueTree.foldLeft(from: c[5].id, to: 3, in: &c)
        XCTAssertTrue(c[4].collapsed); XCTAssertFalse(c[1].collapsed)
        // Within the same group nothing folds; from a top-level cue nothing folds.
        c = sample()
        XCTAssertFalse(CueTree.foldLeft(from: c[2].id, to: 3, in: &c))
        XCTAssertFalse(CueTree.foldLeft(from: c[0].id, to: 2, in: &c))
        XCTAssertFalse(CueTree.foldLeft(from: nil, to: 2, in: &c))
    }

    func testExtractTakesTheWholeGroup() {
        let c = sample()
        let a = CueTree.extract(1, from: c)
        XCTAssertEqual(names(a), ["A", "2", "3", "B", "4"])
        let b = CueTree.extract(4, from: c)
        XCTAssertEqual(names(b), ["B", "4"])
        XCTAssertNil(b[0].parent)                                   // stands alone
        XCTAssertEqual(b[1].parent, b[0].id)
    }

    func testTakeOutAndPutBackKeepsIdsAndNumbers() {
        var c = sample()
        let saved = CueTree.extract(1, from: c)
        c.removeSubrange(1..<CueTree.subtreeEnd(1, in: c))
        XCTAssertEqual(names(c), ["1", "C", "5", "6"])
        let r = CueTree.insert(saved: saved, at: 3, parent: nil, in: &c)  // before 6, after group C
        XCTAssertEqual(r, 3..<8)
        XCTAssertEqual(names(c), ["1", "C", "5", "A", "2", "3", "B", "4", "6"])
        XCTAssertEqual(c[3].id, saved[0].id)                        // same ids: nothing clashed
        XCTAssertNil(c[3].parent)
        XCTAssertEqual(c[7].parent, c[6].id)
    }

    func testAddingTheSameGroupTwiceGetsNewIdsAndNumbers() {
        var c = sample()
        let saved = CueTree.extract(6, from: c)                     // C: 5
        CueTree.insert(saved: saved, at: c.count, parent: nil, in: &c)  // at the end, after 6
        XCTAssertEqual(names(c).suffix(2), ["C", "7"])              // 5 is taken: next free after 6
        XCTAssertNotEqual(c[9].id, saved[0].id)
        XCTAssertEqual(c[10].parent, c[9].id)                       // parent remapped to the new id
        XCTAssertEqual(Set(c.map(\.id)).count, c.count)

        // In the middle: between 1 and 2 → 1.5 (whole numbers don't fit).
        var d = sample()
        let a = CueTree.extract(1, from: d)
        CueTree.insert(saved: a, at: 1, parent: nil, in: &d)
        XCTAssertEqual(names(d).prefix(6), ["1", "A", "1.1", "1.2", "B", "1.3"])
        XCTAssertEqual(Set(d.filter { !$0.isGroup }.map(\.number)).count, d.filter { !$0.isGroup }.count)
    }

    func testInsertIntoAGroup() {
        var c = sample()
        let saved = CueTree.extract(6, from: c)
        c.removeSubrange(6...7)
        CueTree.insert(saved: saved, at: 4, parent: c[1].id, in: &c)  // inside A, before B
        XCTAssertEqual(names(c), ["1", "A", "2", "3", "C", "5", "B", "4", "6"])
        XCTAssertEqual(c[4].parent, c[1].id)
        XCTAssertEqual(CueTree.depth(of: 5, in: c), 2)
    }

    func testSavedGroupsFileRoundTrip() throws {
        let c = sample()
        let f = SavedGroupsFile(groups: [CueTree.extract(1, from: c), CueTree.extract(6, from: c)])
        let back = try SavedGroupsFile.parse(try f.json())
        XCTAssertEqual(back.groups.map(names), [["A", "2", "3", "B", "4"], ["C", "5"]])
        XCTAssertThrowsError(try SavedGroupsFile.parse(Data(#"{"format":"x","version":1,"groups":[]}"#.utf8)))
    }

    func testDropSlots() {
        var c = sample()                      // 1, [A: 2, 3, [B: 4]], [C: 5], 6
        let a = c[1].id, b = c[4].id, cc = c[6].id
        // After a cue: straight after, same group.
        XCTAssertTrue(CueTree.slot(after: 2, in: c) == (3, a))
        // After an open group: its first item. After a folded one: its last.
        XCTAssertTrue(CueTree.slot(after: 6, in: c) == (7, cc))
        c[6].collapsed = true
        XCTAssertTrue(CueTree.slot(after: 6, in: c) == (8, cc))
        c[1].collapsed = true
        XCTAssertTrue(CueTree.slot(after: 1, in: c) == (6, a))  // after 4, inside A (not B)
        // Before: same group as the target. Onto a group: its end.
        XCTAssertTrue(CueTree.slot(before: 8, in: c) == (8, nil))
        XCTAssertTrue(CueTree.slot(onto: 4, in: c) == (6, b))
        XCTAssertTrue(CueTree.slot(onto: 0, in: c) == (1, nil))
        XCTAssertTrue(CueTree.slot(after: nil, in: c) == (9, nil))

        // Moving "6" onto folded C puts it at C's end; onto the top edge of "6"'s
        // neighbour keeps it outside.
        let s = CueTree.slot(onto: 6, in: c)
        XCTAssertTrue(CueTree.move([c[8].id], to: s.index, parent: s.parent, in: &c))
        XCTAssertEqual(names(c), ["1", "A", "2", "3", "B", "4", "C", "5", "6"])
        XCTAssertEqual(c[8].parent, cc)
    }

    func testImportMergesBySameGroup() {
        let c = sample()
        let a = CueTree.extract(1, from: c), cg = CueTree.extract(6, from: c)
        var a2 = a; a2[0].name = "A (edited)"
        let r = SavedGroupsFile.merge([a2, cg], into: [a])
        XCTAssertEqual(r.added, 1); XCTAssertEqual(r.replaced, 1)
        XCTAssertEqual(r.groups.map { $0[0].name }, ["A (edited)", "C"])

        // A different group sharing a cue's id gets fresh ids.
        var odd = [Cue.group(name: "D"), a[2]]
        odd[1].parent = odd[0].id
        let r2 = SavedGroupsFile.merge([odd], into: [a])
        XCTAssertEqual(r2.added, 1)
        XCTAssertNotEqual(r2.groups[1][1].id, a[2].id)
        XCTAssertEqual(r2.groups[1][1].parent, r2.groups[1][0].id)
    }
}
