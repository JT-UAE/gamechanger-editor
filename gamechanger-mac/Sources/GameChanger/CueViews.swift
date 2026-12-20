import SwiftUI
import UniformTypeIdentifiers
import GCCore

struct CueListView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        VStack(spacing: 10) {
            if model.lostConnectionAt != nil { DisconnectWarning() }
            Transport()
            CueTable()
            if let id = engine.editingPickups, engine.cues.contains(where: { $0.id == id }) {
                CuePickupsEditor(cueID: id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            CueEditBar()
        }
        .padding(14)
        .frame(minWidth: 640)
        .inspector(isPresented: Binding(get: { engine.sidePanel != nil }, set: { if !$0 { engine.sidePanel = nil } })) {
            Group {
                switch engine.sidePanel ?? .triggers {
                case .library: CueLibraryPanel()
                case .triggers: TriggerPanel()
                }
            }
            .inspectorColumnWidth(min: 270, ideal: 300, max: 400)
        }
        .onAppear { engine.cuesTabVisible = true }
        .onDisappear { engine.cuesTabVisible = false }
    }
}

// MARK: - Disconnect warning

private struct DisconnectWarning: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 30))
            VStack(alignment: .leading, spacing: 4) {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let secs = Int(ctx.date.timeIntervalSince(model.lostConnectionAt ?? ctx.date))
                    Text("Guitar disconnected  \(secs / 60):\(String(format: "%02d", secs % 60))")
                        .font(.title2.bold()).monospacedDigit()
                }
                Text("It may have gone back to the stored preset its pickup selector is on. (Untested: it may also keep the last cue.)")
                if let i = engine.unsentIndex {
                    let c = engine.cues[i]
                    Text("Should be on: cue \(c.number) \(c.name)" + (model.autoReconnect && engine.settings.resendOnReconnect ? ". It will be sent again when the guitar is back." : "."))
                        .bold()
                }
                Text(model.autoReconnect ? "Reconnecting… Check the USB cable." : "Automatic reconnect is off. Plug the guitar back in and click Connect.")
                    .font(.callout)
            }
            Spacer()
            if model.autoReconnect {
                ProgressView().controlSize(.small).tint(.white)
                Button("Stop Trying") { model.stopReconnecting() }
            } else {
                Button("Connect") { model.toggleConnection() }
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - GO / BACK and now/next

private struct Transport: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        HStack(spacing: 12) {
            Button { engine.perform(.back, source: "BACK button") } label: {
                Label("Back", systemImage: "backward.fill").frame(width: 70, height: 34)
            }
            .disabled(engine.previousIndex == nil)
            .help("Go back to the previous cue (←, Page Up)")

            VStack(alignment: .leading, spacing: 3) {
                cueLine("Now", engine.current, strong: true)
                cueLine("Next", engine.nextIndex, strong: false)
                if !model.connected && model.lostConnectionAt == nil {
                    Text("Rehearsal: no instrument connected, so cues only show here")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

            Button { engine.perform(.go, source: "GO button") } label: {
                Label("GO", systemImage: "play.fill").font(.title2.bold()).frame(width: 110, height: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(engine.nextIndex == nil)
            .help("Fire the next cue (Space, →, Page Down)")
        }
        .controlSize(.large)
    }

    @ViewBuilder func cueLine(_ label: String, _ i: Int?, strong: Bool) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption.smallCaps()).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
            if let i, engine.cues.indices.contains(i) {
                let c = engine.cues[i]
                Text(c.number).monospacedDigit().bold(strong)
                Text(c.name).bold(strong).lineLimit(1)
                let groups = CueTree.ancestors(of: i, in: engine.cues).map { engine.cues[$0].name }.filter { !$0.isEmpty }
                if !groups.isEmpty {
                    Text("in " + groups.joined(separator: " › ")).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                NotationChip(text: (try? Preset(hex: c.code))?.adapted(to: model.type).pruned(output: model.type.output).notation(model.type) ?? "?")
            } else {
                Text(label == "Now" ? "Nothing fired yet" : "End of list").foregroundStyle(.secondary)
            }
        }
        .font(strong ? .body : .callout)
    }
}

// MARK: - The list

/// Reads dropped text (preset drags, saved-group drags, bare preset codes).
func loadDropTexts(_ providers: [NSItemProvider], then: @escaping ([String]) -> Void) {
    var texts = Array(repeating: "", count: providers.count)
    let group = DispatchGroup()
    for (k, p) in providers.enumerated() {
        group.enter()
        _ = p.loadObject(ofClass: String.self) { s, _ in
            DispatchQueue.main.async {
                if let s { texts[k] = s }
                group.leave()
            }
        }
    }
    group.notify(queue: .main) { then(texts.filter { !$0.isEmpty }) }
}

private struct CueTable: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: CueEngine
    @State private var emptyTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("").frame(width: 14)
                Text("Cue").frame(width: 54, alignment: .leading)
                Text("Name").frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                Text("Pickups").frame(width: 120, alignment: .leading)
                Text("Note").frame(width: 110, alignment: .leading)
                Text("PC").frame(width: 34, alignment: .trailing)
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.bottom, 4)

            if engine.cues.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "list.number").font(.largeTitle).foregroundStyle(.tertiary)
                    Text("No cues yet").font(.headline)
                    Text("Drag presets here from the Library panel or the slot list, or select a slot and click “Add Slot”.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 320)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: emptyTargeted ? 3 : 0))
                .dropDestination(for: String.self) { items, _ in
                    engine.drop(items, at: 0, parent: nil)
                    return true
                } isTargeted: { emptyTargeted = $0 }
            } else {
                ScrollViewReader { proxy in
                List(selection: $engine.selection) {
                    ForEach(engine.visibleIDs, id: \.self) { id in
                        CueRow(cue: binding(id))
                            .listRowInsets(EdgeInsets())
                            .tag(id)
                            // Rows drag with their id: onto other rows to move
                            // (see RowDrop), or onto the Library.
                            .itemProvider { rowProvider(id) }
                    }
                    EndDropZone()
                        .selectionDisabled()

                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                // The list handles clicks itself: one selects, a drag reorders,
                // a double-click edits the cell under the pointer.
                .contextMenu(forSelectionType: Cue.ID.self) { ids in
                    if let id = ids.first, let c = engine.cues.first(where: { $0.id == id }) { menu(c, ids: ids) }
                } primaryAction: { engine.doubleClicked($0) }
                .onDeleteCommand { engine.deleteSelected() }
                // Keep the cue that just fired in view (its group has opened).
                .onChange(of: engine.currentID) { _, id in
                    guard let id else { return }
                    DispatchQueue.main.async { withAnimation { proxy.scrollTo(id) } }
                }
                }
            }
        }
    }


    /// A binding to a cue by id, so rows never hold a stale index.
    func binding(_ id: Cue.ID) -> Binding<Cue> {
        Binding(get: { engine.cues.first { $0.id == id } ?? Cue(number: "", name: "", code: "") },
                set: { new in if let i = engine.cues.firstIndex(where: { $0.id == id }) { engine.cues[i] = new } })
    }

    /// Right-click acts on the clicked row, or on the whole selection if the
    /// clicked row is part of it.
    @ViewBuilder func menu(_ cue: Cue, ids: Set<Cue.ID>) -> some View {
        let pick = { engine.selection = ids }
        if cue.isGroup {
            Button("Fire First Cue in Group") { fire(cue) }
            Button(cue.collapsed ? "Unfold" : "Fold") { engine.toggleCollapsed(cue.id) }
        } else {
            Button("Fire This Cue") { fire(cue) }
            Button("Edit Pickups…") { engine.editingPickups = cue.id }
            Button("Copy to Selected Slot to Edit") { engine.selection = [cue.id]; engine.editInSelectedSlot() }
        }
        Divider()
        Button("Group") { pick(); engine.groupSelected() }
        if cue.isGroup { Button("Ungroup") { pick(); engine.ungroupSelected() } }
        if cue.isGroup {
            Divider()
            Button("Move to Library") { pick(); engine.sendToLibrary(engine.selectedGroupIDs, remove: true) }
            Button("Copy to Library") { pick(); engine.sendToLibrary(engine.selectedGroupIDs, remove: false) }
        }
        if let i = engine.cues.firstIndex(where: { $0.id == cue.id }), CueTree.groupAbove(i, in: engine.cues) != nil {
            Button("Move Into Group Above") { pick(); engine.moveIntoGroupAbove() }
        }
        if cue.parent != nil { Button("Move Out of Group") { pick(); engine.moveOutOfGroup() } }
        Divider()
        Button("Delete", role: .destructive) { pick(); engine.deleteSelected() }
    }

    func fire(_ c: Cue) {
        if let i = engine.cues.firstIndex(where: { $0.id == c.id }) { engine.fire(i, source: "Context menu") }
    }
}

/// What a row carries when dragged: its id.
func rowProvider(_ id: Cue.ID) -> NSItemProvider {
    let p = NSItemProvider()
    p.registerDataRepresentation(forTypeIdentifier: UTType.cueRow.identifier, visibility: .ownProcess) { done in
        done(Data(id.uuidString.utf8), nil)
        return nil
    }
    return p
}

/// Reads the id from a dragged row.
func loadRowID(_ providers: [NSItemProvider], then: @escaping (Cue.ID) -> Void) {
    guard let p = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.cueRow.identifier) }) else { return }
    p.loadDataRepresentation(forTypeIdentifier: UTType.cueRow.identifier) { data, _ in
        guard let data, let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else { return }
        DispatchQueue.main.async { then(id) }
    }
}

enum DropZone { case before, on, after }

/// Where a drop lands on a row. Presets: top quarter inserts before it,
/// bottom quarter after it, the middle replaces its preset (or, on a group,
/// adds at the end). A dragged row: top half before, bottom half after; on a
/// group the middle puts it inside at the end.
private struct RowDrop: DropDelegate {
    @Binding var zone: DropZone?
    let height: CGFloat
    let isGroup: Bool
    let perform: (DropZone, [String]) -> Void
    let move: (DropZone, Cue.ID) -> Void

    func isRow(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.cueRow]) }

    func zone(at y: CGFloat, row: Bool) -> DropZone {
        if row && !isGroup { return y < height / 2 ? .before : .after }
        return y < height * 0.25 ? .before : y > height * 0.75 ? .after : .on
    }
    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.plainText, .cueRow]) }
    func dropEntered(info: DropInfo) { zone = zone(at: info.location.y, row: isRow(info)) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        zone = zone(at: info.location.y, row: isRow(info))
        return DropProposal(operation: isRow(info) ? .move : .copy)
    }
    func dropExited(info: DropInfo) { zone = nil }
    func performDrop(info: DropInfo) -> Bool {
        let row = isRow(info)
        let z = zone(at: info.location.y, row: row)
        zone = nil
        if row {
            loadRowID(info.itemProviders(for: [.cueRow])) { move(z, $0) }
            return true
        }
        let providers = info.itemProviders(for: [.plainText])
        guard !providers.isEmpty else { return false }
        loadDropTexts(providers) { texts in if !texts.isEmpty { perform(z, texts) } }
        return true
    }
}

/// The last row of the list: drop here to add cues at the end.
private struct EndDropZone: View {
    @EnvironmentObject var engine: CueEngine
    @State private var targeted = false
    var body: some View {
        Text(targeted ? "Release to put it at the end" : "Drop presets here to add them at the end")
            .font(.caption).foregroundStyle(targeted ? Color.accentColor : .secondary)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 6).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5])).foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.4)))
            .onDrop(of: [.cueRow, .plainText], isTargeted: $targeted) { providers in
                if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.cueRow.identifier) }) {
                    loadRowID(providers) { engine.moveDropped($0, to: (engine.cues.count, nil)) }
                } else {
                    loadDropTexts(providers) { engine.drop($0, at: engine.cues.count, parent: nil) }
                }
                return true
            }
    }
}

private struct CueRow: View {
    @Binding var cue: Cue
    @State private var zone: DropZone?
    @State private var rowHeight: CGFloat = 30
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: CueEngine

    /// The current cue is this one, or (for a group) somewhere inside it.
    /// Looked up each time: a row can be drawn once more after its cue has
    /// left the list (moved to the Library, deleted).
    var index: Int? { engine.cues.firstIndex { $0.id == cue.id } }

    var isCurrent: Bool {
        guard let c = engine.current, let index else { return false }
        return cue.isGroup ? (index < c && c < CueTree.subtreeEnd(index, in: engine.cues)) : c == index
    }

    var body: some View {
        if let index { row(index) } else { Color.clear.frame(height: 1) }
    }

    @ViewBuilder func row(_ index: Int) -> some View {
        let p = (try? Preset(hex: cue.code))?.adapted(to: model.type).pruned(output: model.type.output) ?? .empty
        let depth = CueTree.depth(of: index, in: engine.cues)
        HStack(spacing: 8) {
            Button { engine.fire(index, source: "Play button") } label: {
                Image(systemName: isCurrent ? "play.fill" : "play")
                    .font(.caption)
                    .foregroundStyle(isCurrent ? Color.green : .secondary)
                    .frame(width: 14, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(cue.isGroup ? "Fire the first cue in this group" : "Fire this cue")
            InlineField(text: cue.number, cell: CellRef(id: cue.id, field: .number), placeholder: "–", width: 54, monospaced: true,
                        validate: { engine.numberProblem($0, for: cue.id) }) { cue.number = $0 }
            HStack(spacing: 4) {
                Color.clear.frame(width: CGFloat(depth) * 16, height: 1)
                if cue.isGroup {
                    Button { engine.toggleCollapsed(cue.id) } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .rotationEffect(.degrees(cue.collapsed ? 0 : 90))
                            .frame(width: 14, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(cue.collapsed ? "Unfold this group" : "Fold this group")
                    Image(systemName: cue.collapsed ? "folder.fill" : "folder").foregroundStyle(.secondary)
                    InlineField(text: cue.name, cell: CellRef(id: cue.id, field: .name), placeholder: "Group", bold: true) { cue.name = $0 }
                } else {
                    InlineField(text: cue.name, cell: CellRef(id: cue.id, field: .name), placeholder: "Name") { cue.name = $0 }
                }
            }
            .frame(minWidth: 120, maxWidth: .infinity)
            if cue.isGroup {
                let n = engine.cueCount(inGroup: index)
                Text(n == 0 ? "Empty" : n == 1 ? "1 cue" : "\(n) cues")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(width: 120, alignment: .leading)
                InlineField(text: cue.note, cell: CellRef(id: cue.id, field: .note), placeholder: "Note", width: 110) { cue.note = $0 }
                Text("").frame(width: 34)
            } else {
                cueCells(p)
            }
        }
        .textFieldStyle(.plain)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(cue.isGroup ? Color.accentColor.opacity(0.08) : Color.clear)
        .contentShape(Rectangle())
        .background(GeometryReader { g in Color.clear.onAppear { rowHeight = g.size.height }.onChange(of: g.size.height) { rowHeight = $1 } })
        .overlay {
            switch zone {
            case .on?: RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: 2)
            case .before?: VStack { Rectangle().fill(Color.accentColor).frame(height: 3); Spacer() }
            case .after?: VStack { Spacer(); Rectangle().fill(Color.accentColor).frame(height: 3) }
            case nil: EmptyView()
            }
        }
        .onDrop(of: [.plainText, .cueRow], delegate: RowDrop(zone: $zone, height: rowHeight, isGroup: cue.isGroup) { z, texts in
            guard let i = engine.cues.firstIndex(where: { $0.id == cue.id }) else { return }
            switch z {
            case .on: engine.drop(texts, onto: cue.id)
            case .before: let s = engine.slot(before: i); engine.drop(texts, at: s.index, parent: s.parent)
            case .after: let s = engine.slot(after: i); engine.drop(texts, at: s.index, parent: s.parent)
            }
        } move: { z, id in
            guard let i = engine.cues.firstIndex(where: { $0.id == cue.id }) else { return }
            switch z {
            case .on: engine.moveDropped(id, to: engine.slot(onto: i))
            case .before: engine.moveDropped(id, to: engine.slot(before: i))
            case .after: engine.moveDropped(id, to: engine.slot(after: i))
            }
        })
        .help(cue.isGroup ? "Drop on a group to put it at the end of the group"
                          : "Drop a preset on the middle of a cue to replace its pickups, or on its top or bottom edge to add a new cue there")
    }

    @ViewBuilder func cueCells(_ p: Preset) -> some View {
        let pos = engine.position(of: cue.id) ?? 0
        Group {
            HStack(spacing: 6) {
                GridDrawing(preset: p, type: model.type, small: true)
                    .background(GridColors.background, in: RoundedRectangle(cornerRadius: 3))
                    .frame(width: 44)
                Text(p.notation(model.type)).font(.caption.monospaced()).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(width: 120, alignment: .leading)
            .contentShape(Rectangle())
            .hoverCell(CellRef(id: cue.id, field: .pickups))
            .help("\(p.summary(model.type)). Double-click to edit the pickups.")
            InlineField(text: cue.note, cell: CellRef(id: cue.id, field: .note), placeholder: "Note", width: 110) { cue.note = $0 }
            InlineField(text: pos < 128 ? "\(pos)" : "\(pos / 128):\(pos % 128)", cell: CellRef(id: cue.id, field: .pc), placeholder: "", width: 34,
                        monospaced: true, trailing: true, secondary: true,
                        validate: { Int($0.trimmingCharacters(in: .whitespaces)) == nil ? "Type a whole number from 0 to \(CueTree.playable(engine.cues).count - 1)." : nil }) { v in
                if let n = Int(v.trimmingCharacters(in: .whitespaces)) { engine.moveCue(cue.id, toPosition: n) }
            }
            .help((pos < 128 ? "Send Program Change \(pos) to fire this cue (shown as \(pos + 1) on gear that counts from 1)."
                             : "Bank select CC32 = \(pos / 128), then Program Change \(pos % 128).") + " Groups don’t count. Double-click to move the cue to another position.")
        }
    }
}

/// Text that turns into an edit field when double-clicked. Return commits,
/// Escape cancels, clicking elsewhere commits.
private struct InlineField: View {
    let text: String
    let cell: CellRef
    var placeholder: String = ""
    var width: CGFloat? = nil
    var monospaced = false
    var trailing = false
    var secondary = false
    var bold = false
    /// Returns a message if the new value isn't allowed.
    var validate: (String) -> String? = { _ in nil }
    let commit: (String) -> Void

    @State private var editing = false
    @State private var draft = ""
    @State private var cancelled = false
    @FocusState private var focused: Bool
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        Group {
            if editing {
                TextField("", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .multilineTextAlignment(trailing ? .trailing : .leading)
                    .onSubmit { finish() }
                    .onExitCommand { cancelled = true; editing = false }
                    .onChange(of: focused) { _, now in if !now && editing { finish() } }
                    .onAppear { cancelled = false; DispatchQueue.main.async { focused = true } }
            } else {
                Text(text.isEmpty ? placeholder : text)
                    .foregroundStyle(text.isEmpty ? .tertiary : secondary ? .secondary : .primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
                    .contentShape(Rectangle())
                    .hoverCell(cell)
                    .onAppear { startIfAsked() }
                    .onChange(of: engine.editingField) { _, _ in startIfAsked() }
            }
        }
        .font(monospaced ? .body.monospacedDigit() : bold ? .body.bold() : .body)
        .frame(width: width)
    }

    private func startIfAsked() {
        guard engine.editingField == cell, !editing else { return }
        engine.editingField = nil
        draft = text
        editing = true
    }

    private func finish() {
        guard editing, !cancelled else { return }
        let v = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = false
        guard v != text else { return }
        if let problem = validate(v) {
            NSSound.beep()
            model.banner = Banner(kind: .error, text: problem)
            return
        }
        commit(v)
    }
}

/// The wiring grid for one cue, shown in a popover.
private struct CuePickupsEditor: View {
    let cueID: Cue.ID
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        if let i = engine.cues.firstIndex(where: { $0.id == cueID }) {
            let t = engine.gridTarget(cueID, type: model.type)
            let p = t.get().pruned(output: model.type.output)
            let problems = t.get().problems(for: model.type)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Pickups for cue \(engine.cues[i].number)  \(engine.cues[i].name)").font(.headline)
                    Spacer()
                    NotationChip(text: p.notation(model.type))
                }
                HStack(alignment: .top, spacing: 14) {
                    WiringGridEditor(target: t)
                        .frame(maxWidth: 440)
                        .padding(6)
                        .background(GridColors.background, in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(p.summary(model.type)).font(.callout.bold())
                        ForEach(Array(problems.enumerated()), id: \.offset) { _, pr in
                            Label(pr.text, systemImage: pr.level == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(pr.level == .error ? .red : .orange).font(.caption)
                        }
                        Text("Drag between dots to connect a coil; click a dot on a row with a coil to remove it; click a row's label to switch it on or off.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Done") { engine.editingPickups = nil }.keyboardShortcut(.defaultAction)
                    }
                    .frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.6)))
        }
    }
}

private struct CueEditBar: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        HStack {
            Button { engine.addFromSelectedSlot() } label: { Label("Add Slot \(GC.slots[model.selected])", systemImage: "plus") }
                .help("Add the preset in the selected slot (\(GC.slots[model.selected])) as a new cue, after the selected cue")
            Button("Replace") { engine.replaceWithSelectedSlot() }
                .disabled(engine.selectedCueIndex == nil)
                .help("Put the preset in the selected slot (\(GC.slots[model.selected])) into the selected cue")
            Button("Edit in Slot") { engine.editInSelectedSlot() }
                .disabled(engine.selectedCueIndex == nil)
                .help("Copy the cue's preset into the selected slot so you can edit it on the Preset tab")
            Button { engine.groupSelected() } label: { Image(systemName: "folder.badge.plus") }
                .help(engine.selection.isEmpty ? "Add an empty group" : "Put the selected cues in a new group (⇧⌘G)")
            Button(role: .destructive) { engine.deleteSelected() } label: { Image(systemName: "trash") }
                .disabled(engine.selection.isEmpty)
                .help("Delete the selected cues")
            Spacer()
            panelToggle(.library, "Library", "books.vertical", "Library: saved groups and the preset library, to drag onto the cue list")
            panelToggle(.triggers, "Triggers", "dot.radiowaves.left.and.right", "Triggers: show the MIDI, OSC and key settings and the activity list")
            Menu {
                Button("Group Selected Cues") { engine.groupSelected() }
                Button("Ungroup") { engine.ungroupSelected() }.disabled(!engine.canUngroup)
                Button("Move Into Group Above") { engine.moveIntoGroupAbove() }.disabled(!engine.canMoveIntoGroupAbove)
                Button("Move Out of Group") { engine.moveOutOfGroup() }.disabled(!engine.canMoveOut)
                Button("Fold All Groups") { engine.setAllCollapsed(true) }.disabled(!engine.cues.contains { $0.isGroup })
                Button("Unfold All Groups") { engine.setAllCollapsed(false) }.disabled(!engine.cues.contains { $0.isGroup })
                Button("Move Group to Library") { engine.sendToLibrary(engine.selectedGroupIDs, remove: true) }.disabled(engine.selectedGroupIDs.isEmpty)
                Button("Copy Group to Library") { engine.sendToLibrary(engine.selectedGroupIDs, remove: false) }.disabled(engine.selectedGroupIDs.isEmpty)
                Button("Export Saved Groups…") { engine.exportSavedGroups() }.disabled(engine.savedGroups.isEmpty)
                Button("Import Saved Groups…") { engine.importSavedGroups() }
                Divider()
                Button("Renumber 1, 2, 3…") { engine.renumber() }
                Button("Reset (nothing fired)") { engine.reset() }
                Divider()
                Button("Open Cue List…") { engine.openFile() }
                Button("Save Cue List…") { engine.saveFile() }.disabled(engine.cues.isEmpty)
            } label: { Label("More", systemImage: "ellipsis.circle") }
            .fixedSize()
        }
    }

    func panelToggle(_ p: CueEngine.SidePanel, _ title: String, _ icon: String, _ help: String) -> some View {
        Toggle(isOn: Binding(get: { engine.sidePanel == p }, set: { engine.sidePanel = $0 ? p : nil })) {
            Label(title, systemImage: icon)
        }
        .toggleStyle(.button)
        .labelStyle(.iconOnly)
        .help(help)
    }
}

// MARK: - Library panel (drag sources)

private struct CueLibraryPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: CueEngine
    @State private var search = ""
    @State private var open: Set<Int> = []

    var body: some View {
        let t = model.type
        let lib = model.library
        let banks = lib.banks
            .filter { (model.showAllBanks || $0.model == t.id) && !$0.presets.allSatisfy { $0 == GC.muteID } }
            .sorted { ($0.model, $1.isZ ? 1 : 0, $0.name) < ($1.model, $0.isZ ? 1 : 0, $1.name) }
        VStack(alignment: .leading, spacing: 8) {
            Text("Drag a preset onto a cue to change its pickups, or between cues to add a new one. Slots in the list on the left can be dragged too.")
                .font(.caption).foregroundStyle(.secondary)
            TextField("Search presets", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if search.isEmpty {
                        SavedGroupsSection()
                        Divider().padding(.vertical, 4)
                        Text("Presets").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(banks) { b in
                            DisclosureGroup(isExpanded: Binding(get: { open.contains(b.id) }, set: { if $0 { open.insert(b.id) } else { open.remove(b.id) } })) {
                                ForEach(Array(b.presets.enumerated()), id: \.offset) { j, r in
                                    if r != GC.muteID { DragRow(id: r, prefix: "\(j + 1).") }
                                }
                            } label: {
                                Text(b.name).font(.callout.weight(.semibold)).lineLimit(1)
                            }
                        }
                    } else {
                        let hits = matches(search)
                        if hits.isEmpty { Text("No presets match “\(search)”.").foregroundStyle(.secondary).font(.callout) }
                        ForEach(hits, id: \.self) { r in DragRow(id: r, prefix: "") }
                    }
                }
            }
        }
        .padding(12)
    }

    /// Library presets whose name, note, wiring or number match.
    func matches(_ q: String) -> [Int] {
        let t = model.type
        var seen = Set<String>(), out: [Int] = []
        for r in model.library.presets.keys.sorted() {
            guard let d = model.libraryDrag(r), d.code != GC.muteCode, !seen.contains(d.code) else { continue }
            let p = (try? Preset(hex: d.code)) ?? .empty
            let hay = [d.name, model.library.names[r]?.1 ?? "", p.notation(t), p.summary(t), "#\(r)"].joined(separator: " ")
            if hay.localizedCaseInsensitiveContains(q) { seen.insert(d.code); out.append(r) }
            if out.count >= 80 { break }
        }
        return out
    }
}

/// Groups taken out of the cue list, to add back later.
private struct SavedGroupsSection: View {
    @EnvironmentObject var engine: CueEngine
    @State private var targeted = false
    @State private var open = true

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 4) {
                if engine.savedGroups.isEmpty {
                    Text("Drag a group here from the cue list, or right-click it and choose Move to Library, to take it off the list and keep it for later.")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(engine.savedGroups, id: \.first!.id) { g in SavedGroupRow(group: g) }
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                .foregroundStyle(targeted ? Color.accentColor : engine.savedGroups.isEmpty ? Color.secondary.opacity(0.4) : .clear))
        } label: {
            HStack {
                Label("Saved Groups", systemImage: "folder").font(.callout.weight(.semibold))
                Spacer()
                Menu {
                    Button("Export Saved Groups…") { engine.exportSavedGroups() }.disabled(engine.savedGroups.isEmpty)
                    Button("Import Saved Groups…") { engine.importSavedGroups() }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Export or import saved groups")
            }
        }
        .onDrop(of: [.cueRow], isTargeted: $targeted) { providers in
            loadRowID(providers) { open = true; engine.rowDroppedOnLibrary($0) }
            return true
        }
    }
}

private struct SavedGroupRow: View {
    let group: [Cue]
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        let head = group[0]
        let n = group.filter { !$0.isGroup }.count
        let inList = engine.isInList(group)
        HStack(spacing: 6) {
            Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(head.name.isEmpty ? "Group" : head.name).lineLimit(1)
                Text((n == 1 ? "1 cue" : "\(n) cues") + (inList ? " · in the list" : ""))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { engine.addSavedAfterSelection(head.id) } label: { Image(systemName: "plus.circle") }
                .buttonStyle(.borderless)
                .help("Add to the cue list after the selected cue")
        }
        .font(.callout)
        .padding(4)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .draggable(SavedGroupDrag.text(head.id)) {
            Label(head.name.isEmpty ? "Group" : head.name, systemImage: "folder.fill").padding(6)
        }
        .contextMenu {
            Button("Add to Cue List") { engine.addSavedAfterSelection(head.id) }
            Divider()
            Button("Delete from Library…", role: .destructive) { engine.deleteSaved(head.id) }
        }
        .help(group.dropFirst().map { $0.isGroup ? "▸ \($0.name)" : "\($0.number)  \($0.name)" }.joined(separator: "\n"))
    }
}

private struct DragRow: View {
    let id: Int
    let prefix: String
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        if let d = model.libraryDrag(id) {
            let p = (try? Preset(hex: d.code)) ?? .empty
            let ok = model.library.compatible(id, with: model.type)
            HStack(spacing: 6) {
                if !prefix.isEmpty { Text(prefix).font(.caption).foregroundStyle(.secondary).frame(width: 20, alignment: .trailing) }
                GridDrawing(preset: p, type: model.type, small: true)
                    .background(GridColors.background, in: RoundedRectangle(cornerRadius: 3))
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(d.name).lineLimit(1)
                    Text(p.notation(model.type)).font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { engine.insert([d], at: engine.selectedIndex.map { $0 + 1 } ?? engine.cues.count) } label: { Image(systemName: "plus.circle") }
                    .buttonStyle(.borderless)
                    .help("Add as a cue after the selected cue")
            }
            .font(.callout)
            .padding(4)
            .background(ok ? Color.secondary.opacity(0.06) : Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .draggable(d.text) { DragPreview(preset: p, title: d.name) }
            .help(ok ? "Drag onto the cue list" : "Drag onto the cue list (this preset has wiring problems on your model)")
        }
    }
}

// MARK: - Trigger settings

private struct TriggerPanel: View {
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("If the guitar disconnects").font(.headline)
                    Toggle("Reconnect automatically", isOn: $engine.settings.autoReconnect)
                    Toggle("Send the current cue again when it’s back", isOn: $engine.settings.resendOnReconnect)
                        .disabled(!engine.settings.autoReconnect)
                    Text("Cues fired while it’s away are kept: the latest one is sent on reconnect.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                section("Keys and page-turner pedals", isOn: $engine.settings.keysEnabled) {
                    Text("GO: Page Down, or Space / → on this tab.\nBACK: Page Up, or ← on this tab.\nBluetooth page turners in keyboard mode work this way. This app must be in front.")
                }
                section("MIDI", isOn: $engine.settings.midiEnabled) {
                    MIDISettingsView()
                }
                section("OSC (network)", isOn: $engine.settings.oscEnabled) {
                    OSCSettingsView()
                }
                ActivityView()
            }
            .padding(14)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder func section<C: View>(_ title: String, isOn: Binding<Bool>, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: isOn) { Text(title).font(.headline) }.toggleStyle(.switch).controlSize(.small)
            content()
                .font(.callout)
                .foregroundStyle(isOn.wrappedValue ? .primary : .secondary)
                .disabled(!isOn.wrappedValue)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct MIDISettingsView: View {
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Channel", selection: $engine.settings.midi.channel) {
                Text("Any").tag(0)
                ForEach(1...16, id: \.self) { Text("\($0)").tag($0) }
            }
            .frame(width: 160)
            Toggle("Program Change picks a cue", isOn: $engine.settings.midi.programChange)
                .help("Program Change picks a cue, read as set below. Bank select CC0/CC32 reaches numbers past 127.")
            if engine.settings.midi.programChange {
                modePicker("PC", $engine.settings.midi.programChangeMode)
            }
            ccRow("GO", value: $engine.settings.midi.goCC, learnKey: "go")
            ccRow("BACK", value: $engine.settings.midi.backCC, learnKey: "back")
            Toggle("A CC’s value picks a cue (scenes, snapshots)", isOn: $engine.settings.midi.selectCCEnabled)
                .help("For pedalboards that send one CC for every scene, with the value saying which scene, e.g. Fractal’s scene CC 34. Every value counts, 0 included.")
            if engine.settings.midi.selectCCEnabled {
                ccRow("Select", value: $engine.settings.midi.selectCC, learnKey: "select")
                modePicker("Value", $engine.settings.midi.selectMode)
                if [engine.settings.midi.goCC, engine.settings.midi.backCC].contains(engine.settings.midi.selectCC) {
                    Text("This is also the GO or BACK CC; it will pick cues instead.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Toggle("MIDI Show Control (GO, GO cue n)", isOn: $engine.settings.midi.msc)
            if engine.settings.midi.msc {
                HStack {
                    Text("MSC device ID")
                    TextField("", value: $engine.settings.midi.mscDeviceID, format: .number).frame(width: 44)
                    Text(engine.settings.midi.mscDeviceID == 127 ? "(all)" : "").foregroundStyle(.secondary)
                }
            }
            Divider()
            if let e = engine.midiError { Text(e).foregroundStyle(.red) }
            Text("Listening to:").font(.caption).foregroundStyle(.secondary)
            Text(([MIDIInput.virtualName + " (virtual, for apps on this Mac)"] + engine.midiSources).joined(separator: "\n"))
                .font(.caption)
            Text("Bluetooth MIDI pedals: pair them in Audio MIDI Setup › Window › Show MIDI Studio › Bluetooth, and they appear here.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder func modePicker(_ label: String, _ mode: Binding<CueSelectMode>) -> some View {
        Picker(label, selection: mode) {
            Text("0 = cue number 1").tag(CueSelectMode.numberPlusOne)
            Text("= the cue number").tag(CueSelectMode.number)
            Text("0 = first cue in the list").tag(CueSelectMode.position)
        }
        .frame(width: 250)
        .padding(.leading, 18)
    }

    @ViewBuilder func ccRow(_ label: String, value: Binding<Int>, learnKey: String) -> some View {
        HStack {
            Text("\(label) on CC").frame(width: 86, alignment: .leading)
            TextField("", value: value, format: .number).frame(width: 44)
            Button(engine.learning == learnKey ? "Move a control…" : "Learn") {
                engine.learning = engine.learning == learnKey ? nil : learnKey
            }
            .controlSize(.small)
        }
    }
}

private struct OSCSettingsView: View {
    @EnvironmentObject var engine: CueEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("UDP port")
                TextField("", value: $engine.settings.oscPort, format: .number.grouping(.never)).frame(width: 64)
                if engine.settings.oscEnabled {
                    Text(engine.oscListening ? "Listening" : "Not listening")
                        .font(.caption).foregroundStyle(engine.oscListening ? .green : .orange)
                }
            }
            if let e = engine.oscError { Text(e).foregroundStyle(.red).font(.caption) }
            Text("""
            /gc/go          next cue
            /gc/back        previous cue
            /gc/cue/12.5    cue by number
            /cue/12.5/start QLab-style
            /gc/preset "hex" a preset code
            """)
            .font(.caption.monospaced())
            .textSelection(.enabled)
            Text("A single 0 argument is ignored, so TouchOSC-style buttons fire once. macOS may ask to allow incoming network connections.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct ActivityView: View {
    @EnvironmentObject var engine: CueEngine
    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Activity").font(.headline)
                Spacer()
                Button("Clear") { engine.events = [] }.controlSize(.small).disabled(engine.events.isEmpty)
            }
            if engine.events.isEmpty {
                Text("Triggers that arrive show up here.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(engine.events.prefix(60)) { e in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Self.time.string(from: e.time)).foregroundStyle(.secondary).monospacedDigit()
                    Text(e.text).foregroundStyle(e.ok ? Color.primary : .orange)
                }
                .font(.caption)
                .textSelection(.enabled)
            }
        }
        .padding(10)
    }
}

extension View {
    /// Records which cell the pointer is over, for double-click editing.
    func hoverCell(_ cell: CellRef) -> some View { modifier(HoverCell(cell: cell)) }
}

private struct HoverCell: ViewModifier {
    let cell: CellRef
    @EnvironmentObject var engine: CueEngine
    func body(content: Content) -> some View {
        content.onHover { inside in
            if inside { engine.hoveredCell = cell } else if engine.hoveredCell == cell { engine.hoveredCell = nil }
        }
    }
}
