import Foundation

// MARK: - ライブ変換 (バッチK)
//
// Mac 風のライブ変換の純粋判断ロジックとちらつき防止状態機械
// (UIKit 非依存・単体テスト対象、PendingConversionInput と同じ作法)。
//
// 変換エンジンは追加せず、表示と確定のポリシーだけを切り替える:
// - 末尾の未確定ローマ字 (tail: 末尾の ASCII 英字連続) と確定済みかな (prefix) を分離。
// - tail が空なら通常パイプラインの先頭候補 (candidates.first) を表示。
// - tail が非空なら prefix の変換先頭 (prefixTop) + tail を表示。
// - 打鍵中にかな読みへ一瞬戻らない (ちらつき防止):
//   - tail を伸ばすだけの打鍵は前回の convertedPart + newTail へ同期更新。
//   - 音節が完成する打鍵 (prefix が伸び tail が縮む/消える) は前回表示を保持し、
//     新結果の到着で候補→候補へ1段階で差し替える。

enum LiveConversion {
    /// convertTarget を「確定済みかな (prefix)」と「末尾の未確定ローマ字 (tail)」に分離した結果。
    struct Split: Equatable {
        var prefix: String
        var tail: String
    }

    /// ライブ表示の合成結果。
    struct DisplayResult: Equatable {
        /// tail を除いた変換済み部分 (次の同期 tail 追記の土台になる)。
        var convertedPart: String
        /// marked text に出す表示文字列全体 (convertedPart + tail)。
        var displayText: String
    }

    /// ライブ表示中の Enter 確定の解決結果。
    struct CommitResolution: Equatable {
        var text: String
        /// 通常パイプラインの先頭候補をそのまま確定するか (true のとき呼び出し側は
        /// shouldLearn を通して学習・選択履歴へ渡す)。tail あり・変換待ち中の確定は false。
        var learnEligible: Bool
    }

    /// ライブ変換中に自動確定して直後に挿入する全角句読点・記号。
    static let autoCommitPunctuation: Set<String> = ["、", "。", "！", "？"]

    /// ライブ変換で変換結果を表示する最小かな長 (1 文字目は未変換のまま表示, バッチK2)。
    static let minimumConversionPrefixLength = 2

    /// prefix (末尾 tail より前の確定済みかな) がライブ変換開始前の長さ (2 文字未満) か。
    static func isBelowConversionThreshold(_ split: Split) -> Bool {
        split.prefix.count < minimumConversionPrefixLength
    }

    /// ライブ表示を有効にしてよいか (全条件が揃ったときだけ true)。
    static func isActive(
        settingEnabled: Bool,
        premiumEnabled: Bool,
        isJapanese: Bool,
        compositionEmpty: Bool,
        hasSelection: Bool,
        cursorAtEnd: Bool,
        isCapturing: Bool,
        englishWordMode: Bool
    ) -> Bool {
        settingEnabled
            && premiumEnabled
            && isJapanese
            && !compositionEmpty
            && !hasSelection
            && cursorAtEnd
            && !isCapturing
            && !englishWordMode
    }

    /// 末尾の ASCII 英字連続 (未確定ローマ字: 例 "ky", "sh", "n") を tail として切り出す。
    static func splitTail(_ convertTarget: String) -> Split {
        var splitIndex = convertTarget.endIndex
        while splitIndex > convertTarget.startIndex {
            let prev = convertTarget.index(before: splitIndex)
            let ch = convertTarget[prev]
            if ch.isASCII && ch.isLetter {
                splitIndex = prev
            } else {
                break
            }
        }
        return Split(
            prefix: String(convertTarget[..<splitIndex]),
            tail: String(convertTarget[splitIndex...])
        )
    }

    /// 変換結果からライブ表示文字列を組み立てる。
    /// - prefix が 2 文字未満: 候補に関わらず prefix + tail を未変換のまま表示 (バッチK2)。
    /// - tail 空: pipelineTop が無ければ nil (呼び出し側は前回表示を維持、無ければかな)。
    /// - tail 非空: prefixTop が空/nil なら prefix かな + tail。
    static func composeDisplay(
        split: Split,
        pipelineTop: String?,
        prefixTop: String?
    ) -> DisplayResult? {
        if isBelowConversionThreshold(split) {
            return DisplayResult(convertedPart: split.prefix, displayText: split.prefix + split.tail)
        }
        if split.tail.isEmpty {
            guard let top = pipelineTop, !top.isEmpty else { return nil }
            return DisplayResult(convertedPart: top, displayText: top)
        }
        let converted = (prefixTop?.isEmpty == false) ? prefixTop! : split.prefix
        return DisplayResult(convertedPart: converted, displayText: converted + split.tail)
    }

    /// ライブ表示中の Enter 確定文字列と学習可否を決める。
    static func resolveCommit(
        convertTarget: String,
        conversionReady: Bool,
        pipelineTop: String?,
        liveState: LiveDisplayState
    ) -> CommitResolution {
        let split = splitTail(convertTarget)

        // 1 文字目未変換 (prefix < 2 かな): 表示中のかな文字列 (末尾 n→ん) を
        // 学習・選択履歴なしでそのまま確定する (バッチK2)。
        if isBelowConversionThreshold(split) {
            return CommitResolution(
                text: split.prefix + resolveTrailingN(split.tail),
                learnEligible: false
            )
        }

        if conversionReady {
            if split.tail.isEmpty, let top = pipelineTop, !top.isEmpty {
                return CommitResolution(text: top, learnEligible: true)
            }
            if !split.tail.isEmpty {
                let resolvedTail = resolveTrailingN(split.tail)
                let base = liveState.currentDisplay != nil ? liveState.convertedPart : split.prefix
                return CommitResolution(text: base + resolvedTail, learnEligible: false)
            }
        }

        // 変換待ち中 (最新 revision の結果未到着) または候補空:
        // 今見えているライブ表示文字列をそのまま確定する (かなへ戻さず、学習もしない)。
        if let displayed = liveState.currentDisplay, !displayed.isEmpty {
            return CommitResolution(text: resolveTrailingN(displayed), learnEligible: false)
        }

        return CommitResolution(text: resolveTrailingN(convertTarget), learnEligible: false)
    }

    /// 句読点自動確定は行わず、ライブ変換 OFF と同一の組成挿入経路を使う。
    /// (ライブ変換 ON だけ commitCurrent() + hostInsert() を同期連続実行すると、
    /// OFF と挙動が乖離するうえ iOS UITextDocumentProxy 上で句読点が組成先頭に回る。)
    static func shouldAutoCommitPunctuation(_ text: String, liveActive: Bool) -> Bool {
        false
    }

    /// 末尾の単独 'n' を「ん」へ解決する (commitRaw と同一規則)。
    static func resolveTrailingN(_ text: String) -> String {
        if text.hasSuffix("n") {
            return String(text.dropLast()) + "ん"
        }
        return text
    }
}

/// ライブ表示のちらつき防止状態機械 (1 組成の寿命で保持し、resetComposition で初期化)。
struct LiveDisplayState: Equatable {
    /// 現在 marked text に出しているライブ表示文字列 (この組成で未確定なら nil)。
    private(set) var currentDisplay: String?
    /// currentDisplay のうち tail を除いた変換済み部分。
    private(set) var convertedPart: String = ""
    /// convertedPart に対応する prefix かな。
    private(set) var lastPrefix: String = ""
    /// currentDisplay に対応する tail。
    private(set) var lastTail: String = ""

    mutating func reset() {
        self = LiveDisplayState()
    }

    /// 打鍵直後 (非同期変換の結果が届く前) に呼ぶ。
    /// marked text に今出すべき文字列を返す (かな読みへの一時フラッシュを起こさない)。
    @discardableResult
    mutating func onCompositionChanged(convertTarget: String) -> String {
        let split = LiveConversion.splitTail(convertTarget)

        // 1. prefix が 2 文字未満 (未確定ローマ字のみ、または 1 かな + 任意 tail):
        //    1 文字目は未変換のまま即座に prefix + tail を表示する (バッチK2)。
        if LiveConversion.isBelowConversionThreshold(split) {
            convertedPart = split.prefix
            lastPrefix = split.prefix
            lastTail = split.tail
            let display = split.prefix + split.tail
            currentDisplay = display
            return display
        }

        // 2. 同期 tail 追記: prefix 不変かつ新 tail が旧 tail を延長している場合
        //    (例 "きょう"->"きょうk"、"きょうk"->"きょうky") は待たずに即更新。
        if currentDisplay != nil,
           split.prefix == lastPrefix,
           !split.tail.isEmpty,
           split.tail.hasPrefix(lastTail) {
            lastTail = split.tail
            let updated = convertedPart + split.tail
            currentDisplay = updated
            return updated
        }

        // 3. 音節完成 (prefix が伸び tail が縮む/消える) や Backspace 変化:
        //    新結果が届くまで前回表示をそのまま維持し、かな読みへ戻さない。
        if let prev = currentDisplay {
            return prev
        }

        // 4. この組成でまだ一度もライブ表示が無い初回打鍵 (フリック 1 文字目等):
        //    かな読みを表示し、結果到着で差し替える。
        return convertTarget
    }

    /// 非同期変換結果 (および必要ならプレフィックス変換結果) が届いたときに呼ぶ。
    @discardableResult
    mutating func onConversionResult(
        convertTarget: String,
        pipelineTop: String?,
        prefixTop: String?
    ) -> String {
        let split = LiveConversion.splitTail(convertTarget)
        if let composed = LiveConversion.composeDisplay(
            split: split,
            pipelineTop: pipelineTop,
            prefixTop: prefixTop
        ) {
            convertedPart = composed.convertedPart
            lastPrefix = split.prefix
            lastTail = split.tail
            currentDisplay = composed.displayText
            return composed.displayText
        }
        if let prev = currentDisplay {
            return prev
        }
        return convertTarget
    }
}
