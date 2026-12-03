import XCTest
@testable import PhraseStore

/// バッチB: 別プロセス (アプリ / キーボード / 共有拡張) が同じ App Group の
/// UserDefaults を共有するストアの上書き競合。同じ UserDefaults に対する
/// 2つのストアインスタンスで、それぞれのプロセスを模擬する。
final class SharedStoreRaceTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "SharedStoreRaceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func entry(_ reading: String, _ surface: String) -> UserDictionaryEntry {
        UserDictionaryEntry(reading: reading, surface: surface)
    }

    // MARK: - §5 ユーザー辞書

    func testAddsFromTwoProcessesBothSurvive() {
        let app = UserDictionaryStore(defaults: defaults)
        let keyboard = UserDictionaryStore(defaults: defaults)  // 生成時点では空
        XCTAssertTrue(keyboard.add(reading: "たなか", surface: "田中"))
        XCTAssertTrue(app.add(reading: "すずき", surface: "鈴木"))
        XCTAssertEqual(UserDictionaryStore(defaults: defaults).entries,
                       [entry("たなか", "田中"), entry("すずき", "鈴木")])
    }

    func testUpdateRemoveMoveDoNotDropOtherProcessEntry() {
        let app = UserDictionaryStore(defaults: defaults)
        app.add(reading: "あ", surface: "亜")
        app.add(reading: "い", surface: "伊")
        let keyboard = UserDictionaryStore(defaults: defaults)
        XCTAssertTrue(keyboard.add(reading: "たなか", surface: "田中"))
        // app はキーボードの登録を知らない古い一覧のまま、位置で操作する。
        XCTAssertTrue(app.update(at: 1, reading: "い", surface: "井"))
        XCTAssertEqual(UserDictionaryStore(defaults: defaults).entries,
                       [entry("あ", "亜"), entry("い", "井"), entry("たなか", "田中")])
        app.move(from: 1, to: 0)
        XCTAssertEqual(UserDictionaryStore(defaults: defaults).entries,
                       [entry("い", "井"), entry("あ", "亜"), entry("たなか", "田中")])
        app.remove(at: 0)
        XCTAssertEqual(UserDictionaryStore(defaults: defaults).entries,
                       [entry("あ", "亜"), entry("たなか", "田中")])
    }

    func testIndexIsResolvedByContentNotPosition() {
        // app が見ている一覧と保存内容で位置がずれていても、内容で対象を決める。
        let app = UserDictionaryStore(defaults: defaults)
        app.add(reading: "あ", surface: "亜")
        app.add(reading: "い", surface: "伊")
        app.add(reading: "う", surface: "宇")
        let keyboard = UserDictionaryStore(defaults: defaults)
        keyboard.remove(at: 0)  // 「亜」を消す → 保存内容は [伊, 宇]
        // app の一覧では位置1は「伊」。保存内容の位置1 (宇) を消してはならない。
        app.remove(at: 1)
        XCTAssertEqual(UserDictionaryStore(defaults: defaults).entries, [entry("う", "宇")])
    }

    func testUpdateOfEntryDeletedElsewhereFailsWithoutSideEffects() {
        let app = UserDictionaryStore(defaults: defaults)
        app.add(reading: "あ", surface: "亜")
        app.add(reading: "い", surface: "伊")
        let keyboard = UserDictionaryStore(defaults: defaults)
        keyboard.remove(at: 1)  // 「伊」を削除
        XCTAssertFalse(app.update(at: 1, reading: "い", surface: "井"))
        XCTAssertEqual(UserDictionaryStore(defaults: defaults).entries, [entry("あ", "亜")])
        // 削除済みの項目を指す位置への remove / move も何もしない。
        let stale = UserDictionaryStore(defaults: defaults)
        app.add(reading: "う", surface: "宇")      // 保存内容は [亜, 宇]、stale は [亜]
        keyboard.remove(at: 0)                     // keyboard の一覧 [亜] の位置0 = 亜 を削除 → [宇]
        stale.remove(at: 0)                        // stale の位置0 = 亜 (削除済み) → 何もしない
        XCTAssertEqual(UserDictionaryStore(defaults: defaults).entries, [entry("う", "宇")])
    }

    func testDuplicateAddedElsewhereIsRejected() {
        let app = UserDictionaryStore(defaults: defaults)
        let keyboard = UserDictionaryStore(defaults: defaults)
        XCTAssertTrue(keyboard.add(reading: "たなか", surface: "田中"))
        XCTAssertFalse(app.add(reading: "タナカ", surface: "田中"))  // カタカナも正規化して重複
        XCTAssertEqual(app.entries, [entry("たなか", "田中")], "失敗時もメモリ上の一覧は最新")
    }

    func testCapIsJudgedOnLatestEntries() {
        let app = UserDictionaryStore(defaults: defaults)
        let keyboard = UserDictionaryStore(defaults: defaults)
        // 別プロセスで499件が登録済みの状態を作る (よみはひらがな2文字の組み合わせ)。
        // app / keyboard はどちらもその前に生成されているので、メモリ上は空。
        let kana = Array("あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわ")
        var seeded: [UserDictionaryEntry] = []
        outer: for a in kana {
            for b in kana {
                guard seeded.count < UserDictionaryStore.maxEntries - 1 else { break outer }
                seeded.append(entry(String([a, b]), "語\(seeded.count)"))
            }
        }
        defaults.set(try! JSONEncoder().encode(seeded), forKey: UserDictionaryStore.storageKey)
        XCTAssertEqual(UserDictionaryStore(defaults: defaults).entries.count, UserDictionaryStore.maxEntries - 1)
        // app は空の一覧のままだが、最新の保存内容で上限を判定する。
        XCTAssertTrue(app.add(reading: "さいご", surface: "最後"))
        XCTAssertFalse(keyboard.add(reading: "あふれ", surface: "溢れ"), "上限500件を超えて登録できた")
        XCTAssertEqual(UserDictionaryStore(defaults: defaults).entries.count, UserDictionaryStore.maxEntries)
    }

    func testMoveByContentMatchesIndexSemantics() {
        let store = UserDictionaryStore(defaults: defaults)
        for (reading, surface) in [("あ", "亜"), ("い", "伊"), ("う", "宇"), ("え", "江")] {
            store.add(reading: reading, surface: surface)
        }
        store.move(from: 0, to: 2)  // 前方への移動: 亜 を 宇 の位置へ
        XCTAssertEqual(store.entries.map { $0.surface }, ["伊", "宇", "亜", "江"])
        store.move(from: 3, to: 0)  // 後方への移動
        XCTAssertEqual(store.entries.map { $0.surface }, ["江", "伊", "宇", "亜"])
    }

    // MARK: - §6 クリップボード履歴

    func testRecordsFromShareExtensionAndKeyboardBothSurvive() {
        let keyboard = ClipboardHistoryStore(defaults: defaults)  // キーボード: 生成時点では空
        let share = ClipboardHistoryStore(defaults: defaults)     // 共有拡張
        share.record("共有したURL")
        keyboard.record("コピーした文")
        XCTAssertEqual(ClipboardHistoryStore(defaults: defaults).items, ["コピーした文", "共有したURL"])
        XCTAssertEqual(keyboard.items, ["コピーした文", "共有したURL"])
    }

    func testRecordDedupesAgainstLatestItems() {
        let keyboard = ClipboardHistoryStore(defaults: defaults)
        let share = ClipboardHistoryStore(defaults: defaults)
        keyboard.record("A")
        share.record("B")
        keyboard.record("A")  // 既にある A は先頭へ移動 (B は残る)
        XCTAssertEqual(ClipboardHistoryStore(defaults: defaults).items, ["A", "B"])
    }

    func testRemoveDoesNotDeleteOtherProcessItem() {
        let keyboard = ClipboardHistoryStore(defaults: defaults)
        keyboard.record("古い")
        keyboard.record("新しい")  // keyboard.items == ["新しい", "古い"]
        let share = ClipboardHistoryStore(defaults: defaults)
        share.record("共有")       // 保存内容は ["共有", "新しい", "古い"]
        keyboard.remove(at: 0)     // keyboard が見ていた位置0 = 「新しい」
        XCTAssertEqual(ClipboardHistoryStore(defaults: defaults).items, ["共有", "古い"])
        // 別プロセスで既に消えた項目の削除は何もしない。
        let stale = ClipboardHistoryStore(defaults: defaults)  // stale.items == ["共有", "古い"]
        share.reload()
        share.remove(at: 1)        // 「古い」を削除
        stale.remove(at: 1)        // stale が見ていた位置1 = 「古い」(削除済み)
        XCTAssertEqual(ClipboardHistoryStore(defaults: defaults).items, ["共有"])
    }

    func testClearRemovesItemsAddedElsewhere() {
        let keyboard = ClipboardHistoryStore(defaults: defaults)
        keyboard.record("A")
        ClipboardHistoryStore(defaults: defaults).record("B")
        keyboard.clear()
        XCTAssertEqual(ClipboardHistoryStore(defaults: defaults).items, [])
    }

    func testRecordRulesUnchangedAfterReload() {
        let keyboard = ClipboardHistoryStore(defaults: defaults)
        let share = ClipboardHistoryStore(defaults: defaults)
        for i in 0..<ClipboardHistoryStore.maxItems { share.record("項目\(i)") }
        keyboard.record("最新")
        let items = ClipboardHistoryStore(defaults: defaults).items
        XCTAssertEqual(items.count, ClipboardHistoryStore.maxItems)
        XCTAssertEqual(items.first, "最新")
        XCTAssertFalse(items.contains("項目0"), "上限を超えた最古の項目が残っている")
        // 空白のみ・長すぎる文字列は記録しない (保存内容も変えない)。
        keyboard.record("   \n")
        keyboard.record(String(repeating: "あ", count: ClipboardHistoryStore.maxLength + 1))
        XCTAssertEqual(ClipboardHistoryStore(defaults: defaults).items, items)
    }
}
