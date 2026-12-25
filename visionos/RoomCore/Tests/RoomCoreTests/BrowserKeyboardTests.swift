import Foundation
import Testing
@testable import RoomCore
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

@Suite struct BrowserKeyboardTests {
    // MARK: layout

    @Test func bothLayersHaveTheSameRowsAndEveryCharacterNeededForEmailsURLsAndPasswords() {
        #expect(BrowserKeyboard.letterRows.count == BrowserKeyboard.rowCount)
        #expect(BrowserKeyboard.symbolRows.count == BrowserKeyboard.rowCount)
        func chars(_ rows: [[KeyboardKey]]) -> Set<String> {
            Set(rows.joined().compactMap { if case .char(let c) = $0 { c } else { nil } })
        }
        let letters = chars(BrowserKeyboard.letterRows), symbols = chars(BrowserKeyboard.symbolRows)
        for c in "abcdefghijklmnopqrstuvwxyz0123456789@.-_" { #expect(letters.contains(String(c)), "letters lack \(c)") }
        for c in "0123456789@.-_/:?&=+!#$%^*()'\",;~[]{}\\|<>`" { #expect(symbols.contains(String(c)), "symbols lack \(c)") }
        for rows in [BrowserKeyboard.letterRows, BrowserKeyboard.symbolRows] {
            let all = rows.joined()
            for k in [KeyboardKey.backspace, .enter, .space, .layer, .left, .right, .hide] { #expect(all.contains(k)) }
            // No duplicate character keys within a layer.
            let cs = all.compactMap { if case .char(let c) = $0 { c } else { nil } }
            #expect(Set(cs).count == cs.count)
        }
        #expect(BrowserKeyboard.letterRows.joined().contains(.shift))
    }

    @Test func keysAreAtLeastTheVisionOSMinimumTargetOnAOneMetrePanel() {
        // 60 pt at about 1360 pt per metre is 0.044 m.
        #expect(BrowserKeyboard.keyHeight >= 0.044)
        let widest = [BrowserKeyboard.letterRows, BrowserKeyboard.symbolRows].joined()
            .map { row in row.reduce(0) { $0 + $1.weight } }.max()!
        let gaps = Double(13) * BrowserKeyboard.keySpacing
        let unit = (Browser.defaultWidth - 2 * BrowserKeyboard.padding - gaps) / widest
        #expect(unit >= 0.044)
        #expect(abs(BrowserKeyboard.height - (5 * 0.05 + 4 * 0.008 + 0.03)) < 1e-9)
    }

    // MARK: shift, caps and layers

    @Test func shiftIsOneShotThenCapsThenOff() {
        var k = BrowserKeyboard()
        #expect(k.press(.char("a")) == .insert("a"))
        #expect(k.press(.shift) == nil)
        #expect(k.shift == .once && k.isLit(.shift))
        #expect(k.label(.char("b")) == "B")
        #expect(k.press(.char("b")) == .insert("B"))
        #expect(k.shift == .off)
        #expect(k.press(.char("c")) == .insert("c"))
        _ = k.press(.shift); _ = k.press(.shift)
        #expect(k.shift == .locked && k.label(.shift) == "caps")
        #expect(k.press(.char("d")) == .insert("D"))
        #expect(k.press(.char("1")) == .insert("1"))
        #expect(k.press(.char("e")) == .insert("E"))
        _ = k.press(.shift)
        #expect(k.shift == .off)
        #expect(k.press(.char("f")) == .insert("f"))
    }

    @Test func theLayerKeySwitchesAndDropsAOneShotShift() {
        var k = BrowserKeyboard()
        _ = k.press(.shift)
        #expect(k.press(.layer) == nil)
        #expect(k.layer == .symbols && k.shift == .off)
        #expect(k.rows == BrowserKeyboard.symbolRows)
        #expect(k.label(.layer) == "ABC")
        #expect(k.press(.char("@")) == .insert("@"))
        _ = k.press(.layer)
        #expect(k.layer == .letters && k.rows == BrowserKeyboard.letterRows)
        // Caps lock survives a trip to the symbols.
        _ = k.press(.shift); _ = k.press(.shift); _ = k.press(.layer)
        #expect(k.shift == .locked && k.label(.char("!")) == "!")
        _ = k.press(.layer)
        #expect(k.press(.char("g")) == .insert("G"))
        k.reset()
        #expect(k == BrowserKeyboard())
    }

    @Test func specialKeysGiveTheirActions() {
        var k = BrowserKeyboard()
        #expect(k.press(.space) == .insert(" "))
        #expect(k.press(.backspace) == .deleteBackward)
        #expect(k.press(.enter) == .enter)
        #expect(k.press(.left) == .moveCaret(-1))
        #expect(k.press(.right) == .moveCaret(1))
        #expect(k.press(.hide) == .hide)
        #expect(k.accessibilityLabel(.backspace) == "Delete")
        #expect(k.accessibilityLabel(.char("@")) == "At sign")
        #expect(k.accessibilityLabel(.char("q")) == "q")
        #expect(k.accessibilityLabel(.layer) == "Numbers and symbols")
    }

    // MARK: address draft

    @Test func theAddressDraftReplacesTheSelectedAddressAndOpensWhatWasTyped() {
        var d = AddressDraft(current: "https://www.google.com/")
        #expect(d.selected)
        #expect(d.apply(.insert("y")) == .editing)
        #expect(d.text == "y" && !d.selected)
        for c in "outube.com" { _ = d.apply(.insert(String(c))) }
        _ = d.apply(.insert("x"))
        _ = d.apply(.deleteBackward)
        #expect(d.text == "youtube.com")
        #expect(d.apply(.enter) == .open("https://youtube.com"))
        var s = AddressDraft(current: "")
        #expect(!s.selected)
        for c in "cats" { _ = s.apply(.insert(String(c))) }
        #expect(s.apply(.enter) == .open("https://www.google.com/search?q=cats"))
    }

    @Test func deleteOrACaretKeyOnTheSelectedAddress() {
        var d = AddressDraft(current: "https://a.com/")
        _ = d.apply(.deleteBackward)
        #expect(d.text == "" && !d.selected)
        #expect(d.apply(.enter) == .cancel)
        var e = AddressDraft(current: "https://a.com/")
        _ = e.apply(.moveCaret(-1))
        _ = e.apply(.insert("x"))
        #expect(e.text == "https://a.com/x")
        #expect(e.apply(.hide) == .cancel)
    }

    // MARK: scripts

    @Test func jsStringEscapesEverythingThatCouldEndTheLiteral() {
        #expect(BrowserKeyboardScript.jsString("a") == "\"a\"")
        #expect(BrowserKeyboardScript.jsString("\"") == "\"\\\"\"")
        #expect(BrowserKeyboardScript.jsString("\\") == "\"\\\\\"")
        #expect(BrowserKeyboardScript.jsString("\n") == "\"\\n\"")
        #expect(BrowserKeyboardScript.jsString("</script>") == "\"\\u003C/script\\u003E\"")
        #expect(BrowserKeyboardScript.jsString("\u{2028}") == "\"\\u2028\"")
        #expect(BrowserKeyboardScript.jsString("\u{0}") == "\"\\u0000\"")
        #expect(BrowserKeyboardScript.jsString("é😀") == "\"é😀\"")
    }

    @Test func scriptsForEachAction() {
        let s = BrowserKeyboardScript.script(for: .insert("'\"); alert(1); //"))!
        #expect(s.hasSuffix(#"("insert","'\"); alert(1); //");"#))
        #expect(BrowserKeyboardScript.script(for: .deleteBackward)!.hasSuffix(#"("delete","");"#))
        #expect(BrowserKeyboardScript.script(for: .enter)!.hasSuffix(#"("enter","");"#))
        #expect(BrowserKeyboardScript.script(for: .moveCaret(-1))!.hasSuffix(#"("left","");"#))
        #expect(BrowserKeyboardScript.script(for: .moveCaret(1))!.hasSuffix(#"("right","");"#))
        #expect(BrowserKeyboardScript.script(for: .hide) == nil)
        #expect(!BrowserKeyboardScript.watcher.contains("value"), "the watcher must never read field values")
    }

    #if canImport(JavaScriptCore)
    @Test func theScriptsParseAndJSStringRoundTripsInJavaScriptCore() throws {
        let ctx = try #require(JSContext())
        var error: String?
        ctx.exceptionHandler = { _, e in error = e?.toString() }
        for src in [BrowserKeyboardScript.watcher, BrowserKeyboardScript.script(for: .insert("a\"b"))!] {
            error = nil
            // Parses (without running) the source.
            _ = ctx.evaluateScript("new Function(" + BrowserKeyboardScript.jsString(src) + ")")
            #expect(error == nil, "\(error ?? "")")
        }
        for s in ["plain", "quote\" and \\ back", "line\nbreak\r\t", "</script>", "\u{2028}\u{2029}", "\u{1}\u{7F}", "é😀中"] {
            let v = ctx.evaluateScript(BrowserKeyboardScript.jsString(s))
            #expect(v?.toString() == s)
        }
        // With no watcher in the frame the typer does nothing.
        #expect(ctx.evaluateScript("var window={};" + BrowserKeyboardScript.script(for: .insert("x"))!)?.toString() == "none")
    }
    #endif

    // MARK: touch area

    @Test func theTouchAreaReachesOverTheKeyboardOnlyWhileItIsShown() {
        let b = BrowserState(pos: Vec3(2, 1.5, 2), yaw: 0, url: "https://a.b/", title: "", seq: 1)
        let underPage = Vec3(2, 1.5 - b.height / 2 - 0.25, 2)
        #expect(!b.isNear(underPage))
        #expect(!b.isNear(underPage, keyboardShown: false))
        #expect(b.isNear(underPage, keyboardShown: true))
        let wayBelow = Vec3(2, 1.5 - b.height / 2 - BrowserKeyboard.gapBelowPanel - BrowserKeyboard.height - 0.2, 2)
        #expect(!b.isNear(wayBelow, keyboardShown: true))
        #expect(b.isNear(Vec3(2, 1.5, 2), keyboardShown: true))
    }
}
