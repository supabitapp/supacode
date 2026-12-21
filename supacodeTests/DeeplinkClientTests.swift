import Foundation
import Testing

@testable import supacode

@MainActor
struct DeeplinkClientTests {
  private let parse = DeeplinkClient.liveValue.parse

  // MARK: - Open.

  @Test func emptyURLReturnsOpen() {
    let url = URL(string: "supacode://")!
    #expect(parse(url) == .open)
  }

  @Test func helpURLReturnsHelp() {
    let url = URL(string: "supacode://help")!
    #expect(parse(url) == .help)
  }

  @Test func wrongSchemeReturnsNil() {
    let url = URL(string: "https://worktree/abc/select")!
    #expect(parse(url) == nil)
  }

  // MARK: - Background opt-out.

  @Test func backgroundQueryItemSuppressesFocus() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/delete?background=true")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .delete, background: true))
  }

  @Test func backgroundDefaultsToFocusingWhenAbsent() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/delete")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .delete, background: false))
  }

  /// Only a literal `true` suppresses focus, so a typo can't silently stop
  /// focusing the way an `!= "false"` reading would.
  @Test(arguments: ["background=banana", "background", "background=", "background=false", "background=TRUE"])
  func malformedBackgroundValueStillFocuses(_ query: String) {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/delete?\(query)")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .delete, background: false))
  }

  @Test func backgroundAppliesToTabNewAlongsideItsOwnParams() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/tab/new?input=ls&background=true")!
    #expect(
      parse(url)
        == .worktree(id: "/tmp/repo/wt-1", action: .tabNew(input: "ls", id: nil, title: nil), background: true)
    )
  }

  @Test func backgroundAppliesToRepoWorktreeNew() {
    let encoded = "%2Ftmp%2Frepo"
    let url = URL(string: "supacode://repo/\(encoded)/worktree/new?branch=feat&background=true")!
    #expect(
      parse(url)
        == .repoWorktreeNew(
          repositoryID: "/tmp/repo",
          branch: "feat",
          baseRef: nil,
          fetchOrigin: false,
          worktreeName: nil,
          worktreePath: nil,
          background: true
        )
    )
  }

  // MARK: - Worktree actions.

  @Test func worktreeRun() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/run")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .run))
  }

  @Test func worktreeArchive() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/archive")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .archive))
  }

  @Test func worktreeUnarchive() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/unarchive")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .unarchive))
  }

  @Test func worktreeDelete() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/delete")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .delete))
  }

  @Test func worktreePin() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/pin")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .pin))
  }

  @Test func worktreeUnpin() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/unpin")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .unpin))
  }

  @Test func worktreeAppearanceTitleAndColor() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/appearance?title=Custom&color=red")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .appearance(title: "Custom", color: "red")))
  }

  @Test func worktreeAppearancePercentEncodedValues() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/appearance?title=Hello%20World&color=%23A1B2C3")!
    #expect(
      parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .appearance(title: "Hello World", color: "#A1B2C3"))
    )
  }

  @Test func worktreeAppearanceColorOnly() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/appearance?color=none")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .appearance(title: nil, color: "none")))
  }

  @Test func worktreeAppearanceEmptyTitleIsPreservedForClearing() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/appearance?title=")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .appearance(title: "", color: nil)))
  }

  @Test func worktreeAppearanceMissingQueryReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/appearance")!
    #expect(parse(url) == nil)
  }

  @Test func worktreeAppearanceEmptyColorIsPreservedForValidation() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/appearance?color=")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .appearance(title: nil, color: "")))
  }

  @Test func worktreeAppearanceIDWithTrailingSlashIsNormalized() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1%2F"
    let url = URL(string: "supacode://worktree/\(encoded)/appearance?color=red")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .appearance(title: nil, color: "red")))
  }

  @Test func worktreeMissingActionDefaultsToSelect() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .select))
  }

  @Test func worktreeUnknownActionReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/explode")!
    #expect(parse(url) == nil)
  }

  // MARK: - Tab actions.

  @Test func worktreeTabWithValidUUID() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/tab/550E8400-E29B-41D4-A716-446655440000")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .tab(tabID: tabUUID)))
  }

  @Test func worktreeTabWithInvalidUUIDReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/tab/not-a-uuid")!
    #expect(parse(url) == nil)
  }

  @Test func worktreeTabWithoutTabIDReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/tab")!
    #expect(parse(url) == nil)
  }

  @Test func worktreeTabNewWithoutInput() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/tab/new")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .tabNew(input: nil, id: nil)))
  }

  @Test func worktreeTabNewWithInput() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/tab/new?input=echo%20hello")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .tabNew(input: "echo hello", id: nil)))
  }

  @Test func worktreeTabNewWithTitle() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/tab/new?title=implement%20work")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .tabNew(input: nil, id: nil, title: "implement work")
        )
    )
  }

  @Test func worktreeTabNewWithPaneAnchor() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let pane = UUID()
    let url = URL(string: "supacode://worktree/\(encoded)/tab/new?pane=\(pane.uuidString)")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .tabNew(input: nil, id: nil, pane: pane)
        )
    )
  }

  @Test func worktreeTabNewWithMalformedPaneFailsTheParse() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    // A silent fallback would land the tab in a pane the caller never named.
    let url = URL(string: "supacode://worktree/\(encoded)/tab/new?pane=not-a-uuid")!
    #expect(parse(url) == nil)
  }

  @Test func worktreeTabRename() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/rename?title=review")!
    #expect(
      parse(url)
        == .worktree(id: "/tmp/repo/wt-1", action: .tabRename(tabID: tabUUID, title: "review"))
    )
  }

  @Test func worktreeTabRenameWithEmptyTitle() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/rename?title=")!
    #expect(
      parse(url)
        == .worktree(id: "/tmp/repo/wt-1", action: .tabRename(tabID: tabUUID, title: ""))
    )
  }

  @Test func worktreeTabRenameWithValuelessTitle() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/rename?title")!
    #expect(
      parse(url)
        == .worktree(id: "/tmp/repo/wt-1", action: .tabRename(tabID: tabUUID, title: ""))
    )
  }

  @Test func worktreeTabRenameWithoutTitleReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/rename")!
    #expect(parse(url) == nil)
  }

  @Test func worktreeTabDestroy() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/destroy")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .tabDestroy(tabID: tabUUID)))
  }

  // MARK: - Surface actions.

  @Test func worktreeSurfaceFocus() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let surfaceUUID = UUID(uuidString: "660E8400-E29B-41D4-A716-446655440000")!
    let url = URL(
      string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/surface/\(surfaceUUID.uuidString)"
    )!
    #expect(
      parse(url)
        == .worktree(id: "/tmp/repo/wt-1", action: .surface(tabID: tabUUID, surfaceID: surfaceUUID, input: nil))
    )
  }

  @Test func worktreeSurfaceFocusWithInput() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let surfaceUUID = UUID(uuidString: "660E8400-E29B-41D4-A716-446655440000")!
    let url = URL(
      string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/surface/\(surfaceUUID.uuidString)?input=ls"
    )!
    #expect(
      parse(url)
        == .worktree(id: "/tmp/repo/wt-1", action: .surface(tabID: tabUUID, surfaceID: surfaceUUID, input: "ls"))
    )
  }

  @Test func worktreeSurfaceSplitHorizontal() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let surfaceUUID = UUID(uuidString: "660E8400-E29B-41D4-A716-446655440000")!
    let base = "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)"
    let url = URL(string: "\(base)/surface/\(surfaceUUID.uuidString)/split?direction=horizontal")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .surfaceSplit(
            tabID: tabUUID, surfaceID: surfaceUUID, direction: .horizontal, input: nil, id: nil
          ),
        )
    )
  }

  @Test func worktreeSurfaceSplitVerticalWithInput() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let surfaceUUID = UUID(uuidString: "660E8400-E29B-41D4-A716-446655440000")!
    let base = "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)"
    let url = URL(string: "\(base)/surface/\(surfaceUUID.uuidString)/split?direction=vertical&input=echo%20hi")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .surfaceSplit(
            tabID: tabUUID, surfaceID: surfaceUUID, direction: .vertical, input: "echo hi", id: nil),
        )
    )
  }

  @Test func worktreeSurfaceSplitDefaultsToHorizontal() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let surfaceUUID = UUID(uuidString: "660E8400-E29B-41D4-A716-446655440000")!
    let url = URL(
      string:
        "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/surface/\(surfaceUUID.uuidString)/split"
    )!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .surfaceSplit(tabID: tabUUID, surfaceID: surfaceUUID, direction: .horizontal, input: nil, id: nil),
        )
    )
  }

  @Test func worktreeSurfaceInvalidUUIDReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(
      string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/surface/not-a-uuid"
    )!
    #expect(parse(url) == nil)
  }

  // MARK: - Pane actions.

  private let encoded = "%2Ftmp%2Frepo%2Fwt-1"
  private let paneUUID = UUID(uuidString: "770E8400-E29B-41D4-A716-446655440000")!

  @Test func worktreePaneFocus() {
    let url = URL(string: "supacode://worktree/\(encoded)/pane/\(paneUUID.uuidString)")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .paneFocus(token: paneUUID)))
  }

  @Test(arguments: [("left", TerminalSplitMenuDirection.left), ("right", .right), ("up", .up), ("down", .down)])
  func worktreePaneFocusDirection(_ raw: String, _ expected: TerminalSplitMenuDirection) {
    let url = URL(string: "supacode://worktree/\(encoded)/pane/focus?direction=\(raw)")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .paneFocusDirection(direction: expected)))
  }

  @Test func worktreePaneFocusInvalidDirectionReturnsNil() {
    let url = URL(string: "supacode://worktree/\(encoded)/pane/focus?direction=sideways")!
    #expect(parse(url) == nil)
  }

  @Test func worktreePaneSplitVerticalWithInput() {
    let url = URL(
      string: "supacode://worktree/\(encoded)/pane/\(paneUUID.uuidString)/split?direction=vertical&input=echo%20hi")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .paneSplit(token: paneUUID, direction: .vertical, input: "echo hi", id: nil)
        )
    )
  }

  @Test func worktreePaneSplitDefaultsToHorizontal() {
    let url = URL(string: "supacode://worktree/\(encoded)/pane/\(paneUUID.uuidString)/split")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .paneSplit(token: paneUUID, direction: .horizontal, input: nil, id: nil)
        )
    )
  }

  @Test func worktreePaneDestroyZoomWindow() {
    let id = WorktreeID("/tmp/repo/wt-1")
    let base = "supacode://worktree/\(encoded)/pane/\(paneUUID.uuidString)"
    #expect(parse(URL(string: "\(base)/destroy")!) == .worktree(id: id, action: .paneDestroy(token: paneUUID)))
    #expect(parse(URL(string: "\(base)/zoom")!) == .worktree(id: id, action: .paneZoom(token: paneUUID)))
    #expect(parse(URL(string: "\(base)/window")!) == .worktree(id: id, action: .paneWindow(token: paneUUID)))
  }

  @Test func worktreePaneResizeCarriesDirectionAndAmount() {
    let url = URL(
      string: "supacode://worktree/\(encoded)/pane/\(paneUUID.uuidString)/resize?direction=right&amount=120")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .paneResize(token: paneUUID, direction: .right, amount: .points(120))
        )
    )
  }

  @Test func worktreePaneResizeCarriesRatio() {
    let url = URL(
      string: "supacode://worktree/\(encoded)/pane/\(paneUUID.uuidString)/resize?direction=left&ratio=0.4")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .paneResize(token: paneUUID, direction: .left, amount: .ratio(0.4))
        )
    )
  }

  @Test func worktreePaneResizeWithoutAmountLeavesTheStepToTheApp() {
    let url = URL(string: "supacode://worktree/\(encoded)/pane/\(paneUUID.uuidString)/resize?direction=u")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .paneResize(token: paneUUID, direction: .up, amount: nil)
        )
    )
  }

  @Test(arguments: [
    "direction=sideways", "amount=120", "direction=left&amount=0", "direction=left&amount=-5",
    "direction=left&amount=abc", "direction=left&amount=70000", "direction=left&ratio=0.05",
    "direction=left&ratio=0.95", "direction=left&ratio=abc", "direction=left&amount=10&ratio=0.4",
    "direction=left&ratio", "direction=left&amount=120&ratio", "direction=left&amount",
  ])
  func worktreePaneResizeInvalidQueryReturnsNil(_ query: String) {
    let url = URL(string: "supacode://worktree/\(encoded)/pane/\(paneUUID.uuidString)/resize?\(query)")!
    #expect(parse(url) == nil)
  }

  @Test func worktreePaneEqualize() {
    let url = URL(string: "supacode://worktree/\(encoded)/pane/equalize")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .paneEqualize))
  }

  @Test func worktreePaneInvalidTokenReturnsNil() {
    let url = URL(string: "supacode://worktree/\(encoded)/pane/not-a-uuid/zoom")!
    #expect(parse(url) == nil)
  }

  @Test func worktreePaneSplitInvalidIdReturnsNil() {
    let url = URL(string: "supacode://worktree/\(encoded)/pane/\(paneUUID.uuidString)/split?id=not-a-uuid")!
    #expect(parse(url) == nil)
  }

  @Test func worktreeTabMove() {
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/move?direction=right")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .tabMove(tabID: tabUUID, direction: .right)))
  }

  @Test func worktreeTabMoveInvalidDirectionReturnsNil() {
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/move?direction=sideways")!
    #expect(parse(url) == nil)
  }

  @Test func worktreeTabSend() {
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/send?input=run%20the%20tests")!
    #expect(
      parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .tabSend(tabID: tabUUID, input: "run the tests")))
  }

  @Test func worktreeTabSendInBackground() {
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let url = URL(
      string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/send?input=ls&background=true")!
    #expect(
      parse(url)
        == .worktree(id: "/tmp/repo/wt-1", action: .tabSend(tabID: tabUUID, input: "ls"), background: true))
  }

  @Test func worktreeTabSendWithoutInputReturnsNil() {
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    for query in ["", "?input="] {
      let url = URL(string: "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)/send\(query)")!
      #expect(parse(url) == nil)
    }
  }

  // MARK: - Repo actions.

  @Test func repoOpen() {
    let url = URL(string: "supacode://repo/open?path=%2Ftmp%2Fmy-repo")!
    #expect(parse(url) == .repoOpen(path: URL(fileURLWithPath: "/tmp/my-repo")))
  }

  @Test func repoOpenMissingPathReturnsNil() {
    let url = URL(string: "supacode://repo/open")!
    #expect(parse(url) == nil)
  }

  @Test func repoWorktreeNewWithBranch() {
    let repoEncoded = "%2Ftmp%2Frepo"
    let url = URL(
      string: "supacode://repo/\(repoEncoded)/worktree/new?branch=feature-x&base=main&fetch=true"
    )!
    #expect(
      parse(url)
        == .repoWorktreeNew(
          repositoryID: "/tmp/repo",
          branch: "feature-x",
          baseRef: "main",
          fetchOrigin: true,
          worktreeName: nil,
          worktreePath: nil
        )
    )
  }

  @Test func repoWorktreeNewWithNameAndLocation() {
    let repoEncoded = "%2Ftmp%2Frepo"
    let url = URL(
      string:
        "supacode://repo/\(repoEncoded)/worktree/new?branch=feature%2Ffoo&name=feature_foo&location=%7E%2FRepos"
    )!
    #expect(
      parse(url)
        == .repoWorktreeNew(
          repositoryID: "/tmp/repo",
          branch: "feature/foo",
          baseRef: nil,
          fetchOrigin: false,
          worktreeName: "feature_foo",
          worktreePath: "~/Repos"
        )
    )
  }

  @Test func repoWorktreeNewWithPin() {
    let repoEncoded = "%2Ftmp%2Frepo"
    let url = URL(
      string: "supacode://repo/\(repoEncoded)/worktree/new?branch=feature-x&pin=true"
    )!
    #expect(
      parse(url)
        == .repoWorktreeNew(
          repositoryID: "/tmp/repo",
          branch: "feature-x",
          baseRef: nil,
          fetchOrigin: false,
          worktreeName: nil,
          worktreePath: nil,
          pin: true
        )
    )
  }

  @Test func repoWorktreeNewWithReuseExistingBranch() {
    let repoEncoded = "%2Ftmp%2Frepo"
    let url = URL(
      string: "supacode://repo/\(repoEncoded)/worktree/new?branch=feature-x&reuse-existing-branch=true"
    )!
    #expect(
      parse(url)
        == .repoWorktreeNew(
          repositoryID: "/tmp/repo",
          branch: "feature-x",
          baseRef: nil,
          fetchOrigin: false,
          worktreeName: nil,
          worktreePath: nil,
          reuseExistingBranch: true
        )
    )
  }

  @Test(arguments: ["", "&branch", "&branch=", "&branch=%20%09"])
  func repoWorktreeReuseRequiresBranch(_ query: String) {
    let url = URL(string: "supacode://repo/%2Ftmp%2Frepo/worktree/new?reuse-existing-branch=true\(query)")!
    #expect(parse(url) == nil)
  }

  @Test func repoWorktreeNewWithUpstream() {
    let repoEncoded = "%2Ftmp%2Frepo"
    let url = URL(
      string: "supacode://repo/\(repoEncoded)/worktree/new?branch=feature-x&upstream=origin%2Ffeature-x"
    )!
    #expect(
      parse(url)
        == .repoWorktreeNew(
          repositoryID: "/tmp/repo",
          branch: "feature-x",
          baseRef: nil,
          upstream: "origin/feature-x",
          fetchOrigin: false,
          worktreeName: nil,
          worktreePath: nil
        )
    )
  }

  @Test func repoWorktreeNewKeepsEmptyUpstreamDistinctFromOmitted() {
    let repoEncoded = "%2Ftmp%2Frepo"
    let url = URL(
      string: "supacode://repo/\(repoEncoded)/worktree/new?branch=feature-x&upstream="
    )!
    #expect(
      parse(url)
        == .repoWorktreeNew(
          repositoryID: "/tmp/repo",
          branch: "feature-x",
          baseRef: nil,
          upstream: "",
          fetchOrigin: false,
          worktreeName: nil,
          worktreePath: nil
        )
    )
  }

  @Test func repoWorktreeNewWithoutBranch() {
    let repoEncoded = "%2Ftmp%2Frepo"
    let url = URL(string: "supacode://repo/\(repoEncoded)/worktree/new")!
    #expect(
      parse(url)
        == .repoWorktreeNew(
          repositoryID: "/tmp/repo",
          branch: nil,
          baseRef: nil,
          fetchOrigin: false,
          worktreeName: nil,
          worktreePath: nil
        )
    )
  }

  @Test func repoUnknownPathReturnsNil() {
    let repoEncoded = "%2Ftmp%2Frepo"
    let url = URL(string: "supacode://repo/\(repoEncoded)/unknown")!
    #expect(parse(url) == nil)
  }

  // MARK: - Settings.

  @Test func settingsWithoutSection() {
    let url = URL(string: "supacode://settings")!
    #expect(parse(url) == .settings(section: nil))
  }

  @Test func settingsWithUnknownSectionReturnsNilSection() {
    let url = URL(string: "supacode://settings/nonexistent")!
    #expect(parse(url) == .settings(section: nil))
  }

  @Test func settingsWithSection() {
    let url = URL(string: "supacode://settings/worktrees")!
    #expect(parse(url) == .settings(section: .worktrees))
  }

  @Test func settingsDeveloperSection() {
    let url = URL(string: "supacode://settings/developer")!
    #expect(parse(url) == .settings(section: .developer))
  }

  @Test func settingsCodingAgentsRedirectsToDeveloper() {
    let url = URL(string: "supacode://settings/codingAgents")!
    #expect(parse(url) == .settings(section: .developer))
  }

  @Test func settingsScriptsSection() {
    let url = URL(string: "supacode://settings/scripts")!
    #expect(parse(url) == .settings(section: .scripts))
  }

  @Test func settingsRepoWithValidID() {
    let url = URL(string: "supacode://settings/repo/%2Ftmp%2Frepo")!
    #expect(parse(url) == .settingsRepo(repositoryID: "/tmp/repo"))
  }

  @Test func settingsRepoWithMissingIDReturnsNil() {
    let url = URL(string: "supacode://settings/repo")!
    #expect(parse(url) == nil)
  }

  @Test func settingsRepoScriptsWithValidID() {
    let url = URL(string: "supacode://settings/repo/%2Ftmp%2Frepo/scripts")!
    #expect(parse(url) == .settingsRepoScripts(repositoryID: "/tmp/repo"))
  }

  @Test func settingsRepoUnknownSubsectionReturnsNil() {
    let url = URL(string: "supacode://settings/repo/%2Ftmp%2Frepo/unknown")!
    #expect(parse(url) == nil)
  }

  // MARK: - Surface destroy.

  @Test func worktreeSurfaceDestroy() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let surfaceUUID = UUID(uuidString: "660E8400-E29B-41D4-A716-446655440000")!
    let base = "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)"
    let url = URL(string: "\(base)/surface/\(surfaceUUID.uuidString)/destroy")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .surfaceDestroy(tabID: tabUUID, surfaceID: surfaceUUID),
        )
    )
  }

  // MARK: - Tab new with ID query parameter.

  @Test func worktreeTabNewWithID() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabID = UUID(uuidString: "770E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/tab/new?id=\(tabID.uuidString)")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .tabNew(input: nil, id: tabID)))
  }

  // MARK: - Surface split with ID query parameter.

  @Test func worktreeSurfaceSplitWithID() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let surfaceUUID = UUID(uuidString: "660E8400-E29B-41D4-A716-446655440000")!
    let newID = UUID(uuidString: "880E8400-E29B-41D4-A716-446655440000")!
    let base = "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)"
    let url = URL(string: "\(base)/surface/\(surfaceUUID.uuidString)/split?id=\(newID.uuidString)")!
    #expect(
      parse(url)
        == .worktree(
          id: "/tmp/repo/wt-1",
          action: .surfaceSplit(tabID: tabUUID, surfaceID: surfaceUUID, direction: .horizontal, input: nil, id: newID),
        )
    )
  }

  // MARK: - Invalid split direction.

  @Test func worktreeSurfaceSplitInvalidDirectionReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let tabUUID = UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000")!
    let surfaceUUID = UUID(uuidString: "660E8400-E29B-41D4-A716-446655440000")!
    let base = "supacode://worktree/\(encoded)/tab/\(tabUUID.uuidString)"
    let url = URL(string: "\(base)/surface/\(surfaceUUID.uuidString)/split?direction=diagonal")!
    #expect(parse(url) == nil)
  }

  // MARK: - Repo open edge cases.

  @Test func repoOpenWithEmptyPathReturnsNil() {
    let url = URL(string: "supacode://repo/open?path=")!
    #expect(parse(url) == nil)
  }

  @Test func repoOpenWithRelativePathReturnsNil() {
    let url = URL(string: "supacode://repo/open?path=relative/path")!
    #expect(parse(url) == nil)
  }

  // MARK: - Worktree stop.

  @Test func worktreeStop() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/stop")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .stop))
  }

  // MARK: - Named script actions.

  @Test func worktreeScriptRun() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let scriptID = UUID(uuidString: "AA0E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/script/\(scriptID.uuidString)/run")!
    #expect(
      parse(url)
        == .worktree(id: "/tmp/repo/wt-1", action: .runScript(scriptID: scriptID))
    )
  }

  @Test func worktreeScriptStop() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let scriptID = UUID(uuidString: "AA0E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/script/\(scriptID.uuidString)/stop")!
    #expect(
      parse(url)
        == .worktree(id: "/tmp/repo/wt-1", action: .stopScript(scriptID: scriptID))
    )
  }

  @Test func worktreeScriptInvalidUUIDReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/script/not-a-uuid/run")!
    #expect(parse(url) == nil)
  }

  @Test func worktreeScriptUnknownVerbReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let scriptID = UUID(uuidString: "AA0E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/script/\(scriptID.uuidString)/explode")!
    #expect(parse(url) == nil)
  }

  @Test func worktreeScriptMissingVerbReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let scriptID = UUID(uuidString: "AA0E8400-E29B-41D4-A716-446655440000")!
    let url = URL(string: "supacode://worktree/\(encoded)/script/\(scriptID.uuidString)")!
    #expect(parse(url) == nil)
  }

  @Test func worktreeScriptMissingIDReturnsNil() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1"
    let url = URL(string: "supacode://worktree/\(encoded)/script")!
    #expect(parse(url) == nil)
  }

  // MARK: - Worktree with no ID.

  @Test func worktreeWithNoIDReturnsNil() {
    let url = URL(string: "supacode://worktree")!
    #expect(parse(url) == nil)
  }

  // MARK: - Trailing slash normalization.

  @Test func worktreeIDWithTrailingSlashIsNormalized() {
    let encoded = "%2Ftmp%2Frepo%2Fwt-1%2F"
    let url = URL(string: "supacode://worktree/\(encoded)")!
    #expect(parse(url) == .worktree(id: "/tmp/repo/wt-1", action: .select))
  }

  // MARK: - Unknown host.

  @Test func unknownHostReturnsNil() {
    let url = URL(string: "supacode://unknown/something")!
    #expect(parse(url) == nil)
  }
}
