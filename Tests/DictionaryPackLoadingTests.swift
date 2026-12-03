import XCTest
@testable import PhraseStore

/// バッチA §1: 辞書パックの読み込み・パースを呼び出し元 (本番ではメイン
/// スレッド = 打鍵経路) から外す。background 方式の DictionaryPackLibrary は
/// 未読込のパックをその回の候補統合から外すだけで、ローダーの完了を待たない。
final class DictionaryPackLoadingTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "DictionaryPackLoadingTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    /// ローダーの呼び出し回数を数える (読み込みキューとテストスレッドの両方から触る)。
    private final class LoadLog: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [DictionaryPackID: Int] = [:]
        func record(_ id: DictionaryPackID) { lock.lock(); counts[id, default: 0] += 1; lock.unlock() }
        func count(_ id: DictionaryPackID) -> Int { lock.lock(); defer { lock.unlock() }; return counts[id] ?? 0 }
    }

    private static let industrialTSV = "めんとり\t面取り\nめんとりかこう\t面取り加工\nM3\tM3\n"
    private static let snsTSV = "りぷ\tリプ\n"

    func testUnloadedPackIsSkippedWithoutWaitingForLoader() {
        // ローダーをセマフォで止めた状態でも、候補の収集は即座に返る
        // (止まったパックは外れる)。
        let gate = DispatchSemaphore(value: 0)
        let log = LoadLog()
        let library = DictionaryPackLibrary(loading: .background) { id in
            log.record(id)
            if id == .industrial { gate.wait() }
            switch id {
            case .industrial: return DictionaryPackData.parse(Data(Self.industrialTSV.utf8))
            case .sns: return DictionaryPackData.parse(Data(Self.snsTSV.utf8))
            default: return DictionaryPackData()
            }
        }
        let store = DictionaryPackStore(defaults: defaults)  // 既定: 工業 + SNS
        let started = Date()
        XCTAssertEqual(library.appendedSurfaces(forKana: "めんとり", store: store), [])
        XCTAssertEqual(library.predictedSurfaces(forKana: "めんと", store: store), [])
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5, "ローダーの完了を待っている")
        XCTAssertFalse(library.isLoaded(.industrial))
        // 読めたら次回から使われる。
        gate.signal()
        library.waitForPendingLoads()
        XCTAssertTrue(library.isLoaded(.industrial))
        XCTAssertEqual(library.appendedSurfaces(forKana: "めんとり", store: store), ["面取り"])
        XCTAssertEqual(library.predictedSurfaces(forKana: "めんと", store: store), ["面取り", "面取り加工"])
        // 二重に読み込まない。
        XCTAssertEqual(log.count(.industrial), 1)
    }

    func testMergeWithMissingPackKeepsExistingOrder() {
        // 読み込み中のパックが外れても、読み込み済みパックの統合と順序は従来どおり。
        let gate = DispatchSemaphore(value: 0)
        let library = DictionaryPackLibrary(loading: .background) { id in
            if id == .industrial { gate.wait() }
            switch id {
            case .industrial: return DictionaryPackData.parse(Data("りぷ\tリプ用治具\n".utf8))
            case .sns: return DictionaryPackData.parse(Data(Self.snsTSV.utf8))
            default: return DictionaryPackData()
            }
        }
        let store = DictionaryPackStore(defaults: defaults)
        library.prefetch(store: store)
        // SNS は工業の後ろに並ぶ (直列キュー) ので、工業を止めている間は SNS も未読込。
        XCTAssertEqual(library.pinnedSurfaces(forKana: "りぷ", store: store), [])
        gate.signal()
        library.waitForPendingLoads()
        let pinned = library.pinnedSurfaces(forKana: "りぷ", store: store)
        let appended = library.appendedSurfaces(forKana: "りぷ", store: store)
        XCTAssertEqual(DictionaryPackLibrary.mergingPacks(into: ["変換A", "変換B"], pinned: pinned, appended: appended),
                       ["リプ", "変換A", "リプ用治具", "変換B"])
    }

    func testPrefetchLoadsOnlyEnabledPacks() {
        let log = LoadLog()
        let library = DictionaryPackLibrary(loading: .background) { id in
            log.record(id)
            return DictionaryPackData()
        }
        let store = DictionaryPackStore(defaults: defaults)
        store.setEnabled(.anime, true)
        store.setEnabled(.industrial, false)
        library.prefetch(store: store)
        library.waitForPendingLoads()
        XCTAssertEqual(log.count(.anime), 1)
        XCTAssertEqual(log.count(.sns), 1)
        XCTAssertEqual(log.count(.industrial), 0)
        XCTAssertEqual(log.count(.company), 0)
        // 有効なパックが1つも無ければ何も読まない。
        let emptyLog = LoadLog()
        let idle = DictionaryPackLibrary(loading: .background) { id in emptyLog.record(id); return DictionaryPackData() }
        for id in DictionaryPackID.allCases { store.setEnabled(id, false) }
        idle.prefetch(store: store)
        idle.waitForPendingLoads()
        for id in DictionaryPackID.allCases { XCTAssertEqual(emptyLog.count(id), 0) }
    }

    func testPatternCompletionsSkipPacksWithoutPatterns() {
        // 英字入力のパターン補完は、英数字パターンを持たないパックのローダーを呼ばない。
        let log = LoadLog()
        let library = DictionaryPackLibrary { id in
            log.record(id)
            return id == .industrial ? DictionaryPackData.parse(Data(Self.industrialTSV.utf8)) : DictionaryPackData()
        }
        let store = DictionaryPackStore(defaults: defaults)
        for id in DictionaryPackID.allCases { store.setEnabled(id, true) }
        XCTAssertEqual(library.patternCompletions(forTyped: "m", store: store), [])  // 1文字では引かない
        XCTAssertEqual(log.count(.industrial), 0)
        XCTAssertEqual(library.patternCompletions(forTyped: "m3", store: store), ["M3"])
        XCTAssertEqual(library.patternCompletions(forTyped: "M3", store: store), [])  // 入力そのものは返さない
        _ = library.patternCompletions(forTyped: "mx", store: store)
        for id in DictionaryPackID.allCases {
            XCTAssertEqual(log.count(id), id.hasPatternEntries ? 1 : 0, "\(id)")
        }
    }

    func testPatternCompletionsDoNotBlockOnUnloadedPacks() {
        let gate = DispatchSemaphore(value: 0)
        let library = DictionaryPackLibrary(loading: .background) { id in
            if id == .industrial { gate.wait() }
            return id == .industrial ? DictionaryPackData.parse(Data("M3\tM3\nM30\tM30\n".utf8)) : DictionaryPackData()
        }
        let store = DictionaryPackStore(defaults: defaults)
        XCTAssertEqual(library.patternCompletions(forTyped: "m3", store: store), [])
        gate.signal()
        library.waitForPendingLoads()
        XCTAssertEqual(library.patternCompletions(forTyped: "m3", store: store), ["M3", "M30"])
    }

    func testFailedLoadIsSilentAndNotRetried() {
        // ファイル欠損・破損: ローダーは空のデータを返す (loadBundled と同じ)。
        // 候補から外れるだけで、再試行もしない。
        let log = LoadLog()
        let library = DictionaryPackLibrary(loading: .background) { id in
            log.record(id)
            return DictionaryPackData.parse(Data([0xFF, 0xFE, 0x00]))
        }
        let store = DictionaryPackStore(defaults: defaults)
        for _ in 0..<3 {
            XCTAssertEqual(library.surfaces(forKana: "めんとり", store: store), [])
            library.waitForPendingLoads()
        }
        XCTAssertEqual(log.count(.industrial), 1)
        XCTAssertEqual(log.count(.sns), 1)
        // 実際の欠損ファイルも無音で空になる。
        XCTAssertTrue(DictionaryPackData.parse(Data()).sortedReadings.isEmpty)
    }

    func testHasPatternEntriesMatchesBundledTSV() throws {
        // hasPatternEntries は同梱 TSV に英数字パターンの行があるかと一致すること
        // (パック再生成でずれたら、英字補完からそのパックが漏れるか、日本語専用
        // パックを英字の打鍵で読み込むことになる)。
        let keyboardDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../Keyboard")
        for id in DictionaryPackID.allCases {
            let url = keyboardDir.appendingPathComponent(id.resourceName + ".tsv")
            let pack = DictionaryPackData.parse(try Data(contentsOf: url))
            XCTAssertEqual(!pack.patterns.isEmpty, id.hasPatternEntries, "\(id) の hasPatternEntries が TSV と食い違う")
        }
    }
}
