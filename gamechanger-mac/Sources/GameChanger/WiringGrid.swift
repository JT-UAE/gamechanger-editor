// The wiring grid: one row per coil, one column per connection point
// (Ground on the left, Output on the right). Modelled on the official web
// app's grid, drawn from scratch.

import SwiftUI
import GCCore

enum GridColors {
    static let background = Color(red: 0.07, green: 0.08, blue: 0.094)
    static let wire = Color(red: 0.29, green: 0.31, blue: 0.35)
    static let node = Color(red: 0.54, green: 0.56, blue: 0.60)
    static let green = Color(red: 0.36, green: 0.79, blue: 0.23)
    static let greenLight = Color(red: 0.61, green: 0.94, blue: 0.49)
    static let amber = Color(red: 0.88, green: 0.63, blue: 0.13)
    static let amberLight = Color(red: 1.0, green: 0.82, blue: 0.48)
    static let grey = Color(red: 0.54, green: 0.56, blue: 0.60)
    static let chip = Color(red: 0.19, green: 0.20, blue: 0.24)
    static let text = Color(red: 0.91, green: 0.91, blue: 0.91)
    static let dim = Color(red: 0.60, green: 0.63, blue: 0.67)
}

/// Layout in unscaled units; the view scales it to fit.
struct GridGeometry {
    let cols: Int, coilRows: Int, piezo: Bool, small: Bool
    let colW, rowH, left, top, right, bottom: CGFloat

    init(type t: InstrumentType, small: Bool) {
        cols = t.output + 1
        coilRows = t.coils.count
        piezo = t.piezo
        self.small = small
        if small { colW = 11; rowH = 8; left = 6; top = 5; right = 6; bottom = 5 }
        else { colW = 50; rowH = 38; left = 118; top = 44; right = 64; bottom = 20 }
    }

    var rows: Int { coilRows + (piezo ? 1 : 0) }
    var width: CGFloat { left + CGFloat(cols - 1) * colW + right }
    var height: CGFloat { top + CGFloat(rows - 1) * rowH + bottom }
    func x(_ col: Int) -> CGFloat { left + CGFloat(col) * colW }
    /// Highest coil at the top, coil 1 at the bottom, piezo below that.
    func y(_ coil: Int) -> CGFloat { top + CGFloat(coilRows - 1 - coil) * rowH }
    var yPiezo: CGFloat { top + CGFloat(coilRows) * rowH }

    enum Hit: Equatable { case node(coil: Int, col: Int), chip(Int), phase(Int), piezo }

    func col(atX px: CGFloat) -> Int { max(0, min(cols - 1, Int(((px - left) / colW).rounded()))) }

    func hit(_ p: CGPoint) -> Hit? {
        // Which row?
        var row: Int? = nil
        for k in 0..<coilRows where abs(p.y - y(k)) <= rowH / 2 { row = k }
        if row == nil, piezo, abs(p.y - yPiezo) <= rowH / 2 { return p.x < left - 16 || p.x <= x(cols - 1) + 16 ? .piezo : nil }
        guard let k = row else { return nil }
        if p.x < left - 16 { return .chip(k) }
        if p.x > x(cols - 1) + 14 { return p.x < x(cols - 1) + 54 ? .phase(k) : nil }
        let c = col(atX: p.x)
        return abs(p.x - x(c)) <= 18 ? .node(coil: k, col: c) : nil
    }
}

/// Draws a preset on the grid. Used full size in the editor and small in the library.
struct GridDrawing: View {
    let preset: Preset
    let type: InstrumentType
    var small = false
    var preview: (coil: Int, from: Int, to: Int)? = nil
    var pendingNode: (coil: Int, col: Int)? = nil

    var body: some View {
        let g = GridGeometry(type: type, small: small)
        Canvas { ctx, size in
            let s = size.width / g.width
            ctx.scaleBy(x: s, y: s)
            draw(&ctx, g)
        }
        .aspectRatio(g.width / g.height, contentMode: .fit)
    }

    private func draw(_ ctx: inout GraphicsContext, _ g: GridGeometry) {
        let live = preset.liveCoils(output: type.output)
        let names = type.shortCoilNames
        let bottomY = (g.piezo ? g.yPiezo : g.y(0)) + (small ? 3 : 14)

        // Column wires
        for c in 0..<g.cols {
            var path = Path()
            path.move(to: CGPoint(x: g.x(c), y: g.top - (small ? 3 : 18)))
            path.addLine(to: CGPoint(x: g.x(c), y: bottomY))
            ctx.stroke(path, with: .color(GridColors.wire), lineWidth: small ? 1 : 3)
        }

        if !small {
            // Column headers: ground symbol, numbers, OUT
            for c in 0..<g.cols {
                let hx = g.x(c), hy = g.top - 26
                if c == 0 {
                    ctx.fill(Path(ellipseIn: CGRect(x: hx - 10, y: hy - 12, width: 20, height: 20)), with: .color(Color(white: 0.12)))
                    ctx.stroke(Path(ellipseIn: CGRect(x: hx - 10, y: hy - 12, width: 20, height: 20)), with: .color(GridColors.dim), lineWidth: 1.5)
                    var gp = Path()
                    gp.move(to: CGPoint(x: hx, y: hy - 8)); gp.addLine(to: CGPoint(x: hx, y: hy - 2))
                    gp.move(to: CGPoint(x: hx - 6, y: hy - 2)); gp.addLine(to: CGPoint(x: hx + 6, y: hy - 2))
                    gp.move(to: CGPoint(x: hx - 4, y: hy + 1)); gp.addLine(to: CGPoint(x: hx + 4, y: hy + 1))
                    gp.move(to: CGPoint(x: hx - 2, y: hy + 4)); gp.addLine(to: CGPoint(x: hx + 2, y: hy + 4))
                    ctx.stroke(gp, with: .color(GridColors.text), lineWidth: 1.5)
                } else {
                    let label = c == g.cols - 1 ? "OUT" : "\(c)"
                    ctx.draw(Text(label).font(.system(size: 12, weight: .semibold)).foregroundColor(c == g.cols - 1 ? GridColors.text : GridColors.dim),
                             at: CGPoint(x: hx, y: hy - 2))
                }
            }
        }

        // Coil rows
        for k in 0..<g.coilRows {
            let coil = preset.coils[k], y = g.y(k)
            let on = coil.on && coil.a != coil.b && coil.a < g.cols && coil.b < g.cols
            let rev = on && coil.a > coil.b
            let dead = on && !live[k]
            let color = dead ? GridColors.grey : rev ? GridColors.amber : GridColors.green
            let light = dead ? Color(white: 0.79) : rev ? GridColors.amberLight : GridColors.greenLight

            if !small {
                drawChip(&ctx, y: y, label: "\(k + 1)", name: names[k], on: on && !dead)
            }
            if on {
                var bar = Path()
                bar.move(to: CGPoint(x: g.x(coil.low), y: y))
                bar.addLine(to: CGPoint(x: g.x(coil.high), y: y))
                if !small && !dead {
                    ctx.drawLayer { l in
                        l.addFilter(.shadow(color: color.opacity(0.6), radius: 3))
                        l.stroke(bar, with: .color(color), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    }
                } else {
                    ctx.stroke(bar, with: .color(color), style: StrokeStyle(lineWidth: small ? 3.2 : 7, lineCap: .round))
                }
                if small && !dead {
                    for c in [coil.a, coil.b] {
                        ctx.fill(Path(ellipseIn: CGRect(x: g.x(c) - 1.8, y: y - 1.8, width: 3.6, height: 3.6)), with: .color(light))
                    }
                }
            }
            if !small {
                for c in 0..<g.cols {
                    let isEnd = on && (c == coil.a || c == coil.b)
                    let isPending = pendingNode.map { $0.coil == k && $0.col == c } ?? false
                    let r: CGFloat = isEnd ? 8 : 7
                    let rect = CGRect(x: g.x(c) - r, y: y - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(isPending ? GridColors.greenLight : isEnd ? color : GridColors.background))
                    ctx.stroke(Path(ellipseIn: rect), with: .color(isPending ? .white : isEnd ? light : GridColors.node), lineWidth: isPending ? 3 : 2.5)
                }
                // Phase button
                let px = g.x(g.cols - 1) + 34
                let btn = Path(roundedRect: CGRect(x: px - 16, y: y - 11, width: 32, height: 22), cornerRadius: 6)
                ctx.opacity = on ? 1 : 0.35
                ctx.fill(btn, with: .color(rev ? Color(red: 0.29, green: 0.21, blue: 0) : Color(white: 0.16)))
                ctx.stroke(btn, with: .color(rev ? GridColors.amber : GridColors.wire), lineWidth: 1)
                ctx.draw(Text(rev ? "↺" : "⇄").font(.system(size: 13, weight: .semibold)).foregroundColor(rev ? GridColors.amberLight : Color(white: 0.79)),
                         at: CGPoint(x: px, y: y))
                ctx.opacity = 1
            }
        }

        // Piezo row
        if g.piezo {
            let py = g.yPiezo
            if !small { drawChip(&ctx, y: py, label: "P", name: "Piezo", on: preset.piezo) }
            var bar = Path()
            bar.move(to: CGPoint(x: g.x(0), y: py)); bar.addLine(to: CGPoint(x: g.x(g.cols - 1), y: py))
            if preset.piezo {
                ctx.stroke(bar, with: .color(GridColors.green), style: StrokeStyle(lineWidth: small ? 3.2 : 9, lineCap: .round))
            } else if !small {
                ctx.stroke(bar, with: .color(GridColors.wire), lineWidth: 4)
            }
            if !small {
                for c in [0, g.cols - 1] {
                    let rect = CGRect(x: g.x(c) - 7, y: py - 7, width: 14, height: 14)
                    ctx.fill(Path(ellipseIn: rect), with: .color(preset.piezo ? GridColors.green : GridColors.background))
                    ctx.stroke(Path(ellipseIn: rect), with: .color(preset.piezo ? GridColors.greenLight : GridColors.node), lineWidth: 2.5)
                }
            }
        }

        // Drag preview
        if let pv = preview {
            var line = Path()
            line.move(to: CGPoint(x: g.x(pv.from), y: g.y(pv.coil)))
            line.addLine(to: CGPoint(x: g.x(pv.to), y: g.y(pv.coil)))
            ctx.stroke(line, with: .color(GridColors.greenLight.opacity(0.8)), style: StrokeStyle(lineWidth: 6, lineCap: .round, dash: [6, 5]))
        }

        if preset.mute {
            ctx.draw(Text("MUTE").font(.system(size: small ? 9 : 34, weight: .heavy)).foregroundColor(Color(red: 1, green: 0.4, blue: 0.4).opacity(0.85)),
                     at: CGPoint(x: g.width / 2, y: g.height / 2))
        }
    }

    private func drawChip(_ ctx: inout GraphicsContext, y: CGFloat, label: String, name: String, on: Bool) {
        var p = Path()
        p.move(to: CGPoint(x: 8, y: y - 13))
        p.addLine(to: CGPoint(x: 84, y: y - 13))
        p.addLine(to: CGPoint(x: 96, y: y))
        p.addLine(to: CGPoint(x: 84, y: y + 13))
        p.addLine(to: CGPoint(x: 8, y: y + 13))
        p.addQuadCurve(to: CGPoint(x: 3, y: y + 8), control: CGPoint(x: 3, y: y + 13))
        p.addLine(to: CGPoint(x: 3, y: y - 8))
        p.addQuadCurve(to: CGPoint(x: 8, y: y - 13), control: CGPoint(x: 3, y: y - 13))
        ctx.fill(p, with: .color(on ? Color(red: 0.31, green: 0.71, blue: 0.18) : GridColors.chip))
        ctx.draw(Text(label).font(.system(size: 15, weight: .bold)).foregroundColor(.white), at: CGPoint(x: 20, y: y))
        ctx.draw(Text(name).font(.system(size: 10.5, weight: .medium)).foregroundColor(on ? .white : Color(white: 0.85)),
                 at: CGPoint(x: 34, y: y), anchor: .leading)
    }
}

/// The interactive editor grid.
struct WiringGridEditor: View {
    @EnvironmentObject var model: AppModel
    /// What to edit; nil means the selected slot.
    var target: GridTarget? = nil
    @State private var drag: (coil: Int, col: Int, had: Bool)?
    @State private var dragTo: Int?
    @State private var pending: (coil: Int, col: Int)?
    @State private var pendingSlot = ""

    private var t: GridTarget { target ?? model.slotTarget }

    var body: some View {
        let p = t.get()
        let g = GridGeometry(type: model.type, small: false)
        GeometryReader { geo in
            let scale = geo.size.width / g.width
            GridDrawing(preset: p, type: model.type,
                        preview: drag.flatMap { d in dragTo.map { (d.coil, d.col, $0) } },
                        pendingNode: pendingSlot == t.id ? pending : nil)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in changed(v, scale: scale, g: g) }
                        .onEnded { v in ended(v, scale: scale, g: g) }
                )
        }
        .aspectRatio(g.width / g.height, contentMode: .fit)
        .onChange(of: model.selected) { pending = nil; drag = nil }
        .onChange(of: model.type) { pending = nil; drag = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Wiring grid: \(p.notation(model.type))")
    }

    private func unscaled(_ pt: CGPoint, _ scale: CGFloat) -> CGPoint { CGPoint(x: pt.x / scale, y: pt.y / scale) }

    private func changed(_ v: DragGesture.Value, scale: CGFloat, g: GridGeometry) {
        if drag == nil {
            if case .node(let k, let c)? = g.hit(unscaled(v.startLocation, scale)) {
                drag = (k, c, t.get().coils[k].on)
            } else { return }
        }
        dragTo = g.col(atX: v.location.x / scale)
    }

    private func ended(_ v: DragGesture.Value, scale: CGFloat, g: GridGeometry) {
        defer { drag = nil; dragTo = nil }
        if let d = drag {
            let to = g.col(atX: v.location.x / scale)
            if to != d.col {
                pending = nil
                model.setCoil(d.coil, from: d.col, to: to, in: t)
                return
            }
            // A click on a row that already has a coil removes it (as on the
            // official app); otherwise it's half of a click-click connection.
            if d.had {
                pending = nil
                model.removeCoil(d.coil, in: t)
            } else if let pnd = pending, pendingSlot == t.id, pnd.coil == d.coil, pnd.col != d.col {
                pending = nil
                model.setCoil(d.coil, from: pnd.col, to: d.col, in: t)
            } else {
                pending = (d.coil, d.col)
                pendingSlot = t.id
            }
            return
        }
        // Not a node: chips, phase buttons, piezo row
        pending = nil
        switch g.hit(unscaled(v.location, scale)) {
        case .chip(let k)?: model.toggleCoil(k, in: t)
        case .phase(let k)?: model.flip(k, in: t)
        case .piezo?: model.togglePiezo(in: t)
        default: break
        }
    }
}
