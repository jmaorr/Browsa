#if DEBUG
import AppKit
import Account

/// Debug only: the account self-check (docs/account.md, "Self-check"). Answers whether a Clerk session
/// survived this relaunch, and shows a session token's claims without the token: issuer, whether `azp` is
/// there and its value, expiry, and the length of `sub`.
///
/// Two ways to run it in a Debug build (Browsa Dev):
/// - Help › Account Self-Check, which shows the report and copies it.
/// - Launch with `BROWSA_ACCOUNT_CHECK=1` in the environment: the report goes to standard error. Set it to a
///   file path instead to have the report written there too.
@MainActor
enum AccountCheck {
    static func runFromEnvironment(_ account: AccountManager) {
        guard account.isAvailable, let value = ProcessInfo.processInfo.environment["BROWSA_ACCOUNT_CHECK"] else { return }
        Task { @MainActor in
            let report = await AccountSelfCheck.run(account)
            FileHandle.standardError.write(Data((report + "\n").utf8))
            if value.hasPrefix("/") { try? report.write(toFile: value, atomically: true, encoding: .utf8) }
        }
    }

    /// The Help menu item shows only in a build that can sign in.
    static var isAvailable: Bool { (NSApp.delegate as? AppDelegate)?.account.isAvailable ?? false }

    static func runFromMenu() {
        guard let account = (NSApp.delegate as? AppDelegate)?.account, account.isAvailable else { return }
        Task { @MainActor in
            let report = await AccountSelfCheck.run(account)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
            let alert = NSAlert()
            alert.messageText = "Account Self-Check"
            alert.informativeText = report + "\n\n(Copied. The report never holds the token, user id or email.)"
            alert.runModal()
        }
    }
}
#endif
