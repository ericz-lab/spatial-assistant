// The browser panel's own on-screen keyboard (the system keyboard does not come up for the web view inside the
// immersive space's attachment): key layouts, the shift / caps / layer state machine, the address field's draft,
// and the JavaScript that types into the page's focused field. The SwiftUI keys are in the app
// (BrowserKeyboardView); this is the part that does not need UIKit, so `swift test` covers it.
//
// Typed text stays on the headset: it goes into the web view (or the panel's address draft) only, is never sent
// to the server and never logged.

import Foundation

public enum KeyboardLayer: Sendable, Equatable { case letters, symbols }

/// Shift: off; on for the next letter only; or locked (caps lock) until pressed again.
public enum ShiftMode: Sendable, Equatable { case off, once, locked }

public enum KeyboardKey: Hashable, Sendable {
    /// A character key, by its unshifted text (a lowercase letter, a digit or a symbol).
    case char(String)
    case shift
    /// Switches letters ⇄ numbers and symbols.
    case layer
    case space
    case backspace
    case enter
    case left
    case right
    case hide

    /// Width relative to a character key.
    public var weight: Double {
        switch self {
        case .char: 1
        case .shift, .backspace, .enter: 1.5
        case .layer, .hide, .left, .right: 1.25
        case .space: 4
        }
    }
}

/// What a key press does to the field being typed into.
public enum KeyboardAction: Sendable, Equatable {
    case insert(String)
    case deleteBackward
    case enter
    /// Move the caret by this many characters (−1 left, +1 right).
    case moveCaret(Int)
    case hide
}

public struct BrowserKeyboard: Sendable, Equatable {
    public private(set) var layer: KeyboardLayer = .letters
    public private(set) var shift: ShiftMode = .off

    public init() {}

    // MARK: layout (metres; the view converts them to points with @PhysicalMetric)

    /// Key height: 0.05 m is about 68 pt at the panel, above visionOS's 60 pt minimum target.
    public static let keyHeight = 0.05
    public static let keySpacing = 0.008
    public static let padding = 0.015
    /// Gap between the page's bottom edge and the keyboard's top edge (the grab bar sits in it).
    public static let gapBelowPanel = 0.085
    public static let rowCount = 5
    /// The keyboard's height, the same on both layers.
    public static var height: Double {
        Double(rowCount) * keyHeight + Double(rowCount - 1) * keySpacing + 2 * padding
    }

    private static func chars(_ s: String) -> [KeyboardKey] { s.map { .char(String($0)) } }

    /// Digits stay on the first row of the letters too (passwords, codes).
    public static let letterRows: [[KeyboardKey]] = [
        chars("1234567890") + [.backspace],
        chars("qwertyuiop"),
        chars("asdfghjkl") + [.enter],
        [.shift] + chars("zxcvbnm@."),
        [.layer, .char("-"), .char("_"), .space, .left, .right, .hide],
    ]

    public static let symbolRows: [[KeyboardKey]] = [
        chars("1234567890") + [.backspace],
        chars("!@#$%^&*()"),
        chars("-_=+[]{}\\|") + [.enter],
        chars("'\",;:?/<>~`."),
        [.layer, .space, .left, .right, .hide],
    ]

    public var rows: [[KeyboardKey]] { layer == .letters ? Self.letterRows : Self.symbolRows }

    // MARK: labels

    /// What the key shows (special keys show these words next to their symbol).
    public func label(_ k: KeyboardKey) -> String {
        switch k {
        case .char(let c): shift != .off && layer == .letters ? c.uppercased() : c
        case .shift: shift == .locked ? "caps" : "shift"
        case .layer: layer == .letters ? "#+=" : "ABC"
        case .space: "space"
        case .backspace: "delete"
        case .enter: "return"
        case .left: "◀"
        case .right: "▶"
        case .hide: "hide"
        }
    }

    public func accessibilityLabel(_ k: KeyboardKey) -> String {
        switch k {
        case .char(let c):
            if let name = Self.symbolNames[c] { return name }
            return label(k)
        case .shift:
            switch shift {
            case .off: return "Shift"
            case .once: return "Shift on for the next letter; press again for caps lock"
            case .locked: return "Caps lock on; press to turn off"
            }
        case .layer: return layer == .letters ? "Numbers and symbols" : "Letters"
        case .space: return "Space"
        case .backspace: return "Delete"
        case .enter: return "Return"
        case .left: return "Move left"
        case .right: return "Move right"
        case .hide: return "Hide keyboard"
        }
    }

    static let symbolNames: [String: String] = [
        "@": "At sign", ".": "Period", "-": "Hyphen", "_": "Underscore", " ": "Space", "/": "Slash",
        "\\": "Backslash", ":": "Colon", ";": "Semicolon", ",": "Comma", "'": "Apostrophe", "\"": "Quote",
        "`": "Backtick", "~": "Tilde", "|": "Vertical bar", "?": "Question mark", "!": "Exclamation mark",
    ]

    /// Shift shows as pressed while it is on.
    public func isLit(_ k: KeyboardKey) -> Bool { k == .shift && shift != .off }

    // MARK: pressing

    /// A key press: changes shift / layer, and says what to do to the field (nil for shift and layer).
    public mutating func press(_ k: KeyboardKey) -> KeyboardAction? {
        switch k {
        case .char(let c):
            let text = label(.char(c))
            if shift == .once { shift = .off }
            return .insert(text)
        case .shift:
            shift = switch shift {
            case .off: .once
            case .once: .locked
            case .locked: .off
            }
            return nil
        case .layer:
            layer = layer == .letters ? .symbols : .letters
            if shift == .once { shift = .off }
            return nil
        case .space: return .insert(" ")
        case .backspace: return .deleteBackward
        case .enter: return .enter
        case .left: return .moveCaret(-1)
        case .right: return .moveCaret(1)
        case .hide: return .hide
        }
    }

    /// Back to lowercase letters (a new field, or the keyboard was hidden).
    public mutating func reset() { self = BrowserKeyboard() }
}

/// The panel's address field while it is being typed into. It starts as the page's address, all selected: the
/// first character replaces it, delete clears it, ◀ / ▶ keep it and put the caret at the end. Return opens it
/// (Browser.resolveAddress: an address, or a Google search).
public struct AddressDraft: Sendable, Equatable {
    public private(set) var text: String
    /// The whole text is selected (the first key replaces it).
    public private(set) var selected: Bool

    public init(current: String) {
        text = current
        selected = !current.isEmpty
    }

    public enum Outcome: Sendable, Equatable {
        case editing
        /// Return with something to open: this URL.
        case open(String)
        /// Return with nothing typed, or hide.
        case cancel
    }

    public mutating func apply(_ a: KeyboardAction) -> Outcome {
        switch a {
        case .insert(let s):
            if selected { text = "" }
            selected = false
            text += s
        case .deleteBackward:
            if selected { text = "" } else if !text.isEmpty { text.removeLast() }
            selected = false
        case .moveCaret:
            selected = false
        case .enter:
            return Browser.resolveAddress(text).map(Outcome.open) ?? .cancel
        case .hide:
            return .cancel
        }
        return .editing
    }
}

/// The JavaScript side of the keyboard. Both scripts run in WebKit's client content world (not the page's), so
/// the page cannot see or replace them; they only ever post whether an editable field has focus, never its value.
public enum BrowserKeyboardScript {
    public static let handlerName = "roomKeyboard"

    /// Injected at document start in every frame: tracks the focused editable element and posts `true` when one
    /// gains focus, `false` a moment after focus leaves editable elements.
    public static let watcher = #"""
    (function(){
    if(window.__roomKb){return;}
    var kb=window.__roomKb={target:null};
    var types={text:1,search:1,email:1,url:1,tel:1,password:1,number:1};
    function editable(el){
      if(!el||el.disabled||el.readOnly){return false;}
      if(el.tagName==='TEXTAREA'){return true;}
      if(el.tagName==='INPUT'){return !!types[(el.getAttribute('type')||'text').toLowerCase()];}
      return !!el.isContentEditable;
    }
    function active(){
      var a=document.activeElement;
      while(a&&a.shadowRoot&&a.shadowRoot.activeElement){a=a.shadowRoot.activeElement;}
      return a;
    }
    kb.editable=editable;kb.active=active;
    function post(on){try{webkit.messageHandlers.roomKeyboard.postMessage(on);}catch(e){}}
    function check(){var a=active();if(editable(a)){kb.target=a;post(true);}}
    document.addEventListener('focusin',function(e){
      var el=(e.composedPath&&e.composedPath()[0])||e.target;
      if(editable(el)){kb.target=el;post(true);}
    },true);
    document.addEventListener('focusout',function(){
      setTimeout(function(){if(!editable(active())){post(false);}},120);
    },true);
    document.addEventListener('DOMContentLoaded',check);
    window.addEventListener('load',check);
    })();
    """#

    /// The typing function, called with an operation and its text. Falls back to the last focused field (and
    /// focuses it again) if focus moved off it. Returns "ok", or "none" when there is no field to type into.
    static let typer = #"""
    (function(op,text){
    var kb=window.__roomKb;if(!kb){return 'none';}
    var el=kb.active();
    if(!kb.editable(el)){
      el=kb.target;
      if(!el||!el.isConnected||!kb.editable(el)){return 'none';}
      try{el.focus({preventScroll:true});}catch(e){}
    }
    kb.target=el;
    var field=el.tagName==='INPUT'||el.tagName==='TEXTAREA';
    function setValue(v){
      var p=el.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;
      Object.getOwnPropertyDescriptor(p,'value').set.call(el,v);
    }
    function sel(){
      try{var s=el.selectionStart,e=el.selectionEnd;if(typeof s==='number'&&typeof e==='number'){return [s,e];}}catch(x){}
      return null;
    }
    function caret(p){try{el.setSelectionRange(p,p);}catch(x){}}
    function fire(type,data){
      var ev;
      try{ev=new InputEvent('input',{bubbles:true,composed:true,inputType:type,data:data});}
      catch(x){ev=document.createEvent('Event');ev.initEvent('input',true,false);}
      el.dispatchEvent(ev);
    }
    function exec(cmd,arg){try{return document.execCommand(cmd,false,arg);}catch(x){return false;}}
    function insert(t){
      if(!field){exec('insertText',t);return;}
      var before=el.value;
      if(exec('insertText',t)&&el.value!==before){return;}
      var r=sel(),v=el.value;
      if(r){setValue(v.slice(0,r[0])+t+v.slice(r[1]));caret(r[0]+t.length);}
      else{setValue(v+t);}
      fire('insertText',t);
    }
    function del(){
      if(!field){exec('delete');return;}
      var before=el.value;
      if(before===''){return;}
      if(exec('delete')&&el.value!==before){return;}
      var r=sel(),v=el.value;
      if(r){
        var s=r[0],e=r[1];
        if(s===e){
          if(s===0){return;}
          var c=v.charCodeAt(s-1);
          s-=(c>=0xDC00&&c<=0xDFFF&&s>1)?2:1;
        }
        setValue(v.slice(0,s)+v.slice(e));caret(s);
      }else{
        var a=Array.from(v);a.pop();setValue(a.join(''));
      }
      fire('deleteContentBackward',null);
    }
    function key(type){
      var ev=new KeyboardEvent(type,{key:'Enter',code:'Enter',bubbles:true,cancelable:true,composed:true});
      try{
        Object.defineProperty(ev,'keyCode',{get:function(){return 13;}});
        Object.defineProperty(ev,'which',{get:function(){return 13;}});
        Object.defineProperty(ev,'charCode',{get:function(){return type==='keypress'?13:0;}});
      }catch(x){}
      return el.dispatchEvent(ev);
    }
    function oneLine(){
      if(el.tagName!=='TEXTAREA'){return true;}
      var hint=(el.enterKeyHint||el.getAttribute('enterkeyhint')||'').toLowerCase();
      return el.getAttribute('role')==='combobox'||/^(search|go|send|done|next|enter)$/.test(hint)||
        !!(el.form&&el.form.getAttribute('role')==='search');
    }
    function enter(){
      var go=key('keydown');
      go=go&&key('keypress');
      if(go){
        if(!field){if(!exec('insertLineBreak')){exec('insertText','\n');}}
        else if(!oneLine()){insert('\n');}
        else if(el.form){
          var f=el.form,b=null,bs=f.querySelectorAll('button,input[type=submit],input[type=image]');
          for(var i=0;i<bs.length;i++){
            var t=(bs[i].getAttribute('type')||'submit').toLowerCase();
            if(bs[i].form===f&&(t==='submit'||t==='image')){b=bs[i];break;}
          }
          if(b){if(!b.disabled){b.click();}}
          else{try{if(f.requestSubmit){f.requestSubmit();}else{f.submit();}}catch(x){}}
        }
      }
      key('keyup');
    }
    function move(d){
      var r=field?sel():null;
      if(r){
        var p=d<0?(r[0]===r[1]?Math.max(0,r[0]-1):r[0]):(r[0]===r[1]?Math.min(el.value.length,r[1]+1):r[1]);
        caret(p);
      }else{
        try{window.getSelection().modify('move',d<0?'backward':'forward','character');}catch(x){}
      }
    }
    if(op==='insert'){insert(text);}
    else if(op==='delete'){del();}
    else if(op==='enter'){enter();}
    else if(op==='left'){move(-1);}
    else if(op==='right'){move(1);}
    return 'ok';
    })
    """#

    /// The script to evaluate (in the client world of the focused field's frame) for a key's action; nil for hide.
    public static func script(for a: KeyboardAction) -> String? {
        let op: String, text: String
        switch a {
        case .insert(let s): (op, text) = ("insert", s)
        case .deleteBackward: (op, text) = ("delete", "")
        case .enter: (op, text) = ("enter", "")
        case .moveCaret(let n): (op, text) = (n < 0 ? "left" : "right", "")
        case .hide: return nil
        }
        return typer + "(" + jsString(op) + "," + jsString(text) + ");"
    }

    /// `s` as a double-quoted JavaScript string literal: quotes, backslashes, control characters, the line and
    /// paragraph separators and `<` / `>` escaped, so any typed text is data, never code.
    public static func jsString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "<", ">", "\u{2028}", "\u{2029}":
                out += String(format: "\\u%04X", u.value)
            default:
                if u.value < 0x20 || u.value == 0x7F {
                    out += String(format: "\\u%04X", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }
}

public extension BrowserState {
    /// Like `isNear`, with the touch area reaching down over the keyboard while it is shown.
    func isNear(_ p: Vec3, keyboardShown: Bool, margin: Double = Browser.touchMargin) -> Bool {
        guard keyboardShown else { return isNear(p, margin: margin) }
        let below = BrowserKeyboard.gapBelowPanel + BrowserKeyboard.height
        let d = Vec3(p.x - pos.x, p.y - pos.y, p.z - pos.z)
        let r = right, n = normal
        let u = d.x * r.x + d.z * r.z, w = d.x * n.x + d.z * n.z
        return abs(u) <= width / 2 + margin && d.y <= height / 2 + margin && d.y >= -height / 2 - below - margin
            && abs(w) <= margin
    }
}
