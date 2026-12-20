# Game Changer Editor

An unofficial, offline editor for the pickup presets on Ernie Ball Music Man **Game Changer** guitars and basses, with a show-control cue list. It's not affiliated with or endorsed by Ernie Ball.

The Game Changer is normally programmed through Ernie Ball's website. This project does the same job on your own computer, over USB, without the website.

## What's here

| Folder | What it is |
| --- | --- |
| [`gamechanger-mac/`](gamechanger-mac/) | **The main app.** A native macOS app (Swift, SwiftUI) with the wiring-grid preset editor, instrument read/write and backups, and a cue list. See its [README](gamechanger-mac/README.md). |
| [`gamechanger-editor/`](gamechanger-editor/) | The first version: a browser editor using WebHID (Chrome or Edge). The same editor, without the cue list. See its [README](gamechanger-editor/README.md). |
| [`cue-list-research.md`](cue-list-research.md) | Notes on how QLab, Fractal, Line 6, Kemper and others fire patch changes over MIDI and OSC, which shaped the cue list. |

### The Mac app at a glance

- **Wiring grid:** drag between dots to wire coils between Ground, points 1–5 and Output, flip phase, and see the official short notation (`1s2`, `(1s2)p(4s5)`) and plain-English names.
- **Instrument:** read, write (with an automatic backup and a read-back check), audition a preset without saving it ("Hear It Now"), and backup files.
- **Cue list:** pickup settings for a show or set, fired by GO/BACK, keys, MIDI Program Change or CC, MIDI Show Control, or OSC, so an amp modeler's pedalboard or a show controller can change the pickups. It has QLab-style groups that fold and unfold, and a library of saved groups (songs) you can take off a setlist and add back later. It warns if the guitar disconnects and re-sends the current cue when it reconnects.

## Getting started (Mac)

You need macOS 14 or later and Xcode or the Swift command-line tools.

```bash
cd gamechanger-mac
scripts/build-app.sh
cp -R "dist/Game Changer Editor.app" /Applications/
```

Then open **Game Changer Editor** from Applications or Spotlight. It's signed only for the Mac that built it, so the first time you may need to right-click it and choose **Open**.

Run the tests with `swift test` in `gamechanger-mac`.

## The preset library is not included

Both editors can show Ernie Ball's factory, artist and style preset banks (48 banks, 328 presets). That library is Ernie Ball's data, so it **isn't in this repository**. Without it everything still works: you can read, edit and write presets and use the cue list. The library panels are just empty, and the "factory presets" view shows mute slots until you read your instrument.

To use the library, put a copy where the editors look for it:

- **Mac app:** `gamechanger-mac/library/library.json` (bundled into the app by `scripts/build-app.sh`), or `~/Library/Application Support/Game Changer Editor/library.json`.
- **Web editor:** `gamechanger-editor/js/library-data.js`. `node gamechanger-mac/scripts/make-library.js` turns that file into the Mac app's `library.json`.

`library.json` looks like this:

```json
{
  "presets": { "1": "010000000061ffffffffffffffffffff" },
  "names":   { "1": ["Name", "Note"] },
  "banks":   [ { "r": 100, "name": "Bank name", "model": 5, "z": 0, "presets": [1, 2, 3] } ],
  "schemes": [ { "r": 200, "name": "Guitar HSH", "model": 5, "banks": [100, 101, 102] } ]
}
```

`presets` maps a library id to a 16-byte preset code in hex; `banks` lists presets by id (`model` is the instrument type, `z` is 1 for a bank Z list); `schemes` gives each model's factory A, B and Z banks. These files are listed in `.gitignore`, so a copy you add stays on your Mac.

## Safety

The editors write only the 25 preset slots. They never write firmware or the instrument's behaviour settings. Writing makes a backup first and reads the slots back to check them. The USB protocol (vendor 0x237e) was worked out from public sources and the official web app; see the editors' READMEs for details.

## Credits

The preset format and USB protocol notes build on [edwillys/gamechanger](https://github.com/edwillys/gamechanger). Game Changer, Ernie Ball and Music Man are trademarks of their owners.
