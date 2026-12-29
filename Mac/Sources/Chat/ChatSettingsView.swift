import SwiftUI

/// Chat's page in the Library, under its switch: which AI answers, connected apps, skills and scheduled questions.
struct ChatLibrarySettings: View {
    @Environment(Library.self) private var library

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { ChatSettings.shared.allowsServices }, set: { AIFeature.services.set($0, in: library) })) {
                    Text(AIFeature.services.title)
                    Text(AIFeature.services.detail).font(.caption)
                }
            }
            ChatSettingsSections()
        }
        .formStyle(.grouped)
    }
}

/// Apple's model, and the user's own services.
struct ChatSettingsSections: View {
    var showsLocalModels = false
    var body: some View {
        Group {
            Section {
                LabeledContent {
                    Text(AppleChat.problem == nil ? String(localized: "Ready") : String(localized: "Not available"))
                } label: {
                    HStack(spacing: 8) {
                        if let logo = ChatLogos.shared.image(.apple, size: 18) { Image(nsImage: logo) }
                        Text("Apple Intelligence")
                    }
                }
            } header: {
                Text("Chat")
            } footer: {
                Text(AppleChat.problem ?? String(localized: "Free and private: it runs on this Mac, and nothing you ask leaves it. It’s a small model, so it reads long pages in part."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if ChatSettings.shared.allowsServices {
                Section {
                    ForEach(ChatService.connectable) { ChatServiceRow(service: $0) }
                } header: {
                    Text("Your own chat services")
                } footer: {
                    Text("Uses an API key from your account with each company. They bill you for what you use, and a normal Claude, ChatGPT, Gemini or Mistral subscription usually doesn’t cover it. Your key stays in this Mac’s keychain. When you ask something, your question, the conversation, the page’s text and any documents you added go straight to that company. Pages in private tabs never do.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            LocalModelsSection(isOpen: showsLocalModels)
            ChatExtrasSections()
        }
    }
}

/// Models on this Mac, folded shut until you want them.
private struct LocalModelsSection: View {
    @State var isOpen = false

    var body: some View {
        let added = ChatService.locals.filter { ChatSettings.shared.models[$0] != nil }
        Section {
            DisclosureGroup(isExpanded: $isOpen) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(ChatService.locals) { service in
                        LocalModelRow(service: service)
                        Divider()
                    }
                    Text("Start the server in the app first. Then what you ask stays on this Mac, private tabs included.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 16)
                .padding(.bottom, 6)
            } label: {
                HStack {
                    Text("Models on your computer")
                    Spacer()
                    if !isOpen {
                        if added.isEmpty {
                            HStack(spacing: 5) { ForEach(ChatService.locals.filter { $0.site != nil }) { ServiceIcon(service: $0) } }.accessibilityHidden(true)
                        } else {
                            Text(added.map(\.title).joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .contentShape(.rect)
                .onTapGesture { withAnimation(Motion.snappy) { isOpen.toggle() } }
            }
        }
    }
}

private struct ChatServiceRow: View {
    let service: ChatService
    @State private var isAdding = false
    @State private var key = ""
    @State private var problem: String?
    @State private var isChecking = false
    @State private var confirmsRemoval = false
    @FocusState private var focused: Bool

    private var settings: ChatSettings { .shared }
    private var isConnected: Bool { settings.models[service] != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ServiceIcon(service: service)
                Text(service.title)
                Spacer()
                if isConnected {
                    Text("Added").foregroundStyle(.secondary)
                    Button("Remove…") { confirmsRemoval = true }
                } else if !isAdding {
                    Button("Add…") { isAdding = true; focused = true }
                }
            }
            if isAdding, !isConnected {
                HStack(spacing: 8) {
                    SecureField("API key", text: $key, prompt: Text("Paste your API key"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .onSubmit(add)
                    Button("Cancel") { close() }
                    Button(action: add) {
                        ZStack {
                            Text("Add").opacity(isChecking ? 0 : 1)
                            if isChecking { ProgressView().controlSize(.mini) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(key.isEmpty || isChecking)
                }
                if let page = service.keyPage {
                    Link("Get a key from \(service.company)", destination: page).font(.caption)
                }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog("Remove \(service.title)?", isPresented: $confirmsRemoval) {
            Button("Remove Key", role: .destructive) {
                do { try settings.disconnect(service); problem = nil } catch { problem = error.localizedDescription }
            }
        } message: {
            Text("This deletes the key from this Mac’s keychain. It still works at \(service.company) until you delete it there.")
        }
    }

    private func add() {
        guard !key.isEmpty, !isChecking else { return }
        isChecking = true
        problem = nil
        Task {
            do {
                try await settings.connect(service, key: key)
                close()
            } catch {
                problem = error.localizedDescription
            }
            isChecking = false
        }
    }

    private func close() { isAdding = false; key = ""; problem = nil }
}

/// A service's logo in a settings row: Browsa's own copy when it has one, or its website's icon.
struct ServiceIcon: View {
    let service: ChatService
    var body: some View {
        if service == .llamaCpp, let site = service.site {
            // Its logo is a black shape with nothing behind it, lost on a dark window.
            FaviconView(url: site, size: 14).frame(width: 18, height: 18).background(.white, in: .rect(cornerRadius: 4.5, style: .continuous))
        } else if let logo = ChatLogos.shared.image(service, size: 18) {
            Image(nsImage: logo)
        } else if let site = service.site {
            FaviconView(url: site, size: 18)
        } else {
            Image(systemName: "server.rack").frame(width: 18)
        }
    }
}
