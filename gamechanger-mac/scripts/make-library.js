// Writes library/library.json (read by the Mac app) from the web editor's
// library copy, gamechanger-editor/js/library-data.js. Neither file is in the
// repository: the library is Ernie Ball's data. See the README.
const path = require('path'), fs = require('fs');
const L = require(path.resolve(__dirname, '../../gamechanger-editor/js/library-data.js'));
const json = JSON.stringify({ presets: L.presets, names: L.names, banks: L.banks, schemes: L.schemes });
const out = path.resolve(__dirname, '../library/library.json');
fs.mkdirSync(path.dirname(out), { recursive: true });
fs.writeFileSync(out, json);
console.log('wrote', out, json.length, 'bytes');
