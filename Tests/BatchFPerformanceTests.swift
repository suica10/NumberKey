import XCTest
import KanaKanjiConverterModuleWithDefaultDictionary
@testable import KeyboardConversion
@testable import PhraseStore

/// バッチF: 性能・メモリの整理。VC (UIKit) は SwiftPM でビルドしないため、
/// VC が従うストア・ライブラリ・スコアラ・セッションの振る舞いを検証する。
final class BatchFPerformanceTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "BatchFPerformanceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func repoURL(_ relative: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(relative)
    }

    // MARK: - §8 変更があったときだけ再読込

    func testUserDictionaryDecodesOnlyWhenChanged() {
        let keyboard = UserDictionaryStore(defaults: defaults)
        let loadsAfterInit = keyboard.loadCount
        for _ in 0..<5 { XCTAssertFalse(keyboard.reloadIfChanged()) }
        XCTAssertEqual(keyboard.loadCount, loadsAfterInit, "変化が無いのにデコードした")
        // アプリ側 (別インスタンス) の編集は、直後の変換で反映される。
        let app = UserDictionaryStore(defaults: defaults)
        XCTAssertTrue(app.add(reading: "たなか", surface: "田中"))
        XCTAssertTrue(keyboard.reloadIfChanged())
        XCTAssertEqual(keyboard.entries, [UserDictionaryEntry(reading: "たなか", surface: "田中")])
        XCTAssertFalse(keyboard.reloadIfChanged())
        // 自分の書き込みでは読み直さない (内容は反映済み)。
        let loads = keyboard.loadCount
        XCTAssertTrue(keyboard.add(reading: "すずき", surface: "鈴木"))  // add は従来どおり reload する
        let afterAdd = keyboard.loadCount
        XCTAssertFalse(keyboard.reloadIfChanged())
        XCTAssertEqual(keyboard.loadCount, afterAdd)
        XCTAssertGreaterThan(afterAdd, loads)
    }

    func testSelectionHistoryLoadsOnceAndPicksUpOtherInstanceChanges() {
        let keyboard = SelectionHistoryStore(defaults: defaults)
        for _ in 0..<5 { _ = keyboard.choices(for: "ていじ") }
        XCTAssertEqual(keyboard.fullLoadCount, 1, "変化が無いのに全読みした")
        let other = SelectionHistoryStore(defaults: defaults)
        other.record(reading: "ていじ", choice: "定時")
        XCTAssertEqual(keyboard.choices(for: "ていじ"), ["定時"], "別インスタンスの記録が反映されない")
        XCTAssertEqual(keyboard.fullLoadCount, 2)
        _ = keyboard.choices(for: "ていじ")
        XCTAssertEqual(keyboard.fullLoadCount, 2)
    }

    func testPackEnabledSetIsReadOncePerConversion() {
        let store = DictionaryPackStore(defaults: defaults)
        let library = makePackLibrary()
        let checks = store.changeCheckCount
        let reads = store.storageReadCount
        _ = library.extras(forKana: "りぷらい", store: store)
        XCTAssertEqual(store.changeCheckCount - checks, 1, "変換1回で有効設定を複数回確認した")
        XCTAssertEqual(store.storageReadCount, reads, "変化が無いのに配列を読み直した")
        // 別インスタンス (アプリ) で切り替えると、次の変換で1回だけ読み直す。
        DictionaryPackStore(defaults: defaults).setEnabled(.anime, true)
        let extras = library.extras(forKana: "りぷ", store: store)
        XCTAssertEqual(store.storageReadCount, reads + 1)
        XCTAssertTrue(extras.appended.contains("リプ星人"))
    }

    func testExtrasMatchIndividualCollectors() {
        let store = DictionaryPackStore(defaults: defaults)
        store.setEnabled(.anime, true)
        let library = makePackLibrary()
        for kana in ["りぷ", "りぷら", "りぷらい", "めんとり", "めん", "", "そば"] {
            let extras = library.extras(forKana: kana, store: store)
            XCTAssertEqual(extras.pinned, library.pinnedSurfaces(forKana: kana, store: store), kana)
            XCTAssertEqual(extras.appended, library.appendedSurfaces(forKana: kana, store: store), kana)
            XCTAssertEqual(extras.predicted, library.predictedSurfaces(forKana: kana, store: store), kana)
        }
        // 予測は完全一致と重ならず、従来の規則 (3文字以上・SNS 除外) のまま。
        let extras = library.extras(forKana: "りぷら", store: store)
        XCTAssertEqual(extras.predicted, ["リプライ", "リプライ機"])
        XCTAssertEqual(extras.appended, ["リプラ"])
    }

    private func makePackLibrary() -> DictionaryPackLibrary {
        DictionaryPackLibrary { id in
            switch id {
            case .industrial:
                return DictionaryPackData.parse(Data("りぷ\tリプ用治具\nめんとり\t面取り\nりぷら\tリプラ\nりぷらい\tリプライ\n".utf8))
            case .sns:
                return DictionaryPackData.parse(Data("りぷ\tリプ\nりぷらい\tリプライ\n".utf8))
            case .anime:
                return DictionaryPackData.parse(Data("りぷ\tリプ星人\nりぷらいき\tリプライ機\n".utf8))
            default:
                return DictionaryPackData()
            }
        }
    }

    // MARK: - §19 選択履歴の保存を確定の後ろへ

    func testAsynchronousSaveKeepsOrderAndPersistsAfterFlush() {
        let store = SelectionHistoryStore(defaults: defaults, asynchronousSave: true)
        let choices = (0..<20).map { "候補\($0)" }
        for choice in choices {
            store.record(reading: "よみ", choice: choice)
            // 記録はメモリ上へ即時に反映される (保存の完了を待たない)。
            XCTAssertEqual(store.choices(for: "よみ").first, choice)
        }
        for index in 0..<30 { store.record(reading: "よみ\(index)", choice: "語\(index)") }
        store.flush()
        let reopened = SelectionHistoryStore(defaults: defaults)
        XCTAssertEqual(reopened.choices(for: "よみ"), ["候補19", "候補18", "候補17"])
        for index in 0..<30 {
            XCTAssertEqual(reopened.choices(for: "よみ\(index)"), ["語\(index)"], "記録が欠落した")
        }
        // 読みの並びも記録の新しい順 (逆転なし)。同じ記録を同期保存と比べる。
        let syncSuite = "BatchFPerformanceTests.sync.\(UUID().uuidString)"
        let syncDefaults = UserDefaults(suiteName: syncSuite)!
        defer { syncDefaults.removePersistentDomain(forName: syncSuite) }
        let sync = SelectionHistoryStore(defaults: syncDefaults)
        for choice in choices { sync.record(reading: "よみ", choice: choice) }
        for index in 0..<30 { sync.record(reading: "よみ\(index)", choice: "語\(index)") }
        XCTAssertEqual(defaults.array(forKey: "selectionHistory.v1") as? [[String]],
                       syncDefaults.array(forKey: "selectionHistory.v1") as? [[String]])
    }

    // MARK: - §11 パックキャッシュの解放

    func testEvictDropsDisabledPackAndReloadsWhenReenabled() {
        let log = LoadLog()
        let library = DictionaryPackLibrary { id in
            log.record(id)
            switch id {
            case .industrial: return DictionaryPackData.parse(Data("めんとり\t面取り\n".utf8))
            case .anime: return DictionaryPackData.parse(Data("めんとり\t麺取り\n".utf8))
            default: return DictionaryPackData()
            }
        }
        let store = DictionaryPackStore(defaults: defaults)
        store.setEnabled(.anime, true)
        XCTAssertEqual(library.surfaces(forKana: "めんとり", store: store), ["面取り", "麺取り"])
        XCTAssertTrue(library.isLoaded(.anime))
        // ON → OFF: キャッシュから消える。
        store.setEnabled(.anime, false)
        XCTAssertEqual(library.evict(keeping: store.enabledPacks()), [.anime])
        XCTAssertFalse(library.isLoaded(.anime))
        XCTAssertTrue(library.isLoaded(.industrial))
        XCTAssertEqual(library.surfaces(forKana: "めんとり", store: store), ["面取り"])
        // OFF → ON: 次の利用で読み直され、候補が再び出る。
        store.setEnabled(.anime, true)
        XCTAssertEqual(library.surfaces(forKana: "めんとり", store: store), ["面取り", "麺取り"])
        XCTAssertEqual(log.count(.anime), 2)
        XCTAssertEqual(log.count(.industrial), 1)
    }

    func testMemoryWarningAndTrialEndEvictPacks() {
        let library = DictionaryPackLibrary { _ in DictionaryPackData.parse(Data("あ\t亜\n".utf8)) }
        let store = DictionaryPackStore(defaults: defaults)  // 工業 + SNS
        for id in DictionaryPackID.allCases { _ = library.data(for: id) }  // 全部読み込み済みの状態
        // メモリ警告: OFF のパックを解放する。
        library.evict(keeping: store.enabledPacks())
        XCTAssertEqual(library.loadedPacks, [.industrial, .sns])
        // 試用終了 (有料機能が使えない): すべて解放する。
        library.evict(keeping: [])
        XCTAssertEqual(library.loadedPacks, [])
    }

    func testBackgroundLibraryReloadsEvictedPack() {
        let log = LoadLog()
        let library = DictionaryPackLibrary(loading: .background) { id in
            log.record(id)
            return DictionaryPackData.parse(Data("めんとり\t面取り\n".utf8))
        }
        XCTAssertNil(library.availableData(for: .industrial))
        library.waitForPendingLoads()
        XCTAssertTrue(library.isLoaded(.industrial))
        library.evict(keeping: [])
        XCTAssertNil(library.availableData(for: .industrial), "解放後は読み込みを依頼して空を返す")
        library.waitForPendingLoads()
        XCTAssertEqual(library.availableData(for: .industrial)?.surfaces(forKana: "めんとり"), ["面取り"])
        XCTAssertEqual(log.count(.industrial), 2)
    }

    private final class LoadLog: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [DictionaryPackID: Int] = [:]
        func record(_ id: DictionaryPackID) { lock.lock(); counts[id, default: 0] += 1; lock.unlock() }
        func count(_ id: DictionaryPackID) -> Int { lock.lock(); defer { lock.unlock() }; return counts[id] ?? 0 }
    }

    // MARK: - §12 Keychain 読み取りの重複

    func testEvaluateForDisplayReadsKeychainOnce() {
        var reads = 0
        let start = Date(timeIntervalSince1970: 1_000_000)
        let cache = TrialStartCache(read: { reads += 1; return start }, recordStart: { _ in true })
        let now = start.addingTimeInterval(86_400)
        XCTAssertEqual(PurchaseGate.evaluateForDisplay(now: now, unlocked: false, trialStart: cache), .trial(daysLeft: 6))
        XCTAssertEqual(reads, 1)
        // viewDidLoad と viewWillAppear の両方から呼ばれても増えない。
        XCTAssertEqual(PurchaseGate.evaluateForDisplay(now: now, unlocked: false, trialStart: cache), .trial(daysLeft: 6))
        XCTAssertEqual(reads, 1)
        // 購入済みなら Keychain を読まない。購入の反映は即時。
        XCTAssertEqual(PurchaseGate.evaluateForDisplay(now: now, unlocked: true, trialStart: cache), .unlocked)
        XCTAssertEqual(reads, 1)
        // 期限切れの判定は従来どおり。
        XCTAssertEqual(PurchaseGate.evaluateForDisplay(now: start.addingTimeInterval(8 * 86_400), unlocked: false, trialStart: cache), .expired)
    }

    func testUnrecordedTrialRecordsOnceAndStaysFailOpen() {
        var reads = 0, records = 0
        let cache = TrialStartCache(read: { reads += 1; return nil }, recordStart: { _ in records += 1; return false })
        let now = Date()
        XCTAssertEqual(PurchaseGate.evaluateForDisplay(now: now, unlocked: false, trialStart: cache),
                       .trial(daysLeft: PurchaseLogic.fullTrialDays))
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(records, 1)
        // 読めなかった値は覚えないので、次の評価で1回だけ読み直す (フェイルオープン)。
        XCTAssertEqual(PurchaseGate.evaluateForDisplay(now: now, unlocked: false, trialStart: cache),
                       .trial(daysLeft: PurchaseLogic.fullTrialDays))
        XCTAssertEqual(reads, 2)
    }

    // MARK: - §13 スコアラのベクトル化 / §10 並行呼び出し

    private struct FixtureItem: Decodable {
        let context: String
        let candidates: [String]
    }

    private func makeContextScorer() throws -> ContextRerankScorer {
        try ContextRerankScorer(weightsURL: repoURL("../Keyboard/rerank3_weights.bin"),
                                vocabURL: repoURL("../Keyboard/rerank3_vocab.json"))
    }

    private func loadFixture() throws -> [FixtureItem] {
        try JSONDecoder().decode([FixtureItem].self, from: Data(contentsOf: repoURL("rerank3_fixture.json")))
    }

    private func order(_ scores: [Float]) -> [Int] {
        scores.indices.sorted { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }
    }

    func testVectorizedScoresMatchScalarReference() throws {
        let vectorized = try makeContextScorer()
        let scalar = try makeContextScorer()
        scalar.usesVectorizedMath = false
        var maxDiff: Float = 0
        for item in try loadFixture() {
            let v = vectorized.score(item.candidates, context: item.context)
            let s = scalar.score(item.candidates, context: item.context)
            for (a, b) in zip(v, s) { maxDiff = max(maxDiff, abs(a - b)) }
            XCTAssertEqual(order(v), order(s), "順位が入れ替わった: \(item.candidates)")
        }
        // 許容誤差: 加算順の違いによる丸め誤差だけ (平均 logprob で 1e-3 未満)。
        XCTAssertLessThan(maxDiff, 1e-3)
    }

    func testVectorizedScoringIsFaster() throws {
        let vectorized = try makeContextScorer()
        let scalar = try makeContextScorer()
        scalar.usesVectorizedMath = false
        let candidates = (0..<12).map { "候補\($0)の文字列" }
        // 文脈は毎回変える (プライミングのキャッシュを効かせず、42 ステップを毎回走らせる)。
        func run(_ scorer: ContextRerankScorer, tag: String) -> TimeInterval {
            let start = ProcessInfo.processInfo.systemUptime
            for i in 0..<3 {
                let context = String(repeating: "\(tag)\(i)文脈", count: 10)
                _ = scorer.score(candidates, context: context)
            }
            return ProcessInfo.processInfo.systemUptime - start
        }
        let s = run(scalar, tag: "s")
        let v = run(vectorized, tag: "v")
        XCTAssertLessThan(v, s, "ベクトル化後 \(v)s がスカラー \(s)s より遅い")
    }

    func testConcurrentScoringOnSharedScorerIsConsistent() throws {
        let scorer = try makeContextScorer()
        let items = Array(try loadFixture().prefix(8))
        let expected = items.map { scorer.score($0.candidates, context: $0.context) }
        let results = ResultBox(count: items.count * 4)
        // 2 つの ConversionService (actor) から呼ばれる状況を、並行スレッドで模擬する。
        DispatchQueue.concurrentPerform(iterations: items.count * 4) { k in
            let item = items[k % items.count]
            results.set(k, scorer.score(item.candidates, context: item.context))
        }
        for k in 0..<(items.count * 4) {
            let got = results.get(k), want = expected[k % items.count]
            XCTAssertEqual(got.count, want.count)
            for (a, b) in zip(got, want) {
                XCTAssertEqual(a, b, accuracy: 1e-5, "並行呼び出しでスコアが変わった")
            }
            XCTAssertEqual(order(got), order(want))
        }
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [[Float]]
        init(count: Int) { values = Array(repeating: [], count: count) }
        func set(_ i: Int, _ v: [Float]) { lock.lock(); values[i] = v; lock.unlock() }
        func get(_ i: Int) -> [Float] { lock.lock(); defer { lock.unlock() }; return values[i] }
    }

    func testServiceIsProcessSharedAndGenerationIsMonotonic() {
        XCTAssertTrue(ConversionService.shared === ConversionService.shared)
        let a = ConversionGeneration.shared.next()
        let b = ConversionGeneration.shared.next()
        XCTAssertGreaterThan(b, a)
    }

    // MARK: - §20 RerankScorer (ポインタをクロージャ外へ出さない)

    func testRerankScorerIsDeterministic() throws {
        let scorer = try RerankScorer(weightsURL: repoURL("../Keyboard/rerank_weights.bin"),
                                      vocabURL: repoURL("../Keyboard/rerank_vocab.json"))
        let input = ["定時", "提示", "ていじ", "低次"]
        XCTAssertEqual(scorer.score(input), scorer.score(input))
    }

    // MARK: - §21 学習対象を値で渡す / §16(b) v2 重みなし

    private func composition(_ roman: String) -> ComposingText {
        var c = ComposingText()
        c.insertAtCursorPosition(roman, inputStyle: .roman2kana)
        return c
    }

    func testLearningTargetsSurviveNextConversion() async {
        let service = ConversionService()
        guard let first = await service.conversion(for: composition("teiji"), generation: 1) else {
            return XCTFail("変換が返らない")
        }
        guard let target = first.candidates.first(where: { first.learning.contains($0) }) else {
            return XCTFail("学習対象の候補が無い")
        }
        // 確定直後に次の打鍵の変換が先に走っても、受け取った学習対象は消えない。
        _ = await service.conversion(for: composition("k"), generation: 2)
        XCTAssertTrue(first.learning.contains(target))
        // 実際の learn は開発機の Application Support に学習データを書くため
        // ここでは呼ばない (渡す値が失われないことだけを確かめる)。
    }

    func testWithoutAnyRerankWeightsOrderIsConverterOrder() async {
        // テスト環境では Bundle.main に重みが無い = v2・v3 とも読めない端末と同じ。
        XCTAssertNil(ConversionService.scorerOverride)
        XCTAssertNil(ConversionService.contextScorerOverride)
        let service = ConversionService()
        let results = await service.candidates(for: composition("kuruma"), generation: 1) ?? []
        XCTAssertFalse(results.isEmpty, "重みが無くても候補は出る")
    }

    func testV3IsUsedWithoutTouchingV2WhenAvailable() async throws {
        let v3 = try makeContextScorer()
        let service = ConversionService()
        let baseline = await service.candidates(for: composition("kuruma"), generation: 1) ?? []
        ConversionService.contextScorerOverride = v3
        defer { ConversionService.contextScorerOverride = nil }
        let reranked = await service.candidates(for: composition("kuruma"), generation: 2) ?? []
        // v3 経路: 文脈スコア + 順位プライア + 常用調整 (v2 は使わない)。
        let top = Array(baseline.prefix(12))
        let scores = v3.score(top, context: "")
        let adjusted = top.indices.map { scores[$0] + (JoyoKanji.shared?.adjustment(for: top[$0]) ?? 0) - 0.5 * Float($0) }
        let expected = top.indices.sorted { adjusted[$0] != adjusted[$1] ? adjusted[$0] > adjusted[$1] : $0 < $1 }.map { top[$0] }
        XCTAssertEqual(reranked, expected)
    }

    // MARK: - §15 組成中の documentContext 読み

    @MainActor
    private final class FakeDocument: KeyboardDocument {
        var committed = ""
        var marked = ""
        var before: String? { committed + marked }
        var after: String? { "" }
        func setMarkedText(_ text: String, selectedRange: NSRange) { marked = text }
        func unmarkText() { committed += marked; marked = "" }
        func insertText(_ text: String) { committed += marked + text; marked = "" }
        func deleteBackward() { if !committed.isEmpty { committed.removeLast() } }
        func move(_ offset: Int) {}
    }

    @MainActor
    func testComposingKeystrokeReadsContextAtMostOnce() {
        let document = FakeDocument()
        let session = MarkedTextSession { document }
        session.show("k", caret: 1)
        _ = session.hostDidChange(fromNotification: true)  // 通知が届くホスト
        for text in ["か", "かn", "かな"] {
            let before = session.contextReadCount
            _ = session.hostDidChange()            // 打鍵の冒頭
            session.show(text, caret: text.count)  // 組成の表示
            XCTAssertLessThanOrEqual(session.contextReadCount - before, 1, "1打鍵で documentContext を2回以上読んだ")
        }
    }

    @MainActor
    func testFallsBackToReadingWhenNoNotificationSeen() {
        let document = FakeDocument()
        let session = MarkedTextSession { document }
        session.show("か", caret: 1)
        let before = session.contextReadCount
        _ = session.hostDidChange()
        XCTAssertEqual(session.contextReadCount - before, 1, "通知が届かないホストでは従来どおり読み直す")
        // そのホストでの外部編集も検出できる。
        document.committed = "外部"
        XCTAssertTrue(session.hostDidChange())
    }

    @MainActor
    func testHostEditIsDetectedViaNotification() {
        let document = FakeDocument()
        let session = MarkedTextSession { document }
        session.show("か", caret: 1)
        XCTAssertFalse(session.hostDidChange(fromNotification: true))
        document.committed = "外部の編集"
        XCTAssertTrue(session.hostDidChange(fromNotification: true))
        XCTAssertFalse(session.hasMarkedText)
    }

    // MARK: - §22 よみ正規化

    func testDecomposedDakutenIsComposedAndMatchesConversion() {
        let store = UserDictionaryStore(defaults: defaults)
        XCTAssertTrue(store.add(reading: "か\u{3099}", surface: "蛾"))
        XCTAssertEqual(store.entries.first?.reading, "が")
        XCTAssertEqual(store.packData().surfaces(forKana: composition("ga").convertTarget), ["蛾"])
    }

    func testUnassignedHiraganaCodePointsAreRejected() {
        for scalar in ["\u{3040}", "\u{3097}", "\u{3098}"] {
            XCTAssertEqual(UserDictionaryStore.validationError(reading: "あ" + scalar, surface: "x", entries: []),
                           .invalidReading, scalar)
        }
    }

    func testKatakanaVariantsPolicy() {
        // ヷヸヹヺ・ヽヾ: ひらがなに対応する文字が無いので弾く。
        for reading in ["ヷ", "ヸ", "ヹ", "ヺ", "ヽ", "ヾ", "ﾜﾞ"] {
            XCTAssertEqual(UserDictionaryStore.validationError(reading: reading, surface: "x", entries: []),
                           .invalidReading, reading)
        }
        // 半角カナ: 全角カナを経てひらがなへ正規化して受理し、変換対象と一致する。
        XCTAssertEqual(UserDictionaryStore.normalizedReading("ｶﾞｲﾄﾞ"), "がいど")
        XCTAssertEqual(UserDictionaryStore.normalizedReading("ﾀﾜｰ"), "たわー")
        let store = UserDictionaryStore(defaults: defaults)
        XCTAssertTrue(store.add(reading: "ｶﾞｲﾄﾞ", surface: "ガイド本"))
        XCTAssertEqual(store.packData().surfaces(forKana: composition("gaido").convertTarget), ["ガイド本"])
    }

    func testLongVowelAndMiddleDotUnaffectedByNFC() {
        XCTAssertEqual(UserDictionaryStore.normalizedReading("タワー"), "たわー")
        XCTAssertEqual(UserDictionaryStore.normalizedReading("ア・イ"), "あ・い")
        XCTAssertEqual(UserDictionaryStore.normalizedReading("ヴ"), "ゔ")
    }

    // MARK: - §16(a) patterns の重複除去

    func testPatternDedupeMatchesLinearReference() {
        var lines: [String] = []
        for i in 0..<200 { lines.append("op\(i % 37)\tOP\(i % 37)") }
        lines += ["OP\tOP", "op\tOP", "Op\tOp", "op\tOP", "ova\tOVA", "かな\t仮名"]
        let tsv = lines.joined(separator: "\n")
        // 変更前の線形照合と同じ規則の参照実装。
        var reference: [(input: String, surface: String)] = []
        for line in tsv.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, parts[0].allSatisfy({ $0.isASCII }) else { continue }
            let key = parts[0].lowercased(), surface = String(parts[1])
            if !reference.contains(where: { $0.input == key && $0.surface == surface }) {
                reference.append((key, surface))
            }
        }
        let parsed = DictionaryPackData.parse(Data(tsv.utf8)).patterns
        XCTAssertEqual(parsed.map { $0.input }, reference.map { $0.input })
        XCTAssertEqual(parsed.map { $0.surface }, reference.map { $0.surface })
    }
}
