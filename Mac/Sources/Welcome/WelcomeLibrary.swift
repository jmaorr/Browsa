import SwiftUI

// The "Unlock more with Library" card: the few things that are off to begin with, each with a real switch, and AI last,
// for whoever wants it. Turning one on may ask one question (WelcomeQuestions.swift). The rest is behind Show All.
// The card ticks when something is turned on, or with That's All I Need: nobody has to add anything, or use AI.

/// The left of the Library card: a line, and a way past.
struct LibraryLead: View {
    let done: Bool
    let complete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TryBadge(kind: .choose, done: done).environment(\.colorScheme, .light)
            Text(done ? String(localized: "You're set up. There's more in the Library whenever you want it.")
                      : String(localized: "Browsa is ready as it is. Add something only if you want it."))
                .font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if !done {
                Button("That’s All I Need", action: complete)
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
                    .padding(.top, 4)
            }
        }
    }
}

struct AddOnsPanel: View {
    @Binding var showsAll: Bool
    let complete: () -> Void
    @Environment(Browser.self) private var browser
    /// The one just turned on: only that one shows its question.
    @State private var asking: String?
    @State private var debug = WelcomeDebug.shared

    private var groups: [(title: String?, plugins: [PluginInfo])] {
        let few = ["notes", "radar"]
        let agents = ["agents"]
        let first: [PluginInfo] = [
            // Meetings
            .meetings,
        ] + few.compactMap(LibraryCatalog.plugin)
        let last = (title: String?.some(String(localized: "If you use coding agents")), plugins: agents.compactMap(LibraryCatalog.plugin))
        guard showsAll else { return [(nil, first), last] }
        return [(nil, first + LibraryCatalog.toolPlugins.filter { !(few + agents).contains($0.id) }),
                (String(localized: "Privacy and Performance"), LibraryCatalog.privacyPlugins), last]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(groups, id: \.title) { group in
                        VStack(alignment: .leading, spacing: 0) {
                            if let title = group.title {
                                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.bottom, 2)
                            }
                            ForEach(Array(group.plugins.enumerated()), id: \.element.id) { i, p in
                                if i > 0 { Divider() }
                                row(p, seed: i)
                            }
                        }
                    }
                }
                .padding(.trailing, showsAll ? 14 : 0)
            }
            .scrollBounceBehavior(.basedOnSize)
            HStack {
                Button(showsAll ? "Show Less" : "Show All") { withAnimation(.smooth(duration: 0.3)) { showsAll.toggle() } }
                Spacer()
                Button("Open the Library", systemImage: "square.grid.2x2") {
                    browser.openLibrary()
                    complete()
                }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background.opacity(0.7), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .padding(.vertical, 20)
        .padding(.trailing, 20)
        .onChange(of: debug.act?.id) {
            guard let act = debug.act, act.stop == .library, let id = act.choice else { return }
            set(id, on: !LibraryActions.isOn(id, in: browser))
        }
    }

    private func row(_ p: PluginInfo, seed: Int) -> some View {
        let on = LibraryActions.isOn(p.id, in: browser)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                PluginIcon(symbol: p.symbol, tint: p.tint, seed: seed, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.title).font(.system(size: 12.5, weight: .medium))
                    Text(p.blurb).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Toggle(p.title, isOn: Binding(get: { on }, set: { set(p.id, on: $0) }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            .padding(.vertical, 7)
            if on, asking == p.id { AddOnQuestion(id: p.id) }
        }
    }

    private func set(_ id: String, on: Bool) {
        withAnimation(.smooth(duration: 0.3)) {
            LibraryActions.set(id, on: on, in: browser)
            asking = on && AddOnQuestion.has(id) ? id : nil
        }
        if on { complete() }
    }
}
