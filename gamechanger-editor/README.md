# Game Changer Preset Editor (unofficial)

An offline editor for the pickup presets on Ernie Ball Music Man Game Changer
guitars and basses. No install, no internet, no account.

## The wiring grid

The Preset tab is built around a wiring grid, modelled on the one in Ernie Ball's web app (drawn from scratch):

- Each row is a coil (P is the piezo). Each column is a connection point: Ground on the left, Output on the right.
- Drag between two dots in a row to connect that coil between those points, or click one dot and then another.
- Click a row's label, or the pickup in the picture beside the grid, to switch that coil on or off. ⇄ flips a coil's phase; reversed coils show in amber.
- The short name above the grid uses the official notation: `s` is series and `p` is parallel, e.g. `(1s2)p(4s5)`. A `'` after a coil number marks a reversed coil. This mark is my own addition.
- Press a dot in a row that already has a coil to remove that coil, as on the official app.
- A coil counts only if it's part of a left-to-right chain from Ground to Output (the official app's rule). Coils that aren't are shown grey and are left off when the preset is written or auditioned, which is also what the official app does.
- There are seven columns: Ground, points 1–5 and Output. These are the guitar's internal connection points, not the pickup magnets. The official grid has the same seven but leaves Output unlabelled. On the Majesty, Output is point 5.
- The old menu editor is still under "Edit as a list instead".

## Using it

1. Open `index.html` in **Google Chrome** or **Microsoft Edge**. Safari and Firefox
   cannot talk to USB devices, though you can still edit backup files in them.
2. Plug in the instrument and click **Connect instrument**. Chrome asks you to pick
   the device. The editor then reads all 25 presets.
3. Click **Save backup** straight away to keep a copy of what was on the instrument.
4. Edit presets. Each coil connects two points: Ground, Output, or points 1–5,
   which let you chain coils in series. The diagram and checks warn about wiring
   that would leave a coil out of the circuit.
5. **Hear it now** sends the selected preset to the instrument to try, without saving it.
6. **Write changes…** checks the instrument, downloads a backup of it, writes
   only the presets that differ, then reads them back to confirm.

**Preset library tab:** the factory, artist and style banks from Ernie Ball's
official web app (48 banks, 328 presets), read from `js/library-data.js`. That
file is Ernie Ball's data and isn't in the repository; without it the library
tab is empty and everything else works (see "The preset library is not
included" in the [top-level README](../README.md)). Load a whole bank into
bank A, B or Z, or click any wiring to put it in the selected slot. **Restore
factory presets** puts back the factory set-up for your model.

Notes on the library:
- Blues Saraceno Bank 1 and Classic Rock Guitar are filed under HH guitars but
  contain 3 presets that use the HSH middle pickup. The editor marks them as
  problems on HH guitars.
- The Majesty uses point 5 as its output. Library presets are converted for it
  automatically, the same way Ernie Ball made its own Majesty presets.
- 86 library presets use a sixth coil that no known model has. The editor keeps
  them intact but flags them.

Preset names are stored only in backup files. The instrument itself does not store names.

If Chrome will not connect when the page is opened straight from the file, serve it locally:

```bash
python3 -m http.server 8765 --directory gamechanger-editor
```

Then open http://localhost:8765.

## Status: not yet tested on a real instrument

The USB protocol comes from the notes published at
https://github.com/edwillys/gamechanger. These points are unconfirmed:

- **Slot numbers.** The editor uses slots 1–25, which is what that project's code
  sends. Its README says 0–24. Read first and compare the result with what the
  guitar plays.
- **Connection type.** The editor tries WebUSB first and falls back to WebHID.
- **Majesty.** Its type number (6), 3-preset banks and missing bank Z come from
  the official library. Slots it does not use are never written.
- **Writing.** The original project's write code looks broken, so writing has never
  been confirmed to work. Write **one** preset first and check it on the guitar.

The **Connection log** at the bottom shows every byte sent and received. Copy it
if something goes wrong.

The editor never writes firmware or the instrument's behaviour settings. It only
writes preset slots.

## Tests

```bash
node --test tests/protocol.test.js
```

The library tests are skipped when `js/library-data.js` isn't there.
