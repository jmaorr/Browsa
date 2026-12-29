import BrowserCore
import SwiftUI

/// What's behind the +: everything else that can be put on an easel, as small drawings of it.
struct EaselAdder: View {
    enum Thing: CaseIterable, Identifiable {
        case page, picture, file, todo, table, column, section, easel
        var id: Self { self }
        var name: LocalizedStringKey {
            switch self {
            case .page: "Page"; case .picture: "Picture"; case .file: "File"; case .todo: "To-Do List"
            case .table: "Table"; case .column: "Column"; case .section: "Section"; case .easel: "Easel"
            }
        }
    }

    let tabs: [BrowserTab]
    let addPage: (BrowserTab) -> Void
    let add: (Thing) -> Void
    @State private var picksPage = false

    var body: some View {
        Group {
            if picksPage { pages } else {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(78), spacing: 4), count: 4), spacing: 4) {
                    ForEach(Thing.allCases) { t in
                        Tile(thing: t) { if t == .page { withAnimation(Motion.snappy) { picksPage = true } } else { add(t) } }
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(10).frame(width: 344)
    }

    private var pages: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { withAnimation(Motion.snappy) { picksPage = false } } label: { Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26).modifier(BarHover()) }
                    .buttonStyle(.plain).help("Back").accessibilityLabel(Text("Back"))
                Text("Open Tabs").font(.system(size: 13, weight: .semibold))
            }
            if tabs.isEmpty { Text("No Open Tabs").font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 24) }
            ScrollView {
                VStack(spacing: 1) { ForEach(tabs.prefix(30)) { t in Row(tab: t) { addPage(t) } } }
            }
            .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
        }
        .transition(.opacity)
    }

    private struct Row: View {
        let tab: BrowserTab
        let pick: () -> Void
        @State private var hovering = false
        var body: some View {
            Button(action: pick) {
                HStack(spacing: 9) {
                    TabIcon(tab: tab, size: 16)
                    Text(verbatim: tab.displayTitle).font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).frame(height: 32)
                .background(.primary.opacity(hovering ? 0.12 : 0), in: .rect(cornerRadius: 8, style: .continuous)).contentShape(.rect)
            }
            .buttonStyle(.plain).onHover { hovering = $0 }
        }
    }

    private struct Tile: View {
        let thing: Thing
        let pick: () -> Void
        @State private var hovering = false
        var body: some View {
            Button(action: pick) {
                VStack(spacing: 7) {
                    EaselThingLook(thing: thing).frame(width: 50, height: 38).scaleEffect(hovering && !Motion.reduced ? 1.1 : 1)
                    Text(thing.name).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 3).frame(width: 78, height: 78)
                .background(.primary.opacity(hovering ? 0.12 : 0), in: .rect(cornerRadius: 12, style: .continuous)).contentShape(.rect)
            }
            .buttonStyle(.plain).onHover { h in withAnimation(Motion.quick) { hovering = h } }
        }
    }
}

/// Each thing in small, in the easel's own colours.
private struct EaselThingLook: View {
    let thing: EaselAdder.Thing
    private let yellow = EaselColor.of(0), pink = EaselColor.of(1), blue = EaselColor.of(2), green = EaselColor.of(3), orange = EaselColor.of(4)
    private let paper = Color(white: 0.97), grey = Color(white: 0.76)

    var body: some View {
        switch thing {
        case .page:
            card {
                VStack(spacing: 0) {
                    HStack(spacing: 2.5) {
                        ForEach(0..<3, id: \.self) { Circle().fill([pink, yellow, green][$0]).frame(width: 3.5, height: 3.5) }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 5).frame(height: 9).background(Color(white: 0.87))
                    HStack(spacing: 4) { box(blue).frame(width: 17); VStack(alignment: .leading, spacing: 3) { line(17); line(13); line(16) } }.padding(5)
                }
            }
        case .picture:
            card {
                ZStack(alignment: .bottom) {
                    blue.mix(with: .white, by: 0.45)
                    Circle().fill(yellow).frame(width: 9, height: 9).offset(x: 13, y: -21)
                    Mountain().fill(green).frame(height: 21)
                }
                .clipShape(.rect(cornerRadius: 2.5)).padding(3)
            }
        case .file:
            ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 3.5) { Spacer(minLength: 0); line(18); line(18); line(11) }
                    .padding(6).frame(width: 31, height: 38, alignment: .bottomLeading).background(paper, in: Page())
                Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: 10, y: 10)); $0.addLine(to: CGPoint(x: 0, y: 10)); $0.closeSubpath() }.fill(orange).frame(width: 10, height: 10)
            }
            .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
        case .todo:
            card {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(0..<3, id: \.self) { i in
                        HStack(spacing: 5) {
                            ZStack {
                                Circle().fill(i < 2 ? green : .clear); Circle().strokeBorder(i < 2 ? green : grey, lineWidth: 1.2)
                                if i < 2 { Image(systemName: "checkmark").font(.system(size: 4.5, weight: .black)).foregroundStyle(.white) }
                            }
                            .frame(width: 7.5, height: 7.5)
                            line([24, 18, 21][i])
                        }
                    }
                }
            }
        case .table:
            card {
                VStack(spacing: 0) {
                    blue.frame(height: 10)
                    ForEach(0..<3, id: \.self) { i in Color.clear.overlay(alignment: .top) { if i > 0 { grey.opacity(0.7).frame(height: 1) } } }
                }
                .overlay { HStack(spacing: 0) { ForEach(0..<3, id: \.self) { i in Color.clear.overlay(alignment: .leading) { if i > 0 { grey.opacity(0.7).frame(width: 1) } } } } }
            }
        case .column:
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 1).fill(.primary.opacity(0.45)).frame(width: 14, height: 2.5)
                box(yellow); box(pink)
            }
            .padding(4).frame(width: 32, height: 38).background(.primary.opacity(0.14), in: .rect(cornerRadius: 5, style: .continuous))
        case .section:
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(blue.opacity(0.22)).strokeBorder(blue, lineWidth: 1.5)
                HStack(spacing: 5) { box(yellow).frame(width: 13, height: 13); box(orange).frame(width: 13, height: 13) }.offset(y: 4)
                RoundedRectangle(cornerRadius: 1).fill(blue).frame(width: 15, height: 2.5).offset(x: -12, y: -12)
            }
        case .easel:
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.primary.opacity(0.22)).frame(width: 40, height: 28).offset(x: 5, y: -5)
                card {
                    ZStack {
                        box(yellow).frame(width: 12, height: 10).offset(x: -10, y: -4)
                        Circle().fill(pink).frame(width: 10, height: 10).offset(x: 11, y: 4)
                        Path { $0.move(to: CGPoint(x: 17, y: 11)); $0.addLine(to: CGPoint(x: 26, y: 16)) }.stroke(Color(white: 0.5), style: StrokeStyle(lineWidth: 1.3, lineCap: .round)).frame(width: 40, height: 28)
                    }
                }
                .frame(width: 42, height: 30).offset(x: -4, y: 4)
            }
        }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content().frame(maxWidth: .infinity, maxHeight: .infinity).background(paper).clipShape(.rect(cornerRadius: 5, style: .continuous))
            .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
    }
    private func box(_ c: Color) -> some View { RoundedRectangle(cornerRadius: 2, style: .continuous).fill(c) }
    private func line(_ w: CGFloat) -> some View { RoundedRectangle(cornerRadius: 1).fill(grey).frame(width: w, height: 2.5) }

    private struct Mountain: Shape {
        func path(in r: CGRect) -> Path {
            Path { p in
                p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.width * 0.34, y: r.height * 0.15)); p.addLine(to: CGPoint(x: r.width * 0.56, y: r.height * 0.65))
                p.addLine(to: CGPoint(x: r.width * 0.7, y: r.height * 0.42)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.closeSubpath()
            }
        }
    }
    /// A sheet with its corner cut for the fold.
    private struct Page: Shape {
        func path(in r: CGRect) -> Path {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 3)); p.addArc(tangent1End: .zero, tangent2End: CGPoint(x: 3, y: 0), radius: 3)
                p.addLine(to: CGPoint(x: r.maxX - 10, y: 0)); p.addLine(to: CGPoint(x: r.maxX, y: 10))
                p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: 0, y: r.maxY), radius: 3)
                p.addArc(tangent1End: CGPoint(x: 0, y: r.maxY), tangent2End: .zero, radius: 3); p.closeSubpath()
            }
        }
    }
}
