import SupacodeSettingsShared
import SwiftUI

struct CLIReferenceView: View {
  var body: some View {
    Form {
      // swiftlint:disable line_length
      Section {
        Text(
          "The \(Text.code("supacode")) command is available in all Supacode terminal sessions. Run \(Text.code("supacode --help")) for built-in usage information."
        )
        .foregroundStyle(.secondary)
        Text(
          "Inside a Supacode terminal, flags default to the current session's IDs. Outside, pass explicit IDs from \(Text.code("supacode worktree list")) or \(Text.code("supacode repo list"))."
        )
        .foregroundStyle(.secondary)
        Text(
          "Commands that create resources (\(Text.code("tab new")), \(Text.code("pane split"))) print the new UUID to stdout. Capture it to target the resource afterward."
        )
        .foregroundStyle(.secondary)
        Text(
          "Pane and tab commands resolve an omitted \(Text.code("-w")) / \(Text.code("-p")) / \(Text.code("-t")) from the focused target. The \(Text.code("$SUPACODE_*_ID")) environment variables and the \(Text.code("surface")) commands are deprecated and will be removed in the next release."
        )
        .foregroundStyle(.secondary)
        // swiftlint:enable line_length
      } header: {
        Text("CLI Reference").appFont(.title, weight: .bold)
        Text("Control Supacode from the terminal.")
      }

      CLISection(title: "App", rows: Self.appRows)
      CLISection(title: "Worktree", rows: Self.worktreeRows)
      CLISection(title: "Pane", rows: Self.paneRows)
      CLISection(title: "Tab", rows: Self.tabRows)
      CLISection(title: "Surface (deprecated)", rows: Self.surfaceRows)
      CLISection(title: "Repository", rows: Self.repoRows)
      CLISection(title: "Settings", rows: Self.settingsRows)
      CLISection(title: "Socket", rows: Self.socketRows)

      CLISection(title: "Flags", rows: Self.flagRows)
    }
    .textSelection(.enabled)
    .formStyle(.grouped)
    .frame(minWidth: 300)
    .navigationTitle("")
  }

  // MARK: - Row data.

  private static let appRows: [CLIEntry] = [
    .init(command: "supacode", description: "Bring Supacode to front."),
    .init(command: "supacode open", description: "Same as above."),
  ]

  private static let worktreeRows: [CLIEntry] = [
    .init(
      command: "supacode worktree list [-f] [--status <status>] [--not-archived] [--with-status]",
      description:
        "List worktree IDs. -f for focused only; --status main|pinned|unpinned|archived "
        + "or --not-archived filters; --with-status appends a status column."
    ),
    .init(
      command: "supacode worktree status [-w <id>]",
      description: "Read the worktree's sidebar status, archived flag, and focus."
    ),
    .init(command: "supacode worktree focus [-w <id>]", description: "Focus a worktree."),
    .init(
      command: "supacode worktree run [-w <id>] [-c <uuid>]",
      description: "Run a script. Defaults to the primary run-kind script; -c targets a specific one."
    ),
    .init(
      command: "supacode worktree stop [-w <id>] [-c <uuid>]",
      description: "Stop a script. Defaults to all run-kind scripts; -c targets a specific one."
    ),
    .init(
      command: "supacode worktree script list [-w <id>]",
      description: "List configured scripts. Underlined rows are currently running."
    ),
    .init(
      command: "supacode worktree archive [-w <id>]",
      description: "Archive the worktree. Targeting the current worktree closes its terminals."
    ),
    .init(command: "supacode worktree unarchive [-w <id>]", description: "Unarchive the worktree."),
    .init(
      command: "supacode worktree delete [-w <id>]",
      description: "Delete the worktree. Targeting the current worktree closes its terminals."
    ),
    .init(command: "supacode worktree pin [-w <id>]", description: "Pin the worktree."),
    .init(command: "supacode worktree unpin [-w <id>]", description: "Unpin the worktree."),
    .init(
      command: "supacode worktree appearance [-w <id>] [--title <title>] [--color <value>]",
      description: "No flags reads stored title/tint overrides plus displayTitle; omitted update flags preserve values."
    ),
  ]

  private static let paneRows: [CLIEntry] = [
    .init(command: "supacode pane list [-w <id>] [-f]", description: "List pane UUIDs. -f for focused only."),
    .init(
      command: "supacode pane focus [-w <id>] [-p <id>] [-d l|r|u|d]",
      description: "Focus a pane by id, or its neighbor by direction."
    ),
    .init(
      command: "supacode pane split [-w <id>] [-p <token>] [-d h|v] [-i <cmd>] [-n <uuid>]",
      description: "Split a pane into a new pane. Defaults to the focused pane. Prints UUID to stdout."
    ),
    .init(
      command: "supacode pane close [-w <id>] [-p <token>]",
      description: "Close a pane and all its tabs. Defaults to the focused pane."
    ),
    .init(command: "supacode pane zoom [-w <id>] [-p <token>]", description: "Toggle a pane's zoom."),
    .init(
      command: "supacode pane resize [-w <id>] [-p <token>] -d l|r|u|d [--amount <points> | --ratio <0.1-0.9>]",
      description:
        "Move a pane's divider toward a direction, or set the pane's share of the split with --ratio. "
        + "Defaults to the focused pane and one shortcut step."
    ),
    .init(command: "supacode pane equalize [-w <id>]", description: "Equalize every split ratio."),
    .init(command: "supacode pane window [-w <id>] [-p <token>]", description: "Toggle a pane's window mode."),
  ]

  private static let tabRows: [CLIEntry] = [
    .init(command: "supacode tab list [-w <id>] [-f]", description: "List tab UUIDs. -f for focused only."),
    .init(command: "supacode tab focus [-w <id>] [-t <id>]", description: "Focus a tab."),
    .init(
      command: "supacode tab new [-w <id>] [-i <cmd>] [-n <uuid>] [--title <title>] [-p <pane-token>]",
      description: "Create a tab in a pane (defaults to the focused pane). Prints UUID to stdout."
    ),
    .init(
      command: "supacode tab rename [-w <id>] [-t <id>] --title <title>",
      description:
        "Set the persistent title override; an empty title clears it. Script tabs are locked."
    ),
    .init(
      command: "supacode tab move [-w <id>] [-t <id>] -d l|r|u|d",
      description: "Move a tab into a new split in the given direction."
    ),
    .init(command: "supacode tab close [-w <id>] [-t <id>]", description: "Close a tab."),
  ]

  private static let surfaceRows: [CLIEntry] = [
    .init(
      command: "supacode surface split …",
      description: "Deprecated: use `supacode pane split`."
    ),
    .init(
      command: "supacode surface focus …",
      description: "Deprecated: use `supacode tab focus`."
    ),
    .init(
      command: "supacode surface close …",
      description: "Deprecated: use `supacode tab close`."
    ),
    .init(
      command: "supacode surface list …",
      description: "Deprecated: use `supacode tab list`."
    ),
  ]

  private static let repoRows: [CLIEntry] = [
    .init(command: "supacode repo list", description: "List repository IDs."),
    .init(command: "supacode repo open <path>", description: "Open a repository."),
    .init(
      command:
        "supacode repo worktree-new [-r <id>] [--branch <name>] [--base <ref>] "
        + "[--upstream <ref> | --no-upstream] [--fetch] [--name <folder>] [--location <dir>] [--pin] "
        + "[--reuse-existing-branch]",
      description:
        "Create a worktree. Prints the new worktree ID to stdout. "
        + "--reuse-existing-branch requires an existing local branch that no worktree has checked out. "
        + "Deleting the worktree also deletes the branch by default."
    ),
  ]

  private static let settingsRows: [CLIEntry] = [
    .init(command: "supacode settings", description: "Open settings."),
    .init(command: "supacode settings <section>", description: "Open a specific section."),
    .init(command: "supacode settings repo [-r <id>]", description: "Open repository settings."),
    .init(
      command: "supacode settings repo scripts [-r <id>]",
      description: "Open repository Scripts settings."
    ),
  ]

  private static let socketRows: [CLIEntry] = [
    .init(command: "supacode socket", description: "List active socket paths.")
  ]

  private static let flagRows: [CLIEntry] = [
    .init(command: "-w, --worktree", description: "Worktree ID. Pane / tab commands default to the focused worktree."),
    .init(command: "-p, --pane", description: "Pane, tab, or content UUID. Defaults to the focused pane."),
    .init(command: "-t, --tab", description: "Tab UUID. Defaults to the focused tab."),
    .init(command: "-c, --script", description: "Script UUID (for `worktree run`/`stop`)."),
    .init(
      command: "--title",
      description: "Tab title for tab new/rename, or sidebar title for worktree appearance; empty clears."),
    .init(command: "--color", description: "Sidebar tint override; pass none to clear."),
    .init(command: "-r, --repo", description: "Repository ID. Defaults to $SUPACODE_REPO_ID."),
    .init(command: "-i, --input", description: "Command to run in the terminal."),
    .init(
      command: "-d, --direction",
      description: "Split direction (h/v) for splits; neighbor direction (l/r/u/d) for pane focus and tab move."),
    .init(command: "-n, --id", description: "UUID for a new tab."),
    .init(command: "-f, --focused", description: "Print only the focused item in list commands."),
    .init(
      command: "--background",
      description: "Leave the selection and focus alone; new tabs and splits stay in the background."
    ),
    .init(
      command: "-s, --surface",
      description: "Deprecated. Surface UUID for the deprecated `surface` commands; defaults to $SUPACODE_SURFACE_ID."
    ),
  ]
}

// MARK: - Components.

private struct CLIEntry: Identifiable {
  let id = UUID()
  let command: String
  let description: String
}

private struct CLISection: View {
  let title: String
  let rows: [CLIEntry]

  var body: some View {
    Section(title) {
      Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
        ForEach(rows) { row in
          GridRow {
            Text(row.command)
              .appFont(.body, monospaced: true)
              .gridColumnAlignment(.leading)
            Text(row.description)
              .foregroundStyle(.secondary)
              .gridColumnAlignment(.leading)
          }
        }
      }
    }
  }
}

extension Text {
  /// Inline code fragment styled as monospaced primary foreground.
  fileprivate static func code(_ value: String) -> Text {
    Text(value).monospaced().foregroundStyle(.primary)
  }
}
