import SwiftUI

/// Rows and columns of words. The first row is the heading.
struct EaselTable: View {
    let item: EaselItem
    let easel: Easel
    @Binding var isEditing: Bool
    @State private var typed: [[String]] = []
    @FocusState private var cell: Int?

    private var rows: [[String]] { item.cells ?? [[""]] }

    var body: some View {
        let shown = isEditing && typed.count == rows.count && typed.first?.count == rows.first?.count ? typed : rows, wide = shown.first?.count ?? 1
        VStack(spacing: 0) {
            ForEach(shown.indices, id: \.self) { r in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(shown[r].indices, id: \.self) { c in
                        Group {
                            if isEditing {
                                TextField("", text: Binding { typed.indices.contains(r) && typed[r].indices.contains(c) ? typed[r][c] : "" } set: { if typed.indices.contains(r), typed[r].indices.contains(c) { typed[r][c] = $0 } }, axis: .vertical)
                                    .textFieldStyle(.plain).focused($cell, equals: r * wide + c).onExitCommand { isEditing = false }
                            } else { Text(verbatim: shown[r][c].isEmpty ? " " : shown[r][c]) }
                        }
                        .font(.system(size: 13, weight: r == 0 ? .semibold : .regular))
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .overlay(alignment: .trailing) { if c < wide - 1 { Rectangle().fill(.primary.opacity(0.12)).frame(width: 1) } }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(r == 0 ? AnyShapeStyle(EaselColor.of(item.color).opacity(0.28)) : AnyShapeStyle(.clear))
                .overlay(alignment: .bottom) { if r < shown.count - 1 { Rectangle().fill(.primary.opacity(0.12)).frame(height: 1) } }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { easel.fit(item.id, height: $0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor)).clipShape(.rect(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.18), lineWidth: 1))
        .onChange(of: isEditing, initial: true) { if isEditing { typed = rows; Task { cell = 0 } } else { keep() } }
        // Another row or column while typing.
        .onChange(of: item.cells) { if isEditing { let old = typed; typed = rows; for r in typed.indices where old.indices.contains(r) { for c in typed[r].indices where old[r].indices.contains(c) { typed[r][c] = old[r][c] } } } }
        .onDisappear(perform: keep)
    }

    private func keep() {
        let new = typed
        typed = []
        guard !new.isEmpty, new != rows, new.count == rows.count, new.first?.count == rows.first?.count else { return }
        easel.change { f in if let i = f.items.firstIndex(where: { $0.id == item.id }) { f.items[i].cells = new } }
    }
}

extension Easel {
    static let mostRows = 200, mostColumns = 20

    func addTable(_ cells: [[String]], color: Int, at p: CGPoint? = nil) {
        let wide = min(max(cells.map(\.count).max() ?? 1, 1), Self.mostColumns)
        let even = cells.prefix(Self.mostRows).map { r in (0..<wide).map { r.indices.contains($0) ? r[$0] : "" } }
        let f = frame(CGSize(width: min(1_200, max(300, Double(wide) * 140)), height: Double(even.count) * 33), at: p)
        add(EaselItem(kind: .table, x: f.minX, y: f.minY, w: f.width, h: f.height, color: color, cells: even))
    }

    func resizeTable(_ id: UUID, rows: Int, columns: Int) {
        change { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }), var c = f.items[i].cells else { return }
            let r = min(max(c.count + rows, 1), Self.mostRows), wide = max(c.first?.count ?? 1, 1), w = min(max(wide + columns, 1), Self.mostColumns)
            c = (0..<r).map { y in (0..<w).map { x in c.indices.contains(y) && c[y].indices.contains(x) ? c[y][x] : "" } }
            f.items[i].cells = c
            if w != wide { f.items[i].w = max(80, f.items[i].w / Double(wide) * Double(w)) }
        }
    }
}

/// Over a table: more or fewer rows and columns.
struct EaselTableBar: View {
    static let width: CGFloat = 268
    let item: EaselItem
    let easel: Easel
    var body: some View {
        HStack(spacing: 2) {
            count("Rows", item.cells?.count ?? 1, Easel.mostRows) { easel.resizeTable(item.id, rows: $0, columns: 0) }
            Divider().frame(height: 16).padding(.horizontal, 4)
            count("Columns", item.cells?.first?.count ?? 1, Easel.mostColumns) { easel.resizeTable(item.id, rows: 0, columns: $0) }
        }
        .padding(5).fixedSize().glassEffect(.regular, in: .capsule)
    }
    private func count(_ name: LocalizedStringKey, _ n: Int, _ most: Int, change: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 0) {
            button("minus", "Fewer", isOn: n > 1) { change(-1) }
            HStack(spacing: 4) { Text(n, format: .number).monospacedDigit(); Text(name).foregroundStyle(.secondary) }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 2)
            button("plus", "More", isOn: n < most) { change(1) }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(Text(name))
    }
    private func button(_ symbol: String, _ help: LocalizedStringKey, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 28, height: 28).modifier(BarHover()) }
            .buttonStyle(.plain).disabled(!isOn).help(Text(help)).accessibilityLabel(Text(help))
    }
}
