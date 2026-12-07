import Foundation
import Sentry
import SupacodeSettingsShared

enum AppCrashReporting {
  struct Configuration: Equatable {
    let dsn: String

    init?(infoDictionary: [String: Any]) {
      guard let dsn = Self.string(infoDictionary["SentryDSN"]) else {
        return nil
      }
      self.dsn = dsn
    }

    private static func string(_ value: Any?) -> String? {
      guard let value = value as? String else { return nil }
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
  }

  static func isEnabled(settings: GlobalSettings, isDebugBuild: Bool) -> Bool {
    settings.crashReportsEnabled && !isDebugBuild
  }

  @MainActor
  static func setup(settings: GlobalSettings, infoDictionary: [String: Any]) {
    #if DEBUG
      return
    #else
      guard isEnabled(settings: settings, isDebugBuild: false) else { return }
      guard let configuration = Configuration(infoDictionary: infoDictionary) else { return }
      let sentryExceptions = exception_mask_t(
        EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_ARITHMETIC | EXC_MASK_SOFTWARE
          | EXC_MASK_BREAKPOINT)
      var count = mach_msg_type_number_t(EXC_TYPES_COUNT)
      var masks = [exception_mask_t](repeating: 0, count: Int(count))
      var ports = [mach_port_t](repeating: 0, count: Int(count))
      var behaviors = [exception_behavior_t](repeating: 0, count: Int(count))
      var flavors = [thread_state_flavor_t](repeating: 0, count: Int(count))
      task_get_exception_ports(
        mach_task_self_, sentryExceptions, &masks, &count, &ports, &behaviors, &flavors)
      // Sentry restores the SIGPIPE action it finds here after handling a crash (#964).
      signal(SIGPIPE, SIG_IGN)
      SentrySDK.start { options in
        options.dsn = configuration.dsn
        options.tracesSampleRate = 1.0
        options.enableAppHangTracking = false
      }
      // Child processes inherit task exception ports. Sentry reports an exception from any of
      // them as our crash and then stops crash reporting (#970). Putting back the ports Sentry
      // replaced leaves our own crashes to its signal handlers, which exec resets.
      for index in 0..<Int(count) {
        task_set_exception_ports(
          mach_task_self_, masks[index], ports[index], behaviors[index], flavors[index])
      }
    #endif
  }
}
