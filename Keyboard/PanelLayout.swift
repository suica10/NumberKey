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
