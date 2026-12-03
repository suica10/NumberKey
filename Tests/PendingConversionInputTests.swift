import XCTest
@testable import PhraseStore

/// バッチA §17 / §14: 変換待ち中のキー操作のキューと、候補帯の見た目。
/// VC (UIKit) は SwiftPM でビルドしないため、VC が従う判断をこの型で検証する。
/// 下の「シミュレータ」は VC の space / Enter / Backspace / 文字キー / 変換結果
/// 到着の配線 (KeyboardViewController の pendingInput まわり) を写したもの。
final class PendingConversionInputTests: XCTestCase {

    // MARK: - キュー単体

    func testSpaceThenEnterDefersAndSelectsOnArrival() {
        var queue = PendingConversionInput<String>()
        queue.addSpace()
        XCTAssertEqual(queue.enter(), .deferred)
        let (resolution, replay) = queue.resolve(candidateCount: 5)
        XCTAssertEqual(resolution, .init(selected: 0, commit: true, literalSpaces: 0))
        XCTAssertEqual(replay, [])
        XCTAssertTrue(queue.isEmpty)
    }

    func testEnterWithoutQueuedSpaceCommitsNow() {
        var queue = PendingConversionInput<String>()
        XCTAssertEqual(queue.enter(), .commitNow)
        XCTAssertTrue(queue.isEmpty)
    }

    func testRepeatedSpacesAdvanceSelectionModuloCount() {
        var queue = PendingConversionInput<String>()
        for _ in 0..<7 { queue.addSpace() }
        let (resolution, _) = queue.resolve(candidateCount: 3)
        XCTAssertEqual(resolution.selected, (7 - 1) % 3)
        XCTAssertFalse(resolution.commit)
    }

    func testBackspaceConsumesQueuedSpaceFirst() {
        var queue = PendingConversionInput<String>()
        queue.addSpace(); queue.addSpace()
        XCTAssertEqual(queue.backspace(), .consumedSpace)
        XCTAssertEqual(queue.spaceCount, 1)
        XCTAssertEqual(queue.backspace(), .consumedSpace)
        XCTAssertEqual(queue.backspace(), .deleteFromComposition)
    }

    func testBackspaceEmptyingQueueSwitchesDeferredEnterToRawCommit() {
        var queue = PendingConversionInput<String>()
        queue.addSpace()
        XCTAssertEqual(queue.enter(), .deferred)
        XCTAssertEqual(queue.backspace(), .consumedSpaceAndCommitRaw)
        XCTAssertTrue(queue.isEmpty)
    }

    func testEmptyCandidatesKeepSpacesAsLiteral() {
        var queue = PendingConversionInput<String>()
        queue.addSpace(); queue.addSpace()
        _ = queue.enter()
        let (resolution, _) = queue.resolve(candidateCount: 0)
        XCTAssertEqual(resolution, .init(selected: nil, commit: true, literalSpaces: 2))
    }

    func testEventsDuringDeferredEnterReplayInOrder() {
        var queue = PendingConversionInput<String>()
        queue.addSpace()
        _ = queue.enter()
        XCTAssertTrue(queue.isDeferringInput)
        queue.enqueue("k"); queue.enqueue("a")
        let (_, replay) = queue.resolve(candidateCount: 2)
        XCTAssertEqual(replay, ["k", "a"])
    }

    func testFlushAsLiteralReturnsSpacesAndEvents() {
        var queue = PendingConversionInput<String>()
        queue.addSpace(); queue.addSpace(); queue.addSpace()
        _ = queue.enter()
        queue.enqueue("x")
        let flushed = queue.flushAsLiteral()
        XCTAssertEqual(flushed.literalSpaces, 3)
        XCTAssertEqual(flushed.events, ["x"])
        XCTAssertTrue(queue.isEmpty)
    }

    // MARK: - VC 配線のシミュレーション

    /// VC の該当経路を写した最小モデル。文書 (確定済み) と組成・候補を持ち、
    /// 変換は deliver() を呼ぶまで届かない (意図的な遅延)。
    private final class Simulator {
        var document = ""
        var composition = ""
        var candidates: [String] = []
        var selected: Int?
        var conversionReady = false
        var queue = PendingConversionInput<() -> Void>()
        /// 変換器の代わり: 組成 → 候補。
        let convert: (String) -> [String]
        /// 変換待ちのリクエスト (組成のスナップショット)。最後のものだけが有効。
        var pendingRequest: String?

        init(convert: @escaping (String) -> [String]) { self.convert = convert }

        private var isAwaiting: Bool { !composition.isEmpty && !conversionReady }

        private func deferIfAwaitingEnter(_ event: @escaping () -> Void) -> Bool {
            guard queue.isDeferringInput else { return false }
            queue.enqueue(event)
            return true
        }

        func type(_ kana: String) {
            if deferIfAwaitingEnter({ [unowned self] in self.type(kana) }) { return }
            composition += kana
            scheduleConversion()
        }

        func space() {
            if deferIfAwaitingEnter({ [unowned self] in self.space() }) { return }
            guard !composition.isEmpty else { document += "　"; return }
            guard conversionReady else { queue.addSpace(); return }
            guard !candidates.isEmpty else { return }
            selected = selected.map { ($0 + 1) % candidates.count } ?? 0
        }

        func enter() {
            if deferIfAwaitingEnter({ [unowned self] in self.enter() }) { return }
            if composition.isEmpty { document += "\n" }
            else if isAwaiting, queue.enter() == .deferred { }
            else { commitCurrent() }
        }

        func backspace() {
            if queue.isDeferringInput, !queue.events.isEmpty {
                queue.enqueue { [unowned self] in self.backspace() }
                return
            }
            if composition.isEmpty { if !document.isEmpty { document.removeLast() } }
            else if queue.spaceCount > 0 {
                if queue.backspace() == .consumedSpaceAndCommitRaw { commitRaw() }
            }
            else if selected != nil { selected = nil }
            else { composition.removeLast(); scheduleConversion() }
        }

        private func scheduleConversion() {
            conversionReady = false; selected = nil
            pendingRequest = composition.isEmpty ? nil : composition
        }

        /// 変換結果の到着 (VC の conversionTask の継続 + applyPendingInput)。
        func deliver() {
            guard let request = pendingRequest, request == composition else { return }
            pendingRequest = nil
            candidates = convert(request)
            conversionReady = true
            let (resolution, replay) = queue.resolve(candidateCount: candidates.count)
            selected = resolution.selected
            if resolution.commit {
                if let index = resolution.selected { commit(candidates[index]) }
                else { commitRaw(trailingLiteralSpaces: resolution.literalSpaces) }
            }
            replay.forEach { $0() }
        }

        /// 変換が届かないまま組成が確定される場面 (安全弁, 例: キーボードを閉じる)。
        func commitCurrent() {
            if let selected, candidates.indices.contains(selected) { commit(candidates[selected]) }
            else { commitRaw() }
        }

        private func commitRaw(trailingLiteralSpaces: Int = 0) {
            guard !composition.isEmpty else { return }
            let (spaces, replay) = queue.flushAsLiteral()
            commit(composition)
            document += String(repeating: " ", count: spaces + trailingLiteralSpaces)
            replay.forEach { $0() }
        }

        private func commit(_ text: String) {
            document += text
            composition = ""; candidates = []; selected = nil
            conversionReady = false; queue.discard(); pendingRequest = nil
        }
    }

    private func makeSimulator() -> Simulator {
        Simulator { kana in
            switch kana {
            case "かん": return ["漢", "缶", "かん"]
            case "かんじ": return ["漢字", "感じ", "かんじ"]
            case "か": return ["蚊", "か"]
            default: return [kana]
            }
        }
    }

    func testSimulatedSpaceThenEnterCommitsSelectedCandidate() {
        let sim = makeSimulator()
        sim.type("かん")
        sim.space()      // 変換待ち中
        sim.enter()      // 確定は遅延
        XCTAssertEqual(sim.document, "")
        sim.deliver()
        XCTAssertEqual(sim.document, "漢")
        XCTAssertTrue(sim.composition.isEmpty)
    }

    func testSimulatedDoubleSpaceThenEnterCommitsSecondCandidate() {
        let sim = makeSimulator()
        sim.type("かん")
        sim.space(); sim.space()
        sim.enter()
        sim.deliver()
        XCTAssertEqual(sim.document, "缶")
    }

    func testSimulatedSpaceThenBackspaceKeepsComposition() {
        let sim = makeSimulator()
        sim.type("かん")
        sim.space()
        sim.backspace()
        XCTAssertEqual(sim.composition, "かん", "組成の文字が消えている")
        XCTAssertEqual(sim.queue.spaceCount, 0)
        sim.deliver()
        XCTAssertNil(sim.selected, "消費したスペースが選択に使われている")
        // 通常時の規則は従来どおり: スペースで選択、Backspace で選択解除。
        sim.space()
        XCTAssertEqual(sim.selected, 0)
        sim.backspace()
        XCTAssertNil(sim.selected)
        XCTAssertEqual(sim.composition, "かん")
    }

    func testSimulatedSpaceThenNextKeyKeepsQueueForNewResult() {
        let sim = makeSimulator()
        sim.type("かん")
        sim.space()
        sim.type("じ")       // キューは捨てない
        XCTAssertEqual(sim.queue.spaceCount, 1)
        sim.deliver()        // 「かんじ」の結果に適用
        XCTAssertEqual(sim.selected, 0)
        XCTAssertEqual(sim.candidates[sim.selected!], "漢字")
    }

    func testSimulatedKeysAfterDeferredEnterAreReplayedAfterCommit() {
        let sim = makeSimulator()
        sim.type("かん")
        sim.space()
        sim.enter()
        sim.type("か")       // Enter の遅延中: 確定より前に出てはならない
        XCTAssertEqual(sim.document, "")
        XCTAssertEqual(sim.composition, "かん")
        sim.deliver()        // 「漢」を確定 → 「か」を再生
        XCTAssertEqual(sim.document, "漢")
        XCTAssertEqual(sim.composition, "か")
        sim.deliver()
        XCTAssertEqual(sim.candidates, ["蚊", "か"])
    }

    func testSimulatedEnterThenBackspaceFallsBackToRawCommit() {
        let sim = makeSimulator()
        sim.type("かん")
        sim.space()
        sim.enter()
        sim.backspace()      // スペースが尽きた → かなのまま確定
        XCTAssertEqual(sim.document, "かん")
        XCTAssertTrue(sim.composition.isEmpty)
        sim.deliver()        // 遅れて届いた結果は捨てられる
        XCTAssertEqual(sim.document, "かん")
    }

    func testSimulatedUndeliveredResultFlushesSpacesAsLiteral() {
        // 変換結果が届かないまま組成が確定される (キャンセル等) と、溜まった
        // スペースは半角スペースとして残る。
        let sim = makeSimulator()
        sim.type("かん")
        sim.space(); sim.space()
        sim.commitCurrent()
        XCTAssertEqual(sim.document, "かん  ")
    }

    func testSimulatedNormalFlowUnchanged() {
        let sim = makeSimulator()
        sim.type("かん")
        sim.deliver()
        sim.space(); sim.space()
        XCTAssertEqual(sim.selected, 1)
        sim.enter()
        XCTAssertEqual(sim.document, "缶")
        sim.enter()
        XCTAssertEqual(sim.document, "缶\n")
    }

    // MARK: - §14 候補帯の見た目

    func testCandidateStripDimsOnlyAfterDelayWhileWaiting() {
        let ready = CandidateStripAvailability.appearance(conversionReady: true, waitElapsed: 5)
        XCTAssertEqual(ready, .init(enabled: true, alpha: 1))
        // 短い待ち (毎打鍵の数ms) では見た目を変えない (ちらつき防止)。
        let brief = CandidateStripAvailability.appearance(conversionReady: false, waitElapsed: 0.004)
        XCTAssertEqual(brief, .init(enabled: true, alpha: 1))
        // 長い待ちでは無効表示 (減光・ハイライトなし)。
        let long = CandidateStripAvailability.appearance(
            conversionReady: false, waitElapsed: CandidateStripAvailability.dimDelay)
        XCTAssertFalse(long.enabled)
        XCTAssertLessThan(long.alpha, 1)
        // 結果到着で直ちに有効へ戻る。
        XCTAssertEqual(CandidateStripAvailability.appearance(conversionReady: true, waitElapsed: 10),
                       .init(enabled: true, alpha: 1))
    }

    func testTapIsIgnoredWhileWaitingEvenIfNotYetDimmed() {
        // 見た目は短い待ちでは変えないが、確定のガードは従来どおり待ち中は常に効く。
        XCTAssertFalse(CandidateStripAvailability.acceptsTap(conversionReady: false))
        XCTAssertTrue(CandidateStripAvailability.acceptsTap(conversionReady: true))
    }
}
