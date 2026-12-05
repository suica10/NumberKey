import XCTest
@testable import PhraseStore

/// バッチI：定型文・クリップボードのパネルを2行ぶん（行の最小高さ 52 +
/// 行間 6 = 58pt × 2 = 116pt）広げる。取り込み・絵文字のパネルは変えない。
final class PanelLayoutTests: XCTestCase {
    /// バッチI 以前の式（layoutMetrics にあった式そのもの）。
    private func previous(_ floor: CGFloat, _ screen: CGFloat, _ cand: CGFloat, _ keys: CGFloat) -> CGFloat {
        max(floor, screen * 0.62 - cand - keys)
    }

    // 予算側が勝つ場合と下限側が勝つ場合
    private let cases: [(screen: CGFloat, cand: CGFloat, keys: CGFloat)] = [
        (932, 64, 230),   // 予算 = 283.84（下限 200 を超える）
        (844, 64, 230),   // 予算 = 229.28
        (667, 64, 230),   // 予算 = 119.54（下限 200 が効く）
        (568, 34, 300),   // 予算は負（下限が効く）
    ]

    func testRowUnitDerivesFromRowConstants() {
        XCTAssertEqual(PanelLayout.rowMinHeight, 52)
        XCTAssertEqual(PanelLayout.rowSpacing, 6)
        XCTAssertEqual(PanelLayout.rowUnit, 58)
        XCTAssertEqual(PanelLayout.listPanelExtension, 116)
    }

    func testPhrasePanelIsPreviousPlusTwoRows() {
        for c in cases {
            let h = PanelLayout.phrasePanelHeight(screenHeight: c.screen, candidateHeight: c.cand, keysHeight: c.keys)
            XCTAssertEqual(h, previous(200, c.screen, c.cand, c.keys) + 116, accuracy: 0.0001, "\(c)")
        }
    }

    func testClipboardPanelIsPreviousPlusTwoRows() {
        for c in cases {
            let h = PanelLayout.clipboardPanelHeight(screenHeight: c.screen, candidateHeight: c.cand, keysHeight: c.keys)
            XCTAssertEqual(h, previous(200, c.screen, c.cand, c.keys) + 116, accuracy: 0.0001, "\(c)")
        }
    }

    func testFloorRisesByTwoRows() {
        XCTAssertEqual(PanelLayout.phrasePanelHeight(screenHeight: 568, candidateHeight: 34, keysHeight: 300), 316)
        XCTAssertEqual(PanelLayout.clipboardPanelHeight(screenHeight: 568, candidateHeight: 34, keysHeight: 300), 316)
    }

    func testCaptureAndEmojiPanelsUnchanged() {
        for c in cases {
            XCTAssertEqual(PanelLayout.capturePanelHeight(screenHeight: c.screen, candidateHeight: c.cand, keysHeight: c.keys),
                           previous(150, c.screen, c.cand, c.keys), accuracy: 0.0001, "\(c)")
            XCTAssertEqual(PanelLayout.emojiPanelHeight(screenHeight: c.screen, candidateHeight: c.cand, keysHeight: c.keys),
                           previous(200, c.screen, c.cand, c.keys), accuracy: 0.0001, "\(c)")
        }
    }
}
