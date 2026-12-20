/*
 * Game Changer USB protocol and preset encoding.
 *
 * Written from the protocol notes published at
 * https://github.com/edwillys/gamechanger (README + usbgc.js).
 * Nothing here has been tested against a real instrument yet: every
 * assumption that could be wrong is marked UNVERIFIED.
 *
 * Plain script (no ES modules) so index.html works when opened from disk.
 * Also loadable from Node for tests.
 */
(function (root) {
  'use strict';

  var REPORT_SIZE = 64;
  var USB_VENDOR_ID = 0x237e;
  var USB_PRODUCT_ID = 0x0001;

  // Request byte -> response is request | 0x80.
  var CMD = {
    READ_CONFIG: 0x00,
    READ_MEMORY: 0x01,
    READ_BEHAVIOR: 0x02,
    READ_SCHEME_BANKS: 0x03,
    READ_PRESET_ID: 0x04,
    READ_PRESET: 0x05,
    READ_BATTERY: 0x0a,
    WRITE_PRESET_ID: 0x0f,
    WRITE_PRESET: 0x10,
    AUDITION: 0x15,
    MUTE_ON: 0x16,
    MUTE_OFF: 0x17
  };

  // UNVERIFIED: the published README says slots are 0-24, but the read code
  // that the port's author actually used sends 1-25. We follow the code.
  var SLOT_BASE = 1;

  var NODE_GROUND = 0;
  var NODE_OUTPUT = 6;  // default output point; the Majesty uses 5 (see INSTRUMENT_TYPES)
  var NODE_COUNT = 7;   // nodes 0..6
  var MAX_COILS = 6;    // the preset format has room for 6 coils

  var MASK_PIEZO = 0x40;
  var MASK_MUTE = 0x80;

  // Terminal ids for each coil's two ends (low nibble of each coil byte).
  var COIL_TERMINALS = [
    [0x0, 0x1],
    [0x2, 0x3],
    [0x4, 0x5],
    [0x8, 0x9],
    [0xa, 0xb],
    [0xc, 0xd]
  ];
  // Byte offset of each coil's 2-byte entry in the 16-byte preset.
  var COIL_OFFSETS = [4, 6, 8, 10, 12, 14];

  var HH = ['Bridge humbucker, coil 1', 'Bridge humbucker, coil 2', 'Neck humbucker, coil 1', 'Neck humbucker, coil 2'];
  var HSH = ['Bridge humbucker, coil 1', 'Bridge humbucker, coil 2', 'Middle single coil', 'Neck humbucker, coil 1', 'Neck humbucker, coil 2'];
  // bankSize: presets per bank on the selector. The Majesty's factory banks
  // hold 3 presets and it has no bank Z (from the official preset library).
  var INSTRUMENT_TYPES = {
    1: { name: 'Reflex Bass HH', coils: HH, piezo: false, output: 6, bankSize: 5, bankZ: true },
    2: { name: 'Reflex Guitar HH', coils: HH, piezo: false, output: 6, bankSize: 5, bankZ: true },
    3: { name: 'Reflex Guitar HH + piezo', coils: HH, piezo: true, output: 6, bankSize: 5, bankZ: true },
    4: { name: 'Reflex Guitar HSH', coils: HSH, piezo: false, output: 6, bankSize: 5, bankZ: true },
    5: { name: 'Reflex Guitar HSH + piezo', coils: HSH, piezo: true, output: 6, bankSize: 5, bankZ: true },
    6: { name: 'Majesty Guitar HH + piezo', coils: HH, piezo: true, output: 5, bankSize: 3, bankZ: false }
  };

  // 25 slots: A1-A5, B1-B5, Z1-Z15.
  var SLOTS = [];
  (function () {
    var i;
    for (i = 1; i <= 5; i++) SLOTS.push('A' + i);
    for (i = 1; i <= 5; i++) SLOTS.push('B' + i);
    for (i = 1; i <= 15; i++) SLOTS.push('Z' + i);
  })();

  // ---------- hex helpers ----------

  function toHex(bytes) {
    var s = '';
    for (var i = 0; i < bytes.length; i++) s += ('0' + (bytes[i] & 0xff).toString(16)).slice(-2);
    return s;
  }

  function fromHex(hex) {
    hex = String(hex).replace(/[^0-9a-fA-F]/g, '');
    if (hex.length % 2) throw new Error('Hex string has an odd length');
    var out = new Uint8Array(hex.length / 2);
    for (var i = 0; i < out.length; i++) out[i] = parseInt(hex.substr(i * 2, 2), 16);
    return out;
  }

  function ascii(bytes) {
    var s = '';
    for (var i = 0; i < bytes.length; i++) {
      var c = bytes[i];
      s += c >= 32 && c < 127 ? String.fromCharCode(c) : '';
    }
    return s;
  }

  // ---------- preset (16 bytes) <-> editable model ----------

  /**
   * Preset model:
   * { coils: [ {on, a, b} x5 ], piezo, mute, extra: hex of bytes 1-3 and 14-15 }
   * a = node the coil's first terminal is wired to, b = node of its second.
   * "Normal" polarity is a < b (first terminal toward ground).
   */
  function decodePreset(hexOrBytes) {
    var b = typeof hexOrBytes === 'string' ? fromHex(hexOrBytes) : hexOrBytes;
    if (b.length !== 16) throw new Error('A preset is 16 bytes, got ' + b.length);
    var mask = b[0];
    var coils = [];
    for (var c = 0; c < MAX_COILS; c++) {
      var x = b[COIL_OFFSETS[c]], y = b[COIL_OFFSETS[c] + 1];
      var on = !!(mask & (1 << c));
      if (x === 0xff && y === 0xff) {
        coils.push({ on: false, a: NODE_GROUND, b: NODE_OUTPUT });
      } else {
        // raw keeps the bytes of a coil that is switched off, so they survive a round trip
        coils.push({ on: on, a: x >> 4, b: y >> 4, raw: on ? null : [x, y] });
      }
    }
    return {
      coils: coils,
      piezo: !!(mask & MASK_PIEZO),
      mute: !!(mask & MASK_MUTE),
      extra: { b1: b[1], b2: b[2], b3: b[3] }
    };
  }

  function encodePreset(p) {
    var b = new Uint8Array(16).fill(0xff);
    var mask = 0;
    var ex = p.extra || { b1: 0, b2: 0, b3: 0 };
    b[1] = ex.b1; b[2] = ex.b2; b[3] = ex.b3;
    for (var c = 0; c < MAX_COILS; c++) {
      var coil = p.coils[c];
      if (!coil) continue;
      if (!coil.on) {
        if (coil.raw) { b[COIL_OFFSETS[c]] = coil.raw[0]; b[COIL_OFFSETS[c] + 1] = coil.raw[1]; }
        continue;
      }
      mask |= 1 << c;
      b[COIL_OFFSETS[c]] = ((coil.a & 0xf) << 4) | COIL_TERMINALS[c][0];
      b[COIL_OFFSETS[c] + 1] = ((coil.b & 0xf) << 4) | COIL_TERMINALS[c][1];
    }
    if (p.piezo) mask |= MASK_PIEZO;
    if (p.mute) mask |= MASK_MUTE;
    b[0] = mask;
    return b;
  }

  function emptyPreset() {
    var coils = [];
    for (var i = 0; i < MAX_COILS; i++) coils.push({ on: false, a: NODE_GROUND, b: NODE_OUTPUT });
    return { coils: coils, piezo: false, mute: false, extra: { b1: 0, b2: 0, b3: 0 } };
  }

  // ---------- circuit check ----------

  /**
   * Returns a list of {level: 'error'|'warning', text} problems.
   * A coil is useful only if current can flow ground -> coil -> output.
   */
  function checkPreset(p, coilCount, coilNames, output) {
    if (output === undefined) output = NODE_OUTPUT;
    var problems = [];
    var active = [];
    for (var c = 0; c < MAX_COILS; c++) {
      var coil = p.coils[c];
      if (!coil.on) continue;
      if (c >= coilCount) {
        problems.push({ level: 'warning', text: 'Uses coil ' + (c + 1) + ', which this instrument does not have.' });
        continue;
      }
      var name = coilNames ? coilNames[c] : 'Coil ' + (c + 1);
      if (coil.a === coil.b) {
        problems.push({ level: 'error', text: name + ': both ends are on point ' + coil.a + ', so it is shorted out.' });
        continue;
      }
      if (coil.a > output || coil.b > output) {
        problems.push({ level: 'error', text: name + ': uses a connection point beyond Output (point ' + output + ') for this instrument.' });
        continue;
      }
      active.push({ idx: c, name: name, a: coil.a, b: coil.b });
    }

    if (active.length === 0) {
      if (!p.piezo && !p.mute) problems.push({ level: 'warning', text: 'No pickups are on, so this preset is silent.' });
      return problems;
    }

    // Same rule as the official app: a coil counts only if it is part of a
    // left-to-right chain from Ground to Output. Coils that aren't are shown
    // grey and left off when the preset is written.
    var live = liveCoils(p, output);
    active.forEach(function (c) {
      if (!live[c.idx]) {
        problems.push({ level: 'warning', text: c.name + ' isn\u2019t connected through from Ground to Output, so it\u2019s greyed out and will be left off when you write (the official app does the same).' });
      }
    });
    return problems;
  }

  /**
   * Which coils are part of a complete circuit, using the official app's
   * rule: with each coil running from its lower point to its higher point,
   * a coil is live if it reaches Ground through coils ending where it starts,
   * and reaches Output through coils starting where it ends.
   * Returns an array of 6 booleans.
   */
  function liveCoils(p, output) {
    var span = p.coils.map(function (c) {
      if (!c.on || c.a === c.b || c.a > output || c.b > output) return null;
      return [Math.min(c.a, c.b), Math.max(c.a, c.b)];
    });
    function reach(k, toGround, seen) {
      var s = span[k];
      if (toGround ? s[0] === NODE_GROUND : s[1] === output) return true;
      seen[k] = true;
      for (var i = 0; i < span.length; i++) {
        if (!span[i] || seen[i]) continue;
        if (toGround ? span[i][1] === s[0] : span[i][0] === s[1]) {
          if (reach(i, toGround, seen)) return true;
        }
      }
      return false;
    }
    return span.map(function (s, k) { return !!s && reach(k, true, {}) && reach(k, false, {}); });
  }

  /** The preset as it will be written: coils that aren't live are switched off. */
  function pruneUnconnected(p, output) {
    var live = liveCoils(p, output);
    var q = JSON.parse(JSON.stringify(p));
    q.coils.forEach(function (c, k) { if (c.on && !live[k]) { c.on = false; c.raw = null; } });
    return q;
  }

  var SHORT_NAMES = {
    4: ['Bridge 1', 'Bridge 2', 'Neck 1', 'Neck 2'],
    5: ['Bridge 1', 'Bridge 2', 'Middle', 'Neck 1', 'Neck 2']
  };
  var HUMBUCKERS = {
    4: [[0, 1, 'Bridge HB'], [2, 3, 'Neck HB']],
    5: [[0, 1, 'Bridge HB'], [3, 4, 'Neck HB']]
  };

  function humbuckerOf(pair, hbs) {
    for (var i = 0; i < hbs.length; i++) {
      var h = hbs[i];
      if ((pair[0] === h[0] && pair[1] === h[1]) || (pair[0] === h[1] && pair[1] === h[0])) return h[2];
    }
    return null;
  }

  /**
   * Splits a wiring into chains, each a series path from Ground to Output.
   * Chains are in parallel with each other. Returns null for circuits that
   * are not simple series/parallel combinations.
   * Each chain is a list of {c: coil index, rev: polarity reversed}.
   */
  function chainsOf(p, type) {
    var t = INSTRUMENT_TYPES[type] || INSTRUMENT_TYPES[5];
    var out = t.output, n = t.coils.length;
    var active = [];
    for (var c = 0; c < MAX_COILS; c++) if (p.coils[c].on) active.push(c);
    if (active.some(function (c) { return c >= n; })) return null;
    var used = {}, chains = [];
    var starts = active.filter(function (c) { return p.coils[c].a === NODE_GROUND || p.coils[c].b === NODE_GROUND; });
    for (var i = 0; i < starts.length; i++) {
      var node = NODE_GROUND, coil = starts[i], chain = [];
      if (used[coil]) continue;
      while (true) {
        var k = p.coils[coil];
        used[coil] = true;
        var rev = k.a !== node;                 // first terminal should face Ground
        chain.push({ c: coil, rev: rev });
        node = rev ? k.a : k.b;
        if (node === out) break;
        if (node === NODE_GROUND) return null;
        var next = active.filter(function (o) { return !used[o] && (p.coils[o].a === node || p.coils[o].b === node); });
        var joined = active.filter(function (o) { return p.coils[o].a === node || p.coils[o].b === node; });
        if (next.length !== 1 || joined.length !== 2) return null;
        coil = next[0];
      }
      chains.push(chain);
    }
    if (active.some(function (c) { return !used[c]; })) return null;
    return chains;
  }

  /**
   * Plain-language name for a wiring, e.g. "Bridge HB + Middle",
   * "Neck HB (parallel)", "Bridge 1–Neck 2 series", with ↺ marking a
   * reversed-polarity coil. Falls back to listing coils for unusual circuits.
   */
  function summarizePreset(p, type) {
    var t = INSTRUMENT_TYPES[type] || INSTRUMENT_TYPES[5];
    if (p.mute) return 'Mute';
    var n = t.coils.length;
    var names = SHORT_NAMES[n] || t.coils, hbs = HUMBUCKERS[n] || [];
    var active = [];
    for (var c = 0; c < MAX_COILS; c++) if (p.coils[c].on) active.push(c);
    var piezo = p.piezo ? 'Piezo' : '';
    if (!active.length) return piezo || 'Silent';
    var label = function (c, rev) { return (names[c] || 'Coil ' + (c + 1)) + (rev ? ' ↺' : ''); };
    var chains = chainsOf(p, type);
    if (!chains) {
      return 'Custom: ' + active.map(function (c) { return label(c, p.coils[c].a > p.coils[c].b); }).join(', ') + (piezo ? ' + Piezo' : '');
    }
    var anyRev = function (ch) { return ch.some(function (x) { return x.rev; }); };
    var parts;
    if (chains.length === 2 && chains[0].length === 1 && chains[1].length === 1 && !anyRev(chains[0]) && !anyRev(chains[1]) &&
        humbuckerOf([chains[0][0].c, chains[1][0].c], hbs)) {
      parts = [humbuckerOf([chains[0][0].c, chains[1][0].c], hbs) + ' (parallel)'];
    } else {
      parts = chains.map(function (ch) {
        if (ch.length === 1) return label(ch[0].c, ch[0].rev);
        if (ch.length === 2 && !anyRev(ch)) {
          var hb = humbuckerOf([ch[0].c, ch[1].c], hbs);
          if (hb) return hb;
        }
        return ch.map(function (x) { return label(x.c, x.rev); }).join('–') + ' series';
      });
    }
    if (piezo) parts.push('Piezo');
    return parts.join(' + ');
  }

  /**
   * The official app's short notation: coil numbers joined by s (series)
   * and p (parallel), e.g. "1s2", "2p4", "(1s2)p(4s5)". A reversed coil is
   * marked with ' (e.g. "1s2'"), an unofficial addition.
   */
  function notatePreset(p, type) {
    if (p.mute) return 'MUTE';
    var active = p.coils.filter(function (c) { return c.on; });
    if (!active.length) return p.piezo ? 'Piezo' : '—';
    var chains = chainsOf(p, type);
    var txt;
    if (!chains) txt = '?';
    else {
      // Sort chains and coils within series by coil number, as the official names do.
      var parts = chains.map(function (ch) {
        return ch.map(function (x) { return (x.c + 1) + (x.rev ? "'" : ''); });
      });
      parts.forEach(function (ch) { ch.sort(); });
      parts.sort(function (a, b) { return a[0].localeCompare(b[0]); });
      txt = parts.map(function (ch) {
        var j = ch.join('s');
        return ch.length > 1 && parts.length > 1 ? '(' + j + ')' : j;
      }).join('p');
    }
    return p.piezo ? txt + ' + Piezo' : txt;
  }

  // ---------- device info parsing ----------

  function parseConfig(b) {
    return {
      model: b[0],
      type: b[1],
      serial: ascii(b.slice(2, 10)),
      hardware: ascii(b.slice(10, 14)),
      lever: b[14],
      hex: toHex(b)
    };
  }

  function parseMemory(b) {
    return {
      restore: b[0],
      eeprom: ascii(b.slice(1, 5)),
      firmware: ascii(b.slice(5, 9)),
      hex: toHex(b)
    };
  }

  var BEHAVIOR_FIELDS = [
    ['Bank A behaviour', null],
    ['Bank B behaviour', null],
    ['Bank Z behaviour', null],
    ['Bank Z kick-out', null],
    ['Output routing', { 1: 'Mono (everything on the tip)', 2: 'Stereo (magnetic on tip, piezo separate)' }],
    ['Piezo knob', { 1: 'Blend magnetic/piezo + master volume', 2: 'Separate volumes for magnetic and piezo' }],
    ['Piezo button', { 1: 'Depends on the preset', 2: 'Independent of the preset' }],
    ['MIDI in slots', null],
    ['MIDI out slots', null],
    ['MIDI mode', null],
    ['Bank Z size', null],
    ['Bank Z switch', { 1: 'Up/down step through bank Z', 2: 'Up = Z1, down = Z2', 3: 'Up = Z1, down = back to A/B', 4: 'Up/down send MIDI bank changes' }]
  ];

  function parseBehavior(b) {
    var rows = [];
    for (var i = 0; i < BEHAVIOR_FIELDS.length && i < b.length; i++) {
      var f = BEHAVIOR_FIELDS[i];
      rows.push({ label: f[0], value: b[i], text: f[1] && f[1][b[i]] ? f[1][b[i]] : String(b[i]) });
    }
    return { rows: rows, hex: toHex(b) };
  }

  // ---------- request building ----------

  function buildRequest(cmd, payload) {
    var buf = new Uint8Array(REPORT_SIZE);
    buf[0] = cmd;
    if (payload) for (var i = 0; i < payload.length; i++) buf[1 + i] = payload[i];
    return buf;
  }

  function slotPointer(slotIndex) { return slotIndex + SLOT_BASE; }

  function writePresetIdPayload(slotIndex, presetId) {
    return [slotPointer(slotIndex), presetId & 0xff, (presetId >> 8) & 0xff];
  }

  function writePresetPayload(slotIndex, presetBytes) {
    var out = [slotPointer(slotIndex)];
    for (var i = 0; i < 16; i++) out.push(presetBytes[i]);
    return out;
  }

  function auditionPayload(presetId, presetBytes) {
    var out = [presetId & 0xff, (presetId >> 8) & 0xff, 0, 0];
    for (var i = 0; i < 16; i++) out.push(presetBytes[i]);
    return out;
  }

  // ---------- backup files ----------

  /** Accepts this app's backups and the edwillys/gamechanger JSON format. */
  function parseBackupFile(json) {
    var data = typeof json === 'string' ? JSON.parse(json) : json;
    if (data.format === 'gamechanger-local-backup') {
      if (!Array.isArray(data.presets) || data.presets.length !== 25) throw new Error('Backup must contain 25 presets.');
      return {
        type: data.instrument && data.instrument.type || 5,
        instrument: data.instrument || {},
        presets: data.presets.map(function (p) {
          return { id: p.id | 0, code: String(p.code).toLowerCase(), name: p.name || '' };
        })
      };
    }
    if (Array.isArray(data.p_id)) {
      var presets = SLOTS.map(function () { return null; });
      data.p_id.forEach(function (p) {
        var bank = parseInt(p.bank_index, 10), idx = parseInt(p.preset_index, 10);
        var slot = bank === 0 ? idx : bank === 1 ? 5 + idx : 10 + idx;
        if (slot >= 0 && slot < 25) presets[slot] = { id: parseInt(p.preset_id, 10) || 0, code: String(p.preset_code).toLowerCase(), name: p.name || '' };
      });
      var type = data.config ? fromHex(data.config)[1] : 5;
      return {
        type: type,
        instrument: { configHex: data.config, memoryHex: data.memory, behaviorHex: data.behavior },
        presets: presets.map(function (p) { return p || { id: 0, code: toHex(encodePreset(emptyPreset())), name: '' }; })
      };
    }
    throw new Error('This file is not a Game Changer preset backup.');
  }

  function makeBackupFile(state) {
    return {
      format: 'gamechanger-local-backup',
      version: 1,
      savedAt: new Date().toISOString(),
      instrument: state.instrument,
      presets: state.presets.map(function (p, i) {
        return { slot: SLOTS[i], id: p.id, code: p.code, name: p.name || '' };
      })
    };
  }

  var api = {
    REPORT_SIZE: REPORT_SIZE,
    USB_VENDOR_ID: USB_VENDOR_ID,
    USB_PRODUCT_ID: USB_PRODUCT_ID,
    CMD: CMD,
    SLOT_BASE: SLOT_BASE,
    NODE_GROUND: NODE_GROUND,
    NODE_OUTPUT: NODE_OUTPUT,
    NODE_COUNT: NODE_COUNT,
    MAX_COILS: MAX_COILS,
    INSTRUMENT_TYPES: INSTRUMENT_TYPES,
    SLOTS: SLOTS,
    toHex: toHex,
    fromHex: fromHex,
    decodePreset: decodePreset,
    encodePreset: encodePreset,
    emptyPreset: emptyPreset,
    checkPreset: checkPreset,
    liveCoils: liveCoils,
    pruneUnconnected: pruneUnconnected,
    summarizePreset: summarizePreset,
    notatePreset: notatePreset,
    chainsOf: chainsOf,
    parseConfig: parseConfig,
    parseMemory: parseMemory,
    parseBehavior: parseBehavior,
    buildRequest: buildRequest,
    slotPointer: slotPointer,
    writePresetIdPayload: writePresetIdPayload,
    writePresetPayload: writePresetPayload,
    auditionPayload: auditionPayload,
    parseBackupFile: parseBackupFile,
    makeBackupFile: makeBackupFile
  };

  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.GCProtocol = api;
})(typeof window !== 'undefined' ? window : this);
