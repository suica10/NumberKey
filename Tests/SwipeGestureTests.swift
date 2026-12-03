import XCTest
@testable import PhraseStore

/// 文字キーの左右スワイプ (カーソル移動) と削除キーの左スワイプ (削除スクラブ)
/// の判定・量子化。
final class SwipeGestureTests: XCTestCase {
    private let step = SwipeGestureMetrics.cursorPointsPerCharacter
    private let deleteStep = SwipeGestureMetrics.deletePointsPerCharacter

    // MARK: - カーソル移動

    func testSmallJitterStaysATap() {
        var tracker = CursorSwipeTracker()
        XCTAssertEqual(tracker.update(dx: 4, dy: 3), 0)
        XCTAssertEqual(tracker.update(dx: -6, dy: 5), 0)
        XCTAssertEqual(tracker.state, .pending)
    }

    func testHorizontalMoveEntersCursorModeAndQuantizesByCharacter() {
        var tracker = CursorSwipeTracker()
        XCTAssertEqual(tracker.update(dx: SwipeGestureMetrics.activationThreshold, dy: 2), Int(SwipeGestureMetrics.activationThreshold / step))
        XCTAssertEqual(tracker.state, .moving)
        var total = tracker.movedCharacters
        total += tracker.update(dx: step * 3.5, dy: 2)
        XCTAssertEqual(total, 3)
        total += tracker.update(dx: step * 5, dy: 0)
        XCTAssertEqual(total, 5)
    }

    func testLeftMovesTowardStartAndReversalFollowsFinger() {
        var tracker = CursorSwipeTracker()
        var total = tracker.update(dx: -step * 4, dy: 0)
        XCTAssertEqual(total, -4)
        // 指を右へ戻せばカーソルも戻る (連続追随)。
        total += tracker.update(dx: -step * 1, dy: 0)
        XCTAssertEqual(total, -1)
        total += tracker.update(dx: step * 2, dy: 0)
        XCTAssertEqual(total, 2)
    }

    func testVerticalBeforeActivationFailsSoTapIsKept() {
        var tracker = CursorSwipeTracker()
        XCTAssertEqual(tracker.update(dx: 3, dy: 12), 0)
        XCTAssertEqual(tracker.state, .failed)
        // 失敗後は横に動いても何もしない。
        XCTAssertEqual(tracker.update(dx: 40, dy: 12), 0)
        XCTAssertEqual(tracker.state, .failed)
    }

    func testVerticalDominanceDuringCursorModeStops() {
        var tracker = CursorSwipeTracker()
        XCTAssertEqual(tracker.update(dx: step * 2, dy: 0), 2)
        XCTAssertEqual(tracker.update(dx: step * 2, dy: step * 4), 0)
        XCTAssertEqual(tracker.state, .stopped)
        XCTAssertEqual(tracker.update(dx: step * 6, dy: step * 4), 0)
        XCTAssertEqual(tracker.movedCharacters, 2)
    }

    // MARK: - 削除スクラブ

    func testDeleteTapAndRightOrVerticalMovesAreNotScrubs() {
        var tap = DeleteSwipeTracker()
        XCTAssertEqual(tap.update(dx: -3, dy: 2), 0)
        XCTAssertEqual(tap.state, .pending)
        var right = DeleteSwipeTracker()
        XCTAssertEqual(right.update(dx: 15, dy: 0), 0)
        XCTAssertEqual(right.state, .failed)
        var vertical = DeleteSwipeTracker()
        XCTAssertEqual(vertical.update(dx: -4, dy: 15), 0)
        XCTAssertEqual(vertical.state, .failed)
    }

    func testLeftScrubDeletesOnePerThresholdCrossed() {
        var tracker = DeleteSwipeTracker()
        var deleted = tracker.update(dx: -SwipeGestureMetrics.activationThreshold, dy: 0)
        XCTAssertEqual(tracker.state, .scrubbing)
        deleted += tracker.update(dx: -deleteStep * 1.2, dy: 0)
        XCTAssertEqual(deleted, 1)
        deleted += tracker.update(dx: -deleteStep * 3.9, dy: 1)
        XCTAssertEqual(deleted, 3)
        XCTAssertEqual(tracker.deletedCharacters, 3)
    }

    func testMovingBackRightNeitherRestoresNorDoubleDeletes() {
        var tracker = DeleteSwipeTracker()
        var deleted = tracker.update(dx: -deleteStep * 4, dy: 0)
        XCTAssertEqual(deleted, 4)
        // 右へ戻しても削除済みは減らない (負の値を返さない)。
        deleted += tracker.update(dx: -deleteStep * 1, dy: 0)
        XCTAssertEqual(deleted, 4)
        // 同じ区間を再び左へ通過しても二重に削除しない。
        deleted += tracker.update(dx: -deleteStep * 4, dy: 0)
        XCTAssertEqual(deleted, 4)
        // 最大左移動量を超えた分だけ追加で削除する。
        deleted += tracker.update(dx: -deleteStep * 6, dy: 0)
        XCTAssertEqual(deleted, 6)
    }

    func testLargeJumpDeletesAllCrossedCharactersAtOnce() {
        var tracker = DeleteSwipeTracker()
        XCTAssertEqual(tracker.update(dx: -deleteStep * 5, dy: 0), 5)
    }

    func testChosenConstantsAreInSpecifiedRanges() {
        XCTAssertTrue((8.0...12.0).contains(SwipeGestureMetrics.cursorPointsPerCharacter))
        XCTAssertTrue((10.0...14.0).contains(SwipeGestureMetrics.deletePointsPerCharacter))
    }
}
