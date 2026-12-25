// The "Browser view" panel: while a browser panel is open, the middle column between the grid and the sidebar
// (about a quarter of the window) shows the live picture of the page in the user's headset (the only browser;
// docs/protocol.md "浏览器镜像"), with a toolbar (Back, Forward, Reload, the "URL or search" field with Go, Close
// Browser), the page's title and address, a status line, Page Up / Page Down, and a field to type text into the
// page. Clicking the picture clicks the page there and gives the picture the keyboard: typed characters, return,
// delete and the left / right arrows then go to the page. The wheel or trackpad over the picture scrolls the page.
// It is gone, picture and all, once the panel is closed.

import AppKit
import RoomCore
import SwiftUI

struct BrowserPane: View {
    let model: ConsoleModel
    let mirror: BrowserMirrorModel
    @State private var address = ""
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Browser view").font(.headline)
                Spacer()
                Button("Close Browser") { model.send(.browserClose) }
                    .accessibilityLabel("Close Browser")
            }
            HStack(spacing: 6) {
                Button { mirror.history(.back) } label: { Label("Back", systemImage: "chevron.left") }
                    .accessibilityLabel("Back")
                Button { mirror.history(.forward) } label: { Label("Forward", systemImage: "chevron.right") }
                    .accessibilityLabel("Forward")
                Button { mirror.history(.reload) } label: { Label("Reload", systemImage: "arrow.clockwise") }
                    .accessibilityLabel("Reload")
                TextField("URL or search", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .font(.body)
                    .onSubmit(go)
                    .accessibilityLabel("URL or search")
                Button("Go", action: go)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Go: open the address or search Google")
            }
            .labelStyle(.iconOnly)
            .controlSize(.large)
            Text(pageLine)
                .font(.callout.weight(.medium))
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .accessibilityLabel(pageLine)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(mirror.isLive ? Color.green : Color.orange).frame(width: 8, height: 8)
                Text(mirror.statusText)
                    .font(.callout.monospacedDigit())
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(mirror.statusText)
            MirrorPicture(mirror: mirror)
            Text(BrowserMirror.typingLine(focused: mirror.pictureFocused))
                .font(.callout)
                .foregroundStyle(mirror.pictureFocused ? Palette.browser : .secondary)
                .accessibilityLabel(BrowserMirror.typingLine(focused: mirror.pictureFocused))
            HStack(spacing: 8) {
                Button { mirror.page(down: false) } label: { Label("Page Up", systemImage: "chevron.up").frame(maxWidth: .infinity) }
                    .accessibilityLabel("Scroll the page up one screen")
                Button { mirror.page(down: true) } label: { Label("Page Down", systemImage: "chevron.down").frame(maxWidth: .infinity) }
                    .accessibilityLabel("Scroll the page down one screen")
            }
            .controlSize(.large)
            HStack(spacing: 6) {
                TextField("Text to type into the page", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(typeText)
                    .accessibilityLabel("Text to type into the page's selected field")
                Button("Type", action: typeText)
                    .disabled(text.isEmpty)
                    .accessibilityLabel("Type the text into the page's selected field")
                Button("Return") { mirror.key(.return) }
                    .accessibilityLabel("Press return in the page's selected field")
            }
            .controlSize(.large)
            Spacer(minLength: 0)
        }
    }

    /// "Page: Google · https://www.google.com/" (the headset's page, as it reports it).
    private var pageLine: String {
        guard let b = model.state?.browser else { return "Page: none" }
        return "Page: \(b.title.isEmpty ? "(loading)" : b.title) · \(b.url)"
    }

    private func go() {
        guard let u = Browser.resolveAddress(address) else { return }
        model.send(.browserNavigate(url: u))
        address = ""
    }

    /// The field's text goes to the page's focused field; Return (in the field) types it and presses nothing.
    private func typeText() {
        guard !text.isEmpty else { return }
        mirror.type(text)
        text = ""
    }
}

/// The picture of the headset's page at its own aspect ratio, with an input layer on top for the mouse,
/// wheel and keyboard.
struct MirrorPicture: View {
    let mirror: BrowserMirrorModel

    var body: some View {
        let size = mirror.pictureSize ?? CGSize(width: 16, height: 10)
        ZStack {
            Color(white: 0.92)
            if let img = mirror.image {
                Image(decorative: img, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .opacity(mirror.isLive ? 1 : 0.5)
            } else {
                Text("No picture").font(.callout).foregroundStyle(.secondary)
            }
            MirrorInputLayer(mirror: mirror)
        }
        .aspectRatio(size.width / size.height, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(mirror.pictureFocused ? Palette.browser : Palette.browser.opacity(0.4),
                                                           lineWidth: mirror.pictureFocused ? 3 : 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Picture of the web page in the headset; click to click the page")
        .accessibilityValue(mirror.statusText)
        .accessibilityAddTraits(.isButton)
    }
}

/// An AppKit view over the picture: clicks, the wheel and keys become BrowserInput.
struct MirrorInputLayer: NSViewRepresentable {
    let mirror: BrowserMirrorModel

    func makeNSView(context: Context) -> MirrorInputView {
        let v = MirrorInputView()
        v.mirror = mirror
        return v
    }

    func updateNSView(_ v: MirrorInputView, context: Context) {
        v.mirror = mirror
        if !mirror.pictureFocused, v.window?.firstResponder === v { v.window?.makeFirstResponder(nil) }
    }
}

final class MirrorInputView: NSView {
    weak var mirror: BrowserMirrorModel?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the picture is drawn in this view (fitted, like the SwiftUI image under it).
    private var pictureRect: CGRect {
        guard let s = mirror?.pictureSize else { return .zero }
        return BrowserMirror.fit(s, in: bounds)
    }

    private func pagePoint(_ e: NSEvent) -> (u: Double, v: Double)? {
        BrowserMirror.pagePoint(convert(e.locationInWindow, from: nil), picture: pictureRect, flipped: true)
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let p = pagePoint(e) else { return }
        mirror?.click(u: p.u, v: p.v)
    }

    override func scrollWheel(with e: NSEvent) {
        guard let p = pagePoint(e) else { return }
        let d = BrowserMirror.wheel(deltaX: e.scrollingDeltaX, deltaY: e.scrollingDeltaY, precise: e.hasPreciseScrollingDeltas,
                                    pictureSize: pictureRect.size)
        mirror?.scroll(dx: d.dx, dy: d.dy, u: p.u, v: p.v)
    }

    override func becomeFirstResponder() -> Bool {
        mirror?.pictureFocused = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        mirror?.pictureFocused = false
        return true
    }

    override func keyDown(with e: NSEvent) {
        guard let mirror else { return super.keyDown(with: e) }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if mods == .command, e.charactersIgnoringModifiers == "v" {
            if let s = NSPasteboard.general.string(forType: .string), !s.isEmpty { mirror.type(s) }
            return
        }
        if mods.contains(.command) || mods.contains(.control) { return super.keyDown(with: e) }
        switch e.keyCode {
        case 36, 76: mirror.key(.return)
        case 51: mirror.key(.backspace)
        case 123: mirror.key(.left)
        case 124: mirror.key(.right)
        case 53: window?.makeFirstResponder(nil) // Escape: stop typing into the page
        default:
            // Printable characters only (not the arrow / function keys' private-use characters or control codes).
            let s = String((e.characters ?? "").unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }
                .map(Character.init))
            if s.isEmpty { super.keyDown(with: e) } else { mirror.type(s) }
        }
    }
}
