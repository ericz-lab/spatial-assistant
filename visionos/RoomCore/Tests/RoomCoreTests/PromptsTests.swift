import Foundation
import Testing
@testable import RoomCore

@Suite struct PromptsTests {
    func tower(turn: TowerPlayer = .human, phase: TowerPhase = .idle, status: TowerStatus = .playing) -> TowerState {
        TowerState(base: TowerBase(x: 2, y: 0, z: 2), turn: turn, status: status, phase: phase)
    }

    @Test func towerStatusInBothLanguages() {
        #expect(tower().statusText(.zh) == "轮到你了——捏住一块积木抽出来\n你 0 · AI 0")
        #expect(tower().statusText(.en) == "Your turn — pinch a block and pull it out\nYou 0 · AI 0")
        #expect(tower(phase: .held).statusLine(.zh) == "把积木抽出来，放在塔旁边")
        #expect(tower(phase: .moving).statusLine(.zh) == "正在把你的积木放到一边…")
        #expect(tower(turn: .ai, phase: .moving).statusLine(.zh) == "AI 正在抽积木…")
        #expect(tower(turn: .ai, phase: .moving).statusLine(.en) == "AI is taking a block out…")
        #expect(tower(phase: .settling).statusLine(.zh) == "等塔稳下来…")
        #expect(tower(turn: .ai).statusLine(.zh) == "轮到 AI 了")
        #expect(tower(status: .humanWins).statusLine(.zh) == "塔倒了——你赢了！")
        #expect(tower(status: .aiWins).statusLine(.zh) == "塔倒了——AI 赢了")
        #expect(tower(status: .aiWins).statusLine(.en) == "Tower fell — the AI wins")
        var none = tower(status: .humanWins)
        none.endReason = .noMoves
        #expect(none.statusLine(.zh) == "AI 没有能抽的积木了——你赢了！")
        none.status = .aiWins
        #expect(none.statusLine(.zh) == "你没有能抽的积木了——AI 赢了")
        // The counts line.
        var t = tower()
        t.blocks = [TowerBlock(id: "a", level: 0, slot: 0, x: 0, y: 0, z: 0, takenBy: .human),
                    TowerBlock(id: "b", level: 0, slot: 1, x: 0, y: 0, z: 0, takenBy: .ai),
                    TowerBlock(id: "c", level: 0, slot: 2, x: 0, y: 0, z: 0, takenBy: .human)]
        #expect(t.statusText(.zh).hasSuffix("\n你 2 · AI 1"))
        #expect(t.statusText(.en).hasSuffix("\nYou 2 · AI 1"))
    }

    @Test func chessStatusInBothLanguages() {
        let b = ChessBoardPose(x: 2, y: 0.8, z: 1, yaw: 0)
        var c = ChessState(board: b, pieces: [])
        #expect(Prompts.chessStatus(c, .zh) == "轮到你（红方）走")
        #expect(Prompts.chessStatus(c, .en) == "Your move (Red)")
        c.inCheck = true
        #expect(Prompts.chessStatus(c, .zh) == "轮到你（红方）走 · 将军！")
        #expect(Prompts.chessStatus(c, .en) == "Your move (Red) · Check!")
        c.turn = .black; c.inCheck = false
        #expect(Prompts.chessStatus(c, .zh) == "黑方思考中…")
        #expect(Prompts.chessStatus(c, .en) == "Black is thinking…")
        c.status = "red_wins"
        #expect(Prompts.chessStatus(c, .zh) == "红方胜！")
        c.status = "black_wins"
        #expect(Prompts.chessStatus(c, .en) == "Black wins")
        c.status = "draw"
        #expect(Prompts.chessStatus(c, .zh) == "和棋")
    }

    @Test func refusalsUseTheCodeInChineseAndTheReasonOtherwise() {
        #expect(Prompts.refusal(code: "not_your_turn", reason: "Not your turn: it is Black to move", .zh) == "还没轮到你")
        #expect(Prompts.refusal(code: "not_your_turn", reason: "Not your turn: it is Black to move", .en) == "Not your turn: it is Black to move")
        #expect(Prompts.refusal(code: "cannot_take", reason: "That block cannot be taken", .zh) == "这块积木不能抽")
        #expect(Prompts.refusal(code: nil, reason: "Only the console can set the language", .zh) == "Only the console can set the language")
        #expect(Prompts.refusal(code: "something_new", reason: "Something new", .zh) == "Something new")
        // Every code the server sends has a Chinese text.
        for code in ["no_game", "no_tower", "game_over", "not_your_turn", "off_board", "no_piece", "illegal_move",
                     "king_in_check", "nothing_to_undo", "only_headset_grabs", "block_moving", "cannot_take"] {
            #expect(Prompts.zhRefusals[code] != nil)
        }
    }

    @Test func languageDecodesAndEncodes() throws {
        let base = #"{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":0,"y":0,"z":0}"#
        #expect(try JSONDecoder().decode(RoomState.self, from: Data((base + "}").utf8)).language == .zh)
        #expect(try JSONDecoder().decode(RoomState.self, from: Data((base + #","language":"en"}"#).utf8)).language == .en)
        #expect(try JSONDecoder().decode(RoomState.self, from: Data((base + #","language":"fr"}"#).utf8)).language == .zh)
        #expect(ClientMessage.languageSet(.en).json() == #"{"language":"en","type":"language.set"}"#)
    }
}
