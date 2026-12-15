import CoreGraphics
import Foundation
import Testing

@testable import supacode

struct SplitTreePropertyTests {
  @Test(arguments: 0..<200)
  func randomOperationsKeepTheTreeConsistent(seed: Int) throws {
    var run = SplitTreeRun(seed: UInt64(seed))
    for _ in 0..<60 {
      try run.applyRandomOperation()
      try run.checkInvariants()
    }
    try run.removeEveryPane()
  }
}

nonisolated private struct PropertyPane: Identifiable, Hashable, Codable {
  let id: Int
}

nonisolated private struct SplitMix64: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var mixed = state
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }
}

nonisolated private struct SplitTreeRun {
  typealias Tree = SplitTree<PropertyPane>

  static let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
  static let newDirections: [Tree.NewDirection] = [.left, .right, .top, .down]
  static let spatialDirections: [Tree.SpatialDirection] = [.left, .right, .top, .down]

  var generator: SplitMix64
  var tree: Tree
  var panes: Set<PropertyPane>
  var nextID = 1
  var trace: [String] = []

  init(seed: UInt64) {
    generator = SplitMix64(state: seed)
    let first = PropertyPane(id: 0)
    tree = Tree(view: first)
    panes = [first]
  }

  var history: Comment { Comment(rawValue: trace.joined(separator: " → ")) }

  mutating func applyRandomOperation() throws {
    switch Int.random(in: 0..<9, using: &generator) {
    case 0, 1: try insert()
    case 2: try insertSpanningParent()
    case 3: remove()
    case 4: try resizeByPoints()
    case 5: try resizeToRatio()
    case 6: equalize()
    case 7: zoom()
    default: unzoom()
    }
  }

  private mutating func makePane() -> PropertyPane {
    defer { nextID += 1 }
    return PropertyPane(id: nextID)
  }

  private mutating func randomPane() -> PropertyPane {
    tree.leaves().randomElement(using: &generator)!
  }

  private mutating func insert() throws {
    let before = tree.leaves()
    let anchor = randomPane()
    let pane = makePane()
    let direction = Self.newDirections.randomElement(using: &generator)!
    let ratio = Double.random(in: 0.1...0.9, using: &generator)
    trace.append("insert \(pane.id) \(direction) of \(anchor.id)")

    tree = try tree.inserting(view: pane, at: anchor, direction: direction, ratio: ratio)
    panes.insert(pane)

    var expected = before
    let anchorIndex = try #require(before.firstIndex(of: anchor))
    switch direction {
    case .left, .top: expected.insert(pane, at: anchorIndex)
    case .right, .down: expected.insert(pane, at: anchorIndex + 1)
    }
    #expect(tree.leaves() == expected, history)
    #expect(tree.zoomed == nil, history)
  }

  private mutating func insertSpanningParent() throws {
    let before = tree.leaves()
    let anchor = randomPane()
    let pane = makePane()
    let direction = Self.newDirections.randomElement(using: &generator)!
    trace.append("span \(pane.id) \(direction) over parent of \(anchor.id)")

    guard before.count > 1 else {
      #expect(throws: Tree.SplitError.self, history) {
        try tree.insertingSpanningParent(view: pane, ofLeaf: anchor, direction: direction)
      }
      return
    }
    tree = try tree.insertingSpanningParent(view: pane, ofLeaf: anchor, direction: direction)
    panes.insert(pane)

    #expect(tree.leaves().filter { $0 != pane } == before, history)
    #expect(tree.zoomed == nil, history)
  }

  private mutating func remove() {
    let before = tree.leaves()
    guard before.count > 1 else { return }
    let pane = randomPane()
    let zoomedBefore = tree.zoomed
    trace.append("remove \(pane.id)")

    tree = tree.removing(.leaf(view: pane))
    panes.remove(pane)

    #expect(tree.leaves() == before.filter { $0 != pane }, history)
    #expect(tree.zoomed == (zoomedBefore == .leaf(view: pane) ? nil : zoomedBefore), history)
  }

  private mutating func resizeByPoints() throws {
    let before = tree.leaves()
    let pane = randomPane()
    let direction = Self.spatialDirections.randomElement(using: &generator)!
    let points = UInt16.random(in: 1...600, using: &generator)
    trace.append("resize \(pane.id) \(direction) by \(points)")

    do {
      tree = try tree.resizing(node: .leaf(view: pane), by: points, in: direction, with: Self.bounds)
    } catch Tree.SplitError.viewNotFound {
      return
    }

    #expect(tree.leaves() == before, history)
    #expect(tree.zoomed == nil, history)
  }

  private mutating func resizeToRatio() throws {
    let before = tree.leaves()
    let pane = randomPane()
    let direction = Self.spatialDirections.randomElement(using: &generator)!
    let ratio = Double.random(in: -0.5...1.5, using: &generator)
    trace.append("resize \(pane.id) \(direction) to \(ratio)")

    do {
      tree = try tree.resizing(node: .leaf(view: pane), toRatio: ratio, along: direction)
    } catch Tree.SplitError.viewNotFound {
      return
    }

    #expect(tree.leaves() == before, history)
    #expect(tree.zoomed == nil, history)
  }

  private mutating func equalize() {
    let before = tree.leaves()
    let zoomedBefore = tree.zoomed
    trace.append("equalize")

    tree = tree.equalized()

    #expect(tree.leaves() == before, history)
    #expect(tree.zoomed == zoomedBefore, history)
    #expect(tree.equalized() == tree, history)
  }

  private mutating func zoom() {
    let pane = randomPane()
    trace.append("zoom \(pane.id)")

    tree = tree.settingZoomed(.leaf(view: pane))

    #expect(tree.visibleLeaves() == [pane], history)
  }

  private mutating func unzoom() {
    trace.append("unzoom")

    tree = tree.settingZoomed(nil)

    #expect(tree.visibleLeaves() == tree.leaves(), history)
  }

  func checkInvariants() throws {
    let leaves = tree.leaves()
    #expect(Set(leaves) == panes, history)
    #expect(leaves.count == panes.count, history)
    for pane in leaves {
      #expect(tree.contains(pane), history)
      #expect(tree.find(id: pane.id) == .leaf(view: pane), history)
    }

    if let zoomed = tree.zoomed {
      #expect(tree.contains(zoomed), history)
    }
    #expect(!tree.visibleLeaves().isEmpty, history)
    #expect(Set(tree.visibleLeaves()).isSubset(of: panes), history)

    let root = try #require(tree.root, history)
    for ratio in Self.ratios(of: root) {
      #expect(ratio > 0 && ratio < 1, history)
    }

    let leafSlots = root.spatial(within: Self.bounds.size).slots.filter {
      if case .leaf = $0.node { true } else { false }
    }
    #expect(leafSlots.count == leaves.count, history)
    let tiledArea = leafSlots.reduce(0) { $0 + $1.bounds.width * $1.bounds.height }
    #expect(abs(tiledArea - Self.bounds.width * Self.bounds.height) < 0.001, history)
    for (index, slot) in leafSlots.enumerated() {
      #expect(slot.bounds.width > 0 && slot.bounds.height > 0, history)
      #expect(Self.bounds.insetBy(dx: -0.001, dy: -0.001).contains(slot.bounds), history)
      for other in leafSlots[(index + 1)...] {
        let overlap = slot.bounds.intersection(other.bounds)
        #expect(overlap.isNull || overlap.width * overlap.height < 0.001, history)
      }
    }

    var visited: [PropertyPane] = []
    var current = leaves[0]
    for _ in leaves {
      visited.append(current)
      let next = try #require(tree.focusTarget(for: .next, from: .leaf(view: current)), history)
      #expect(tree.focusTarget(for: .previous, from: .leaf(view: next)) == current, history)
      current = next
    }
    #expect(visited == leaves, history)
    #expect(current == leaves[0], history)

    for pane in leaves {
      for direction in Self.spatialDirections {
        guard let target = tree.focusTarget(for: .spatial(direction), from: .leaf(view: pane)) else { continue }
        #expect(panes.contains(target), history)
        #expect(target != pane, history)
      }
    }

    let decoded = try JSONDecoder().decode(Tree.self, from: JSONEncoder().encode(tree))
    #expect(decoded == tree, history)
  }

  mutating func removeEveryPane() throws {
    for pane in tree.leaves() {
      trace.append("remove \(pane.id)")
      tree = tree.removing(.leaf(view: pane))
      panes.remove(pane)
      if !panes.isEmpty {
        try checkInvariants()
      }
    }
    #expect(tree.isEmpty, history)
    #expect(tree.zoomed == nil, history)
    #expect(panes.isEmpty, history)
  }

  private static func ratios(of node: Tree.Node) -> [Double] {
    switch node {
    case .leaf: []
    case .split(let split): [split.ratio] + ratios(of: split.left) + ratios(of: split.right)
    }
  }
}
