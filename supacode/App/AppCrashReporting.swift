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
      // Sentry restores the SIGPIPE action it finds here after handling a crash (#964).
      signal(SIGPIPE, SIG_IGN)
      // Children inherit Sentry's exception ports, and Sentry reports their crashes as ours (#970).
      withTaskExceptionPortsRestored {
        SentrySDK.start { options in
          options.dsn = configuration.dsn
          options.tracesSampleRate = 1.0
          options.enableAppHangTracking = false
        }
      }
    #endif
  }

  private static let logger = SupaLogger("CrashReporting")

  private static func withTaskExceptionPortsRestored(_ body: () -> Void) {
    let crashExceptions = exception_mask_t(
      EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_ARITHMETIC | EXC_MASK_SOFTWARE
        | EXC_MASK_BREAKPOINT)
    var count = mach_msg_type_number_t(EXC_TYPES_COUNT)
    var masks = [exception_mask_t](repeating: 0, count: Int(count))
    var ports = [mach_port_t](repeating: 0, count: Int(count))
    var behaviors = [exception_behavior_t](repeating: 0, count: Int(count))
    var flavors = [thread_state_flavor_t](repeating: 0, count: Int(count))
    let saved = task_get_exception_ports(
      mach_task_self_, crashExceptions, &masks, &count, &ports, &behaviors, &flavors)
    body()
    guard saved == KERN_SUCCESS else {
      logger.error("task_get_exception_ports failed with \(saved); exception ports not restored.")
      return
    }
    for index in 0..<Int(count) {
      let restored = task_set_exception_ports(
        mach_task_self_, masks[index], ports[index], behaviors[index], flavors[index])
      if restored != KERN_SUCCESS {
        logger.error("task_set_exception_ports failed with \(restored) for mask \(masks[index]).")
      }
      if ports[index] != mach_port_t(MACH_PORT_NULL) {
        mach_port_deallocate(mach_task_self_, ports[index])
      }
    }
  }
}
