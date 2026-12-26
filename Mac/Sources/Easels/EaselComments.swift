import SwiftUI

/// One thing someone said, under a comment's pin.
struct EaselRemark: Codable, Equatable, Identifiable {
    var id = UUID()
    var by: UUID
    var name: String
    var text: String
    var date: Date
}

/// A pin on the canvas; a click opens what was said. It isn't in pictures and exports.
struct EaselComment: View {
    let item: EaselItem
    let easel: Easel
    @Binding var isEditing: Bool
    static let size: Double = 34

    var body: some View {
        let first = item.remarks?.first, n = item.remarks?.count ?? 0
        ZStack {
            UnevenRoundedRectangle(topLeadingRadius: 17, bottomLeadingRadius: 3, bottomTrailingRadius: 17, topTrailingRadius: 17, style: .continuous).fill(.white)
                .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
            Circle().fill(EaselColor.of(item.color).gradient).padding(3.5)
            Text(verbatim: first.map { String($0.name.prefix(1)).uppercased() } ?? "…").font(.system(size: 13, weight: .bold)).foregroundStyle(EaselColor.ink(on: item.color))
        }
        .overlay(alignment: .topTrailing) {
            if n > 1 { Text(n, format: .number).font(.system(size: 9, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15).background(Color.accentColor, in: .capsule).offset(x: 5, y: -4) }
        }
        .popover(isPresented: $isEditing, arrowEdge: .trailing) { EaselThread(id: item.id, easel: easel) { isEditing = false } }
        .accessibilityLabel(Text("Comment")).accessibilityValue(Text(verbatim: first?.text ?? ""))
    }
}

private struct EaselThread: View {
    let id: UUID
    let easel: Easel
    let close: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let said = easel.file.items.first { $0.id == id }?.remarks ?? []
        VStack(alignment: .leading, spacing: 12) {
            if !said.isEmpty {
                HStack {
                    Text("Comment").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("Resolve", systemImage: "checkmark.circle") { close(); withAnimation(Motion.snappy) { easel.remove([id]) } }
                        .buttonStyle(.borderless).font(.system(size: 12))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(said) { r in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(verbatim: r.name).font(.system(size: 12, weight: .semibold))
                                    Text(r.date, format: .relative(presentation: .named)).font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                Text(verbatim: r.text).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                TextField(said.isEmpty ? "Add a comment" : "Reply", text: $text, axis: .vertical).textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...5)
                    .focused($focused).onSubmit(send)
                Button(action: send) { Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).frame(width: 22, height: 22).background(Color.accentColor, in: .circle) }
                    .buttonStyle(.plain).disabled(clean.isEmpty).opacity(clean.isEmpty ? 0.4 : 1).help("Send").accessibilityLabel(Text("Send"))
            }
            .padding(.leading, 12).padding([.trailing, .vertical], 6).background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 17, style: .continuous))
        }
        .padding(12).frame(width: 270)
        .onAppear { focused = true }
        // Nothing said, nothing left behind.
        .onDisappear { if easel.file.items.first(where: { $0.id == id })?.remarks == nil { easel.remove([id]) } }
    }

    private var clean: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func send() {
        guard !clean.isEmpty else { return }
        let r = EaselRemark(by: EaselLive.me, name: EaselLive.name, text: String(clean.prefix(4_000)), date: .now)
        withAnimation(Motion.snappy) { easel.change { f in if let i = f.items.firstIndex(where: { $0.id == id }) { f.items[i].remarks = (f.items[i].remarks ?? []) + [r] } } }
        text = ""; focused = true
    }
}
