// The headset's game prompts (the tower and chess status labels and the refusals flashed on
// them) in the language the console picked (`state.language`, not the system locale). The
// headset's control panel and the Mac console stay English.

import Foundation

public extension TowerState {
    /// The headset tower label: `statusText` (English) or its Chinese version, the state line and then
    /// the counts line ("你 3 · AI 2").
    func statusText(_ language: PromptLanguage) -> String {
        guard language == .zh else { return statusText }
        return statusLine(language) + "\n" + "你 \(takenCounts.human) · AI \(takenCounts.ai)"
    }

    /// The first line of the headset tower label.
    func statusLine(_ language: PromptLanguage) -> String {
        guard language == .zh else { return statusLine }
        switch status {
        case .humanWins: return endReason == .noMoves ? "AI 没有能抽的积木了——你赢了！" : "塔倒了——你赢了！"
        case .aiWins: return endReason == .noMoves ? "你没有能抽的积木了——AI 赢了" : "塔倒了——AI 赢了"
        case .playing: break
        }
        switch (turn, phase) {
        case (.human, .idle): return "轮到你了——捏住一块积木抽出来"
        case (.human, .held): return "把积木抽出来，放在塔旁边"
        case (.human, .moving): return "正在把你的积木放到一边…"
        case (.ai, .moving): return "AI 正在抽积木…"
        case (_, .settling): return "等塔稳下来…"
        case (.ai, _): return "轮到 AI 了"
        }
    }
}

public enum Prompts {
    /// The headset chess label; the user plays Red.
    public static func chessStatus(_ c: ChessState, _ language: PromptLanguage) -> String {
        let zh = language == .zh
        switch c.status {
        case "red_wins": return zh ? "红方胜！" : "Red wins!"
        case "black_wins": return zh ? "黑方胜" : "Black wins"
        case "draw": return zh ? "和棋" : "Draw"
        default:
            let base = c.turn == .red ? (zh ? "轮到你（红方）走" : "Your move (Red)") : (zh ? "黑方思考中…" : "Black is thinking…")
            return c.inCheck ? base + (zh ? " · 将军！" : " · Check!") : base
        }
    }

    /// Chinese text of the server's refusal codes (shared/protocol.ts ErrorCode).
    static let zhRefusals: [String: String] = [
        "no_game": "现在没有棋局",
        "no_tower": "现在没有积木塔",
        "game_over": "这局已经结束了",
        "not_your_turn": "还没轮到你",
        "off_board": "超出棋盘了",
        "no_piece": "那里没有棋子",
        "illegal_move": "这步不合规则",
        "king_in_check": "不能这样走：走完会被将军",
        "nothing_to_undo": "没有可以撤销的",
        "only_headset_grabs": "只有头显能拿起东西",
        "block_moving": "有积木正在移动，稍等一下",
        "cannot_take": "这块积木不能抽",
        "no_tree": "没有这棵圣诞树",
        "too_many_trees": "圣诞树太多了，最多 6 棵",
        "tree_overlap": "离另一棵树太近了，树不能叠在一起",
        "too_many_ornaments": "球和灯太多了，最多 200 个",
        "no_ornament": "那个球或灯已经不在了",
        "no_browser": "现在没有打开浏览器",
        "bad_url": "只能打开 http 或 https 网址",
        "no_prop": "那个东西已经不在了",
        "too_many_props": "球和气球太多了，最多 60 个",
        "prop_held": "它正被拿在手里",
        "no_headset": "看不到你在哪，没法扔给你",
        "hand_not_tracked": "没看到你的手",
        "too_far": "离得太远了，够不着",
        "no_dice": "没有这副骰子",
        "too_many_dice": "骰子太多了，最多 4 副",
        "dice_busy": "骰子正在动，稍等一下",
        "dice_covered": "骰子还盖在骰盅里",
        "dice_not_covered": "骰盅没有盖上",
        "no_decor": "那件挂饰已经不在了",
        "too_many_decor": "挂饰太多了，最多 60 件",
        "decor_overlap": "和墙上另一件挂饰叠在一起了",
        "decor_too_big": "这面墙放不下这么大的",
        "not_a_frame": "只有画框能换样式和图片",
        "no_image": "找不到这张图片，请先上传",
    ]

    /// A refusal to flash on a headset label: in Chinese the code's text, in English (or for a
    /// missing or unknown code) the server's English `reason`.
    public static func refusal(code: String?, reason: String, _ language: PromptLanguage) -> String {
        guard language == .zh, let code, let text = zhRefusals[code] else { return reason }
        return text
    }
}
