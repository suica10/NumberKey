import XCTest
@testable import PhraseStore

final class UserDictionaryTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "UserDictionaryTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func makeStore() -> UserDictionaryStore { UserDictionaryStore(defaults: defaults) }

    // MARK: ストアの往復 (保存と再読み込み)

    func testStoreRoundTripPreservesOrder() {
        let store = makeStore()
        XCTAssertTrue(store.add(reading: "とうきょうたわー", surface: "東京タワー"))
        XCTAssertTrue(store.add(reading: "すし", surface: "鮨"))
        XCTAssertTrue(store.add(reading: "すし", surface: "寿司"))
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.entries, [
            UserDictionaryEntry(reading: "とうきょうたわー", surface: "東京タワー"),
            UserDictionaryEntry(reading: "すし", surface: "鮨"),
            UserDictionaryEntry(reading: "すし", surface: "寿司"),
        ])
        // 索引側でも登録順どおりに引ける。
        XCTAssertEqual(reloaded.packData().surfaces(forKana: "すし"), ["鮨", "寿司"])
    }

    func testKatakanaReadingIsNormalizedToHiragana() {
        let store = makeStore()
        XCTAssertTrue(store.add(reading: "トウキョウ", surface: "東京"))
        XCTAssertEqual(store.entries.first?.reading, "とうきょう")
        XCTAssertEqual(store.packData().surfaces(forKana: "とうきょう"), ["東京"])
        // 長音符は母音へ展開せず、そのまま保持する (タワー → たわあ にしない)。
        XCTAssertTrue(store.add(reading: "トウキョウタワー", surface: "東京タワー"))
        XCTAssertEqual(store.entries.last?.reading, "とうきょうたわー")
    }

    func testUpdateAndRemoveAndMove() {
        let store = makeStore()
        store.add(reading: "あ", surface: "亜")
        store.add(reading: "い", surface: "伊")
        store.add(reading: "う", surface: "宇")
        XCTAssertTrue(store.update(at: 1, reading: "い", surface: "井"))
        XCTAssertEqual(store.entries.map { $0.surface }, ["亜", "井", "宇"])
        store.move(from: 2, to: 0)
        XCTAssertEqual(store.entries.map { $0.surface }, ["宇", "亜", "井"])
        store.remove(at: 1)
        XCTAssertEqual(makeStore().entries.map { $0.surface }, ["宇", "井"])
    }

    // MARK: 重複と不正な入力の拒否

    func testExactDuplicateIsRejected() {
        let store = makeStore()
        XCTAssertTrue(store.add(reading: "すし", surface: "寿司"))
        XCTAssertFalse(store.add(reading: "すし", surface: "寿司"))
        // カタカナで書いても、正規化後の同一エントリとして重複になる。
        XCTAssertFalse(store.add(reading: "スシ", surface: "寿司"))
        XCTAssertEqual(store.entries.count, 1)
        // 読みが同じで表記が違う・表記が同じで読みが違う、は別のエントリ。
        XCTAssertTrue(store.add(reading: "すし", surface: "鮨"))
        XCTAssertTrue(store.add(reading: "すしや", surface: "寿司"))
        XCTAssertEqual(store.entries.count, 3)
        XCTAssertEqual(
            UserDictionaryStore.validationError(reading: "すし", surface: "寿司", entries: store.entries),
            .duplicate)
    }

    func testInvalidReadingsAndSurfacesAreRejected() {
        let store = makeStore()
        XCTAssertFalse(store.add(reading: "寿司", surface: "すし"))   // 漢字のよみ
        XCTAssertFalse(store.add(reading: "sushi", surface: "寿司"))  // ローマ字のよみ
        XCTAssertFalse(store.add(reading: "", surface: "寿司"))       // 空のよみ
        XCTAssertFalse(store.add(reading: "すし", surface: ""))       // 空の表記
        XCTAssertFalse(store.add(reading: "すし", surface: "寿\n司")) // 制御文字を含む表記
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(
            UserDictionaryStore.validationError(reading: "寿司", surface: "すし", entries: []),
            .invalidReading)
        XCTAssertEqual(
            UserDictionaryStore.validationError(reading: "すし", surface: "", entries: []),
            .invalidSurface)
    }

    func testLoadSanitizesStoredDuplicatesAndInvalidEntries() {
        let raw = [
            UserDictionaryEntry(reading: "すし", surface: "寿司"),
            UserDictionaryEntry(reading: "すし", surface: "寿司"),  // 重複
            UserDictionaryEntry(reading: "寿司", surface: "すし"),  // 不正なよみ
            UserDictionaryEntry(reading: "そば", surface: "蕎麦"),
        ]
        defaults.set(try! JSONEncoder().encode(raw), forKey: UserDictionaryStore.storageKey)
        XCTAssertEqual(makeStore().entries, [
            UserDictionaryEntry(reading: "すし", surface: "寿司"),
            UserDictionaryEntry(reading: "そば", surface: "蕎麦"),
        ])
    }

    // MARK: 空の状態

    func testEmptyStoreHasNoEffectOnCandidates() {
        let store = makeStore()
        XCTAssertTrue(store.entries.isEmpty)
        let data = store.packData()
        XCTAssertEqual(data.surfaces(forKana: "すし"), [])
        XCTAssertEqual(data.prefixSurfaces(forPrefix: "すし", limit: 10), [])
        let candidates = ["変換候補", "その他の候補"]
        XCTAssertEqual(UserDictionaryCandidates.pinningExact([], into: candidates), candidates)
        XCTAssertEqual(
            UserDictionaryCandidates.mergingPredictions(user: [], packs: ["予測A"]),
            ["予測A"])
    }

    // MARK: 候補統合の優先順位 (SNS パックより前)

    func testUserEntriesPinAboveSNSPack() {
        // パック統合の結果 (SNS が先頭固定) に対して、ユーザー辞書の
        // 完全一致がさらに前へ来ることを担保する。
        let withPacks = DictionaryPackLibrary.mergingPacks(
            into: ["変換候補", "その他の候補"],
            pinned: ["SNS候補"],
            appended: ["パック候補"])
        XCTAssertEqual(withPacks.first, "SNS候補")
        let merged = UserDictionaryCandidates.pinningExact(["ユーザー候補"], into: withPacks)
        XCTAssertEqual(merged, ["ユーザー候補", "SNS候補", "変換候補", "パック候補", "その他の候補"])
        // 本体候補に同じ表記があっても重複させず、先頭へ寄せるだけ。
        let deduped = UserDictionaryCandidates.pinningExact(
            ["変換候補"], into: ["SNS候補", "変換候補", "その他の候補"])
        XCTAssertEqual(deduped, ["変換候補", "SNS候補", "その他の候補"])
    }

    // MARK: 前方一致の予測

    func testPrefixPredictionHitsUserEntries() {
        let store = makeStore()
        store.add(reading: "とうきょうたわー", surface: "東京タワー")
        store.add(reading: "とうきょうと", surface: "東京都")
        store.add(reading: "おおさか", surface: "大阪")
        let data = store.packData()
        let predicted = data.prefixSurfaces(forPrefix: "とうきょ", limit: 10)
        XCTAssertEqual(Set(predicted), ["東京タワー", "東京都"])
        // 完全一致した読み自体は予測には混ざらない (完全一致側の担当)。
        XCTAssertEqual(data.prefixSurfaces(forPrefix: "とうきょうと", limit: 10), [])
        XCTAssertEqual(data.surfaces(forKana: "とうきょうと"), ["東京都"])
    }

    func testPredictionStripPutsUserEntriesFirst() {
        let merged = UserDictionaryCandidates.mergingPredictions(
            user: ["ユーザー予測A", "ユーザー予測B"],
            packs: ["パック予測A", "ユーザー予測A", "パック予測B"],
            limit: 3)
        XCTAssertEqual(merged, ["ユーザー予測A", "ユーザー予測B", "パック予測A"])
    }
}
