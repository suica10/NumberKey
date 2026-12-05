import XCTest
@testable import PhraseStore

/// バッチI 改訂：定型文・クリップボードのパネルはキー面への重ね表示。
/// 下端 = 下段（スペースキーの段）の上端。全体の高さは、パネルが通常の
/// 上端より上へはみ出す分だけ増える。
final class PanelOverlayPlacementTests: XCTestCase {
    // 代表値：候補バー 64（二段）、キー面 260、下段の上端 205（キー面座標）。
    private let cand: CGFloat = 64, keys: CGFloat = 260, rowTop: CGFloat = 205

    func testPanelBottomIsTopOfSpaceKeyRow() {
        for h: CGFloat in [150, 269, 316, 399.84] {
            let p = PanelLayout.overlayPlacement(panelHeight: h, candidateHeight: cand, keysHeight: keys, bottomRowTop: rowTop)
            // ルートビュー座標での下段の上端 = はみ出し分 + 候補バー + 下段の上端。
            XCTAssertEqual(p.panelBottom, p.extraTop + cand + rowTop, accuracy: 0.0001, "h=\(h)")
            // 見える枠の高さはバッチI の高さから帯の上下余白（12）を引いたもの。
            XCTAssertEqual(p.panelHeight, h - PanelLayout.panelVerticalInset, accuracy: 0.0001)
        }
    }

    func testNoGrowthWhenPanelFits() {
        // 見える枠 257 ≤ 候補バー＋下段の上端 269 → 収まる。
        let p = PanelLayout.overlayPlacement(panelHeight: 269, candidateHeight: cand, keysHeight: keys, bottomRowTop: rowTop)
        XCTAssertEqual(p.extraTop, 0)
        XCTAssertEqual(p.totalHeight, cand + keys)
        XCTAssertEqual(p.panelY, 12)
    }

    func testExactFitDoesNotGrow() {
        let p = PanelLayout.overlayPlacement(panelHeight: cand + rowTop + 12, candidateHeight: cand, keysHeight: keys, bottomRowTop: rowTop)
        XCTAssertEqual(p.extraTop, 0)
        XCTAssertEqual(p.panelY, 0)
        XCTAssertEqual(p.totalHeight, cand + keys)
    }

    func testGrowthEqualsExcessWhenPanelDoesNotFit() {
        // 床ケースのバッチI 高さ 316 → 見える枠 304、はみ出し 304 − 269 = 35。
        let h = PanelLayout.phrasePanelHeight(screenHeight: 568, candidateHeight: 34, keysHeight: 300)
        XCTAssertEqual(h, 316)
        let p = PanelLayout.overlayPlacement(panelHeight: h, candidateHeight: cand, keysHeight: keys, bottomRowTop: rowTop)
        XCTAssertEqual(p.extraTop, 35, accuracy: 0.0001)
        XCTAssertEqual(p.totalHeight, cand + keys + 35, accuracy: 0.0001)
        // パネルはキーボードの上端から始まる（はみ出し分は全部パネル）。
        XCTAssertEqual(p.panelY, 0, accuracy: 0.0001)
    }

    func testKeysAndCandidateBarDoNotMoveRelativeToBottom() {
        // キーボード下端から見た候補バー上端の距離は、パネルの有無で変わらない。
        let normalStripFromBottom = cand + keys
        for h: CGFloat in [200, 316, 500] {
            let p = PanelLayout.overlayPlacement(panelHeight: h, candidateHeight: cand, keysHeight: keys, bottomRowTop: rowTop)
            let stripTop = p.extraTop
            XCTAssertEqual(p.totalHeight - stripTop, normalStripFromBottom, accuracy: 0.0001, "h=\(h)")
        }
    }
}
