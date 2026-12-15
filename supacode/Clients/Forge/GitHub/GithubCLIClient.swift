import ComposableArchitecture
import Darwin
import Foundation
import SupacodeSettingsShared

struct GithubAuthStatus: Equatable, Sendable {
  let username: String
  let host: String
}

struct GithubAuthStatusResponse: Sendable {
  let hosts: [String: [GithubAuthAccount]]

  struct GithubAuthAccount: Sendable {
    let active: Bool
    let login: String
  }
}

extension GithubAuthStatusResponse: Decodable {
  private enum CodingKeys: String, CodingKey {
    case hosts
  }

  nonisolated init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.hosts = try container.decode([String: [GithubAuthAccount]].self, forKey: .hosts)
  }
}

extension GithubAuthStatusResponse.GithubAuthAccount: Decodable {
  private enum CodingKeys: String, CodingKey {
    case active
    case login
  }

  nonisolated init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.active = try container.decode(Bool.self, forKey: .active)
    self.login = try container.decode(String.self, forKey: .login)
  }
}

// A login shell sources `.zprofile` / `.zlogin` before `gh` runs, so a banner or version-manager
// line can prepend to captured stdout and corrupt the JSON.
enum GithubCLIOutput {
  // No JSON found at all: the likely cause is shell startup output polluting stdout.
  nonisolated static let noPayloadMessage =
    "Could not read GitHub CLI output. Your shell startup files may be printing extra output to stdout."

  // Valid JSON was found but failed to decode: the likely cause is an incompatible gh version.
  nonisolated static let undecodableMessage =
    "Could not parse GitHub CLI output. The installed GitHub CLI version may be incompatible."

  nonisolated fileprivate static let logger = SupaLogger("GithubCLI")

  // Every balanced top-level JSON value ({...} or [...]) in `output`, in source order. An opener that
  // never balances (a stray brace from shell noise) is skipped, so leading noise cannot swallow a real
  // payload that follows.
  nonisolated static func balancedJSONSpans(in output: String) -> [Substring] {
    var spans: [Substring] = []
    var searchStart = output.startIndex
    while let start = output[searchStart...].firstIndex(where: { $0 == "{" || $0 == "[" }) {
      let opener = output[start]
      let closer: Character = opener == "{" ? "}" : "]"
      var depth = 0
      var inString = false
      var escaped = false
      var matchedEnd: String.Index?
      var index = start
      scan: while index < output.endIndex {
        let character = output[index]
        switch character {
        case _ where inString && escaped:
          escaped = false
        case "\\" where inString:
          escaped = true
        case "\"" where inString:
          inString = false
        case _ where inString:
          break
        case "\"":
          inString = true
        case opener:
          depth += 1
        case closer:
          depth -= 1
          guard depth == 0 else { break }
          matchedEnd = output.index(after: index)
          break scan
        default:
          break
        }
        index = output.index(after: index)
      }
      guard let end = matchedEnd else {
        // Unbalanced opener (stray bracket in noise): skip it and keep scanning.
        searchStart = output.index(after: start)
        continue
      }
      spans.append(output[start..<end])
      searchStart = end
    }
    return spans
  }

  // Decodes the JSON payload from possibly noisy gh stdout, surfacing a readable error (with the raw
  // output logged) instead of an opaque DecodingError. Throws when no payload is found at all.
  nonisolated static func decode<T: Decodable>(
    _ type: T.Type,
    from output: String,
    decoder: JSONDecoder = JSONDecoder()
  ) throws -> T {
    guard let value = try decodeIfPresent(T.self, from: output, decoder: decoder) else {
      logDecodeFailure(output)
      throw GithubCLIError.commandFailed(noPayloadMessage)
    }
    return value
  }

  // Returns nil when `output` carries no JSON payload at all (e.g. `gh run list` with no runs), and
  // throws only when a payload is present but cannot be decoded. gh prints its JSON after any leading
  // shell noise, so the last decodable span wins.
  nonisolated static func decodeIfPresent<T: Decodable>(
    _ type: T.Type,
    from output: String,
    decoder: JSONDecoder = JSONDecoder()
  ) throws -> T? {
    let spans = balancedJSONSpans(in: output)
    guard !spans.isEmpty else {
      return nil
    }
    var lastDecodingError: Error?
    var sawValidJSON = false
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
    logger.error("Failed to decode GitHub CLI JSON output: \(snapshot(of: output)) error=\(detail)")
    // Valid JSON that failed to decode points at gh schema drift; otherwise the brackets were noise.
    throw GithubCLIError.commandFailed(sawValidJSON ? undecodableMessage : noPayloadMessage)
  }

  // Logs a length-capped snapshot of the offending output so the user can retrieve it from the log
  // stream without flooding it with a large banner.
  nonisolated static func logDecodeFailure(_ output: String) {
    logger.error("Failed to read GitHub CLI JSON output: \(snapshot(of: output))")
  }

  // Caps the logged output so a large banner does not flood the log stream.
  nonisolated private static func snapshot(of output: String) -> String {
    let limit = 500
    let prefix = output.prefix(limit)
    return prefix.endIndex == output.endIndex ? String(prefix) : "\(prefix)… (truncated)"
  }
}

enum GithubAuthStatusParsing {
  // `hosts` is an unordered dictionary, so prefer github.com and otherwise sort the keys: the result
  // is deterministic even when more than one host has an active account.
  nonisolated static func activeAccount(
    in response: GithubAuthStatusResponse
  ) -> (host: String, login: String)? {
    let orderedHosts = response.hosts.keys.sorted { lhs, rhs in
      if lhs == "github.com" { return true }
      if rhs == "github.com" { return false }
      return lhs < rhs
    }
    for host in orderedHosts {
      if let active = response.hosts[host]?.first(where: { $0.active }) {
        return (host, active.login)
      }
    }
    return nil
  }
}

nonisolated struct GithubCLIClient: Sendable {
  var latestRun: @Sendable (URL, String) async throws -> ForgeWorkflowRun?
  var resolveRemoteInfo: @Sendable (URL) async -> GithubRemoteInfo?
  var batchPullRequests: @Sendable (String, String, String, [String]) async throws -> [String: ForgePullRequest]
  var mergePullRequest: @Sendable (URL, GithubRemoteInfo?, Int, PullRequestMergeStrategy) async throws -> Void
  var closePullRequest: @Sendable (URL, GithubRemoteInfo?, Int) async throws -> Void
  var markPullRequestReady: @Sendable (URL, GithubRemoteInfo?, Int) async throws -> Void
  var rerunFailedJobs: @Sendable (URL, Int) async throws -> Void
  var failedRunLogs: @Sendable (URL, Int) async throws -> String
  var runLogs: @Sendable (URL, Int) async throws -> String
  var isAvailable: @Sendable () async -> Bool
  var authStatus: @Sendable () async throws -> GithubAuthStatus?
  var authenticatedHosts: @Sendable () async throws -> Set<String>
}

nonisolated extension GithubCLIClient: DependencyKey {
  static let liveValue = live()

  static func live(
    shell: ShellClient = .liveValue,
    fallbackExecutableURLs: [URL] = ForgeCLIExecutableResolver.defaultFallbackExecutableURLs(executableName: "gh")
  ) -> GithubCLIClient {
    let resolver = ForgeCLIExecutableResolver(
      executableName: "gh",
      fallbackExecutableURLs: fallbackExecutableURLs
    )
    return GithubCLIClient(
      latestRun: Self.latestRunFetcher(shell: shell, resolver: resolver),
      resolveRemoteInfo: Self.resolveRemoteInfoFetcher(shell: shell, resolver: resolver),
      batchPullRequests: Self.batchPullRequestsFetcher(shell: shell, resolver: resolver),
      mergePullRequest: Self.mergePullRequestFetcher(shell: shell, resolver: resolver),
      closePullRequest: Self.closePullRequestFetcher(shell: shell, resolver: resolver),
      markPullRequestReady: Self.markPullRequestReadyFetcher(shell: shell, resolver: resolver),
      rerunFailedJobs: Self.rerunFailedJobsFetcher(shell: shell, resolver: resolver),
      failedRunLogs: Self.failedRunLogsFetcher(shell: shell, resolver: resolver),
      runLogs: Self.runLogsFetcher(shell: shell, resolver: resolver),
      isAvailable: Self.isAvailableFetcher(shell: shell, resolver: resolver),
      authStatus: Self.authStatusFetcher(shell: shell, resolver: resolver),
      authenticatedHosts: Self.authenticatedHostsFetcher(shell: shell, resolver: resolver)
    )
  }

  static let testValue = GithubCLIClient(
    latestRun: { _, _ in nil },
    resolveRemoteInfo: { _ in nil },
    batchPullRequests: { _, _, _, _ in [:] },
    mergePullRequest: { _, _, _, _ in },
    closePullRequest: { _, _, _ in },
    markPullRequestReady: { _, _, _ in },
    rerunFailedJobs: { _, _ in },
    failedRunLogs: { _, _ in "" },
    runLogs: { _, _ in "" },
    isAvailable: { true },
    authStatus: { GithubAuthStatus(username: "testuser", host: "github.com") },
    authenticatedHosts: { ["github.com"] }
  )
}

nonisolated extension DependencyValues {
  var githubCLI: GithubCLIClient {
    get { self[GithubCLIClient.self] }
    set { self[GithubCLIClient.self] = newValue }
  }
}

private struct GithubPullRequestsRequest: Sendable {
  let host: String
  let owner: String
  let repo: String
}

extension GithubCLIClient {
  nonisolated private static func latestRunFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL, String) async throws -> ForgeWorkflowRun? {
    { repoRoot, branch in
      let output = try await runGh(
        shell: shell,
        resolver: resolver,
        arguments: [
          "run",
          "list",
          "--branch",
          branch,
          "--limit",
          "1",
          "--json",
          "databaseId,workflowName,name,displayTitle,status,conclusion,createdAt,updatedAt",
        ],
        repoRoot: repoRoot
      )
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      // nil payload means no runs; a present-but-undecodable payload still throws.
      let runs = try GithubCLIOutput.decodeIfPresent([ForgeWorkflowRun].self, from: output, decoder: decoder)
      return runs?.first
    }
  }
}

nonisolated private struct GithubRepoViewRemoteInfoResponse: Decodable, Sendable {
  let name: String
  let owner: Owner
  let url: String?

  nonisolated struct Owner: Decodable, Sendable {
    let login: String
  }
}

extension GithubCLIClient {
  nonisolated private static func resolveRemoteInfoFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL) async -> GithubRemoteInfo? {
    { repoRoot in
      let output: String
      do {
        output = try await runGh(
          shell: shell,
          resolver: resolver,
          arguments: ["repo", "view", "--json", "owner,name,url"],
          repoRoot: repoRoot
        )
      } catch {
        return nil
      }
      // nil contract: decodeIfPresent tolerates leading shell noise and logs a present-but-undecodable
      // payload before throwing, which `try?` collapses back to nil.
      guard
        let response = try? GithubCLIOutput.decodeIfPresent(
          GithubRepoViewRemoteInfoResponse.self,
          from: output
        )
      else {
        return nil
      }
      let host = hostFromRepoViewURL(response.url) ?? "github.com"
      guard !response.owner.login.isEmpty, !response.name.isEmpty else {
        return nil
      }
      return GithubRemoteInfo(
        host: host,
        owner: response.owner.login,
        repo: response.name
      )
    }
  }

  nonisolated private static func hostFromRepoViewURL(_ urlString: String?) -> String? {
    guard let urlString, !urlString.isEmpty,
      let url = URL(string: urlString),
      let host = url.host,
      !host.isEmpty
    else {
      return nil
    }
    return host
  }

  nonisolated private static func repoSlug(for remote: GithubRemoteInfo) -> String {
    "\(remote.host)/\(remote.owner)/\(remote.repo)"
  }

  nonisolated private static func batchPullRequestsFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (String, String, String, [String]) async throws -> [String: ForgePullRequest] {
    { host, owner, repo, branches in
      let dedupedBranches = deduplicatedBranches(branches)
      guard !dedupedBranches.isEmpty else {
        return [:]
      }
      let request = GithubPullRequestsRequest(host: host, owner: owner, repo: repo)
      let chunks = makeBranchChunks(
        dedupedBranches,
        chunkSize: batchPullRequestsChunkSize
      )
      let chunkResults = try await loadPullRequestChunks(
        shell: shell,
        resolver: resolver,
        request: request,
        chunks: chunks
      )
      return mergePullRequestChunkResults(
        chunkResults,
        chunkCount: chunks.count
      )
    }
  }

  nonisolated private static func mergePullRequestFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL, GithubRemoteInfo?, Int, PullRequestMergeStrategy) async throws -> Void {
    { repoRoot, remote, pullRequestNumber, strategy in
      var arguments: [String] = ["pr", "merge", "\(pullRequestNumber)", "--\(strategy.ghArgument)"]
      if let remote {
        arguments.append(contentsOf: ["--repo", repoSlug(for: remote)])
      }
      _ = try await runGh(
        shell: shell,
        resolver: resolver,
        arguments: arguments,
        repoRoot: repoRoot
      )
    }
  }

  nonisolated private static func closePullRequestFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL, GithubRemoteInfo?, Int) async throws -> Void {
    { repoRoot, remote, pullRequestNumber in
      var arguments: [String] = ["pr", "close", "\(pullRequestNumber)"]
      if let remote {
        arguments.append(contentsOf: ["--repo", repoSlug(for: remote)])
      }
      _ = try await runGh(
        shell: shell,
        resolver: resolver,
        arguments: arguments,
        repoRoot: repoRoot
      )
    }
  }

  nonisolated private static func markPullRequestReadyFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL, GithubRemoteInfo?, Int) async throws -> Void {
    { repoRoot, remote, pullRequestNumber in
      var arguments: [String] = ["pr", "ready", "\(pullRequestNumber)"]
      if let remote {
        arguments.append(contentsOf: ["--repo", repoSlug(for: remote)])
      }
      _ = try await runGh(
        shell: shell,
        resolver: resolver,
        arguments: arguments,
        repoRoot: repoRoot
      )
    }
  }

  nonisolated private static func rerunFailedJobsFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL, Int) async throws -> Void {
    { repoRoot, runID in
      _ = try await runGh(
        shell: shell,
        resolver: resolver,
        arguments: [
          "run",
          "rerun",
          "\(runID)",
          "--failed",
        ],
        repoRoot: repoRoot
      )
    }
  }

  nonisolated private static func failedRunLogsFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL, Int) async throws -> String {
    { repoRoot, runID in
      try await runGh(
        shell: shell,
        resolver: resolver,
        arguments: [
          "run",
          "view",
          "\(runID)",
          "--log-failed",
        ],
        repoRoot: repoRoot
      )
    }
  }

  nonisolated private static func runLogsFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable (URL, Int) async throws -> String {
    { repoRoot, runID in
      try await runGh(
        shell: shell,
        resolver: resolver,
        arguments: [
          "run",
          "view",
          "\(runID)",
          "--log",
        ],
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
        _ = try await runGh(
          shell: shell,
          resolver: resolver,
          arguments: ["--version"],
          repoRoot: nil
        )
        return true
      } catch {
        return false
      }
    }
  }

  nonisolated private static func authStatusFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable () async throws -> GithubAuthStatus? {
    {
      let output = try await runGh(
        shell: shell,
        resolver: resolver,
        arguments: ["auth", "status", "--json", "hosts"],
        repoRoot: nil
      )
      let response = try GithubCLIOutput.decode(GithubAuthStatusResponse.self, from: output)
      guard let active = GithubAuthStatusParsing.activeAccount(in: response) else {
        return nil
      }
      return GithubAuthStatus(username: active.login, host: active.host)
    }
  }

  nonisolated private static func authenticatedHostsFetcher(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver
  ) -> @Sendable () async throws -> Set<String> {
    {
      let output = try await runGh(
        shell: shell,
        resolver: resolver,
        arguments: ["auth", "status", "--json", "hosts"],
        repoRoot: nil
      )
      let response = try GithubCLIOutput.decode(GithubAuthStatusResponse.self, from: output)
      var hosts = Set<String>()
      for (host, accounts) in response.hosts where !accounts.isEmpty {
        hosts.insert(host.lowercased())
      }
      return hosts
    }
  }

  nonisolated private static func deduplicatedBranches(_ branches: [String]) -> [String] {
    var seen = Set<String>()
    return branches.filter { !$0.isEmpty && seen.insert($0).inserted }
  }
}

// Small chunks keep the GraphQL `statusCheckRollup` payload under the gateway's 504 threshold on busy repos.
nonisolated private let batchPullRequestsChunkSize = 5
nonisolated private let batchPullRequestsMaxConcurrentRequests = 3
nonisolated private let batchPullRequestsGatewayRetryBackoff: Duration = .seconds(1)

extension GithubCLIClient {
  // Matches `HTTP 504`, `HTTP/1.1 504`, `HTTP/2 504`, etc. on any stderr line.
  nonisolated private static func isGatewayTimeoutStderr(_ stderr: String) -> Bool {
    stderr.contains(#/\bHTTP(?:/[0-9.]+)?\s+504\b/#)
  }

  nonisolated private static func makeBranchChunks(
    _ branches: [String],
    chunkSize: Int
  ) -> [[String]] {
    guard !branches.isEmpty else {
      return []
    }

    var chunks: [[String]] = []
    var index = 0
    while index < branches.count {
      let end = min(index + chunkSize, branches.count)
      chunks.append(Array(branches[index..<end]))
      index = end
    }

    return chunks
  }

  nonisolated private static func loadPullRequestChunks(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver,
    request: GithubPullRequestsRequest,
    chunks: [[String]]
  ) async throws -> [Int: [String: ForgePullRequest]] {
    try await withThrowingTaskGroup(
      of: (Int, [String: ForgePullRequest]).self
    ) { group in
      var nextChunkIndex = 0
      let initialCount = min(batchPullRequestsMaxConcurrentRequests, chunks.count)
      while nextChunkIndex < initialCount {
        let chunkIndex = nextChunkIndex
        let chunk = chunks[chunkIndex]
        group.addTask {
          try await fetchPullRequestsChunk(
            shell: shell,
            resolver: resolver,
            request: request,
            chunk: chunk,
            chunkIndex: chunkIndex
          )
        }
        nextChunkIndex += 1
      }

      var resultsByChunkIndex: [Int: [String: ForgePullRequest]] = [:]
      while let (chunkIndex, prsByBranch) = try await group.next() {
        resultsByChunkIndex[chunkIndex] = prsByBranch
        if nextChunkIndex < chunks.count {
          let candidateIndex = nextChunkIndex
          let candidateChunk = chunks[candidateIndex]
          group.addTask {
            try await fetchPullRequestsChunk(
              shell: shell,
              resolver: resolver,
              request: request,
              chunk: candidateChunk,
              chunkIndex: candidateIndex
            )
          }
          nextChunkIndex += 1
        }
      }

      return resultsByChunkIndex
    }
  }

  nonisolated private static func mergePullRequestChunkResults(
    _ chunkResults: [Int: [String: ForgePullRequest]],
    chunkCount: Int
  ) -> [String: ForgePullRequest] {
    var results: [String: ForgePullRequest] = [:]
    for chunkIndex in 0..<chunkCount {
      guard let prsByBranch = chunkResults[chunkIndex] else {
        continue
      }
      results.merge(prsByBranch) { _, new in new }
    }
    return results
  }

  nonisolated private static func fetchPullRequestsChunk(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver,
    request: GithubPullRequestsRequest,
    chunk: [String],
    chunkIndex: Int
  ) async throws -> (Int, [String: ForgePullRequest]) {
    @Dependency(\.continuousClock) var clock

    func runChunkQuery(
      optionalFields: Set<GithubOptionalPullRequestField>
    ) async throws -> (output: String, aliasMap: [String: String]) {
      let (query, aliasMap) = makeBatchPullRequestsQuery(
        branches: chunk,
        optionalFields: optionalFields
      )
      let arguments = [
        "api",
        "graphql",
        "--hostname",
        request.host,
        "-f",
        "query=\(query)",
        "-f",
        "owner=\(request.owner)",
        "-f",
        "repo=\(request.repo)",
      ]
      do {
        let output = try await runGh(shell: shell, resolver: resolver, arguments: arguments, repoRoot: nil)
        return (output, aliasMap)
      } catch GithubCLIError.gatewayTimeout {
        // One retry covers the intermittent cold-start 504 before the next periodic refresh.
        try await clock.sleep(for: batchPullRequestsGatewayRetryBackoff)
        let output = try await runGh(shell: shell, resolver: resolver, arguments: arguments, repoRoot: nil)
        return (output, aliasMap)
      }
    }

    let allOptionalFields = Set(GithubOptionalPullRequestField.allCases)
    let result: (output: String, aliasMap: [String: String])
    do {
      result = try await runChunkQuery(optionalFields: allOptionalFields)
    } catch {
      // Older GHES rejects unknown selections; retry without just those so PR state still loads.
      let rejected = GithubOptionalPullRequestField.rejected(by: error)
      guard !rejected.isEmpty else { throw error }
      GithubCLIOutput.logger.debug(
        "\(request.host) rejected \(rejected.map(\.rawValue).sorted()); retrying without them."
      )
      result = try await runChunkQuery(optionalFields: allOptionalFields.subtracting(rejected))
    }
    guard !result.output.isEmpty else {
      return (chunkIndex, [:])
    }

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let response = try GithubCLIOutput.decode(
      GithubGraphQLPullRequestResponse.self,
      from: result.output,
      decoder: decoder
    )
    let prsByBranch = response.pullRequestsByBranch(
      aliasMap: result.aliasMap,
      owner: request.owner,
      repo: request.repo
    )
    return (chunkIndex, prsByBranch)
  }
}

/// Batch-query selections older GitHub Enterprise Server may lack (`mergeQueueEntry` needs 3.8).
nonisolated enum GithubOptionalPullRequestField: String, CaseIterable, Hashable, Sendable {
  case mergeQueueEntry
  case latestOpinionatedReviews

  var selection: String {
    switch self {
    case .mergeQueueEntry: "mergeQueueEntry { position estimatedTimeToMerge state }"
    case .latestOpinionatedReviews: "latestOpinionatedReviews(first: 100, writersOnly: true) { nodes { state } }"
    }
  }

  /// Fields a GraphQL validation error rejects as unknown; an error merely echoing a name never matches.
  static func rejected(by error: Error) -> Set<Self> {
    guard case GithubCLIError.commandFailed(let message) = error else { return [] }
    let names = GraphQLFieldRejection.rejectedFields(allCases.map(\.rawValue), in: message)
    var rejected: Set<Self> = []
    for name in names {
      guard let field = Self(rawValue: name) else { continue }
      rejected.insert(field)
    }
    return rejected
  }
}

extension GithubCLIClient {
  nonisolated private static func makeBatchPullRequestsQuery(
    branches: [String],
    optionalFields: Set<GithubOptionalPullRequestField>
  ) -> (query: String, aliasMap: [String: String]) {
    var optionalSelections: [String] = []
    for field in GithubOptionalPullRequestField.allCases where optionalFields.contains(field) {
      optionalSelections.append(field.selection)
    }
    let optionalSelection = optionalSelections.joined(separator: "\n")
    var aliasMap: [String: String] = [:]
    var selections: [String] = []
    for (index, branch) in branches.enumerated() {
      let alias = "branch\(index)"
      aliasMap[alias] = branch
      let escapedBranch = escapeGraphQLString(branch)
      let orderBy = "orderBy: {field: UPDATED_AT, direction: DESC}"
      let selection = """
        \(alias): pullRequests(first: 5, states: [OPEN, MERGED], headRefName: \"\(escapedBranch)\", \(orderBy)) {
          nodes {
            number
            title
            state
            additions
            deletions
            isDraft
            reviewDecision
            mergeable
            mergeStateStatus
            url
            updatedAt
            mergedAt
            headRefName
            baseRefName
            commits {
              totalCount
            }
            author {
              login
            }
            \(optionalSelection)
            headRepository {
              name
              owner { login }
            }
            statusCheckRollup {
              contexts(first: 100) {
                nodes {
                  ... on CheckRun {
                    name
                    status
                    conclusion
                    startedAt
                    completedAt
                    detailsUrl
                  }
                  ... on StatusContext {
                    context
                    state
                    targetUrl
                    createdAt
                  }
                }
              }
            }
          }
        }
        """
      selections.append(selection)
    }
    let selectionBlock = selections.joined(separator: "\n")
    let query = """
      query($owner: String!, $repo: String!) {
        repository(owner: $owner, name: $repo) {
      \(selectionBlock)
        }
      }
      """
    return (query, aliasMap)
  }

  nonisolated private static func escapeGraphQLString(_ value: String) -> String {
    value
      .replacing("\\", with: "\\\\")
      .replacing("\"", with: "\\\"")
      .replacing("\n", with: "\\n")
      .replacing("\r", with: "\\r")
      .replacing("\t", with: "\\t")
  }

  nonisolated private static func isOutdatedGitHubCLI(_ error: ShellClientError) -> Bool {
    let combined = "\(error.stdout)\n\(error.stderr)".lowercased()
    if combined.contains("unknown flag: --json") {
      return true
    }
    if combined.contains("unknown shorthand flag") && combined.contains("json") {
      return true
    }
    return false
  }

  nonisolated private static func runGh(
    shell: ShellClient,
    resolver: ForgeCLIExecutableResolver,
    arguments: [String],
    repoRoot: URL?
  ) async throws -> String {
    let command = (["gh"] + arguments).joined(separator: " ")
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
      throw GithubCLIError.unavailable
    } catch let error as GithubCLIError {
      throw error
    } catch {
      if let shellError = error as? ShellClientError {
        if isOutdatedGitHubCLI(shellError) {
          throw GithubCLIError.outdated
        }
        if isGatewayTimeoutStderr(shellError.stderr) {
          throw GithubCLIError.gatewayTimeout
        }
        let message = shellError.errorDescription ?? "Command failed: \(command)"
        throw GithubCLIError.commandFailed(message)
      }
      throw GithubCLIError.commandFailed(error.localizedDescription)
    }
  }
}
