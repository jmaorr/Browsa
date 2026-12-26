import SwiftUI
import UniformTypeIdentifiers

/// The question that waits for a yes, above the box.
struct ChatApprovalCard: View {
    let approval: ChatApproval
    let session: ChatSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: approval.symbol).foregroundStyle(.secondary)
                Text(approval.title).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            }
            if let detail = approval.detail, !detail.isEmpty {
                ScrollView { Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 140).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Button("Don’t Allow") { session.answer(.no) }
                Spacer(minLength: 0)
                if let always = approval.always { Button(always) { session.answer(.always) } }
                Button("Allow") { session.answer(.once) }.buttonStyle(.glassProminent)
            }
            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
        }
        .padding(12)
        .panelCard(cornerRadius: 14)
        .padding(.horizontal, 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chat asks: \(approval.title)")
    }
}

/// What it did on the way to an answer. One line while it works; all of them on a click.
struct ChatSteps: View {
    let steps: [ChatStep]
    let isRunning: Bool
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.snappy) { isOpen.toggle() } } label: {
                HStack(spacing: 6) {
                    if isRunning, let last = steps.last { row(last) } else {
                        Text(steps.count == 1 ? String(localized: "1 step") : String(localized: "\(steps.count) steps"))
                    }
                    Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? String(localized: "Expanded") : String(localized: "Collapsed"))
            if isOpen { ForEach(steps) { row($0) } }
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
    }

    private func row(_ s: ChatStep) -> some View {
        HStack(spacing: 6) {
            Group {
                switch s.state {
                case .running: if isRunning { Image(systemName: s.symbol) } else { Image(systemName: "stop.circle") }
                case .done: Image(systemName: s.symbol)
                case .failed: Image(systemName: "exclamationmark.triangle")
                case .declined: Image(systemName: "hand.raised")
                }
            }
            .frame(width: 16)
            Text(s.state == .declined ? String(localized: "\(s.title): not allowed") : s.title).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// Questions waiting their turn. They can still be changed or taken out.
struct ChatQueueList: View {
    let session: ChatSession

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                PanelSectionTitle(session.isPaused ? String(localized: "Paused") : String(localized: "Up Next"))
                Spacer()
                if session.isPaused { Button("Go On") { session.isPaused = false }.buttonStyle(.plain).font(.caption.weight(.medium)) }
            }
            ForEach(session.queue) { q in
                HStack(spacing: 6) {
                    TextField("Question", text: Binding(get: { q.text }, set: { session.changeQueued(q.id, $0) }), axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 12)).lineLimit(1...3)
                    PanelIconButton(symbol: "xmark", help: String(localized: "Remove"), size: 9) { withAnimation(Motion.snappy) { session.unqueue(q.id) } }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .panelCard(cornerRadius: 12)
        .padding(.horizontal, 10)
    }
}

enum ChatPick: Identifiable {
    case mention(ChatMention), skill(String, String)
    var id: String { switch self { case .mention(let m): m.id.uuidString; case .skill(let n, _): n } }
}

/// The list over the box after "@" or "/". Return takes the first.
struct ChatPickList: View {
    let picks: [ChatPick]
    let take: (ChatPick) -> Void

    var body: some View {
        VStack(spacing: 1) {
            ForEach(Array(picks.enumerated()), id: \.element.id) { i, p in
                Button { take(p) } label: {
                    HStack(spacing: 8) {
                        switch p {
                        case .mention(let m):
                            Image(systemName: m.symbol).frame(width: 16).foregroundStyle(.secondary)
                            Text(m.title).lineLimit(1)
                            Spacer(minLength: 0)
                            if m.tabs.count > 1 { Text("\(m.tabs.count) tabs").foregroundStyle(.secondary) }
                        case .skill(let name, let about):
                            Image(systemName: "book").frame(width: 16).foregroundStyle(.secondary)
                            Text("/" + name).lineLimit(1)
                            Text(about).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                    .font(.system(size: 12)).padding(.horizontal, 6).frame(height: 26)
                    .background(.primary.opacity(i == 0 ? 0.08 : 0), in: .rect(cornerRadius: 7, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// The + in the box: what to bring into the question, and what the AI may use. A panel rather than a menu, so the
/// apps have their own icons and real switches, and it stays open while you flip a few.
struct ChatPlusMenu: View {
    @Environment(Browser.self) private var browser
    @Bindable var session: ChatSession
    var isWide = false
    let addFiles: () -> Void
    @State private var isOpen = false
    @State private var isPlanning = false
    @State private var showsSkills = false

    var body: some View {
        let side: CGFloat = isWide ? 32 : 24
        Button { showsSkills = false; isOpen.toggle() } label: {
            Image(systemName: "plus").font(.system(size: isWide ? 17 : 13, weight: .medium))
                .frame(width: side, height: side)
                .background(.primary.opacity(isOpen ? 0.1 : 0), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isOpen ? .primary : .secondary)
        .help("Add documents, tabs, skills or apps")
        .accessibilityLabel("Add")
        .popover(isPresented: $isOpen, arrowEdge: .top) { panel }
        .background { Color.clear.popover(isPresented: $isPlanning, arrowEdge: .top) { ChatTaskEditor(prompt: session.draft) { isPlanning = false } } }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 1) {
            if showsSkills { skills } else { main }
        }
        .padding(6)
        .frame(width: 240)
    }

    @ViewBuilder private var main: some View {
        PlusRow(symbol: "paperclip", title: String(localized: "Add Documents"), note: String(localized: "PDFs, Word files, text and code")) { leave(addFiles) }
        PlusRow(symbol: "at", title: String(localized: "Mention Tabs"), note: String(localized: "Ask about other open tabs or a folder")) {
            leave { session.draft += session.draft.isEmpty || session.draft.hasSuffix(" ") ? "@" : " @" }
        }
        if !ChatSkills.shared.skills.isEmpty {
            PlusRow(symbol: "book", title: String(localized: "Use a Skill"), note: String(localized: "Instructions for something you do often"), leads: true) { withAnimation(Motion.snappy) { showsSkills = true } }
        }
        PlusRow(symbol: "calendar.badge.clock", title: String(localized: "Schedule"), note: String(localized: "Ask this later, or every day")) { leave { isPlanning = true } }

        Divider().padding(.horizontal, 8).padding(.vertical, 5)

        PlusSwitch(title: String(localized: "Use Sites and Apps"), note: String(localized: "It asks before it changes anything"), isOn: $session.usesTools) {
            Image(systemName: "cursorarrow.motionlines").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
        }
        Group {
            ForEach(Connectors.shared.list) { c in
                PlusSwitch(title: c.name, isSignedOut: c.needsSignIn,
                           isOn: Binding(get: { c.isOn }, set: { Connectors.shared.setOn(c.id, $0) })) {
                    // Its website's icon; the address of its tools often has none.
                    FaviconView(url: ConnectorOffer.all.first { $0.address == c.address }?.site ?? c.address, size: 18)
                }
            }
        }
        .disabled(!session.usesTools).opacity(session.usesTools ? 1 : 0.45)
        PlusRow(symbol: "plus.circle", title: String(localized: "Connect Apps")) { leave { browser.library.openSettings(pane: "agents") } }
    }

    @ViewBuilder private var skills: some View {
        PlusRow(symbol: "chevron.backward", title: String(localized: "Skills")) { withAnimation(Motion.snappy) { showsSkills = false } }
        Divider().padding(.horizontal, 8).padding(.vertical, 5)
        ScrollView {
            VStack(spacing: 1) {
                ForEach(ChatSkills.shared.skills) { s in PlusRow(symbol: "book", title: s.name, note: s.about) { leave { session.draft = "/\(s.name) " } } }
            }
        }
        .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
    }

    private func leave(_ action: @escaping () -> Void) {
        isOpen = false
        // The next popover or window waits until this one has gone.
        DispatchQueue.main.async(execute: action)
    }
}

/// Something to do, in the + panel.
private struct PlusRow: View {
    let symbol: String, title: String
    /// Its tooltip.
    var note: String?
    /// Opens another list.
    var leads = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).frame(width: 22)
                Text(title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 0)
                if leads { Image(systemName: "chevron.forward").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 8).frame(height: 32)
            // Concentric with the popover: its 20 pt corners, less the 6 pt around the rows.
            .background(.primary.opacity(hovering ? 0.08 : 0), in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(note ?? "")
    }
}

/// Something the AI may use, in the + panel.
private struct PlusSwitch<Icon: View>: View {
    let title: String
    /// Its tooltip.
    var note: String?
    var isSignedOut = false
    @Binding var isOn: Bool
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 22)
            Text(title).font(.system(size: 13)).lineLimit(1)
            Spacer(minLength: 8)
            if isSignedOut { Text("Signed out").font(.system(size: 11)).foregroundStyle(.secondary) }
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
        .padding(.horizontal, 8).frame(height: 32)
        .help(note ?? "")
    }
}

/// Makes or changes a scheduled task.
struct ChatTaskEditor: View {
    var task: ChatTask?
    var prompt = ""
    let close: () -> Void
    private enum Repeats: String, CaseIterable { case once = "Once", daily = "Daily", weekly = "Weekly" }
    @State private var words = ""
    @State private var repeats = Repeats.daily
    @State private var date = Calendar.current.date(byAdding: .hour, value: 1, to: .now) ?? .now
    @State private var days: Set<Int> = [Calendar.current.component(.weekday, from: .now)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(task == nil ? String(localized: "Schedule a Task") : String(localized: "Change Task")).font(.headline)
            TextField("What should Chat do?", text: $words, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(3...6).padding(10).panelField(focused: false, cornerRadius: 10)
            Picker("Repeats", selection: $repeats) { ForEach(Repeats.allCases, id: \.self) { Text(String(localized: String.LocalizationValue($0.rawValue))) } }.pickerStyle(.segmented).labelsHidden()
            if repeats == .weekly {
                HStack(spacing: 4) {
                    ForEach(week, id: \.self) { d in
                        Toggle(Calendar.current.veryShortWeekdaySymbols[d - 1], isOn: Binding(get: { days.contains(d) }, set: { if $0 { days.insert(d) } else { days.remove(d) } }))
                            .toggleStyle(.button).accessibilityLabel(Calendar.current.weekdaySymbols[d - 1])
                    }
                }
            }
            DatePicker("At", selection: $date, displayedComponents: repeats == .once ? [.date, .hourAndMinute] : .hourAndMinute)
            Text("Runs while Browsa is open. One that was missed runs as soon as it can.").font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: close)
                Button("Save", action: save).buttonStyle(.borderedProminent).disabled(!canSave)
            }
        }
        .padding(16).frame(width: 300)
        .onAppear {
            words = task?.prompt ?? prompt
            func at(_ h: Int, _ m: Int) { date = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: .now) ?? .now }
            switch task?.schedule {
            case .once(let d): repeats = .once; date = d
            case .daily(let h, let m): repeats = .daily; at(h, m)
            case .weekly(let d, let h, let m): repeats = .weekly; days = d; at(h, m)
            case nil: break
            }
        }
    }

    private var week: [Int] { (0..<7).map { (Calendar.current.firstWeekday - 1 + $0) % 7 + 1 } }
    private var canSave: Bool {
        !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (repeats != .weekly || !days.isEmpty) && (repeats != .once || date > .now)
    }

    private func save() {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date), h = c.hour ?? 9, m = c.minute ?? 0
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let schedule: ChatKitSchedule = switch repeats {
        case .once: .once(date)
        case .daily: .daily(hour: h, minute: m)
        case .weekly: .weekly(days: days, hour: h, minute: m)
        }
        var t = task ?? ChatTask(title: "", prompt: text, schedule: schedule)
        t.title = String(text.split(separator: "\n").first?.prefix(60) ?? "Task")
        t.prompt = text; t.schedule = schedule; t.last = .now; t.isOn = true
        ChatTasks.shared.save(t)
        close()
    }
}
