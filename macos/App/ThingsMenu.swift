// Right-click menu items for balls, balloons, dice sets and wall decorations, in both grid views: what to do
// with the thing under the click, the "Add …" / "Place Dice Cup" / "Hang on … Wall" submenus that place
// a new one at the click, and clearing them all. Titles and refusals come from RoomCore (PropsConsole,
// DecorConsole); every item that the server would refuse is disabled with the reason in its title.

import AppKit
import RoomCore
import SwiftUI

@MainActor
struct ThingsMenu {
    let model: ConsoleModel

    // MARK: on a thing

    /// Items for the ball or balloon under the click.
    func addProp(_ m: NSMenu, _ p: Prop, _ s: RoomState) {
        if let why = p.tossRefusal(s) {
            m.addItem(ClosureMenuItem("\(p.name): Toss to Me — \(why)", enabled: false) {})
        } else {
            m.addItem(ClosureMenuItem("\(p.name): Toss to Me") { model.send(.prop(.toss(id: p.id))) })
        }
        m.addItem(ClosureMenuItem("Remove \(p.name)") { model.send(.prop(.remove(id: p.id))) })
    }

    /// Items for the dice set under the click: Shake, Lift Cup or Cover (whichever applies), Remove.
    func addDice(_ m: NSMenu, _ d: DiceSet) {
        func item(_ c: DiceCommand, _ title: String) -> NSMenuItem {
            if let why = d.refusal(c) { return ClosureMenuItem("\(d.name): \(title) — \(why)", enabled: false) {} }
            return ClosureMenuItem("\(d.name): \(title)") { model.dice(c, d.id) }
        }
        m.addItem(item(.shake, "Shake"))
        m.addItem(d.covered || d.action != nil ? item(.lift, "Lift Cup") : item(.cover, "Cover"))
        m.addItem(ClosureMenuItem("\(d.name): Zoom In to Read the Dice") { model.zoomToDice(d.id) })
        m.addItem(ClosureMenuItem("Remove \(d.name)") { model.send(.prop(.diceRemove(set: d.id))) })
    }

    /// Items for the wall decoration under the click: size, frame style and mat, take it down.
    /// (Picture items for frames are added by PictureMenu.)
    func addDecor(_ m: NSMenu, _ it: DecorState, _ s: RoomState) {
        let n = it.name
        m.addItem(submenu("\(n): Size (\(it.size.title))") { sub in
            for size in DecorSize.allCases {
                let dims = Decor.dims(it.kind, size, aspect: it.aspect, mat: it.mat)
                let title = "\(size.title) " + String(format: "(%.2f × %.2f m)", dims.w, dims.h)
                let why = size == it.size ? nil : Decor.changeRefusal(it, size: size, in: s.decor, s.room)
                let i = ClosureMenuItem(why.map { "\(title) — \($0)" } ?? title, enabled: why == nil) {
                    if size != it.size { model.send(.decor(.resize(id: it.id, size: size))) }
                }
                i.state = size == it.size ? .on : .off
                sub.addItem(i)
            }
        })
        if it.isFrame {
            m.addItem(submenu("\(n): Frame Style (\(it.style.title))") { sub in
                for st in FrameStyle.allCases {
                    let i = ClosureMenuItem(st.title) { if st != it.style { model.send(.decor(.style(id: it.id, style: st))) } }
                    i.image = Self.frameSwatch(st)
                    i.state = st == it.style ? .on : .off
                    sub.addItem(i)
                }
            })
            let title = it.mat ? "\(n): Remove Mat" : "\(n): Add White Mat"
            if let why = Decor.changeRefusal(it, mat: !it.mat, in: s.decor, s.room) {
                m.addItem(ClosureMenuItem("\(title) — \(why)", enabled: false) {})
            } else {
                m.addItem(ClosureMenuItem(title) { model.send(.decor(.style(id: it.id, mat: !it.mat))) })
            }
        }
        if it.isFrame { addPictureItems(m, it, s) }
        m.addItem(ClosureMenuItem("Take Down \(n)") { model.send(.decor(.remove(id: it.id))) })
    }

    /// A frame's picture: choose a file, paste from the clipboard (only when it holds a picture), one of the
    /// recent pictures on the server, or take it out.
    private func addPictureItems(_ m: NSMenu, _ it: DecorState, _ s: RoomState) {
        let n = it.name, pics = model.pictures
        let send: (ClientMessage) -> Void = { [model] msg in model.send(msg) }
        pics.refreshRecent()
        m.addItem(ClosureMenuItem("\(n): Choose Picture…") { pics.choose(for: it, send: send) })
        let canPaste = PasteboardPicture.available(.general)
        m.addItem(ClosureMenuItem(canPaste ? "\(n): Paste Picture" : "\(n): Paste Picture — the clipboard holds no picture", enabled: canPaste) {
            pics.put(pasteboard: .general, into: it, send: send)
        })
        if pics.recent.isEmpty {
            m.addItem(ClosureMenuItem("\(n): Recent Pictures — none uploaded yet", enabled: false) {})
        } else {
            m.addItem(submenu("\(n): Recent Pictures") { sub in
                for (i, p) in pics.recent.prefix(12).enumerated() {
                    let users = s.decor.filter { $0.image == p.id && $0.id != it.id }.map(\.name)
                    let title = "\(i + 1). \(p.sizeText)" + (users.isEmpty ? "" : " (in \(users.joined(separator: ", ")))")
                    let item = ClosureMenuItem(title) { if it.image != p.id { pics.show(p, in: it, send: send) } }
                    item.state = it.image == p.id ? .on : .off
                    if let img = pics.images[p.id] {
                        let h = 36.0, w = min(72, h * Double(img.width) / Double(max(img.height, 1)))
                        item.image = NSImage(cgImage: img, size: NSSize(width: w, height: h))
                    }
                    item.setAccessibilityLabel("Show recent picture \(i + 1), \(p.sizeText), in \(n)")
                    sub.addItem(item)
                }
            })
        }
        m.addItem(ClosureMenuItem("\(n): Remove Picture", enabled: it.image != nil) { model.send(.decor(.image(id: it.id, image: nil))) })
    }

    // MARK: placing new ones at the click

    /// Add Ball ▸, Add Balloon ▸, Place Dice Cup ▸ and Hang on <Wall> ▸ (with moving an item there), at `at`.
    func addPlaceItems(_ m: NSMenu, _ s: RoomState, at: Vec3, target: DecorTarget) {
        if let why = PropsMenu.addRefusal(s) {
            m.addItem(ClosureMenuItem("Add Ball — \(why)", enabled: false) {})
            m.addItem(ClosureMenuItem("Add Balloon — \(why)", enabled: false) {})
        } else {
            m.addItem(submenu("Add Ball") { sub in
                for v in BallVariant.allCases {
                    let i = ClosureMenuItem(v.title) { model.addBall(v, at: at) }
                    i.image = Self.ballSwatch(v)
                    i.setAccessibilityLabel("Add a \(v.title.lowercased()) here")
                    sub.addItem(i)
                }
            })
            m.addItem(submenu("Add Balloon") { sub in
                for g in PropsMenu.balloonGroups {
                    sub.addItem(submenu(g.title) { colours in
                        for c in BalloonColor.allCases {
                            let i = ClosureMenuItem(c.title) { model.addBalloon(c, shape: g.shape, gas: g.gas, at: at) }
                            i.image = TreeMenu.swatch(c.hex)
                            i.setAccessibilityLabel("Add a \(c.rawValue) \(g.shape == .heart ? "heart " : "")\(g.gas.rawValue) balloon here")
                            colours.addItem(i)
                        }
                    })
                }
            })
        }
        if let why = PropsMenu.diceRefusal(s) {
            m.addItem(ClosureMenuItem("Place Dice Cup — \(why)", enabled: false) {})
        } else {
            m.addItem(submenu("Place Dice Cup") { sub in
                for n in DiceSpec.minDice...DiceSpec.maxDice {
                    sub.addItem(ClosureMenuItem(PropsMenu.diceCountTitle(n)) { model.placeDice(count: n, at: at) })
                }
            })
        }
        m.addItem(submenu(target.menuTitle) { sub in addHangItems(sub, s, target) })
    }

    /// Inside "Hang on <Wall>": a frame of each style, the other kinds, and moving an existing item there.
    private func addHangItems(_ sub: NSMenu, _ s: RoomState, _ t: DecorTarget) {
        func hangItem(_ kind: DecorKind, _ title: String, style: FrameStyle? = nil, mat: Bool = false) -> NSMenuItem {
            if let why = Decor.addRefusal(kind, at: t, mat: mat, in: s.decor, s.room) {
                return ClosureMenuItem("\(title) — \(why)", enabled: false) {}
            }
            return ClosureMenuItem(title) { model.hang(kind, at: t, style: style, mat: kind == .frame ? mat : nil) }
        }
        sub.addItem(submenu("Picture Frame") { frames in
            for mat in [false, true] {
                for st in FrameStyle.allCases {
                    let i = hangItem(.frame, mat ? "\(st.title) Frame with White Mat" : "\(st.title) Frame", style: st, mat: mat)
                    i.image = Self.frameSwatch(st)
                    frames.addItem(i)
                }
                if !mat { frames.addItem(.separator()) }
            }
        })
        for kind in DecorKind.allCases where kind != .frame {
            sub.addItem(hangItem(kind, kind.menuTitle))
        }
        guard !s.decor.isEmpty else { return }
        sub.addItem(.separator())
        sub.addItem(submenu("Move a Decoration Here") { moves in
            for it in s.decor {
                let title = "Move \(it.name) Here"
                if let why = Decor.moveRefusal(it, to: t, in: s.decor, s.room) {
                    moves.addItem(ClosureMenuItem("\(title) — \(why)", enabled: false) {})
                } else {
                    moves.addItem(ClosureMenuItem(title) { model.moveDecor(it, to: t) })
                }
            }
        })
    }

    /// "Remove All Balls and Balloons (3)" and "Take Down All Wall Decor (4)", disabled when there are none.
    func addClearItems(_ m: NSMenu, _ s: RoomState) {
        let np = s.props.count, nd = s.decor.count
        m.addItem(ClosureMenuItem(np == 0 ? "Remove All Balls and Balloons" : "Remove All Balls and Balloons (\(np))", enabled: np > 0) {
            model.send(.prop(.clear))
        })
        m.addItem(ClosureMenuItem(nd == 0 ? "Take Down All Wall Decor" : "Take Down All Wall Decor (\(nd))", enabled: nd > 0) {
            model.send(.decor(.clear))
        })
    }

    // MARK: helpers

    func submenu(_ title: String, _ fill: (NSMenu) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        sub.delegate = model.menuTracker
        fill(sub)
        item.submenu = sub
        return item
    }

    /// Menu titles, submenus indented (for the snapshot log).
    static func titles(_ m: NSMenu, indent: String = "") -> [String] {
        m.items.flatMap { i -> [String] in
            if i.isSeparatorItem { return [indent + "—"] }
            let mark = i.state == .on ? " ✓" : ""
            let line = indent + i.title + (i.isEnabled ? "" : " [disabled]") + mark + (i.submenu == nil ? "" : " ▸")
            return [line] + (i.submenu.map { titles($0, indent: indent + "    ") } ?? [])
        }
    }

    /// A tiny ball with its colours, for the Add Ball items.
    static func ballSwatch(_ v: BallVariant) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: true) { r in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            BallArt.draw(v, in: ctx, center: CGPoint(x: r.midX, y: r.midY), radius: 6, angle: 0.3)
            return true
        }
    }

    /// A small square frame in that finish.
    static func frameSwatch(_ st: FrameStyle) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            NSColor(Color(hex: DecorArt.frameHex(st)) ?? .brown).setFill()
            NSBezierPath(rect: r.insetBy(dx: 1, dy: 1)).fill()
            NSColor(white: 0.85, alpha: 1).setFill()
            NSBezierPath(rect: r.insetBy(dx: 4, dy: 4)).fill()
            NSColor.black.withAlphaComponent(0.5).setStroke()
            NSBezierPath(rect: r.insetBy(dx: 1, dy: 1)).stroke()
            return true
        }
    }
}
