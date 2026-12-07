import AppKit
import Foundation
import GhosttyKit
import Testing

@testable import supacode

@MainActor
struct GhosttyClipboardTests {
  @Test func itemCopiesExactlyLenBytesIncludingEmbeddedNul() {
    let bytes: [CChar] = [0x61, 0x00, 0x62, 0x63]
    let item = "text/plain".withCString { mime in
      bytes.withUnsafeBufferPointer { buffer in
        GhosttyClipboard.Item(ghostty_clipboard_content_s(mime: mime, data: buffer.baseAddress, len: 3))
      }
    }

    #expect(item == GhosttyClipboard.Item(mime: "text/plain", data: Data([0x61, 0x00, 0x62])))
  }

  @Test func itemWithoutDataIsEmpty() {
    let item = "image/png".withCString { mime in
      GhosttyClipboard.Item(ghostty_clipboard_content_s(mime: mime, data: nil, len: 0))
    }

    #expect(item == GhosttyClipboard.Item(mime: "image/png", data: Data()))
  }

  // An OSC 52 write with a stray byte must still land, repaired, instead of emptying the clipboard.
  @Test func textRepairsInvalidUTF8() {
    #expect(GhosttyClipboard.text(from: Data([0x61, 0xC3, 0x28])) == "a\u{FFFD}(")
  }

  @Test func completionRoundTripsOwnedBuffers() throws {
    let payload = GhosttyClipboard.ReadPayload(
      contents: [
        .init(mime: "text/plain", data: Data()),
        .init(mime: "image/png", data: Data([0x89, 0, 0xFF])),
      ],
      available: ["image/png", "text/plain"])
    try payload.withUnsafeCompletion(confirmed: true) { pointer in
      let completion = pointer.pointee
      let empty = try #require(completion.contents?.pointee)
      #expect(empty.data != nil && empty.len == 0)
      #expect(completion.confirmed && !completion.remember)
      let confirmed = ghostty_clipboard_confirm_s(
        contents: completion.contents, contents_len: completion.contents_len,
        available: completion.available, available_len: completion.available_len,
        name: nil, can_remember: false)
      #expect(GhosttyClipboard.ReadPayload(confirmed) == payload)
    }
  }

  @Test func mixedPasteboardProvidesOnlyRequestedData() throws {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let provider = PNGProvider()
    let item = NSPasteboardItem()
    item.setDataProvider(provider, forTypes: [.png])
    item.setString("plain text", forType: .string)
    try #require(pasteboard.writeObjects([item]))

    let listing = try #require(GhosttyClipboard.read(from: pasteboard, requested: [], list: true))
    #expect(listing.available == ["text/plain", "image/png"])
    #expect(listing.contents.isEmpty)
    let text = GhosttyClipboard.Item(mime: "text/plain", data: Data("plain text".utf8))
    let textRead = try #require(GhosttyClipboard.read(from: pasteboard, requested: ["text/plain"], list: false))
    #expect(textRead.contents == [text])
    #expect(textRead.available.isEmpty)
    #expect(provider.reads == 0)

    let png = GhosttyClipboard.Item(mime: "image/png", data: provider.bytes)
    let pngRead = try #require(
      GhosttyClipboard.read(from: pasteboard, requested: ["image/png", "image/png"], list: false))
    #expect(pngRead.contents == [png])
    #expect(provider.reads == 1)
    let both = try #require(
      GhosttyClipboard.read(from: pasteboard, requested: ["text/plain", "image/png"], list: true))
    #expect(both.contents == [text, png])
    #expect(both.available == listing.available)
  }

  @Test func imageOnlyClipboardListsPNGAndLeavesTIFFOnlyUnavailable() throws {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.setData(Data([1]), forType: .png)
    #expect(GhosttyClipboard.read(from: pasteboard, requested: [], list: true)?.available == ["image/png"])
    pasteboard.clearContents()
    pasteboard.setData(Data([2]), forType: .tiff)
    let listing = try #require(GhosttyClipboard.read(from: pasteboard, requested: [], list: true))
    #expect(listing.contents.isEmpty && listing.available.isEmpty)
    #expect(GhosttyClipboard.read(from: pasteboard, requested: ["image/png", "image/tiff"], list: false) == nil)
  }

  @Test(
    arguments: [
      (URL(fileURLWithPath: "/tmp/clipboard file"), #"/tmp/clipboard\ file"#),
      (URL(string: "https://example.com/clipboard")!, "https://example.com/clipboard"),
    ])
  func copiedURLKeepsItsPlainTextRepresentation(url: URL, expected: String) throws {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    try #require(pasteboard.writeObjects([url as NSURL]))
    let read = try #require(GhosttyClipboard.read(from: pasteboard, requested: ["text/plain"], list: true))
    #expect(read.available == ["text/plain"])
    #expect(read.contents == [.init(mime: "text/plain", data: Data(expected.utf8))])
  }

  @Test func confirmationDeniesKittyRequestsOnly() {
    #expect(GhosttyClipboard.approvesConfirmation(for: GHOSTTY_CLIPBOARD_REQUEST_PASTE))
    #expect(GhosttyClipboard.approvesConfirmation(for: GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ))
    #expect(GhosttyClipboard.approvesConfirmation(for: GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE))
    #expect(!GhosttyClipboard.approvesConfirmation(for: GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ))
    #expect(!GhosttyClipboard.approvesConfirmation(for: GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE))
  }

  // A Kitty write carrying a PNG must keep its bytes, and text aliases must land on the string type.
  @Test func pasteboardWritesKeepBinaryAndCollapseTextAliases() {
    let png = Data([0x89, 0x50, 0x4E, 0x47])
    let writes = GhosttyClipboard.pasteboardWrites([
      GhosttyClipboard.Item(mime: "UTF8_STRING", data: Data("hi".utf8)),
      GhosttyClipboard.Item(mime: "text/plain", data: Data("dup".utf8)),
      GhosttyClipboard.Item(mime: "image/png", data: png),
    ])

    #expect(writes.map(\.type) == [.string, .png])
    #expect(writes.map(\.value) == [.string("hi"), .data(png)])
  }

  @Test func pasteboardWritesSkipTextOutsideTheUTF8Aliases() {
    let writes = GhosttyClipboard.pasteboardWrites([
      GhosttyClipboard.Item(mime: "text/plain;charset=utf-16", data: Data([0xFF, 0xFE, 0x68, 0x00]))
    ])

    #expect(writes.isEmpty)
  }

  @Test func pasteboardWritesKeepRichTextTypes() {
    let html = Data("<b>hi</b>".utf8)
    let writes = GhosttyClipboard.pasteboardWrites([GhosttyClipboard.Item(mime: "text/html", data: html)])

    #expect(writes.map(\.type) == [.html])
    #expect(writes.map(\.value) == [.data(html)])
  }

  private final class PNGProvider: NSObject, NSPasteboardItemDataProvider {
    let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF])
    private(set) var reads = 0
    nonisolated deinit {}

    func pasteboard(
      _ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType
    ) {
      reads += 1
      item.setData(bytes, forType: type)
    }
  }
}
