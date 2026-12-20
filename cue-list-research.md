# Cue list for the Game Changer: research on external triggers

December 2026. These are notes on how other gear changes patches from outside, and which formats the Game Changer Editor could accept.

## 1. How amp modellers do it

All of them use the same core MIDI messages. They differ in numbering and in a few reserved control numbers.

| Device | Pick a preset | Banks / setlists | Within a preset (scene/snapshot) | Step next/previous |
|---|---|---|---|---|
| Fractal Axe-Fx III / FM3 / FM9 | Program Change | Bank Select (CC0/CC32) for presets above 128 | Scene Select: you choose the CC in Setup › MIDI/Remote (people commonly use CC34, value 0–7 = scenes 1–8) | Assignable CCs |
| Line 6 Helix | Program Change | **CC32 picks the setlist** (8 setlists × 128 presets on classic Helix) | **CC69** = snapshot (0 = snapshot 1…), its one fixed CC | Assignable |
| Kemper Profiler | Bank Select + Program Change (recommended for automation) | CC47 = performance | CC50–54 = slots 1–5 (behave like button presses) | CC48/49 = performance up/down |
| Neural DSP Quad Cortex | Program Change | CC32 = setlist, CC0 = upper preset range | CC43 = scene (0–7, A–H; from user posts) | CC47 = preset/scene mode |

What they have in common:

1. **Program Change (PC) picks a whole patch.** Every unit does this, and every controller and DAW can send it.
2. **Bank Select (CC0 MSB / CC32 LSB) goes before the PC** when there are more than 128 patches. Helix and Quad Cortex use it to pick a **setlist**, which is the nearest thing these units have to a cue list.
3. **One CC changes a part inside a patch** (scene or snapshot), so the sound changes without a gap.
4. **"Next/previous" CCs** for stepping, sometimes sent as a press (value above 0) followed by a release (value 0).
5. **Known problems:**
   - Some DAWs can't send CC32 (Ableton) or limit CC values (Cubase).
   - Mixing button-style CCs with PCs confuses the Kemper.
   - A CC0 value "sticks" until you change it.

Sources: [Fractal wiki: MIDI](https://wiki.fractalaudio.com/wiki/index.php?title=MIDI), [Fractal forum: CC34 for scenes](https://forum.fractalaudio.com/threads/configuring-axe-fx-iii-to-use-meloaudio-commander.159312/post-1904713), [Helix Stadium MIDI manual](https://manuals.line6.com/en/helix-stadium/live/midi), [Helix help: MIDI](https://helixhelp.netlify.app/tips-and-guides/universal/midi), [Kemper forum: performance CCs](https://forum.kemper-amps.com/forum/thread/60663-midi-command-for-performance-slot-to-enable-stomp), [Kemper forum: PC in performance mode](https://forum.kemper-amps.com/forum/thread/56860-problems-with-midi-making-program-changes-in-performance-mode), [Neural DSP: incoming MIDI](https://support.neuraldsp.com/help/incoming-midi), [Neural DSP forum: raw MIDI hex](https://unity.neuraldsp.com/t/raw-hex-code-for-midi-outlined/7715), [Morningstar setlists with Quad Cortex](https://unity.neuraldsp.com/t/morningstar-preset-change-in-setlist/9003), [Ableton: sending program changes](https://help.ableton.com/hc/en-us/articles/209070489).

## 2. Show-control formats (theatre, live shows)

**OSC (Open Sound Control)** sends messages over the network (UDP). QLab's conventions are the ones most people copy:

- `/go` presses GO.
- `/cue/{number}/start` starts a particular cue.
  - The cue "number" is part of the address and can be any text, such as `12.5` or `A`.
- QLab listens on port **53000**.
- ETC Eos lighting desks and TouchOSC talk to QLab this way.

**MIDI Show Control (MSC)** is a standard SysEx message that lighting desks, QLab and media servers all understand:

```
F0 7F <device> 02 <format> <command> <cue> 00 <list> F7
```

- Command 01 = GO, 02 = STOP, 03 = RESUME.
- The cue number is written as ASCII text, so cue 5.6 = `35 2E 36`.
- Example from ETC: `F0 7F 01 02 01 01 31 00 32 F7` = GO cue 1 in list 2.

Sources: [ETC: triggering QLab with OSC](https://support.etcconnect.com/ETC/Consoles/Eos_Family/Software_and_Programming/Triggering_QLab_from_Eos_using_OSC), [QLab group: cue numbers in OSC addresses](https://groups.google.com/g/qlab/c/hHWQ0LFLCCc), [ETC: MSC hex format](https://www.etcconnect.com/WebDocs/Controls/EosFamilyOnlineHelp/en/Content/23_Show_Control/05_MIDI_Show_Control/Hexadecimal_MIDI.htm), [Dataton WATCHOUT: MSC](https://docs.dataton.com/guide/watchout/external-control/midi-show-control.html), [Hog: MSC information](https://support.etcconnect.com/HES/Consoles/Hog_4/Software_and_Programming/Hog_Midi_Show_Control_Information), [QLab group: MIDI messages](https://groups.google.com/g/qlab/c/bTTDs06nXho).

## 3. Bluetooth

There are two kinds of Bluetooth pedal:

- **Bluetooth MIDI (BLE-MIDI).** This is standard. On a Mac it shows up as an ordinary MIDI device once it's paired in Audio MIDI Setup › MIDI Studio › Configure Bluetooth. macOS 13 and later reconnect paired devices automatically. The app needs **no Bluetooth code**: it just listens to Core MIDI. Some pedals (for example the Positive Grid BT4) use their own protocol instead and won't work.
- **Page-turner pedals** (AirTurn, PageFlip and similar). By default these pretend to be a **keyboard** and send arrow keys or Page Up/Down. Many also have a MIDI mode (AirTurn calls it Mode 7). Supporting both means **keyboard shortcuts in the app** (→ / Page Down / Space = GO, ← / Page Up = back) plus MIDI.

Sources: [Apple: MIDI over Bluetooth](https://developer.apple.com/documentation/coremidi/midi-bluetooth.md), [Audio MIDI Setup guide](https://support.apple.com/guide/audio-midi-setup/ams33f013765/mac), [Apple QA1831](https://developer.apple.com/library/ios/qa/qa1831/_index.html), [bt4bridge (non-standard BLE pedal)](https://github.com/azzzy/bt4bridge), [AirTurn BT500S](https://www.thomannmusic.com/airturn_bt500s_4.htm), [AirTurn BT200 manual](https://www.mcgill.ca/library/files/library/bt200_manual.pdf).

## 4. What this means for the Game Changer

- **The guitar has no MIDI input of its own that we know of.** Its settings do mention "MIDI in/out slots", "MIDI mode", and a Bank Z option that sends MIDI bank changes, so it may *send* MIDI. I couldn't find documentation, and nothing confirms the guitar *receives* MIDI. So the **app** has to be the cue engine. It receives MIDI, OSC or key presses and drives the guitar over USB.
- **The guitar's "audition" command (0x15)** sets the pickups live without saving anything. That suits cues well: it's instant and doesn't wear the guitar's memory. The catch is that moving the pickup selector goes back to the stored presets. So the player shouldn't touch the selector during cued sections, or the cue list should be laid out so that's fine. This is unverified on a real guitar.
- **The other option is writing presets to slots** (for example, loading a song's bank). That's slower, wears the memory, and is better kept for between songs.
- **Use in a show needs the guitar on a USB cable to the Mac**, or to a small computer near it.

## 5. Recommended set of inputs

The cue engine has three actions: **GO** (next cue), **BACK**, and **jump to cue N**.

| Input | Messages accepted | Why |
|---|---|---|
| App interface | GO / BACK buttons, double-click a cue to jump | Basic operation |
| Keyboard / page-turner pedals | Space, →, Page Down = GO; ←, Page Up = BACK | Works with any Bluetooth page turner in keyboard mode |
| MIDI (USB, network or Bluetooth MIDI) | **Program Change n** = jump to cue n (with optional CC0/CC32 bank for more than 128 cues); **two learnable CCs** for GO/BACK (default to the Kemper/Morningstar press-style, value above 0); selectable **MIDI channel** or omni | Same messages as Fractal, Helix, Kemper and QC, so any MIDI pedal, DAW or set-list app can drive it |
| MIDI Show Control | GO (with or without a cue number), STOP; device ID setting | Lighting desks and QLab can fire guitar cues as part of a show |
| OSC (UDP, port of your choice, e.g. 53001) | `/gc/go`, `/gc/back`, `/gc/cue/{number}` (number as text, e.g. `12.5`), `/gc/preset {hex}` for direct control | QLab-style addresses that QLab, Eos, MagicQ and TouchOSC can send |
| Feedback (later) | Optional OSC/MIDI out when a cue fires | Lets QLab or a desk show what the guitar is doing |

Each cue holds: a number (text, so 12.5 and 12A work), a name, a preset (wiring code), and optionally a note and how it's applied (live audition or write to slot).
