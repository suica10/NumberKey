import Foundation

// MARK: - LM v3 の文脈 (committedContext) の追跡 (バッチE §4, §16(c))
//
// 文脈は「同じフィールドで、カーソル直前にある確定済みテキスト」の末尾
// (最大 maxLength 字) である。メモリ上だけに持ち、永続化・外部送信はしない。
//
// 不変条件: text は空であるか、ホスト文書のカーソル直前のテキストの末尾と
// 一致する。これを保つための規則 (UIKit 非依存・テスト対象。VC はこの型の
// 判断に従って動くだけ):
// - ホスト文書へのキーボード自身の書き込み (変換確定・改行・定型文・ペースト・
//   絵文字・英字・スペース・自動修正等) は、すべて append / deleteBackward で
//   ここへ反映する。反映できない変化があった時点で reset する。
// - 組成が空の Backspace は、末尾の1書記素を消す。末尾が複数のコード
//   ポイントからなる書記素 (肌色付き絵文字等) は、ホスト側の削除単位と
//   一致する保証が無いので、ずれを避けるため文脈ごと捨てる。
// - ホスト側の変化の通知 (textDidChange / selectionDidChange) では、
//   ホストのカーソル直前のテキストと照合し、文脈がその末尾と一致しなければ
//   捨てる (フィールド移動・アプリ切替・外部編集・カーソル移動)。
// - キーボードが閉じられるとき (viewWillDisappear) は捨てる。
// - キャプチャ (登録パネル) 中の確定・入力はパネルのバッファへ向かうので、
//   文脈には反映しない (capturing: true の呼び出しは何もしない)。選択履歴・
//   エンジン学習にも渡さない (commitEffect 参照)。

struct CommittedContext: Equatable {
    static let maxLength = 120

    private(set) var text = ""

    var isEmpty: Bool { text.isEmpty }

    /// ホスト文書へ書き込んだテキストを文脈に反映する (末尾 maxLength 字まで)。
    /// キャプチャ中はパネルのバッファへの書き込みなので反映しない。
    mutating func append(_ inserted: String, capturing: Bool = false) {
        guard !capturing, !inserted.isEmpty else { return }
        text = String((text + inserted).suffix(Self.maxLength))
    }

    /// ホスト文書でカーソル直前の1文字を削除したことを反映する。
    /// キャプチャ中はパネルのバッファの削除なので反映しない。
    mutating func deleteBackward(capturing: Bool = false) {
        guard !capturing, let last = text.last else { return }
        if last.unicodeScalars.count > 1 { reset() } else { text.removeLast() }
    }

    /// 文脈を捨てる。以後の変換は文脈なしで行われる。
    mutating func reset() { text = "" }

    /// ホスト側の変化の通知を受けたとき、カーソル直前のテキスト (`before`,
    /// documentContextBeforeInput) と照合する。文脈が実文書と一致しなければ
    /// 捨てる。文脈全体が `before` の末尾に含まれる場合だけ残す。
    /// ホストが直前テキストを短く切り詰めて返す場合も、別フィールドの短い
    /// 本文と区別できない (別フィールドの文脈が混ざりうる) ので捨てる。
    /// 読めない (nil) 場合も一致を確認できないので捨てる。
    mutating func validate(hostBefore before: String?) {
        guard !text.isEmpty else { return }
        guard let before, before.hasSuffix(text) else { reset(); return }
    }

    /// 確定 (commit) が選択履歴・エンジン学習・文脈へ反映されるかの判断。
    struct CommitEffect: Equatable {
        /// 選択履歴への記録とエンジン学習を行うか。
        var learn: Bool
        /// 確定したテキストを文脈へ追記するか。
        var appendToContext: Bool
    }

    /// キャプチャ中の確定は記録・学習・文脈のいずれにも反映しない (§16(c))。
    static func commitEffect(learn: Bool, capturing: Bool) -> CommitEffect {
        capturing ? CommitEffect(learn: false, appendToContext: false)
                  : CommitEffect(learn: learn, appendToContext: true)
    }
}
