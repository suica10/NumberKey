import Foundation

// MARK: - 共有拡張からのクリップボード履歴への取り込み (バッチC §7)
//
// 共有拡張 (ShareViewController) の保存判断。UIKit・StoreKit に依存せず、
// SwiftPM の単体テストで検証する。
//
// 規則:
// - クリップボード履歴は有料機能。試用終了後 (premiumEnabled == false) は
//   何も保存せず、ストアにも触れない (保存しなかったテキストはどこにも
//   残らない。後から購入しても履歴に現れない)。キーボード側の
//   captureClipboard() と同じ PurchaseGate.premiumFeaturesEnabled() で判定する
//   (読み取り失敗は試用扱い = 保存する、のフェイルオープン)。
// - ゲートを通った後に、ClipboardHistoryStore.record と同じ条件 (空白のみ・
//   長すぎるものは除外) で保存できるものだけを数える。
// - 表示文言は結果ごとに決まり、「保存しました」と表示して保存しない、
//   という矛盾は起きない。

enum SharedTextImport {
    enum Outcome: Equatable {
        /// 保存した (件数)。
        case saved(count: Int)
        /// 試用期間が終了しているため保存しなかった。
        case premiumExpired
        /// 保存できるテキストが無かった (空白のみ・長すぎる)。
        case nothingToSave
    }

    /// ClipboardHistoryStore.record が受け付けるテキストか。
    static func isRecordable(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.count <= ClipboardHistoryStore.maxLength
    }

    /// - Parameters:
    ///   - texts: 共有シートから受け取ったテキスト (受け取り順)。
    ///   - premiumEnabled: 有料機能が使えるか (PurchaseGate.premiumFeaturesEnabled())。
    ///   - makeStore: 保存先。ゲートを通ったときだけ生成する (試用終了後は触れない)。
    static func importTexts(_ texts: [String], premiumEnabled: Bool,
                            makeStore: () -> ClipboardHistoryStore) -> Outcome {
        guard premiumEnabled else { return .premiumExpired }
        let valid = texts.filter(isRecordable)
        guard !valid.isEmpty else { return .nothingToSave }
        let store = makeStore()
        for text in valid { store.record(text) }
        return .saved(count: valid.count)
    }

    /// 結果に対応する表示文言。
    static func message(for outcome: Outcome) -> String {
        switch outcome {
        case .saved: return "クリップボード履歴に保存しました"
        case .premiumExpired:
            return "体験期間が終了したため、保存できませんでした。クリップボード履歴は、One Keyboard アプリで購入すると使えます。"
        case .nothingToSave: return "保存できるテキストがありませんでした"
        }
    }

    /// 保存に成功した場合だけ、短い表示の後に自動で閉じる (従来どおり)。
    /// 保存しなかった場合は案内を読めるよう、「完了」で閉じるまで残す。
    static func closesAutomatically(_ outcome: Outcome) -> Bool {
        if case .saved = outcome { return true }
        return false
    }
}
