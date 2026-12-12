import Foundation
import GhosttyKit
import Metal
import Testing

@testable import supacode

@MainActor
struct GhosttySurfaceGridTests {
  @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal renderer"), .timeLimit(.minutes(1)))
  func restoredSurfaceStartsItsProcessAtTheSavedGrid() async throws {
    let runtime = GhosttyRuntime()
    let original = GhosttySurfaceView(
      id: UUID(),
      runtime: runtime,
      workingDirectory: nil,
      commandWrapper: ["/bin/sh", "-c", "read -r _"],
      initialGeometry: .fallback,
      context: GHOSTTY_SURFACE_CONTEXT_TAB
    )
    defer { original.closeSurface() }
    let defaultGrid = try #require(original.captureFrozenGrid())
    original.performBindingAction("increase_font_size:3")
    let saved = try #require(original.captureFrozenGrid())
    let zoom = try #require(saved.fontSize)
    let geometry = try #require(ContentGeometry.restored(saved))
    let restored = GhosttySurfaceView(
      id: UUID(),
      runtime: runtime,
      workingDirectory: nil,
      commandWrapper: ["/bin/sh", "-c", #"printf '\033]2;grid:%s\007' "$(/bin/stty size)"; read -r _"#],
      fontSize: zoom,
      initialGeometry: geometry,
      context: GHOSTTY_SURFACE_CONTEXT_TAB
    )
    defer { restored.closeSurface() }
    let surface = try #require(restored.surface)
    restored.updateSurfaceSize(contentSize: CGSize(width: 400, height: 300))
    let grid = ghostty_surface_size(surface)
    #expect(grid.width_px == UInt32(geometry.pixelSize.width))
    #expect(grid.height_px == UInt32(geometry.pixelSize.height))
    #expect(restored.captureFrozenGrid() == saved)

    let (titles, continuation) = AsyncStream<String>.makeStream()
    restored.bridge.onTitleChange = { continuation.yield($0) }
    var firstGrid: String?
    for await title in titles where title.hasPrefix("grid:") {
      firstGrid = title
      break
    }
    #expect(firstGrid == "grid:\(saved.rows) \(saved.columns)")

    restored.performBindingAction("reset_font_size")
    #expect(restored.captureFrozenGrid() == defaultGrid)
  }
}
