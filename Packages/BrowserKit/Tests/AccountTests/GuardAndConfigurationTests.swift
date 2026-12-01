import Foundation
import Testing
@testable import Account

@Suite struct RequestGuardTests {
    let requestGuard = RequestGuard(syncServerURL: URL(string: "https://browsa-sync-staging.example.dev")!)

    private func request(_ text: String) -> URLRequest { URLRequest(url: URL(string: text)!) }

    @Test func tokenGoesOnlyToTheSyncHost() throws {
        let ok = try requestGuard.authorize(request("https://browsa-sync-staging.example.dev/v1/account"), token: "t")
        #expect(ok.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        let socket = try requestGuard.authorize(request("wss://BROWSA-SYNC-STAGING.example.dev/v1/sync"), token: "t")
        #expect(socket.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        let port = try requestGuard.authorize(request("https://browsa-sync-staging.example.dev:443/v1/account"), token: "t")
        #expect(port.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test(arguments: [
        "https://evil.example/v1/account",
        "https://browsa-sync-staging.example.dev.evil.example/v1/account",
        "https://sub.browsa-sync-staging.example.dev/v1/account",
        "http://browsa-sync-staging.example.dev/v1/account",
        "ws://browsa-sync-staging.example.dev/v1/sync",
        "https://browsa-sync-staging.example.dev:8443/v1/account",
        "ftp://browsa-sync-staging.example.dev/",
    ])
    func tokenNeverGoesElsewhere(_ url: String) {
        #expect(throws: RequestGuard.Refused.self) { try requestGuard.authorize(request(url), token: "t") }
    }

    @Test func aRedirectToAnotherHostDropsTheToken() throws {
        var redirect = request("https://elsewhere.example/landing")
        redirect.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        #expect(requestGuard.redirected(redirect).value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aRedirectOnTheSyncHostKeepsIt() {
        var redirect = request("https://browsa-sync-staging.example.dev/v1/account/")
        redirect.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        #expect(requestGuard.redirected(redirect).value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test func aRedirectToPlainHTTPOnTheSameHostDropsIt() {
        var redirect = request("http://browsa-sync-staging.example.dev/v1/account")
        redirect.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        #expect(requestGuard.redirected(redirect).value(forHTTPHeaderField: "Authorization") == nil)
    }
}

@Suite struct AccountConfigurationTests {
    @Test func readsTheInfoPlistKeys() throws {
        let configuration = try #require(AccountConfiguration(infoDictionary: [
            "BrowsaClerkPublishableKey": "pk_test_YWNjZXB0ZWQtbG9uZ2hvcm4tMzc2Mi5jbGVyay5hY2NvdW50cy5kZXYk",
            "BrowsaSyncServerURL": "https://browsa-sync-staging.joshua-orr.workers.dev",
        ]))
        #expect(configuration.isDevelopmentInstance)
        #expect(configuration.deleteAccountURL.absoluteString == "https://browsa-sync-staging.joshua-orr.workers.dev/v1/account")
        #expect(configuration.syncSocketURL.absoluteString == "wss://browsa-sync-staging.joshua-orr.workers.dev/v1/sync")
    }

    @Test(arguments: [
        [String: String](),
        ["BrowsaClerkPublishableKey": "", "BrowsaSyncServerURL": ""],
        ["BrowsaClerkPublishableKey": "$(BROWSA_CLERK_PUBLISHABLE_KEY)", "BrowsaSyncServerURL": "https://sync.example.com"],
        ["BrowsaClerkPublishableKey": "pk_test_abcdefgh", "BrowsaSyncServerURL": ""],
        ["BrowsaClerkPublishableKey": "sk_test_abcdefgh", "BrowsaSyncServerURL": "https://sync.example.com"],
        ["BrowsaClerkPublishableKey": "pk_test_abcdefgh", "BrowsaSyncServerURL": "http://sync.example.com"],
        ["BrowsaClerkPublishableKey": "pk_live_abcdefgh", "BrowsaSyncServerURL": "not a url"],
    ])
    func emptyOrPlaceholderValuesMeanUnavailable(_ info: [String: String]) {
        #expect(AccountConfiguration(infoDictionary: info) == nil)
    }

    @Test func localHTTPIsAllowedForTesting() {
        #expect(AccountConfiguration(publishableKey: "pk_test_abcdefgh", syncServerURL: "http://localhost:8787") != nil)
    }
}

@Suite struct TokenClaimsTests {
    private func jwt(_ payload: [String: Any]) -> String {
        let header = Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8).base64URL
        let body = try! JSONSerialization.data(withJSONObject: payload).base64URL
        return "\(header).\(body).c2lnbmF0dXJlLXNlY3JldC1wYXJ0"
    }

    @Test func readsClaimsWithoutKeepingTheToken() throws {
        let token = jwt(["iss": "https://accepted-longhorn-3762.clerk.accounts.dev", "azp": "com.orriginal.browsa.dev",
                         "exp": 1_800_000_060, "iat": 1_800_000_000, "sub": "user_2abcdefghijklmnopqrstuvwxyz", "fva": [3, -1]])
        let claims = try #require(TokenClaims(token: token))
        #expect(claims.issuer == "https://accepted-longhorn-3762.clerk.accounts.dev")
        #expect(claims.authorizedParty == "com.orriginal.browsa.dev")
        #expect(claims.subjectLength == 32)
        #expect(claims.factorVerificationAge == [3, -1])
        let text = claims.lines.joined(separator: "\n")
        #expect(text.contains("azp: present, com.orriginal.browsa.dev"))
        #expect(text.contains("lifetime 60 s"))
        #expect(!text.contains("user_2abc"))
        #expect(!text.contains("c2lnbmF0dXJl"))
        #expect(!text.contains(token.split(separator: ".")[1]))
    }

    @Test func saysWhenAzpIsAbsent() throws {
        let claims = try #require(TokenClaims(token: jwt(["iss": "x", "sub": "user_1"])))
        #expect(claims.authorizedParty == nil)
        #expect(claims.lines.contains("azp: absent"))
    }

    @Test func rejectsWhatIsntAJWT() {
        #expect(TokenClaims(token: "nope") == nil)
        #expect(TokenClaims(token: "a.!!!.c") == nil)
    }
}

@MainActor
@Suite struct SelfCheckTests {
    @Test func reportsSurvivalAndClaimsButNeverTheToken() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        let payload = try! JSONSerialization.data(withJSONObject: ["iss": "https://clerk.example", "exp": 2_000_000_000, "sub": "user_alice"]).base64URL
        let token = "eyJhbGciOiJSUzI1NiJ9.\(payload).sig"
        h.backend.tokens = [.success(token)]
        let report = await AccountSelfCheck.run(h.manager())
        #expect(report.contains("Clerk session from the device copy at start, before any request: yes"))
        #expect(report.contains("verdict: the session survived the relaunch"))
        #expect(report.contains("token azp: absent"))
        #expect(report.contains("token sub length: 10"))
        #expect(!report.contains(token))
        #expect(!report.contains(payload))
        #expect(!report.contains("alice"))
    }

    @Test func reportsALostSession() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAfterRefresh = .some(nil)
        let report = await AccountSelfCheck.run(h.manager())
        #expect(report.contains("before any request: no"))
        #expect(report.contains("the session did NOT survive"))
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
