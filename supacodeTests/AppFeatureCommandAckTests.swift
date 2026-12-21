import ComposableArchitecture
import Darwin
import DependenciesTestSupport
import Foundation
import Testing

@testable import SupacodeSettingsFeature
@testable import SupacodeSettingsShared
@testable import supacode

/// Coverage for completion-based CLI socket acks: a command holds its
/// response open until the operation is observably complete (or the timeout
/// watchdog fires), then drains the client fd.
@MainActor
struct AppFeatureCommandAckTests {
  // MARK: - Transport.

  @Test func setCloseOnExecMarksDescriptor() {
    var fds: [Int32] = [0, 0]
    let result = fds.withUnsafeMutableBufferPointer { buf in
      socketpair(AF_UNIX, SOCK_STREAM, 0, buf.baseAddress!)
    }
    precondition(result == 0, "socketpair() failed")
    defer {
      close(fds[0])
      close(fds[1])
    }
    #expect(fcntl(fds[0], F_GETFD) & FD_CLOEXEC == 0)
    AgentHookSocketServer.setCloseOnExec(fds[0])
    #expect(fcntl(fds[0], F_GETFD) & FD_CLOEXEC != 0)
  }

  // MARK: - tab new.

  @Test(.dependencies) func tabNewSocketDeeplinkResolvesOnProjection() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let store = makeStore(worktree: worktree, tabExists: false)
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    // `timeoutSeconds: 0` skips the watchdog, so no clock is needed.
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: nil, id: tabID)),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)

    await store.send(.terminalEvent(.surfaceCreated(worktreeID: worktree.id, id: tabID)))
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func tabNewSocketDeeplinkDrainsOnTimeout() async {
    let worktree = makeWorktree()
    let store = makeStore(worktree: worktree, tabExists: false)
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    // `timeoutSeconds: 0` skips the watchdog so the drain path is exercised
    // deterministically by dispatching the timeout action directly.
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: nil, id: UUID())),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    let token = store.state.pendingCommandAcks[id: writeFD]?.token
    #expect(token != nil)

    await store.send(.commandAckTimedOut(responseFD: writeFD, token: token ?? 0))
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    let response = readPipeJSON(readFD)
    #expect(response?["ok"] as? Bool == false)
    #expect((response?["error"] as? String)?.isEmpty == false)
  }

  @Test(.dependencies) func staleTimeoutWithMismatchedTokenIsIgnored() async {
    let worktree = makeWorktree()
    let store = makeStore(worktree: worktree, tabExists: false)
    let (readFD, writeFD) = makePipe()
    defer {
      close(readFD)
      close(writeFD)
    }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: nil, id: UUID())),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    let token = store.state.pendingCommandAcks[id: writeFD]?.token
    #expect(token != nil)

    // A watchdog from a prior ack that recycled this fd number must not drain
    // the live ack.
    await store.send(.commandAckTimedOut(responseFD: writeFD, token: (token ?? 0) + 1))
    await store.finish()
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)
  }

  // MARK: - worktree new.

  @Test(.dependencies) func worktreeNewAckBindsByPendingIDAndResolvesOnFirstTab() async {
    let worktree = makeWorktree()
    let created = Worktree(
      id: WorktreeID("/tmp/repo/wt-new"),
      name: "wt-new",
      detail: "detail",
      workingDirectory: URL(fileURLWithPath: "/tmp/repo/wt-new"),
      repositoryRootURL: URL(fileURLWithPath: "/tmp/repo"),
    )
    let pendingID = WorktreeID("pending:cli-99")
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var initial = AppFeature.State(
      repositories: makeRepositoriesState(worktree: worktree),
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1,
      match: .worktreeNew(pendingID: pendingID, worktreeID: nil))
    let store = TestStore(initialState: initial) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.send = { _ in }
    }
    store.exhaustivity = .off

    // Creation success binds the ack (by pending id) to the real worktree id;
    // a sibling creation in the same repo (different pending id) is untouched.
    await store.send(
      .repositories(
        .createRandomWorktreeSucceeded(
          created, repositoryID: "/tmp/repo", pendingID: pendingID, ownership: .created(at: created))
      ))
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)

    await store.send(.terminalEvent(.tabCreated(worktreeID: created.id)))
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    let response = readPipeJSON(readFD)
    #expect(response?["ok"] as? Bool == true)
    // The ack returns the created worktree id, percent-encoded like `worktree list`.
    let expectedID = created.id.rawValue.addingPercentEncoding(
      withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(.init(charactersIn: "/")))
    #expect(response?["id"] as? String == expectedID)
  }

  @Test(.dependencies) func tabCreatedResolvesWorktreeNewAckAndClearsPending() async {
    // The CLI `worktree new` path: the first tab both resolves the worktree-new
    // ack and clears the creation-progress overlay in one reduction, so the
    // `.merge(ackEffect, ready)` halves must not shadow each other.
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    repositoriesState.sidebarItems[id: worktree.id]?.lifecycle = .pending
    repositoriesState.applyPostReduceCacheRecomputes()
    var initial = AppFeature.State(
      repositories: repositoriesState,
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1,
      match: .worktreeNew(pendingID: WorktreeID("pending:cli-1"), worktreeID: worktree.id))
    let store = TestStore(initialState: initial) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.send = { _ in }
    }
    store.exhaustivity = .off

    await store.send(.terminalEvent(.tabCreated(worktreeID: worktree.id)))
    await store.receive(\.repositories.worktreeCreationSettled)
    await store.receive(\.repositories.sidebarItems)
    await store.finish()

    // Ack half drains ok with the created id; readiness half clears the overlay.
    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
    #expect(store.state.repositories.sidebarItems[id: worktree.id]?.lifecycle == .idle)
  }

  @Test(.dependencies) func surfaceBearingProjectionResolvesWorktreeNewAck() async {
    // Drop-resistant backstop: if `.tabCreated` is shed, the replayed
    // surface-bearing projection still drains the worktree-new ack so the CLI
    // never waits on its watchdog.
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    repositoriesState.sidebarItems[id: worktree.id]?.lifecycle = .pending
    repositoriesState.applyPostReduceCacheRecomputes()
    var initial = AppFeature.State(
      repositories: repositoriesState,
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1,
      match: .worktreeNew(pendingID: WorktreeID("pending:cli-1"), worktreeID: worktree.id))
    let store = TestStore(initialState: initial) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.send = { _ in }
      $0.date = .constant(Date(timeIntervalSince1970: 0))
      $0.continuousClock = ImmediateClock()
    }
    store.exhaustivity = .off

    await store.send(
      .terminalEvent(
        .worktreeProjectionChanged(
          worktree.id,
          WorktreeRowProjection(
            surfaceIDs: [UUID()],
            isProgressBusy: false,
            hasUnseenNotifications: false,
            notifications: []
          ))))
    await store.finish()

    await store.receive(\.repositories.worktreeCreationSettled)
    await store.receive(\.repositories.sidebarItems)
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    let response = readPipeJSON(readFD)
    #expect(response?["ok"] as? Bool == true)
    let expectedID = worktree.id.rawValue.addingPercentEncoding(
      withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(.init(charactersIn: "/")))
    #expect(response?["id"] as? String == expectedID)
    // The same reduction settles the overlay, not just the ack.
    #expect(store.state.repositories.sidebarItems[id: worktree.id]?.lifecycle == .idle)
  }

  @Test(.dependencies) func surfaceCreationFailedDoesNotResolveWorktreeNewAck() async {
    // An ordinary tab / split failure must not fail the worktree-new ack; only
    // the initial-tab bootstrap (`.initialTabCreationFailed`) resolves it.
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var initial = AppFeature.State(
      repositories: makeRepositoriesState(worktree: worktree),
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1,
      match: .worktreeNew(pendingID: WorktreeID("pending:cli-1"), worktreeID: worktree.id))
    let store = TestStore(initialState: initial) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.send = { _ in }
    }
    store.exhaustivity = .off

    await store.send(
      .terminalEvent(.surfaceCreationFailed(worktreeID: worktree.id, attemptedID: UUID(), message: "boom")))
    await store.finish()

    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)
  }

  @Test(.dependencies) func initialTabCreationFailedFailsWorktreeNewAckAndSettles() async {
    // A failed initial-tab bootstrap fails the worktree-new ack and settles the
    // overlay so the worktree shows with no tabs.
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    repositoriesState.sidebarItems[id: worktree.id]?.lifecycle = .pending
    repositoriesState.applyPostReduceCacheRecomputes()
    var initial = AppFeature.State(
      repositories: repositoriesState,
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1,
      match: .worktreeNew(pendingID: WorktreeID("pending:cli-1"), worktreeID: worktree.id))
    let store = TestStore(initialState: initial) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.send = { _ in }
    }
    store.exhaustivity = .off

    await store.send(.terminalEvent(.initialTabCreationFailed(worktreeID: worktree.id, message: "boom")))
    await store.receive(\.repositories.worktreeCreationSettled)
    await store.receive(\.repositories.sidebarItems)
    await store.finish()

    // Ack half fails, readiness half settles the overlay to the empty state.
    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
    #expect(store.state.repositories.sidebarItems[id: worktree.id]?.lifecycle == .idle)
  }

  @Test(.dependencies) func cancellingCreationResolvesWorktreeNewAckEvenIfGitSucceeds() async {
    // A CLI worktree-new cancelled around the time git materializes it must
    // still drain its ack (via cliWorktreeAckCancelled), never ride the watchdog.
    let created = Worktree(
      id: WorktreeID("/tmp/repo/wt-new"),
      name: "wt-new",
      detail: "detail",
      workingDirectory: URL(fileURLWithPath: "/tmp/repo/wt-new"),
      repositoryRootURL: URL(fileURLWithPath: "/tmp/repo")
    )
    let pendingID = WorktreeID("pending:cli-1")
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var repositoriesState = makeRepositoriesState(worktree: makeWorktree())
    repositoriesState.pendingWorktrees = [
      PendingWorktree(
        id: pendingID,
        repositoryID: "/tmp/repo",
        progress: WorktreeCreationProgress(stage: .creatingWorktree, worktreeName: "wt-new")
      )
    ]
    var initial = AppFeature.State(
      repositories: repositoriesState,
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1,
      match: .worktreeNew(pendingID: pendingID, worktreeID: nil))
    let store = TestStore(initialState: initial) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.send = { _ in }
      $0.gitClient.removeWorktree = { worktree, _ in worktree.workingDirectory }
    }
    store.exhaustivity = .off

    await store.send(.repositories(.cancelPendingWorktree(pendingID)))
    await store.send(
      .repositories(
        .createRandomWorktreeSucceeded(
          created, repositoryID: "/tmp/repo", pendingID: pendingID, ownership: .created(at: created))
      ))
    await store.finish()

    // The ack drained as cancelled instead of waiting on the watchdog.
    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func worktreeNewAckFailsByPendingID() async {
    let worktree = makeWorktree()
    let pendingID = WorktreeID("pending:cli-77")
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var initial = AppFeature.State(
      repositories: makeRepositoriesState(worktree: worktree),
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1,
      match: .worktreeNew(pendingID: pendingID, worktreeID: nil))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    await store.send(
      .repositories(
        .createRandomWorktreeFailed(
          title: "Failed", message: "boom", pendingID: pendingID,
          previousSelection: nil, repositoryID: "/tmp/repo", cleanupTarget: nil)))
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    let response = readPipeJSON(readFD)
    #expect(response?["ok"] as? Bool == false)
    #expect(response?["error"] as? String == "boom")
  }

  @Test(.dependencies) func remoteWorktreeReuseFailsTheCommand() async {
    let repository = Repository(
      location: .remote(RemoteHost(alias: "devbox"), path: "/tmp/repo"),
      kind: .git, name: "repo", worktrees: [])
    var repositories = RepositoriesFeature.State()
    repositories.repositories = [repository]
    let initial = AppFeature.State(repositories: repositories, settings: SettingsFeature.State())
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .repoWorktreeNew(
          repositoryID: repository.id, branch: "feature", baseRef: nil, fetchOrigin: false,
          worktreeName: nil, worktreePath: nil, reuseExistingBranch: true),
        source: .socket, responseFD: writeFD, timeoutSeconds: 0))
    await store.receive(\.repositories.worktreeCreationRejected)
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    let response = readPipeJSON(readFD)
    #expect(response?["ok"] as? Bool == false)
    #expect((response?["error"] as? String)?.contains("local repository") == true)
  }

  @Test(.dependencies) func worktreeNewAckDrainsOnPromptCancel() async {
    let worktree = makeWorktree()
    let pendingID = WorktreeID("pending:cli-55")
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var initial = AppFeature.State(
      repositories: makeRepositoriesState(worktree: worktree),
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1,
      match: .worktreeNew(pendingID: pendingID, worktreeID: nil))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    // Cancelling the creation prompt drains the parked ack as a failure.
    await store.send(.repositories(.cliWorktreeAckCancelled(pendingID: pendingID)))
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  // MARK: - duplicate creation id.

  @Test(.dependencies) func duplicateCreationIdIsRejected() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let store = makeStore(worktree: worktree, tabExists: false)
    let (readFD1, writeFD1) = makePipe()
    let (readFD2, writeFD2) = makePipe()
    defer {
      close(readFD1)
      close(writeFD1)
      close(readFD2)
    }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: nil, id: tabID)),
        source: .socket, responseFD: writeFD1, timeoutSeconds: 0))
    #expect(store.state.pendingCommandAcks[id: writeFD1] != nil)

    // A second creation reusing the same explicit id is rejected up front, so it
    // can't have the first creation's projection resolve its ack.
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: nil, id: tabID)),
        source: .socket, responseFD: writeFD2, timeoutSeconds: 0))
    await store.finish()

    #expect(store.state.pendingCommandAcks[id: writeFD2] == nil)
    #expect(readPipeJSON(readFD2)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func creationIdAlreadyLiveInAnotherWorktreeIsRejected() async {
    let worktree = makeWorktree()
    let id = UUID()
    // The id exists as content in a different worktree; the global runtime keys
    // by id, so reusing it here must be refused even though this worktree is clean.
    let store = makeStore(worktree: worktree, tabExists: false) {
      $0.terminalClient.idExistsAnywhere = { _ in true }
    }
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: nil, id: id)),
        source: .socket, responseFD: writeFD, timeoutSeconds: 0))
    await store.finish()

    #expect(store.state.alert != nil)
    #expect(store.state.pendingCommandAcks[id: writeFD] == nil)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  @Test func hasFocusedTabTracksTheSelectedWorktreesFocusedPane() {
    let worktreeID = Worktree.ID("/tmp/wt-focus")
    let paneID = PaneID()
    let tab = TabItem(
      id: TabID(), title: "shell",
      content: ContentSnapshot(id: ContentID(), state: .terminal(TerminalContentState(workingDirectory: nil))))
    let populated = PaneLayout(
      tree: SplitTree(view: paneID), panes: [Pane(id: paneID, tabs: [tab], selectedTabID: tab.id)],
      focusedPaneID: paneID)
    var state = AppFeature.State(repositories: RepositoriesFeature.State(), settings: SettingsFeature.State())
    state.terminals.layouts = [LayoutFeature.State(id: worktreeID, layout: populated)]

    #expect(WorktreeDetailView.hasFocusedTab(in: state, worktreeID: worktreeID))
    #expect(!WorktreeDetailView.hasFocusedTab(in: state, worktreeID: nil))
    #expect(!WorktreeDetailView.hasFocusedTab(in: state, worktreeID: Worktree.ID("/tmp/other")))

    // An emptied layout has no tab to close, so Cmd-W cedes to Close Window.
    state.terminals.layouts = [LayoutFeature.State(id: worktreeID, layout: PaneLayout())]
    #expect(!WorktreeDetailView.hasFocusedTab(in: state, worktreeID: worktreeID))
  }

  // MARK: - confirmation timeout.

  @Test(.dependencies) func confirmationTimeoutDrainsFd() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var initial = AppFeature.State(
      repositories: makeRepositoriesState(worktree: worktree),
      settings: SettingsFeature.State()
    )
    initial.deeplinkInputConfirmation = DeeplinkInputConfirmationFeature.State(
      worktreeID: worktree.id, worktreeName: "wt-1", repositoryName: "repo",
      message: .confirmation("Delete?"), action: .delete,
      responseFD: writeFD, timeoutSeconds: 1, timeoutToken: 7)
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    await store.send(.deeplinkConfirmationTimedOut(responseFD: writeFD, token: 7))
    await store.finish()

    #expect(store.state.deeplinkInputConfirmation == nil)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func staleConfirmationTimeoutIsIgnored() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer {
      close(readFD)
      close(writeFD)
    }

    var initial = AppFeature.State(
      repositories: makeRepositoriesState(worktree: worktree),
      settings: SettingsFeature.State()
    )
    initial.deeplinkInputConfirmation = DeeplinkInputConfirmationFeature.State(
      worktreeID: worktree.id, worktreeName: "wt-1", repositoryName: "repo",
      message: .confirmation("Delete?"), action: .delete,
      responseFD: writeFD, timeoutSeconds: 1, timeoutToken: 8)
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    // A watchdog from a prior dialog that recycled this fd must not close the
    // live dialog.
    await store.send(.deeplinkConfirmationTimedOut(responseFD: writeFD, token: 7))
    await store.finish()

    #expect(store.state.deeplinkInputConfirmation != nil)
  }

  // MARK: - tab close.

  @Test(.dependencies) func tabCloseSocketDeeplinkResolvesOnTabRemoved() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let store = makeStore(worktree: worktree, tabExists: true)
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabDestroy(tabID: tabID)),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)

    await store.send(
      .terminalEvent(.tabRemoved(worktreeID: worktree.id, tabID: TabID(rawValue: tabID)))
    )
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  // MARK: - surface close.

  @Test(.dependencies) func surfaceCloseSocketDeeplinkResolvesOnSurfacesClosed() async {
    let worktree = makeWorktree()
    let surfaceID = UUID()
    // `.surfacesClosed` fans out to the agent-presence persist effect (a
    // debounced clock sleep), so drive it with an immediate clock and stub the
    // save so `store.finish()` isn't left with an in-flight effect.
    let store = makeStore(worktree: worktree, tabExists: true) {
      $0.continuousClock = ImmediateClock()
      $0.terminalClient.saveLayoutsWithAgents = { _ in }
    }
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .surfaceDestroy(tabID: UUID(), surfaceID: surfaceID)),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)

    await store.send(.terminalEvent(.surfacesClosed(worktreeID: worktree.id, [surfaceID])))
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  // MARK: - immediate ack.

  @Test(.dependencies) func synchronousCommandAcksImmediately() async {
    let worktree = makeWorktree()
    let store = makeStore(worktree: worktree, tabExists: true)
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    // Surface focus has no reliable completion signal, so it acks synchronously
    // without ever registering a pending ack.
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .surface(tabID: UUID(), surfaceID: UUID(), input: nil)),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func repeatedLockedTabRenameSocketDeeplinkFailsImmediately() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let sent = LockIsolated<[TerminalClient.Command]>([])
    let store = makeStore(worktree: worktree, tabExists: true) {
      $0.terminalClient.tabCanRename = { _, _ in false }
      $0.terminalClient.send = { command in
        sent.withValue { $0.append(command) }
      }
    }
    for _ in 0..<2 {
      let (readFD, writeFD) = makePipe()
      defer { close(readFD) }
      await store.send(
        .deeplink(
          .worktree(id: worktree.id, action: .tabRename(tabID: tabID, title: "review")),
          source: .socket,
          responseFD: writeFD,
          timeoutSeconds: 0
        )
      )
      await store.finish()
      let response = readPipeJSON(readFD)
      #expect(response?["ok"] as? Bool == false)
      #expect((response?["error"] as? String)?.localizedCaseInsensitiveContains("locked") == true)
    }
    #expect(store.state.alert != nil)
    #expect(sent.value.isEmpty)
  }

  @Test(.dependencies) func tabRenameSocketDeeplinkResolvesOnRenamedEvent() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let sent = LockIsolated<[TerminalClient.Command]>([])
    let store = makeStore(worktree: worktree, tabExists: true) {
      $0.terminalClient.tabCanRename = { _, _ in true }
      $0.terminalClient.send = { command in
        sent.withValue { $0.append(command) }
      }
    }
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabRename(tabID: tabID, title: "review")),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)

    await store.send(
      .terminalEvent(
        .tabRenamed(
          worktreeID: worktree.id, tabID: TabID(rawValue: tabID), applied: true))
    )
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
    #expect(
      sent.value.contains(
        .renameTab(worktree, tabID: TabID(rawValue: tabID), title: "review")))
  }

  @Test(.dependencies) func tabRenameSocketDeeplinkFailsWhenRenameDoesNotApply() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let store = makeStore(worktree: worktree, tabExists: true) {
      $0.terminalClient.tabCanRename = { _, _ in true }
    }
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabRename(tabID: tabID, title: "review")),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    // The tab is closed between the guard and the terminal command.
    await store.send(
      .terminalEvent(
        .tabRenamed(
          worktreeID: worktree.id, tabID: TabID(rawValue: tabID), applied: false))
    )
    await store.finish()

    let response = readPipeJSON(readFD)
    #expect(response?["ok"] as? Bool == false)
    #expect((response?["error"] as? String)?.localizedCaseInsensitiveContains("closed") == true)
  }

  @Test(.dependencies) func tabSendSocketDeeplinkResolvesWhenTheInputIsDelivered() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let sent = LockIsolated<[TerminalClient.Command]>([])
    let store = makeStore(worktree: worktree, tabExists: true) {
      $0.terminalClient.send = { command in
        sent.withValue { $0.append(command) }
      }
    }
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabSend(tabID: tabID, input: "run the tests"), background: true),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    let requestID = pendingSendRequestID(store, responseFD: writeFD)

    await store.send(.terminalEvent(.tabInputSent(requestID: requestID, delivery: .delivered)))
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
    #expect(
      sent.value.contains(
        .sendInput(
          worktree, tabID: TabID(rawValue: tabID), input: "run the tests", focusing: false,
          requestID: requestID)))
  }

  @Test(.dependencies) func tabSendSocketDeeplinkReportsWhyTheInputWasNotTyped() async {
    let failures: [(TerminalClient.InputDelivery, String)] = [
      (.waking, "waking up"), (.readOnly, "read-only"), (.noTerminal, "no terminal"),
    ]
    for (delivery, expectedError) in failures {
      let worktree = makeWorktree()
      let store = makeStore(worktree: worktree, tabExists: true)
      let (readFD, writeFD) = makePipe()
      defer { close(readFD) }

      await store.send(
        .deeplink(
          .worktree(id: worktree.id, action: .tabSend(tabID: UUID(), input: "run the tests")),
          source: .socket,
          responseFD: writeFD,
          timeoutSeconds: 0
        )
      )
      let requestID = pendingSendRequestID(store, responseFD: writeFD)
      await store.send(.terminalEvent(.tabInputSent(requestID: requestID, delivery: delivery)))
      await store.finish()

      let response = readPipeJSON(readFD)
      #expect(response?["ok"] as? Bool == false)
      #expect((response?["error"] as? String)?.localizedCaseInsensitiveContains(expectedError) == true)
    }
  }

  @Test(.dependencies) func concurrentTabSendsToOneTabEachSettleTheirOwnAck() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let store = makeStore(worktree: worktree, tabExists: true)
    let (firstReadFD, firstWriteFD) = makePipe()
    let (secondReadFD, secondWriteFD) = makePipe()
    defer {
      close(firstReadFD)
      close(secondReadFD)
    }

    for writeFD in [firstWriteFD, secondWriteFD] {
      await store.send(
        .deeplink(
          .worktree(id: worktree.id, action: .tabSend(tabID: tabID, input: "run the tests")),
          source: .socket,
          responseFD: writeFD,
          timeoutSeconds: 0
        )
      )
    }
    let firstRequestID = pendingSendRequestID(store, responseFD: firstWriteFD)
    let secondRequestID = pendingSendRequestID(store, responseFD: secondWriteFD)

    await store.send(.terminalEvent(.tabInputSent(requestID: firstRequestID, delivery: .delivered)))
    await store.finish()
    #expect(readPipeJSON(firstReadFD)?["ok"] as? Bool == true)
    #expect(store.state.pendingCommandAcks[id: secondWriteFD] != nil)

    // The tab closed before the second send ran.
    await store.send(.terminalEvent(.tabInputSent(requestID: secondRequestID, delivery: .noTerminal)))
    await store.finish()
    #expect(readPipeJSON(secondReadFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func successfulSocketDeeplinkPreservesExistingAlert() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let store = makeStore(worktree: worktree, tabExists: true) {
      $0.terminalClient.tabCanRename = { _, _ in true }
    }
    let (failReadFD, failWriteFD) = makePipe()
    defer { close(failReadFD) }
    await store.send(
      .deeplink(
        .worktree(id: "/tmp/gone/", action: .select),
        source: .socket,
        responseFD: failWriteFD,
        timeoutSeconds: 0
      )
    )
    await store.finish()
    #expect(readPipeJSON(failReadFD)?["ok"] as? Bool == false)
    let raisedAlert = store.state.alert
    #expect(raisedAlert != nil)

    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabRename(tabID: tabID, title: "review")),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    await store.send(
      .terminalEvent(
        .tabRenamed(
          worktreeID: worktree.id, tabID: TabID(rawValue: tabID), applied: true))
    )
    await store.finish()

    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
    // The command raised no alert of its own, so the one on screen survives.
    #expect(store.state.alert == raisedAlert)
  }

  @Test(.dependencies) func confirmedTabNewFailsWhenWorktreeVanishes() async {
    let worktree = makeWorktree()
    let sent = LockIsolated<[TerminalClient.Command]>([])
    var settings = SettingsFeature.State()
    settings.automatedActionPolicy = .never
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: makeRepositoriesState(worktree: worktree),
        settings: settings
      )
    ) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.tabExists = { _, _ in false }
      $0.terminalClient.send = { command in
        sent.withValue { $0.append(command) }
      }
    }
    store.exhaustivity = .off

    // An explicit id gives the command a completion match, so the ack would be
    // deferred (and never resolved) if the dispatch failure did not suppress it.
    let tabID = UUID()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: "omp", id: tabID)),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.deeplinkInputConfirmation != nil)

    // The worktree is deleted while the confirmation dialog is open.
    await store.send(
      .repositories(
        .worktreeDeleted(
          worktree.id, repositoryID: "/tmp/repo", selectionWasRemoved: false, nextSelection: nil)
      )
    )
    await withKnownIssue("TCA @Presents dismiss tracking") {
      await store.send(
        .deeplinkInputConfirmation(
          .presented(
            .delegate(
              .confirm(
                worktreeID: worktree.id,
                action: .tabNew(input: "omp", id: tabID),
                alwaysAllow: false
              )
            )
          )
        )
      )
    }
    await store.finish()

    let response = readPipeJSON(readFD)
    #expect(response?["ok"] as? Bool == false)
    #expect((response?["error"] as? String)?.localizedCaseInsensitiveContains("worktree") == true)
    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(!sent.value.contains { if case .createTabWithInput = $0 { true } else { false } })
  }

  @Test(.dependencies) func commandAnswersWhileAnotherCommandsDialogIsOpen() async {
    let worktree = makeWorktree()
    var settings = SettingsFeature.State()
    settings.automatedActionPolicy = .never
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: makeRepositoriesState(worktree: worktree),
        settings: settings
      )
    ) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.tabExists = { _, _ in true }
      $0.terminalClient.tabCanRename = { _, _ in true }
      $0.terminalClient.send = { _ in }
    }
    store.exhaustivity = .off

    // A shell-spawning command parks its fd on a confirmation dialog.
    let (dialogReadFD, dialogWriteFD) = makePipe()
    defer { close(dialogReadFD) }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: "omp", id: nil)),
        source: .socket,
        responseFD: dialogWriteFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.deeplinkInputConfirmation != nil)

    // A second command on its own fd must still be answered, not stranded.
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tab(tabID: UUID())),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    await store.finish()

    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func supersededDialogAnswersOnlyTheDisplacedCommand() async {
    let worktree = makeWorktree()
    var settings = SettingsFeature.State()
    settings.automatedActionPolicy = .never
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: makeRepositoriesState(worktree: worktree),
        settings: settings
      )
    ) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.tabExists = { _, _ in false }
      $0.terminalClient.send = { _ in }
    }
    store.exhaustivity = .off

    let (firstReadFD, firstWriteFD) = makePipe()
    defer { close(firstReadFD) }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: "one", id: nil)),
        source: .socket,
        responseFD: firstWriteFD,
        timeoutSeconds: 0
      )
    )

    // A second confirmable command supersedes the first one's dialog.
    let (secondReadFD, secondWriteFD) = makePipe()
    defer { close(secondReadFD) }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: "two", id: nil)),
        source: .socket,
        responseFD: secondWriteFD,
        timeoutSeconds: 0
      )
    )
    await store.finish()

    let superseded = readPipeJSON(firstReadFD)
    #expect(superseded?["ok"] as? Bool == false)
    #expect((superseded?["error"] as? String)?.localizedCaseInsensitiveContains("superseded") == true)
    // The displacing command owns the dialog now, so its fd stays open for it.
    #expect(readPipeJSON(secondReadFD) == nil)
    #expect(store.state.deeplinkInputConfirmation?.responseFD == secondWriteFD)
  }

  @Test(.dependencies) func deferredAckIsNotAnsweredEarlyWhileAnotherDialogIsOpen() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    var settings = SettingsFeature.State()
    settings.automatedActionPolicy = .never
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: makeRepositoriesState(worktree: worktree),
        settings: settings
      )
    ) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.tabExists = { _, candidate in candidate.rawValue == tabID }
      $0.terminalClient.tabCanRename = { _, _ in true }
      $0.terminalClient.send = { _ in }
    }
    store.exhaustivity = .off

    let (dialogReadFD, dialogWriteFD) = makePipe()
    defer { close(dialogReadFD) }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabNew(input: "omp", id: nil)),
        source: .socket,
        responseFD: dialogWriteFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.deeplinkInputConfirmation != nil)

    // A rename dispatched alongside the open dialog defers to its own completion.
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabRename(tabID: tabID, title: "review")),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    await store.finish()
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)
    #expect(readPipeJSON(readFD) == nil)

    await store.send(
      .terminalEvent(
        .tabRenamed(
          worktreeID: worktree.id, tabID: TabID(rawValue: tabID), applied: true))
    )
    await store.finish()

    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func tabRenameSocketDeeplinkTimesOutWhenEventNeverArrives() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let clock = TestClock()
    let store = makeStore(worktree: worktree, tabExists: true) {
      $0.terminalClient.tabCanRename = { _, _ in true }
      $0.continuousClock = clock
    }
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabRename(tabID: tabID, title: "review")),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 1
      )
    )
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)

    await clock.advance(by: .seconds(1))
    await store.finish()
    await store.skipReceivedActions()

    let response = readPipeJSON(readFD)
    #expect(response?["ok"] as? Bool == false)
    #expect((response?["error"] as? String)?.localizedCaseInsensitiveContains("timed out") == true)
    #expect(store.state.pendingCommandAcks.isEmpty)
  }

  @Test(.dependencies) func confirmedTabCloseFailsWhenTabVanishesWithMatchingAlert() async {
    let worktree = makeWorktree()
    let tabID = UUID()
    let tabExists = LockIsolated(false)
    let sent = LockIsolated<[TerminalClient.Command]>([])
    var settings = SettingsFeature.State()
    settings.automatedActionPolicy = .never
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: makeRepositoriesState(worktree: worktree),
        settings: settings
      )
    ) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.tabExists = { _, _ in tabExists.value }
      $0.terminalClient.send = { command in
        sent.withValue { $0.append(command) }
      }
    }
    store.exhaustivity = .off

    let (priorReadFD, priorWriteFD) = makePipe()
    defer { close(priorReadFD) }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tab(tabID: tabID)),
        source: .socket,
        responseFD: priorWriteFD,
        timeoutSeconds: 0
      )
    )
    await store.finish()
    #expect(readPipeJSON(priorReadFD)?["ok"] as? Bool == false)
    #expect(store.state.alert != nil)

    tabExists.withValue { $0 = true }
    let (closeReadFD, closeWriteFD) = makePipe()
    defer { close(closeReadFD) }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .tabDestroy(tabID: tabID)),
        source: .socket,
        responseFD: closeWriteFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.deeplinkInputConfirmation != nil)

    tabExists.withValue { $0 = false }
    await withKnownIssue("TCA @Presents dismiss tracking") {
      await store.send(
        .deeplinkInputConfirmation(
          .presented(
            .delegate(
              .confirm(
                worktreeID: worktree.id,
                action: .tabDestroy(tabID: tabID),
                alwaysAllow: false
              )
            )
          )
        )
      )
    }
    await store.finish()

    let response = readPipeJSON(closeReadFD)
    #expect(response?["ok"] as? Bool == false)
    #expect((response?["error"] as? String)?.localizedCaseInsensitiveContains("the tab could not be found") == true)
    #expect(!sent.value.contains { if case .destroyTab = $0 { true } else { false } })
  }

  // MARK: - worktree delete.

  @Test(.dependencies) func deleteSocketDeeplinkResolvesOnWorktreeDeleted() async {
    let worktree = makeWorktree()
    let store = makeStore(worktree: worktree, tabExists: true)
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    store.dependencies.gitClient.removeWorktree = { worktree, _ in worktree.workingDirectory }
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .delete),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)

    await store.send(
      .repositories(
        .worktreeDeleted(
          worktree.id, repositoryID: "/tmp/repo", selectionWasRemoved: false, nextSelection: nil)
      )
    )
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func deleteSocketDeeplinkFailsOnScriptCancellation() async {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let worktree = Worktree(
      location: .local(workingDirectory: root.appending(path: "feature"), repositoryRoot: root),
      kind: .git, name: "feature", detail: "", isAttached: false)
    let repository = Repository(location: .local(root), kind: .git, name: "repo", worktrees: [worktree])
    @Shared(.repositorySettings(root)) var settings
    $settings.withLock { $0.deleteScript = "echo cleaning" }
    var repositories = RepositoriesFeature.State()
    repositories.repositories = [repository]
    repositories.selection = .worktree(worktree.id)
    repositories.isInitialLoadComplete = true
    repositories.reconcileSidebarForTesting()
    let removals = LockIsolated(0)
    let initialState = AppFeature.State(repositories: repositories, settings: SettingsFeature.State())
    let store = TestStore(initialState: initialState) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.tabExists = { _, _ in true }
      $0.terminalClient.surfaceExists = { _, _, _ in true }
      $0.terminalClient.surfaceExistsInWorktree = { _, _ in true }
      $0.terminalClient.send = { _ in }
      $0.gitClient.removeWorktree = { _, _ in
        removals.withValue { $0 += 1 }
        return root
      }
    }
    store.exhaustivity = .off
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .delete),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)
    await store.receive(\.repositories.delegate.runBlockingScript)
    #expect(store.state.repositories.sidebarItems[id: worktree.id]?.lifecycle == .deletingScript)

    // Closing the delete-script tab reports a nil exit code (cancellation);
    // no `.worktreeDeleted` follows, so the ack must drain as a failure now.
    await store.send(
      .repositories(.deleteScriptCompleted(worktreeID: worktree.id, exitCode: nil, tabId: nil))
    )
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
    #expect(removals.value == 0)
  }

  @Test(.dependencies) func deleteSocketDeeplinkRejectsTerminatingWorktree() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    // A worktree already winding down no-ops in the reducer, so registering an
    // ack would strand the client: the command is rejected up front instead.
    repositoriesState.sidebarItems[id: worktree.id]?.lifecycle = .deleting
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: repositoriesState, settings: SettingsFeature.State())
    ) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.send = { _ in }
    }
    store.exhaustivity = .off

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .delete),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(store.state.alert != nil)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  // MARK: - worktree archive.

  @Test(.dependencies) func archiveSocketDeeplinkResolvesOnApply() async {
    let worktree = makeWorktree()
    // `@Shared(.repositorySettings)` is process-global; reset the archive script so
    // the flow runs straight to apply instead of a leaked blocking script.
    @Shared(.repositorySettings(worktree.repositoryRootURL, host: worktree.host)) var settings
    $settings.withLock { $0.archiveScript = "" }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: repositoriesState, settings: SettingsFeature.State())
    ) {
      AppFeature()
    } withDependencies: {
      $0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
    }
    store.exhaustivity = .off
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    // `.cliOnly` (default) bypasses for a socket command, so the archive runs
    // straight through (empty archive script -> apply) and drains ok.
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .archive),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)
    await store.receive(\.repositories.archiveWorktreeApplied)
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func archiveSocketDeeplinkResolvesAfterArchiving() async {
    let worktree = makeWorktree()
    @Shared(.repositorySettings(worktree.repositoryRootURL, host: worktree.host)) var settings
    $settings.withLock { $0.archiveScript = "echo archive" }
    defer { $settings.withLock { $0.archiveScript = "" } }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: repositoriesState, settings: SettingsFeature.State())
    ) {
      AppFeature()
    } withDependencies: {
      $0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
    }
    store.exhaustivity = .off
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    // A non-empty archive script parks the socket ack through the `.archiving`
    // lifecycle; the script's success then applies and drains the ack ok.
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .archive),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)
    await store.receive(\.repositories.archiveWorktreeConfirmed)
    await store.skipReceivedActions()

    await store.send(
      .repositories(.archiveScriptCompleted(worktreeID: worktree.id, exitCode: 0, tabId: nil)))
    await store.skipReceivedActions()
    await store.finish()

    #expect(store.state.repositories.isWorktreeArchived(worktree.id))
    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func archiveSocketDeeplinkFailsOnScriptCancellation() async {
    let worktree = makeWorktree()
    @Shared(.repositorySettings(worktree.repositoryRootURL, host: worktree.host)) var settings
    $settings.withLock { $0.archiveScript = "echo archive" }
    defer { $settings.withLock { $0.archiveScript = "" } }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: repositoriesState, settings: SettingsFeature.State())
    ) {
      AppFeature()
    } withDependencies: {
      $0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
    }
    store.exhaustivity = .off
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .archive),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    await store.receive(\.repositories.archiveWorktreeConfirmed)
    await store.skipReceivedActions()

    // A cancelled script (nil exit) has no apply to follow, so the ack drains failed.
    await store.send(
      .repositories(.archiveScriptCompleted(worktreeID: worktree.id, exitCode: nil, tabId: nil)))
    await store.skipReceivedActions()
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(store.state.repositories.isWorktreeArchived(worktree.id) == false)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func archiveAckResolvesOnApplied() async {
    let store = makeArchiveAckStore(worktree: makeWorktree())
    defer { close(store.readFD) }

    await store.store.send(.repositories(.archiveWorktreeApplied("/tmp/repo/wt-1")))
    await store.store.finish()

    #expect(store.store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(store.readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func archiveAckFailsOnApplyFailed() async {
    let store = makeArchiveAckStore(worktree: makeWorktree())
    defer { close(store.readFD) }

    await store.store.send(.repositories(.archiveWorktreeApplyFailed("/tmp/repo/wt-1")))
    await store.store.finish()

    #expect(store.store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(store.readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func archiveAckFailsOnScriptFailure() async {
    let store = makeArchiveAckStore(worktree: makeWorktree())
    defer { close(store.readFD) }

    // A non-zero archive script exit has no apply to follow, so the ack drains as
    // a failure now (nil would be a cancellation, also a failure).
    await store.store.send(
      .repositories(.archiveScriptCompleted(worktreeID: "/tmp/repo/wt-1", exitCode: 1, tabId: nil)))
    await store.store.finish()

    #expect(store.store.state.pendingCommandAcks.isEmpty)
    let response = readPipeJSON(store.readFD)
    #expect(response?["ok"] as? Bool == false)
    #expect((response?["error"] as? String)?.isEmpty == false)
  }

  @Test(.dependencies) func archiveSocketDeeplinkParksFDThenResolvesOnConfirm() async {
    let worktree = makeWorktree()
    @Shared(.repositorySettings(worktree.repositoryRootURL, host: worktree.host)) var repoSettings
    $repoSettings.withLock { $0.archiveScript = "" }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    var appState = AppFeature.State(
      repositories: repositoriesState, settings: SettingsFeature.State())
    appState.settings.automatedActionPolicy = .never
    let store = TestStore(initialState: appState) {
      AppFeature()
    } withDependencies: {
      $0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
    }
    store.exhaustivity = .off
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    // A prompting policy parks the fd on the dialog and registers no ack yet.
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .archive),
        source: .socket, responseFD: writeFD, timeoutSeconds: 0))
    #expect(store.state.deeplinkInputConfirmation?.responseFD == writeFD)
    #expect(store.state.pendingCommandAcks.isEmpty)

    // Confirming re-dispatches with bypass and holds the ack until the archive lands.
    await withKnownIssue("TCA @Presents dismiss tracking") {
      await store.send(
        .deeplinkInputConfirmation(
          .presented(.delegate(.confirm(worktreeID: worktree.id, action: .archive, alwaysAllow: false)))))
    }
    await store.receive(\.repositories.archiveWorktreeApplied)
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func archiveSocketDeeplinkCancelDrainsFailure() async {
    let worktree = makeWorktree()
    var appState = AppFeature.State(
      repositories: makeRepositoriesState(worktree: worktree), settings: SettingsFeature.State())
    appState.settings.automatedActionPolicy = .never
    let store = TestStore(initialState: appState) { AppFeature() }
    store.exhaustivity = .off
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .archive),
        source: .socket, responseFD: writeFD, timeoutSeconds: 0))
    #expect(store.state.deeplinkInputConfirmation?.responseFD == writeFD)

    await withKnownIssue("TCA @Presents dismiss tracking") {
      await store.send(.deeplinkInputConfirmation(.presented(.delegate(.cancel))))
    }
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
    #expect(store.state.repositories.archivedWorktreeIDs.isEmpty)
  }

  @Test(.dependencies) func alreadyArchivedSocketDeeplinkAcksSuccessWithoutDialog() async {
    let worktree = makeWorktree()
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    repositoriesState.$sidebar.withLock { sidebar in
      sidebar.archive(
        worktree: worktree.id, in: "/tmp/repo", from: .unpinned,
        at: Date(timeIntervalSince1970: 1))
    }
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: repositoriesState, settings: SettingsFeature.State())
    ) {
      AppFeature()
    }
    store.exhaustivity = .off
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    // Already archived: no dialog, no parked ack, immediate success.
    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .archive),
        source: .socket, responseFD: writeFD, timeoutSeconds: 0))
    await store.finish()

    #expect(store.state.deeplinkInputConfirmation == nil)
    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func archiveConfirmedRepoMissingDrainsFailure() async {
    let store = makeArchiveAckStore(worktree: makeWorktree())
    defer { close(store.readFD) }

    // Repository lookup fails: the confirmed handler must resolve the ack, not strand it.
    await store.store.send(.repositories(.archiveWorktreeConfirmed("/tmp/repo/wt-1", "/does/not/exist")))
    await store.store.receive(\.repositories.archiveWorktreeApplyFailed)
    await store.store.finish()

    #expect(store.store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(store.readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func archiveConfirmedAlreadyArchivedDrainsSuccess() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    repositoriesState.$sidebar.withLock { sidebar in
      sidebar.archive(
        worktree: worktree.id, in: "/tmp/repo", from: .unpinned,
        at: Date(timeIntervalSince1970: 1))
    }
    var initial = AppFeature.State(
      repositories: repositoriesState, settings: SettingsFeature.State())
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .worktreeArchived(worktreeID: worktree.id))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    // A worktree archived between dialog and confirm resolves the ack as success.
    await store.send(.repositories(.archiveWorktreeConfirmed(worktree.id, "/tmp/repo")))
    await store.receive(\.repositories.archiveWorktreeApplied)
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == true)
  }

  @Test(.dependencies) func archiveConfirmedTerminatingWorktreeDrainsFailure() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    // A concurrent delete moved the row to `.deleting` after the archive dialog opened.
    repositoriesState.sidebarItems[id: worktree.id]?.lifecycle = .deleting
    var initial = AppFeature.State(
      repositories: repositoriesState, settings: SettingsFeature.State())
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .worktreeArchived(worktreeID: worktree.id))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    // Confirming the stale dialog must not archive mid-teardown; it fails the ack.
    await store.send(.repositories(.archiveWorktreeConfirmed(worktree.id, "/tmp/repo")))
    await store.receive(\.repositories.archiveWorktreeApplyFailed)
    await store.finish()

    #expect(store.state.repositories.isWorktreeArchived(worktree.id) == false)
    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func archiveApplyRemovingRepoDrainsFailure() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    repositoriesState.sidebarItems[id: worktree.id]?.lifecycle = .archiving
    // Repo removal started while the archive script ran.
    repositoriesState.removingRepositoryIDs["/tmp/repo"] =
      RepositoriesFeature.RepositoryRemovalRecord(disposition: .folderTrash, batchID: UUID())
    var initial = AppFeature.State(
      repositories: repositoriesState, settings: SettingsFeature.State())
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .worktreeArchived(worktreeID: worktree.id))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    // Applying into a repo mid-removal must not record a false success.
    await store.send(.repositories(.archiveWorktreeApply(worktree.id, "/tmp/repo")))
    await store.receive(\.repositories.archiveWorktreeApplyFailed)
    await store.finish()

    #expect(store.state.repositories.isWorktreeArchived(worktree.id) == false)
    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func archiveScriptSuccessRepoMissingDrainsFailure() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    repositoriesState.sidebarItems[id: worktree.id]?.lifecycle = .archiving
    // The repository vanished while the archive script ran.
    repositoriesState.repositories = []
    var initial = AppFeature.State(
      repositories: repositoriesState, settings: SettingsFeature.State())
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .worktreeArchived(worktreeID: worktree.id))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    // Exit 0 but the worktree is gone: resolve the ack as failure instead of stranding it.
    await store.send(
      .repositories(.archiveScriptCompleted(worktreeID: worktree.id, exitCode: 0, tabId: nil)))
    await store.receive(\.repositories.archiveWorktreeApplyFailed)
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func archiveScriptSuccessAfterRepoRemovedDrainsFailure() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    // Completed repo removal reconciled the row away while the archive script ran,
    // so the exit-0 completion finds no row and no apply can follow.
    repositoriesState.repositories = []
    repositoriesState.sidebarItems.remove(id: worktree.id)
    var initial = AppFeature.State(
      repositories: repositoriesState, settings: SettingsFeature.State())
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .worktreeArchived(worktreeID: worktree.id))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    // The row vanished mid-script: resolve the ack as failure, not strand.
    await store.send(
      .repositories(.archiveScriptCompleted(worktreeID: worktree.id, exitCode: 0, tabId: nil)))
    await store.receive(\.repositories.archiveWorktreeApplyFailed)
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func repositoriesRemovedFailsParkedArchiveAck() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    repositoriesState.sidebarItems[id: worktree.id]?.lifecycle = .archiving
    var initial = AppFeature.State(
      repositories: repositoriesState, settings: SettingsFeature.State())
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .worktreeArchived(worktreeID: worktree.id))
    let store = TestStore(initialState: initial) {
      AppFeature()
    } withDependencies: {
      $0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
    }
    store.exhaustivity = .off

    // Removing the repo mid-archive fails the parked ack immediately; the later
    // ignored script completion would otherwise strand it until the watchdog.
    await store.send(.repositories(.repositoriesRemoved(["/tmp/repo"], selectionWasRemoved: false)))
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func staleScriptCompletionDoesNotFailNewerParkedAck() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer {
      close(readFD)
      close(writeFD)
    }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    // Healthy idle row: a new archive just parked its ack, before its confirm
    // marks the row archiving.
    var initial = AppFeature.State(
      repositories: repositoriesState, settings: SettingsFeature.State())
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .worktreeArchived(worktreeID: worktree.id))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    // A delayed exit-0 completion from an earlier operation must not fail the
    // newer ack; the row is still present, so it is ignored and left to resolve.
    await store.send(
      .repositories(.archiveScriptCompleted(worktreeID: worktree.id, exitCode: 0, tabId: nil)))
    await store.finish()

    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)
  }

  @Test(.dependencies) func staleFailedScriptCompletionDoesNotFailNewerParkedAck() async {
    await expectStaleCompletionKeepsNewerAckParked(exitCode: 1)
  }

  @Test(.dependencies) func staleCancelledScriptCompletionDoesNotFailNewerParkedAck() async {
    await expectStaleCompletionKeepsNewerAckParked(exitCode: nil)
  }

  /// A stale/duplicate completion from an earlier archive (any exit code) arriving
  /// on a present, non-archiving row must leave a newer parked ack untouched.
  private func expectStaleCompletionKeepsNewerAckParked(exitCode: Int?) async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer {
      close(readFD)
      close(writeFD)
    }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    var initial = AppFeature.State(
      repositories: repositoriesState, settings: SettingsFeature.State())
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .worktreeArchived(worktreeID: worktree.id))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    await store.send(
      .repositories(.archiveScriptCompleted(worktreeID: worktree.id, exitCode: exitCode, tabId: nil)))
    await store.finish()

    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)
  }

  @Test(.dependencies) func archiveSocketDeeplinkRejectsTerminatingWorktree() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }

    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    // A worktree already winding down no-ops in the reducer, so registering an
    // ack would strand the client: the command is rejected up front instead.
    repositoriesState.sidebarItems[id: worktree.id]?.lifecycle = .archiving
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: repositoriesState, settings: SettingsFeature.State())
    ) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.send = { _ in }
    }
    store.exhaustivity = .off

    await store.send(
      .deeplink(
        .worktree(id: worktree.id, action: .archive),
        source: .socket,
        responseFD: writeFD,
        timeoutSeconds: 0
      )
    )
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(store.state.alert != nil)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func archiveConfirmedRemovingRepoDrainsFailure() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer { close(readFD) }
    var repositoriesState = makeRepositoriesState(worktree: worktree)
    repositoriesState.reconcileSidebarForTesting()
    // Removal of the containing repo is in flight, so the confirmed archive
    // no-ops; it must still resolve the parked ack instead of stranding it.
    repositoriesState.removingRepositoryIDs["/tmp/repo"] =
      RepositoriesFeature.RepositoryRemovalRecord(disposition: .folderTrash, batchID: UUID())
    var initial = AppFeature.State(
      repositories: repositoriesState, settings: SettingsFeature.State())
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .worktreeArchived(worktreeID: worktree.id))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    await store.send(.repositories(.archiveWorktreeConfirmed(worktree.id, "/tmp/repo")))
    await store.receive(\.repositories.archiveWorktreeApplyFailed)
    await store.finish()

    #expect(store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(readFD)?["ok"] as? Bool == false)
  }

  /// Store with a single pending archive ack pre-seeded, returned with the pipe
  /// read end so the test can assert the drained response.
  private func makeArchiveAckStore(
    worktree: Worktree
  ) -> (store: TestStoreOf<AppFeature>, readFD: Int32) {
    let (readFD, writeFD) = makePipe()
    var initial = AppFeature.State(
      repositories: makeRepositoriesState(worktree: worktree),
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .worktreeArchived(worktreeID: worktree.id))
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off
    return (store, readFD)
  }

  // MARK: - folder delete.

  // Note: the success / failure outcomes of `repositoryRemovalCompleted` flow
  // through the removal aggregator, which requires a seeded removal batch
  // (the real confirm path always seeds one). The core resolver is a plain
  // switch over the outcome; its matching and drain are covered by the cancel
  // test below and the surface-split-failure test.
  @Test(.dependencies) func folderDeleteAckDrainsOnCancel() async {
    let store = makeFolderAckStore(match: .folderRemoved(repositoryID: "/tmp/repo"))
    defer { close(store.readFD) }

    await store.store.send(.repositories(.alert(.dismiss)))
    await store.store.finish()

    #expect(store.store.state.pendingCommandAcks.isEmpty)
    #expect(readPipeJSON(store.readFD)?["ok"] as? Bool == false)
  }

  @Test(.dependencies) func folderDeleteAckSurvivesUnrelatedDismissOnceRemoving() async {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    defer {
      close(readFD)
      close(writeFD)
    }
    var initial = AppFeature.State(
      repositories: makeRepositoriesState(worktree: worktree),
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: .folderRemoved(repositoryID: "/tmp/repo"))
    // Past confirmation: removal is in flight, so an unrelated alert dismissal
    // must not cancel the ack (it resolves on `repositoryRemovalCompleted`).
    initial.repositories.removingRepositoryIDs["/tmp/repo"] =
      RepositoriesFeature.RepositoryRemovalRecord(disposition: .folderTrash, batchID: UUID())
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off

    await store.send(.repositories(.alert(.dismiss)))
    await store.finish()

    #expect(store.state.pendingCommandAcks[id: writeFD] != nil)
  }

  // MARK: - surface split failure.

  @Test(.dependencies) func surfaceSplitFailureDrainsAck() async {
    let worktree = makeWorktree()
    let surfaceID = UUID()
    let store = makeFolderAckStore(
      match: .surfaceSplit(worktreeID: worktree.id, surfaceID: surfaceID))
    defer { close(store.readFD) }

    await store.store.send(
      .terminalEvent(
        .surfaceCreationFailed(
          worktreeID: worktree.id, attemptedID: surfaceID, message: "Could not create the split surface."
        )))
    await store.store.finish()

    #expect(store.store.state.pendingCommandAcks.isEmpty)
    let response = readPipeJSON(store.readFD)
    #expect(response?["ok"] as? Bool == false)
    #expect((response?["error"] as? String)?.isEmpty == false)
  }

  // MARK: - Helpers.

  /// Builds a store with a single pending ack pre-seeded, returning it with the
  /// pipe read end so the test can assert the drained response.
  private func makeFolderAckStore(
    match: AppFeature.CompletionMatch
  ) -> (store: TestStoreOf<AppFeature>, readFD: Int32) {
    let worktree = makeWorktree()
    let (readFD, writeFD) = makePipe()
    var initial = AppFeature.State(
      repositories: makeRepositoriesState(worktree: worktree),
      settings: SettingsFeature.State()
    )
    initial.pendingCommandAcks[id: writeFD] = AppFeature.PendingCommandAck(
      responseFD: writeFD, token: 1, match: match)
    let store = TestStore(initialState: initial) { AppFeature() }
    store.exhaustivity = .off
    return (store, readFD)
  }

  @Test(.dependencies) func worktreeDeletedRemovesItsLayoutWithTheResolvedRemoteHost() async {
    let host = RemoteHost(alias: "build-box")
    let worktree = makeWorktree()
    let repository = Repository(
      id: "/tmp/repo",
      rootURL: URL(fileURLWithPath: "/tmp/repo"),
      name: "repo",
      worktrees: [worktree],
      host: host
    )
    var repositoriesState = RepositoriesFeature.State()
    repositoriesState.repositories = [repository]
    repositoriesState.isInitialLoadComplete = true
    let sent = LockIsolated<[TerminalClient.Command]>([])
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: repositoriesState,
        settings: SettingsFeature.State()
      )
    ) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.send = { command in
        sent.withValue { $0.append(command) }
      }
    }
    store.exhaustivity = .off

    await store.send(
      .repositories(
        .worktreeDeleted(
          worktree.id, repositoryID: repository.id, selectionWasRemoved: false, nextSelection: nil)
      )
    )
    await store.finish()

    // The row is read before the repositories scope drops the worktree, so
    // the remote host must resolve; nil would strand the host-side session.
    let removal = sent.value.contains {
      if case .removeWorktreeLayout(let worktreeID, let remoteHost) = $0 {
        return worktreeID == worktree.id && remoteHost == host
      }
      return false
    }
    #expect(removal)
  }

  @Test(.dependencies) func archivingAWorktreeKeepsItsLayout() async {
    let worktree = makeWorktree()
    let sent = LockIsolated<[TerminalClient.Command]>([])
    let store = makeStore(worktree: worktree, tabExists: true) {
      $0.terminalClient.send = { command in
        sent.withValue { $0.append(command) }
      }
    }

    await store.send(.repositories(.archiveWorktreeApplied(worktree.id)))
    await store.finish()

    // Archiving must never tear the layout down; only deletion does.
    let removal = sent.value.contains {
      if case .removeWorktreeLayout = $0 { return true }
      return false
    }
    #expect(!removal)
  }

  private func makeWorktree() -> Worktree {
    Worktree(
      id: WorktreeID("/tmp/repo/wt-1"),
      name: "wt-1",
      detail: "detail",
      workingDirectory: URL(fileURLWithPath: "/tmp/repo/wt-1"),
      repositoryRootURL: URL(fileURLWithPath: "/tmp/repo"),
    )
  }

  private func makeRepositoriesState(worktree: Worktree) -> RepositoriesFeature.State {
    let repository = Repository(
      id: "/tmp/repo",
      rootURL: URL(fileURLWithPath: "/tmp/repo"),
      name: "repo",
      worktrees: [worktree],
    )
    var repositoriesState = RepositoriesFeature.State()
    repositoriesState.repositories = [repository]
    repositoriesState.selection = .worktree(worktree.id)
    repositoriesState.isInitialLoadComplete = true
    return repositoriesState
  }

  private func makeStore(
    worktree: Worktree,
    tabExists: Bool,
    _ extraDependencies: (inout DependencyValues) -> Void = { _ in }
  ) -> TestStoreOf<AppFeature> {
    let store = TestStore(
      initialState: AppFeature.State(
        repositories: makeRepositoriesState(worktree: worktree),
        settings: SettingsFeature.State()
      )
    ) {
      AppFeature()
    } withDependencies: {
      $0.terminalClient.tabExists = { _, _ in tabExists }
      $0.terminalClient.surfaceExists = { _, _, _ in tabExists }
      $0.terminalClient.surfaceExistsInWorktree = { _, _ in tabExists }
      $0.terminalClient.send = { _ in }
      extraDependencies(&$0)
    }
    store.exhaustivity = .off
    return store
  }

  private func pendingSendRequestID(_ store: TestStoreOf<AppFeature>, responseFD: Int32) -> Int {
    guard case .tabInputSent(let requestID)? = store.state.pendingCommandAcks[id: responseFD]?.match else {
      Issue.record("No pending tab send ack on fd \(responseFD)")
      return -1
    }
    return requestID
  }

  private func makePipe() -> (readFD: Int32, writeFD: Int32) {
    var fds: [Int32] = [0, 0]
    let result = fds.withUnsafeMutableBufferPointer { buf in
      Darwin.pipe(buf.baseAddress!)
    }
    precondition(result == 0, "pipe() failed")
    return (fds[0], fds[1])
  }

  /// Nil when the command left the fd unanswered. The read is non-blocking so an
  /// unanswered fd fails its test instead of wedging the suite on a blocked read.
  private func readPipeJSON(_ fileDescriptor: Int32) -> [String: Any]? {
    _ = fcntl(fileDescriptor, F_SETFL, fcntl(fileDescriptor, F_GETFL) | O_NONBLOCK)
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let bytesRead = buffer.withUnsafeMutableBufferPointer { buf in
        Darwin.read(fileDescriptor, buf.baseAddress!, buf.count)
      }
      guard bytesRead > 0 else { break }
      data.append(contentsOf: buffer.prefix(bytesRead))
    }
    guard !data.isEmpty else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }
}
