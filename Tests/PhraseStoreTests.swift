import XCTest
@testable import PhraseStore

final class PhraseStoreTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "PhraseStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testAddAndReload() {
        let store = PhraseStore(defaults: defaults, legacyPhrases: { [] })
        XCTAssertTrue(store.add("よろしくお願いします。"))
        XCTAssertTrue(store.add("確認しました。"))
        XCTAssertEqual(store.phrases, ["よろしくお願いします。", "確認しました。"])
        let reloaded = PhraseStore(defaults: defaults)
        XCTAssertEqual(reloaded.phrases, store.phrases)
    }

    func testValidationAndLimits() {
        let store = PhraseStore(defaults: defaults, legacyPhrases: { [] })
        XCTAssertFalse(store.add(""))
        XCTAssertFalse(store.add("   "))
        XCTAssertFalse(store.add(String(repeating: "あ", count: 101)))
        XCTAssertFalse(store.add("タブ\tを含む"))
        for i in 0..<PhraseBook.maxCount {
            XCTAssertTrue(store.add("定型文\(i)"))
        }
        XCTAssertFalse(store.add("21件目"))
        XCTAssertEqual(store.phrases.count, PhraseBook.maxCount)
    }

    func testNewlinesArePreserved() {
        let store = PhraseStore(defaults: defaults, legacyPhrases: { [] })
        XCTAssertTrue(store.add("1行目\n2行目"))
        // CRLF / CR は \n にそろえられて保存される
        XCTAssertTrue(store.add("CRLF\r\n混在\rc"))
        XCTAssertEqual(store.phrases, ["1行目\n2行目", "CRLF\n混在\nc"])
        // 先頭・末尾の改行は従来どおり取り除かれる
        XCTAssertTrue(store.add("\n前後\n"))
        XCTAssertEqual(store.phrases.last, "前後")
        // 保存・再読み込みでも改行が残る
        let reloaded = PhraseStore(defaults: defaults)
        XCTAssertEqual(reloaded.phrases, store.phrases)
        // 更新でも改行は維持される
        XCTAssertTrue(store.update(at: 0, "差し替え\n2行目"))
        XCTAssertEqual(store.phrases.first, "差し替え\n2行目")
    }

    func testUpdateAndRemove() {
        let store = PhraseStore(defaults: defaults, legacyPhrases: { [] })
        XCTAssertTrue(store.add("ひとつ目"))
        XCTAssertTrue(store.add("ふたつ目"))
        XCTAssertTrue(store.update(at: 1, "差し替え"))
        XCTAssertEqual(store.phrases, ["ひとつ目", "差し替え"])
        XCTAssertFalse(store.update(at: 0, ""))
        store.remove(at: 0)
        XCTAssertEqual(store.phrases, ["差し替え"])
    }

    func testSeedPhrasesOnFreshInstall() {
        let store = PhraseStore(defaults: defaults)
        XCTAssertEqual(store.phrases, PhraseStore.seedPhrases)
    }

    func testLegacyImportRunsOnce() {
        var legacyCalls = 0
        let legacy: () -> [String]? = {
            legacyCalls += 1
            return ["旧アプリで登録した文", ""]
        }
        let store = PhraseStore(defaults: defaults, legacyPhrases: legacy)
        XCTAssertEqual(store.phrases, ["旧アプリで登録した文"])
        let second = PhraseStore(defaults: defaults, legacyPhrases: legacy)
        XCTAssertEqual(second.phrases, ["旧アプリで登録した文"])
        XCTAssertEqual(legacyCalls, 1)
    }

    func testEmptyStoredBookIsReseededOnce() {
        // 初期の移行で空リストが保存された状態を再現する。
        let first = PhraseStore(defaults: defaults, legacyPhrases: { [] })
        XCTAssertEqual(first.phrases, [])
        // 次回起動でサンプルが一度だけ補充される。
        let second = PhraseStore(defaults: defaults)
        XCTAssertEqual(second.phrases, PhraseStore.seedPhrases)
        // 利用者が意図して全消ししたら、その後は再補充されない。
        for _ in PhraseStore.seedPhrases { second.remove(at: 0) }
        XCTAssertEqual(second.phrases, [])
        let third = PhraseStore(defaults: defaults)
        XCTAssertEqual(third.phrases, [])
    }

    func testNonEmptyStoredBookIsNotReseeded() {
        let first = PhraseStore(defaults: defaults, legacyPhrases: { ["自分の文"] })
        XCTAssertEqual(first.phrases, ["自分の文"])
        let second = PhraseStore(defaults: defaults)
        XCTAssertEqual(second.phrases, ["自分の文"])
    }

    func testMoveReordersAndPersists() {
        let store = PhraseStore(defaults: defaults, legacyPhrases: { ["a", "b", "c"] })
        store.move(from: 2, to: 0)
        XCTAssertEqual(store.phrases, ["c", "a", "b"])
        store.move(from: 0, to: 2)
        XCTAssertEqual(store.phrases, ["a", "b", "c"])
        store.move(from: 1, to: 1)
        store.move(from: 9, to: 0)
        XCTAssertEqual(store.phrases, ["a", "b", "c"])
        let reloaded = PhraseStore(defaults: defaults, legacyPhrases: { nil })
        XCTAssertEqual(reloaded.phrases, ["a", "b", "c"])
    }

    func testClipboardHistoryRecordDedupesAndCaps() {
        let store = ClipboardHistoryStore(defaults: defaults)
        store.clear()
        store.record("one")
        store.record("two")
        store.record("one")
        XCTAssertEqual(store.items, ["one", "two"])
        store.record("   ")
        XCTAssertEqual(store.items.count, 2)
        store.record(String(repeating: "x", count: ClipboardHistoryStore.maxLength + 1))
        XCTAssertEqual(store.items.count, 2)
        for i in 0..<40 { store.record("item\(i)") }
        XCTAssertEqual(store.items.count, ClipboardHistoryStore.maxItems)
        XCTAssertEqual(store.items.first, "item39")
        store.remove(at: 0)
        XCTAssertEqual(store.items.first, "item38")
        let reloaded = ClipboardHistoryStore(defaults: defaults)
        XCTAssertEqual(reloaded.items, store.items)
    }

    func testClipboardMigrationCopiesLegacyOnce() {
        let legacy = UserDefaults(suiteName: "test.clipboard.legacy.\(UUID().uuidString)")!
        let shared = UserDefaults(suiteName: "test.clipboard.shared.\(UUID().uuidString)")!
        legacy.set(["a", "b"], forKey: ClipboardHistoryStore.storageKey)
        ClipboardHistoryStore.migrateIfNeeded(from: legacy, to: shared)
        XCTAssertEqual(shared.stringArray(forKey: ClipboardHistoryStore.storageKey), ["a", "b"])
        XCTAssertTrue(shared.bool(forKey: ClipboardHistoryStore.migrationKey))
        // 2回目は移行済みフラグで何もしない（削除した履歴が復活しない）
        legacy.set(["c"], forKey: ClipboardHistoryStore.storageKey)
        shared.set([], forKey: ClipboardHistoryStore.storageKey)
        ClipboardHistoryStore.migrateIfNeeded(from: legacy, to: shared)
        XCTAssertEqual(shared.stringArray(forKey: ClipboardHistoryStore.storageKey), [])
    }

    func testClipboardMigrationKeepsExistingSharedAndSkipsEmptyLegacy() {
        let legacy = UserDefaults(suiteName: "test.clipboard.legacy.\(UUID().uuidString)")!
        let shared = UserDefaults(suiteName: "test.clipboard.shared.\(UUID().uuidString)")!
        // 旧保存先にキーが無い場合はフラグも立てない（別プロセスの空保存先対策）
        ClipboardHistoryStore.migrateIfNeeded(from: legacy, to: shared)
        XCTAssertFalse(shared.bool(forKey: ClipboardHistoryStore.migrationKey))
        // 共有側に既に履歴があれば上書きしない
        legacy.set(["old"], forKey: ClipboardHistoryStore.storageKey)
        shared.set(["new"], forKey: ClipboardHistoryStore.storageKey)
        ClipboardHistoryStore.migrateIfNeeded(from: legacy, to: shared)
        XCTAssertEqual(shared.stringArray(forKey: ClipboardHistoryStore.storageKey), ["new"])
    }

    func testTextBufferCursorEditing() {
        var buffer = TextBuffer()
        buffer.load("あいうえお")
        XCTAssertEqual(buffer.displayCursorOffset, 5)
        buffer.moveCursor(-2)
        XCTAssertEqual(buffer.displayCursorOffset, 3)
        buffer.insert("X")
        XCTAssertEqual(buffer.displayText, "あいうXえお")
        buffer.deleteBackward()
        XCTAssertEqual(buffer.displayText, "あいうえお")
        XCTAssertEqual(buffer.displayCursorOffset, 3)
        // 先頭より前へは出ない。先頭での削除も何もしない
        buffer.moveCursor(-10)
        XCTAssertEqual(buffer.displayCursorOffset, 0)
        buffer.deleteBackward()
        XCTAssertEqual(buffer.displayText, "あいうえお")
        // 未確定テキストはカーソル位置に表示され、確定するとそこへ畳まれる
        buffer.moveCursor(1)
        buffer.setMarked("か")
        XCTAssertEqual(buffer.displayText, "あかいうえお")
        buffer.unmark()
        XCTAssertEqual(buffer.finalText(), "あかいうえお")
        XCTAssertEqual(buffer.displayCursorOffset, 2)
    }

    func testTextBufferMarkedFlow() {
        var buffer = TextBuffer()
        buffer.setMarked("にほんご")
        XCTAssertEqual(buffer.displayText, "にほんご")
        buffer.unmark()
        XCTAssertEqual(buffer.displayText, "にほんご")
        buffer.insert("、")
        buffer.setMarked("とうきょう")
        XCTAssertEqual(buffer.finalText(), "にほんご、とうきょう")
        buffer.deleteBackward()
        XCTAssertEqual(buffer.displayText, "にほんご、とうきょ")
        buffer.unmark()
        buffer.deleteBackward()
        XCTAssertEqual(buffer.displayText, "にほんご、とうき")
        XCTAssertFalse(buffer.isEmpty)
    }

    // MARK: - Batch L: Date/Time Variables in Phrases

    func testPhraseVariablesExpandAllPlaceholders() {
        var cal = Calendar(identifier: .gregorian)
        let tz = TimeZone(secondsFromGMT: 9 * 3600)! // JST
        cal.timeZone = tz

        // Single-digit month/day/hour/minute to verify zero-padding vs unpadded
        let date1 = cal.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 9, minute: 7))!
        XCTAssertEqual(PhraseVariables.expand("{yyyy/mm/dd}", date: date1, calendar: cal, timeZone: tz), "2026/01/05")
        XCTAssertEqual(PhraseVariables.expand("{yyyy-mm-dd}", date: date1, calendar: cal, timeZone: tz), "2026-01-05")
        XCTAssertEqual(PhraseVariables.expand("{yyyy年m月d日}", date: date1, calendar: cal, timeZone: tz), "2026年1月5日")
        XCTAssertEqual(PhraseVariables.expand("{mm/dd}", date: date1, calendar: cal, timeZone: tz), "01/05")
        XCTAssertEqual(PhraseVariables.expand("{HH:mm}", date: date1, calendar: cal, timeZone: tz), "09:07")

        // Double-digit 24-hour date/time
        let date2 = cal.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 13, minute: 15))!
        XCTAssertEqual(PhraseVariables.expand("{yyyy/mm/dd}", date: date2, calendar: cal, timeZone: tz), "2026/12/24")
        XCTAssertEqual(PhraseVariables.expand("{yyyy-mm-dd}", date: date2, calendar: cal, timeZone: tz), "2026-12-24")
        XCTAssertEqual(PhraseVariables.expand("{yyyy年m月d日}", date: date2, calendar: cal, timeZone: tz), "2026年12月24日")
        XCTAssertEqual(PhraseVariables.expand("{mm/dd}", date: date2, calendar: cal, timeZone: tz), "12/24")
        XCTAssertEqual(PhraseVariables.expand("{HH:mm}", date: date2, calendar: cal, timeZone: tz), "13:15")
    }

    func testPhraseVariablesMultipleRepeatedUnknownAndVerbatim() {
        var cal = Calendar(identifier: .gregorian)
        let tz = TimeZone(secondsFromGMT: 9 * 3600)!
        cal.timeZone = tz
        let date = cal.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 13, minute: 15))!

        // Multiple & repeated placeholders
        let multi = "日報 {yyyy/mm/dd} ({mm/dd} {HH:mm}〜{HH:mm})"
        XCTAssertEqual(
            PhraseVariables.expand(multi, date: date, calendar: cal, timeZone: tz),
            "日報 2026/12/24 (12/24 13:15〜13:15)"
        )

        // Unknown braces stay verbatim
        let unknown = "{unknown} {YYYY} {} {yyyy/mm/dd}"
        XCTAssertEqual(
            PhraseVariables.expand(unknown, date: date, calendar: cal, timeZone: tz),
            "{unknown} {YYYY} {} 2026/12/24"
        )

        // Phrase without placeholders is byte-identical
        let plain = "よろしくお願いします。\n確認しました。"
        XCTAssertEqual(PhraseVariables.expand(plain, date: date, calendar: cal, timeZone: tz), plain)

        // Stored phrase retains placeholder verbatim after expansion
        let store = PhraseStore(defaults: defaults)
        XCTAssertTrue(store.phrases.contains("{yyyy/mm/dd}"), "Default seed must include {yyyy/mm/dd}")
        let expanded = PhraseVariables.expand(store.phrases[0], date: date, calendar: cal, timeZone: tz)
        XCTAssertEqual(expanded, "2026/12/24")
        XCTAssertEqual(store.phrases[0], "{yyyy/mm/dd}", "Stored phrase must retain placeholder verbatim")
    }
}
