import Foundation

public nonisolated enum SupacodePaths {
  public static var baseDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appending(path: ".\(SupacodeBuildIdentity.dataName)", directoryHint: .isDirectory)
  }

  public static var reposDirectory: URL {
    baseDirectory.appending(path: "repos", directoryHint: .isDirectory)
  }

  /// Where migrated legacy files (settings/sidebar/layouts/ghostty) land so
  /// `~/.supacode` keeps only `repos`.
  public static var backupDirectory: URL {
    baseDirectory.appending(path: ".backup", directoryHint: .isDirectory)
  }

  /// Root for user-facing config, honoring `$XDG_CONFIG_HOME` when it is a
  /// non-empty absolute path, else `~/.config`.
  public static var configBaseDirectory: URL {
    let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let root: URL
    if let xdg, xdg.hasPrefix("/") {
      root = URL(filePath: xdg, directoryHint: .isDirectory)
    } else {
      root = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".config", directoryHint: .isDirectory)
    }
    return root.appending(path: SupacodeBuildIdentity.dataName, directoryHint: .isDirectory)
  }

  public static func repositoryDirectory(for rootURL: URL) -> URL {
    let name = repositoryDirectoryName(for: rootURL)
    return reposDirectory.appending(path: name, directoryHint: .isDirectory)
  }

  public static func normalizedWorktreeBaseDirectoryPath(
    _ rawPath: String?,
    repositoryRootURL: URL? = nil
  ) -> String? {
    guard let rawPath else {
      return nil
    }
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return nil
    }
    let expanded = NSString(string: trimmed).expandingTildeInPath
    let directoryURL: URL
    if expanded.hasPrefix("/") {
      directoryURL = URL(filePath: expanded, directoryHint: .isDirectory)
    } else if let repositoryRootURL {
      directoryURL = repositoryRootURL.standardizedFileURL
        .appending(path: expanded, directoryHint: .isDirectory)
    } else {
      directoryURL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: expanded, directoryHint: .isDirectory)
    }
    return directoryURL.standardizedFileURL.path(percentEncoded: false)
  }

  public static func worktreeBaseDirectory(
    for repositoryRootURL: URL,
    globalDefaultPath: String?,
    repositoryOverridePath: String?
  ) -> URL {
    let rootURL = repositoryRootURL.standardizedFileURL
    if let repositoryOverridePath = normalizedWorktreeBaseDirectoryPath(
      repositoryOverridePath,
      repositoryRootURL: rootURL
    ) {
      return URL(filePath: repositoryOverridePath, directoryHint: .isDirectory).standardizedFileURL
    }
    if let globalDefaultPath = normalizedWorktreeBaseDirectoryPath(globalDefaultPath) {
      return URL(filePath: globalDefaultPath, directoryHint: .isDirectory)
        .standardizedFileURL
        .appending(path: repositoryDirectoryName(for: rootURL), directoryHint: .isDirectory)
        .standardizedFileURL
    }
    return repositoryDirectory(for: rootURL)
  }

  /// Resolves an explicit worktree directory from the dialog's optional name /
  /// path overrides. Returns `nil` when neither is set so callers keep `wt`'s
  /// default `base/<branch>` placement (including nested slashes). The path
  /// override sets the parent directory (default: the resolved base); the name
  /// override sets the leaf folder (default: the branch name).
  public static func resolvedWorktreeDirectory(
    defaultBaseDirectory: URL,
    repositoryRootURL: URL,
    nameOverride: String?,
    pathOverride: String?,
    branchName: String
  ) -> URL? {
    let trimmedName = nameOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let trimmedPath = pathOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !trimmedName.isEmpty || !trimmedPath.isEmpty else {
      return nil
    }
    return worktreePlacement(
      defaultBaseDirectory: defaultBaseDirectory,
      repositoryRootURL: repositoryRootURL,
      trimmedName: trimmedName,
      trimmedPath: trimmedPath,
      branchName: branchName
    )
  }

  /// Always-concrete counterpart to `resolvedWorktreeDirectory`: the folder `wt` will
  /// use, shown in the dialog preview and guarded by the creation pre-flight. Falls back
  /// to the default base and branch name when the overrides are empty.
  public static func previewWorktreeDirectory(
    defaultBaseDirectory: URL,
    repositoryRootURL: URL,
    nameOverride: String?,
    pathOverride: String?,
    branchName: String
  ) -> URL {
    worktreePlacement(
      defaultBaseDirectory: defaultBaseDirectory,
      repositoryRootURL: repositoryRootURL,
      trimmedName: nameOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
      trimmedPath: pathOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
      branchName: branchName
    )
  }

  /// Shared base + leaf join for both resolvers. `trimmedName` / `trimmedPath`
  /// are expected pre-trimmed by callers; only the branch-name fallback is
  /// re-trimmed defensively.
  private static func worktreePlacement(
    defaultBaseDirectory: URL,
    repositoryRootURL: URL,
    trimmedName: String,
    trimmedPath: String,
    branchName: String
  ) -> URL {
    let baseURL: URL
    if let normalizedPath = normalizedWorktreeBaseDirectoryPath(
      trimmedPath,
      repositoryRootURL: repositoryRootURL
    ) {
      baseURL = URL(filePath: normalizedPath, directoryHint: .isDirectory).standardizedFileURL
    } else {
      baseURL = defaultBaseDirectory.standardizedFileURL
    }
    let leaf =
      trimmedName.isEmpty
      ? branchName.trimmingCharacters(in: .whitespacesAndNewlines)
      : trimmedName
    guard !leaf.isEmpty else {
      return baseURL
    }
    return baseURL.appending(path: leaf, directoryHint: .isDirectory).standardizedFileURL
  }

  public static func exampleWorktreePath(
    for repositoryRootURL: URL,
    globalDefaultPath: String?,
    repositoryOverridePath: String?,
    branchName: String = "swift-otter"
  ) -> String {
    worktreeBaseDirectory(
      for: repositoryRootURL,
      globalDefaultPath: globalDefaultPath,
      repositoryOverridePath: repositoryOverridePath
    )
    .appending(path: branchName, directoryHint: .isDirectory)
    .standardizedFileURL
    .path(percentEncoded: false)
  }

  /// Global app settings (raw `GlobalSettings`, no wrapper key).
  public static var configURL: URL {
    configBaseDirectory.appending(path: "config.json", directoryHint: .notDirectory)
  }

  /// The added repository roots, split into `local` / `remote`.
  public static var routesURL: URL {
    configBaseDirectory.appending(path: "routes.json", directoryHint: .notDirectory)
  }

  /// Installed agent integrations (default + custom), reconciled against disk.
  public static var agentsURL: URL {
    configBaseDirectory.appending(path: "agents.json", directoryHint: .notDirectory)
  }

  /// Per-repository settings fallback, keyed by repository id, for repos without
  /// a local `supacode.json` (notably every remote repo).
  public static var reposURL: URL {
    configBaseDirectory.appending(path: "repos.json", directoryHint: .notDirectory)
  }

  /// Durable marker written once the relocation has seeded every new store, so a
  /// crash mid-relocation is resumed rather than mistaken for complete.
  public static var relocationMarkerURL: URL {
    configBaseDirectory.appending(path: ".relocated", directoryHint: .notDirectory)
  }

  /// Legacy `~/.supacode/settings.json`, read once by the relocation migrator.
  public static var legacySettingsURL: URL {
    baseDirectory.appending(path: "settings.json", directoryHint: .notDirectory)
  }

  /// Legacy `~/.supacode/sidebar.json`, read once by the relocation migrator.
  public static var legacySidebarURL: URL {
    baseDirectory.appending(path: "sidebar.json", directoryHint: .notDirectory)
  }

  /// Legacy `~/.supacode/layouts.json`, read once by the relocation migrator.
  public static var legacyLayoutsURL: URL {
    baseDirectory.appending(path: "layouts.json", directoryHint: .notDirectory)
  }

  /// Legacy `~/.supacode/ghostty.config`, read once by the relocation migrator.
  public static var legacyGhosttyUserConfigURL: URL {
    baseDirectory.appending(path: "ghostty.config", directoryHint: .notDirectory)
  }

  // Transitional aliases retained until every consumer moves to the config /
  // legacy accessors above; each is deleted as its last reader migrates.
  public static var settingsURL: URL { legacySettingsURL }
  public static var sidebarURL: URL { legacySidebarURL }
  public static var layoutsURL: URL { legacyLayoutsURL }

  /// Optional user-authored Ghostty config layered on top of (or in place of)
  /// the standard Ghostty config. See `GhosttyUserConfigMode`.
  public static var ghosttyUserConfigURL: URL {
    configBaseDirectory.appending(path: "config.ghostty", directoryHint: .notDirectory)
  }

  /// True when the user Ghostty config is a readable, non-empty file. Empty or
  /// unreadable counts as absent so exclusive mode never suppresses the standard
  /// config in favor of nothing.
  public static func ghosttyUserConfigHasContent() -> Bool {
    let url = ghosttyUserConfigURL
    guard FileManager.default.isReadableFile(atPath: url.path) else { return false }
    guard
      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      values.isRegularFile == true,
      let size = values.fileSize
    else {
      return false
    }
    return size > 0
  }

  public static func repositorySettingsURL(for rootURL: URL) -> URL {
    rootURL.standardizedFileURL.appending(path: "supacode.json", directoryHint: .notDirectory)
  }

  private static func repositoryDirectoryName(for rootURL: URL) -> String {
    let repoName = rootURL.lastPathComponent
    if repoName.isEmpty || repoName == ".bare" || repoName == ".git" {
      let path = rootURL.standardizedFileURL.path(percentEncoded: false)
      let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      if trimmed.isEmpty {
        return "_"
      }
      return trimmed.replacing("/", with: "_")
    }
    return repoName
  }
}
