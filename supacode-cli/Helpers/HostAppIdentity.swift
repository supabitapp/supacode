import Foundation

/// Locates the host `.app` this CLI ships inside (`Contents/Resources/bin/supacode`)
/// so a local build talks to its own socket and launches its own app.
nonisolated enum HostAppIdentity {
  static let bundleURL: URL? = {
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
    var url = executable
    for _ in 0..<4 { url = url.deletingLastPathComponent() }
    return url.pathExtension == "app" ? url : nil
  }()

  static let dataName: String = {
    guard let bundleURL,
      let bundle = Bundle(url: bundleURL),
      let name = bundle.object(forInfoDictionaryKey: "SupacodeDataName") as? String,
      !name.isEmpty, !name.hasPrefix("$(")
    else { return "supacode" }
    return name
  }()
}
