import Foundation

/// Per-build identity values injected through Info.plist by `Configurations/Local.xcconfig`.
/// Official builds fall back to the official values.
public nonisolated enum SupacodeBuildIdentity {
  public static var dataName: String { value("SupacodeDataName", default: "supacode") }
  public static var urlScheme: String { value("SupacodeURLScheme", default: "supacode") }
  public static var zmxSessionPrefix: String { value("SupacodeZmxSessionPrefix", default: "supa-") }
  public static var updatesEnabled: Bool {
    value("SupacodeUpdatesEnabled", default: "YES").uppercased() != "NO"
  }

  private static func value(_ key: String, default fallback: String) -> String {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return fallback }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty || trimmed.hasPrefix("$(") ? fallback : trimmed
  }
}
