import Foundation
import CoreGraphics

// MARK: - スワイプジェスチャの判定 (UIKit 非依存・テスト対象)
//
// 英字面の文字キー上の左右スワイプでカーソル移動、削除キー上の左スワイプで
// 距離に応じた連続削除を行う。ここは「開始点からの移動量 (pt)」から
// 判定と文字数への量子化だけを行う純粋な計算で、タッチの追跡と実際の
// カーソル移動・削除は KeyboardCanvas / KeyboardViewController が行う。

enum SwipeGestureMetrics {
    /// 水平移動がこれを超えたらスワイプとみなす (pt)。通常のタップの指の
    /// ぶれはこれより小さい。
    static let activationThreshold = 10.0
    /// カーソル移動で 1 文字ぶんに当たる水平移動量 (pt)。
    static let cursorPointsPerCharacter = 10.0
    /// 削除スクラブで 1 文字ぶんに当たる左方向の移動量 (pt)。
    static let deletePointsPerCharacter = 12.0
    /// 直前の文字キー確定からこの時間 (秒) 未満に始まったタッチでは
    /// カーソル移動スワイプを無効にする (連打中の指のぶれによる誤発動防止)。
    static let cursorSwipeTypingBurstWindow: TimeInterval = 0.3
}

/// 連打中のカーソル移動スワイプ抑止ゲート。
/// 文字キーの touchDown 確定時刻を記憶し、新しいタッチ開始時刻が
/// `suppressionWindow` (既定 300 ms) 未満なら、そのタッチ全体で
/// カーソル移動スワイプを無効と判定する。
struct CursorSwipeTypingGate {
    private(set) var lastCommitTime: TimeInterval?
    let suppressionWindow: TimeInterval

    init(suppressionWindow: TimeInterval = SwipeGestureMetrics.cursorSwipeTypingBurstWindow) {
        self.suppressionWindow = suppressionWindow
    }

    /// 文字キーが touchDown で確定した時刻を記録する。
    mutating func recordCommit(at time: TimeInterval) {
        lastCommitTime = time
    }

    /// 指定時刻に始まる新しいタッチでカーソル移動スワイプを許可するか。
    /// まだ確定履歴が無い、または直前確定から `suppressionWindow` 以上
    /// 経過していれば true。
    func allowsSwipe(at touchStartTime: TimeInterval) -> Bool {
        guard let lastCommitTime else { return true }
        return touchStartTime >= lastCommitTime + suppressionWindow
    }

    /// 指定時刻に始まるタッチ用の `CursorSwipeTracker` を生成する。
    /// 抑止ウィンドウ内なら最初から無効化 (`.failed`) したトラッカーを返し、
    /// そのタッチは終了までカーソル移動モードに入らない。
    func makeTracker(at touchStartTime: TimeInterval) -> CursorSwipeTracker {
        CursorSwipeTracker(enabled: allowsSwipe(at: touchStartTime))
    }
}

/// 文字キー上の左右スワイプによるカーソル移動の追跡。
struct CursorSwipeTracker {
    enum State: Equatable {
        /// まだ判定していない (通常のタップとして扱われている)。
        case pending
        /// カーソル移動モード。押していたキーの文字は入力しない。
        case moving
        /// カーソル移動モード中に縦方向が支配的になって解除した。
        /// このタッチでは文字入力もカーソル移動もしない。
        case stopped
        /// スワイプではない (縦に動いた)。通常のタップとして続ける。
        case failed
    }

    private(set) var state: State = .pending
    /// これまでに動かした文字数 (右が正)。
    private(set) var movedCharacters = 0
    let threshold: Double
    let pointsPerCharacter: Double

    init(threshold: Double = SwipeGestureMetrics.activationThreshold,
         pointsPerCharacter: Double = SwipeGestureMetrics.cursorPointsPerCharacter,
         enabled: Bool = true) {
        self.threshold = threshold
        self.pointsPerCharacter = pointsPerCharacter
        if !enabled {
            self.state = .failed
        }
    }

    /// 開始点からの移動量 (dx: 右が正, dy: 下が正) を受け取り、今回動かす
    /// 文字数 (右=文末方向が正) を返す。動かさないときは 0。
    mutating func update(dx: Double, dy: Double) -> Int {
        switch state {
        case .pending:
            if abs(dx) >= threshold && abs(dx) > abs(dy) {
                state = .moving
            } else if abs(dy) >= threshold && abs(dy) >= abs(dx) {
                state = .failed
                return 0
            } else {
                return 0
            }
        case .moving:
            if abs(dy) >= threshold && abs(dy) > abs(dx) {
                state = .stopped
                return 0
            }
        case .stopped, .failed:
            return 0
        }
        let target = Int((dx / pointsPerCharacter).rounded(.towardZero))
        let delta = target - movedCharacters
        movedCharacters = target
        return delta
    }
}

/// 削除キー上の左スワイプによる連続削除の追跡。削除数は「開始点からの
/// 最大左移動量」で決まり、右へ戻しても減らず (復活しない)、戻してから
/// 同じ区間を再び左へ通過しても二重には削除しない。
struct DeleteSwipeTracker {
    enum State: Equatable {
        case pending
        /// 削除スクラブ中。
        case scrubbing
        /// スワイプではない (右・縦に動いた)。通常のタップ/長押しとして続ける。
        case failed
    }

    private(set) var state: State = .pending
    private(set) var deletedCharacters = 0
    private var maxLeft = 0.0
    let threshold: Double
    let pointsPerCharacter: Double

    init(threshold: Double = SwipeGestureMetrics.activationThreshold,
         pointsPerCharacter: Double = SwipeGestureMetrics.deletePointsPerCharacter) {
        self.threshold = threshold
        self.pointsPerCharacter = pointsPerCharacter
    }

    /// 開始点からの移動量を受け取り、今回追加で削除する文字数 (0 以上) を返す。
    mutating func update(dx: Double, dy: Double) -> Int {
        let left = -dx
        switch state {
        case .pending:
            if left >= threshold && left > abs(dy) {
                state = .scrubbing
            } else if (abs(dy) >= threshold && abs(dy) >= left) || dx >= threshold {
                state = .failed
                return 0
            } else {
                return 0
            }
        case .scrubbing:
            break
        case .failed:
            return 0
        }
        maxLeft = max(maxLeft, left)
        let target = Int(maxLeft / pointsPerCharacter)
        let delta = max(0, target - deletedCharacters)
        deletedCharacters += delta
        return delta
    }
}

// MARK: - 文字キー領域の静的ヒット分割 (UIKit 非依存・テスト対象)
//
// 文字キー領域 (数字行〜シフト/削除行の4行、全幅) のどの点も、ちょうど1つの
// キーに割り当てる。各キーの受け持ちは「キー面を周囲の隙間の中点まで広げた
// ピッチセル」で、領域の外周に面するキーは領域の端まで広げる。予測や動的な
// 拡縮はしない。KeyboardKey.point(inside:) がこの受け持ち矩形で判定するので、
// UIKit の通常のヒットテストがそのまま隙間の点を最寄りのキーへ届ける。
enum KeyHitTiling {
    /// rows: 行ごとのキー面 (上の行から、行内は左から順)。area: 文字キー領域。
    /// 戻り値は rows と同じ形の受け持ち矩形。隣接する受け持ちは境界を共有し、
    /// CGRect.contains は右端・下端を含まないので、境界上の点も1キーに決まる。
    static func territories(rows: [[CGRect]], area: CGRect) -> [[CGRect]] {
        let bands = rows.map { row in (top: row.map(\.minY).min() ?? area.minY, bottom: row.map(\.maxY).max() ?? area.maxY) }
        return rows.enumerated().map { r, row in
            let top = r == 0 ? area.minY : (bands[r - 1].bottom + bands[r].top) / 2
            let bottom = r == rows.count - 1 ? area.maxY : (bands[r].bottom + bands[r + 1].top) / 2
            return row.enumerated().map { c, face in
                let left = c == 0 ? area.minX : (row[c - 1].maxX + face.minX) / 2
                let right = c == row.count - 1 ? area.maxX : (face.maxX + row[c + 1].minX) / 2
                return CGRect(x: left, y: top, width: right - left, height: bottom - top)
            }
        }
    }

    /// 点を受け持つキーの (行, 列)。領域外なら nil。
    static func resolve(_ point: CGPoint, in territories: [[CGRect]]) -> (row: Int, column: Int)? {
        for (r, row) in territories.enumerated() {
            for (c, rect) in row.enumerated() where rect.contains(point) { return (r, c) }
        }
        return nil
    }
}
