import AppKit
import SwiftUI

/// Where a link to an email address opens: the Mac's own choice of mail app, another app, or a mail website.
enum EmailLinks {
    static let key = "emailLinksOpenIn"
    /// The address of a website of your own, with %s where the email goes.
    static let siteKey = "emailLinksSite"

    /// Stored as "" (the Mac's choice), "app:com.apple.mail", "site:gmail" or "site:other".
    static var choice: String { UserDefaults.standard.string(forKey: key) ?? "" }

    enum Site: String, CaseIterable, Identifiable {
        case gmail, outlook, office, yahoo, fastmail, proton
        var id: String { rawValue }

        var name: String {
            switch self {
            case .gmail: "Gmail"
            case .outlook: "Outlook"
            case .office: "Outlook (Microsoft 365)"
            case .yahoo: "Yahoo Mail"
            case .fastmail: "Fastmail"
            case .proton: "Proton Mail"
            }
        }

        /// A new message on the site, filled in with what the link says.
        func compose(_ link: URL) -> URL? {
            switch self {
            case .gmail: EmailLinks.fill("https://mail.google.com/mail/?extsrc=mailto&url=%s", with: link)
            case .proton: EmailLinks.fill("https://mail.proton.me/inbox/#mailto=%s", with: link)
            case .outlook: EmailLinks.parts("https://outlook.live.com/mail/0/deeplink/compose", link)
            case .office: EmailLinks.parts("https://outlook.office.com/mail/deeplink/compose", link)
            case .yahoo: EmailLinks.parts("https://compose.mail.yahoo.com/", link)
            case .fastmail: EmailLinks.parts("https://app.fastmail.com/mail/compose", link)
            }
        }
    }

    /// The page to open for an email link, or nil when an app takes it.
    static func page(for link: URL) -> URL? {
        guard choice.hasPrefix("site:") else { return nil }
        if let site = Site(rawValue: String(choice.dropFirst(5))) { return site.compose(link) }
        return fill(UserDefaults.standard.string(forKey: siteKey) ?? "", with: link)
    }

    /// The app you picked, if it's still on this Mac.
    static var app: URL? {
        choice.hasPrefix("app:") ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: String(choice.dropFirst(4))) : nil
    }

    static func openInApp(_ link: URL) {
        if let app { NSWorkspace.shared.open([link], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) } else { NSWorkspace.shared.open(link) }
    }

    /// The whole link in place of %s, as sites register for it ("https://mail.google.com/mail/?extsrc=mailto&url=%s").
    static func fill(_ template: String, with link: URL) -> URL? {
        guard template.contains("%s"), let value = link.absoluteString.addingPercentEncoding(withAllowedCharacters: unreserved),
              let url = URL(string: template.replacingOccurrences(of: "%s", with: value)), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else { return nil }
        return url
    }

    /// The link's own fields, one by one: to, cc, bcc, subject and body, and nothing else a page may have put in it.
    static func parts(_ base: String, _ link: URL) -> URL? {
        let text = link.absoluteString.dropFirst("mailto:".count)
        let halves = text.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var fields: [(String, String)] = [("to", String(halves.first ?? "").removingPercentEncoding ?? "")]
        for pair in (halves.count > 1 ? halves[1] : "").split(separator: "&") {
            let p = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            // In an email link a plus is a plus, not a space.
            guard p.count == 2, let value = String(p[1]).removingPercentEncoding else { continue }
            let name = p[0].lowercased()
            if name == "to", !fields[0].1.isEmpty { fields[0].1 += "," + value } else if name == "to" { fields[0].1 = value }
            else if ["cc", "bcc", "subject", "body"].contains(name) { fields.append((name, value)) }
        }
        let query = fields.filter { !$0.1.isEmpty }.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")" }.joined(separator: "&")
        return URL(string: base + (query.isEmpty ? "" : "?" + query))
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

/// Settings, General, Links: where email links open.
struct EmailLinksRow: View {
    @AppStorage(EmailLinks.key) private var choice = ""
    @AppStorage(EmailLinks.siteKey) private var site = ""
    @State private var apps: [(id: String, name: String, icon: NSImage)] = []
    @State private var usual = ""

    var body: some View {
        Picker("Open email links in", selection: $choice) {
            Text(usual.isEmpty ? String(localized: "Default Mail App") : String(localized: "Default Mail App (\(usual))")).tag("")
            if !apps.isEmpty {
                Section("Apps") {
                    ForEach(apps, id: \.id) { app in
                        Label { Text(verbatim: app.name) } icon: { Image(nsImage: app.icon) }.tag("app:" + app.id)
                    }
                }
            }
            Section("Websites") {
                ForEach(EmailLinks.Site.allCases) { s in Text(verbatim: s.name).tag("site:" + s.rawValue) }
                Text("Another Website").tag("site:other")
            }
        }
        .onAppear(perform: look)
        if choice == "site:other" {
            LabeledContent {
                TextField("Address", text: $site, prompt: Text(verbatim: "https://mail.example.com/compose?url=%s"))
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: 300)
            } label: {
                Text("Address")
                if !site.isEmpty, EmailLinks.fill(site, with: URL(string: "mailto:a@b.c")!) == nil {
                    Text("A web address with %s where the email goes")
                }
            }
        }
    }

    private func look() {
        let link = URL(string: "mailto:")!, own = Bundle.main.bundleIdentifier
        func name(_ url: URL) -> String { FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }
        usual = NSWorkspace.shared.urlForApplication(toOpen: link).map(name) ?? ""
        var seen: Set<String> = []
        apps = NSWorkspace.shared.urlsForApplications(toOpen: link).compactMap { url in
            guard let id = Bundle(url: url)?.bundleIdentifier, id != own, seen.insert(id).inserted else { return nil }
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            return (id, name(url), icon)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // An app that has since gone leaves its row empty: back to the Mac's own choice.
        if choice.hasPrefix("app:"), !apps.contains(where: { "app:" + $0.id == choice }) { choice = "" }
    }
}
