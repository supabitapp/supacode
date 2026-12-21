import Foundation
import SupacodeSettingsShared
import Testing

@testable import supacode

struct CodingAgentsSidebarCardModeTests {
  private func allAgents(_ state: AgentIntegrationState) -> [SkillAgent: AgentIntegrationRowState] {
    Dictionary(uniqueKeysWithValues: SkillAgent.allCases.map { ($0, .ready(state)) })
  }

  @Test func anyInstalledSuppressesPromptInstall() {
    var states = allAgents(.notInstalled)
    states[.claude] = .ready(.installed)
    #expect(CodingAgentsSidebarCardView.mode(for: states, dismissed: false) == .hidden)
  }

  @Test func dismissedSuppressesPromptInstall() {
    let states = allAgents(.notInstalled)
    #expect(CodingAgentsSidebarCardView.mode(for: states, dismissed: true) == .hidden)
  }

  @Test func nothingInstalledAndNotDismissedShowsPromptInstall() {
    let states = allAgents(.notInstalled)
    #expect(CodingAgentsSidebarCardView.mode(for: states, dismissed: false) == .promptInstall)
  }

  @Test func stillCheckingSuppressesPromptInstallToAvoidLaunchFlash() {
    var states = allAgents(.notInstalled)
    states[.codex] = .checking
    #expect(CodingAgentsSidebarCardView.mode(for: states, dismissed: false) == .hidden)
  }

  @Test func installingAgentSuppressesPromptInstallToAvoidMidFlightFlap() {
    // While an agent is mid-install we can't know its final state, so suppress
    // the prompt card so it doesn't flash off, then back on, on completion.
    var states = allAgents(.notInstalled)
    states[.codex] = .installing
    #expect(CodingAgentsSidebarCardView.mode(for: states, dismissed: false) == .hidden)
  }

  @Test func uninstallingAgentSuppressesPromptInstallToAvoidMidFlightFlap() {
    // Symmetric to the installing case: an in-flight uninstall shouldn't
    // race the prompt card.
    var states = allAgents(.notInstalled)
    states[.claude] = .ready(.installed)
    states[.codex] = .uninstalling
    #expect(CodingAgentsSidebarCardView.mode(for: states, dismissed: false) == .hidden)
  }

  @Test func failedAgentCountsAsResolvedAndDoesNotBlockPrompt() {
    // A failed integration check resolved (we know the result); it just
    // resolved to "we can't tell", not "still in flight". Treat as resolved
    // so a single failed agent doesn't permanently suppress the prompt.
    var states = allAgents(.notInstalled)
    states[.codex] = .failed("boom")
    #expect(CodingAgentsSidebarCardView.mode(for: states, dismissed: false) == .promptInstall)
  }

  @Test func outdatedAgentAloneDoesNotSurfaceACard() {
    // Outdated integrations are re-installed automatically, so an outdated
    // agent alongside an installed one leaves the card hidden.
    var states = allAgents(.installed)
    states[.claude] = .ready(.outdated)
    #expect(CodingAgentsSidebarCardView.mode(for: states, dismissed: false) == .hidden)
  }

  @Test(arguments: [nil, AgentIntegrationState.installed])
  func undeterminedStateSuppressesPromptInstall(lastKnown: AgentIntegrationState?) {
    // An unreadable probe must not read as "nobody has it installed": the card
    // would nag a user to install an integration that is already in place, and
    // its Install path would throw against the same unreadable file. Covers the
    // cold launch (no prior verdict) too.
    var states = allAgents(.notInstalled)
    states[.claude] = .undetermined(lastKnown: lastKnown, reason: "Couldn't read it.")

    #expect(CodingAgentsSidebarCardView.mode(for: states, dismissed: false) == .hidden)
  }

  @Test func dismissedAtBeforeCutoffReEngages() {
    // Stamps older than `cardRelevantSinceDate` are stale; re-engagement is
    // bumping the cutoff at material changes, no key sprawl required.
    let cutoff = Date(timeIntervalSince1970: 1_000_000_000)
    let stale = cutoff.addingTimeInterval(-1)
    let future = cutoff.addingTimeInterval(86_400)
    #expect(CodingAgentsSidebarCardView.isDismissed(at: .distantPast, relevantSince: cutoff) == false)
    #expect(CodingAgentsSidebarCardView.isDismissed(at: stale, relevantSince: cutoff) == false)
    #expect(CodingAgentsSidebarCardView.isDismissed(at: cutoff, relevantSince: cutoff) == true)
    #expect(CodingAgentsSidebarCardView.isDismissed(at: future, relevantSince: cutoff) == true)
  }

  @Test func cardRelevantSinceDateMatchesAntigravityLaunchReEngagement() {
    let antigravityLaunchCutoff = Date(timeIntervalSince1970: 1_784_937_600)
    let previouslyDismissedUser = Date(timeIntervalSince1970: 1_783_382_400)

    #expect(CodingAgentsSidebarCardView.cardRelevantSinceDate == antigravityLaunchCutoff)
    #expect(CodingAgentsSidebarCardView.isDismissed(at: previouslyDismissedUser) == false)
  }
}
