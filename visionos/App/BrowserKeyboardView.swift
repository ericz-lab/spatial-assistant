// The browser panel's own keyboard, a second RealityView attachment placed under the page (BrowserRenderer):
// QWERTY with a digit row, shift / caps, a numbers-and-symbols layer, space, delete, return, caret keys and Hide.
// Keys are plain SwiftUI buttons, which never take first responder, so the page's focused field keeps its focus.
// The layouts and the shift / layer rules are RoomCore's BrowserKeyboard; typing goes through BrowserWebController.

import RoomCore
import SwiftUI

struct BrowserKeyboardView: View {
    @Environment(AppModel.self) private var model
    @PhysicalMetric(from: .meters) private var pointsPerMetre = 1.0

    var body: some View {
        let web = model.browserWeb
        let kb = web.keyboard
        let width = (model.state?.browser?.width ?? Browser.defaultWidth) * pointsPerMetre
        let pad = BrowserKeyboard.padding * pointsPerMetre
        let spacing = BrowserKeyboard.keySpacing * pointsPerMetre
        let keyHeight = BrowserKeyboard.keyHeight * pointsPerMetre
        // One unit = a character key; the widest row fills the width.
        let widest = (BrowserKeyboard.letterRows + BrowserKeyboard.symbolRows).map(Self.weight).max() ?? 12
        let unit = (width - 2 * pad - spacing * (widest - 1)) / widest
        VStack(spacing: spacing) {
            ForEach(Array(kb.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: spacing) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, key in
                        KeyButton(key: key, keyboard: kb, width: unit * key.weight + spacing * (key.weight - 1),
                                  height: keyHeight) { web.press(key) }
                    }
                }
            }
        }
        .padding(pad)
        .frame(width: width, height: BrowserKeyboard.height * pointsPerMetre)
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 24))
        .opacity(web.keyboardShown && model.state?.browser != nil ? 1 : 0)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(web.address != nil ? "Keyboard, typing the address" : "Keyboard, typing into the page")
    }

    private static func weight(_ row: [KeyboardKey]) -> Double { row.reduce(0) { $0 + $1.weight } }
}

private struct KeyButton: View {
    let key: KeyboardKey
    let keyboard: BrowserKeyboard
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            content
                .frame(width: width, height: height)
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .background(background, in: RoundedRectangle(cornerRadius: 12))
        .hoverEffect(.highlight)
        .accessibilityLabel(keyboard.accessibilityLabel(key))
    }

    private var background: Color {
        if keyboard.isLit(key) { return .white.opacity(0.55) }
        switch key {
        case .char, .space: return .white.opacity(0.18)
        case .enter: return .blue.opacity(0.6)
        default: return .white.opacity(0.08)
        }
    }

    @ViewBuilder private var content: some View {
        switch key {
        case .char:
            Text(keyboard.label(key)).font(.system(size: 30, weight: .medium))
        case .shift:
            Label(keyboard.label(key), systemImage: keyboard.shift == .locked ? "capslock.fill"
                  : keyboard.shift == .once ? "shift.fill" : "shift")
                .font(.title3)
        case .backspace:
            Label(keyboard.label(key), systemImage: "delete.left").font(.title3)
        case .enter:
            Label(keyboard.label(key), systemImage: "return").font(.title3)
        case .left:
            Image(systemName: "arrowtriangle.left.fill").font(.title2)
        case .right:
            Image(systemName: "arrowtriangle.right.fill").font(.title2)
        case .hide:
            Label(keyboard.label(key), systemImage: "keyboard.chevron.compact.down").font(.title3)
        case .layer, .space:
            Text(keyboard.label(key)).font(.title3)
        }
    }
}
