import BrowserCore
import SwiftUI

/// The lines between cards, under them. An end that's on nothing stays where it was put.
struct EaselLinks: View {
    let easel: Easel
    var body: some View {
        let frames = Dictionary(easel.cards.map { ($0.id, $0.box) }) { a, _ in a }
        ZStack(alignment: .topLeading) {
            ForEach(easel.file.items.filter { $0.kind == .link }) { link in
                if let a = link.end(0, frames), let b = link.end(1, frames) { EaselLinkView(link: link, easel: easel, a: a, b: b) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

extension EaselItem {
    /// What an end of a line is on: a card, or a point with no size.
    func end(_ n: Int, _ frames: [UUID: CGRect]) -> CGRect? {
        if let id = n == 0 ? from : to { return frames[id] }
        return loose(n).map { CGRect(origin: $0, size: .zero) }
    }
    func loose(_ n: Int) -> CGPoint? { ends.flatMap { $0.count == 4 ? CGPoint(x: $0[n * 2], y: $0[n * 2 + 1]) : nil } }
    /// 0 no arrowheads, 1 where it goes to, 2 both.
    var arrows: Int { heads ?? 1 }
}

private struct EaselLinkView: View {
    let link: EaselItem
    let easel: Easel
    let a: CGRect, b: CGRect
    @State private var hovering = false
    @State private var start: [Double]?

    var body: some View {
        let on = easel.selection == link.id, line = Easel.line(link, from: a, to: b)
        let color = link.ink.map { AnyShapeStyle(EaselColor.of($0)) } ?? (on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(nsColor: .textColor)))
        let width: CGFloat = on || hovering ? 2.75 : 2
        ZStack(alignment: .topLeading) {
            // Faded as a whole: two see-through strokes over each other show where they meet.
            line.view(color, width: width, isDashed: link.isDashed == true).compositingGroup().opacity(link.ink != nil || on ? 1 : hovering ? 0.8 : 0.55)
            if !link.text.isEmpty {
                Text(verbatim: link.text).font(.system(size: 12, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color(nsColor: .windowBackgroundColor), in: .capsule).fixedSize().position(line.middle)
            }
        }
        .contentShape(line.line.strokedPath(StrokeStyle(lineWidth: 16)))
        .onHover { hovering = $0 }
        .onTapGesture { easel.select([link.id]) }
        // Only one that's on nothing can go somewhere by itself.
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { v in
                easel.select([link.id])
                guard link.from == nil, link.to == nil else { return }
                let was = start ?? link.ends ?? []
                start = was
                guard was.count == 4 else { return }
                let dx = v.translation.width / easel.scale, dy = v.translation.height / easel.scale
                easel.change(link.id, isDone: false) { $0.ends = [was[0] + dx, was[1] + dy, was[2] + dx, was[3] + dy] }
            }
            .onEnded { _ in if start != nil { start = nil; easel.change(link.id, isDone: true) { _ in } } })
        .contextMenu {
            Button("Duplicate", systemImage: "plus.square.on.square") { easel.duplicateLine(link) }.disabled(link.ends == nil || link.from != nil || link.to != nil)
            Button("Remove Line", systemImage: "trash", role: .destructive) { withAnimation(Motion.snappy) { easel.remove([link.id]) } }
        }
        .accessibilityLabel(Text("Line"))
    }
}

extension Easel {
    /// From a point to a point; an end over a card is tied to it.
    func drawLine(from p: CGPoint, to q: CGPoint, ink: Int?) {
        let a = card(at: p, except: UUID()), b = card(at: q, except: a?.id ?? UUID())
        if let a, let b, file.items.contains(where: { $0.kind == .link && ($0.from == a.id && $0.to == b.id || $0.from == b.id && $0.to == a.id) }) { return }
        add(EaselItem(kind: .link, x: 0, y: 0, w: 0, h: 0, ink: ink, ends: a != nil && b != nil ? nil : [p.x, p.y, q.x, q.y], from: a?.id, to: b?.id))
    }

    func duplicateLine(_ l: EaselItem) {
        var n = l
        n.id = UUID(); n.ends = l.ends?.map { $0 + 24 }
        add(n)
    }

    /// Everything on a line that's on nothing.
    var looseEnds: [CGPoint] { file.items.filter { $0.kind == .link }.flatMap { l in [l.from == nil ? l.loose(0) : nil, l.to == nil ? l.loose(1) : nil].compactMap { $0 } } }
}

/// The two ends of the line that's selected: drag one to another card, to another side of the same one, or off it. The
/// line follows. On the middle of a card, the side is left to Browsa.
struct EaselLineEnds: View {
    let link: EaselItem
    let easel: Easel
    @State private var pulled: (n: Int, at: CGPoint)?

    var body: some View {
        let frames = Dictionary(easel.cards.map { ($0.id, $0.box) }) { a, _ in a }
        if let a = link.end(0, frames), let b = link.end(1, frames) {
            let line = Easel.line(link, from: a, to: b)
            if let pulled, let id = pulled.n == 0 ? link.from : link.to, let box = frames[id] { sides(of: box, on: pulled.n == 0 ? link.fromSide : link.toSide) }
            ForEach(0..<2, id: \.self) { n in
                let c = n == 0 ? line.start : line.end
                Circle().fill(.white).overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2)).frame(width: 11, height: 11)
                    .frame(width: 24, height: 24).contentShape(.circle)
                    .pointerStyle(pulled == nil ? .grabIdle : .grabActive)
                    .help("Drag to another side or card")
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(EaselTabView.space))
                        .onChanged { v in pulled = (n, v.location); put(n, at: v.location, a, b, isDone: false) }
                        .onEnded { v in put(n, at: v.location, a, b, isDone: true); pulled = nil })
                    .position(view(c))
            }
        }
    }

    private func view(_ c: CGPoint) -> CGPoint { CGPoint(x: c.x * easel.scale + easel.offset.width, y: c.y * easel.scale + easel.offset.height) }

    private func put(_ n: Int, at v: CGPoint, _ a: CGRect, _ b: CGRect, isDone: Bool) {
        let p = easel.canvas(v), other = n == 0 ? link.to : link.from, near = 18 / easel.scale
        // Just beside a card is still on it: that's where the end of a line is.
        let on = easel.card(at: p, except: other ?? UUID()) ?? easel.cards.last { $0.id != other && ![.section, .stamp, .comment].contains($0.kind) && $0.box.insetBy(dx: -near, dy: -near).contains(p) }
        let side = on.flatMap { ElbowRoute.Side.of(p, in: $0.box) }
        easel.change(link.id, isDone: isDone) { l in
            // The end that isn't being moved keeps its place when it's on nothing.
            var e = l.ends ?? [a.midX, a.midY, b.midX, b.midY]
            e[n * 2] = p.x; e[n * 2 + 1] = p.y
            if n == 0 { l.from = on?.id; l.fromSide = side } else { l.to = on?.id; l.toSide = side }
            l.ends = l.from != nil && l.to != nil ? nil : e
        }
    }

    /// Where it can go on this card.
    private func sides(of box: CGRect, on: ElbowRoute.Side?) -> some View {
        let r = CGRect(origin: view(box.origin), size: CGSize(width: box.width * easel.scale, height: box.height * easel.scale))
        return ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.accentColor.opacity(on == nil ? 1 : 0.45), lineWidth: 2).frame(width: r.width + 6, height: r.height + 6).position(x: r.midX, y: r.midY)
            ForEach(ElbowRoute.Side.allCases, id: \.self) { s in
                Circle().fill(s == on ? Color.accentColor : Color(nsColor: .windowBackgroundColor)).overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.5))
                    .frame(width: s == on ? 12 : 8, height: s == on ? 12 : 8).position(s.middle(of: r))
            }
        }
        .allowsHitTesting(false).animation(Motion.quick, value: on)
    }
}

/// Over a line: its words, its arrowheads, and whether it's dashed.
struct EaselLineBar: View {
    static let width: CGFloat = 300
    let link: EaselItem
    let easel: Easel
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 2) {
            TextField("Label", text: $text).textFieldStyle(.plain).font(.system(size: 12)).focused($typing).onSubmit(keep)
                .padding(.horizontal, 10).frame(width: 112, height: 28).background(Color.primary.opacity(0.08), in: .capsule)
            Divider().frame(height: 16).padding(.horizontal, 4)
            choice("line.diagonal", "Line", isOn: link.arrows == 0) { $0.heads = 0 }
            choice("arrow.right", "Arrow", isOn: link.arrows == 1) { $0.heads = nil }
            choice("arrow.left.and.right", "Arrow Both Ways", isOn: link.arrows == 2) { $0.heads = 2 }
            Divider().frame(height: 16).padding(.horizontal, 4)
            choice("line.horizontal.3.decrease", "Dashed", isOn: link.isDashed == true, isDash: true) { $0.isDashed = $0.isDashed == true ? nil : true }
        }
        .padding(5).fixedSize().glassEffect(.regular, in: .capsule)
        .onAppear { text = link.text }.onChange(of: typing) { if !typing { keep() } }.onDisappear(perform: keep)
    }

    private func keep() { let t = String(text.prefix(200)); if t != link.text { easel.change([link.id], isDone: true) { $0.text = t } } }

    private func choice(_ symbol: String, _ help: LocalizedStringKey, isOn: Bool, isDash: Bool = false, _ edit: @escaping (inout EaselItem) -> Void) -> some View {
        Button { withAnimation(Motion.snappy) { easel.change([link.id], isDone: true, edit) } } label: {
            Group {
                if isDash { Path { $0.move(to: CGPoint(x: 0, y: 7)); $0.addLine(to: CGPoint(x: 16, y: 7)) }.stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 4])).frame(width: 16, height: 14) }
                else { Image(systemName: symbol).font(.system(size: 13)) }
            }
            .frame(width: 28, height: 28).modifier(BarHover(isOn: isOn))
        }
        .buttonStyle(.plain).help(Text(help)).accessibilityLabel(Text(help)).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

extension Easel {
    /// What others get: everything but where files are on this Mac.
    var sentItems: [EaselItem] { file.items.map { i in var i = i; i.original = nil; return i } }
}
