import ComposableArchitecture
import Foundation
import SupacodeSettingsShared

private nonisolated let gitlabLogger = SupaLogger("GitLabCLI")

nonisolated enum GitLabCLIError: LocalizedError, Equatable {
  case unavailable
  case commandFailed(String)

  var errorDescription: String? {
    switch self {
    case .unavailable:
      return "GitLab CLI is not available"
    case .commandFailed(let message):
      return message
    }
  }
}

/// glab-backed GitLab adapter. Every host-targeted invocation names its host
/// explicitly (`--hostname` for `glab api`, a full `-R` URL otherwise) so a
/// stray `GITLAB_HOST` in the user's login shell can never retarget a call.
struct GitLabCLIClient: Sendable {
  var fetchMergeRequests: @Sendable (String, String, [String]) async throws -> [String: ForgePullRequest]
  var fetchMergeRequestDetail: @Sendable (String, String, Int) async throws -> ForgePullRequestDetail?
  var latestPipeline: @Sendable (String, String, String) async throws -> ForgeWorkflowRun?
  var retryPipeline: @Sendable (String, String, Int) async throws -> Void
  var mergeMergeRequest: @Sendable (URL, String, String, Int, PullRequestMergeStrategy) async throws -> Void
  var closeMergeRequest: @Sendable (URL, String, String, Int) async throws -> Void
  var markMergeRequestReady: @Sendable (URL, String, String, Int) async throws -> Void
  var isAvailable: @Sendable () async -> Bool
  var authenticatedHosts: @Sendable () async -> Set<String>
}

nonisolated extension GitLabCLIClient: DependencyKey {
  static let liveValue = live()

  static func live(
    shell: ShellClient = .liveValue,
    fallbackExecutableURLs: [URL] = ForgeCLIExecutableResolver.defaultFallbackExecutableURLs(executableName: "glab")
  ) -> GitLabCLIClient {
    let resolver = ForgeCLIExecutableResolver(
      executableName: "glab",
      fallbackExecutableURLs: fallbackExecutableURLs
    )
    return GitLabCLIClient(
      fetchMergeRequests: Self.fetchMergeRequestsFetcher(shell: shell, resolver: resolver),
      fetchMergeRequestDetail: Self.fetchMergeRequestDetailFetcher(shell: shell, resolver: resolver),
      latestPipeline: Self.latestPipelineFetcher(shell: shell, resolver: resolver),
      retryPipeline: Self.retryPipelineFetcher(shell: shell, resolver: resolver),
      mergeMergeRequest: Self.mergeMergeRequestFetcher(shell: shell, resolver: resolver),
      closeMergeRequest: Self.closeMergeRequestFetcher(shell: shell, resolver: resolver),
      markMergeRequestReady: Self.markMergeRequestReadyFetcher(shell: shell, resolver: resolver),
      isAvailable: Self.isAvailableFetcher(shell: shell, resolver: resolver),
      authenticatedHosts: {
        guard
          let configURL = GitLabConfigHosts.configFileURL(),
          let configYAML = try? String(contentsOf: configURL, encoding: .utf8)
        else {
          return []
        }
        return GitLabConfigHosts.parse(configYAML: configYAML)
      }
    )
  }

  static let testValue = GitLabCLIClient(
    fetchMergeRequests: { _, _, _ in [:] },
    fetchMergeRequestDetail: { _, _, _ in nil },
    latestPipeline: { _, _, _ in nil },
    retryPipeline: { _, _, _ in },
    mergeMergeRequest: { _, _, _, _, _ in },
    closeMergeRequest: { _, _, _, _ in },
    markMergeRequestReady: { _, _, _, _ in },
    isAvailable: { true },
    authenticatedHosts: { ["gitlab.com"] }
  )
}

/// glab output decoding with glab-attributed error messages, over the shared
/// balanced-JSON scanner (login-shell banner noise affects glab identically).
nonisolated enum GitLabCLIOutput {
  static let noPayloadMessage =
    "Could not read GitLab CLI output. Your shell startup files may be printing extra output to stdout."
  static let undecodableMessage =
    "Could not parse GitLab CLI output. The installed GitLab CLI version may be incompatible."

  static func decode<T: Decodable>(
    _ type: T.Type,
    from output: String,
    decoder: JSONDecoder
  ) throws -> T {
    let spans = GithubCLIOutput.balancedJSONSpans(in: output)
    guard !spans.isEmpty else {
      gitlabLogger.error("Failed to read GitLab CLI JSON output: \(snapshot(of: output))")
      throw GitLabCLIError.commandFailed(noPayloadMessage)
    }
    var sawValidJSON = false
    var lastDecodingError: Error?
    for span in spans.reversed() {
      let data = Data(span.utf8)
      do {
        return try decoder.decode(T.self, from: data)
      } catch {
        lastDecodingError = error
        if (try? JSONSerialization.jsonObject(with: data)) != nil {
          sawValidJSON = true
        }
      }
    }
    let detail = lastDecodingError.map { "\($0)" } ?? "unknown"
    gitlabLogger.error("Failed to decode GitLab CLI JSON output: \(snapshot(of: output)) error=\(detail)")
    throw GitLabCLIError.commandFailed(sawValidJSON ? undecodableMessage : noPayloadMessage)
  }

  // Caps the logged output so a large banner does not flood the log stream.
  private static func snapshot(of output: String) -> String {
    let limit = 500
    let prefix = output.prefix(limit)
    return prefix.endIndex == output.endIndex ? String(prefix) : "\(prefix)\u{2026} (truncated)"
  }
}

nonisolated enum GitLabAPI {
  /// Unreserved characters only, so query metacharacters in branch names
  /// (`&`, `=`, `+`) never split the query.
  static let queryValueAllowed = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
  )

  static func encodedQueryValue(_ value: String) -> String? {
    value.addingPercentEncoding(withAllowedCharacters: queryValueAllowed)
  }

  /// GitLab REST project ids are the full namespace path with `/` escaped.
  static func encodedProjectPath(_ path: String) -> String {
    path.replacing("/", with: "%2F")
  }

  static func repoURL(host: String, path: String) -> String {
    "https://\(host)/\(path)"
  }

  /// GitLab timestamps carry fractional seconds; gh-style plain ISO8601 does
  /// not, so try both.
  static func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let raw = try decoder.singleValueContainer().decode(String.self)
      let fractional = ISO8601DateFormatter()
      fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      if let date = fractional.date(from: raw) {
        return date
      }
      let plain = ISO8601DateFormatter()
      if let date = plain.date(from: raw) {
        return date
      }
      throw DecodingError.dataCorrupted(
        DecodingError.Context(
          codingPath: decoder.codingPath,
          debugDescription: "Unrecognized GitLab date: \(raw)"
        )
      )
    }
    return decoder
  }
}

extension GitLabCLIClient {
  nonisolated private static func fetchMergeRequestsFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (String, String, [String]) async throws -> [String: ForgePullRequest] {
    { host, projectPath, branches in
      let encodedPath = GitLabAPI.encodedProjectPath(projectPath)
      let listOutput = try await runGlab(
        shell: shell,
        resolver: resolver,
        arguments: [
          "api", "--hostname", host,
          "projects/\(encodedPath)/merge_requests?state=all&order_by=updated_at&sort=desc&per_page=100",
        ],
        repoRoot: nil
      )
      let decoder = GitLabAPI.makeDecoder()
      var mergeRequests = try GitLabCLIOutput.decode([GitLabMergeRequest].self, from: listOutput, decoder: decoder)
      // A full page may have pushed an older worktree's merge request out; look
      // those branches up individually so a proposal never silently reads as
      // absent (which would clear the row and break the merged transition).
      if mergeRequests.count == 100 {
        let coveredBranches = Set(mergeRequests.compactMap(\.sourceBranch))
        for branch in branches where !coveredBranches.contains(branch) {
          guard let encodedBranch = GitLabAPI.encodedQueryValue(branch) else { continue }
          do {
            let branchOutput = try await runGlab(
              shell: shell,
              resolver: resolver,
              arguments: [
                "api", "--hostname", host,
                "projects/\(encodedPath)/merge_requests?state=all&order_by=updated_at&sort=desc&per_page=5"
                  + "&source_branch=\(encodedBranch)",
              ],
              repoRoot: nil
            )
            let extra = try GitLabCLIOutput.decode([GitLabMergeRequest].self, from: branchOutput, decoder: decoder)
            mergeRequests.append(contentsOf: extra)
          } catch {
            // One branch's lookup failing must not discard the whole sweep.
            gitlabLogger.warning("Merge request lookup failed for branch \(branch): \(error)")
          }
        }
      }
      var results = GitLabMergeRequest.pullRequestsByBranch(mergeRequests, branches: branches)
      // One GraphQL call adds each MR's pipeline and review verdict; a failure only drops badges.
      let numbers = Set(results.values.map(\.number)).sorted()
      if !numbers.isEmpty {
        do {
          let enrichments = try await GitLabSweepEnrichments.fetch(
            shell: shell,
            resolver: resolver,
            host: host,
            projectPath: projectPath,
            numbers: numbers
          )
          for (branch, pullRequest) in results {
            guard let enrichment = enrichments[pullRequest.number] else { continue }
            var enriched = pullRequest
            if let rollup = enrichment.rollup {
              enriched = enriched.applying(ForgePullRequestDetail(statusCheckRollup: rollup))
            }
            enriched.fallbackReviewDecision = enrichment.reviewDecision
            results[branch] = enriched
          }
        } catch {
          gitlabLogger.warning("Sweep enrichment fetch failed for \(projectPath): \(error)")
        }
      }
      return results
    }
  }
}

/// GraphQL response for the sweep's per-MR enrichment; iids come back as strings.
nonisolated struct GitLabSweepEnrichments: Decodable, Equatable {
  let data: Payload?
  let errors: [GraphQLError]?

  /// One matched MR's sweep extras.
  nonisolated struct Enrichment: Equatable {
    let rollup: ForgePullRequestStatusCheckRollup?
    let reviewDecision: PullRequestReviewDecision?
  }

  nonisolated struct GraphQLError: Decodable, Equatable {
    let message: String
  }

  nonisolated struct Payload: Decodable, Equatable {
    let project: Project?
  }

  nonisolated struct Project: Decodable, Equatable {
    let mergeRequests: MergeRequests?
  }

  nonisolated struct MergeRequests: Decodable, Equatable {
    let nodes: [Node]?
  }

  nonisolated struct Node: Decodable, Equatable {
    let iid: String
    let headPipeline: Pipeline?
    let approved: Bool?
    let approvedBy: Approvers?
    let detailedMergeStatus: String?
    let reviewers: Reviewers?

    /// The merge status only reports the dominant check, so reviewer states and partial approvals
    /// are read too; approved needs complete reviewer data.
    var reviewDecision: PullRequestReviewDecision? {
      let status = detailedMergeStatus?.uppercased()
      if status == "REQUESTED_CHANGES" { return .changesRequested }
      var reviewersAreComplete = reviewers?.pageInfo?.hasNextPage == false
      for reviewer in reviewers?.nodes ?? [] {
        guard let state = reviewer?.mergeRequestInteraction?.reviewState else {
          reviewersAreComplete = false
          continue
        }
        if state.uppercased() == "REQUESTED_CHANGES" { return .changesRequested }
      }
      if status == "NOT_APPROVED" { return .reviewRequired }
      guard approvedBy?.nodes?.isEmpty == false else { return nil }
      if approved == false { return .reviewRequired }
      return reviewersAreComplete ? .approved : nil
    }
  }

  nonisolated struct Approvers: Decodable, Equatable {
    let nodes: [Approver?]?
  }

  nonisolated struct Approver: Decodable, Equatable {
    let id: String?
  }

  nonisolated struct Reviewers: Decodable, Equatable {
    let pageInfo: PageInfo?
    let nodes: [Reviewer?]?
  }

  nonisolated struct PageInfo: Decodable, Equatable {
    let hasNextPage: Bool?
  }

  nonisolated struct Reviewer: Decodable, Equatable {
    let mergeRequestInteraction: Interaction?
  }

  nonisolated struct Interaction: Decodable, Equatable {
    let reviewState: String?
  }

  nonisolated struct Pipeline: Decodable, Equatable {
    let status: String?
    let path: String?
  }

  static func query(projectPath: String, numbers: [Int], includeReview: Bool) -> String {
    let iidList = numbers.map { "\"\($0)\"" }.joined(separator: ", ")
    let reviewSelection =
      includeReview
      ? " approved approvedBy(first: 1) { nodes { id } } detailedMergeStatus"
        + " reviewers(first: 100) { pageInfo { hasNextPage } nodes { mergeRequestInteraction { reviewState } } }"
      : ""
    return "query { project(fullPath: \"\(projectPath)\") { mergeRequests(iids: [\(iidList)], first: \(numbers.count)) "
      + "{ nodes { iid headPipeline { status path }\(reviewSelection) } } } }"
  }

  func enrichments(host: String) -> [Int: Enrichment] {
    var enrichments: [Int: Enrichment] = [:]
    for node in data?.project?.mergeRequests?.nodes ?? [] {
      guard let iid = Int(node.iid) else { continue }
      let rollup = node.headPipeline.map { pipeline in
        GitLabMergeStatusMapping.rollup(
          status: pipeline.status,
          detailsUrl: pipeline.path.map { "https://\(host)\($0)" }
        )
      }
      enrichments[iid] = Enrichment(rollup: rollup, reviewDecision: node.reviewDecision)
    }
    return enrichments
  }
}

nonisolated extension GitLabSweepEnrichments {
  /// One request per sweep for pipelines and approvals (two when the review fields fail).
  fileprivate static func fetch(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver,
    host: String,
    projectPath: String,
    numbers: [Int]
  ) async throws -> [Int: Enrichment] {
    func run(includeReview: Bool) async throws -> GitLabSweepEnrichments {
      let graphQL = Self.query(projectPath: projectPath, numbers: numbers, includeReview: includeReview)
      let output = try await GitLabCLIClient.runGlab(
        shell: shell,
        resolver: resolver,
        arguments: ["api", "graphql", "--hostname", host, "-f", "query=\(graphQL)"],
        repoRoot: nil
      )
      return try GitLabCLIOutput.decode(Self.self, from: output, decoder: GitLabAPI.makeDecoder())
    }

    // No data (unknown field, complexity limit) retries without review fields; partial errors keep usable nodes.
    do {
      let response = try await run(includeReview: true)
      guard let errors = response.errors, !errors.isEmpty, response.data?.project?.mergeRequests?.nodes == nil else {
        return response.enrichments(host: host)
      }
      gitlabLogger.debug("Review enrichment for \(projectPath) failed: \(errors.map(\.message)); retrying without it.")
    } catch GitLabCLIError.commandFailed(let message) {
      gitlabLogger.debug("Review enrichment for \(projectPath) failed: \(message); retrying without it.")
    }
    let response = try await run(includeReview: false)
    if let errors = response.errors, !errors.isEmpty {
      gitlabLogger.warning("Sweep enrichment for \(projectPath) returned errors: \(errors.map(\.message))")
    }
    return response.enrichments(host: host)
  }
}

extension GitLabCLIClient {
  nonisolated private static func mergeMergeRequestFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL, String, String, Int, PullRequestMergeStrategy) async throws -> Void {
    { repoRoot, host, projectPath, number, strategy in
      var arguments = [
        "mr", "merge", "\(number)",
        "-R", GitLabAPI.repoURL(host: host, path: projectPath),
        "-y",
        // Explicit: glab defaults auto-merge ON while a pipeline runs, which
        // would silently queue a merge the UI reports as done.
        "--auto-merge=false",
      ]
      switch strategy {
      case .squash:
        arguments.append("--squash")
      case .merge:
        break
      case .rebase:
        // GitLab's merge method is a project setting; a per-merge rebase choice
        // does not exist.
        throw ForgeClientError.unsupported(operation: "rebase merges")
      }
      // Namespaces enforcing SHA checks reject sha-less merges outright, so pass
      // the current head; a failed read falls back to the sha-less call.
      do {
        if let sha = try await fetchMergeRequestHeadSHA(
          shell: shell,
          resolver: resolver,
          host: host,
          projectPath: projectPath,
          number: number
        ) {
          arguments.append(contentsOf: ["--sha", sha])
        }
      } catch {
        gitlabLogger.warning("Head SHA read failed before merging \(projectPath)!\(number): \(error)")
      }
      _ = try await runGlab(shell: shell, resolver: resolver, arguments: arguments, repoRoot: repoRoot)
    }
  }

  nonisolated private static func fetchMergeRequestHeadSHA(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver,
    host: String,
    projectPath: String,
    number: Int
  ) async throws -> String? {
    let encodedPath = GitLabAPI.encodedProjectPath(projectPath)
    let output = try await runGlab(
      shell: shell,
      resolver: resolver,
      arguments: ["api", "--hostname", host, "projects/\(encodedPath)/merge_requests/\(number)"],
      repoRoot: nil
    )
    let detail = try GitLabCLIOutput.decode(
      GitLabMergeRequestDetail.self,
      from: output,
      decoder: GitLabAPI.makeDecoder()
    )
    return detail.sha
  }

  nonisolated private static func closeMergeRequestFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL, String, String, Int) async throws -> Void {
    { repoRoot, host, projectPath, number in
      _ = try await runGlab(
        shell: shell,
        resolver: resolver,
        arguments: ["mr", "close", "\(number)", "-R", GitLabAPI.repoURL(host: host, path: projectPath)],
        repoRoot: repoRoot
      )
    }
  }

  nonisolated private static func markMergeRequestReadyFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL, String, String, Int) async throws -> Void {
    { repoRoot, host, projectPath, number in
      _ = try await runGlab(
        shell: shell,
        resolver: resolver,
        arguments: ["mr", "update", "\(number)", "--ready", "-R", GitLabAPI.repoURL(host: host, path: projectPath)],
        repoRoot: repoRoot
      )
    }
  }

  nonisolated private static func isAvailableFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable () async -> Bool {
    {
      do {
        _ = try await runGlab(shell: shell, resolver: resolver, arguments: ["--version"], repoRoot: nil)
        return true
      } catch {
        return false
      }
    }
  }

  nonisolated fileprivate static func runGlab(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver,
    arguments: [String],
    repoRoot: URL?
  ) async throws -> String {
    let command = (["glab"] + arguments).joined(separator: " ")
    do {
      let executableURL = try await resolver.executableURL(shell: shell)
      do {
        return try await shell.runLogin(executableURL, arguments, repoRoot, log: false).stdout
      } catch {
        guard ForgeCLIExecutableResolver.shouldRetryExecution(after: error) else {
          throw error
        }
        await resolver.invalidate()
        let executableURL = try await resolver.executableURL(shell: shell)
        return try await shell.runLogin(executableURL, arguments, repoRoot, log: false).stdout
      }
    } catch is ForgeCLIResolutionError {
      throw GitLabCLIError.unavailable
    } catch let error as GitLabCLIError {
      throw error
    } catch {
      if let shellError = error as? ShellClientError {
        let message = shellError.errorDescription ?? "Command failed: \(command)"
        throw GitLabCLIError.commandFailed(message)
      }
      throw GitLabCLIError.commandFailed(error.localizedDescription)
    }
  }

  nonisolated private static func fetchMergeRequestDetailFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (String, String, Int) async throws -> ForgePullRequestDetail? {
    { host, projectPath, number in
      let encodedPath = GitLabAPI.encodedProjectPath(projectPath)
      let output = try await runGlab(
        shell: shell,
        resolver: resolver,
        arguments: ["api", "--hostname", host, "projects/\(encodedPath)/merge_requests/\(number)"],
        repoRoot: nil
      )
      let decoder = GitLabAPI.makeDecoder()
      let detail = try GitLabCLIOutput.decode(GitLabMergeRequestDetail.self, from: output, decoder: decoder)
      return detail.pullRequestDetail
    }
  }

  nonisolated private static func latestPipelineFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (String, String, String) async throws -> ForgeWorkflowRun? {
    { host, projectPath, branch in
      let encodedPath = GitLabAPI.encodedProjectPath(projectPath)
      guard let encodedBranch = GitLabAPI.encodedQueryValue(branch) else {
        return nil
      }
      let output = try await runGlab(
        shell: shell,
        resolver: resolver,
        arguments: [
          "api", "--hostname", host,
          "projects/\(encodedPath)/pipelines?ref=\(encodedBranch)&per_page=1&order_by=updated_at&sort=desc",
        ],
        repoRoot: nil
      )
      let decoder = GitLabAPI.makeDecoder()
      let pipelines = try GitLabCLIOutput.decode([GitLabPipeline].self, from: output, decoder: decoder)
      guard let pipeline = pipelines.first else {
        return nil
      }
      return pipeline.workflowRun
    }
  }

  nonisolated private static func retryPipelineFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (String, String, Int) async throws -> Void {
    { host, projectPath, pipelineID in
      let encodedPath = GitLabAPI.encodedProjectPath(projectPath)
      _ = try await runGlab(
        shell: shell,
        resolver: resolver,
        arguments: [
          "api", "--hostname", host, "--method", "POST",
          "projects/\(encodedPath)/pipelines/\(pipelineID)/retry",
        ],
        repoRoot: nil
      )
    }
  }
}

/// GitLab pipeline list object mapped onto the shared workflow-run shape so
/// the existing rerun flow works unchanged.
nonisolated struct GitLabPipeline: Decodable, Equatable {
  let id: Int
  let status: String?
  let ref: String?
  let webUrl: String?
  let createdAt: Date?
  let updatedAt: Date?

  private enum CodingKeys: String, CodingKey {
    case id
    case status
    case ref
    case webUrl = "web_url"
    case createdAt = "created_at"
    case updatedAt = "updated_at"
  }

  var workflowRun: ForgeWorkflowRun {
    let conclusion: String? =
      switch status?.lowercased() {
      case "success": "success"
      case "failed": "failure"
      case "canceled", "skipped": "cancelled"
      default: nil
      }
    return ForgeWorkflowRun(
      databaseId: id,
      workflowName: "Pipeline",
      name: "Pipeline",
      displayTitle: ref ?? "Pipeline",
      status: status ?? "unknown",
      conclusion: conclusion,
      createdAt: createdAt,
      updatedAt: updatedAt
    )
  }
}
