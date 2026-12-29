import SwiftUI
import AppKit
import WebKit
import BrowserCore

struct InstallAppRequest: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    weak var web: WKWebView?
}

extension Browser {
    /// File › Install Page as App…
    func installCurrentPageAsApp() {
        guard let tab = currentTab, !tab.isPrivate, let url = tab.url, WebApps.canInstall(url) else { return }
        installingApp = InstallAppRequest(url: url, title: tab.displayTitle,
                                          web: library.existingController(for: tab)?.page.view as? WKWebView)
    }
}

/// Asks for the app's name, then makes it.
struct InstallAppSheet: View {
    let request: InstallAppRequest
    @Environment(\.dismiss) private var dismiss
    @State private var details: WebAppDetails?
    @State private var name = ""
    @State private var isInstalling = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Group {
                    if let details { Image(nsImage: WebAppIcon.tile(from: details.icon, name: trimmed, side: 72)) } else { ProgressView() }
                }
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Install Page as App").font(.headline)
                    Text("\(request.url.host() ?? String(localized: "This site")) gets its own window, Dock icon and place in ⌘-Tab. Links to other sites open back here.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(install)
                .disabled(details == nil)
            Text("You’ll sign in again in the app: it keeps its own sign-ins. Your extensions, Boosts and ad blocking don’t run there.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Install", action: install)
                    .keyboardShortcut(.defaultAction)
                    .disabled(details == nil || trimmed.isEmpty || isInstalling)
            }
        }
        .padding(20)
        .frame(width: 420)
        .task {
            let found = await WebAppDetails.read(from: request.web, url: request.url, title: request.title)
            details = found
            name = found.name
            focused = true
        }
    }

    private func install() {
        guard let details, !trimmed.isEmpty, !isInstalling else { return }
        isInstalling = true
        problem = nil
        Task {
            do {
                let app = try await WebApps.shared.install(name: trimmed, start: details.start, icon: details.icon)
                dismiss()
                WebApps.shared.open(app)
            } catch {
                problem = error.localizedDescription
            }
            isInstalling = false
        }
    }
}

/// Settings › General › Apps…: the sites installed as apps, to open or remove.
struct WebAppList: View {
    @Environment(\.dismiss) private var dismiss
    @State private var removing: WebApps.Installed?
    @State private var problem: String?
    private var apps: WebApps { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Websites as Apps").font(.headline)
            if apps.installed.isEmpty {
                ContentUnavailableView("No Apps Yet", systemImage: "square.and.arrow.down",
                                       description: Text("Open a site and choose File › Install Page as App…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(apps.installed) { app in
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.location.path)).resizable().frame(width: 32, height: 32)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name)
                            Text(app.start.host() ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open") { apps.open(app) }
                        Button("Remove…") { removing = app }
                    }
                    .padding(.vertical, 3)
                }
                .listStyle(.bordered)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 340)
        .onAppear { apps.refresh() }
        .confirmationDialog("Remove “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { app in
            Button("Move to Trash", role: .destructive) {
                Task {
                    do { try await apps.remove(app); problem = nil } catch { problem = error.localizedDescription }
                }
            }
        } message: { _ in
            Text("The app quits and goes to the Trash.")
        }
    }
}
