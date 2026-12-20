# Game Changer Editor (Mac app)

This is a native macOS app for editing the pickup presets on an Ernie Ball Music Man Game Changer guitar or bass. It's unofficial and not affiliated with Ernie Ball.

It's the same editor as the web version in `../gamechanger-editor`, rewritten in Swift and SwiftUI:

- **Wiring grid:** drag between dots to connect coils, click a wired row to remove its coil, and flip phase with ⇄. It uses the same rules as the official app: coils that aren't wired through from Ground to Output are greyed out and left off when you write.
- **Pickups:** a picture of the pickups; click a coil to switch it on or off.
- **Names:** presets are shown in the official short notation (`1s2`, `(1s2)p(4s5)`) with plain-English names.
- **Preset library:** the factory, artist and style banks, read from `library/library.json`. That file is Ernie Ball's data and isn't in the repository; without it the library is empty and everything else works. See "The preset library is not included" in the [top-level README](../README.md).
- **Instrument:** read, write (with an automatic backup and a read-back check), "Hear It Now", and backup files. Backups use the same format as the web editor.

The app needs macOS 14 or later.

## Build

```bash
scripts/build-app.sh
```

This makes `dist/Game Changer Editor.app`. Drag it to Applications.

The app is signed for this Mac only. To run it on another Mac, right-click it, choose **Open** the first time, and confirm.

## Tests

```bash
swift test
```

The tests cover the preset format, the wiring rules, the official names, the library and backups. The library tests are skipped when `library/library.json` isn't there.

## Cue list

The **Cues** tab holds an ordered list of pickup settings for a show or set. Each cue has a number (text, so `12.5` and `4A` work), a name, a preset and a note.

- **Firing** a cue sends its preset with the instrument's audition command. It plays at once and **is not saved**, and moving the pickup selector goes back to the stored presets. With no instrument connected the list runs in rehearsal mode: cues fire in the app only.
- **GO** fires the next cue and **BACK** the previous one. You can also click a cue's ▶ button (or right-click it and choose Fire), or jump to one by number.
- **Double-click any part of a cue to edit it.** Number, name and note become text boxes: Return saves, Escape cancels, clicking away saves. A cue number has to be unique, because MIDI Show Control and OSC find cues by number; a duplicate is refused with a message. Double-clicking the PC number moves the cue to that position (PC 0 is the first cue). Double-clicking the pickups opens a wiring grid under the list to rewire that cue; Done closes it.
- **Drag and drop:** the **Library** panel on the Cues tab lists the preset banks, with a search box. Drag a preset, or a slot from the list on the left:
  - onto the middle of a cue to replace its pickups (its number, name and note stay);
  - onto the top or bottom edge of a cue to add a new cue there (numbered in between, e.g. 2.5);
  - onto the dashed strip at the bottom to add it at the end.
  The ⊕ button next to a library preset adds it after the selected cue.
- **Groups** work like QLab group cues: a folder row whose cues sit indented under it, folded or unfolded with its triangle.
  - **Make one:** select cues and click the folder button (or Cues › Group Selected Cues, ⇧⌘G, or right-click › Group). With nothing selected you get an empty group. Its name is ready to type.
  - **Moving by dragging:** drag a row onto the top or bottom half of another row to put it there (a blue line shows where). Drop it on the middle of a group, or on the bottom edge of a folded group, to put it at the end of that group; drop it on the bottom edge of an open group to make it the group's first cue. To put something just after a folded group, outside it, drop it on the top edge of the row below. Dragging a group moves everything in it, and dragging one of several selected rows moves them all. Presets dropped on a group also go at its end. Groups can go inside groups.
  - **Moving with the keyboard:** Cues › Move Into Group Above (⌘]) and Move Out of Group (⌘[).
  - **Playing:** GO and BACK step through every cue in order, whether its group is folded or not, and a folded group opens when a cue inside it plays (from GO, a click, MIDI or OSC) and folds again once a cue outside it plays. Firing a group (its ▶ button, or its number from MIDI Show Control or OSC) fires its first cue. The Now/Next panel says which group a cue is in.
  - **Numbers:** a group can have a cue number, or none. Groups don't take a Program Change position, so the PC column counts cues only.
  - **Saved Groups (taking a song off the setlist):** right-click a group › **Move to Library** (or Cues › Move Group to Library, ⌥⌘L, or drag the group's row onto Saved Groups at the top of the Library panel). The group and its cues leave the list and are kept in the Library. **Copy to Library** keeps it in the list too. To put it back, drag it from the Library onto the list (between cues, under a group heading, or onto a group to go inside it), or select a cue and click its ⊕. Its cue numbers come back as they were unless they're now in use, in which case those cues get a number between their neighbours (e.g. 6.1) and a message says so. Taking the same group out again updates its saved copy. Saved groups are kept in `~/Library/Application Support/Game Changer Editor/saved-groups.json`. Right-click a saved group to delete it from the Library. To back them up or move them to another Mac, use **Export Saved Groups…** and **Import Saved Groups…** (in the ••• menu beside Saved Groups, the More menu or the Cues menu). Importing adds the file's groups to the Library: a group that is already there (exported from this Mac earlier) is updated, and nothing is removed.
  - **Ungroup** removes the group and keeps its cues. **Delete** removes the group and everything in it, after asking. Cues › Fold All / Unfold All Groups.
- **Building the list:** select a slot and click **Add Slot**. **Replace** puts the selected slot's preset into a cue. **Edit in Slot** copies a cue into the selected slot so you can change it with the grid.
- The list saves itself automatically to `~/Library/Application Support/Game Changer Editor/cue-list.json`. Use **More › Save/Open Cue List** for files.

### Triggers

| Input | What it accepts |
|---|---|
| Keys and page-turner pedals | Page Down = GO, Page Up = BACK (any tab); Space/→ and ← on the Cues tab. The app must be in front. |
| MIDI (USB, network, Bluetooth MIDI, or the app's virtual **Game Changer Cues** port) | Program Change *n* picks a cue: by default the cue at position *n* (the PC column), or set it to "0 = cue number 1" or "= the cue number". CC0/CC32 bank select reaches past 128. GO/BACK on CC 80/81 by default (press-style: value above 0; can be learnt). Optional **cue-select CC**: one CC whose value picks the cue, for scene and snapshot changes (off by default; CC 34, "0 = cue number 1"; every value counts, 0 included; can be learnt). Channel filter or any channel. |
| MIDI Show Control | `GO` (next cue) and `GO <cue>` (that cue number); device ID filter, 127 = all |
| OSC over UDP (default port 53001) | `/gc/go`, `/gc/back`, `/gc/cue/<number>` (or `/gc/cue` with the number as an argument), QLab-style `/cue/<number>/start`, `/gc/preset "<hex>"`. A single 0 argument is ignored, so press/release buttons fire once. |

### Firing cues from an amp modeler's pedalboard

Most modelers can send MIDI to the Mac when you change preset or scene, or press a footswitch. Turn on the matching setting under Triggers › MIDI:

- **Preset change sends a Program Change** (Helix "Send MIDI PC", Fractal's PC-on-preset-load setting, Boss PATCH MIDI, HeadRush "Send PC", Kemper Performance slots): use "Program Change picks a cue". Choose "0 = cue number 1" if your cue numbers follow the board's preset numbers.
- **Scene or snapshot change sends one CC with the scene in its value** (Fractal scene select, often CC 34; a scene-change message in a Quad Cortex or HeadRush preset; Helix snapshot values set in Command Center): turn on "A CC's value picks a cue", click Learn and change scene on the board. With "0 = cue number 1", scene 1 fires cue 1, scene 2 fires cue 2, and so on.
- **A footswitch sends a CC** (Helix Command Center, Boss CTL switches, Quad Cortex Preset MIDI Out): Learn it as GO or BACK.

Connections: Helix, Boss GT-1000 and Kemper (OS 10.2 and later) send MIDI over their own USB cable. Fractal units and HeadRush send what you program only from the 5-pin MIDI OUT socket, so use a USB-MIDI interface cable from there to the Mac. It shows up under "Listening to" like any other MIDI source.

### If the guitar disconnects

If the USB connection drops during a show, the Cues tab shows a large red **Guitar disconnected** warning with a timer and the cue the guitar should be on. The app tries to reconnect every second. Cues you fire while it's away aren't lost: when the guitar comes back, the app sends the latest one again. Both behaviours can be turned off under Triggers › If the guitar disconnects.

What the guitar itself does when the connection drops is **untested**. It may keep the auditioned sound, or go back to the stored preset its pickup selector is on.

To check this handling without a guitar, launch the app with `GC_TEST_HOOKS=1` (`GC_TEST_HOOKS=1 "dist/Game Changer Editor.app/Contents/MacOS/GameChanger"`). The Cues menu then has Simulate Disconnect and Simulate Reconnect.

Bluetooth MIDI pedals are paired in Audio MIDI Setup (Window › Show MIDI Studio › Bluetooth) and then appear as ordinary MIDI sources. The Activity list shows every trigger that arrives and what it did.

## How it talks to the guitar

The app uses macOS's built-in USB HID support (IOKit). No driver or Chrome extension is needed. **This is untested**: nobody has tried it with a real guitar yet. If Connect fails, open the **Instrument** tab, click **Copy Log**, and send the log to whoever is helping you. It records exactly what was sent and received.

Unconfirmed details:

- Whether the guitar appears to macOS as a HID device. If it doesn't, the app says so rather than failing silently.
- Whether slots are numbered 1–25 or 0–24.
- Whether output reports use report ID 0.

Writing changes only preset slots. It never changes the instrument's settings or firmware.

## Layout

- `Sources/GCCore`: protocol, preset encoding, wiring rules, names, the library, backups, and the cue list file and trigger parsers (MIDI, MIDI Show Control, OSC). No user interface code.
- `Sources/GameChanger`: the SwiftUI app, the USB connection, and the cue engine with its CoreMIDI and OSC inputs.
- `scripts/make-library.js`: writes `library/library.json` from the web editor's `js/library-data.js`. `Sources/GCCore/LibraryData.swift` reads it at launch.
