import Foundation

// MARK: - 変換待ち中のキー操作のキュー (バッチA §17)
//
// 変換は actor 上で非同期に走るため、組成中にスペースを打った時点で
// 変換結果 (候補) がまだ届いていないことがある。旧実装はその間のスペースを
// waitingSpaceCount に数えるだけで、Enter・Backspace・次の打鍵のいずれでも
// 無言で捨てていた (不変条件1違反)。
//
// 規則 (UIKit 非依存・テスト対象。VC はこの型の判断に従って動くだけ):
// - 待ち中のスペースは数えて保持する (spaceCount)。
// - 待ち中の Enter は、スペースが溜まっていれば確定を結果到着まで遅延する
//   (enterPending)。溜まっていなければ従来どおり即座にかなのまま確定する
//   (待つ意味が無い)。
// - Enter を遅延している間に来たキー操作は、順序を保って events に積み、
//   遅延した確定の後に再生する (確定より前に後続の打鍵が出てはならない)。
// - 待ち中の Backspace は、溜まったスペースを1つ消費する。スペースが尽きた
//   時点で Enter が遅延中なら、遅延をやめて即座にかなのまま確定する
//   (選択に使うスペースが無くなった = スペースを打たずに Enter したのと同じ)。
//   スペースが溜まっていなければ従来どおり組成から1文字消す。
// - 次の文字キーではキューを捨てない。新しい変換結果に溜まったスペースを適用する。
// - 結果到着時: 候補があれば selected = (spaceCount - 1) % 候補数。Enter が
//   遅延中ならその選択を確定する。候補が空なら、組成をかなのまま確定し、
//   溜まったスペースを半角スペースとして後ろに挿入する。
// - 安全弁: 待っていた結果を使わずに組成が確定される場合 (確定を伴う他の
//   操作・ホスト側の変化など) は、溜まったスペースを半角スペースとして
//   挿入し、積んだ操作を再生する。打ったスペースが無言で消える経路は残さない。
//   組成そのものが破棄される場面 (フィールド移動等) だけはキューを捨ててよい。

struct PendingConversionInput<Event> {
    /// 変換待ち中に打たれ、まだ選択にも文字にもなっていないスペースの数。
    private(set) var spaceCount = 0
    /// Enter が押され、結果到着後の確定を待っているか。
    private(set) var enterPending = false
    /// Enter の遅延中に来たキー操作 (到着順)。確定の後に再生する。
    private(set) var events: [Event] = []

    var isEmpty: Bool { spaceCount == 0 && !enterPending && events.isEmpty }

    /// 待ち中のスペース。
    mutating func addSpace() { spaceCount += 1 }

    /// Enter の遅延中か (true の間、キー操作は enqueue に回すこと)。
    var isDeferringInput: Bool { enterPending }

    /// Enter の遅延中に来たキー操作を積む。
    mutating func enqueue(_ event: Event) { events.append(event) }

    enum EnterDecision: Equatable {
        /// 結果到着まで確定を遅延する (キューに記録済み)。
        case deferred
        /// 今すぐ従来どおり確定してよい (溜まったスペースが無い)。
        case commitNow
    }

    /// 待ち中の Enter。
    mutating func enter() -> EnterDecision {
        guard spaceCount > 0 else { return .commitNow }
        enterPending = true
        return .deferred
    }

    enum BackspaceDecision: Equatable {
        /// 溜まったスペースを1つ消費しただけ (組成には触れない)。
        case consumedSpace
        /// スペースが尽きたので、遅延中の Enter を「かなのまま確定」として今すぐ実行する。
        case consumedSpaceAndCommitRaw
        /// キューに何も無い: 従来どおり組成から1文字消す。
        case deleteFromComposition
    }

    /// 待ち中の Backspace (Enter 遅延中で events が空のときにも呼ばれる)。
    mutating func backspace() -> BackspaceDecision {
        guard spaceCount > 0 else { return .deleteFromComposition }
        spaceCount -= 1
        if spaceCount == 0 && enterPending {
            enterPending = false
            return .consumedSpaceAndCommitRaw
        }
        return .consumedSpace
    }

    /// 結果到着時の処理内容。
    struct Resolution: Equatable {
        /// 候補列での選択 (nil = 選択なし)。
        var selected: Int?
        /// 選択 (または候補が空ならかな) を確定するか。
        var commit: Bool
        /// 確定の後ろに挿入する半角スペースの数 (候補が空のときだけ)。
        var literalSpaces: Int
    }

    /// 変換結果が届いたときに呼ぶ。キューは空になり、積んだ操作を返す
    /// (呼び出し側は Resolution を適用した後に、返った操作を順に再生する)。
    mutating func resolve(candidateCount: Int) -> (Resolution, [Event]) {
        defer { self = PendingConversionInput() }
        let replay = events
        if candidateCount > 0 {
            let selected = spaceCount > 0 ? (spaceCount - 1) % candidateCount : nil
            return (Resolution(selected: selected, commit: enterPending, literalSpaces: 0), replay)
        }
        // 候補が空: スペースは選択にできないので文字として残す。
        let commit = enterPending || spaceCount > 0
        return (Resolution(selected: nil, commit: commit, literalSpaces: spaceCount), replay)
    }

    /// 安全弁: 結果を使わずに組成が確定される場合。挿入すべき半角スペースの
    /// 数と、再生すべき操作を返してキューを空にする。
    mutating func flushAsLiteral() -> (literalSpaces: Int, events: [Event]) {
        defer { self = PendingConversionInput() }
        return (spaceCount, events)
    }

    /// 組成そのものが破棄される場面でのみ使う。
    mutating func discard() { self = PendingConversionInput() }
}

// MARK: - 変換待ち中の候補帯の表示 (バッチA §14)

/// 候補キー・予測キーの有効/無効の見た目。タップの可否 (確定してよいか) は
/// 従来どおり conversionReady で判定し、この型は見た目だけを決める。
/// 毎打鍵の数ms の待ちで候補帯が点滅しないよう、待ちが dimDelay を超えて
/// 続いたときだけ減光する (パック初回ロードやウォームアップ中の長い待ち用)。
enum CandidateStripAvailability {
    /// この時間より短い待ちでは見た目を変えない (ちらつき防止)。
    static let dimDelay: TimeInterval = 0.12
    /// 減光時の不透明度。
    static let dimmedAlpha: Double = 0.35

    struct Appearance: Equatable {
        /// タップを受け付ける見た目か (false ならハイライトせず、VoiceOver では「淡色表示」)。
        var enabled: Bool
        var alpha: Double
    }

    /// - Parameters:
    ///   - conversionReady: 表示中の候補が最新の組成に対応しているか。
    ///   - waitElapsed: 変換待ちが始まってからの経過秒 (待ちでなければ無視)。
    static func appearance(conversionReady: Bool, waitElapsed: TimeInterval) -> Appearance {
        if conversionReady || waitElapsed < dimDelay { return Appearance(enabled: true, alpha: 1) }
        return Appearance(enabled: false, alpha: dimmedAlpha)
    }

    /// 待ち中のタップで確定してよいか (従来のガードと同じ: 待ち中は確定しない)。
    static func acceptsTap(conversionReady: Bool) -> Bool { conversionReady }
}
