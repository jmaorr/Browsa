import Foundation
import Testing
import BrowserCore
@testable import Sync
@testable import SyncWiring

@MainActor
@Suite struct SyncCoordinatorTests {
    private func update(firstJoin: Bool = false, largeDelete: Bool = false) -> SnapshotUpdate {
        var u = SnapshotUpdate(snapshot: BrowserSnapshot(spaces: [], selectedSpaceID: nil, favorites: [], archive: [],
                                                         settings: nil, saved: nil),
                               report: BuildReport())
        u.isFirstJoin = firstJoin
        u.isLargeDelete = largeDelete
        return u
    }

    // MARK: No account: nothing at all

    @Test(arguments: [SyncAccountState.none, .choseSignOut, .unavailable])
    func noAccountTouchesNothing(_ state: SyncAccountState) async {
        let h = Harness(state)
        h.coordinator.launch()
        await h.settle()
        #expect(h.clients.isEmpty)
        #expect(h.host.events.isEmpty)
        #expect(h.host.attached == nil)
        #expect(h.folderContents().isEmpty)
        #expect(h.account.syncStatus == "untouched")
        #expect(!h.coordinator.isRunning)
        #expect(!h.coordinator.hasAccount)
        // Archiving and history calls just do what they did before.
        var archived = false
        h.coordinator.whenCaughtUp { archived = true }
        #expect(archived)
        h.coordinator.historyCleared()
        h.coordinator.localStateSaved()
        await h.settle()
        #expect(h.clients.isEmpty)
        #expect(h.folderContents().isEmpty)
    }

    // MARK: Starting and stopping with the account

    @Test func signedInStartsAndAttaches() async {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        #expect(await h.calls() == ["start"])
        #expect(h.coordinator.isRunning)
        #expect(h.host.attached === h.coordinator)
        #expect(await h.client?.state.accountID == "user_a")
    }

    @Test func sessionLostStopsAndKeepsTheClient() async {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        h.account.syncAccountState = .sessionLost(userID: "user_a")
        #expect(await h.calls() == ["start", "stop"])
        #expect(!h.coordinator.isRunning)
        #expect(h.host.attached == nil)
        // Signing in again as the same person carries on with the same client and outbox.
        h.account.syncAccountState = .signedIn(userID: "user_a")
        #expect(await h.calls() == ["start", "stop", "start"])
        #expect(h.clients.count == 1)
    }

    @Test func choosingToSignOutClearsTheOutbox() async {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        let client = h.client
        h.account.syncAccountState = .choseSignOut
        #expect(await h.calls(client) == ["start", "signOut"])
        #expect(!h.coordinator.isRunning)
        #expect(h.host.attached == nil)
    }

    @Test func deletionPendingStopsAndForgetsThatAccountsState() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        try SyncState(accountID: "user_a").save(to: h.files.syncFile)
        h.coordinator.launch()
        await h.settle()
        let client = h.client
        h.account.syncAccountState = .deletionPending(userID: "user_a")
        #expect(await h.calls(client) == ["start", "forgetAccount"])
        #expect(!FileManager.default.fileExists(atPath: h.files.syncFile.path))
        // A save the old client still had waiting can't bring it back.
        await client?.persist(SyncState(accountID: "user_a"))
        #expect(!FileManager.default.fileExists(atPath: h.files.syncFile.path))
    }

    @Test func deletedAccountForgetsStateButLeavesAnotherAccountsFile() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        try SyncState(accountID: "user_b").save(to: h.files.syncFile)
        h.account.syncAccountState = .none
        await h.settle()
        #expect(FileManager.default.fileExists(atPath: h.files.syncFile.path))
    }

    @Test func accountDeletedElsewhereSignsOutHere() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        try SyncState(accountID: "user_a").save(to: h.files.syncFile)
        h.coordinator.launch()
        await h.settle()
        let client = h.client
        await h.client?.push(.stopped(.accountDeleted))
        await h.settle()
        #expect(await h.calls(client).last == "forgetAccount")
        #expect(h.account.signOuts == 1)
        // As a deletion, not as the person signing out: Settings says which.
        #expect(h.account.deletedSignOuts == 1)
        #expect(!FileManager.default.fileExists(atPath: h.files.syncFile.path))
        #expect(!h.coordinator.isRunning)
    }

    @Test func anotherAccountStartsAfreshForFirstJoin() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        var old = SyncState(accountID: "user_a")
        old.lastSeq = 42
        try old.save(to: h.files.syncFile)
        h.coordinator.launch()
        await h.settle()
        #expect(await h.client?.state.lastSeq == 42)
        h.account.syncAccountState = .signedIn(userID: "user_b")
        await h.settle()
        #expect(h.clients.count == 2)
        #expect(await h.clients[0].calls == ["start", "stop"])
        #expect(await h.clients[1].state == SyncState(accountID: "user_b"))
        #expect(await h.calls() == ["start"])
        // The old client's late save can't land on the new account's file.
        await h.clients[1].persist(SyncState(accountID: "user_b"))
        await h.clients[0].persist(old)
        guard case .loaded(let onDisk) = SyncState.read(from: h.files.syncFile) else { Issue.record("no file"); return }
        #expect(onDisk.accountID == "user_b")
    }

    @Test func unreadableSyncFileIsKeptAndNotTakenAsEmpty() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        try Data("not json".utf8).write(to: h.files.syncFile)
        h.coordinator.launch()
        await h.settle()
        #expect(await h.client?.state == SyncState(accountID: "user_a"))
        let kept = h.folderContents().filter { $0.hasPrefix("sync-unreadable-") }
        #expect(kept.count == 1)
        let data = try Data(contentsOf: h.folder.appending(path: kept[0]))
        #expect(String(decoding: data, as: UTF8.self) == "not json")
    }

    @Test func aFailedLoadMarkerMeansJoiningAfreshUntilAJoinCompletes() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        var old = SyncState(accountID: "user_a")
        old.lastSeq = 42
        try old.save(to: h.files.syncFile)
        try Data("{ broken".utf8).write(to: h.files.stateFile)
        StateFileRecovery.recordFailedLoad(of: h.files.stateFile)
        h.coordinator.launch()
        await h.settle()
        // What sync last knew is not used: a first join against the account.
        #expect(await h.client?.state == SyncState(accountID: "user_a"))
        await h.client?.push(.catchingUp)
        await h.settle()
        #expect(StateFileRecovery.hasFailedLoadMarker(for: h.files.stateFile))
        await h.client?.push(.upToDate(pending: 0))
        await h.settle()
        #expect(!StateFileRecovery.hasFailedLoadMarker(for: h.files.stateFile))
    }

    @Test func runningChangesAreReported() async {
        let h = Harness(.signedIn(userID: "user_a"))
        var seen: [Bool] = []
        h.coordinator.onRunningChanged = { seen.append($0) }
        h.coordinator.launch()
        await h.settle()
        h.account.syncAccountState = .sessionLost(userID: "user_a")
        await h.settle()
        h.account.syncAccountState = .signedIn(userID: "user_a")
        await h.settle()
        h.account.syncAccountState = .choseSignOut
        await h.settle()
        #expect(seen == [true, false, true, false])
    }

    // MARK: Status

    @Test func statusWording() async {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        let cases: [(SyncClient.Status, String)] = [
            (.connecting, "Connecting…"),
            (.catchingUp, "Syncing…"),
            (.upToDate(pending: 0), "Up to date"),
            (.upToDate(pending: 2), "Syncing…"),
            (.offline(pending: 3), "Offline, 3 changes waiting"),
            (.offline(pending: 1), "Offline, 1 change waiting"),
            (.offline(pending: 0), "Offline"),
            (.storageFull(pending: 0), "Your account's storage is full. New changes stay on this device."),
            (.cannotSync(.seedTooLarge), "Can't sync: there's too much on this device to start your account with."),
            (.stopped(.unsupportedVersion), "Can't sync: update Browsa to carry on syncing."),
        ]
        for (status, text) in cases {
            await h.client?.push(status)
            await h.settle()
            #expect(h.account.syncStatus == text)
            #expect(h.coordinator.status == status)
        }
        #expect(SyncStatusWording.text(for: .cannotSync(.tooManyDeletes(30))).contains("30 items"))
        #expect(SyncStatusWording.text(for: .stopped(.stateUnreadable)).hasPrefix("Can't sync"))
    }

    // MARK: Applying

    @Test func firstJoinKeepsCopiesBeforeApplyingThenSaves() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        try Data("state".utf8).write(to: h.files.stateFile)
        try Data("history".utf8).write(to: h.files.historyFile)
        h.coordinator.launch()
        await h.settle()
        var backupsAtApply: [String] = []
        h.host.onApply = { backupsAtApply = h.backupContents() }
        await h.client!.host.syncApply(update(firstJoin: true))
        #expect(backupsAtApply.count == 2)
        #expect(backupsAtApply.contains { $0.hasPrefix("state-before-first-join-") })
        #expect(backupsAtApply.contains { $0.hasPrefix("history-before-first-join-") })
        #expect(h.host.events.suffix(2) == ["apply", "save"])
        #expect(h.coordinator.backupFolder == h.files.backupFolder)
    }

    @Test func largeDeleteKeepsACopyOfState() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        try Data("state".utf8).write(to: h.files.stateFile)
        h.coordinator.launch()
        await h.settle()
        await h.client!.host.syncApply(update(largeDelete: true))
        #expect(h.backupContents().count == 1)
        #expect(h.backupContents()[0].hasPrefix("state-before-large-delete-"))
        #expect(h.coordinator.backupFolder == nil)
    }

    @Test func ordinaryApplyMakesNoCopies() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        try Data("state".utf8).write(to: h.files.stateFile)
        h.coordinator.launch()
        await h.settle()
        await h.client!.host.syncApply(update())
        #expect(h.backupContents().isEmpty)
        #expect(h.host.events.suffix(2) == ["apply", "save"])
    }

    @Test func afterAFailedLoadSyncAlwaysStartsAfreshAndIsShownTheState() async throws {
        // A failed load without the marker (it was removed by hand, say): still a fresh start in this run.
        var old = SyncState(accountID: "user_a")
        old.lastSeq = 42
        let h = Harness(.signedIn(userID: "user_a"))
        try old.save(to: h.files.syncFile)
        h.host.stateLoadFailed = true
        h.coordinator.launch()
        await h.settle()
        #expect(await h.client?.state == SyncState(accountID: "user_a"))
        #expect(h.client!.host.syncSnapshot() != nil)
        // With the marker (the usual case, written as the app loaded): a first join in the same run.
        let h2 = Harness(.signedIn(userID: "user_a"))
        h2.host.stateLoadFailed = true
        try Data("{ broken".utf8).write(to: h2.files.stateFile)
        StateFileRecovery.recordFailedLoad(of: h2.files.stateFile)
        h2.coordinator.launch()
        await h2.settle()
        #expect(h2.client!.host.syncSnapshot() != nil)
        #expect(await h2.client?.state.shadow == nil)
    }

    @Test func aFailedSaveIsPassedBackToTheClient() async {
        let h = Harness(.signedIn(userID: "user_a"))
        h.host.saveSucceeds = false
        h.coordinator.launch()
        await h.settle()
        #expect(await h.client!.host.syncApplyAndSave(update()) == false)
        h.host.saveSucceeds = true
        #expect(await h.client!.host.syncApplyAndSave(update()) == true)
    }

    @Test func remotePagesForLiveAndUnloadedTabsAreBothShownAndNeitherIsSentBack() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        let live = BrowserTab(url: URL(string: "https://old.example/"))
        let unloaded = BrowserTab(url: URL(string: "https://new.example/"))
        h.host.result.remotePageTabIDs = [live.id, unloaded.id]
        h.host.result.deferredPages = [live.id: .init(url: URL(string: "https://bank.example/")!, title: "Bank")]
        await h.client!.host.syncApply(update())
        #expect(h.host.shownRemote == [live.id, unloaded.id])
        // The live page loads the address later; the unloaded one's page loads it when made.
        live.url = URL(string: "https://bank.example/")
        h.coordinator.pageAddressChanged(tab: live)
        h.coordinator.pageAddressChanged(tab: unloaded)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await h.calls().filter { $0.hasPrefix("sendPage") || $0.hasPrefix("notePending") }.isEmpty)
    }

    @Test func aRemoteTabBecomesTheUsersAfterItsLoadFinishesAndTheyTouchIt() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        let tab = BrowserTab(url: URL(string: "https://app.example/")!)
        h.host.result.remotePageTabIDs = [tab.id]
        await h.client!.host.syncApply(update())
        // A touch before the remote load finished changes nothing.
        h.coordinator.userInteracted(tabID: tab.id)
        h.coordinator.pageFinishedLoading(tabID: tab.id)
        tab.url = URL(string: "https://app.example/inbox")
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await h.calls().filter { $0.hasPrefix("sendPage") }.isEmpty)
        // After it finished, the user's touch makes it theirs: history-API moves are sent again.
        h.coordinator.userInteracted(tabID: tab.id)
        tab.url = URL(string: "https://app.example/message/1")
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await h.calls().contains("sendPage https://app.example/message/1"))
    }

    @Test func theOldPageFinishingDoesntFreeAWaitingTab() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        let tab = BrowserTab(url: URL(string: "https://old.example/")!)
        h.host.result.remotePageTabIDs = [tab.id]
        h.host.result.deferredPages = [tab.id: .init(url: URL(string: "https://bank.example/")!, title: "Bank")]
        await h.client!.host.syncApply(update())
        // The old page finishes and is clicked while the new address waits: the tab stays remote.
        h.coordinator.pageFinishedLoading(tabID: tab.id)
        h.coordinator.userInteracted(tabID: tab.id)
        // The remote load starts, redirects, and isn't sent back.
        h.coordinator.remoteLoadStarted(tabID: tab.id)
        tab.url = URL(string: "https://m.bank.example/")
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await h.calls().filter { $0.hasPrefix("sendPage") }.isEmpty)
        // Once that load has finished, the user's touch makes it theirs.
        h.coordinator.pageFinishedLoading(tabID: tab.id)
        h.coordinator.userInteracted(tabID: tab.id)
        tab.url = URL(string: "https://m.bank.example/accounts")
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await h.calls().contains("sendPage https://m.bank.example/accounts"))
    }

    @Test func everyClientInARunWithAFailedLoadStartsAfresh() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        h.host.stateLoadFailed = true
        try Data("{ broken".utf8).write(to: h.files.stateFile)
        StateFileRecovery.recordFailedLoad(of: h.files.stateFile)
        h.coordinator.launch()
        await h.settle()
        // The first account's join completes and clears the marker.
        await h.client?.push(.upToDate(pending: 0))
        await h.settle()
        #expect(!StateFileRecovery.hasFailedLoadMarker(for: h.files.stateFile))
        // Another account signs in, in the same run, over a sync file that has a shadow: it starts afresh too,
        // and is shown the state.
        var other = SyncState(accountID: "user_b")
        other.lastSeq = 7
        try other.save(to: h.files.syncFile)
        h.account.syncAccountState = .signedIn(userID: "user_b")
        await h.settle()
        #expect(h.clients.count == 2)
        #expect(await h.clients[1].state == SyncState(accountID: "user_b"))
        #expect(h.clients[1].host.syncSnapshot() != nil)
    }

    @Test func oneTabIsSentAtMostOncePerGap() async throws {
        let h = Harness(.signedIn(userID: "user_a"), minimumSendGap: 0.3)
        h.coordinator.launch()
        await h.settle()
        let tab = BrowserTab(url: URL(string: "https://a.example/1"))
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(80))
        tab.url = URL(string: "https://a.example/2")
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(80))
        tab.url = URL(string: "https://a.example/3")
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await h.calls().filter { $0.hasPrefix("sendPage") } == ["sendPage https://a.example/1"])
        try await Task.sleep(for: .milliseconds(300))
        #expect(await h.calls().filter { $0.hasPrefix("sendPage") } == ["sendPage https://a.example/1", "sendPage https://a.example/3"])
    }

    // MARK: Archiving waits for the account

    @Test func archivingWaitsUntilCaughtUp() async {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        var archived = 0
        h.coordinator.whenCaughtUp { archived += 1 }
        h.coordinator.whenCaughtUp { archived += 1 }   // replaces the first
        await h.client?.push(.catchingUp)
        await h.settle()
        #expect(archived == 0)
        await h.client?.push(.upToDate(pending: 0))
        await h.settle()
        #expect(archived == 1)
        // Caught up: runs at once.
        h.coordinator.whenCaughtUp { archived += 1 }
        #expect(archived == 2)
        // Offline again: later archiving waits for the account's current times.
        await h.client?.push(.offline(pending: 0))
        await h.settle()
        h.coordinator.whenCaughtUp { archived += 1 }
        #expect(archived == 2)
        await h.client?.push(.upToDate(pending: 0))
        await h.settle()
        #expect(archived == 3)
    }

    @Test func archivingRunsIfSyncStopsInstead() async {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        var archived = false
        h.coordinator.whenCaughtUp { archived = true }
        h.account.syncAccountState = .sessionLost(userID: "user_a")
        await h.settle()
        #expect(archived)
    }

    // MARK: Navigation

    @Test func settledNavigationIsSentOnce() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        let tab = BrowserTab(url: URL(string: "https://a.example/1"))
        h.coordinator.pageAddressChanged(tab: tab)
        tab.url = URL(string: "https://a.example/2")
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(150))
        let calls = await h.calls()
        #expect(calls.filter { $0.hasPrefix("sendPage") } == ["sendPage https://a.example/2"])
        #expect(calls.contains("notePending https://a.example/1"))
    }

    @Test func remotePageIsNotSentBackUntilTheUserNavigates() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        let tab = BrowserTab(url: URL(string: "https://remote.example/"))
        h.host.result.remotePageTabIDs = [tab.id]
        await h.client!.host.syncApply(update())
        #expect(h.host.shownRemote == [tab.id])
        // The load and its redirect.
        tab.url = URL(string: "https://m.remote.example/")
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await h.calls().filter { $0.hasPrefix("sendPage") || $0.hasPrefix("notePending") }.isEmpty)
        // Then the user clicks a link.
        h.coordinator.userStartedNavigation(tabID: tab.id)
        tab.url = URL(string: "https://m.remote.example/next")
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await h.calls().contains("sendPage https://m.remote.example/next"))
    }

    @Test func privateTabsAreNeverSent() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        let tab = BrowserTab(url: URL(string: "https://secret.example/"), isPrivate: true)
        h.coordinator.pageAddressChanged(tab: tab)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await h.calls() == ["start"])
    }

    // MARK: Saves, history, background, sign-out

    @Test func savesAndBulkRemovalsReachTheClient() async {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        h.coordinator.localStateSaved()
        await h.settle()
        h.coordinator.userRemovesManyAtOnce()
        h.coordinator.localStateSaved()
        await h.settle()
        h.coordinator.localStateSaved()
        h.coordinator.historyCleared()
        h.coordinator.historyEntryRemoved(url: URL(string: "https://Example.com/a")!)
        let calls = await h.calls()
        #expect(calls.prefix(5) == ["start", "localChanged", "localChanged(bulk)", "localChanged", "clearHistory"])
        #expect(calls.last?.hasPrefix("removeHistory ") == true)
    }

    @Test func backgroundSendsHistoryAndStopsThenForegroundStarts() async throws {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        let tab = BrowserTab(url: URL(string: "https://a.example/"))
        h.coordinator.pageAddressChanged(tab: tab)
        await h.coordinator.enterBackground()
        let calls = await h.calls()
        #expect(calls.contains("sendPage https://a.example/"))
        #expect(calls.suffix(2) == ["uploadHistory", "stop"])
        #expect(!h.coordinator.isRunning)
        h.coordinator.enterForeground()
        #expect(await h.calls().last == "start")
    }

    @Test func signOutSendingFirstWaitsThenSignsOut() async {
        let h = Harness(.signedIn(userID: "user_a"))
        h.coordinator.launch()
        await h.settle()
        await h.client?.push(.upToDate(pending: 2))
        await h.settle()
        #expect(h.coordinator.canSendBeforeSignOut)
        let client = h.client!
        Task { try? await Task.sleep(for: .milliseconds(100)); await client.push(.upToDate(pending: 0)) }
        await h.coordinator.signOut(sendingFirst: true)
        let calls = await h.calls(client)
        #expect(calls.contains("localChanged"))
        #expect(calls.last == "signOut")
        #expect(h.account.signOuts == 1)
        #expect(!h.coordinator.isRunning)
        #expect(h.coordinator.status == .stopped(.signedOut))
    }
}
