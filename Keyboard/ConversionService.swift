import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

/// 変換リクエストの世代番号の発行元 (プロセス共有, バッチF §10)。
/// ConversionService がプロセスで1つになったため、世代は VC ごとの
/// revision ではなくこの単調増加の番号を使う (作り直した VC の revision は
/// 0 から始まり、前の VC の世代より小さいと全リクエストが「古い」と
/// みなされて捨てられてしまう)。
final class ConversionGeneration: @unchecked Sendable {
    static let shared = ConversionGeneration()
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return value
    }
}

/// 確定時に学習へ渡す対象 (バッチF §21 案A)。変換結果と一緒に値で受け取り、
/// 確定時にそのまま learn へ渡す。ConversionService 側の共有の可変マップに
/// 依存しないので、確定直後に次の打鍵の変換が先に走っても学習は失われない。
/// 中身は変換器が isLearningTarget を立てた候補だけ (ユーザー辞書・パック・
/// 英字候補は変換器の候補ではないので含まれない)。
struct LearningTargets: @unchecked Sendable {
    fileprivate var candidates: [String: Candidate] = [:]
    static let empty = LearningTargets()
    var isEmpty: Bool { candidates.isEmpty }
    func contains(_ text: String) -> Bool { candidates[text] != nil }
}

/// The converter and its caches are confined to one actor; no text is sent off-device.
/// キーボード拡張は shared をプロセスで1つだけ使う (バッチF §10 案A)。
/// これにより ContextRerankScorer.shared の呼び出し元も1つの actor に
/// 限られ、ウォームアップ (変換器の辞書読み込み) もプロセスで1回になる。
/// テストは従来どおり個別のインスタンスを作ってよい。
actor ConversionService {
    static let shared = ConversionService()
    /// 変換時間の計測フック (名前, 経過ミリ秒)。PerfProbe は拡張モジュール側に
    /// あるため、このファイル単体でビルドされる SwiftPM 検証ターゲットからは
    /// 直接参照できない。アプリ側が起動時に sink を差し込む (未設定なら無計測)。
    static var perfSink: ((String, Double) -> Void)?
    /// 検証ターゲット用のスコアラ差し込み口 (perfSink と同じ事情):
    /// SwiftPM テストでは重みが Bundle.main に無いため RerankScorer.shared
    /// が nil になる。本番では常に nil で、shared が使われる。
    static var scorerOverride: RerankScorer?
    /// v3 スコアラの検証用差し込み口 (scorerOverride と同じ事情)。本番では
    /// 常に nil で、ContextRerankScorer.shared が使われる。v3 が使えるとき
    /// v2 (RerankScorer.shared) には触れないことの検証に使う (バッチF §16(b))。
    static var contextScorerOverride: ContextRerankScorer?
    /// テスト用の任意スコア関数差し込み口 (本番では常に nil)。
    /// リランク経路 (v3 / v2) に任意のスコアを注入してキャップ等の挙動を検証する。
    static var v3ScoreFunctionOverride: ((_ candidates: [String], _ context: String) -> [Float])?
    static var v2ScoreFunctionOverride: ((_ candidates: [String]) -> [Float])?
    /// テスト用の初回候補差し込み口と救済クエリ実行回数カウンタ (本番では常に nil / 0, バッチK4)。
    static var primaryCandidatesOverride: ((_ reading: String) -> [String]?)?
    static var rescueQueryCount = 0
    private var converter: KanaKanjiConverter?
    private var learningCandidates: [String: Candidate] = [:]
    /// 最後に受け付けた変換リクエストの世代。actor は直列実行なので、古い
    /// リクエストが実行順を待っている間に新しい入力が来ると、古い変換を
    /// フルに計算してから捨てる「先行車両の渋滞」が起きる。実行開始時点で
    /// 自分より新しい世代が既に届いていたら、変換自体を丸ごと省く。
    private var newestGeneration = 0
    private let customMemoryDirectoryURL: URL?
    private lazy var memoryDirectoryURL: URL = {
        let directory: URL
        if let customMemoryDirectoryURL {
            directory = customMemoryDirectoryURL
        } else {
            let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            directory = supportDirectory
                .appendingPathComponent("NumberKey", isDirectory: true)
                .appendingPathComponent("KeyboardMemory", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    init(memoryDirectoryURL: URL? = nil) {
        self.customMemoryDirectoryURL = memoryDirectoryURL
    }

    func warmUp() {
        if converter == nil { converter = .withDefaultDictionary() }
    }

    /// 学習データディレクトリ (NumberKey/KeyboardMemory) の中身を削除し、
    /// 変換器インスタンスを破棄して再生成する (バッチK3: 学習リセット)。
    func resetLearningData() {
        learningCandidates.removeAll()
        converter = nil
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: memoryDirectoryURL, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
        warmUp()
    }

    /// 世代遅れでスキップした場合は nil を返す（本当に候補が無い場合の [] と区別する）。
    /// context は同じフィールドで確定済みのテキスト (LM v3 の文脈条件付け用)。
    func candidates(for composition: ComposingText, generation: Int, context: String = "") -> [String]? {
        conversion(for: composition, generation: generation, context: context)?.candidates
    }

    /// 変換結果と、その候補のうち学習対象のもの (確定時に learn(_:from:) へ渡す)。
    /// 世代遅れでスキップした場合は nil。
    func conversion(for composition: ComposingText, generation: Int, context: String = "")
        -> (candidates: [String], learning: LearningTargets)? {
        if generation < newestGeneration {
            return nil
        }
        newestGeneration = generation
        guard !composition.isEmpty else {
            learningCandidates.removeAll()
            return ([], .empty)
        }
        warmUp()
        guard let converter else {
            return ([], .empty)
        }
        learningCandidates.removeAll()
        let ranked = rankedCandidates(for: composition, converter: converter, context: context, recordLearning: true)
        return (ranked, LearningTargets(candidates: learningCandidates))
    }

    /// ライブ変換のプレフィックス変換 (バッチK)。
    /// 変換器＋リランク (同じ文脈条件付け) だけで先頭候補 1 件を返す。
    /// learningCandidates は変更せず、newestGeneration も進めない (古い世代なら nil)。
    func prefixTopCandidate(for prefixKana: String, generation: Int, context: String = "") -> String? {
        if generation < newestGeneration {
            return nil
        }
        guard !prefixKana.isEmpty else { return nil }
        warmUp()
        guard let converter else { return nil }
        var prefixComposition = ComposingText()
        prefixComposition.insertAtCursorPosition(prefixKana, inputStyle: .direct)
        let ranked = rankedCandidates(for: prefixComposition, converter: converter, context: context, recordLearning: false)
        return ranked.first
    }

    /// 長い読みでランク 0 の無変換候補も含めてキャップする非 ASCII 文字数の閾値 (バッチK3)。
    static let longReadingCapThreshold = 8

    /// 読みの非 ASCII 文字数 (末尾ローマ字等の ASCII は数えない, バッチK3)。
    static func readingKanaLength(_ reading: String) -> Int {
        reading.reduce(0) { $0 + ($1.isASCII ? 0 : 1) }
    }

    /// 読みそのまま、または読み全体のカタカナ変換 (末尾の ASCII 英字はそのまま) か。
    static func isNoConversionCandidate(_ candidate: String, reading: String, katakanaReading: String) -> Bool {
        candidate == reading || candidate == katakanaReading
    }

    /// 無変換候補 (読みそのまま / 全カタカナ変換) のリランク順位キャップ (バッチK2 / K3)。
    /// - 読みの非 ASCII 文字数 >= 8 かつ変換済み候補が 1 件以上ある場合:
    ///   変換器ランク 0 を含む全ての無変換候補を、最良の変換済み候補の調整後スコア未満へキャップする。
    ///   変換済み候補が 1 件も無ければ順序を変えない。
    /// - 読みの非 ASCII 文字数 < 8 (バッチK2):
    ///   変換器ランク > 0 の無変換候補のみをランク 0 の調整後スコア未満へキャップし、
    ///   ランク 0 のカタカナ語 (例: こーひー→コーヒー、いんたーねっと→インターネット) はそのまま残す。
    static func cappedOrder(candidates: [String], adjustedScores: [Float], reading: String) -> [Int] {
        guard candidates.count > 1, !reading.isEmpty else {
            return Array(candidates.indices)
        }
        let katakanaReading = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
        let isNoConv = candidates.map {
            isNoConversionCandidate($0, reading: reading, katakanaReading: katakanaReading)
        }
        var capped = adjustedScores

        if readingKanaLength(reading) >= longReadingCapThreshold {
            var bestConvertedScore: Float?
            for i in candidates.indices where !isNoConv[i] && adjustedScores[i].isFinite {
                if let current = bestConvertedScore {
                    if adjustedScores[i] > current { bestConvertedScore = adjustedScores[i] }
                } else {
                    bestConvertedScore = adjustedScores[i]
                }
            }
            if let ceiling = bestConvertedScore {
                let capLimit = ceiling.nextDown
                for i in candidates.indices where isNoConv[i] && capped[i] >= ceiling {
                    capped[i] = capLimit
                }
            }
        } else {
            let rank0Score = adjustedScores[0]
            if rank0Score.isFinite {
                let capLimit = rank0Score.nextDown
                for i in 1..<candidates.count where isNoConv[i] && capped[i] >= rank0Score {
                    capped[i] = capLimit
                }
            }
        }

        return candidates.indices.sorted { a, b in
            if capped[a] != capped[b] { return capped[a] > capped[b] }
            if adjustedScores[a] != adjustedScores[b] { return adjustedScores[a] > adjustedScores[b] }
            return a < b
        }
    }

    /// 候補列に無変換以外の変換済み候補が 1 件も無いか (バッチK4)。
    static func isStarvedOfConvertedCandidates(_ candidates: [String], reading: String) -> Bool {
        guard !reading.isEmpty else { return false }
        let katakanaReading = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
        return !candidates.contains { !isNoConversionCandidate($0, reading: reading, katakanaReading: katakanaReading) }
    }

    /// 飢餓救済 (バッチK4): 長い読み (非 ASCII >= 8) で変換済み候補が 0 件のときに、
    /// 救済クエリの変換済み候補だけを重複なしで元の候補列へ統合する。
    static func mergeRescuedConvertedCandidates(
        original: [String],
        rescued: [String],
        reading: String,
        limit: Int = 12
    ) -> [String] {
        guard readingKanaLength(reading) >= longReadingCapThreshold,
              isStarvedOfConvertedCandidates(original, reading: reading) else {
            return original
        }
        let katakanaReading = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
        let convertedRescued = rescued.filter {
            !isNoConversionCandidate($0, reading: reading, katakanaReading: katakanaReading)
        }
        guard !convertedRescued.isEmpty else {
            return original
        }
        var seen = Set<String>()
        var merged: [String] = []
        for item in original where seen.insert(item).inserted {
            merged.append(item)
        }
        for item in convertedRescued where seen.insert(item).inserted {
            merged.append(item)
        }
        return Array(merged.prefix(limit))
    }

    private func rankedCandidates(for composition: ComposingText, converter: KanaKanjiConverter, context: String, recordLearning: Bool) -> [String] {
        let convStart = ProcessInfo.processInfo.systemUptime
        let reading = composition.convertTarget
        let visibleCandidates: [String]
        if let overridden = Self.primaryCandidatesOverride?(reading) {
            visibleCandidates = overridden
        } else {
            visibleCandidates = fullInputCandidates(for: composition, converter: converter, recordLearning: recordLearning)
        }
        var top = visibleCandidates.prefix(12).map { $0 }
        // 飢餓救済 (バッチK4): 長い読み (>= 8) で変換済み候補が 0 件なら、学習無効 + N_best=10 で
        // 再問い合わせし、得られた変換済み候補だけをリランク・キャップ前に統合する (学習対象には記録しない)。
        var didRescue = false
        if Self.readingKanaLength(reading) >= Self.longReadingCapThreshold,
           Self.isStarvedOfConvertedCandidates(top, reading: reading) {
            Self.rescueQueryCount += 1
            let rescued = fullInputCandidates(
                for: composition,
                converter: converter,
                recordLearning: false,
                nBest: 10,
                useLearning: false
            )
            let merged = Self.mergeRescuedConvertedCandidates(
                original: top,
                rescued: rescued,
                reading: reading,
                limit: 12
            )
            if merged != top {
                top = merged
                didRescue = true
            }
        }
        // LM v3: 文脈条件付きスコア (候補スパンの平均 logprob) に、変換器自身の
        // 順位プライア (-0.5/位) と常用漢字調整を重ねて最終順位にする。
        // 係数はオフライン評価で検証済み (dev で決定: test top1 0.902、
        // 素の順序 0.824 / v2 経路 0.650)。検証用差し込み口 (scorerOverride /
        // v2ScoreFunctionOverride) が設定されている場合は v2 経路を優先し、
        // テストの意味を変えない。
        if Self.scorerOverride == nil && Self.v2ScoreFunctionOverride == nil,
           let scores: [Float] = Self.v3ScoreFunctionOverride?(top, context)
               ?? (Self.contextScorerOverride ?? ContextRerankScorer.shared)?.score(top, context: context) {
            let joyo = JoyoKanji.shared
            let adjusted = top.indices.map { i in
                scores[i] + (joyo?.adjustment(for: top[i]) ?? 0) - 0.5 * Float(i)
            }
            let order = Self.cappedOrder(candidates: top, adjustedScores: adjusted, reading: reading)
            let reranked = order.map { top[$0] }
            Self.perfSink?("conv", (ProcessInfo.processInfo.systemUptime - convStart) * 1000)
            return reranked
        }
        // AI リランク: 学習済み LM で候補を並べ替える (評価で top-1 76.0%→86.5%)。
        // モデルが読み込めなければ従来の順序のまま。計測 (conv) は変換+並べ替え
        // の合計 — 利用者体感に効くのはサービス全体の時間だから。
        guard let scores: [Float] = Self.v2ScoreFunctionOverride?(top)
            ?? (Self.scorerOverride ?? RerankScorer.shared)?.score(top) else {
            let fallback: [String]
            if didRescue {
                let order = Self.cappedOrder(
                    candidates: top,
                    adjustedScores: top.indices.map { -Float($0) },
                    reading: reading
                )
                fallback = order.map { top[$0] }
            } else {
                fallback = top
            }
            Self.perfSink?("conv", (ProcessInfo.processInfo.systemUptime - convStart) * 1000)
            return fallback
        }
        // 常用漢字ボーナス: LM スコアに字種の調整を加えて最終順位にする
        // (JoyoKanji 参照)。ペナルティ免除は渡さない。以前は
        // learningCandidates のキーを免除していたが、その集合は
        // 「ユーザーが実際に選んで学習した候補」ではなく、変換器が
        // isLearningTarget を立てた候補の集合であり、辞書候補のほぼ
        // 全てが該当する (実測: 「くるま」上位12件すべて true)。
        // そのため常用外候補へのペナルティが実機で丸ごと無効化されて
        // いた (ビルド60〜63)。learningCandidates は learn() での
        // 学習確定のためにだけ使う。
        let joyo = JoyoKanji.shared
        let adjusted = top.indices.map { i in
            scores[i] + (joyo?.adjustment(for: top[i], penaltyExempt: false) ?? 0)
        }
        let order = Self.cappedOrder(candidates: top, adjustedScores: adjusted, reading: reading)
        let reranked = order.map { top[$0] }
        Self.perfSink?("conv", (ProcessInfo.processInfo.systemUptime - convStart) * 1000)
        return reranked
    }

    /// 変換器に問い合わせ、入力全体に対応する候補だけを返す (部分確定で
    /// 後続を捨てる候補は出さない)。
    private func fullInputCandidates(
        for composition: ComposingText,
        converter: KanaKanjiConverter,
        recordLearning: Bool,
        nBest: Int = 4,
        useLearning: Bool = true
    ) -> [String] {
        let results = converter.requestCandidates(composition, options: .init(
            N_best: nBest,
            requireJapanesePrediction: .disabled,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: false,
            learningType: useLearning ? .inputAndOutput : .nothing,
            memoryDirectoryURL: memoryDirectoryURL,
            sharedContainerURL: memoryDirectoryURL,
            textReplacer: .empty,
            specialCandidateProviders: [],
            metadata: .init(versionString: "NumberKey 0.3.2")
        ))
        var seen = Set<String>()
        return results.mainResults.compactMap { candidate -> String? in
            guard candidate.inputable, !candidate.text.isEmpty else { return nil }
            // Only offer full-input candidates: committing a prefix must not discard the suffix.
            var remainder = composition
            remainder.prefixComplete(composingCount: candidate.composingCount)
            guard remainder.isEmpty, seen.insert(candidate.text).inserted else { return nil }
            if recordLearning, candidate.isLearningTarget { learningCandidates[candidate.text] = candidate }
            return candidate.text
        }
    }

    /// 直近の変換結果から学習する (従来の経路。直後に次の変換が走ると
    /// 対象が消えるため、キーボードは learn(_:from:) を使う)。
    func learn(_ text: String) {
        learn(text, from: LearningTargets(candidates: learningCandidates))
    }

    /// 確定時に受け取っていた学習対象から学習する (バッチF §21 案A)。
    /// 共有の learningCandidates は見ないので、その間に candidates() が
    /// 走っても影響を受けない。対象は isLearningTarget の候補だけ。
    func learn(_ text: String, from targets: LearningTargets) {
        guard let converter, let candidate = targets.candidates[text], candidate.isLearningTarget else { return }
        converter.updateLearningData(candidate)
        converter.commitUpdateLearningData()
    }
}
