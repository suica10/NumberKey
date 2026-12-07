import Foundation
import CoreGraphics

/// 上段パネル（取り込み・定型文・クリップボード・絵文字）の高さ計算。
/// KeyboardViewController.layoutMetrics から呼び、UIKit に依存しないので
/// 単体テストからも呼べる（バッチI）。
enum PanelLayout {
    /// 定型文・クリップボードの行（PhraseRowView）の最小高さ。
    static let rowMinHeight: CGFloat = 52
    /// 定型文・クリップボードの縦スタックの行間。
    static let rowSpacing: CGFloat = 6
    /// 1行ぶんの高さ = 行の最小高さ + 行間（58pt）。
    static var rowUnit: CGFloat { rowMinHeight + rowSpacing }
    /// 定型文・クリップボードのパネルを広げる行数（バッチI）。
    static let listExtraRows: CGFloat = 2
    /// 定型文・クリップボードのパネルに足す高さ = 2行ぶん（116pt）。
    static var listPanelExtension: CGFloat { rowUnit * listExtraRows }

    /// パネル・候補バー・キー列を合わせた予算（画面高の約6割）から、
    /// 候補バーとキー列を引いた残り。
    static func budgetHeight(screenHeight: CGFloat, candidateHeight: CGFloat, keysHeight: CGFloat) -> CGFloat {
        screenHeight * 0.62 - candidateHeight - keysHeight
    }

    static func capturePanelHeight(screenHeight: CGFloat, candidateHeight: CGFloat, keysHeight: CGFloat) -> CGFloat {
        max(150, budgetHeight(screenHeight: screenHeight, candidateHeight: candidateHeight, keysHeight: keysHeight))
    }

    static func phrasePanelHeight(screenHeight: CGFloat, candidateHeight: CGFloat, keysHeight: CGFloat) -> CGFloat {
        listPanelHeight(screenHeight: screenHeight, candidateHeight: candidateHeight, keysHeight: keysHeight)
    }

    static func clipboardPanelHeight(screenHeight: CGFloat, candidateHeight: CGFloat, keysHeight: CGFloat) -> CGFloat {
        listPanelHeight(screenHeight: screenHeight, candidateHeight: candidateHeight, keysHeight: keysHeight)
    }

    static func emojiPanelHeight(screenHeight: CGFloat, candidateHeight: CGFloat, keysHeight: CGFloat) -> CGFloat {
        max(200, budgetHeight(screenHeight: screenHeight, candidateHeight: candidateHeight, keysHeight: keysHeight))
    }

    /// 定型文・クリップボード共通：従来の式（下限 200）に下限ごと2行ぶんを足す。
    private static func listPanelHeight(screenHeight: CGFloat, candidateHeight: CGFloat, keysHeight: CGFloat) -> CGFloat {
        max(200, budgetHeight(screenHeight: screenHeight, candidateHeight: candidateHeight, keysHeight: keysHeight))
            + listPanelExtension
    }
}

/// 定型文・クリップボード・絵文字のパネルの重ね表示（バッチI 改訂／
/// amendment 2 で絵文字も同じ配置に）。パネルはキー面の上に重ねて描き、
/// 下端を下段（スペースキーの段）の上端にそろえて、そこから上へパネル高さで
/// 伸ばす。キーと候補バーは動かない。キーボード全体の高さは、パネルが通常の
/// 上端より上へはみ出す分だけ増える（収まれば増えない）。パネル高さの式は
/// パネルごと（絵文字は据え置き＝+116 なし）で、本配置は高さに依らず共通。
struct PanelOverlayPlacement: Equatable {
    /// 通常の上端より上に足す高さ（はみ出し分。収まれば 0）。
    var extraTop: CGFloat
    /// パネル（見える枠）のルートビュー座標での y と高さ。
    var panelY: CGFloat
    var panelHeight: CGFloat
    /// キーボード全体の要求高さ。
    var totalHeight: CGFloat
    var panelBottom: CGFloat { panelY + panelHeight }
}

extension PanelLayout {
    /// 帯表示のときに枠の上下へ取っていた余白（上 6 + 下 6）。見える枠の
    /// 高さはバッチI のパネル高さからこれを引いたもので、帯表示と同じ。
    static let panelVerticalInset: CGFloat = 12

    /// - Parameters:
    ///   - panelHeight: パネル高さ（phrasePanelHeight / clipboardPanelHeight / emojiPanelHeight）。
    ///   - candidateHeight: 候補バー（二段の合計）の高さ。
    ///   - keysHeight: キー面の高さ。
    ///   - bottomRowTop: キー面の座標での下段（スペースキーの段）の上端。
    static func overlayPlacement(panelHeight: CGFloat, candidateHeight: CGFloat,
                                 keysHeight: CGFloat, bottomRowTop: CGFloat) -> PanelOverlayPlacement {
        let visible = max(0, panelHeight - panelVerticalInset)
        // 通常の上端（候補バーの上端）から下段の上端までの距離。
        let anchor = candidateHeight + bottomRowTop
        let extraTop = max(0, visible - anchor)
        return PanelOverlayPlacement(extraTop: extraTop,
                                     panelY: extraTop + anchor - visible,
                                     panelHeight: visible,
                                     totalHeight: extraTop + candidateHeight + keysHeight)
    }
}
