// The editor's state and everything you can do with it.

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import GCCore

struct Banner: Equatable {
    enum Kind { case info, ok, error }
    var kind: Kind
    var text: String
}

/// Something the wiring grid can edit: a slot, or a cue.
struct GridTarget {
    let id: String
    let get: () -> Preset
    let set: (Preset) -> Void
}

struct LogLine: Identifiable {
    let id = UUID()
    let time: Date
    let kind: LogKind
    let text: String
}

@MainActor
final class AppModel: ObservableObject {
    enum Source { case demo, device, file }

    @Published var type: InstrumentType = InstrumentType.byID(5)!
    @Published var source: Source = .demo
    @Published var sourceName = ""
    @Published var instrument: InstrumentInfo?
    @Published var presets: [SlotPreset] = []
    @Published var baseline: [SlotPreset] = []
    @Published var selected = 0
    @Published var connected = false
    @Published var busy = false
    @Published var banner: Banner?
    @Published var log: [LogLine] = []
    @Published var showAllBanks = false
    /// Slots waiting for the user to confirm a write.
    @Published var pendingWrite: [Int]?
    /// When the instrument dropped off unexpectedly (unplugged, cable fault).
    /// Cleared when it comes back or the user disconnects on purpose.
    @Published var lostConnectionAt: Date?
    /// Try to reconnect by itself after an unexpected disconnect.
    var autoReconnect = true
    /// Called after an unexpected disconnect, and after an automatic reconnect.
    var onLostConnection: () -> Void = {}
    var onReconnected: () -> Void = {}
    private var reconnectTask: Task<Void, Never>?

    let library = PresetLibrary.shared
    private let transport = HIDTransport()
    private var deviceBeforeWrite: (InstrumentInfo, [SlotPreset])?
    /// Remembers a coil's connection while it is switched off.
    private var lastSpan: [String: (Int, Int)] = [:]

    init() {
        transport.onLog = { [weak self] kind, text in self?.addLog(kind, text) }
        transport.onDisconnect = { [weak self] in self?.connectionLost() }
        loadFactory(type)
    }

    // MARK: helpers

    func decoded(_ i: Int) -> Preset { (try? Preset(hex: presets[i].code)) ?? .empty }
    func isChanged(_ i: Int) -> Bool { presets[i].code != baseline[i].code }
    var changedCount: Int { presets.indices.filter(isChanged).count }
    func problems(_ i: Int) -> [Problem] { decoded(i).problems(for: type) }
    func hasError(_ i: Int) -> Bool { problems(i).contains { $0.level == .error } }
    /// What will actually play: coils not wired through are left off.
    func heard(_ i: Int) -> Preset { decoded(i).pruned(output: type.output) }
    func outCode(_ i: Int) -> String { heard(i).hex }

    func addLog(_ kind: LogKind, _ text: String) {
        log.append(LogLine(time: Date(), kind: kind, text: text))
        if log.count > 2000 { log.removeFirst(log.count - 2000) }
    }

    func loadFactory(_ t: InstrumentType) {
        type = t
        source = .demo
        sourceName = ""
        instrument = nil
        presets = library.factoryPresets(for: t)
        snapshotBaseline()
        if !t.slotUsed(selected) { selected = 0 }
    }

    private func snapshotBaseline() { baseline = presets }

    /// Asks before throwing away unsaved edits. True to go ahead.
    func confirmDiscard(_ action: String = "continue") -> Bool {
        let n = changedCount
        if n == 0 { return true }
        let a = NSAlert()
        a.messageText = "Discard unsaved changes?"
        a.informativeText = "You have unsaved changes to \(n) preset\(n > 1 ? "s" : "")."
        a.addButton(withTitle: "Discard")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    func changeType(_ t: InstrumentType) {
        guard t != type else { return }
        if confirmDiscard() { loadFactory(t) } else { objectWillChange.send() }
    }

    // MARK: editing the selected preset

    /// The slot being edited, as a grid target.
    var slotTarget: GridTarget {
        let i = selected
        return GridTarget(id: "slot:\(i)", get: { [unowned self] in self.decoded(i) },
                          set: { [unowned self] p in self.presets[i].code = p.hex })
    }

    func update(_ t: GridTarget? = nil, _ mutate: (inout Preset) -> Void) {
        let t = t ?? slotTarget
        var p = t.get()
        mutate(&p)
        t.set(p)
    }

    func setCoil(_ k: Int, from: Int, to: Int, in target: GridTarget? = nil) {
        let t = target ?? slotTarget
        let c = t.get().coils[k]
        let prev: (Int, Int)? = c.on ? (c.a, c.b) : lastSpan["\(t.id):\(k)"]
        let wasRev = prev.map { $0.0 > $0.1 } ?? false
        let lo = min(from, to), hi = max(from, to)
        update(t) { p in
            p.coils[k] = Coil(on: true, a: wasRev ? hi : lo, b: wasRev ? lo : hi)
            p.mute = false
        }
    }

    func removeCoil(_ k: Int, in target: GridTarget? = nil) {
        let t = target ?? slotTarget
        let c = t.get().coils[k]
        lastSpan["\(t.id):\(k)"] = (c.a, c.b)
        update(t) { p in p.coils[k].on = false; p.coils[k].raw = nil }
    }

    func toggleCoil(_ k: Int, in target: GridTarget? = nil) {
        let t = target ?? slotTarget
        let c = t.get().coils[k]
        if c.on { removeCoil(k, in: t); return }
        let out = type.output
        let span = lastSpan["\(t.id):\(k)"] ?? ((c.a != c.b && c.a <= out && c.b <= out && c.raw == nil) ? (c.a, c.b) : (GC.ground, out))
        update(t) { p in
            p.coils[k] = Coil(on: true, a: span.0, b: span.1)
            p.mute = false
        }
    }

    func flip(_ k: Int, in target: GridTarget? = nil) {
        let t = target ?? slotTarget
        guard t.get().coils[k].on else { return }
        update(t) { p in let a = p.coils[k].a; p.coils[k].a = p.coils[k].b; p.coils[k].b = a }
    }

    func togglePiezo(in target: GridTarget? = nil) {
        guard type.piezo else { return }
        update(target) { p in p.piezo.toggle(); if p.piezo { p.mute = false } }
    }

    func setMute(_ on: Bool) { update { p in p.mute = on } }

    func clearSelected() {
        update { p in
            for k in p.coils.indices { p.coils[k].on = false; p.coils[k].raw = nil }
            p.piezo = false; p.mute = false
        }
    }

    func revertSelected() { presets[selected] = baseline[selected] }

    func revertAll() {
        let a = NSAlert()
        a.messageText = "Undo all changes?"
        a.informativeText = "All presets go back to how they were when they were loaded."
        a.addButton(withTitle: "Undo all")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { presets = baseline }
    }

    // MARK: library

    func loadBank(_ bank: LibraryBank, into letter: Character) {
        let slots = type.bankSlots(letter)
        let changed = slots.filter(isChanged)
        if !changed.isEmpty {
            let a = NSAlert()
            a.messageText = "Replace bank \(letter)?"
            a.informativeText = "\(changed.count) preset\(changed.count > 1 ? "s in it have" : " in it has") unsaved changes."
            a.addButton(withTitle: "Replace")
            a.addButton(withTitle: "Cancel")
            if a.runModal() != .alertFirstButtonReturn { return }
        }
        for (j, slot) in slots.enumerated() where j < bank.presets.count {
            if let sp = library.slotPreset(bank.presets[j], for: type, fallbackName: "\(bank.name) \(j + 1)") { presets[slot] = sp }
        }
        if let first = slots.first { selected = first }
        banner = Banner(kind: .ok, text: "Loaded “\(bank.name)” into bank \(letter). Nothing is on the instrument until you click Write Changes.")
    }

    func loadLibraryPreset(_ id: Int) {
        guard var sp = library.slotPreset(id, for: type) else { return }
        if sp.name.isEmpty { sp.name = presets[selected].name }
        presets[selected] = sp
        banner = Banner(kind: .ok, text: "Put library preset #\(id) in slot \(GC.slots[selected]).")
    }

    // MARK: instrument

    /// The instrument went away without the user asking.
    func connectionLost() {
        connected = false
        lostConnectionAt = Date()
        banner = Banner(kind: .error, text: autoReconnect
            ? "The instrument was disconnected. Trying to reconnect…"
            : "The instrument was disconnected.")
        onLostConnection()
        if autoReconnect { startReconnecting() }
    }

    func startReconnecting() {
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.lostConnectionAt != nil else { return }
                guard (try? self.transport.connect()) != nil else { continue }
                let away = Int(Date().timeIntervalSince(self.lostConnectionAt ?? Date()))
                self.connected = true
                self.lostConnectionAt = nil
                self.addLog(.note, "Reconnected automatically after \(away) s")
                self.banner = Banner(kind: .ok, text: "The instrument is back (it was away for \(away) s).")
                self.onReconnected()
                return
            }
        }
    }

    /// Test hook (GC_TEST_HOOKS=1): behaves as if the guitar came back,
    /// without a real device, so sends fall through to rehearsal.
    func simulateReconnectForTesting() {
        reconnectTask?.cancel()
        reconnectTask = nil
        lostConnectionAt = nil
        addLog(.note, "Test: simulated reconnect")
        banner = Banner(kind: .ok, text: "Test: simulated reconnect.")
        onReconnected()
    }

    func stopReconnecting() {
        reconnectTask?.cancel()
        reconnectTask = nil
        lostConnectionAt = nil
        banner = Banner(kind: .info, text: "Stopped trying to reconnect. Click Connect when the instrument is plugged in again.")
    }

    func toggleConnection() {
        reconnectTask?.cancel()
        reconnectTask = nil
        lostConnectionAt = nil
        if connected {
            transport.disconnect()
            connected = false
            banner = nil
            return
        }
        banner = nil
        do {
            try transport.connect()
            connected = true
            addLog(.note, "Connected")
            Task { await readAll() }
        } catch {
            addLog(.error, error.localizedDescription)
            banner = Banner(kind: .error, text: error.localizedDescription)
        }
    }

    private func readDevice(progress: (Int) -> Void) async throws -> (InstrumentInfo, [SlotPreset], Set<Int>) {
        _ = try await transport.request(.muteOn)
        do {
            let cfg = try await transport.request(.readConfig)
            let mem = try await transport.request(.readMemory)
            let beh = try await transport.request(.readBehavior)
            let sch = try await transport.request(.readSchemeBanks)
            let bat = try? await transport.request(.readBattery)
            let info = InstrumentInfo(config: cfg, memory: mem, behavior: beh, scheme: sch, battery: bat.map { Int($0[0]) })
            var list: [SlotPreset] = []
            var unread = Set<Int>()
            for i in 0..<25 {
                progress(i)
                do {
                    let idb = try await transport.request(.readPresetID, [GC.slotPointer(i)])
                    let code = try await transport.request(.readPreset, [GC.slotPointer(i)])
                    list.append(SlotPreset(id: Int(idb[0]) | Int(idb[1]) << 8, code: Hex.string(Array(code.prefix(16)))))
                } catch {
                    // A model with fewer slots (e.g. Majesty) may not answer for the ones it lacks.
                    if let t = InstrumentType.byID(info.type), !t.slotUsed(i) {
                        addLog(.note, "Slot \(GC.slots[i]) did not answer; this model does not use it.")
                        list.append(.mute)
                        unread.insert(i)
                    } else { throw error }
                }
            }
            _ = try? await transport.request(.muteOff)
            return (info, list, unread)
        } catch {
            if (try? await transport.request(.muteOff)) == nil { addLog(.error, "Could not unmute.") }
            throw error
        }
    }

    func readAll() async {
        guard connected, confirmDiscard() else { return }
        busy = true
        defer { busy = false }
        do {
            let (info, list, _) = try await readDevice { i in self.banner = Banner(kind: .info, text: "Reading preset \(GC.slots[i]) of 25…") }
            guard let t = InstrumentType.byID(info.type) else {
                throw GCError.message("The instrument reported an unknown type (\(info.type)).")
            }
            let oldNames = source == .device ? presets.map(\.name) : []
            type = t
            source = .device
            sourceName = ""
            instrument = info
            presets = list.enumerated().map { i, p in SlotPreset(id: p.id, code: p.code, name: i < oldNames.count ? oldNames[i] : "") }
            snapshotBaseline()
            banner = Banner(kind: .ok, text: "Read all 25 presets from your \(t.name). Use Save Backup to keep a copy on this Mac.")
        } catch {
            addLog(.error, error.localizedDescription)
            banner = Banner(kind: .error, text: "Reading failed: \(error.localizedDescription) The connection log in the Instrument tab shows what was sent and received.")
        }
    }

    /// Re-reads the instrument and lists what differs; the UI then asks to confirm.
    func startWrite() async {
        guard connected else { return }
        busy = true
        let now: (InstrumentInfo, [SlotPreset], Set<Int>)
        do {
            banner = Banner(kind: .info, text: "Checking what is on the instrument now…")
            now = try await readDevice { i in self.banner = Banner(kind: .info, text: "Checking preset \(GC.slots[i]) of 25…") }
        } catch {
            busy = false
            banner = Banner(kind: .error, text: "Could not read the instrument before writing: \(error.localizedDescription)")
            return
        }
        busy = false
        guard now.0.type == type.id else {
            let name = InstrumentType.byID(now.0.type)?.name ?? "type \(now.0.type)"
            banner = Banner(kind: .error, text: "These presets are for a \(type.name), but the connected instrument is a \(name). Nothing was written.")
            return
        }
        let diffs = presets.indices.filter { i in
            type.slotUsed(i) && !now.2.contains(i) && (outCode(i) != now.1[i].code || presets[i].id != now.1[i].id)
        }
        if diffs.isEmpty {
            banner = Banner(kind: .ok, text: "The instrument already has exactly these presets. Nothing to write.")
            return
        }
        let bad = diffs.filter(hasError)
        if !bad.isEmpty {
            banner = Banner(kind: .error, text: "Fix the wiring problems in \(bad.map { GC.slots[$0] }.joined(separator: ", ")) before writing.")
            return
        }
        deviceBeforeWrite = (now.0, now.1)
        pendingWrite = diffs
    }

    func confirmWrite() async {
        guard let slots = pendingWrite, let before = deviceBeforeWrite else { return }
        pendingWrite = nil
        // 1. Backup of what is on the instrument right now.
        do {
            let url = try saveAutomaticBackup(Backup(type: before.0.type, instrument: before.0, presets: before.1), prefix: "before-write")
            addLog(.note, "Saved a backup of the instrument before writing: \(url.path)")
        } catch {
            banner = Banner(kind: .error, text: "Couldn’t save a backup before writing, so nothing was written: \(error.localizedDescription)")
            return
        }
        // Grey (unconnected) coils are dropped, as the official app does.
        for i in slots { presets[i].code = outCode(i) }
        busy = true
        defer { busy = false }
        var failure: Error?
        do {
            _ = try await transport.request(.muteOn)
            for (k, i) in slots.enumerated() {
                banner = Banner(kind: .info, text: "Writing \(GC.slots[i]) (\(k + 1) of \(slots.count))…")
                _ = try await transport.request(.writePresetID, GC.writePresetIDPayload(slot: i, id: presets[i].id))
                _ = try await transport.request(.writePreset, GC.writePresetPayload(slot: i, bytes: try Hex.bytes(presets[i].code)))
            }
        } catch { failure = error }
        _ = try? await transport.request(.muteOff)
        if let failure {
            addLog(.error, failure.localizedDescription)
            banner = Banner(kind: .error, text: "Writing stopped: \(failure.localizedDescription) A backup from before the write is in your Documents › Game Changer Backups folder.")
            return
        }
        // 2. Read back and compare.
        var mismatched: [String] = []
        for s in slots {
            banner = Banner(kind: .info, text: "Checking \(GC.slots[s])…")
            do {
                let code = Hex.string(Array(try await transport.request(.readPreset, [GC.slotPointer(s)]).prefix(16)))
                if code != presets[s].code { mismatched.append("\(GC.slots[s]) (instrument has \(code))") }
            } catch { mismatched.append("could not read back: \(error.localizedDescription)"); break }
        }
        if mismatched.isEmpty {
            source = .device
            instrument = before.0
            snapshotBaseline()
            banner = Banner(kind: .ok, text: "Wrote \(slots.map { GC.slots[$0] }.joined(separator: ", ")) and checked them. Try them on the instrument.")
        } else {
            banner = Banner(kind: .error, text: "Written, but the check found differences: \(mismatched.joined(separator: "; ")). Your backup from before the write is in Documents › Game Changer Backups.")
        }
    }

    func audition() async {
        do {
            _ = try await transport.request(.audition, GC.auditionPayload(id: presets[selected].id, bytes: try Hex.bytes(outCode(selected))))
            banner = Banner(kind: .ok, text: "Sent \(GC.slots[selected]) to the instrument to try out. It isn’t saved; moving the pickup selector goes back to the stored presets.")
        } catch {
            banner = Banner(kind: .error, text: "Could not send the preset to try: \(error.localizedDescription)")
        }
    }

    /// Sends a preset to the instrument to play now, without saving it
    /// (the audition command). Used by the cue list.
    func sendLive(_ preset: Preset, id: Int) async throws {
        guard connected else { throw GCError.message("No instrument is connected.") }
        guard !busy else { throw GCError.message("The instrument is busy reading or writing.") }
        let p = preset.adapted(to: type).pruned(output: type.output)
        _ = try await transport.request(.audition, GC.auditionPayload(id: id, bytes: p.bytes))
    }

    // MARK: drag and drop

    /// A library preset, as dragged onto the cue list.
    func libraryDrag(_ id: Int) -> PresetDrag? {
        guard let code = library.code(id, for: type), let p = try? Preset(hex: code) else { return nil }
        let n = library.names[id]?.0 ?? ""
        return PresetDrag(code: code, name: n.isEmpty ? p.summary(type) : n, presetID: id)
    }

    /// A slot's preset (as it will be heard), as dragged onto the cue list.
    func slotDrag(_ i: Int) -> PresetDrag {
        let p = heard(i)
        return PresetDrag(code: p.hex, name: presets[i].name.isEmpty ? p.summary(type) : presets[i].name, presetID: presets[i].id)
    }

    // MARK: files

    private func backupFileName(_ prefix: String) -> String {
        let serial = (instrument?.serial ?? "").filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HHmm"
        return "gamechanger-\(prefix)\(serial.isEmpty ? "" : "-" + serial)_\(f.string(from: Date())).json"
    }

    private func saveAutomaticBackup(_ b: Backup, prefix: String) throws -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Game Changer Backups")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(backupFileName(prefix))
        try b.json().write(to: url)
        return url
    }

    func saveBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = backupFileName("backup")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Backup(type: type.id, instrument: instrument, presets: presets).json().write(to: url)
            banner = Banner(kind: .ok, text: "Saved all 25 presets to \(url.lastPathComponent).")
        } catch {
            banner = Banner(kind: .error, text: "Couldn’t save: \(error.localizedDescription)")
        }
    }

    func openBackup() {
        guard confirmDiscard() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let b = try Backup.parse(try Data(contentsOf: url))
            guard let t = InstrumentType.byID(b.type) else { throw GCError.message("Unknown instrument type \(b.type) in the file.") }
            type = t
            source = .file
            sourceName = url.lastPathComponent
            instrument = b.instrument
            presets = b.presets
            snapshotBaseline()
            selected = 0
            banner = Banner(kind: .ok, text: "Opened \(url.lastPathComponent) (\(t.name)). Connect the instrument and click Write Changes to put these presets on it.")
        } catch {
            banner = Banner(kind: .error, text: "Couldn’t open that file: \(error.localizedDescription)")
        }
    }
}
