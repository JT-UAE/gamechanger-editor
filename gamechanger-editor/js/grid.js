/*
 * The wiring grid: one row per coil, one column per connection point
 * (Ground on the left, Output on the right). A coil is a bar across its row
 * between the two points it connects. Modelled on the official web app's
 * grid, drawn from scratch.
 *
 * GCGrid.svg(preset, type, opts)   -> {viewBox, body} for thumbnails or the editor
 * GCGrid.attach(svgEl, callbacks)  -> makes an editor grid interactive
 * GCGrid.guitar(preset, type)      -> {viewBox, body} pickup picture
 */
(function (root) {
  'use strict';
  var P = root.GCProtocol;
  var SVGNS = 'http://www.w3.org/2000/svg';

  var SHORT = {
    4: ['Bridge 1', 'Bridge 2', 'Neck 1', 'Neck 2'],
    5: ['Bridge 1', 'Bridge 2', 'Middle', 'Neck 1', 'Neck 2']
  };

  function geometry(type, small) {
    var t = P.INSTRUMENT_TYPES[type];
    var cols = t.output + 1;
    var rows = t.coils.length + (t.piezo ? 1 : 0);
    var g = small
      ? { colW: 11, rowH: 8, left: 6, top: 5, right: 6, bottom: 5 }
      : { colW: 50, rowH: 38, left: 118, top: 44, right: 64, bottom: 14 };
    g.cols = cols;
    g.rows = rows;
    g.coilRows = t.coils.length;
    g.piezo = t.piezo;
    g.W = g.left + (cols - 1) * g.colW + g.right;
    g.H = g.top + (rows - 1) * g.rowH + g.bottom + (small ? 0 : 6);
    g.x = function (col) { return g.left + col * g.colW; };
    // Highest coil at the top, coil 1 at the bottom, piezo below that.
    g.y = function (coilIdx) { return g.top + (g.coilRows - 1 - coilIdx) * g.rowH; };
    g.yPiezo = g.top + g.coilRows * g.rowH;
    return g;
  }

  function svg(p, type, opts) {
    opts = opts || {};
    var small = !!opts.small;
    var t = P.INSTRUMENT_TYPES[type];
    var g = geometry(type, small);
    var names = SHORT[t.coils.length] || t.coils;
    var s = '';
    var bottomY = (g.piezo ? g.yPiezo : g.y(0)) + (small ? 3 : 14);
    var live = P.liveCoils(p, t.output);

    // Column wires
    for (var c = 0; c < g.cols; c++) {
      var end = c === 0 || c === g.cols - 1;
      s += '<line class="gw' + (end ? ' end' : '') + '" x1="' + g.x(c) + '" x2="' + g.x(c) + '" y1="' + (g.top - (small ? 3 : 18)) + '" y2="' + bottomY + '"/>';
    }

    if (!small) {
      // Column headers: ground symbol, point numbers, output
      for (c = 0; c < g.cols; c++) {
        var hx = g.x(c), hy = g.top - 28;
        if (c === 0) {
          s += '<g class="gnd" transform="translate(' + hx + ',' + (hy - 2) + ')"><circle r="10"/>' +
            '<line x1="0" y1="-6" x2="0" y2="0"/><line x1="-6" y1="0" x2="6" y2="0"/><line x1="-4" y1="3" x2="4" y2="3"/><line x1="-2" y1="6" x2="2" y2="6"/></g>';
        } else if (c === g.cols - 1) {
          s += '<text class="ghead out" x="' + hx + '" y="' + (hy + 2) + '">OUT</text>';
        } else {
          s += '<text class="ghead" x="' + hx + '" y="' + (hy + 2) + '">' + c + '</text>';
        }
      }
    }

    // Coil rows
    for (var k = 0; k < g.coilRows; k++) {
      var coil = p.coils[k], y = g.y(k);
      var on = coil.on && coil.a !== coil.b && coil.a < g.cols && coil.b < g.cols;
      var rev = on && coil.a > coil.b;
      var dead = on && !live[k];   // wired, but not through from Ground to Output
      if (!small) {
        // Row label chip (click toggles the coil)
        s += '<g class="chip' + (on && !dead ? ' on' : '') + '" data-act="toggle" data-coil="' + k + '" role="button" tabindex="0" aria-pressed="' + on + '" aria-label="Coil ' + (k + 1) + ' ' + names[k] + '">' +
          '<path d="M8 ' + (y - 13) + ' h76 l12 13 l-12 13 h-76 a5 5 0 0 1 -5 -5 v-16 a5 5 0 0 1 5 -5z"/>' +
          '<text class="num" x="20" y="' + (y + 5) + '">' + (k + 1) + '</text>' +
          '<text class="nm" x="34" y="' + (y + 4) + '">' + names[k] + '</text></g>';
      }
      if (on) {
        var x1 = g.x(Math.min(coil.a, coil.b)), x2 = g.x(Math.max(coil.a, coil.b));
        s += '<line class="bar' + (rev ? ' rev' : '') + (dead ? ' dead' : '') + '" x1="' + x1 + '" x2="' + x2 + '" y1="' + y + '" y2="' + y + '"/>';
        if (!small && rev) {
          // Arrow showing the reversed direction
          var mx = (x1 + x2) / 2;
          s += '<path class="revArrow" d="M' + (mx + 5) + ' ' + (y - 4) + ' l-8 4 l8 4"/>';
        }
      }
      if (!small) {
        for (c = 0; c < g.cols; c++) {
          var isEnd = on && (c === coil.a || c === coil.b);
          s += '<circle class="node' + (isEnd ? ' end' + (rev ? ' rev' : '') + (dead ? ' dead' : '') : '') + '" data-coil="' + k + '" data-col="' + c + '" cx="' + g.x(c) + '" cy="' + y + '" r="' + (isEnd ? 8 : 7) + '"/>';
        }
        // Phase button
        var px = g.x(g.cols - 1) + 34;
        s += '<g class="phase' + (on ? '' : ' off') + (rev ? ' rev' : '') + '" data-act="phase" data-coil="' + k + '" role="button" tabindex="0" aria-label="Flip phase of coil ' + (k + 1) + '">' +
          '<title>' + (rev ? 'Phase reversed: click to put it back in phase' : 'In phase: click to reverse this coil') + '</title>' +
          '<rect x="' + (px - 16) + '" y="' + (y - 11) + '" width="32" height="22" rx="6"/>' +
          '<text x="' + px + '" y="' + (y + 4) + '">' + (rev ? '↺' : '⇄') + '</text></g>';
      } else if (on) {
        if (!dead) s += '<circle class="dot' + (rev ? ' rev' : '') + '" cx="' + g.x(coil.a) + '" cy="' + y + '" r="1.8"/><circle class="dot' + (rev ? ' rev' : '') + '" cx="' + g.x(coil.b) + '" cy="' + y + '" r="1.8"/>';
      }
    }

    // Piezo row: on/off across the whole grid
    if (g.piezo) {
      var py = g.yPiezo, pOn = !!p.piezo;
      if (!small) {
        s += '<g class="chip' + (pOn ? ' on' : '') + '" data-act="piezo" role="button" tabindex="0" aria-pressed="' + pOn + '" aria-label="Piezo">' +
          '<path d="M8 ' + (py - 13) + ' h76 l12 13 l-12 13 h-76 a5 5 0 0 1 -5 -5 v-16 a5 5 0 0 1 5 -5z"/>' +
          '<text class="num" x="20" y="' + (py + 5) + '">P</text><text class="nm" x="34" y="' + (py + 4) + '">Piezo</text></g>';
        s += '<g class="piezoRow" data-act="piezo"><rect x="' + (g.x(0) - 10) + '" y="' + (py - 10) + '" width="' + (g.x(g.cols - 1) - g.x(0) + 20) + '" height="20" fill="transparent"/>' +
          '<line class="bar piezo' + (pOn ? '' : ' offbar') + '" x1="' + g.x(0) + '" x2="' + g.x(g.cols - 1) + '" y1="' + py + '" y2="' + py + '"/>' +
          '<circle class="node' + (pOn ? ' end' : '') + '" cx="' + g.x(0) + '" cy="' + py + '" r="7"/><circle class="node' + (pOn ? ' end' : '') + '" cx="' + g.x(g.cols - 1) + '" cy="' + py + '" r="7"/></g>';
      } else if (pOn) {
        s += '<line class="bar piezo" x1="' + g.x(0) + '" x2="' + g.x(g.cols - 1) + '" y1="' + py + '" y2="' + py + '"/>';
      }
    }

    if (p.mute) {
      s += '<text class="muteMark" x="' + (g.W / 2) + '" y="' + (g.H / 2 + (small ? 3 : 8)) + '">MUTE</text>';
    }
    if (!small) s += '<line class="preview" x1="0" y1="0" x2="0" y2="0" visibility="hidden"/>';
    return { viewBox: '0 0 ' + g.W + ' ' + g.H, body: s };
  }

  /**
   * Interaction on an editor grid:
   *  - drag from one dot to another in a coil's row to connect that coil
   *  - or click one dot, then another in the same row
   *  - click a row label to switch a coil on/off, ⇄ to flip its phase
   * cb.getType(), cb.setCoil(k, from, to), cb.toggleCoil(k), cb.flip(k), cb.togglePiezo()
   */
  function attach(svgEl, cb) {
    var drag = null;   // {coil, col}
    var pending = null; // first click of a click-click connection

    function colAt(evt) {
      var pt = svgEl.createSVGPoint();
      pt.x = evt.clientX; pt.y = evt.clientY;
      var loc = pt.matrixTransform(svgEl.getScreenCTM().inverse());
      var g = geometry(cb.getType(), false);
      var col = Math.round((loc.x - g.left) / g.colW);
      return col < 0 ? 0 : col >= g.cols ? g.cols - 1 : col;
    }

    function preview(coil, c1, c2) {
      var line = svgEl.querySelector('.preview');
      if (!line) return;
      if (coil === null) { line.setAttribute('visibility', 'hidden'); return; }
      var g = geometry(cb.getType(), false);
      line.setAttribute('x1', g.x(c1)); line.setAttribute('x2', g.x(c2));
      line.setAttribute('y1', g.y(coil)); line.setAttribute('y2', g.y(coil));
      line.setAttribute('visibility', 'visible');
    }

    function markPending() {
      svgEl.querySelectorAll('.node.pending').forEach(function (n) { n.classList.remove('pending'); });
      if (!pending) return;
      var n = svgEl.querySelector('.node[data-coil="' + pending.coil + '"][data-col="' + pending.col + '"]');
      if (n) n.classList.add('pending');
    }

    svgEl.addEventListener('pointerdown', function (e) {
      var node = e.target.closest('.node[data-coil]');
      if (!node) return;
      e.preventDefault();
      var k = +node.dataset.coil;
      drag = { coil: k, col: +node.dataset.col, moved: false, had: cb.hasCoil(k) };
      svgEl.setPointerCapture(e.pointerId);
    });
    svgEl.addEventListener('pointermove', function (e) {
      if (!drag) return;
      var c = colAt(e);
      if (c !== drag.col) drag.moved = true;
      preview(drag.coil, drag.col, c);
    });
    svgEl.addEventListener('pointerup', function (e) {
      if (!drag) return;
      var d = drag; drag = null;
      preview(null);
      var c = colAt(e);
      if (d.moved && c !== d.col) {
        pending = null;
        cb.setCoil(d.coil, d.col, c);
        return;
      }
      // A click on a row that already has a coil removes it, as on the
      // official app. Otherwise it is one half of a click-click connection.
      if (d.had) {
        pending = null;
        cb.removeCoil(d.coil);
        return;
      }
      if (pending && pending.coil === d.coil && pending.col !== d.col) {
        var from = pending.col;
        pending = null;
        cb.setCoil(d.coil, from, d.col);
      } else {
        pending = { coil: d.coil, col: d.col };
        markPending();
      }
    });
    svgEl.addEventListener('pointercancel', function () { drag = null; preview(null); });

    function activate(target) {
      var el = target.closest('[data-act]');
      if (!el) return;
      pending = null;
      var act = el.dataset.act;
      if (act === 'toggle') cb.toggleCoil(+el.dataset.coil);
      else if (act === 'phase') cb.flip(+el.dataset.coil);
      else if (act === 'piezo') cb.togglePiezo();
    }
    svgEl.addEventListener('click', function (e) {
      if (e.target.closest('.node[data-coil]')) return;
      activate(e.target);
    });
    svgEl.addEventListener('keydown', function (e) {
      if (e.key === 'Escape') { pending = null; markPending(); return; }
      if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); activate(e.target); }
    });

    return { redrawn: markPending, cancel: function () { pending = null; } };
  }

  /** Pickup picture: neck at the top, bridge at the bottom, active coils lit. */
  function guitar(p, type) {
    var t = P.INSTRUMENT_TYPES[type];
    var n = t.coils.length;
    var bass = type === 1;
    var poles = bass ? 4 : 6;
    var W = 220, coilW = 150, coilH = 26, x0 = 46;
    // Layout from the top: [coil index, gap after]
    var live = P.liveCoils(p, t.output);
    var layout = n === 5 ? [[4, 2], [3, 34], [2, 34], [1, 2], [0, 12]] : [[3, 2], [2, 64], [1, 2], [0, 12]];
    var s = '', y = 14;
    layout.forEach(function (item) {
      var k = item[0], coil = p.coils[k];
      var on = coil.on && !p.mute && live[k];
      var rev = on && coil.a > coil.b;
      s += '<g class="pu' + (on ? ' on' : '') + (rev ? ' rev' : '') + '" data-act="toggle" data-coil="' + k + '" role="button" tabindex="0" aria-pressed="' + on + '" aria-label="' + t.coils[k] + '">' +
        '<title>' + t.coils[k] + (on ? (rev ? ' (on, phase reversed)' : ' (on)') : ' (off)') + '</title>' +
        '<text class="puNum" x="' + (x0 - 14) + '" y="' + (y + coilH / 2 + 4) + '">' + (k + 1) + '</text>' +
        '<rect x="' + x0 + '" y="' + y + '" width="' + coilW + '" height="' + coilH + '" rx="' + coilH / 2 + '"/>';
      for (var i = 0; i < poles; i++) {
        var cx = x0 + 22 + i * ((coilW - 44) / (poles - 1));
        s += '<circle class="pole" cx="' + cx + '" cy="' + (y + coilH / 2) + '" r="4.5"/>';
      }
      s += '</g>';
      y += coilH + item[1];
    });
    if (t.piezo) {
      s += '<g class="pu piezoPu' + (p.piezo ? ' on' : '') + '" data-act="piezo" role="button" tabindex="0" aria-pressed="' + !!p.piezo + '" aria-label="Piezo">' +
        '<rect x="' + x0 + '" y="' + y + '" width="' + coilW + '" height="16" rx="8"/>' +
        '<text class="piezoTxt" x="' + (x0 + coilW / 2) + '" y="' + (y + 12) + '">PIEZO</text></g>';
      y += 16;
    }
    return { viewBox: '0 0 ' + W + ' ' + (y + 12), body: s };
  }

  root.GCGrid = { svg: svg, attach: attach, guitar: guitar, geometry: geometry };
})(window);
