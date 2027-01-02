import SwiftUI
import AppKit
import BrowserCore

// The Developer panel's shared parts. Everything in the panel is made of these, so its tabs read alike:
// sections that open, rows with a name and a value, and colour only where something is good or bad.

/// The panel's tabs. All of them always fit: when the panel is too narrow for the names, only the open one has its name.
struct DevTabs: View {
    @Binding var selection: DeveloperUI.Section
    @Namespace private var pill

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(names: true)
            row(names: false)
        }
        .padding(2)
        .background(.primary.opacity(0.06), in: .capsule)
        .accessibilityElement(children: .contain)
    }

    private func row(names: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(DeveloperUI.Section.allCases) { section in
                let on = section == selection
                Button { withAnimation(Motion.snappy) { selection = section } } label: {
                    Group {
                        if names || on {
                            Text(section.title).font(.system(size: 12, weight: on ? .semibold : .medium)).fixedSize()
                        } else {
                            Image(systemName: section.symbol).font(.system(size: 12, weight: .medium))
                        }
                    }
                    .padding(.horizontal, 7)
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                    .foregroundStyle(on ? .primary : .secondary)
                    .background {
                        if on { Capsule().fill(.primary.opacity(0.13)).matchedGeometryEffect(id: "pill", in: pill) }
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help(section.title)
                .accessibilityLabel(section.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// A section that opens and closes. Its title lights up under the pointer; what's in it uses the panel's full width.
/// One that counts nothing isn't there at all.
struct DevSection<Content: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    var count: Int?
    @Binding var isOpen: Bool
    @ViewBuilder var content: () -> Content
    @State private var hovering = false

    var body: some View {
        if count != 0 { section }
    }

    private var section: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(Motion.snappy) { isOpen.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).frame(width: 18)
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 6)
                    if let count { Text(count.formatted()).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary) }
                    Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: 8, style: .continuous))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(.isHeader)
            if isOpen {
                VStack(alignment: .leading, spacing: 10, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 14)
                    .transition(.opacity)
            }
        }
    }
}

/// A name and its value. Click to copy the value. Without a value there's no row.
struct DevRow: View {
    @Environment(Browser.self) private var browser
    enum Name { case text(LocalizedStringKey), code(String) }
    let name: Name
    let value: String?
    var lines = 3
    var isCode = false
    /// A colour the value stands for, shown before it.
    var swatch: Color?
    /// What a click copies, when it isn't the value.
    var copies: String?
    @State private var hovering = false

    init(_ name: LocalizedStringKey, _ value: String?, lines: Int = 3, isCode: Bool = false) {
        self.name = .text(name); self.value = value; self.lines = lines; self.isCode = isCode
    }
    init(code: String, _ value: String?, lines: Int = 2, swatch: Color? = nil, copies: String? = nil) {
        name = .code(code); self.value = value; self.lines = lines; isCode = true; self.swatch = swatch; self.copies = copies
    }

    private var isEmpty: Bool { value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true }

    var body: some View {
        if !isEmpty { row }
    }

    private var row: some View {
        Button { browser.copyFromDeveloper(copies ?? value ?? "") } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                switch name {
                case .text(let t):
                    Text(t).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
                case .code(let t):
                    Text(verbatim: t).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).frame(width: 118, alignment: .leading).help(Text(verbatim: t))
                }
                if let swatch {
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(swatch).frame(width: 11, height: 11)
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                }
                Text(verbatim: value ?? "").lineLimit(lines).truncationMode(.tail).help(Text(verbatim: value ?? ""))
                .font(isCode ? .system(size: 11, design: .monospaced) : .system(size: 12))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if hovering {
                    Image(systemName: "square.on.square").font(.system(size: 9)).foregroundStyle(.secondary).padding(.top, 7).padding(.trailing, 6)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -6)
        .onHover { hovering = $0 }
    }
}

/// Rows close together, as one list.
struct DevRows<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View { VStack(alignment: .leading, spacing: 0, content: content) }
}

/// A small heading inside a section.
struct DevHeading: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }
    var body: some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
}

/// A line that says there's nothing here, or what something means.
struct DevNote: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// A few numbers side by side. Grey unless one means something is wrong.
struct DevStats: View {
    struct Item { let name: LocalizedStringKey; let value: Int; var isProblem = false }
    let items: [Item]
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                VStack(alignment: .leading, spacing: 1) {
                    Text(items[i].value.formatted()).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(items[i].isProblem && items[i].value > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                    Text(items[i].name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Whether something is right: a tick or a warning, with words beside it.
struct DevCheck: View {
    let text: Text
    let isGood: Bool
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: isGood ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 11)).foregroundStyle(isGood ? .green : .orange).frame(width: 14)
            text.font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The first rows of a long list, with a button for the rest.
struct DevList<Item, Row: View>: View {
    let items: [Item]
    var first = 8
    @ViewBuilder var row: (Int, Item) -> Row
    @State private var showsAll = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.prefix(showsAll ? 500 : first).enumerated()), id: \.offset) { i, item in row(i, item) }
            if items.count > first {
                Button(showsAll ? "Show Less" : "Show All \(min(items.count, 500))") { withAnimation(Motion.snappy) { showsAll.toggle() } }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
        }
    }
}

/// A row you can click, lit under the pointer.
struct DevButtonRow<Label: View>: View {
    var help: LocalizedStringKey?
    let action: () -> Void
    @ViewBuilder var label: () -> Label
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4).padding(.horizontal, 6)
                .background(.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -6)
        .onHover { hovering = $0 }
        .help(help.map { Text($0) } ?? Text(verbatim: ""))
    }
}

extension Browser {
    func copyFromDeveloper(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(text.count <= 32 && !text.contains("\n") ? String(localized: "Copied \(text)") : String(localized: "Copied"))
    }
}
