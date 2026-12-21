import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import IdentifiedCollections
import Sharing
import SupacodeSettingsShared
import Testing

@testable import supacode

@MainActor
struct RepositoriesFeatureBranchReuseTests {
  private let repoURL = URL(fileURLWithPath: "/tmp/reuse-repo")
  private var repoID: Repository.ID { RepositoryID(repoURL.path(percentEncoded: false)) }

  private func makeState() -> RepositoriesFeature.State {
    let mainWorktree = Worktree(
      id: WorktreeID(repoURL.path(percentEncoded: false)),
      name: "main",
      detail: "",
      workingDirectory: repoURL,
      repositoryRootURL: repoURL
    )
    var state = RepositoriesFeature.State()
    state.repositories = [
      Repository(id: repoID, rootURL: repoURL, name: "reuse-repo", worktrees: [mainWorktree])
    ]
    state.repositoryRoots = [repoURL]
    return state
  }

  @Test(.dependencies) func reuseChecksOutTheBranchWithoutBaseFetchOrUpstream() async {
    struct StreamCall: Equatable {
      let baseRef: String
      let directoryOverride: URL?
    }
    let streamCall = LockIsolated<StreamCall?>(nil)
    let supaignoreRef = LockIsolated<String?>(nil)
    let expectedDirectory = SupacodePaths.worktreeBaseDirectory(
      for: repoURL, globalDefaultPath: "/tmp/reuse-base", repositoryOverridePath: nil
    ).appending(path: "feature-x", directoryHint: .isDirectory)
    let created = Worktree(
      id: WorktreeID(expectedDirectory.path(percentEncoded: false)),
      name: "feature-x",
      detail: "",
      workingDirectory: expectedDirectory,
      repositoryRootURL: repoURL
    )
    @Shared(.settingsFile) var settingsFile
    $settingsFile.withLock {
      $0.global.defaultWorktreeBaseDirectoryPath = "/tmp/reuse-base"
      $0.global.copyIgnoredOnWorktreeCreate = true
    }
    let store = TestStore(initialState: makeState()) {
      RepositoriesFeature()
    } withDependencies: {
      $0.uuid = .incrementing
      $0.gitClient.localBranchNames = { _ in ["main", "feature-x"] }
      $0.gitClient.branchAvailability = { _, _ in .reusable }
      $0.gitClient.isValidBranchName = { _, _ in true }
      $0.gitClient.isBareRepository = { _ in false }
      $0.gitClient.ignoredFileCount = { _ in 0 }
      $0.gitClient.untrackedFileCount = { _ in 0 }
      $0.gitClient.resolveSupaignore = { _, ref, _, _ in
        supaignoreRef.setValue(ref)
        return .absent
      }
      $0.gitClient.createWorktreeStream = { _, _, _, _, _, baseRef, directoryOverride in
        streamCall.setValue(StreamCall(baseRef: baseRef, directoryOverride: directoryOverride))
        return AsyncThrowingStream { continuation in
          continuation.yield(
            .outputLine(ShellStreamLine(source: .stderr, text: "Preparing worktree (checking out 'feature-x')")))
          continuation.yield(.finished(created))
          continuation.finish()
        }
      }
      $0.gitClient.worktrees = { _ in [created] }
    }
    store.exhaustivity = .off

    await store.send(
      .createWorktreeInRepository(
        repositoryID: repoID,
        nameSource: .explicit("feature-x"),
        baseRefSource: .explicit("origin/main"),
        upstream: .branch("origin/feature-x"),
        fetchOrigin: true,
        reuseExistingBranch: true
      )
    )
    await store.receive(\.createRandomWorktreeSucceeded)
    await store.finish()

    #expect(streamCall.value == StreamCall(baseRef: "refs/heads/feature-x", directoryOverride: expectedDirectory))
    #expect(supaignoreRef.value == "refs/heads/feature-x")
  }

  @Test(.dependencies, arguments: [true, false])
  func reuseRequiresTheBranchAtBothChecks(missingInitially: Bool) async {
    let branchDeleted = LockIsolated(missingInitially)
    let streamStarted = LockIsolated(false)
    let store = TestStore(initialState: makeState()) {
      RepositoriesFeature()
    } withDependencies: {
      $0.uuid = .incrementing
      $0.gitClient.localBranchNames = { _ in branchDeleted.value ? ["main"] : ["main", "feature-x"] }
      $0.gitClient.branchAvailability = { _, _ in
        defer { branchDeleted.setValue(true) }
        return branchDeleted.value ? .absent : .reusable
      }
      $0.gitClient.isValidBranchName = { _, _ in true }
      $0.gitClient.isBareRepository = { _ in false }
      $0.gitClient.ignoredFileCount = { _ in 0 }
      $0.gitClient.untrackedFileCount = { _ in 0 }
      $0.gitClient.createWorktreeStream = { _, _, _, _, _, _, _ in
        streamStarted.setValue(true)
        return AsyncThrowingStream { $0.finish() }
      }
    }
    store.exhaustivity = .off

    await store.send(
      .createWorktreeInRepository(
        repositoryID: repoID,
        nameSource: .explicit("feature-x"),
        baseRefSource: .explicit("origin/main"),
        fetchOrigin: false,
        reuseExistingBranch: true
      )
    )
    await store.receive(\.createRandomWorktreeFailed)
    await store.finish()

    #expect(!streamStarted.value)
    #expect(store.state.alert?.title == TextState("Local branch not found"))
  }

  @Test(.dependencies, arguments: [true, false])
  func reuseRejectsAnotherCheckoutBeforeCopyingFiles(atRequestedPath: Bool) async {
    @Shared(.settingsFile) var settingsFile
    $settingsFile.withLock { $0.global.copyIgnoredOnWorktreeCreate = true }
    let copied = LockIsolated(false)
    let store = TestStore(initialState: makeState()) {
      RepositoriesFeature()
    } withDependencies: {
      $0.uuid = .incrementing
      $0.gitClient.localBranchNames = { _ in ["main", "feature-x"] }
      $0.gitClient.branchAvailability = { _, _ in .reusable }
      $0.gitClient.isValidBranchName = { _, _ in true }
      $0.gitClient.isBareRepository = { _ in false }
      $0.gitClient.resolveSupaignore = { _, _, _, _ in .resolved(EffectiveSupaignorePatterns("build/\n")!) }
      $0.gitClient.worktreeCopyPlan = { _, _, _, _ in
        .survivors(ignoredCandidates: [".env"], untrackedCandidates: [], excluded: [])
      }
      $0.gitClient.copyWorktreeArtifacts = { _, _, _ in
        copied.setValue(true)
        return .init(copied: 1, failed: 0, firstErrorDescription: nil)
      }
      $0.gitClient.createWorktreeStream = { name, root, _, _, _, _, target in
        let elsewhere = URL(filePath: "/tmp/elsewhere/feature-x")
        let path = atRequestedPath ? target! : elsewhere
        let existing = Worktree(
          location: .local(workingDirectory: path, repositoryRoot: root), kind: .git, name: name, detail: "",
          createdAt: nil)
        return AsyncThrowingStream { continuation in
          continuation.yield(.finished(existing))
          continuation.finish()
        }
      }
    }
    store.exhaustivity = .off

    await store.send(
      .createWorktreeInRepository(
        repositoryID: repoID, nameSource: .explicit("feature-x"), baseRefSource: .repositorySetting,
        fetchOrigin: false, reuseExistingBranch: true))
    await store.receive(\.createRandomWorktreeFailed)
    await store.finish()

    #expect(!copied.value)
    #expect(store.state.alert?.title == TextState("Branch already checked out"))
    #expect(store.state.pendingWorktrees.isEmpty)
    #expect(store.state.repositories[id: repoID]?.worktrees.map(\.name) == ["main"])
  }
}
