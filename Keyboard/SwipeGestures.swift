import Foundation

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
         pointsPerCharacter: Double = SwipeGestureMetrics.cursorPointsPerCharacter) {
        self.threshold = threshold
        self.pointsPerCharacter = pointsPerCharacter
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
