import SwiftUI
import GCCore

// MARK: - App

@main
struct GameChangerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @StateObject private var cues = CueEngine()

    var body: some Scene {
        WindowGroup("Game Changer") {
            ContentView()
                .environmentObject(model)
                .environmentObject(cues)
                .frame(minWidth: 1200, minHeight: 660)
                .onAppear { delegate.model = model; cues.model = model }
        }
        .defaultSize(width: 1260, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Backup…") { model.openBackup() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save Backup…") { model.saveBackup() }.keyboardShortcut("s")
            }
            CommandMenu("Instrument") {
                Button(model.connected ? "Disconnect" : "Connect") { model.toggleConnection() }.keyboardShortcut("k")
                Button("Read from Instrument") { Task { await model.readAll() } }.keyboardShortcut("r").disabled(!model.connected || model.busy)
                Button("Write Changes…") { Task { await model.startWrite() } }.keyboardShortcut("w", modifiers: [.command, .shift]).disabled(!model.connected || model.busy)
                Divider()
                Button("Hear Selected Preset") { Task { await model.audition() } }.keyboardShortcut("h", modifiers: [.command, .shift]).disabled(!model.connected || model.busy)
            }
            CommandMenu("Cues") {
                Button("GO") { cues.perform(.go, source: "Menu") }.keyboardShortcut(.return, modifiers: [.command])
                Button("Back") { cues.perform(.back, source: "Menu") }.keyboardShortcut(.delete, modifiers: [.command, .shift])
                Divider()
                Button("Add Selected Slot as Cue") { cues.addFromSelectedSlot() }.keyboardShortcut("e", modifiers: [.command, .shift])
                Divider()
                Button("Group Selected Cues") { cues.groupSelected() }.keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Ungroup") { cues.ungroupSelected() }.disabled(!cues.canUngroup)
                Button("Move Into Group Above") { cues.moveIntoGroupAbove() }.keyboardShortcut("]", modifiers: [.command]).disabled(!cues.canMoveIntoGroupAbove)
                Button("Move Out of Group") { cues.moveOutOfGroup() }.keyboardShortcut("[", modifiers: [.command]).disabled(!cues.canMoveOut)
                Button("Fold All Groups") { cues.setAllCollapsed(true) }.disabled(!cues.cues.contains { $0.isGroup })
                Button("Unfold All Groups") { cues.setAllCollapsed(false) }.disabled(!cues.cues.contains { $0.isGroup })
                Button("Move Group to Library") { cues.sendToLibrary(cues.selectedGroupIDs, remove: true) }
                    .keyboardShortcut("l", modifiers: [.command, .option]).disabled(cues.selectedGroupIDs.isEmpty)
                Button("Copy Group to Library") { cues.sendToLibrary(cues.selectedGroupIDs, remove: false) }.disabled(cues.selectedGroupIDs.isEmpty)
                Button("Export Saved Groups…") { cues.exportSavedGroups() }.disabled(cues.savedGroups.isEmpty)
                Button("Import Saved Groups…") { cues.importSavedGroups() }
                Divider()
                Button("Open Cue List…") { cues.openFile() }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Save Cue List…") { cues.saveFile() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(cues.cues.isEmpty)
                // Test hooks for checking the disconnect handling without a
                // guitar. Only shown when launched with GC_TEST_HOOKS=1.
                if ProcessInfo.processInfo.environment["GC_TEST_HOOKS"] == "1" {
                    Divider()
                    Button("Test: Simulate Disconnect") { model.connectionLost() }
                    Button("Test: Simulate Reconnect") { model.simulateReconnectForTesting() }
                }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        return MainActor.assumeIsolated { model.confirmDiscard() } ? .terminateNow : .terminateCancel
    }
}

// MARK: - Main window

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab = 0

    var body: some View {
        NavigationSplitView {
            SlotList()
                .navigationSplitViewColumnWidth(min: 250, ideal: 290)
        } detail: {
            VStack(spacing: 0) {
                if let b = model.banner { BannerView(banner: b) }
                Picker("", selection: $tab) {
                    Text("Preset").tag(0)
                    Text("Preset Library").tag(1)
                    Text("Cues").tag(3)
                    Text("Instrument").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 520)
                .padding(.top, 12)
                switch tab {
                case 0: PresetEditor()
                case 1: LibraryView()
                case 3: CueListView()
                default: InstrumentView()
                }
            }
        }
        .toolbar { MainToolbar() }
        .sheet(isPresented: Binding(get: { model.pendingWrite != nil }, set: { if !$0 { model.pendingWrite = nil } })) {
            WriteSheet()
        }
        .navigationTitle(model.type.name)
        .navigationSubtitle(subtitle)
    }

    var subtitle: String {
        switch model.source {
        case .demo: return "Factory presets (not read from an instrument)"
        case .device: return model.connected ? "Connected" : "Read from instrument"
        case .file: return model.sourceName
        }
    }
}

struct MainToolbar: ToolbarContent {
    @EnvironmentObject var model: AppModel

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Picker("Instrument type", selection: Binding(get: { model.type }, set: { model.changeType($0) })) {
                ForEach(InstrumentType.all) { Text($0.name).tag($0) }
            }
            .pickerStyle(.menu)
            .frame(width: 230)
            .disabled(model.connected || model.busy)
            .help("Pick your model to see its factory presets. When an instrument is connected, it tells the app its model.")
        }
        ToolbarItemGroup {
            Button { model.openBackup() } label: { Label("Open Backup", systemImage: "folder") }.help("Open a backup file")
            Button { model.saveBackup() } label: { Label("Save Backup", systemImage: "square.and.arrow.down") }.help("Save all 25 presets to a file")
            Button { model.revertAll() } label: { Label("Undo All Changes", systemImage: "arrow.uturn.backward") }
                .disabled(model.changedCount == 0 || model.busy)
                .help("Undo all changes since the presets were loaded")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.toggleConnection() } label: {
                Label(model.connected ? "Disconnect" : "Connect", systemImage: model.connected ? "cable.connector.slash" : "cable.connector")
            }
            .disabled(model.busy)
            Button { Task { await model.readAll() } } label: { Label("Read", systemImage: "square.and.arrow.down.on.square") }
                .disabled(!model.connected || model.busy)
                .help("Read all presets from the instrument")
            Button { Task { await model.startWrite() } } label: { Label("Write Changes…", systemImage: "square.and.arrow.up.on.square") }
                .disabled(!model.connected || model.busy)
                .help("Write changed presets to the instrument (asks first, and saves a backup)")
        }
    }
}

struct BannerView: View {
    let banner: Banner
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: banner.kind == .error ? "exclamationmark.triangle.fill" : banner.kind == .ok ? "checkmark.circle.fill" : "info.circle.fill")
                .foregroundStyle(banner.kind == .error ? .red : banner.kind == .ok ? .green : .blue)
            Text(banner.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button { model.banner = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(10)
        .background(banner.kind == .error ? Color.red.opacity(0.12) : banner.kind == .ok ? Color.green.opacity(0.12) : Color.blue.opacity(0.1))
    }
}

// MARK: - Slot list

struct SlotList: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.selected }, set: { if let v = $0 { model.selected = v } })) {
            Section("Bank A") { rows(0..<5) }
            Section("Bank B") { rows(5..<10) }
            Section("Bank Z") { rows(10..<25) }
        }
        .listStyle(.sidebar)
    }

    func rows(_ r: Range<Int>) -> some View {
        ForEach(Array(r), id: \.self) { i in SlotRow(i: i).tag(i) }
    }
}

struct SlotRow: View {
    let i: Int
    @EnvironmentObject var model: AppModel

    var body: some View {
        let used = model.type.slotUsed(i)
        HStack(spacing: 8) {
            Text(GC.slots[i]).font(.system(.body, design: .rounded).weight(.semibold)).frame(width: 30, alignment: .leading)
            if used {
                let heard = model.heard(i)
                NotationChip(text: heard.notation(model.type))
                Text(model.presets[i].name.isEmpty ? heard.summary(model.type) : model.presets[i].name)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if model.hasError(i) { Circle().fill(.red).frame(width: 7, height: 7).help("Has wiring problems") }
                if model.isChanged(i) { Circle().fill(.blue).frame(width: 7, height: 7).help("Changed, not written yet") }
            } else {
                Text("Not used on this model").italic().foregroundStyle(.secondary)
            }
        }
        .opacity(used ? 1 : 0.6)
        .draggable(model.slotDrag(i).text) {
            DragPreview(preset: model.heard(i), title: "\(GC.slots[i])  \(model.slotDrag(i).name)")
        }
    }
}

/// What you see under the pointer while dragging a preset.
struct DragPreview: View {
    let preset: Preset
    let title: String
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 8) {
            GridDrawing(preset: preset, type: model.type, small: true)
                .background(GridColors.background, in: RoundedRectangle(cornerRadius: 4))
                .frame(width: 58)
            Text(title).lineLimit(1)
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct NotationChip: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(GridColors.green.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
    }
}

// MARK: - Preset editor

struct PresetEditor: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let i = model.selected
        let p = model.decoded(i)
        let heard = model.heard(i)
        let problems = model.problems(i)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Preset \(GC.slots[i])").font(.largeTitle.bold())
                    TextField("Name this preset (saved in backups only)", text: Binding(
                        get: { model.presets[i].name }, set: { model.presets[i].name = $0 }))
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                    Spacer()
                    Button("Hear It Now") { Task { await model.audition() } }.disabled(!model.connected || model.busy)
                        .help("Send this preset to the instrument to try, without saving it")
                    Button("Clear") { model.clearSelected() }
                    Button("Undo Changes") { model.revertSelected() }.disabled(!model.isChanged(i))
                }
                if !model.type.slotUsed(i) {
                    Text("\(model.type.name) doesn’t use slot \(GC.slots[i]).").foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Wiring").font(.headline).foregroundStyle(GridColors.text)
                            Spacer()
                            Text(heard.notation(model.type))
                                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                .foregroundStyle(GridColors.greenLight)
                                .help("Official short name: s = series, p = parallel")
                        }
                        WiringGridEditor()
                        Text("Drag between two dots in a coil’s row to connect it, or click one dot and then another. Click a dot on a row that already has a coil to remove it. Click a row label to switch a coil on or off; ⇄ flips its phase. Left column is Ground, right column is Output.")
                            .font(.caption).foregroundStyle(GridColors.dim)
                        ProblemList(problems: problems)
                    }
                    .padding(14)
                    .background(GridColors.background, in: RoundedRectangle(cornerRadius: 10))
                    .frame(maxWidth: .infinity)
                    .layoutPriority(1)

                    VStack(spacing: 10) {
                        Text("Pickups").font(.headline).foregroundStyle(GridColors.text).frame(maxWidth: .infinity, alignment: .leading)
                        PickupsView(preset: p)
                        Text(heard.summary(model.type)).font(.headline).foregroundStyle(GridColors.text).multilineTextAlignment(.center)
                        Toggle("Mute (kill switch preset)", isOn: Binding(get: { p.mute }, set: { model.setMute($0) }))
                            .foregroundStyle(GridColors.text)
                        Text("Code \(model.presets[i].code) · ID \(model.presets[i].id)")
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(GridColors.dim).textSelection(.enabled)
                    }
                    .padding(14)
                    .frame(width: 250)
                    .background(GridColors.background, in: RoundedRectangle(cornerRadius: 10))
                }
                .environment(\.colorScheme, .dark)
            }
            .padding(18)
        }
    }
}

struct ProblemList: View {
    let problems: [Problem]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if problems.isEmpty {
                Label("Wiring looks complete.", systemImage: "checkmark.circle").foregroundStyle(GridColors.greenLight)
            }
            ForEach(problems, id: \.self) { pr in
                Label(pr.text, systemImage: pr.level == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(pr.level == .error ? Color(red: 1, green: 0.55, blue: 0.5) : Color(red: 1, green: 0.8, blue: 0.5))
            }
        }
        .font(.callout)
    }
}

/// Pickup picture: neck at the top, bridge at the bottom; click a coil to switch it.
struct PickupsView: View {
    let preset: Preset
    @EnvironmentObject var model: AppModel

    var body: some View {
        let t = model.type
        let live = preset.liveCoils(output: t.output)
        let layout: [(Int, CGFloat)] = t.coils.count == 5 ? [(4, 2), (3, 30), (2, 30), (1, 2), (0, 10)] : [(3, 2), (2, 56), (1, 2), (0, 10)]
        VStack(spacing: 0) {
            ForEach(layout, id: \.0) { k, gap in
                let c = preset.coils[k]
                let on = c.on && !preset.mute && live[k]
                let rev = on && c.a > c.b
                HStack(spacing: 8) {
                    Text("\(k + 1)").font(.caption.weight(.semibold)).foregroundStyle(GridColors.dim).frame(width: 12)
                    CoilShape(poles: t.id == 1 ? 4 : 6, on: on, rev: rev)
                }
                .contentShape(Rectangle())
                .onTapGesture { model.toggleCoil(k) }
                .help(t.coils[k] + (on ? (rev ? " (on, phase reversed)" : " (on)") : " (off)"))
                .padding(.bottom, gap)
            }
            if t.piezo {
                Text("PIEZO").font(.system(size: 9, weight: .bold)).kerning(1)
                    .frame(maxWidth: .infinity).padding(.vertical, 3)
                    .background(preset.piezo ? GridColors.green : Color(white: 0.36), in: Capsule())
                    .foregroundStyle(Color(white: 0.85))
                    .padding(.leading, 20)
                    .onTapGesture { model.togglePiezo() }
                    .help("Piezo on/off")
            }
        }
    }
}

struct CoilShape: View {
    let poles: Int
    let on: Bool
    let rev: Bool
    var body: some View {
        let fill = on ? (rev ? GridColors.amber : GridColors.green) : Color(white: 0.36)
        ZStack {
            Capsule().fill(fill).overlay(Capsule().stroke(on ? (rev ? GridColors.amberLight : GridColors.greenLight) : Color(white: 0.16), lineWidth: 2))
                .shadow(color: on ? fill.opacity(0.6) : .clear, radius: 5)
            HStack(spacing: 0) {
                ForEach(0..<poles, id: \.self) { _ in
                    Circle().fill(on ? Color.black.opacity(0.3) : Color(white: 0.23)).overlay(Circle().stroke(Color(white: on ? 0.85 : 0.55), lineWidth: 1))
                        .frame(width: 9, height: 9).frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 26)
    }
}

// MARK: - Library

struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    @State private var open: Set<Int> = []

    var body: some View {
        let t = model.type
        let lib = model.library
        let banks = lib.banks
            .filter { (model.showAllBanks || $0.model == t.id) && !$0.presets.allSatisfy { $0 == GC.muteID } }
            .sorted { ($0.model, $1.isZ ? 1 : 0, $0.name) < ($1.model, $0.isZ ? 1 : 0, $1.name) }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Banks").font(.title2.bold())
                    Spacer()
                    Toggle("Show banks for other models", isOn: $model.showAllBanks)
                    Button("Restore Factory Presets") {
                        if model.confirmDiscard() { model.loadFactory(t); model.banner = Banner(kind: .ok, text: "Restored the factory presets for \(t.name). Nothing is on the instrument until you click Write Changes.") }
                    }
                }
                if model.library.presets.isEmpty {
                    Label("No preset library found. Ernie Ball’s library isn’t included with the source code: put library.json in ~/Library/Application Support/Game Changer Editor/ (or in the project’s library folder before building) to see the factory, artist and style banks. Everything else works without it.", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Factory, artist and style banks from Ernie Ball’s official library. Loading a bank only changes this editor until you click Write Changes.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(banks) { b in BankRow(bank: b, open: $open) }

                Divider().padding(.vertical, 6)
                let cards = compatibleWirings(t)
                Text("Every wiring that works on this model (\(cards.count))").font(.title2.bold())
                Text("Click one to put it in slot \(GC.slots[model.selected]). Pick the slot in the list on the left first.")
                    .font(.callout).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                    ForEach(cards, id: \.self) { r in LibraryPresetCard(id: r, prefix: "") }
                }
            }
            .padding(18)
        }
    }

    func compatibleWirings(_ t: InstrumentType) -> [Int] {
        var seen = Set<String>(), out: [Int] = []
        for r in model.library.presets.keys.sorted() {
            guard let code = model.library.code(r, for: t), code != GC.muteCode, !seen.contains(code), model.library.compatible(r, with: t) else { continue }
            seen.insert(code)
            out.append(r)
        }
        return out
    }
}

struct BankRow: View {
    let bank: LibraryBank
    @Binding var open: Set<Int>
    @EnvironmentObject var model: AppModel

    var body: some View {
        let t = model.type
        let isOpen = open.contains(bank.id)
        let problems = bank.presets.filter { !model.library.compatible($0, with: t) }.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { if isOpen { open.remove(bank.id) } else { open.insert(bank.id) } } label: {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").frame(width: 14)
                }.buttonStyle(.borderless)
                VStack(alignment: .leading, spacing: 2) {
                    Text(bank.name).font(.headline)
                    HStack(spacing: 4) {
                        Text("\(bank.presets.count) presets")
                        if bank.model != t.id { Text("· made for \(InstrumentType.byID(bank.model)?.name ?? "model \(bank.model)")") }
                        if problems > 0 { Text("· \(problems) won’t work on your model").foregroundStyle(.red) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .frame(minWidth: 200, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if isOpen { open.remove(bank.id) } else { open.insert(bank.id) } }
                HStack(spacing: 4) {
                    ForEach(Array(bank.presets.prefix(5).enumerated()), id: \.offset) { _, r in Thumb(id: r).frame(width: 40) }
                    if bank.presets.count > 5 { Text("+\(bank.presets.count - 5)").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                HStack(spacing: 6) {
                    if bank.presets.count != 15 || t.bankZ { Text("Load into").foregroundStyle(.secondary) }
                    if bank.presets.count == 15 {
                        if t.bankZ { Button("Bank Z") { model.loadBank(bank, into: "Z") } }
                    } else {
                        Button("Bank A") { model.loadBank(bank, into: "A") }
                        Button("Bank B") { model.loadBank(bank, into: "B") }
                    }
                }
                .fixedSize()
            }
            if isOpen {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 8)], spacing: 8) {
                    ForEach(Array(bank.presets.enumerated()), id: \.offset) { j, r in LibraryPresetCard(id: r, prefix: "\(j + 1). ") }
                }
                .padding(.leading, 26)
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct Thumb: View {
    let id: Int
    @EnvironmentObject var model: AppModel
    var body: some View {
        let p = model.library.code(id, for: model.type).flatMap { try? Preset(hex: $0) } ?? .empty
        GridDrawing(preset: p, type: model.type, small: true)
            .background(GridColors.background, in: RoundedRectangle(cornerRadius: 4))
    }
}

struct LibraryPresetCard: View {
    let id: Int
    let prefix: String
    @EnvironmentObject var model: AppModel

    var body: some View {
        let t = model.type
        let p = model.library.code(id, for: t).flatMap { try? Preset(hex: $0) } ?? .empty
        let ok = model.library.compatible(id, with: t)
        let names = model.library.names[id]
        Button { model.loadLibraryPreset(id) } label: {
            HStack(alignment: .top, spacing: 8) {
                Thumb(id: id).frame(width: 58)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        if !prefix.isEmpty { Text(prefix) }
                        NotationChip(text: p.notation(t))
                    }
                    Text(names.map { $0.0.isEmpty ? p.summary(t) : $0.0 } ?? p.summary(t)).lineLimit(2)
                    if let note = names?.1, !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    Text("#\(id)").font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ok ? Color.secondary.opacity(0.08) : Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help("Put this preset in slot \(GC.slots[model.selected]), or drag it onto the cue list" + (ok ? "" : " (has wiring problems on this model)"))
        .draggable(model.libraryDrag(id)?.text ?? "") {
            DragPreview(preset: p, title: model.libraryDrag(id)?.name ?? "")
        }
    }
}

// MARK: - Instrument tab

struct InstrumentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Instrument").font(.title2.bold())
                let i = model.instrument
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    row("Type", model.type.name)
                    row("Serial", nonEmpty(i?.serial))
                    row("Hardware revision", nonEmpty(i?.hardware))
                    row("Firmware", nonEmpty(i?.firmware))
                    row("EEPROM revision", nonEmpty(i?.eeprom))
                    row("Battery", i?.battery.map { "\($0)%" } ?? "—")
                }
                Text("Instrument settings").font(.title3.bold())
                Text("Shown as the instrument reports them. This app never changes them.").font(.callout).foregroundStyle(.secondary)
                if let hex = i?.behaviorHex, let bytes = try? Hex.bytes(hex) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        ForEach(Array(Behavior.rows(bytes).enumerated()), id: \.offset) { _, r in row(r.0, r.1) }
                        row("Raw", hex)
                    }
                } else {
                    Text("Read the instrument to see its settings.").foregroundStyle(.secondary)
                }
                Text("Connection log").font(.title3.bold())
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(model.log) { l in
                                Text(line(l)).font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(l.kind == .error ? .red : .primary).textSelection(.enabled).id(l.id)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                    .frame(height: 240)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    .onChange(of: model.log.count) { if let last = model.log.last { proxy.scrollTo(last.id) } }
                }
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.log.map(line).joined(separator: "\n"), forType: .string)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func nonEmpty(_ s: String?) -> String { (s ?? "").isEmpty ? "—" : s! }

    func row(_ a: String, _ b: String) -> some View {
        GridRow {
            Text(a).foregroundStyle(.secondary)
            Text(b).textSelection(.enabled)
        }
    }

    func line(_ l: LogLine) -> String {
        let tag: String
        switch l.kind { case .out: tag = "→"; case .inbound: tag = "←"; case .note: tag = "·"; case .error: tag = "!" }
        return l.time.formatted(date: .omitted, time: .standard) + " " + tag + " " + l.text
    }
}

// MARK: - Write confirmation

struct WriteSheet: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let slots = model.pendingWrite ?? []
        VStack(alignment: .leading, spacing: 12) {
            Text("Write \(slots.count) preset\(slots.count == 1 ? "" : "s") to the instrument?").font(.title3.bold())
            Text("\(slots.count == 1 ? "This preset differs" : "These presets differ") from what is on the instrument:")
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(slots, id: \.self) { i in
                        HStack {
                            Text(GC.slots[i]).bold().frame(width: 34, alignment: .leading)
                            NotationChip(text: model.heard(i).notation(model.type))
                            Text(model.presets[i].name.isEmpty ? model.heard(i).summary(model.type) : model.presets[i].name)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            Text("First, a backup of everything on the instrument is saved to Documents › Game Changer Backups. The instrument is muted while writing, and each preset is read back afterwards to check it. Grey coils (not wired through to Output) are left off. Instrument settings and firmware are never touched.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.pendingWrite = nil }.keyboardShortcut(.cancelAction)
                Button("Write") { Task { await model.confirmWrite() } }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
