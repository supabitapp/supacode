import AppKit
import GhosttyKit
import UniformTypeIdentifiers

nonisolated extension NSPasteboard.PasteboardType {
  init?(mimeType: String) {
    switch mimeType {
    case "text/plain":
      self = .string
      return
    default:
      break
    }
    guard let utType = UTType(mimeType: mimeType) else {
      self.init(mimeType)
      return
    }
    self.init(utType.identifier)
  }
}

extension NSPasteboard {
  private static let ghosttyEscapeCharacters = "\\ ()[]{}<>\"'`!#$&;|*?\t"

  static func ghosttyEscape(_ str: String) -> String {
    var result = str
    for char in ghosttyEscapeCharacters {
      result = result.replacing(String(char), with: "\\\(char)")
    }
    return result
  }

  static var ghosttySelection: NSPasteboard = {
    NSPasteboard(name: .init("com.mitchellh.ghostty.selection"))
  }()

  func getOpinionatedStringContents() -> String? {
    if let urls = readObjects(forClasses: [NSURL.self]) as? [URL],
      urls.count > 0
    {
      return
        urls
        .map { $0.isFileURL ? Self.ghosttyEscape($0.path) : $0.absoluteString }
        .joined(separator: " ")
    }
    return string(forType: .string)
  }

  static func ghostty(_ clipboard: ghostty_clipboard_e) -> NSPasteboard? {
    switch clipboard {
    case GHOSTTY_CLIPBOARD_STANDARD:
      return Self.general
    case GHOSTTY_CLIPBOARD_SELECTION:
      return Self.ghosttySelection
    default:
      return nil
    }
  }
}

nonisolated enum GhosttyClipboard {
  static let plainTextMime = "text/plain"
  static let pngMime = "image/png"
  /// Ghostty's text aliases (`terminal.clipboard.isTextMime`).
  static let textMimes: Set<String> = ["text/plain", "text/plain;charset=utf-8", "UTF8_STRING", "TEXT", "STRING"]

  /// One owned clipboard representation, copied out of Ghostty's borrowed buffer.
  struct Item: Equatable, Sendable {
    let mime: String
    let data: Data
  }

  struct ReadPayload: Equatable, Sendable {
    let contents: [Item]
    let available: [String]
  }

  enum PasteboardValue: Equatable {
    case string(String)
    case data(Data)
  }

  /// Lossy on purpose: untrusted bytes (OSC 52) must never empty the clipboard.
  static func text(from data: Data) -> String {
    // swiftlint:disable:next optional_data_string_conversion
    String(decoding: data, as: UTF8.self)
  }

  @MainActor
  static func read(from pasteboard: NSPasteboard, requested: [String], list: Bool) -> ReadPayload? {
    var contents: [Item] = []
    if requested.contains(plainTextMime), let text = pasteboard.getOpinionatedStringContents() {
      contents.append(Item(mime: plainTextMime, data: Data(text.utf8)))
    }
    if requested.contains(pngMime), let png = pasteboard.data(forType: .png) {
      contents.append(Item(mime: pngMime, data: png))
    }
    guard list || !contents.isEmpty else { return nil }
    var available: [String] = []
    if list {
      let types = pasteboard.types ?? []
      if types.contains(.string) || types.contains(.fileURL) || types.contains(.URL) { available.append(plainTextMime) }
      if types.contains(.png) { available.append(pngMime) }
    }
    return ReadPayload(contents: contents, available: available)
  }

  /// Kitty clipboard requests (OSC 5522) are denied until a confirmation prompt exists.
  static func approvesConfirmation(for request: ghostty_clipboard_request_e) -> Bool {
    request != GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ && request != GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE
  }

  /// One write per pasteboard type: text aliases collapse onto the string type, the rest keep their bytes.
  typealias PasteboardWrite = (type: NSPasteboard.PasteboardType, value: PasteboardValue)

  static func pasteboardWrites(_ items: [Item]) -> [PasteboardWrite] {
    var writes: [PasteboardWrite] = []
    var seen: Set<NSPasteboard.PasteboardType> = []
    for item in items {
      let isText = textMimes.contains(item.mime)
      guard let type = isText ? .string : NSPasteboard.PasteboardType(mimeType: item.mime) else { continue }
      // Plain text outside the UTF-8 aliases (e.g. UTF-16) would land raw where readers expect UTF-8.
      if !isText, UTType(type.rawValue)?.conforms(to: .plainText) == true { continue }
      guard seen.insert(type).inserted else { continue }
      writes.append((type: type, value: isText ? .string(text(from: item.data)) : .data(item.data)))
    }
    return writes
  }
}

nonisolated extension GhosttyClipboard.Item {
  /// Copies one representation out of Ghostty's borrowed buffer.
  init?(_ content: ghostty_clipboard_content_s) {
    guard let mime = content.mime else { return nil }
    self.init(mime: String(cString: mime), data: content.data.map { Data(bytes: $0, count: content.len) } ?? Data())
  }
}

nonisolated extension GhosttyClipboard.ReadPayload {
  /// Copies a confirmation out of Ghostty's borrowed buffers.
  init(_ confirm: ghostty_clipboard_confirm_s) {
    var contents: [GhosttyClipboard.Item] = []
    for index in 0..<confirm.contents_len {
      guard let item = confirm.contents.flatMap({ GhosttyClipboard.Item($0[index]) }) else { continue }
      contents.append(item)
    }
    var available: [String] = []
    for index in 0..<confirm.available_len {
      guard let mime = confirm.available?[index] else { continue }
      available.append(String(cString: mime))
    }
    self.init(contents: contents, available: available)
  }

  func withUnsafeCompletion<Result>(
    confirmed: Bool, _ body: (UnsafePointer<ghostty_clipboard_complete_s>) throws -> Result
  ) rethrows -> Result {
    let names = (contents.map(\.mime) + available).map { Data(($0 + "\0").utf8) as NSData }
    let nonnullEmptyBuffer = Data([0]) as NSData
    let buffers = contents.map { $0.data.isEmpty ? nonnullEmptyBuffer : $0.data as NSData }
    return try withExtendedLifetime((names, buffers)) {
      let mimes = names.map { Optional($0.bytes.assumingMemoryBound(to: CChar.self)) }
      let items = contents.indices.map { index in
        ghostty_clipboard_content_s(
          mime: mimes[index], data: buffers[index].bytes.assumingMemoryBound(to: CChar.self),
          len: contents[index].data.count)
      }
      return try items.withUnsafeBufferPointer { items in
        try mimes.dropFirst(contents.count).withUnsafeBufferPointer { available in
          var completion = ghostty_clipboard_complete_s(
            contents: items.baseAddress, contents_len: items.count,
            available: available.baseAddress, available_len: available.count,
            confirmed: confirmed, remember: false)
          return try body(&completion)
        }
      }
    }
  }
}
