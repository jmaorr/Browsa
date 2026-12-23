import AppKit
import BrowserCore
import BrowserEngine
import Security
import SecurityInterface
import SwiftUI

/// The connection state the address bar can explain without overclaiming what WebKit knows.
/// `hasOnlySecureContent` distinguishes a fully secure HTTPS page from mixed content; the URL
/// scheme and the existing load error distinguish plain HTTP and a refused certificate.
enum ConnectionStatus: Equatable {
    case none
    case unknown
    case checking
    case secure
    case certificateAccepted
    case insecure
    case mixedContent
    case certificateError

    @MainActor init(tab: BrowserTab?, page: (any EnginePage)?) {
        guard let tab, let url = tab.url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            self = .none
            return
        }
        if tab.loadError?.kind == .insecure {
            self = .certificateError
        } else if scheme == "http" {
            self = .insecure
        } else if page == nil {
            self = .unknown
        } else if tab.isLoading || page?.state.isLoading == true {
            self = .checking
        } else if page?.state.certificateExceptionGranted == true {
            self = .certificateAccepted
        } else {
            self = tab.isSecure ? .secure : .mixedContent
        }
    }

    var title: String {
        switch self {
        case .none: ""
        case .unknown: String(localized: "Connection status unavailable")
        case .checking: String(localized: "Checking connection…")
        case .secure: String(localized: "Connection is secure")
        case .certificateAccepted: String(localized: "Certificate accepted manually")
        case .insecure: String(localized: "Connection is not secure")
        case .mixedContent: String(localized: "Connection is not fully secure")
        case .certificateError: String(localized: "Certificate error")
        }
    }

    var detail: String {
        switch self {
        case .none: ""
        case .unknown: String(localized: "Open the page to see whether its connection is secure.")
        case .checking: String(localized: "Waiting for the page to finish loading.")
        case .secure: String(localized: "This HTTPS page and its resources loaded over encrypted connections.")
        case .certificateAccepted: String(localized: "This certificate failed system validation, but you or a setting allowed it. Traffic is encrypted, but the site’s identity is not fully trusted.")
        case .insecure: String(localized: "This page uses plain HTTP. Data sent to it is not encrypted.")
        case .mixedContent: String(localized: "This HTTPS page loaded some resources over insecure connections.")
        case .certificateError: String(localized: "The site’s certificate failed validation. Inspect it before choosing whether to trust it.")
        }
    }

    var symbol: String {
        switch self {
        case .none, .unknown, .checking: "lock"
        case .secure: "lock.fill"
        case .certificateAccepted, .insecure, .mixedContent: "lock.open"
        case .certificateError: "lock.slash"
        }
    }

    var color: Color {
        switch self {
        case .none, .unknown, .checking: .primary.opacity(0.55)
        case .secure: .green
        case .certificateAccepted, .insecure, .mixedContent: .orange
        case .certificateError: .red
        }
    }
}

/// A small, always-visible lock beside the favicon. The whole site icon remains the button that
/// opens Site Menu, where the same status is written out and the native certificate panel lives.
struct ConnectionStatusIcon: View {
    let status: ConnectionStatus

    var body: some View {
        Image(systemName: status.symbol)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(status.color)
            .frame(width: 12, height: 16)
            .help(status.detail)
    }
}

/// Opens Apple's own certificate viewer with the chain captured by the engine. WebKit does not
/// expose TLS version or cipher details through this API, so the panel deliberately shows the
/// certificate chain and trust information rather than pretending to offer Chrome's full summary.
@MainActor
enum CertificatePanelPresenter {
    static func show(chain: CertificateChain, in browser: Browser) {
        // The menu can stay open while a page navigates. Never show the previous site's chain
        // under the new site's address.
        guard let url = browser.currentTab?.url, url.scheme?.lowercased() == "https", let host = url.host() else {
            browser.showToast(String(localized: "Certificate details aren’t available for this page"))
            return
        }
        let port = url.port ?? 443
        let chainSite = ServerCertificate.site(host: chain.host, port: chain.port == 0 ? port : chain.port)
        guard chainSite == ServerCertificate.site(host: host, port: port), let trust = trust(for: chain) else {
            browser.showToast(String(localized: "Certificate details aren’t available for this page"))
            return
        }
        guard let panel = SFCertificatePanel.shared() else {
            browser.showToast(String(localized: "Certificate details aren’t available for this page"))
            return
        }
        style(panel, in: browser)
        if let window = browser.nsWindow {
            panel.beginSheet(for: window, modalDelegate: nil, didEnd: nil, contextInfo: nil,
                             trust: trust, showGroup: true)
            // The sheet loads its certificate views during beginSheet; style those as well without
            // changing the trust object, selection, disclosures, or button actions.
            style(panel, in: browser)
        } else {
            panel.runModal(for: trust, showGroup: true)
        }
    }

    /// Keep Apple's certificate and trust controller intact, but put its window on the current
    /// Space's surface. Only public AppKit appearance properties are touched; no security action changes.
    private static func style(_ panel: SFCertificatePanel, in browser: Browser) {
        let space = browser.currentSpace
        let appearance = SpacePalette.appearance(for: space) ?? browser.nsWindow?.contentView?.appearance ?? browser.nsWindow?.appearance
        panel.appearance = appearance
        panel.contentView?.appearance = appearance
        let dark = panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let surface = SpacePalette.surface(for: space, dark: dark)
        let base = NSColor(white: dark ? 0.17 : 0.985, alpha: 1)
        let wash = surface.color.withAlphaComponent(CGFloat(surface.opacity * 0.28))
        let accent = NSColor(SpacePalette.color(for: space))

        panel.backgroundColor = base
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.backgroundColor = wash.cgColor
        panel.contentView?.layer?.cornerRadius = 12
        styleSubviews(of: panel.contentView, wash: wash, accent: accent, dark: dark)
    }

    private static func styleSubviews(of view: NSView?, wash: NSColor, accent: NSColor, dark: Bool) {
        guard let view else { return }
        if let effect = view as? NSVisualEffectView {
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.backgroundColor = wash.cgColor
        }
        if let table = view as? NSTableView {
            table.backgroundColor = .clear
            table.gridColor = NSColor(white: dark ? 1 : 0, alpha: 0.08)
        }
        if let button = view as? NSButton, button.keyEquivalent == "\r" || button.title == "OK" {
            button.bezelColor = accent
        }
        for subview in view.subviews {
            styleSubviews(of: subview, wash: wash, accent: accent, dark: dark)
        }
    }

    /// Recreate a trust object from the DER data because `SecTrust` itself is not Sendable and
    /// cannot live in the engine-neutral page state.
    static func trust(for chain: CertificateChain) -> SecTrust? {
        let certificates = chain.certificates.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard !certificates.isEmpty, certificates.count == chain.certificates.count else { return nil }
        let policy = SecPolicyCreateSSL(true, chain.host as CFString)
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certificates as CFArray, policy, &trust) == errSecSuccess else { return nil }
        return trust
    }
}
