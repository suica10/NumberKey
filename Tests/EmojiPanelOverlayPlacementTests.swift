import XCTest
@testable import PhraseStore

/// バッチI amendment 2：絵文字パネルも定型文・クリップボードと同じ重ね表示に
/// する。下端 = 下段（スペースキーの段）の上端。全体の高さは通常の上端より上へ
/// はみ出す分だけ増える。ただし絵文字パネルの高さの式は据え置き（+116 なし）。
final class EmojiPanelOverlayPlacementTests: XCTestCase {
    // 代表値（定型文・クリップボードのテストと同じ）：候補バー 64（二段）、
    // キー面 260、下段の上端 205（キー面座標）。
    private let cand: CGFloat = 64, keys: CGFloat = 260, rowTop: CGFloat = 205

    /// 絵文字サイズのパネルでも、下端が下段（スペースキーの段）の上端にそろい、
    /// 見える枠の高さは帯の上下余白（12）を引いたものになる。
    func testEmojiPanelBottomAnchoredToSpaceKeyRow() {
        for h: CGFloat in [200, 212, 269, 348, 400] {
            let p = PanelLayout.overlayPlacement(panelHeight: h, candidateHeight: cand,
                                                 keysHeight: keys, bottomRowTop: rowTop)
            XCTAssertEqual(p.panelBottom, p.extraTop + cand + rowTop, accuracy: 0.0001, "h=\(h)")
            XCTAssertEqual(p.panelHeight, h - PanelLayout.panelVerticalInset, accuracy: 0.0001, "h=\(h)")
        }
    }

    /// 絵文字パネルの高さは従来式（下限 200）のまま。定型文・クリップボードの
    /// +116（2 行ぶん）拡張は絵文字には及ばない。同じ入力で両者の差はちょうど
    /// listPanelExtension（116）になる。
    func testEmojiHeightIsNotExtended() {
        let screen: CGFloat = 568, c: CGFloat = 34, k: CGFloat = 300
        let emoji = PanelLayout.emojiPanelHeight(screenHeight: screen, candidateHeight: c, keysHeight: k)
        let phrase = PanelLayout.phrasePanelHeight(screenHeight: screen, candidateHeight: c, keysHeight: k)
        let budget = PanelLayout.budgetHeight(screenHeight: screen, candidateHeight: c, keysHeight: k)
        // 絵文字は従来式そのもの（下限 200、+116 なし）。
        XCTAssertEqual(emoji, max(200, budget), accuracy: 0.0001)
        XCTAssertEqual(emoji, 200, accuracy: 0.0001)
        // 定型文との差はちょうど 2 行ぶん（116pt）。
        XCTAssertEqual(phrase - emoji, PanelLayout.listPanelExtension, accuracy: 0.0001)
        XCTAssertEqual(PanelLayout.listPanelExtension, 116, accuracy: 0.0001)
    }

    /// 実寸の絵文字高さをはみ出すケースに通し、伸びはちょうどはみ出し分で、
    /// キー面と候補バーの下端からの位置は変わらない（＝キー・候補バーは動かない）。
    func testEmojiOverlayGrowthEqualsExcessAndKeysDoNotMove() {
        // 大きめの画面で実寸の絵文字高さ（据え置き式）を得る。
        let emojiH = PanelLayout.emojiPanelHeight(screenHeight: 1100, candidateHeight: cand, keysHeight: keys)
        let visible = emojiH - PanelLayout.panelVerticalInset
        let excess = max(0, visible - (cand + rowTop))
        XCTAssertGreaterThan(excess, 0, "この画面では絵文字パネルがはみ出す前提")
        let p = PanelLayout.overlayPlacement(panelHeight: emojiH, candidateHeight: cand,
                                             keysHeight: keys, bottomRowTop: rowTop)
        XCTAssertEqual(p.extraTop, excess, accuracy: 0.0001)
        XCTAssertEqual(p.totalHeight, cand + keys + excess, accuracy: 0.0001)
        // 下端から見た候補バー上端の距離はパネルの有無で不変。
        XCTAssertEqual(p.totalHeight - p.extraTop, cand + keys, accuracy: 0.0001)
        // はみ出しケースではパネルはキーボード上端から始まる。
        XCTAssertEqual(p.panelY, 0, accuracy: 0.0001)
    }

    /// 収まるケース（はみ出さない）では全体の高さは増えない。
    func testEmojiNoGrowthWhenItFits() {
        // 見える枠 188 ≤ 候補バー＋下段の上端 269 → 収まる。
        let p = PanelLayout.overlayPlacement(panelHeight: 200, candidateHeight: cand,
                                             keysHeight: keys, bottomRowTop: rowTop)
        XCTAssertEqual(p.extraTop, 0)
        XCTAssertEqual(p.totalHeight, cand + keys)
        XCTAssertEqual(p.panelBottom, cand + rowTop, accuracy: 0.0001)
    }
}
