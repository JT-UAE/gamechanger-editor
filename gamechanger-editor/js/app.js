(function () {
  'use strict';
  var P = window.GCProtocol;
  var $ = function (id) { return document.getElementById(id); };

  // js/library-data.js (Ernie Ball's preset library) isn't in the repository;
  // without it the editor runs with an empty library. See the README.
  var LIB = window.GCLibrary || { presets: {}, names: {}, banks: [], schemes: [] };

  function pointName(n, output) {
    if (n === 0) return 'Ground';
    if (n === output) return 'Output';
    return 'Point ' + n;
  }

  var state = {
    type: 5,
    source: 'demo',          // 'demo' | 'device' | 'file'
    sourceName: '',
    instrument: {},          // config/memory/behavior/battery from the device or a file
    presets: [],             // [{id, code, name}] x25
    baseline: [],            // what was loaded, for "changed" markers
    selected: 0,
    connected: false,
    busy: false
  };

  var transport = new window.GCTransport(log, function () {
    state.connected = false;
    banner('info', 'The instrument was disconnected.');
    render();
  });

  // ---------------- factory presets & library ----------------

  var MUTE_CODE = '80000000ffffffffffffffffffffffff';

  /**
   * Library presets are wired for Output = point 6. On a model whose output is
   * another point (Majesty: 5), move the output connections there, the same way
   * Ernie Ball's own Majesty presets were made ("13 in 5 column").
   */
  function adaptCode(code, type) {
    var out = P.INSTRUMENT_TYPES[type].output;
    if (out === P.NODE_OUTPUT) return code;
    var p = P.decodePreset(code);
    var on = p.coils.filter(function (c) { return c.on; });
    if (on.some(function (c) { return c.a === out || c.b === out; })) return code;
    on.forEach(function (c) {
      if (c.a === P.NODE_OUTPUT) c.a = out;
      if (c.b === P.NODE_OUTPUT) c.b = out;
    });
    return P.toHex(P.encodePreset(p));
  }

  function libCode(r) { return adaptCode(LIB.presets[r], state.type); }

  function libPreset(r, label) {
    var n = LIB.names[r];
    return { id: r, code: libCode(r), name: (n && n[0]) || label || '' };
  }

  function libBank(r) {
    for (var i = 0; i < LIB.banks.length; i++) if (LIB.banks[i].r === r) return LIB.banks[i];
    return null;
  }

  /** Slot indexes a bank letter covers on this model. */
  function bankSlots(letter, type) {
    var t = P.INSTRUMENT_TYPES[type], out = [], i;
    if (letter === 'A') for (i = 0; i < t.bankSize; i++) out.push(i);
    if (letter === 'B') for (i = 0; i < t.bankSize; i++) out.push(5 + i);
    if (letter === 'Z' && t.bankZ) for (i = 0; i < 15; i++) out.push(10 + i);
    return out;
  }

  function slotUsed(i, type) {
    return bankSlots('A', type).concat(bankSlots('B', type), bankSlots('Z', type)).indexOf(i) >= 0;
  }

  /** The factory set-up for a model, as 25 slots. Unused slots are mute. */
  function factoryPresets(type) {
    var scheme = LIB.schemes.filter(function (s) { return s.model === type; })[0];
    var out = [];
    for (var i = 0; i < 25; i++) out.push({ id: 262, code: MUTE_CODE, name: '' });
    if (!scheme) return out;
    ['A', 'B', 'Z'].forEach(function (letter, k) {
      var bank = libBank(scheme.banks[k]);
      if (!bank) return;
      bankSlots(letter, type).forEach(function (slot, j) {
        if (bank.presets[j] !== undefined) out[slot] = libPreset(bank.presets[j], '');
      });
    });
    return out;
  }

  function loadDemo(type) {
    state.type = type;
    state.source = 'demo';
    state.sourceName = '';
    state.instrument = {};
    state.presets = factoryPresets(type);
    snapshotBaseline();
  }

  function snapshotBaseline() {
    state.baseline = state.presets.map(function (p) { return { id: p.id, code: p.code, name: p.name }; });
  }

  // ---------------- helpers ----------------

  function typeInfo() { return P.INSTRUMENT_TYPES[state.type] || P.INSTRUMENT_TYPES[5]; }
  function current() { return state.presets[state.selected]; }
  function decoded(i) { return P.decodePreset(state.presets[i].code); }
  function isChanged(i) { return state.presets[i].code !== state.baseline[i].code; }
  /** The code that actually goes to the instrument: coils not wired through are left off. */
  function outCode(i) {
    return P.toHex(P.encodePreset(P.pruneUnconnected(decoded(i), typeInfo().output)));
  }

  function problemsFor(i) { var t = typeInfo(); return P.checkPreset(decoded(i), t.coils.length, t.coils, t.output); }

  function log(kind, text) {
    var el = $('log');
    var ts = new Date().toLocaleTimeString();
    var tag = { out: '→', in: '←', note: '·', error: '!' }[kind] || '·';
    el.textContent += ts + ' ' + tag + ' ' + text + '\n';
    el.scrollTop = el.scrollHeight;
  }

  function banner(kind, html) {
    var b = $('banner');
    if (!kind) { b.hidden = true; return; }
    b.className = 'banner ' + kind;
    b.innerHTML = html;
    b.hidden = false;
  }

  function esc(s) { return String(s).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); }

  function download(filename, obj) {
    var blob = new Blob([JSON.stringify(obj, null, 2)], { type: 'application/json' });
    var a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    setTimeout(function () { URL.revokeObjectURL(a.href); a.remove(); }, 1000);
  }

  function backupName(prefix) {
    var serial = state.instrument.serial ? '-' + state.instrument.serial.replace(/[^\w-]/g, '') : '';
    var d = new Date();
    var stamp = d.getFullYear() + '-' + ('0' + (d.getMonth() + 1)).slice(-2) + '-' + ('0' + d.getDate()).slice(-2) +
      '_' + ('0' + d.getHours()).slice(-2) + ('0' + d.getMinutes()).slice(-2);
    return (prefix || 'gamechanger-backup') + serial + '_' + stamp + '.json';
  }

  function setBusy(b) { state.busy = b; renderButtons(); }

  var gridCtl = null, gridSlot = null;
  var lastSpan = {};   // remembers a coil's connection while it is switched off

  function toggleCoil(k) {
    var key = state.selected + ':' + k;
    updatePreset(function (p) {
      var c = p.coils[k];
      if (c.on) {
        lastSpan[key] = [c.a, c.b];
        c.on = false;
        c.raw = null;
      } else {
        var out = typeInfo().output;
        var span = lastSpan[key] || (c.a !== c.b && c.a <= out && c.b <= out && !c.raw ? [c.a, c.b] : [P.NODE_GROUND, out]);
        c.on = true; c.raw = null; c.a = span[0]; c.b = span[1];
        p.mute = false;
      }
    });
    renderButtons();
  }

  function updatePreset(mutator) {
    var p = decoded(state.selected);
    mutator(p);
    current().code = P.toHex(P.encodePreset(p));
    renderSlots();
    renderEditor();
  }

  // ---------------- instrument I/O ----------------

  async function connect() {
    banner(null);
    try {
      var kind = await transport.connect('auto');
      state.connected = true;
      log('note', 'Connected (' + kind + ')');
      render();
      await readAll();
    } catch (e) {
      log('error', e.message);
      banner('error', esc(e.message));
      render();
    }
  }

  async function readDevice(progress) {
    var C = P.CMD;
    var r = {};
    await transport.request(C.MUTE_ON);
    try {
      r.config = P.parseConfig(await transport.request(C.READ_CONFIG));
      r.memory = P.parseMemory(await transport.request(C.READ_MEMORY));
      r.behavior = P.parseBehavior(await transport.request(C.READ_BEHAVIOR));
      r.schemeHex = P.toHex(await transport.request(C.READ_SCHEME_BANKS));
      try { r.battery = (await transport.request(C.READ_BATTERY))[0]; } catch (e) { r.battery = null; }
      r.presets = [];
      for (var i = 0; i < 25; i++) {
        if (progress) progress(i);
        try {
          var idBytes = await transport.request(C.READ_PRESET_ID, [P.slotPointer(i)]);
          var code = await transport.request(C.READ_PRESET, [P.slotPointer(i)]);
          r.presets.push({ id: idBytes[0] | (idBytes[1] << 8), code: P.toHex(code.slice(0, 16)) });
        } catch (e) {
          // A model with fewer slots (e.g. Majesty) may not answer for the ones it lacks.
          if (P.INSTRUMENT_TYPES[r.config.type] && !slotUsed(i, r.config.type)) {
            log('note', 'Slot ' + P.SLOTS[i] + ' did not answer; this model does not use it.');
            r.presets.push({ id: 262, code: MUTE_CODE, unread: true });
          } else throw e;
        }
      }
    } finally {
      await transport.request(C.MUTE_OFF).catch(function (e) { log('error', 'Could not unmute: ' + e.message); });
    }
    return r;
  }

  function instrumentFromRead(r) {
    return {
      type: r.config.type,
      serial: r.config.serial,
      hardware: r.config.hardware,
      firmware: r.memory.firmware,
      eeprom: r.memory.eeprom,
      battery: r.battery,
      configHex: r.config.hex,
      memoryHex: r.memory.hex,
      behaviorHex: r.behavior.hex,
      schemeHex: r.schemeHex
    };
  }

  async function readAll() {
    if (!confirmDiscard()) return;
    setBusy(true);
    try {
      var r = await readDevice(function (i) { banner('info', 'Reading preset ' + P.SLOTS[i] + ' of 25…'); });
      if (!P.INSTRUMENT_TYPES[r.config.type]) throw new Error('The instrument reported an unknown type (' + r.config.type + ').');
      // Keep names the user typed if the slot's wiring is unchanged.
      var oldNames = state.source === 'device' ? state.presets.map(function (p) { return p.name; }) : [];
      state.type = r.config.type;
      state.source = 'device';
      state.sourceName = '';
      state.instrument = instrumentFromRead(r);
      state.presets = r.presets.map(function (p, i) { return { id: p.id, code: p.code, name: oldNames[i] || '' }; });
      snapshotBaseline();
      banner('ok', 'Read all 25 presets from your ' + esc(typeInfo().name) + '. Click <b>Save backup</b> to keep a copy on this Mac.');
    } catch (e) {
      log('error', e.message);
      banner('error', 'Reading failed: ' + esc(e.message) + ' The connection log below shows exactly what was sent and received.');
    } finally {
      setBusy(false);
      render();
    }
  }

  async function startWrite() {
    if (!state.connected) return;
    var t = typeInfo();
    // Refuse to write anything with wiring errors.
    var bad = [];
    for (var i = 0; i < 25; i++) if (problemsFor(i).some(function (p) { return p.level === 'error'; })) bad.push(P.SLOTS[i]);
    setBusy(true);
    var deviceNow;
    try {
      banner('info', 'Checking what is on the instrument now…');
      deviceNow = await readDevice(function (i) { banner('info', 'Checking preset ' + P.SLOTS[i] + ' of 25…'); });
    } catch (e) {
      banner('error', 'Could not read the instrument before writing: ' + esc(e.message));
      setBusy(false);
      return;
    }
    setBusy(false);
    if (deviceNow.config.type !== state.type) {
      banner('error', 'These presets are for a ' + esc(t.name) + ', but the connected instrument is a ' +
        esc((P.INSTRUMENT_TYPES[deviceNow.config.type] || { name: 'type ' + deviceNow.config.type }).name) + '. Nothing was written.');
      return;
    }
    var diffs = [];
    state.presets.forEach(function (p, i) {
      var d = deviceNow.presets[i];
      if (!slotUsed(i, state.type) || d.unread) return;
      if (outCode(i) !== d.code || p.id !== d.id) diffs.push(i);
    });
    if (!diffs.length) { banner('ok', 'The instrument already has exactly these presets. Nothing to write.'); return; }
    var badDiffs = diffs.filter(function (i) { return bad.indexOf(P.SLOTS[i]) >= 0; });
    if (badDiffs.length) {
      banner('error', 'Fix the wiring problems in ' + badDiffs.map(function (i) { return P.SLOTS[i]; }).join(', ') + ' before writing.');
      return;
    }

    $('writeSummary').textContent = diffs.length + ' preset' + (diffs.length > 1 ? 's differ' : ' differs') + ' from what is on the instrument and will be written:';
    $('writeList').innerHTML = diffs.map(function (i) {
      var p = state.presets[i];
      return '<li><b>' + P.SLOTS[i] + '</b> ' + esc(p.name || P.summarizePreset(decoded(i), state.type)) + '</li>';
    }).join('');
    var dlg = $('writeDialog');
    dlg.returnValue = '';
    dlg.showModal();
    dlg.addEventListener('close', function onClose() {
      dlg.removeEventListener('close', onClose);
      if (dlg.returnValue === 'ok') doWrite(diffs, deviceNow);
    });
  }

  async function doWrite(slots, deviceNow) {
    var C = P.CMD;
    // 1. Backup of what is on the instrument right now.
    var backupState = {
      instrument: instrumentFromRead(deviceNow),
      presets: deviceNow.presets.map(function (p, i) { return { id: p.id, code: p.code, name: state.baseline[i] && state.baseline[i].code === p.code ? state.baseline[i].name : '' }; })
    };
    download(backupName('gamechanger-before-write'), P.makeBackupFile(backupState));
    log('note', 'Downloaded a backup of the instrument before writing.');

    // What gets written: grey (unconnected) coils are dropped, as the official app does.
    slots.forEach(function (i) { state.presets[i].code = outCode(i); });
    render();
    setBusy(true);
    var failed = null;
    try {
      await transport.request(C.MUTE_ON);
      for (var k = 0; k < slots.length; k++) {
        var i = slots[k], p = state.presets[i];
        banner('info', 'Writing ' + P.SLOTS[i] + ' (' + (k + 1) + ' of ' + slots.length + ')…');
        await transport.request(C.WRITE_PRESET_ID, P.writePresetIdPayload(i, p.id));
        await transport.request(C.WRITE_PRESET, P.writePresetPayload(i, P.fromHex(p.code)));
      }
    } catch (e) {
      failed = e;
    } finally {
      await transport.request(C.MUTE_OFF).catch(function () {});
    }
    if (failed) {
      log('error', failed.message);
      banner('error', 'Writing stopped: ' + esc(failed.message) + ' A backup of the instrument from before the write was downloaded.');
      setBusy(false);
      return;
    }

    // 2. Read back and compare.
    var mismatched = [];
    try {
      for (var j = 0; j < slots.length; j++) {
        var s = slots[j];
        banner('info', 'Checking ' + P.SLOTS[s] + '…');
        var code = P.toHex((await transport.request(C.READ_PRESET, [P.slotPointer(s)])).slice(0, 16));
        if (code !== state.presets[s].code) mismatched.push(P.SLOTS[s] + ' (instrument has ' + code + ')');
      }
    } catch (e) {
      mismatched.push('could not read back: ' + e.message);
    }
    setBusy(false);
    if (mismatched.length) {
      banner('error', 'Written, but the check found differences: ' + esc(mismatched.join('; ')) + '. Your backup from before the write was downloaded.');
    } else {
      state.source = 'device';
      state.instrument = instrumentFromRead(deviceNow);
      snapshotBaseline();
      banner('ok', 'Wrote ' + slots.map(function (s) { return P.SLOTS[s]; }).join(', ') + ' and checked them. Try them on the instrument.');
    }
    render();
  }

  async function audition() {
    var p = current();
    try {
      await transport.request(P.CMD.AUDITION, P.auditionPayload(p.id, P.fromHex(outCode(state.selected))));
      banner('ok', 'Sent ' + P.SLOTS[state.selected] + ' to the instrument to try out. It is not saved; moving the pickup selector goes back to the stored presets.');
    } catch (e) {
      banner('error', 'Could not send the preset to try: ' + esc(e.message));
    }
  }

  // ---------------- files ----------------

  function confirmDiscard() {
    var n = 0;
    for (var i = 0; i < 25; i++) if (state.presets[i] && isChanged(i)) n++;
    return n === 0 || window.confirm('You have unsaved changes to ' + n + ' preset' + (n > 1 ? 's' : '') + '. Discard them?');
  }

  function openFile(file) {
    var reader = new FileReader();
    reader.onload = function () {
      try {
        var b = P.parseBackupFile(reader.result);
        if (!P.INSTRUMENT_TYPES[b.type]) throw new Error('Unknown instrument type ' + b.type + '.');
        if (state.connected && state.source === 'device' && b.type !== state.type) {
          throw new Error('This backup is for a ' + P.INSTRUMENT_TYPES[b.type].name + ', but the connected instrument is a ' + typeInfo().name + '.');
        }
        if (!confirmDiscard()) return;
        state.type = b.type;
        state.presets = b.presets;
        if (!state.connected) state.instrument = b.instrument || {};
        state.source = 'file';
        state.sourceName = file.name;
        snapshotBaseline();
        state.selected = 0;
        banner('ok', 'Opened ' + esc(file.name) + '.' + (state.connected ? ' Use <b>Write changes</b> to put these presets on the instrument.' : ''));
      } catch (e) {
        banner('error', 'Could not open that file: ' + esc(e.message));
      }
      render();
    };
    reader.readAsText(file);
  }

  function saveFile() {
    var inst = Object.assign({}, state.instrument, { type: state.type });
    download(backupName(), P.makeBackupFile({ instrument: inst, presets: state.presets }));
    state.presets.forEach(function (p, i) { state.baseline[i].name = p.name; });
  }

  // ---------------- rendering ----------------

  function render() {
    renderDevice();
    renderButtons();
    renderSlots();
    renderEditor();
    renderSettings();
    renderLibrary();
  }

  function renderDevice() {
    var el = $('deviceInfo'), i = state.instrument;
    if (state.connected && state.source !== 'demo' && i.serial) {
      el.innerHTML = '<b>' + esc(typeInfo().name) + '</b> · serial ' + esc(i.serial) + ' · firmware ' + esc(i.firmware || '?') +
        (i.battery != null ? ' · battery ' + i.battery + '%' : '');
    } else if (state.connected) {
      el.innerHTML = '<b>Instrument connected</b>';
    } else {
      el.textContent = 'No instrument connected';
    }
    var src = { demo: 'Showing the factory presets for this model (not read from an instrument)', device: 'Presets read from the instrument', file: 'Presets from ' + state.sourceName };
    $('sourceLabel').textContent = src[state.source];
  }

  function renderButtons() {
    var b = state.busy;
    $('btnConnect').textContent = state.connected ? 'Disconnect' : 'Connect instrument';
    $('btnConnect').disabled = b;
    $('btnRead').disabled = b || !state.connected;
    $('btnWrite').disabled = b || !state.connected || state.source === 'demo';
    $('btnAudition').disabled = b || !state.connected;
    $('selType').disabled = b || state.source !== 'demo';
    $('btnOpen').disabled = b;
    var anyChanged = state.presets.some(function (_, i) { return isChanged(i); });
    $('btnRevert').disabled = b || !anyChanged;
    $('btnRevertOne').disabled = b || !isChanged(state.selected);
  }

  function renderSlots() {
    var html = '', groups = [['Bank A', 0, 5], ['Bank B', 5, 10], ['Bank Z', 10, 25]];
    groups.forEach(function (g) {
      html += '<h3>' + g[0] + '</h3>';
      for (var i = g[1]; i < g[2]; i++) {
        var p = state.presets[i];
        if (!slotUsed(i, state.type)) {
          html += '<button class="slot unused' + (i === state.selected ? ' selected' : '') + '" data-slot="' + i + '" title="This model does not use this slot">' +
            '<span class="id">' + P.SLOTS[i] + '</span><span class="desc">Not used on this model</span><span class="flags"></span></button>';
          continue;
        }
        var errs = problemsFor(i).some(function (x) { return x.level === 'error'; });
        var dp = P.pruneUnconnected(decoded(i), typeInfo().output);
        var summary = esc(P.summarizePreset(dp, state.type));
        var desc = '<code class="nt">' + esc(P.notatePreset(dp, state.type)) + '</code> ' + (p.name ? '<b>' + esc(p.name) + '</b> · ' + summary : summary);
        html += '<button class="slot' + (i === state.selected ? ' selected' : '') + '" data-slot="' + i + '">' +
          '<span class="id">' + P.SLOTS[i] + '</span><span class="desc">' + desc + '</span>' +
          '<span class="flags">' + (errs ? '<span class="flag-error" title="Wiring problem">●</span>' : '') +
          (isChanged(i) ? '<span class="flag-changed" title="Changed">●</span>' : '') + '</span></button>';
      }
    });
    $('slotList').innerHTML = html;
    $('btnRevert').disabled = state.busy || !state.presets.some(function (_, i) { return isChanged(i); });
  }

  function pointSelect(value, role, output) {
    var s = '<select data-role="' + role + '">';
    for (var n = 0; n <= output; n++) s += '<option value="' + n + '"' + (n === value ? ' selected' : '') + '>' + pointName(n, output) + '</option>';
    if (value > output) s += '<option value="' + value + '" selected>Point ' + value + ' (invalid here)</option>';
    return s + '</select>';
  }

  function renderEditor() {
    var t = typeInfo(), p = decoded(state.selected), cur = current();
    $('slotTitle').textContent = 'Preset ' + P.SLOTS[state.selected];
    if (document.activeElement !== $('presetName')) $('presetName').value = cur.name || '';

    var rows = '';
    t.coils.forEach(function (name, c) {
      var coil = p.coils[c];
      var reversed = coil.on && coil.a > coil.b;
      rows += '<div class="coilRow' + (coil.on ? '' : ' off') + '" data-coil="' + c + '">' +
        '<input type="checkbox" data-role="on" aria-label="Use ' + esc(name) + '"' + (coil.on ? ' checked' : '') + '>' +
        '<div class="name">' + esc(name) + '<small>Coil ' + (c + 1) + (reversed ? ' · reversed polarity' : '') + '</small></div>' +
        '<div class="wires">' + pointSelect(coil.a, 'a', t.output) + ' to ' + pointSelect(coil.b, 'b', t.output) + '</div>' +
        '<button class="flip" data-role="flip" title="Swap the two ends (reverses this coil\'s polarity)">⇅ Flip</button>' +
        '</div>';
    });
    $('coilRows').innerHTML = rows;

    var extras = '';
    extras += '<label><input type="checkbox" data-role="mute"' + (p.mute ? ' checked' : '') + '> Mute (kill switch preset)</label>';
    $('extras').innerHTML = extras;

    var gd = GCGrid.svg(p, state.type, {});
    var gridEl = $('wiringGrid');
    gridEl.setAttribute('viewBox', gd.viewBox);
    gridEl.innerHTML = gd.body;
    if (gridCtl) {
      if (gridSlot !== state.selected + ':' + state.type) gridCtl.cancel();
      gridSlot = state.selected + ':' + state.type;
      gridCtl.redrawn();
    }
    var gu = GCGrid.guitar(p, state.type);
    $('guitarPic').setAttribute('viewBox', gu.viewBox);
    $('guitarPic').innerHTML = gu.body;
    var heard = P.pruneUnconnected(p, t.output);   // what will actually play
    $('notation').textContent = P.notatePreset(heard, state.type);
    $('summaryLine').textContent = P.summarizePreset(heard, state.type);

    var probs = P.checkPreset(p, t.coils.length, t.coils, t.output);
    if (!slotUsed(state.selected, state.type)) probs.unshift({ level: 'warning', text: 'This model does not use slot ' + P.SLOTS[state.selected] + '.' });
    $('problems').innerHTML = probs.length
      ? probs.map(function (x) { return '<li class="' + x.level + '">' + esc(x.text) + '</li>'; }).join('')
      : '<li class="good">Wiring looks complete.</li>';
    $('presetCode').textContent = cur.code;
    $('presetId').textContent = cur.id;
    $('btnRevertOne').disabled = state.busy || !isChanged(state.selected);
  }

  function shortCoilName(name) {
    return name.replace('Bridge humbucker, coil ', 'Bridge ').replace('Neck humbucker, coil ', 'Neck ').replace('Middle single coil', 'Middle');
  }

  /** Returns {viewBox, svg} for a wiring diagram. small = library thumbnails. */
  function thumb(code, t) {
    var d = GCGrid.svg(P.decodePreset(code), state.type, { small: true });
    return '<svg class="thumb mini" viewBox="' + d.viewBox + '" aria-hidden="true">' + d.body + '</svg>';
  }

  // ---------------- library tab ----------------

  var libState = { showAll: false, open: {} };

  function presetCompatible(code, t) {
    return P.checkPreset(P.decodePreset(code), t.coils.length, t.coils, t.output).length === 0;
  }

  function renderLibrary() {
    var t = typeInfo(), type = state.type;
    var slotName = P.SLOTS[state.selected];
    $('libSlotName').textContent = slotName;
    $('libShowAll').checked = libState.showAll;

    // Banks
    var banks = LIB.banks.filter(function (b) {
      if (b.model !== type && !libState.showAll) return false;
      return !b.presets.every(function (r) { return r === 262; }); // skip placeholder "No Bank Available"
    });
    banks.sort(function (a, b) { return (a.model - b.model) || (b.z - a.z) || a.name.localeCompare(b.name); });
    var html = '';
    banks.forEach(function (b) {
      var bt = P.INSTRUMENT_TYPES[b.model];
      var forThis = b.model === type;
      var problems = b.presets.filter(function (r) { return !presetCompatible(libCode(r), t); }).length;
      var targets = [];
      if (b.presets.length === 15) { if (t.bankZ) targets.push('Z'); }
      else { targets.push('A', 'B'); }
      html += '<div class="libBank' + (libState.open[b.r] ? ' open' : '') + '" data-bank="' + b.r + '">' +
        '<div class="libBankHead"><button class="libToggle" data-act="toggle">' + (libState.open[b.r] ? '▾' : '▸') + '</button>' +
        '<div class="libBankTitle"><b>' + esc(b.name) + '</b><small>' + b.presets.length + ' presets' +
        (forThis ? '' : ' · made for ' + esc(bt ? bt.name : 'model ' + b.model)) +
        (problems ? ' · <span class="flag-error">' + problems + ' won\'t work on your model</span>' : '') + '</small></div>' +
        '<div class="libThumbs">' + b.presets.slice(0, 5).map(function (r) { return thumb(libCode(r), t); }).join('') + (b.presets.length > 5 ? '<span class="more">+' + (b.presets.length - 5) + '</span>' : '') + '</div>' +
        '<div class="libLoad">' + targets.map(function (letter) {
          return '<button data-act="load" data-target="' + letter + '">Load into bank ' + letter + '</button>';
        }).join('') + '</div></div>';
      if (libState.open[b.r]) {
        html += '<div class="libPresets">' + b.presets.map(function (r, i) { return libPresetCard(r, t, (i + 1) + '. '); }).join('') + '</div>';
      }
      html += '</div>';
    });
    $('libBanks').innerHTML = html || '<p class="hint">No banks for this model.</p>';

    // All wirings that work on this model, de-duplicated by code
    var seen = {}, cards = [];
    Object.keys(LIB.presets).forEach(function (r) {
      var code = libCode(r);
      if (seen[code] || code === MUTE_CODE) return;
      if (!presetCompatible(code, t)) return;
      seen[code] = 1;
      cards.push(libPresetCard(+r, t, ''));
    });
    $('libAllCount').textContent = cards.length;
    $('libAll').innerHTML = cards.join('');
  }

  function libPresetCard(r, t, prefix) {
    var code = libCode(r), p = P.decodePreset(code), n = LIB.names[r];
    var ok = presetCompatible(code, t);
    var label = '<code class="nt">' + esc(P.notatePreset(p, state.type)) + '</code> ' + esc((n && n[0]) ? n[0] : P.summarizePreset(p, state.type));
    var note = n && n[1] ? '<small>' + esc(n[1]) + '</small>' : '';
    return '<button class="libPreset' + (ok ? '' : ' bad') + '" data-preset="' + r + '" title="Put this preset in slot ' + P.SLOTS[state.selected] + (ok ? '' : ' (has wiring problems on this model)') + '">' +
      thumb(code, t) + '<span>' + esc(prefix) + label + note + '<small class="rid">#' + r + '</small></span></button>';
  }

  function loadBankInto(bankR, letter) {
    var b = libBank(bankR), slots = bankSlots(letter, state.type);
    var changed = slots.filter(isChanged);
    if (changed.length && !window.confirm('Replace bank ' + letter + '? ' + changed.length + ' preset' + (changed.length > 1 ? 's in it have' : ' in it has') + ' unsaved changes.')) return;
    slots.forEach(function (slot, j) {
      var r = b.presets[j];
      if (r === undefined) return;
      var pr = libPreset(r, b.name + ' ' + (j + 1));
      state.presets[slot] = pr;
    });
    state.selected = slots[0];
    banner('ok', 'Loaded “' + esc(b.name) + '” into bank ' + letter + '. Nothing is on the instrument until you click <b>Write changes</b>.');
    render();
  }

  function loadPresetInto(r) {
    var i = state.selected;
    state.presets[i] = libPreset(r, state.presets[i].name);
    banner('ok', 'Put library preset #' + r + ' in slot ' + P.SLOTS[i] + '.');
    render();
  }

  function renderSettings() {
    var i = state.instrument;
    var rows = [
      ['Type', typeInfo().name],
      ['Serial', i.serial || '—'],
      ['Hardware revision', i.hardware || '—'],
      ['Firmware', i.firmware || '—'],
      ['EEPROM revision', i.eeprom || '—'],
      ['Battery', i.battery != null ? i.battery + '%' : '—']
    ];
    $('instTable').innerHTML = rows.map(function (r) { return '<tr><td>' + r[0] + '</td><td>' + esc(r[1]) + '</td></tr>'; }).join('');
    var bt = $('behaviorTable');
    if (i.behaviorHex) {
      var b = P.parseBehavior(P.fromHex(i.behaviorHex));
      bt.innerHTML = b.rows.map(function (r) { return '<tr><td>' + r.label + '</td><td>' + esc(r.text) + '</td></tr>'; }).join('') +
        '<tr><td>Raw</td><td><code>' + b.hex + '</code></td></tr>';
    } else {
      bt.innerHTML = '<tr><td colspan="2">Read the instrument to see its settings.</td></tr>';
    }
  }

  // ---------------- events ----------------

  function init() {
    var sel = $('selType');
    Object.keys(P.INSTRUMENT_TYPES).forEach(function (k) {
      sel.insertAdjacentHTML('beforeend', '<option value="' + k + '">' + P.INSTRUMENT_TYPES[k].name + '</option>');
    });
    sel.value = '5';
    sel.addEventListener('change', function () {
      if (!confirmDiscard()) { sel.value = String(state.type); return; }
      loadDemo(parseInt(sel.value, 10)); render();
    });

    $('btnConnect').addEventListener('click', function () {
      if (state.connected) {
        transport.disconnect().then(function () { state.connected = false; banner(null); render(); });
      } else connect();
    });
    $('btnRead').addEventListener('click', readAll);
    $('btnWrite').addEventListener('click', startWrite);
    $('btnAudition').addEventListener('click', audition);
    $('btnOpen').addEventListener('click', function () { $('fileInput').click(); });
    $('fileInput').addEventListener('change', function (e) { if (e.target.files[0]) openFile(e.target.files[0]); e.target.value = ''; });
    $('btnSave').addEventListener('click', saveFile);
    $('btnRevert').addEventListener('click', function () {
      if (!window.confirm('Undo all changes since the presets were loaded?')) return;
      state.presets = state.baseline.map(function (b) { return { id: b.id, code: b.code, name: b.name }; });
      render();
    });
    $('btnRevertOne').addEventListener('click', function () {
      var b = state.baseline[state.selected];
      state.presets[state.selected] = { id: b.id, code: b.code, name: b.name };
      render();
    });
    $('btnClear').addEventListener('click', function () {
      updatePreset(function (p) { p.coils.forEach(function (c) { c.on = false; }); p.piezo = false; p.mute = false; });
      renderButtons();
    });
    $('presetName').addEventListener('input', function (e) { current().name = e.target.value; renderSlots(); });

    $('slotList').addEventListener('click', function (e) {
      var btn = e.target.closest('.slot');
      if (!btn) return;
      state.selected = parseInt(btn.dataset.slot, 10);
      renderSlots(); renderEditor(); renderButtons();
      $('libSlotName').textContent = P.SLOTS[state.selected];
    });

    $('coilRows').addEventListener('change', function (e) {
      var row = e.target.closest('.coilRow'); if (!row) return;
      var c = parseInt(row.dataset.coil, 10), role = e.target.dataset.role;
      updatePreset(function (p) {
        var coil = p.coils[c];
        if (role === 'on') {
          coil.on = e.target.checked;
          if (coil.on && (coil.a === coil.b || coil.raw)) { coil.a = P.NODE_GROUND; coil.b = typeInfo().output; coil.raw = null; }
          if (coil.on) p.mute = false;
        } else if (role === 'a') coil.a = parseInt(e.target.value, 10);
        else if (role === 'b') coil.b = parseInt(e.target.value, 10);
      });
      renderButtons();
    });
    $('coilRows').addEventListener('click', function (e) {
      if (e.target.dataset.role !== 'flip') return;
      var c = parseInt(e.target.closest('.coilRow').dataset.coil, 10);
      updatePreset(function (p) { var k = p.coils[c]; var t = k.a; k.a = k.b; k.b = t; });
      renderButtons();
    });
    gridCtl = GCGrid.attach($('wiringGrid'), {
      getType: function () { return state.type; },
      hasCoil: function (k) { return decoded(state.selected).coils[k].on; },
      removeCoil: function (k) {
        var key = state.selected + ':' + k;
        updatePreset(function (p) {
          var c = p.coils[k];
          lastSpan[key] = [c.a, c.b];
          c.on = false; c.raw = null;
        });
        renderButtons();
      },
      setCoil: function (k, from, to) {
        var key = state.selected + ':' + k;
        updatePreset(function (p) {
          var c = p.coils[k];
          var prev = c.on ? [c.a, c.b] : lastSpan[key];
          var wasRev = !!prev && prev[0] > prev[1];
          var lo = Math.min(from, to), hi = Math.max(from, to);
          c.on = true; c.raw = null; p.mute = false;
          c.a = wasRev ? hi : lo; c.b = wasRev ? lo : hi;   // keep the coil's phase
        });
        renderButtons();
      },
      toggleCoil: toggleCoil,
      flip: function (k) {
        if (!decoded(state.selected).coils[k].on) return;
        updatePreset(function (p) { var c = p.coils[k], x = c.a; c.a = c.b; c.b = x; });
        renderButtons();
      },
      togglePiezo: function () {
        if (!typeInfo().piezo) return;
        updatePreset(function (p) { p.piezo = !p.piezo; if (p.piezo) p.mute = false; });
        renderButtons();
      }
    });
    $('guitarPic').addEventListener('click', function (e) {
      var el = e.target.closest('[data-act]');
      if (!el) return;
      if (el.dataset.act === 'toggle') toggleCoil(+el.dataset.coil);
      if (el.dataset.act === 'piezo' && typeInfo().piezo) updatePreset(function (p) { p.piezo = !p.piezo; if (p.piezo) p.mute = false; });
      renderButtons();
    });

    $('extras').addEventListener('change', function (e) {
      var role = e.target.dataset.role;
      updatePreset(function (p) { p[role] = e.target.checked; });
      renderButtons();
    });

    document.querySelectorAll('.tab').forEach(function (tab) {
      tab.addEventListener('click', function () {
        document.querySelectorAll('.tab').forEach(function (t) { t.classList.toggle('active', t === tab); });
        $('tabPreset').hidden = tab.dataset.tab !== 'preset';
        $('tabLibrary').hidden = tab.dataset.tab !== 'library';
        $('tabSettings').hidden = tab.dataset.tab !== 'settings';
      });
    });

    $('libShowAll').addEventListener('change', function (e) { libState.showAll = e.target.checked; renderLibrary(); });
    $('btnFactory').addEventListener('click', function () {
      if (!confirmDiscard()) return;
      var keepSource = state.source, inst = state.instrument;
      state.presets = factoryPresets(state.type);
      if (keepSource === 'device') { state.instrument = inst; } // still compare against the instrument when writing
      banner('ok', 'Loaded the factory presets for the ' + esc(typeInfo().name) + '.' + (state.connected ? ' Click <b>Write changes</b> to put them on the instrument.' : ''));
      render();
    });
    $('libWrap').addEventListener('click', function (e) {
      var presetBtn = e.target.closest('.libPreset');
      if (presetBtn) { loadPresetInto(parseInt(presetBtn.dataset.preset, 10)); return; }
      var act = e.target.dataset.act;
      if (!act) return;
      var bankR = parseInt(e.target.closest('.libBank').dataset.bank, 10);
      if (act === 'toggle') { libState.open[bankR] = !libState.open[bankR]; renderLibrary(); }
      if (act === 'load') loadBankInto(bankR, e.target.dataset.target);
    });

    $('btnCopyLog').addEventListener('click', function () { navigator.clipboard.writeText($('log').textContent); });
    $('btnClearLog').addEventListener('click', function () { $('log').textContent = ''; });

    window.addEventListener('beforeunload', function (e) {
      if (state.presets.some(function (_, i) { return isChanged(i); })) { e.preventDefault(); e.returnValue = ''; }
    });

    var sup = window.GCTransport.supported();
    if (!sup.usb && !sup.hid) {
      banner('error', 'This browser cannot talk to USB devices, so you can only edit backup files here. To connect your instrument, open this page in <b>Google Chrome</b> or <b>Microsoft Edge</b>.');
    }
    log('note', 'Ready. WebUSB ' + (sup.usb ? 'available' : 'not available') + ', WebHID ' + (sup.hid ? 'available' : 'not available') + '.');

    loadDemo(5);
    render();
  }

  init();
})();
