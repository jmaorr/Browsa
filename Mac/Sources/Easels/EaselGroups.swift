import SwiftUI

// Several things at once: chosen by dragging over the paper or with ⇧, moved together, kept together as a group, or
// put in a section, a named area that takes what's on it along.

extension Easel {
    /// What a key or a menu is about: the one, or the several.
    var chosen: Set<UUID> { picked.isEmpty ? Set([selection].compactMap { $0 }) : picked }
    var chosenItems: [EaselItem] { let c = chosen; return file.items.filter { c.contains($0.id) } }

    func select(_ ids: Set<UUID>) {
        if ids.count > 1 {
            if selection != nil { selection = nil }
            if picked != ids { picked = ids }
        } else if let one = ids.first { selection = one } else { deselect() }
    }

    func deselect() { selection = nil; picked = [] }

    /// It, and the rest of its group.
    func unit(_ id: UUID) -> Set<UUID> { withGroups([id]) }

    func withGroups(_ ids: Set<UUID>) -> Set<UUID> {
        let groups = Set(file.items.filter { ids.contains($0.id) }.compactMap(\.group))
        return groups.isEmpty ? ids : ids.union(file.items.filter { $0.group.map(groups.contains) == true }.map(\.id))
    }

    /// What the frame you drag touches. A section only when it's all in there, or you could never choose what's on it.
    func pick(in r: CGRect, adding base: Set<UUID> = []) {
        let columns = Set(file.items.filter { $0.kind == .column && $0.frame.intersects(r) }.map(\.id))
        let hit = file.items.filter { i in
            switch i.kind {
            case .link: false
            case .section: r.contains(i.frame)
            // What's in a column goes with it.
            default: i.box.intersects(r) && i.column.map(columns.contains) != true
            }
        }
        select(base.union(withGroups(Set(hit.map(\.id)))))
    }

    /// These, and what goes along with them: what's in a column, and what lies on a section.
    func reach(_ ids: Set<UUID>) -> Set<UUID> {
        var all = ids, sections = file.items.filter { ids.contains($0.id) && $0.kind == .section }
        while let s = sections.popLast() {
            for i in file.items where !all.contains(i.id) && i.kind != .link && i.column == nil && s.frame.contains(CGPoint(x: i.box.midX, y: i.box.midY)) {
                guard i.kind != .section || i.w * i.h < s.w * s.h else { continue }
                all.insert(i.id)
                if i.kind == .section { sections.append(i) }
            }
        }
        all.formUnion(file.items.filter { $0.column.map(all.contains) == true }.map(\.id))
        // Stickers and comments stay on what they're on.
        let under = file.items.filter { all.contains($0.id) && ![.link, .stamp, .comment].contains($0.kind) }.map(\.box)
        return all.union(file.items.filter { i in [.stamp, .comment].contains(i.kind) && under.contains { $0.contains(CGPoint(x: i.box.midX, y: i.box.midY)) } }.map(\.id))
    }

    /// The smallest section at a point.
    func section(at p: CGPoint) -> UUID? { cards.last { $0.kind == .section && $0.frame.contains(p) }?.id }

    var isGrouped: Bool { let c = chosenItems; return c.count > 1 && c[0].group != nil && c.allSatisfy { $0.group == c[0].group } }

    func group() {
        let c = chosen
        guard c.count > 1, !isGrouped else { return }
        let id = UUID()
        change { f in for i in f.items.indices where c.contains(f.items[i].id) { f.items[i].group = id } }
    }

    func ungroup() {
        let c = chosen
        change { f in for i in f.items.indices where c.contains(f.items[i].id) { f.items[i].group = nil } }
    }

    /// A section round these, with room for its name.
    @discardableResult func enclose(_ ids: Set<UUID>, color: Int) -> UUID? {
        let boxes = file.items.filter { ids.contains($0.id) && $0.kind != .link }.map(\.box)
        guard let first = boxes.first else { return nil }
        let r = boxes.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -24, dy: -24), head = EaselSectionShape.head - 12
        let s = EaselItem(kind: .section, x: r.minX, y: r.minY - head, w: r.width, h: r.height + head, color: color)
        add(s)
        return s.id
    }
}

/// Where you can take hold of a section: its name and its edge. Inside it you're on the paper.
struct EaselSectionShape: Shape {
    static let head: Double = 40
    func path(in r: CGRect) -> Path {
        var p = Path(r)
        p.addRect(CGRect(x: r.minX + 8, y: r.minY + Self.head, width: max(0, r.width - 16), height: max(0, r.height - Self.head - 8)))
        return p
    }
}

struct EaselSectionLook: View {
    let item: EaselItem
    let easel: Easel
    @Binding var isEditing: Bool

    var body: some View {
        let c = EaselColor.of(item.color)
        Group {
            if isEditing { EaselWords(item: item, easel: easel) { isEditing = false } }
            else if item.text.isEmpty { Text("Section").opacity(0.45) }
            else { Text(verbatim: item.text).lineLimit(1) }
        }
        .font(.system(size: 15, weight: .semibold))
        .padding(.horizontal, 16).frame(height: EaselSectionShape.head)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(c.opacity(0.1), in: .rect(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(c.opacity(0.55), lineWidth: 1.5))
    }
}

/// Round each of several things a thin line, and round all of them one more.
struct EaselPicked: View {
    let easel: Easel

    var body: some View {
        let items = easel.chosenItems.filter { $0.kind != .link }
        ZStack(alignment: .topLeading) {
            ForEach(items) { i in
                Rectangle().strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1)
                    .frame(width: i.w * easel.scale + 2, height: i.h * easel.scale + 2)
                    .rotationEffect(.degrees(i.turned))
                    .position(x: (i.x + i.w / 2) * easel.scale + easel.offset.width, y: (i.y + i.h / 2) * easel.scale + easel.offset.height)
            }
            if let r = Self.around(items) {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5)
                    .frame(width: r.width * easel.scale + 16, height: r.height * easel.scale + 16)
                    .position(x: r.midX * easel.scale + easel.offset.width, y: r.midY * easel.scale + easel.offset.height)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    static func around(_ items: [EaselItem]) -> CGRect? {
        items.first.map { items.dropFirst().reduce($0.box) { $0.union($1.box) } }
    }
}

/// Over several things: keep them together, put them in a section, copy them or take them away.
struct EaselPickBar: View {
    static let width: CGFloat = 264
    let easel: Easel
    let enclose: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            if easel.isGrouped { word("Ungroup", "rectangle.3.group", "⇧⌘G") { easel.ungroup() } } else { word("Group", "rectangle.3.group", "⌘G") { easel.group() } }
            word("Section", "rectangle.dashed", nil, action: enclose)
            Divider().frame(height: 16).padding(.horizontal, 4)
            symbol("plus.square.on.square", "Duplicate") { withAnimation(Motion.snappy) { easel.duplicate(easel.chosen) } }
            symbol("trash", "Remove") { withAnimation(Motion.snappy) { easel.remove(easel.chosen) } }
        }
        .padding(5).fixedSize().glassEffect(.regular, in: .capsule)
    }

    private func word(_ name: LocalizedStringKey, _ icon: String, _ keys: String?, action: @escaping () -> Void) -> some View {
        Button { withAnimation(Motion.snappy) { action() } } label: {
            HStack(spacing: 6) { Image(systemName: icon).font(.system(size: 12)); Text(name).font(.system(size: 12, weight: .medium)) }
                .padding(.horizontal, 10).frame(height: 28).modifier(BarHover())
        }
        .buttonStyle(.plain).help(keys.map { Text(name) + Text(verbatim: "  " + $0) } ?? Text(name))
    }

    private func symbol(_ icon: String, _ help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 13)).frame(width: 28, height: 28).modifier(BarHover()) }
            .buttonStyle(.plain).help(Text(help)).accessibilityLabel(Text(help))
    }
}
