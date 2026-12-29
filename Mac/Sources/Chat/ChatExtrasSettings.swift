import BrowserCore
import ChatKit
import SwiftUI
import UniformTypeIdentifiers

typealias ChatKitSchedule = ChatSchedule

/// Models on your own computer, on Chat's page in the Library.
struct LocalModelRow: View {
    let service: ChatService
    @State private var isAdding = false
    @State private var address = ""
    @State private var key = ""
    @State private var problem: String?
    @State private var isChecking = false
    private var settings: ChatSettings { .shared }

    var body: some View {
        let models = settings.models[service]
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ServiceIcon(service: service)
                Text(service.title)
                Spacer()
                if let models {
                    Text(models.count == 1 ? String(localized: "1 model") : String(localized: "\(models.count) models")).foregroundStyle(.secondary)
                    Button("Remove") { do { try settings.disconnect(service) } catch { problem = error.localizedDescription } }
                } else if !isAdding {
                    Button("Add…") { address = service.local?.defaultAddress ?? ""; isAdding = true }
                }
            }
            if isAdding, models == nil {
                TextField("Address", text: $address, prompt: Text(verbatim: "http://127.0.0.1:1234"))
                SecureField("API key", text: $key, prompt: Text("Only if you set one there"))
                HStack {
                    Spacer()
                    Button("Cancel") { isAdding = false; key = ""; problem = nil }
                    Button(isChecking ? String(localized: "Looking…") : String(localized: "Add"), action: add).buttonStyle(.borderedProminent).disabled(isChecking || address.isEmpty)
                }
            }
            if let problem { SettingsProblem(problem) }
        }
    }

    private func add() {
        isChecking = true; problem = nil
        Task {
            do { try await settings.connect(service, address: address, key: key); isAdding = false; key = "" } catch { problem = error.localizedDescription }
            isChecking = false
        }
    }
}

struct SettingsProblem: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
    }
}

struct ChatExtrasSections: View {
    var body: some View {
        Section {
            ForEach(Connectors.shared.list) { ConnectorRow(connector: $0) }
            ConnectorAddRow()
        } header: { Text("Connected apps") } footer: {
            Text("Lets Chat look things up and do things there as you. It asks before it changes anything, unless you said always. What it reads goes to the AI you picked.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            ForEach(ChatSkills.shared.skills) { ChatSkillRow(skill: $0) }
            ChatSkillAdd()
        } header: { Text("Skills") } footer: {
            Text("Instructions for a task you do often. Type / in Chat to use one, or let the AI pick it. They’re the same SKILL.md files other AI apps use.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            ForEach(ChatTasks.shared.tasks) { ChatTaskRow(task: $0) }
            ChatTaskAdd()
        } header: { Text("Scheduled tasks") } footer: {
            Text("Run while Browsa is open, with the AI picked in Chat.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A connected app. The others stay out of the way, behind the button under these.
private struct ConnectorRow: View {
    let connector: Connector
    @State private var signsIn = false

    var body: some View {
        let offer = ConnectorOffer.all.first { $0.address == connector.address }
        HStack(spacing: 8) {
            if let offer { OfferIcon(offer: offer) } else { FaviconView(url: connector.address, size: 18) }
            Text(connector.name)
            Spacer()
            ConnectorControls(connector: connector)
            if connector.needsSignIn { Button("Sign In…") { signsIn = true } }
        }
        .sheet(isPresented: $signsIn) { ConnectorPicker(choice: offer.map { .offer($0) } ?? .other(connector)) }
    }
}

private struct ConnectorAddRow: View {
    @State private var isPicking = false
    @State private var choice: ConnectorPicker.Choice?

    var body: some View {
        HStack(spacing: 6) {
            if Connectors.shared.list.isEmpty {
                ForEach(ConnectorOffer.all.filter { ["linear", "figma", "gmail", "slack"].contains($0.id) }) { OfferIcon(offer: $0) }
                    .accessibilityHidden(true)
                Text("and more").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Connect an App") { isPicking = true }
                .popover(isPresented: $isPicking, arrowEdge: .bottom) {
                    ConnectorList { picked in
                        isPicking = false
                        // The sheet waits until the popover has gone.
                        DispatchQueue.main.async { choice = picked }
                    }
                }
        }
        .sheet(item: $choice) { ConnectorPicker(choice: $0) }
    }
}

/// The apps to pick from: the ones you only sign in to first, then the ones that take a key or an app of your own.
struct ConnectorList: View {
    let pick: (ConnectorPicker.Choice) -> Void

    var body: some View {
        let left = ConnectorOffer.all.filter { Connectors.shared.has($0) == nil }
        let easy = left.filter { if case .signIn = $0.way { true } else { false } }
        let rest = left.filter { o in !easy.contains { $0.id == o.id } }
        VStack(alignment: .leading, spacing: 0) {
            if !easy.isEmpty { rows(easy) }
            if !rest.isEmpty {
                if !easy.isEmpty { line }
                Text("Need a key from the app").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 5)
                rows(rest)
            }
            line
            ConnectorListRow(title: String(localized: "Another App")) { Image(systemName: "plus.circle").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary) } action: { pick(.other(nil)) }
        }
        .padding(6)
        .frame(width: 356)
    }

    private var line: some View { Divider().padding(.horizontal, 8).padding(.vertical, 5) }

    private func rows(_ offers: [ConnectorOffer]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 2), GridItem(.flexible(), spacing: 0)], spacing: 1) {
            ForEach(offers) { o in ConnectorListRow(title: o.name) { OfferIcon(offer: o) } action: { pick(.offer(o)) } }
        }
    }
}

private struct ConnectorListRow<Icon: View>: View {
    let title: String
    @ViewBuilder let icon: Icon
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon.frame(width: 22)
                Text(title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 32)
            // Concentric with the popover, like the + panel's rows.
            .background(.primary.opacity(hovering ? 0.08 : 0), in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// An app's own icon. GitHub's and Netlify's are dark shapes with nothing behind them, so in a dark window they get white.
struct OfferIcon: View {
    let offer: ConnectorOffer
    var size: CGFloat = 18
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if ["github", "netlify"].contains(offer.id), scheme == .dark {
            FaviconView(url: offer.site, size: size * (offer.id == "github" ? 0.9 : 0.8)).frame(width: size, height: size).background(.white, in: .circle)
        } else {
            FaviconView(url: offer.site, size: size)
        }
    }
}

/// Connects one app: signing in, a key, or an app of the user's own.
struct ConnectorPicker: View {
    enum Choice: Identifiable {
        var id: String { switch self { case .offer(let o): o.id; case .other(let c): c?.id.uuidString ?? "other" } }
        case offer(ConnectorOffer)
        /// Any other app that speaks MCP; one that's there already signs in again.
        case other(Connector?)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(Library.self) private var library
    let choice: Choice
    @State private var first = ""
    @State private var second = ""
    @State private var name = ""
    @State private var address = ""
    @State private var problem: String?
    @State private var isBusy = false
    private var hub: Connectors { .shared }

    init(choice: Choice) {
        self.choice = choice
        if case .other(let c?) = choice { _name = State(initialValue: c.name); _address = State(initialValue: c.address.absoluteString) }
    }

    var body: some View {
        step(choice)
            .frame(width: 380)
            .onDisappear { if isBusy { hub.cancelSignIn() } }
    }

    private func step(_ choice: Choice) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 10) {
                if case .offer(let o) = choice { OfferIcon(offer: o, size: 36) } else { Image(systemName: "app.connected.to.app.below.fill").font(.system(size: 26)).foregroundStyle(.secondary) }
                Text(title(choice)).font(.headline)
                Text(about(choice)).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)

            Group {
                switch choice {
                case .offer(let o):
                    switch o.way {
                    case .signIn: EmptyView()
                    case .token(let label, let page):
                        SecureField(label, text: $first, prompt: Text(label))
                        Link("Make one at \(o.name)", destination: page).font(.callout)
                    case .ownApp(let page):
                        LabeledContent("Return address") { Text(verbatim: "http://127.0.0.1:47853/callback").font(.system(.callout, design: .monospaced)).textSelection(.enabled) }.font(.callout)
                        TextField("Client ID", text: $first, prompt: Text("Client ID"))
                        SecureField("Client secret", text: $second, prompt: Text("Client secret, if it has one"))
                        Link("Register an app at \(o.name)", destination: page).font(.callout)
                    }
                case .other:
                    TextField("Name", text: $name, prompt: Text("Name"))
                    TextField("MCP address", text: $address, prompt: Text(verbatim: "https://example.com/mcp"))
                    SecureField("Key", text: $first, prompt: Text("Key, or leave empty to sign in on its page"))
                }
            }
            .labelsHidden().textFieldStyle(.roundedBorder).disabled(isBusy)

            if let problem { SettingsProblem(problem) }

            HStack {
                Spacer()
                if isBusy { ProgressView().controlSize(.small) }
                Button("Cancel") { stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Connect", action: connect).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!isReady || isBusy || hub.signingIn != nil)
            }
        }
        .padding(20)
    }

    private func title(_ c: Choice) -> String {
        switch c { case .offer(let o): String(localized: "Connect \(o.name)"); case .other: String(localized: "Connect Another App") }
    }
    private func about(_ c: Choice) -> String {
        if isBusy, hub.signingIn != nil { return String(localized: "Sign in on the page that opened in Browsa.") }
        guard case .offer(let o) = c else { return String(localized: "Any app with an MCP address.") }
        return switch o.way {
        case .signIn: String(localized: "You sign in on \(o.name)’s own page. Chat asks before it changes anything there.")
        case .token: String(localized: "Paste a key you made there. It stays in this Mac’s keychain.")
        case .ownApp: String(localized: "\(o.name) only lets in apps registered with it, and Browsa isn’t one yet. Register your own there with this return address, then paste its details.")
        }
    }

    private var isReady: Bool {
        switch choice {
        case .offer(let o): if case .signIn = o.way { true } else { !first.isEmpty }
        case .other: !name.isEmpty && !address.isEmpty
        }
    }

    private func stop() {
        if isBusy { hub.cancelSignIn() }
        (first, second, problem) = ("", "", nil)
    }

    private func connect() {
        guard let browser = library.activeWindow else { problem = String(localized: "Open a Browsa window first."); return }
        var called = name, at: URL?, token: String?, own: ConnectorSignIn.Client?
        switch choice {
        case .offer(let o):
            (called, at) = (o.name, o.address)
            switch o.way {
            case .signIn: break
            case .token: token = first.trimmingCharacters(in: .whitespacesAndNewlines)
            case .ownApp:
                own = .init(id: first.trimmingCharacters(in: .whitespacesAndNewlines), secret: second.isEmpty ? nil : second.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        case .other:
            at = URL(string: address.trimmingCharacters(in: .whitespaces))
            token = first.isEmpty ? nil : first
        }
        guard let at, at.host() != nil else { problem = String(localized: "That address isn’t valid."); return }
        problem = nil
        isBusy = true
        Task {
            do {
                try await hub.connect(name: called, address: at, token: token, own: own, in: browser)
                isBusy = false
                dismiss()
            } catch {
                isBusy = false
                problem = error.localizedDescription
            }
        }
    }
}

private struct ConnectorControls: View {
    let connector: Connector
    var body: some View {
        Text(connector.needsSignIn ? String(localized: "Signed out") : connector.tools.count == 1 ? String(localized: "1 tool") : String(localized: "\(connector.tools.count) tools")).foregroundStyle(.secondary)
        Menu {
            if !connector.allowed.isEmpty { Button("Ask Before Changes Again") { Connectors.shared.forgetAllowed(connector.id) } }
            Button("Disconnect", role: .destructive) { Connectors.shared.remove(connector.id) }
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("\(connector.name) options")
        Toggle(connector.name, isOn: Binding(get: { connector.isOn }, set: { Connectors.shared.setOn(connector.id, $0) })).labelsHidden()
    }
}

private struct ChatSkillRow: View {
    let skill: ChatSkill
    @State private var isEditing = false
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("/" + skill.name)
                if !skill.about.isEmpty { Text(skill.about).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer()
            Button("Edit…") { isEditing = true }
            Button("Remove") { ChatSkills.shared.remove(skill.name) }.help("Moves it to the Bin")
        }
        .sheet(isPresented: $isEditing) { ChatSkillEditor(old: skill) }
    }
}

private struct ChatSkillAdd: View {
    @State private var isWriting = false
    @State private var isPicking = false
    @State private var problem: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("New Skill…") { isWriting = true }
                Button("Add SKILL.md…") { isPicking = true }
            }
            if let problem { SettingsProblem(problem) }
        }
        .sheet(isPresented: $isWriting) { ChatSkillEditor(old: nil) }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.text, UTType(filenameExtension: "md") ?? .plainText]) { r in
            problem = nil
            do { try ChatSkills.shared.add(r.get()) } catch { problem = error.localizedDescription }
        }
    }
}

private struct ChatSkillEditor: View {
    let old: ChatSkill?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var about = ""
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(old == nil ? String(localized: "New Skill") : String(localized: "Edit Skill")).font(.headline)
            TextField("Name", text: $name, prompt: Text("weekly-report"))
            TextField("When to use it", text: $about, prompt: Text("Writes my Friday report from my notes"))
            TextEditor(text: $text).font(.system(size: 12)).scrollContentBackground(.hidden).padding(6)
                .frame(minHeight: 180).panelField(focused: false, cornerRadius: 8).accessibilityLabel("Instructions")
            if let problem { SettingsProblem(problem) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(ChatSkill.slug(name).isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20).frame(width: 460)
        .onAppear { if let old { name = old.name; about = old.about; text = old.instructions } }
    }

    private func save() {
        let new = ChatSkill(name: ChatSkill.slug(name), about: about, instructions: text.trimmingCharacters(in: .whitespacesAndNewlines))
        if new.name != old?.name, ChatSkills.shared.skills.contains(where: { $0.name == new.name }) { problem = String(localized: "There’s already a skill with that name."); return }
        do { try ChatSkills.shared.save(new, replacing: old?.name); dismiss() } catch { problem = error.localizedDescription }
    }
}

private struct ChatTaskRow: View {
    let task: ChatTask
    @Environment(Library.self) private var library
    @State private var isEditing = false
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).lineLimit(1)
                Text(ChatTasks.shared.running.contains(task.id) ? String(localized: "Running now") : task.when).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Run Now") { ChatTasks.shared.run(task) }
                if let chat = task.chat { Button("Show Last Answer") { library.activeWindow?.openChat(chat) } }
                Button("Edit…") { isEditing = true }
                Divider()
                Button("Remove", role: .destructive) { ChatTasks.shared.remove(task.id) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Task options")
            Toggle(task.title, isOn: Binding(get: { task.isOn }, set: { var t = task; t.isOn = $0; t.last = .now; ChatTasks.shared.save(t) })).labelsHidden()
        }
        .popover(isPresented: $isEditing) { ChatTaskEditor(task: task) { isEditing = false } }
    }
}

private struct ChatTaskAdd: View {
    @State private var isAdding = false
    var body: some View {
        Button("New Task…") { isAdding = true }.popover(isPresented: $isAdding) { ChatTaskEditor { isAdding = false } }
    }
}
