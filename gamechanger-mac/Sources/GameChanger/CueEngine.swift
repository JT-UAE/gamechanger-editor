// The cue list: holds the cues, fires them, and wires up the inputs.

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import GCCore

struct CueTriggerSettings: Codable, Equatable {
    var midiEnabled = true
    var midi = MIDITriggerSettings()
    var oscEnabled = false
    var oscPort: UInt16 = 53001
    var keysEnabled = true
    /// Reconnect by itself if the instrument drops off.
    var autoReconnect = true
    /// After reconnecting, send the current cue again.
    var resendOnReconnect = true

    init() {}

    // Settings saved by an older version may lack newer keys.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let def = CueTriggerSettings()
        midiEnabled = try c.decodeIfPresent(Bool.self, forKey: .midiEnabled) ?? def.midiEnabled
        midi = try c.decodeIfPresent(MIDITriggerSettings.self, forKey: .midi) ?? def.midi
        oscEnabled = try c.decodeIfPresent(Bool.self, forKey: .oscEnabled) ?? def.oscEnabled
        oscPort = try c.decodeIfPresent(UInt16.self, forKey: .oscPort) ?? def.oscPort
        keysEnabled = try c.decodeIfPresent(Bool.self, forKey: .keysEnabled) ?? def.keysEnabled
        autoReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? def.autoReconnect
        resendOnReconnect = try c.decodeIfPresent(Bool.self, forKey: .resendOnReconnect) ?? def.resendOnReconnect
    }
}

/// Dragging a saved group from the library onto the list (plain text).
enum SavedGroupDrag {
    static let prefix = "gamechanger-group:"
    static func text(_ id: UUID) -> String { prefix + id.uuidString }
    static func id(from text: String) -> UUID? {
        text.hasPrefix(prefix) ? UUID(uuidString: String(text.dropFirst(prefix.count))) : nil
    }
}

extension UTType {
    /// A row dragged within the cue list, or out of it onto the Library.
    /// Not plain text, so it's never mistaken for a preset.
    static let cueRow = UTType(exportedAs: "local.gamechanger-editor.cue-row", conformingTo: .data)
}

enum CueField { case number, name, pickups, note, pc }

struct CellRef: Equatable {
    let id: Cue.ID
    let field: CueField
}

struct TriggerEvent: Identifiable {
    let id = UUID()
    let time: Date
    let text: String
    let ok: Bool
}

@MainActor
final class CueEngine: ObservableObject {
    @Published var cues: [Cue] = [] { didSet { save() } }
    /// Groups kept out of the list (songs off the setlist), each followed by
    /// its contents. Shown at the top of the Library panel.
    @Published var savedGroups: [[Cue]] = [] { didSet { saveGroups() } }
    /// The cue that was fired last (what the guitar should be playing).
    @Published var currentID: Cue.ID?
    /// Its index in `cues` (never a group).
    var current: Int? { currentID.flatMap { id in cues.firstIndex { $0.id == id } } }
    @Published var selection = Set<Cue.ID>()
    @Published var settings = CueTriggerSettings() { didSet { if settings != oldValue { settingsChanged(from: oldValue) } } }
    @Published var events: [TriggerEvent] = []
    @Published var midiSources: [String] = []
    @Published var midiError: String?
    @Published var oscListening = false
    @Published var oscError: String?
    /// Set while waiting for a controller to learn: "go" or "back".
    @Published var learning: String?
    @Published var fileName: String?
    enum SidePanel: String { case library, triggers }
    /// What the right-hand panel on the Cues tab shows (nil = hidden).
    @Published var sidePanel: SidePanel? = .library
    /// The cue whose pickups are open in the grid popover.
    @Published var editingPickups: Cue.ID?

    /// Which cell of which row the pointer is over, so a double-click on a
    /// row (handled by the list itself, so single clicks still select and
    /// drags still reorder) knows which cell to edit.
    var hoveredCell: CellRef?
    /// The cell to switch into an edit field now.
    @Published var editingField: CellRef?

    /// Double-click on rows: edit the cell under the pointer.
    func doubleClicked(_ ids: Set<Cue.ID>) {
        // If the pointer's cell wasn't recorded, edit the name.
        guard let h = hoveredCell.flatMap({ ids.contains($0.id) ? $0 : nil })
                ?? (ids.count == 1 ? ids.first.map { CellRef(id: $0, field: .name) } : nil) else { return }
        if h.field == .pickups {
            if cues.first(where: { $0.id == h.id })?.isGroup == false { editingPickups = h.id }
        } else {
            editingField = h
        }
    }

    weak var model: AppModel? {
        didSet {
            guard let model, model !== oldValue else { return }
            model.autoReconnect = settings.autoReconnect
            model.onLostConnection = { [weak self] in self?.connectionLost() }
            model.onReconnected = { [weak self] in self?.reconnected() }
        }
    }
    /// The cue that should be on the guitar but couldn't be sent because it
    /// was disconnected (nil when the guitar has everything).
    @Published var unsent: Cue.ID?
    private let midi = MIDIInput()
    private let osc = OSCListener()
    private var parser: MIDITriggerParser
    private var keyMonitor: Any?
    private var loading = false

    private static let storeURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Game Changer Editor")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cue-list.json")
    }()
    private static let settingsKey = "cueTriggerSettings"
    private static let savedGroupsURL = storeURL.deletingLastPathComponent().appendingPathComponent("saved-groups.json")

    init() {
        var s = CueTriggerSettings()
        if let d = UserDefaults.standard.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode(CueTriggerSettings.self, from: d) { s = saved }
        parser = MIDITriggerParser(settings: s.midi)
        settings = s
        loading = true
        if let d = try? Data(contentsOf: Self.storeURL), let f = try? CueListFile.parse(d) { cues = f.cues }
        if let d = try? Data(contentsOf: Self.savedGroupsURL), let f = try? SavedGroupsFile.parse(d) { savedGroups = f.groups }
        loading = false

        midi.onMessage = { [weak self] m, src in self?.handleMIDI(m, from: src) }
        midi.onSourcesChanged = { [weak self] names in self?.midiSources = names }
        osc.onMessage = { [weak self] m, from in self?.handleOSC(m, from: from) }
        osc.onState = { [weak self] err, listening in
            self?.oscError = err
            self?.oscListening = listening
        }
        applyInputs()
        installKeyMonitor()
    }

    // MARK: inputs

    private func settingsChanged(from old: CueTriggerSettings) {
        parser.settings = settings.midi
        model?.autoReconnect = settings.autoReconnect
        if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: Self.settingsKey) }
        if old.midiEnabled != settings.midiEnabled || old.oscEnabled != settings.oscEnabled || old.oscPort != settings.oscPort {
            applyInputs()
        }
    }

    private func applyInputs() {
        if settings.midiEnabled {
            midi.start()
            midiError = midi.error
        } else {
            midi.stop()
            midiError = nil
        }
        if settings.oscEnabled { osc.start(port: settings.oscPort) } else { osc.stop(); oscListening = false; oscError = nil }
    }

    private func handleMIDI(_ m: [UInt8], from src: String) {
        // A scene CC can arrive with value 0 (scene 1), so "select" learns from any value.
        if let what = learning, m.count >= 3, m[0] & 0xF0 == 0xB0, m[2] > 0 || what == "select", m[1] != 0, m[1] != 32 {
            switch what {
            case "go": settings.midi.goCC = Int(m[1])
            case "back": settings.midi.backCC = Int(m[1])
            default: settings.midi.selectCC = Int(m[1]); settings.midi.selectCCEnabled = true
            }
            learning = nil
            let label = ["go": "GO", "back": "BACK"][what] ?? "the cue-select CC"
            note("Learned CC \(m[1]) as \(label) from \(src)", ok: true)
            return
        }
        if let t = parser.handle(m, from: src) { perform(t.command, source: t.source) }
    }

    private func handleOSC(_ m: OSCMessage, from: String) {
        if let c = OSC.command(m) {
            perform(c, source: "OSC \(m.address) from \(from)")
        } else if m.args.count == 1, [.int(0), .float(0), .bool(false)].contains(m.args[0]) {
            return  // button release
        } else if m.address.lowercased().hasPrefix("/gc") || m.address.lowercased().hasPrefix("/cue") || m.address.lowercased() == "/go" {
            note("OSC \(m.address) from \(from) isn’t a command this app knows", ok: false)
        }
    }

    /// Page-turner pedals in keyboard mode, and the keyboard itself.
    /// Works while this app is in front and you're not typing in a field.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.settings.keysEnabled, !self.cues.isEmpty else { return e }
            if e.modifierFlags.intersection([.command, .control, .option]).isEmpty == false { return e }
            if let r = NSApp.keyWindow?.firstResponder, r is NSTextView { return e }
            if NSApp.keyWindow?.attachedSheet != nil { return e }
            let tabOnly: Set<UInt16> = [49, 124, 123]   // space, →, ←: Cues tab only
            if tabOnly.contains(e.keyCode) && !self.cuesTabVisible { return e }
            switch e.keyCode {
            case 49, 124, 121:    // space, →, page down
                self.perform(.go, source: "Key \(Self.keyName(e.keyCode))"); return nil
            case 123, 116:        // ←, page up
                self.perform(.back, source: "Key \(Self.keyName(e.keyCode))"); return nil
            default:
                return e
            }
        }
    }

    /// Space, → and ← are only taken while the Cues tab is showing;
    /// Page Up/Down (what most page-turner pedals send) work from any tab.
    var cuesTabVisible = false

    private static func keyName(_ c: UInt16) -> String {
        [49: "Space", 124: "→", 121: "Page Down", 123: "←", 116: "Page Up"][c] ?? "\(c)"
    }

    // MARK: connection

    var unsentIndex: Int? { unsent.flatMap { id in cues.firstIndex { $0.id == id } } }

    private func connectionLost() {
        note("Guitar disconnected\(current.map { " while on cue \(cues[$0].number)" } ?? "")", ok: false)
        if let c = current { unsent = cues[c].id }
    }

    private func reconnected() {
        guard let i = unsentIndex ?? current, cues.indices.contains(i) else {
            note("Guitar reconnected", ok: true); unsent = nil; return
        }
        guard settings.resendOnReconnect else {
            note("Guitar reconnected (cue \(cues[i].number) not re-sent: that option is off)", ok: true)
            return
        }
        fire(i, source: "Reconnect")
    }

    // MARK: firing

    func perform(_ c: CueCommand, source: String) {
        switch c {
        case .go:
            let play = CueTree.playable(cues)
            guard let last = play.last else { return note("\(source): GO, but the cue list has no cues", ok: false) }
            guard let next = nextIndex else { return note("\(source): GO, but cue \(cues[last].number) is the last cue", ok: false) }
            fire(next, source: source)
        case .back:
            guard let prev = previousIndex else { return note("\(source): BACK, but there’s no earlier cue", ok: false) }
            fire(prev, source: source)
        case .cue(let n):
            guard let i = CueNumbers.index(of: n, in: cues) else { return note("\(source): there’s no cue \(n)", ok: false) }
            fire(i, source: source)
        case .position(let i):
            let play = CueTree.playable(cues)
            guard i < play.count else { return note("\(source): there’s no cue at position \(i) (positions go up to \(play.count - 1))", ok: false) }
            fire(play[i], source: source)
        case .preset(let hex):
            guard let p = try? Preset(hex: hex) else { return }
            send(p, id: 0, cue: nil, label: "preset \(hex)", source: source)
        }
    }

    /// The next and previous playable cues: GO and BACK walk through groups,
    /// folded or not, in list order.
    var nextIndex: Int? {
        let play = CueTree.playable(cues)
        guard let cur = current else { return play.first }
        return play.first { $0 > cur }
    }
    var previousIndex: Int? {
        guard let cur = current else { return nil }
        return CueTree.playable(cues).last { $0 < cur }
    }

    /// Position among playable cues (what Program Change n selects), or nil for a group.
    func position(of id: Cue.ID) -> Int? {
        var n = 0
        for c in cues where !c.isGroup {
            if c.id == id { return n }
            n += 1
        }
        return nil
    }

    /// Fires cue i; a group fires the first cue inside it.
    func fire(_ i: Int, source: String) {
        guard cues.indices.contains(i) else { return }
        if cues[i].isGroup {
            guard let first = CueTree.firstPlayable(in: i, of: cues) else {
                return note("\(source): group \(groupLabel(cues[i])) has no cues in it", ok: false)
            }
            return fire(first, source: source)
        }
        // Like QLab: a group opens when a cue inside it plays, whether it was
        // fired by GO, a click, MIDI or OSC, and folds again once the
        // playhead moves to a cue outside it.
        var c = cues
        let folded = CueTree.foldLeft(from: currentID, to: i, in: &c)
        if CueTree.reveal(i, in: &c) || folded { cues = c }
        let cue = cues[i]
        currentID = cue.id
        selection = [cue.id]
        guard let p = try? Preset(hex: cue.code) else { return note("Cue \(cue.number) has an invalid preset", ok: false) }
        let inGroups = CueTree.ancestors(of: i, in: cues).map { cues[$0].name }.filter { !$0.isEmpty }
        let label = "cue \(cue.number) \(cue.name.isEmpty ? "" : "“\(cue.name)”")" + (inGroups.isEmpty ? "" : " in \(inGroups.joined(separator: " › "))")
        send(p, id: cue.presetID ?? 0, cue: i, label: label, source: source)
    }

    func groupLabel(_ g: Cue) -> String {
        [g.number, g.name.isEmpty ? "" : "“\(g.name)”"].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func send(_ p: Preset, id: Int, cue index: Int?, label: String, source: String) {
        guard let model else { return }
        guard model.connected else {
            if model.lostConnectionAt != nil {
                if let index { unsent = cues[index].id }
                note("\(source) → \(label): NOT on the guitar (disconnected)\(settings.resendOnReconnect && model.autoReconnect ? "; it will be sent on reconnect" : "")", ok: false)
            } else {
                note("\(source) → \(label) (rehearsal: no instrument connected)", ok: true)
            }
            return
        }
        Task {
            do {
                try await model.sendLive(p, id: id)
                if index != nil { self.unsent = nil }
                note("\(source) → \(label)", ok: true)
            } catch {
                if let index, self.cues.indices.contains(index) { self.unsent = self.cues[index].id }
                note("\(source) → \(label) failed: \(error.localizedDescription)", ok: false)
            }
        }
    }

    private func note(_ text: String, ok: Bool) {
        events.insert(TriggerEvent(time: Date(), text: text, ok: ok), at: 0)
        if events.count > 200 { events.removeLast(events.count - 200) }
    }

    // MARK: editing

    /// Where something dropped on (or added after) item i goes; see CueTree.slot.
    func slot(after i: Int?) -> (index: Int, parent: Cue.ID?) { CueTree.slot(after: i, in: cues) }
    func slot(before i: Int) -> (index: Int, parent: Cue.ID?) { CueTree.slot(before: i, in: cues) }
    func slot(onto i: Int) -> (index: Int, parent: Cue.ID?) { CueTree.slot(onto: i, in: cues) }

    /// A row dragged to a new place. If it's part of the selection, the
    /// whole selection moves with it.
    func moveDropped(_ id: Cue.ID, to s: (index: Int, parent: Cue.ID?)) {
        let ids = selection.contains(id) ? selection : [id]
        var c = cues
        guard CueTree.move(ids, to: s.index, parent: s.parent, in: &c) else { return }
        cues = c
        selection = ids
    }

    /// A row dropped on the Library: groups are saved and leave the list.
    func rowDroppedOnLibrary(_ id: Cue.ID) {
        guard let c = cues.first(where: { $0.id == id }) else { return }
        guard c.isGroup else {
            model?.banner = Banner(kind: .info, text: "Only groups can go in the Library. Put the cue in a group first (⇧⌘G).")
            return
        }
        sendToLibrary(selection.contains(id) ? selectedGroupIDs : [id], remove: true)
    }

    func addCue(from preset: Preset, name: String, presetID: Int?, after index: Int?) {
        let s = slot(after: index)
        insertCue(from: preset, name: name, presetID: presetID, at: s.index, parent: s.parent)
    }

    /// Inserts a cue at a position, numbering it between the cues either side
    /// (e.g. 2.5 between 2 and 3) or after the last numbered cue.
    func insertCue(from preset: Preset, name: String, presetID: Int?, at position: Int, parent: Cue.ID? = nil) {
        let type = model?.type ?? InstrumentType.byID(5)!
        let at = min(max(position, 0), cues.count)
        let prev = cues[..<at].last { !$0.isGroup }
        let next = cues[at...].first { !$0.isGroup }
        let number: String
        if let next {
            if let before = Double(prev?.number ?? "0"), let after = Double(next.number), after > before {
                let mid = (before + after) / 2
                number = mid == mid.rounded() ? String(Int(mid)) : String(format: "%g", mid)
            } else {
                number = ""   // can't fit a number between these; leave it for the user (or Renumber)
            }
        } else {
            number = CueNumbers.next(after: cues)
        }
        var cue = Cue(number: number, name: name.isEmpty ? preset.summary(type) : name, code: preset.hex, presetID: presetID)
        cue.parent = parent
        cues.insert(cue, at: at)
        selection = [cue.id]
    }

    /// Dropped between cues (or below the last one).
    func insert(_ drags: [PresetDrag], at position: Int, parent: Cue.ID? = nil) {
        var at = position
        for d in drags {
            guard let p = try? Preset(hex: d.code) else { continue }
            insertCue(from: p, name: d.name, presetID: d.presetID, at: at, parent: parent)
            at += 1
        }
    }

    /// Dropped onto a cue: its preset changes, its number, name and note stay.
    /// Dropped onto a group: added at the end of the group.
    func replace(_ id: Cue.ID, with d: PresetDrag) {
        guard let i = cues.firstIndex(where: { $0.id == id }), (try? Preset(hex: d.code)) != nil else { return }
        if cues[i].isGroup {
            insert([d], at: CueTree.subtreeEnd(i, in: cues), parent: id)
            if cues[i].collapsed { cues[i].collapsed = false }
            return
        }
        cues[i].code = d.code
        cues[i].presetID = d.presetID
        selection = [id]
        model?.banner = Banner(kind: .ok, text: "Cue \(cues[i].number) now uses \(d.name.isEmpty ? "that preset" : "“\(d.name)”").")
    }

    func addFromSelectedSlot() {
        guard let model else { return }
        let i = model.selected
        let p = model.heard(i)
        let slotName = model.presets[i].name
        addCue(from: p, name: slotName.isEmpty ? p.summary(model.type) : slotName,
               presetID: model.presets[i].id, after: selectedIndex)
    }

    func replaceWithSelectedSlot() {
        guard let model, let i = selectedCueIndex else { return }
        cues[i].code = model.heard(model.selected).hex
        cues[i].presetID = model.presets[model.selected].id
    }

    /// Puts the cue's preset into the selected slot so it can be edited with the grid.
    func editInSelectedSlot() {
        guard let model, let i = selectedCueIndex else { return }
        let s = model.selected
        model.presets[s].code = cues[i].code
        if let id = cues[i].presetID { model.presets[s].id = id }
        model.banner = Banner(kind: .info, text: "Copied cue \(cues[i].number) into \(GC.slots[s]). Edit it on the Preset tab, then click Replace on the Cues tab to put it back in the cue.")
    }

    var selectedIndex: Int? {
        cues.lastIndex { selection.contains($0.id) }
    }

    /// The selected item if it's a cue (not a group).
    var selectedCueIndex: Int? {
        selectedIndex.flatMap { cues[$0].isGroup ? nil : $0 }
    }

    /// Deletes the selected items; a group goes with everything in it.
    func deleteSelected() {
        let bs = CueTree.blocks(selection, in: cues)
        let ids = Set(bs.flatMap { $0 }.map { cues[$0].id })
        let hidden = ids.subtracting(selection).filter { id in cues.contains { $0.id == id && !$0.isGroup } }.count
        if hidden > 0 {
            let a = NSAlert()
            a.messageText = "Delete the group and the \(hidden == 1 ? "cue" : "\(hidden) cues") in it?"
            a.informativeText = "To keep the cues, use Ungroup instead."
            a.addButton(withTitle: "Delete")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        cues.removeAll { ids.contains($0.id) }
        if let c = currentID, ids.contains(c) { currentID = nil }
        selection = []
    }

    // MARK: groups

    /// The rows shown in the list (folded groups hide their contents).
    var visibleIDs: [Cue.ID] { CueTree.visible(cues).map { cues[$0].id } }


    /// Moves the selected items into the group just above them.
    func moveIntoGroupAbove() {
        var c = cues
        for i in cues.indices where selection.contains(cues[i].id) {
            CueTree.moveIntoGroupAbove(cues[i].id, in: &c)
        }
        // Show where they went.
        for i in c.indices where c[i].isGroup && c[i].collapsed && c.contains(where: { selection.contains($0.id) && $0.parent == c[i].id }) {
            c[i].collapsed = false
        }
        cues = c
    }

    var canMoveIntoGroupAbove: Bool {
        cues.indices.contains { selection.contains(cues[$0].id) && CueTree.groupAbove($0, in: cues) != nil }
    }

    /// Puts the selected items into a new group, or adds an empty group
    /// after the selection if nothing is selected.
    func groupSelected() {
        let g = Cue.group(name: "Group")
        if selection.isEmpty {
            let s = slot(after: selectedIndex)
            var g2 = g; g2.parent = s.parent
            cues.insert(g2, at: s.index)
        } else {
            var c = cues
            CueTree.group(selection, into: g, in: &c)
            cues = c
        }
        selection = [g.id]
        editingField = CellRef(id: g.id, field: .name)
    }

    func ungroupSelected() {
        var c = cues
        for g in cues where g.isGroup && selection.contains(g.id) { CueTree.ungroup(g.id, in: &c) }
        cues = c
    }

    /// Moves the selected items out of the group they're in, to just after it.
    func moveOutOfGroup() {
        var c = cues
        for id in selection {
            guard let i = c.firstIndex(where: { $0.id == id }), let p = c[i].parent,
                  let g = c.firstIndex(where: { $0.id == p }) else { continue }
            CueTree.move([id], to: CueTree.subtreeEnd(g, in: c), parent: c[g].parent, in: &c)
        }
        cues = c
    }

    var canMoveOut: Bool { cues.contains { selection.contains($0.id) && $0.parent != nil } }
    var canUngroup: Bool { cues.contains { selection.contains($0.id) && $0.isGroup } }

    func toggleCollapsed(_ id: Cue.ID) {
        guard let i = cues.firstIndex(where: { $0.id == id && $0.isGroup }) else { return }
        cues[i].collapsed.toggle()
    }

    func setAllCollapsed(_ folded: Bool) {
        for i in cues.indices where cues[i].isGroup { cues[i].collapsed = folded }
    }

    /// Cues inside group i (at any depth).
    func cueCount(inGroup i: Int) -> Int {
        (i + 1..<CueTree.subtreeEnd(i, in: cues)).filter { !cues[$0].isGroup }.count
    }

    /// Why a cue number can't be used, or nil if it can.
    func numberProblem(_ n: String, for id: Cue.ID) -> String? {
        let isGroup = cues.first { $0.id == id }?.isGroup ?? false
        if n.isEmpty { return isGroup ? nil : "A cue needs a number." }
        if let other = cues.first(where: { $0.id != id && CueNumbers.same($0.number, n) }) {
            return "There’s already a cue \(other.number) (“\(other.name)”). Cue numbers must be different so MIDI Show Control and OSC can find the right one."
        }
        return nil
    }

    /// Moves a cue to a position among the playable cues (the same number as
    /// its Program Change), into whatever group the cue already there is in.
    func moveCue(_ id: Cue.ID, toPosition n: Int) {
        let play = CueTree.playable(cues)
        guard let from = position(of: id), !play.isEmpty else { return }
        let to = min(max(n, 0), play.count - 1)
        guard to != from else { return }
        let target = play[to]
        var c = cues
        CueTree.move([id], to: to > from ? target + 1 : target, parent: cues[target].parent, in: &c)
        cues = c
        selection = [id]
    }

    /// Lets the wiring grid edit a cue's preset.
    func gridTarget(_ id: Cue.ID, type: InstrumentType) -> GridTarget {
        GridTarget(id: "cue:\(id)",
                   get: { [unowned self] in
                       (self.cues.first { $0.id == id }).flatMap { try? Preset(hex: $0.code) }?.adapted(to: type) ?? .empty
                   },
                   set: { [unowned self] p in
                       if let i = self.cues.firstIndex(where: { $0.id == id }) { self.cues[i].code = p.hex }
                   })
    }

    /// Numbers the cues 1, 2, 3… in playing order. Groups keep their numbers
    /// unless one would clash, in which case it's cleared.
    func renumber() {
        var c = cues
        var n = 0
        for i in c.indices where !c[i].isGroup { n += 1; c[i].number = String(n) }
        for i in c.indices where c[i].isGroup && !c[i].number.isEmpty {
            if c.contains(where: { !$0.isGroup && CueNumbers.same($0.number, c[i].number) }) { c[i].number = "" }
        }
        cues = c
    }

    func reset() { currentID = nil }

    // MARK: saved groups

    /// The outermost selected groups.
    var selectedGroupIDs: [Cue.ID] {
        CueTree.blocks(selection, in: cues).compactMap { b in cues[b.lowerBound].isGroup ? cues[b.lowerBound].id : nil }
    }

    func isInList(_ saved: [Cue]) -> Bool {
        guard let id = saved.first?.id else { return false }
        return cues.contains { $0.id == id }
    }

    /// Saves groups (with everything in them) to the library. A group that
    /// came from the library replaces its saved copy. `remove` takes them out
    /// of the cue list too.
    func sendToLibrary(_ ids: [Cue.ID], remove: Bool) {
        var lib = savedGroups, names: [String] = [], gone = Set<Cue.ID>()
        for id in ids {
            guard let i = cues.firstIndex(where: { $0.id == id }), cues[i].isGroup else { continue }
            var g = CueTree.extract(i, from: cues)
            g[0].collapsed = false
            if let k = lib.firstIndex(where: { $0.first?.id == id }) { lib[k] = g } else { lib.append(g) }
            names.append("“\(g[0].name.isEmpty ? "Group" : g[0].name)”")
            gone.formUnion(g.map(\.id))
        }
        guard !names.isEmpty else { return }
        savedGroups = lib
        if remove {
            cues.removeAll { gone.contains($0.id) }
            if let c = currentID, gone.contains(c) { currentID = nil }
            selection = []
        }
        let what = names.count == 1 ? names[0] : "\(names.count) groups"
        model?.banner = Banner(kind: .ok, text: remove
            ? "Moved \(what) to the Library. Drag it back onto the list, or click ⊕, to add it again."
            : "Saved a copy of \(what) in the Library.")
        sidePanel = .library
    }

    /// Puts a saved group into the list.
    func addSaved(_ id: UUID, at index: Int, parent: Cue.ID?) {
        guard let g = savedGroups.first(where: { $0.first?.id == id }) else { return }
        var c = cues
        let r = CueTree.insert(saved: g, at: index, parent: parent, in: &c)
        cues = c
        guard !r.isEmpty else { return }
        selection = [cues[r.lowerBound].id]
        let changed = zip(g, cues[r]).filter { !$0.isGroup && $0.number != $1.number }.count
        let n = g.filter { !$0.isGroup }.count
        var msg = "Added “\(g[0].name)” (\(n == 1 ? "1 cue" : "\(n) cues")) to the cue list."
        if changed > 0 { msg += " \(changed == 1 ? "1 cue number was" : "\(changed) cue numbers were") already in use, so \(changed == 1 ? "it was" : "they were") renumbered." }
        model?.banner = Banner(kind: .ok, text: msg)
    }

    /// ⊕ in the library: after the selected cue.
    func addSavedAfterSelection(_ id: UUID) {
        let s = slot(after: selectedIndex)
        addSaved(id, at: s.index, parent: s.parent)
    }

    /// Saves all saved groups to a file of your choice (backup, another Mac).
    func exportSavedGroups() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "saved-groups.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SavedGroupsFile(groups: savedGroups).json().write(to: url)
            let n = savedGroups.count
            model?.banner = Banner(kind: .ok, text: "Exported \(n == 1 ? "1 saved group" : "\(n) saved groups") to \(url.lastPathComponent).")
        } catch {
            model?.banner = Banner(kind: .error, text: "Couldn’t export the saved groups: \(error.localizedDescription)")
        }
    }

    /// Adds the groups in an exported file to the Library. Groups already
    /// there are updated; nothing is removed.
    func importSavedGroups() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let f = try SavedGroupsFile.parse(try Data(contentsOf: url))
            for g in f.groups {
                for c in g where !c.isGroup && (try? Preset(hex: c.code)) == nil {
                    throw GCError.message("Cue \(c.number) in “\(g[0].name)” has a preset code that isn’t 16 bytes.")
                }
            }
            guard !f.groups.isEmpty else {
                model?.banner = Banner(kind: .info, text: "\(url.lastPathComponent) has no saved groups in it.")
                return
            }
            let r = SavedGroupsFile.merge(f.groups, into: savedGroups)
            savedGroups = r.groups
            sidePanel = .library
            var parts: [String] = []
            if r.added > 0 { parts.append("added \(r.added == 1 ? "1 group" : "\(r.added) groups")") }
            if r.replaced > 0 { parts.append("updated \(r.replaced == 1 ? "1 group that was" : "\(r.replaced) groups that were") already there") }
            model?.banner = Banner(kind: .ok, text: "Imported from \(url.lastPathComponent): " + parts.joined(separator: ", ") + ".")
        } catch {
            model?.banner = Banner(kind: .error, text: "Couldn’t import saved groups: \(error.localizedDescription)")
        }
    }

    func deleteSaved(_ id: UUID) {
        guard let g = savedGroups.first(where: { $0.first?.id == id }) else { return }
        let a = NSAlert()
        a.messageText = "Delete “\(g[0].name)” from the Library?"
        a.informativeText = isInList(g) ? "It stays in the cue list." : "It isn’t in the cue list, so its cues will be gone."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        savedGroups.removeAll { $0.first?.id == id }
    }

    // MARK: drops

    /// Text dropped on the list: presets, or saved groups from the library.
    func drop(_ texts: [String], at position: Int, parent: Cue.ID?) {
        var at = position
        for t in texts {
            if let id = SavedGroupDrag.id(from: t) {
                let before = cues.count
                addSaved(id, at: at, parent: parent)
                at += cues.count - before
            } else if let d = PresetDrag(text: t) {
                insert([d], at: at, parent: parent)
                at += 1
            }
        }
    }

    /// Dropped on the middle of a row: a preset replaces a cue's pickups or
    /// joins the end of a group; a saved group goes inside a group or after a cue.
    func drop(_ texts: [String], onto id: Cue.ID) {
        guard let i = cues.firstIndex(where: { $0.id == id }) else { return }
        if texts.contains(where: { SavedGroupDrag.id(from: $0) != nil }) {
            let s = slot(onto: i)
            drop(texts, at: s.index, parent: s.parent)
        } else if let d = texts.lazy.compactMap(PresetDrag.init(text:)).first {
            replace(id, with: d)
        }
    }

    // MARK: files

    private func save() {
        guard !loading, let data = try? CueListFile(instrumentType: model?.type.id ?? 5, cues: cues).json() else { return }
        try? data.write(to: Self.storeURL)
    }

    private func saveGroups() {
        guard !loading, let data = try? SavedGroupsFile(groups: savedGroups).json() else { return }
        try? data.write(to: Self.savedGroupsURL)
    }

    func saveFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = fileName ?? "cue-list.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try CueListFile(instrumentType: model?.type.id ?? 5, cues: cues).json().write(to: url)
            fileName = url.lastPathComponent
            model?.banner = Banner(kind: .ok, text: "Saved \(cues.filter { !$0.isGroup }.count) cues to \(url.lastPathComponent).")
        } catch {
            model?.banner = Banner(kind: .error, text: "Couldn’t save the cue list: \(error.localizedDescription)")
        }
    }

    func openFile() {
        if !cues.isEmpty {
            let a = NSAlert()
            a.messageText = "Replace the current cue list?"
            a.informativeText = "The \(cues.count) cues in the list now will be replaced. Save them first if you want to keep them."
            a.addButton(withTitle: "Replace")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let f = try CueListFile.parse(try Data(contentsOf: url))
            cues = f.cues
            currentID = nil
            selection = []
            fileName = url.lastPathComponent
            var msg = "Opened \(f.cues.filter { !$0.isGroup }.count) cues from \(url.lastPathComponent)."
            if let m = model, f.instrumentType != m.type.id, let t = InstrumentType.byID(f.instrumentType) {
                msg += " They were made for a \(t.name); they’ll be adapted to the \(m.type.name) when fired."
            }
            model?.banner = Banner(kind: .ok, text: msg)
        } catch {
            model?.banner = Banner(kind: .error, text: "Couldn’t open that cue list: \(error.localizedDescription)")
        }
    }
}
