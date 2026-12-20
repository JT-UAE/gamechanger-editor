// Run with: node --test tests/protocol.test.js
const test = require('node:test');
const assert = require('node:assert');
const P = require('../js/protocol.js');

// Preset codes taken from the sample instrument files in edwillys/gamechanger
// (HH, HH+piezo, HSH, HSH+piezo and bass).
const SAMPLES = [
  '010000000061ffffffffffffffffffff', '02000000ffff0263ffffffffffffffff',
  '0300000000111263ffffffffffffffff', '0300000000610263ffffffffffffffff',
  '04000000ffffffff0465ffffffffffff', '06000000ffff02131465ffffffffffff',
  '06000000ffff02630465ffffffffffff', '08000000ffffffffffff0869ffffffff',
  '090000000011ffffffff1869ffffffff', '090000000061ffffffff0869ffffffff',
  '0c000000ffffffff04151869ffffffff', '0c000000ffffffff04650869ffffffff',
  '0f0000000011126304252869ffffffff', '0f0000000061026304650869ffffffff',
  '0a000000ffff0263ffff0869ffffffff', '10000000ffffffffffffffff0a6bffff',
  '110000000061ffffffffffff0a6bffff', '14000000ffffffff0465ffff0a6bffff',
  '18000000ffffffffffff08494a6bffff', '18000000ffffffffffff08690a6bffff',
  '1b00000000111263ffff08494a6bffff', '1b00000000212263ffff68290a2bffff',
  '40000000ffffffffffffffffffffffff', '80000000ffffffffffffffffffffffff'
];

test('every sample preset decodes and re-encodes to the same bytes', () => {
  for (const hex of SAMPLES) {
    assert.strictEqual(P.toHex(P.encodePreset(P.decodePreset(hex))), hex, hex);
  }
});

test('decoded coils match the README examples', () => {
  const p = P.decodePreset('1b00000000212263ffff68290a2bffff');
  assert.deepStrictEqual(p.coils.map(c => [c.on, c.a, c.b]), [
    [true, 0, 2], [true, 2, 6], [false, 0, 6], [true, 6, 2], [true, 0, 2], [false, 0, 6]
  ]);
  assert.strictEqual(P.decodePreset('40000000ffffffffffffffffffffffff').piezo, true);
  assert.strictEqual(P.decodePreset('80000000ffffffffffffffffffffffff').mute, true);
});

test('all sample presets pass the circuit check', () => {
  for (const hex of SAMPLES) {
    const problems = P.checkPreset(P.decodePreset(hex), 5).filter(x => x.level === 'error');
    assert.deepStrictEqual(problems, [], hex);
  }
});

test('circuit check catches broken wiring', () => {
  const p = P.emptyPreset();
  p.coils[0] = { on: true, a: 0, b: 2 };           // ends at point 2, nothing continues to output
  assert.ok(P.checkPreset(p, 5).some(x => /left off/.test(x.text)));
  p.coils[1] = { on: true, a: 2, b: 6 };           // now completes the series path
  assert.deepStrictEqual(P.checkPreset(p, 5), []);
  p.coils[2] = { on: true, a: 3, b: 3 };           // shorted coil
  assert.ok(P.checkPreset(p, 5).some(x => /shorted/.test(x.text)));
  // Coil from ground straight to ground through output must not count as connected
  const q = P.emptyPreset();
  q.coils[0] = { on: true, a: 0, b: 6 };
  q.coils[1] = { on: true, a: 6, b: 3 };           // dangles off the output
  assert.ok(P.checkPreset(q, 5).some(x => /left off/.test(x.text)));
});

test('request payloads are laid out as documented', () => {
  const bytes = P.fromHex('0300000000111263ffffffffffffffff');
  const req = P.buildRequest(P.CMD.WRITE_PRESET, P.writePresetPayload(0, bytes));
  assert.strictEqual(req.length, 64);
  assert.strictEqual(req[0], 0x10);
  assert.strictEqual(req[1], 1);                      // slot A1 -> pointer 1
  assert.strictEqual(P.toHex(req.slice(2, 18)), '0300000000111263ffffffffffffffff');
  assert.deepStrictEqual(P.writePresetIdPayload(24, 0x0140), [25, 0x40, 0x01]);
});

test('device info parses the sample config strings', () => {
  const c = P.parseConfig(P.fromHex('01045447433132333435312e303005'));
  assert.deepStrictEqual([c.type, c.serial, c.hardware, c.lever], [4, 'TGC12345', '1.00', 5]);
  const m = P.parseMemory(P.fromHex('00312e3030312e3030'));
  assert.strictEqual(m.firmware, '1.00');
});

test('reads backups in the edwillys/gamechanger format', () => {
  const file = {
    config: '01045447433132333435312e303005',
    p_id: [
      { bank_index: '0', preset_index: '0', preset_id: '13', preset_code: '0300000000111263ffffffffffffffff' },
      { bank_index: '2', preset_index: '14', preset_id: '9', preset_code: '80000000ffffffffffffffffffffffff' }
    ]
  };
  const b = P.parseBackupFile(file);
  assert.strictEqual(b.type, 4);
  assert.strictEqual(b.presets.length, 25);
  assert.strictEqual(b.presets[0].id, 13);
  assert.strictEqual(b.presets[24].code, '80000000ffffffffffffffffffffffff');
  const own = P.parseBackupFile(P.makeBackupFile({ instrument: { type: 4 }, presets: b.presets }));
  assert.deepStrictEqual(own.presets, b.presets);
});

// The preset library isn't in the repository (see README): its tests are
// skipped without js/library-data.js.
let L = null;
try { L = require('../js/library-data.js'); } catch (e) { /* not present */ }
const ltest = L ? test : (name, fn) => test(name, { skip: 'no js/library-data.js' }, fn);

ltest('all 328 official library presets decode and re-encode exactly', () => {
  const codes = Object.values(L.presets);
  assert.strictEqual(codes.length, 328);
  for (const hex of codes) assert.strictEqual(P.toHex(P.encodePreset(P.decodePreset(hex))), hex, hex);
});

ltest('official banks pass the wiring check for their model, except 3 known library mistakes', () => {
  // These banks are filed under HH guitars but contain HSH presets that use coil 5.
  const KNOWN_BAD = ['Blues Saraceno Bank 1/175', 'Blues Saraceno Bank 1/322', 'Classic Rock Guitar/199'];
  const bad = [];
  for (const bank of L.banks) {
    const t = P.INSTRUMENT_TYPES[bank.model];
    assert.ok(t, 'unknown model ' + bank.model);
    for (const r of bank.presets) {
      if (P.checkPreset(P.decodePreset(L.presets[r]), t.coils.length, t.coils, t.output).length) bad.push(bank.name + '/' + r);
    }
  }
  assert.deepStrictEqual(bad, KNOWN_BAD);
});

ltest('Majesty presets use point 5 as output', () => {
  const t = P.INSTRUMENT_TYPES[6];
  const p = P.decodePreset(L.presets[339]);
  assert.deepStrictEqual(P.checkPreset(p, 4, t.coils, 5), []);
  // The same wiring is incomplete on an instrument whose output is point 6
  assert.ok(P.checkPreset(p, 4, t.coils, 6).some(x => /left off/.test(x.text)));
});

ltest('sixth coil is decoded and flagged on instruments without it', () => {
  const p = P.decodePreset(L.presets[11]);
  assert.deepStrictEqual([p.coils[5].on, p.coils[5].a, p.coils[5].b], [true, 0, 6]);
  assert.ok(P.checkPreset(p, 5).some(x => /coil 6/.test(x.text)));
});

ltest('wirings get plain-language names', () => {
  const name = r => P.summarizePreset(P.decodePreset(L.presets[r]), 5);
  assert.strictEqual(name(13), 'Bridge HB');
  assert.strictEqual(name(17), 'Bridge HB (parallel)');
  assert.strictEqual(name(5), 'Middle');
  assert.strictEqual(name(287), 'Bridge HB + Neck HB');
  assert.strictEqual(name(6), 'Middle ↺');
  assert.strictEqual(name(261), 'Piezo');
  assert.strictEqual(name(262), 'Mute');
  assert.strictEqual(P.summarizePreset(P.decodePreset(L.presets[258]), 2), 'Bridge HB + Neck HB');
  assert.strictEqual(P.summarizePreset(P.decodePreset(L.presets[339]), 6), 'Bridge 2 + Neck 1');
});

ltest('short notation matches the official app names', () => {
  const n = (r, type = 5) => P.notatePreset(P.decodePreset(L.presets[r]), type);
  // Official Guitar HSHP bank A/B/Z names as shown in the web app
  assert.strictEqual(n(13), '1s2');
  assert.strictEqual(n(41), '1p5');
  assert.strictEqual(n(287), '(1s2)p(4s5)');
  assert.strictEqual(n(73), '2p4');
  assert.strictEqual(n(157), '4s5');
  assert.strictEqual(n(65), '2p3');
  assert.strictEqual(n(121), '3p5');
  assert.strictEqual(n(17), '1p2');
  assert.strictEqual(n(5), '3');
  assert.strictEqual(n(161), '4p5');
  assert.strictEqual(n(262), 'MUTE');
  assert.strictEqual(n(261), 'Piezo');
});

test('two coils looped onto each other, away from ground, are flagged', () => {
  const p = P.emptyPreset();
  const set = (k, a, b) => Object.assign(p.coils[k], { on: true, a, b, raw: null });
  set(0, 1, 6); set(1, 1, 6);          // loop between point 1 and Output
  set(3, 0, 4); set(4, 4, 6);          // a valid neck humbucker
  const warns = P.checkPreset(p, 5, P.INSTRUMENT_TYPES[5].coils, 6).filter(x => x.level === 'warning');
  assert.strictEqual(warns.length, 2);
  assert.deepStrictEqual(P.liveCoils(p, 6), [false, false, false, true, true, false]);
  const q = P.pruneUnconnected(p, 6);
  assert.deepStrictEqual(q.coils.map(c => c.on), [false, false, false, true, true, false]);
});

test('official rule: chains must run left to right', () => {
  const p = P.emptyPreset();
  const set = (k, a, b) => Object.assign(p.coils[k], { on: true, a, b, raw: null });
  set(3, 0, 2); set(4, 0, 2);           // Neck 1 and Neck 2 stop at point 2
  set(0, 0, 1); set(1, 1, 6);           // bridge humbucker in series
  assert.deepStrictEqual(P.liveCoils(p, 6), [true, true, false, false, false, false]);
  set(2, 2, 6);                         // middle coil from 2 to Output completes the neck pair
  assert.deepStrictEqual(P.liveCoils(p, 6), [true, true, true, true, true, false]);
});
