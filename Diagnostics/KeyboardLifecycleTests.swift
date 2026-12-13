import XCTest
import UIKit

@MainActor
final class MockDocument: KeyboardDocument {
    var text = NSMutableString(string: "")
    var cursor = 0
    var marked: NSRange?
    var onWrite: (() -> Void)?
    var before: String? { text.substring(to: cursor) }
    var after: String? { text.substring(from: cursor) }
    func setMarkedText(_ value: String, selectedRange: NSRange) {
        let range = marked ?? NSRange(location: cursor, length: 0)
        text.replaceCharacters(in: range, with: value)
        marked = NSRange(location: range.location, length: value.utf16.count)
        cursor = range.location + selectedRange.location
        onWrite?()
    }
    func unmarkText() { marked = nil; onWrite?() }
    func insertText(_ value: String) {
        let range = marked ?? NSRange(location: cursor, length: 0)
        text.replaceCharacters(in: range, with: value)
        cursor = range.location + value.utf16.count; marked = nil
        onWrite?()
    }
    func deleteBackward() {
        guard cursor > 0 else { return }
        let range = text.rangeOfComposedCharacterSequence(at: cursor - 1)
        text.deleteCharacters(in: range); cursor = range.location; marked = nil
        onWrite?()
    }
    func move(_ offset: Int) { cursor = min(text.length, max(0, cursor + offset)); onWrite?() }
}

final class KeyboardLifecycleTests: XCTestCase {
    @MainActor
    private func keyboard(japanese: Bool = true) -> (KeyboardViewController, MockDocument) {
        let controller = KeyboardViewController()
        let document = MockDocument()
        let defaults = UserDefaults(suiteName: "layout-tests-" + UUID().uuidString)!
        controller.settings = KeyboardSettings(defaults: defaults)
        controller.settings.japanese = japanese
        controller.documentOverride = document
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 402, height: 300)
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        return (controller, document)
    }
    @MainActor
    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }
    @MainActor
    private func key(_ id: String, _ controller: KeyboardViewController) throws -> UIButton {
        try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == id || $0.accessibilityLabel == id })
    }
    /// 文字キーは touchDown で確定する設計 (KeyboardCanvas)。touchUpInside を
    /// 送っても発火しないので、文字キーのタップは touchDown で送る。
    /// 候補選択や削除キーは従来どおり touchUpInside。
    @MainActor
    private func tapCharacter(_ id: String, _ controller: KeyboardViewController) throws {
        try key(id, controller).sendActions(for: .touchDown)
    }
    /// 変換候補のように非同期で現れるキーを待つ。変換はデバウンス+actor の
    /// 非同期処理なので、テスト側で主ランループを回して完了を待つ必要がある。
    @MainActor
    private func waitForKey(_ id: String, _ controller: KeyboardViewController, timeout: TimeInterval = 10) throws -> UIButton {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let found = descendants(controller.view).compactMap({ $0 as? UIButton }).first(where: { $0.accessibilityIdentifier == id || $0.accessibilityLabel == id }) {
                return found
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return try key(id, controller)
    }
    @MainActor
    func testControllerLoadsAndSurvivesRepeatedPresentation() throws {
        let (controller, _) = keyboard()
        for _ in 0..<3 {
            controller.beginAppearanceTransition(true, animated: false); controller.endAppearanceTransition()
            controller.view.layoutIfNeeded()
            controller.beginAppearanceTransition(false, animated: false); controller.endAppearanceTransition()
        }
        XCTAssertNotNil(try key("次のキーボード", controller))
        XCTAssertEqual(descendants(controller.view).filter { $0.accessibilityIdentifier == "q" }.count, 1)
        let strings = descendants(controller.view).compactMap { ($0 as? UILabel)?.text }
        XCTAssertFalse(strings.contains { $0.contains("スペースで") || $0.contains("ローマ字入力") || $0.contains("キーボード設定") })
    }
    @MainActor
    func testReferenceGeometryAndScreenshot() throws {
        let (controller, _) = keyboard()
        let one = try key("1", controller), q = try key("q", controller), space = try key("日本語入力", controller)
        let enter = try key("改行", controller)
        XCTAssertEqual(one.bounds.width, q.bounds.width, accuracy: 0.5)
        XCTAssertEqual(one.bounds.height, 38, accuracy: 0.5)
        // 本体行は純正キーボード準拠: 402pt 幅でキー高 43pt / 行ピッチ 54pt。
        // 数字行は純正に無い補助行として従来の 38pt を保つ (上の検証)。
        XCTAssertEqual(q.bounds.height, 43, accuracy: 0.5)
        let a = try key("a", controller)
        XCTAssertEqual(a.frame.minY - q.frame.minY, 54, accuracy: 0.5)
        // 着せ替えパレット (KeyboardAppearance) が SRGB で色を持つため、期待値も SRGB で表す。
        // 値そのものは従来どおり (白 / 0.38 グレー)。
        XCTAssertEqual(one.titleColor(for: .normal), UIColor(red: 1, green: 1, blue: 1, alpha: 1))
        XCTAssertEqual(one.backgroundColor, UIColor(red: 0.38, green: 0.38, blue: 0.38, alpha: 1))
        XCTAssertGreaterThan(space.bounds.width, one.bounds.width * 4)
        // 改行キーの幅は下段の重み [120,110,100,460,100,242] から決まり、
        // 単位キーの約2.31倍が現行レイアウトの設計値。旧基準の2.5倍は
        // 重み調整前の期待値だったため、設計値に合わせて 2.2 倍で担保する。
        XCTAssertGreaterThan(enter.bounds.width, one.bounds.width * 2.2)
        let canvas = try XCTUnwrap(descendants(controller.view).first { $0 is KeyboardCanvas })
        // 候補バー常時表示 (34pt) のため、キャンバスは 34pt 下から始まるのが現行の設計値。
        XCTAssertEqual(canvas.frame.minY, 34, accuracy: 0.5)
        canvas.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat(); format.scale = 3
        let image = UIGraphicsImageRenderer(size: canvas.bounds.size, format: format).image { canvas.layer.render(in: $0.cgContext) }
        let attachment = XCTAttachment(image: image); attachment.name = "NumberKey-reference-layout"; attachment.lifetime = .keepAlways
        add(attachment)
    }
    @MainActor
    func testJapaneseIsMarkedInHostAndCommitsWithoutDuplication() throws {
        let (controller, document) = keyboard()
        document.onWrite = { [weak controller] in controller?.textDidChange(nil) }
        for letter in ["k", "a", "n", "a"] { try tapCharacter(letter, controller) }
        controller.textDidChange(nil)
        XCTAssertEqual(document.text as String, "かな")
        XCTAssertNotNil(document.marked)
        // CI シミュレータでは初回変換の辞書ロード (LOUDS の mmap/ページイン)
        // が数十秒かかることがあるため、候補待ちは長めに取る。本番は
        // キーボード表示時に warmUp 済みで、この遅延はテスト環境固有。
        try waitForKey("candidate.カナ", controller, timeout: 90).sendActions(for: .touchUpInside)
        XCTAssertEqual(document.text as String, "カナ")
        XCTAssertNil(document.marked)
    }
    @MainActor
    func testDeletingCompositionPreservesExistingHostText() throws {
        let (controller, document) = keyboard()
        document.insertText("ABC")
        try tapCharacter("k", controller)
        try tapCharacter("a", controller)
        XCTAssertEqual(document.text as String, "ABCか")
        try key("削除", controller).sendActions(for: .touchUpInside)
        XCTAssertEqual(document.text as String, "ABC")
        XCTAssertNil(document.marked)
    }
    @MainActor
    func testExternalCursorChangeDoesNotOverwriteHostText() throws {
        let (controller, document) = keyboard()
        try tapCharacter("k", controller)
        try tapCharacter("a", controller)
        document.unmarkText()
        document.insertText("X")
        controller.textDidChange(nil)
        try tapCharacter("s", controller)
        try tapCharacter("a", controller)
        XCTAssertEqual(document.text as String, "かXさ")
    }
    @MainActor
    private func canvas(_ controller: KeyboardViewController) throws -> KeyboardCanvas {
        try XCTUnwrap(descendants(controller.view).compactMap { $0 as? KeyboardCanvas }.first)
    }
    /// カーソル移動スワイプの開始キーの文字は、最初のカーソル移動より先に
    /// 取り消される (認識器の track と同じ経路 handleCursorSwipe で再現)。
    /// 組成の場合: 打鍵前の組成 (空) に戻り、最初の 1 文字ぶんの移動も効く。
    @MainActor
    func testCursorSwipeRetractsStartKeyBeforeFirstMoveInComposition() throws {
        let (controller, document) = keyboard()
        document.insertText("ABCD"); document.move(-2)
        controller.textDidChange(nil)
        let a = try key("a", controller)
        a.sendActions(for: .touchDown)
        XCTAssertEqual(document.text as String, "ABあCD")
        let surface = try canvas(controller)
        XCTAssertEqual(surface.handleCursorSwipe(dx: SwipeGestureMetrics.activationThreshold, dy: 0, startKey: a), .active)
        XCTAssertEqual(document.text as String, "ABCD")
        XCTAssertNil(document.marked)
        XCTAssertEqual(document.cursor, 3)
        XCTAssertEqual(surface.handleCursorSwipe(dx: SwipeGestureMetrics.cursorPointsPerCharacter * -1, dy: 0, startKey: a), .active)
        XCTAssertEqual(document.cursor, 1)
        XCTAssertEqual(document.text as String, "ABCD")
    }
    /// ホストへ直接入れた文字 (英字面) は 1 文字だけ消してから動かす。
    @MainActor
    func testCursorSwipeRetractsHostCharacterBeforeFirstMove() throws {
        let (controller, document) = keyboard(japanese: false)
        document.insertText("ABCD"); document.move(-2)
        controller.textDidChange(nil)
        let x = try key("x", controller)
        x.sendActions(for: .touchDown)
        XCTAssertEqual(document.text as String, "ABxCD")
        XCTAssertEqual(try canvas(controller).handleCursorSwipe(dx: SwipeGestureMetrics.cursorPointsPerCharacter * 2, dy: 0, startKey: x), .active)
        XCTAssertEqual(document.text as String, "ABCD")
        XCTAssertEqual(document.cursor, 4)
    }
    /// 連打中のカーソル移動スワイプ抑止ゲート (Batch J):
    /// (1) 直前確定から 300 ms 未満で始まったタッチは大きく横に動かしてもカーソル移動に入らず文字も取り消されない。
    /// (2) 300 ms 以上経過して始まったタッチは従来どおり取り消し＋カーソル移動する。
    /// (3) 初回タッチ (直前確定なし) はカーソル移動に入れる。
    /// (4) ゲートはタッチ単位で、抑止されたタッチが次タッチを無効化し続けない。
    @MainActor
    func testCursorSwipeTypingBurstGatePerTouchAndRetraction() throws {
        let (controller, document) = keyboard(japanese: false)
        document.insertText("ABCD"); document.move(-2)
        controller.textDidChange(nil)
        let surface = try canvas(controller)
        var now: TimeInterval = 10.0
        surface.swipeClock = { now }

        let a = try key("a", controller)
        let s = try key("s", controller)
        let d = try key("d", controller)

        // (3) 初回タッチ (確定履歴なし): スワイプ許可 → 取り消し＋カーソル移動
        XCTAssertTrue(surface.prepareCursorSwipeForTouch())
        a.sendActions(for: .touchDown)
        XCTAssertEqual(document.text as String, "ABaCD")
        XCTAssertEqual(surface.handleCursorSwipe(dx: SwipeGestureMetrics.cursorPointsPerCharacter, dy: 0, startKey: a), .active)
        XCTAssertEqual(document.text as String, "ABCD")
        XCTAssertEqual(document.cursor, 3)

        // (1) 直前確定 (t=10.0) から 150 ms (< 300 ms): スワイプ抑止 → 大きく横に動かしても取り消されない
        now = 10.15
        XCTAssertFalse(surface.prepareCursorSwipeForTouch())
        s.sendActions(for: .touchDown)
        XCTAssertEqual(document.text as String, "ABCsD")
        XCTAssertEqual(document.cursor, 4)
        XCTAssertEqual(surface.handleCursorSwipe(dx: SwipeGestureMetrics.cursorPointsPerCharacter * 8, dy: 0, startKey: s), .failed)
        XCTAssertEqual(document.text as String, "ABCsD")
        XCTAssertEqual(document.cursor, 4)

        // (2)(4) 抑止されたタッチの確定 (t=10.15) から 300 ms 経過: 再びスワイプ許可 → 取り消し＋カーソル移動
        now = 10.15 + SwipeGestureMetrics.cursorSwipeTypingBurstWindow
        XCTAssertTrue(surface.prepareCursorSwipeForTouch())
        d.sendActions(for: .touchDown)
        XCTAssertEqual(document.text as String, "ABCsdD")
        XCTAssertEqual(surface.handleCursorSwipe(dx: SwipeGestureMetrics.cursorPointsPerCharacter * -2, dy: 0, startKey: d), .active)
        XCTAssertEqual(document.text as String, "ABCsD")
        XCTAssertEqual(document.cursor, 2)
    }
    /// 削除キーの長押し連続削除は廃止 (左スワイプの削除スクラブが置き換える)。
    @MainActor
    func testDeleteKeyHasNoLongPressRepeat() throws {
        let (controller, _) = keyboard()
        let delete = try key("削除", controller)
        XCTAssertFalse(delete.gestureRecognizers?.contains { $0 is UILongPressGestureRecognizer } ?? false)
    }
    /// 文字キーの隙間に触れても、静的分割で決まるキーが本番のヒット経路
    /// (UIKit の hitTest → KeyboardKey.point(inside:)) で選ばれ、その文字が入る。
    @MainActor
    func testTouchInKeyGapInputsResolvedKey() throws {
        let (controller, document) = keyboard(japanese: false)
        let surface = try canvas(controller)
        let q = try key("q", controller), w = try key("w", controller), a = try key("a", controller)
        let mid = (q.frame.maxX + w.frame.minX) / 2
        // 横の隙間 (中点の左右)、縦の隙間、左余白。
        let probes: [(CGPoint, UIButton)] = [
            (CGPoint(x: mid - 0.5, y: q.frame.midY), q),
            (CGPoint(x: mid + 0.5, y: q.frame.midY), w),
            (CGPoint(x: a.frame.midX, y: a.frame.minY - 1), a),
            (CGPoint(x: 0.5, y: a.frame.midY), a),
        ]
        for (point, expected) in probes {
            XCTAssertFalse(expected.frame.contains(point), "probe \(point) should be outside the face")
            let hit = try XCTUnwrap(surface.hitTest(point, with: nil) as? UIButton, "\(point)")
            XCTAssertTrue(hit === expected, "\(point) → \(hit.accessibilityIdentifier ?? "?")")
        }
        try XCTUnwrap(surface.hitTest(probes[0].0, with: nil) as? UIButton).sendActions(for: .touchDown)
        try XCTUnwrap(surface.hitTest(probes[3].0, with: nil) as? UIButton).sendActions(for: .touchDown)
        XCTAssertEqual(document.text as String, "qa")
        // 下段 (機能キー行) は対象外: 文字キー領域の下の隙間は従来どおりどのキーでもない。
        let z = try key("z", controller)
        let below = CGPoint(x: z.frame.midX, y: z.frame.maxY + 1)
        XCTAssertFalse((surface.hitTest(below, with: nil) as? UIButton)?.accessibilityIdentifier == "z")
    }
}
