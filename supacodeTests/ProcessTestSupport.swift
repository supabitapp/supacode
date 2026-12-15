import Foundation
import Testing

extension Process {
  /// Runs and awaits exit without blocking the calling thread; under the test
  /// main serial executor a blocking waitUntilExit() would monopolize main and
  /// stall every concurrently running test.
  func runToExit() async throws {
    let (exited, continuation) = AsyncStream<Void>.makeStream()
    terminationHandler = { _ in continuation.finish() }
    try run()
    for await _ in exited {}
    // Cancellation ends the iteration with the child still alive; reading
    // terminationStatus then would crash the whole test process.
    guard !Task.isCancelled else {
      if isRunning { terminate() }
      throw CancellationError()
    }
  }
}

enum BundledCLI {
  struct Run {
    let standardOutput: String
    let standardError: String
    let exitCode: Int32

    /// Reports the CLI's own error rather than an opaque empty-output mismatch.
    func succeeding(_ sourceLocation: SourceLocation = #_sourceLocation) -> String {
      #expect(exitCode == 0, "CLI failed: \(standardError)", sourceLocation: sourceLocation)
      return standardOutput
    }
  }

  static func run(arguments: [String], environment: [String: String]) async throws -> Run {
    let executableURL = try #require(Bundle.main.resourceURL?.appending(path: "bin/supacode"))
    try #require(FileManager.default.fileExists(atPath: executableURL.path(percentEncoded: false)))
    let scratch = FileManager.default.temporaryDirectory.appending(path: "supacode-cli-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let output = scratch.appending(path: "stdout")
    let error = scratch.appending(path: "stderr")
    for file in [output, error] {
      FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
    }
    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment
      .filter { !$0.key.hasPrefix("SUPACODE_") }
      .merging(environment, uniquingKeysWith: { _, fixture in fixture })
    process.standardOutput = try FileHandle(forWritingTo: output)
    process.standardError = try FileHandle(forWritingTo: error)

    try await process.runToExit()

    return Run(
      standardOutput: try String(contentsOf: output, encoding: .utf8),
      standardError: try String(contentsOf: error, encoding: .utf8),
      exitCode: process.terminationStatus
    )
  }
}
