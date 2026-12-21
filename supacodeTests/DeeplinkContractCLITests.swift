import ConcurrencyExtras
import Foundation
import Testing

@testable import supacode

@MainActor
@Suite(.serialized)
struct DeeplinkContractCLITests {
  @Test(.timeLimit(.minutes(3)), arguments: DeeplinkContract.rows)
  func commandSendsTheDeeplinkTheAppParses(_ row: DeeplinkContract.Row) async throws {
    let directory = "/tmp/supacode-cli-\(UUID().uuidString)"
    let socketPath = "\(directory)/pid-1"
    let received = LockIsolated<URL?>(nil)
    let server = AgentHookSocketServer(socketPathOverride: socketPath)
    defer {
      server.shutdown()
      try? FileManager.default.removeItem(atPath: directory)
    }
    try #require(server.socketPath == socketPath)
    server.onCommand = { url, clientFD in
      received.setValue(url)
      AgentHookSocketServer.sendCommandResponse(clientFD: clientFD, ok: true)
    }
    server.onQuery = { _, _, clientFD in
      AgentHookSocketServer.sendQueryResponse(clientFD: clientFD, data: [])
    }

    let run = try await BundledCLI.run(
      arguments: row.arguments + ["--timeout", "30"],
      environment: ["SUPACODE_SOCKET_PATH": socketPath]
    )

    _ = run.succeeding()
    let url = try #require(received.value)
    #expect(DeeplinkClient.liveValue.parse(url) == row.deeplink, "\(url)")
  }

  @Test(arguments: [[], ["--branch", ""], ["--branch", "  "]])
  func worktreeReuseRequiresBranch(_ arguments: [String]) async throws {
    let run = try await BundledCLI.run(
      arguments: ["repo", "worktree-new", "--reuse-existing-branch"] + arguments, environment: [:])
    #expect(run.exitCode != 0)
    #expect(run.standardError.contains("--reuse-existing-branch requires --branch"))
  }

  @Test(.timeLimit(.minutes(3)))
  func everyCommandIsInTheContractOrExempt() async throws {
    let help = try await BundledCLI.run(arguments: ["--experimental-dump-help"], environment: [:]).succeeding()
    let root = try JSONDecoder().decode(HelpDump.self, from: Data(help.utf8)).command
    let commands = Set((root.subcommands ?? []).flatMap { $0.paths(under: []) })

    let covered = Set(DeeplinkContract.rows.map(\.command))
    #expect(covered.subtracting(commands) == [])
    #expect(commands.subtracting(covered) == DeeplinkContract.groups.union(DeeplinkContract.queries))
  }
}

nonisolated private struct HelpDump: Decodable {
  struct Command: Decodable {
    let commandName: String
    let subcommands: [Command]?

    func paths(under parent: [String]) -> [String] {
      let path = parent + [commandName]
      return [path.joined(separator: " ")] + (subcommands ?? []).flatMap { $0.paths(under: path) }
    }
  }

  let command: Command
}

nonisolated enum DeeplinkContract {
  struct Row: Sendable, CustomTestStringConvertible {
    let command: String
    let options: [String]
    let deeplink: Deeplink

    init(_ command: String, _ options: [String], _ deeplink: Deeplink) {
      self.command = command
      self.options = options
      self.deeplink = deeplink
    }

    var arguments: [String] { command.split(separator: " ").map(String.init) + options }
    var testDescription: String { arguments.joined(separator: " ") }
  }

  static let groups: Set<String> = ["worktree", "worktree script", "pane", "tab", "surface", "repo"]

  static let queries: Set<String> = [
    "help",
    "socket",
    "repo list",
    "worktree list",
    "worktree status",
    "worktree script list",
    "pane list",
    "tab list",
    "surface list",
  ]

  private static let worktreeFlag = ["-w", "%2Ftmp%2Frepo%2Fwt%2F"]
  private static let worktreeID: Worktree.ID = "/tmp/repo/wt"
  private static let repositoryFlag = ["-r", "%2Ftmp%2Frepo%2F"]
  private static let repositoryID: Repository.ID = "/tmp/repo/"
  private static let tab = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
  private static let pane = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
  private static let surface = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
  private static let created = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!

  private static func worktree(
    _ command: String,
    _ options: [String],
    _ action: Deeplink.WorktreeAction,
    background: Bool = false
  ) -> Row {
    Row(command, worktreeFlag + options, .worktree(id: worktreeID, action: action, background: background))
  }

  static let rows: [Row] = worktreeRows + paneRows + tabRows + surfaceRows + repositoryRows + settingsRows

  private static let worktreeRows: [Row] = [
    Row("open", [], .open),
    worktree("worktree focus", [], .select),
    worktree("worktree run", [], .run),
    worktree(
      "worktree run", ["-c", surface.uuidString, "--background"], .runScript(scriptID: surface), background: true),
    worktree("worktree stop", [], .stop),
    worktree("worktree stop", ["-c", surface.uuidString], .stopScript(scriptID: surface)),
    worktree("worktree archive", [], .archive),
    worktree("worktree unarchive", ["--background"], .unarchive, background: true),
    worktree("worktree delete", [], .delete),
    worktree("worktree pin", [], .pin),
    worktree("worktree unpin", [], .unpin),
    worktree(
      "worktree appearance", ["--title", "My Tree", "--color", "blue"], .appearance(title: "My Tree", color: "blue")),
  ]

  private static let paneRows: [Row] = [
    worktree("pane focus", ["-p", pane.uuidString], .paneFocus(token: pane)),
    worktree("pane focus", ["-d", "left"], .paneFocusDirection(direction: .left)),
    worktree(
      "pane split",
      ["-p", pane.uuidString, "-d", "v", "-i", "echo hi", "-n", created.uuidString],
      .paneSplit(token: pane, direction: .vertical, input: "echo hi", id: created)
    ),
    worktree("pane close", ["-p", pane.uuidString], .paneDestroy(token: pane)),
    worktree("pane zoom", ["-p", pane.uuidString], .paneZoom(token: pane)),
    worktree(
      "pane resize",
      ["-p", pane.uuidString, "-d", "right", "--amount", "200"],
      .paneResize(token: pane, direction: .right, amount: .points(200))
    ),
    worktree(
      "pane resize",
      ["-p", pane.uuidString, "-d", "down", "--ratio", "0.25"],
      .paneResize(token: pane, direction: .down, amount: .ratio(0.25))
    ),
    worktree(
      "pane resize", ["-p", pane.uuidString, "-d", "up"], .paneResize(token: pane, direction: .up, amount: nil)),
    worktree("pane equalize", [], .paneEqualize),
    worktree("pane window", ["-p", pane.uuidString], .paneWindow(token: pane)),
  ]

  private static let tabRows: [Row] = [
    worktree("tab focus", ["-t", tab.uuidString], .tab(tabID: tab)),
    worktree(
      "tab new",
      ["-i", "ls -la", "-n", created.uuidString, "--title", "Build & Run", "-p", pane.uuidString, "--background"],
      .tabNew(input: "ls -la", id: created, title: "Build & Run", pane: pane),
      background: true
    ),
    worktree(
      "tab rename", ["-t", tab.uuidString, "--title", "a b&c=d"], .tabRename(tabID: tab, title: "a b&c=d")),
    worktree(
      "tab send",
      ["-t", tab.uuidString, "-i", #"echo "x" && y"#],
      .tabSend(tabID: tab, input: #"echo "x" && y"#)
    ),
    worktree("tab move", ["-t", tab.uuidString, "-d", "up"], .tabMove(tabID: tab, direction: .up)),
    worktree("tab close", ["-t", tab.uuidString], .tabDestroy(tabID: tab)),
  ]

  private static let surfaceRows: [Row] = [
    worktree(
      "surface focus",
      ["-t", tab.uuidString, "-s", surface.uuidString, "-i", "pwd"],
      .surface(tabID: tab, surfaceID: surface, input: "pwd")
    ),
    worktree(
      "surface split",
      ["-t", tab.uuidString, "-s", surface.uuidString, "-d", "h", "-n", created.uuidString],
      .surfaceSplit(tabID: tab, surfaceID: surface, direction: .horizontal, input: nil, id: created)
    ),
    worktree(
      "surface close",
      ["-t", tab.uuidString, "-s", surface.uuidString],
      .surfaceDestroy(tabID: tab, surfaceID: surface)
    ),
  ]

  private static let repositoryRows: [Row] = [
    Row("repo open", ["/tmp/some repo"], .repoOpen(path: URL(fileURLWithPath: "/tmp/some repo"))),
    Row(
      "repo worktree-new",
      repositoryFlag + [
        "--branch", "feat/x", "--base", "origin/main", "--upstream", "origin/feat/x", "--fetch",
        "--name", "wt-x", "--location", "/tmp/wts/x", "--pin", "--background",
      ],
      .repoWorktreeNew(
        repositoryID: repositoryID,
        branch: "feat/x",
        baseRef: "origin/main",
        upstream: "origin/feat/x",
        fetchOrigin: true,
        worktreeName: "wt-x",
        worktreePath: "/tmp/wts/x",
        background: true,
        pin: true
      )
    ),
    Row(
      "repo worktree-new",
      repositoryFlag + ["--branch", "feat/x", "--reuse-existing-branch"],
      .repoWorktreeNew(
        repositoryID: repositoryID, branch: "feat/x", baseRef: nil, fetchOrigin: false,
        worktreeName: nil, worktreePath: nil, reuseExistingBranch: true)
    ),
    Row(
      "repo worktree-new",
      repositoryFlag + ["--no-upstream"],
      .repoWorktreeNew(
        repositoryID: repositoryID,
        branch: nil,
        baseRef: nil,
        upstream: "",
        fetchOrigin: false,
        worktreeName: nil,
        worktreePath: nil
      )
    ),
  ]

  private static let settingsRows: [Row] = [
    Row("settings", [], .settings(section: nil)),
    Row("settings general", [], .settings(section: .general)),
    Row("settings notifications", [], .settings(section: .notifications)),
    Row("settings worktrees", [], .settings(section: .worktrees)),
    Row("settings developer", [], .settings(section: .developer)),
    Row("settings shortcuts", [], .settings(section: .shortcuts)),
    Row("settings scripts", [], .settings(section: .scripts)),
    Row("settings updates", [], .settings(section: .updates)),
    Row("settings forges", [], .settings(section: .forges)),
    Row("settings github", [], .settings(section: .github)),
    Row("settings repo", repositoryFlag, .settingsRepo(repositoryID: repositoryID)),
    Row("settings repo scripts", repositoryFlag, .settingsRepoScripts(repositoryID: repositoryID)),
  ]
}
