import XCTest
import Darwin
import KanaKanjiConverterModuleWithDefaultDictionary
@testable import KeyboardConversion
@testable import PhraseStore

/// バッチO: 標準地名辞書 (`Keyboard/dictionary_place.tsv`) の機能・整合・性能テスト。
final class PlaceDictionaryTests: XCTestCase {
    private var placeURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../Keyboard/dictionary_place.tsv")
    }

    private func makeLibraryWithPlace(loading: DictionaryPackLoading = .synchronous) -> DictionaryPackLibrary {
        let url = placeURL
        return DictionaryPackLibrary(
            loading: loading,
            loader: { _ in DictionaryPackData() },
            placeLoader: { StandardPlaceDictionary.load(from: url) }
        )
    }

    private func physFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    // MARK: - 機能テスト

    func testOozoneConvertsToOozoneKanji() {
        let dict = StandardPlaceDictionary.load(from: placeURL)
        XCTAssertFalse(dict.isEmpty)
        XCTAssertTrue(dict.surfaces(forKana: "おおぞね").contains("大曽根"),
                      "おおぞね → 大曽根 が標準地名辞書から引けること")
        XCTAssertTrue(dict.surfaces(forKana: "なごや").contains("名古屋"))
        XCTAssertTrue(dict.surfaces(forKana: "なごやしきたく").contains("名古屋市北区"))
    }

    func testAlwaysActiveWithoutPaidPacksAndNotInSettingsPacks() {
        // 設定トグル用 DictionaryPackID に地名は含まれない。
        XCTAssertFalse(DictionaryPackID.allCases.map(\.resourceName).contains("dictionary_place"))

        // 全有料パック OFF (enabled = []) でも標準地名辞書は常時有効。
        let library = makeLibraryWithPlace()
        let stdExtras = library.extras(forKana: "おおぞね", enabled: [], mode: .standard)
        XCTAssertEqual(stdExtras.pinned, [])
        XCTAssertTrue(stdExtras.appended.contains("大曽根"))

        let merged = DictionaryPackLibrary.mergingPacks(
            into: ["大曽根以外の先頭候補", "おおぞね"],
            pinned: stdExtras.pinned,
            appended: stdExtras.appended
        )
        XCTAssertTrue(merged.contains("大曽根"))
        XCTAssertEqual(merged[1], "大曽根", "既存パック候補と同経路で先頭候補直後に入る")

        // 話し言葉モードでも有効だが、ブースト対象 (pinned / colloquialBoostSurfaces) には入らない。
        let colExtras = library.extras(forKana: "おおぞね", enabled: [], mode: .colloquial)
        XCTAssertEqual(colExtras.pinned, [], "地名は話し言葉ブースト対象外 (pinned に入れない)")
        XCTAssertTrue(colExtras.appended.contains("大曽根"))
        XCTAssertTrue(library.colloquialBoostSurfaces(forKana: "おおぞね", enabled: Set(DictionaryPackID.allCases)).isEmpty)
    }

    func testPrefixPredictionsRespectLimitAndExcludeExact() {
        let library = makeLibraryWithPlace()
        let extras = library.extras(forKana: "おおぞね", enabled: [], mode: .standard)
        XCTAssertLessThanOrEqual(extras.predicted.count, 10)
        XCTAssertFalse(extras.predicted.contains("大曽根"), "完全一致は予測から除外する")
        // 3文字以上での前方一致
        let pred = library.extras(forKana: "なごや", enabled: [], mode: .standard).predicted
        XCTAssertFalse(pred.isEmpty)
        XCTAssertLessThanOrEqual(pred.count, 10)
        XCTAssertFalse(pred.contains("名古屋"))
    }

    func testBackgroundPrefetchStandardLoadsWithoutBlocking() {
        let library = makeLibraryWithPlace(loading: .background)
        library.prefetchStandard()
        library.waitForPendingLoads()
        let extras = library.extras(forKana: "おおぞね", enabled: [], mode: .standard)
        XCTAssertTrue(extras.appended.contains("大曽根"))
    }

    func testEndToEndConversionIncludesOozone() async {
        let library = makeLibraryWithPlace()
        let service = ConversionService()
        var c = ComposingText()
        c.insertAtCursorPosition("おおぞね", inputStyle: .direct)
        let base = await service.candidates(for: c, generation: 1) ?? []
        let extras = library.extras(forKana: "おおぞね", enabled: [], mode: .standard)
        let merged = DictionaryPackLibrary.mergingPacks(
            into: base, pinned: extras.pinned, appended: extras.appended
        )
        XCTAssertTrue(merged.contains("大曽根"), "変換結果に 大曽根 が含まれること: \(merged)")
    }

    // MARK: - データ整合・性能ベンチマーク

    func testPlaceTSVIsUTF8Sorted() throws {
        let data = try Data(contentsOf: placeURL)
        data.withUnsafeBytes { raw in
            let buf = raw.bindMemory(to: UInt8.self)
            var prevStart = 0
            var prevEnd = 0
            var hasPrev = false
            var pos = 0
            var lineCount = 0
            while pos < buf.count {
                var i = pos
                var tab = -1
                while i < buf.count && buf[i] != 0x0A {
                    if tab < 0 && buf[i] == 0x09 { tab = i }
                    i += 1
                }
                if tab > pos {
                    lineCount += 1
                    if hasPrev {
                        let m = min(prevEnd - prevStart, tab - pos)
                        var cmp = 0
                        for k in 0..<m {
                            if buf[prevStart + k] != buf[pos + k] {
                                cmp = buf[prevStart + k] < buf[pos + k] ? -1 : 1
                                break
                            }
                        }
                        if cmp == 0 { cmp = (prevEnd - prevStart) - (tab - pos) }
                        XCTAssertLessThanOrEqual(cmp, 0, "dictionary_place.tsv は UTF-8 読み順ソート済みであること (line \(lineCount))")
                    }
                    prevStart = pos
                    prevEnd = tab
                    hasPrev = true
                }
                pos = (i < buf.count) ? (i + 1) : buf.count
            }
            XCTAssertGreaterThan(lineCount, 100_000)
        }
    }

    func testPlaceDictionaryPerformanceAndMemory() {
        // 1. ロード時間 (mmap) とメモリ増分
        let beforeMB = physFootprintMB()
        var loadTotalMs = 0.0
        for _ in 0..<30 {
            let t0 = ProcessInfo.processInfo.systemUptime
            let d = StandardPlaceDictionary.load(from: placeURL)
            loadTotalMs += (ProcessInfo.processInfo.systemUptime - t0) * 1000
            withExtendedLifetime(d) {}
        }
        let avgLoadMs = loadTotalMs / 30.0
        let dict = StandardPlaceDictionary.load(from: placeURL)
        let afterMB = physFootprintMB()

        // 2. 完全一致検索レイテンシ (ヒット + ミス)
        let exactSamples = [
            "おおぞね", "なごや", "なごやし", "しぶや", "しんじゅく", "よこはま",
            "さっぽろ", "ふくおか", "きょうと", "おおさか", "あい", "わっかない",
            "ひがしおおぞね", "みなとみらい", "にほんばし", "あきはばら",
            "ありがとう", "おはよう", "こんばんは", "そんざいしないちめい"
        ]
        for s in exactSamples { _ = dict.surfaces(forKana: s) }
        let exactReps = 200
        var exactHits = 0
        let t1 = ProcessInfo.processInfo.systemUptime
        for _ in 0..<exactReps {
            for s in exactSamples {
                exactHits += dict.surfaces(forKana: s).count
            }
        }
        let exactMs = (ProcessInfo.processInfo.systemUptime - t1) * 1000 / Double(exactReps * exactSamples.count)

        // 3. 前方一致検索レイテンシ (最悪ケース "ひがし" 2439件 を含む)
        let prefixSamples = [
            "おおぞ", "なごや", "ひがし", "みなみ", "しんじ", "よこは",
            "さっぽ", "ふくお", "きょう", "おおさ", "にしの", "あさひ"
        ]
        for p in prefixSamples { _ = dict.prefixSurfaces(forPrefix: p, limit: 10) }
        let prefixReps = 100
        var prefixCount = 0
        let t2 = ProcessInfo.processInfo.systemUptime
        for _ in 0..<prefixReps {
            for p in prefixSamples {
                prefixCount += dict.prefixSurfaces(forPrefix: p, limit: 10).count
            }
        }
        let prefixMs = (ProcessInfo.processInfo.systemUptime - t2) * 1000 / Double(prefixReps * prefixSamples.count)

        print("BENCH place loadMs=\(String(format: "%.3f", avgLoadMs)) fileBytes=\(dict.byteCount) footprintDeltaMB=\(String(format: "%.2f", afterMB - beforeMB))")
        print("BENCH place exactPerCallMs=\(String(format: "%.4f", exactMs)) exactHits=\(exactHits / exactReps)")
        print("BENCH place prefixPerCallMs=\(String(format: "%.4f", prefixMs)) avgResults=\(String(format: "%.2f", Double(prefixCount) / Double(prefixReps * prefixSamples.count)))")

        XCTAssertLessThan(avgLoadMs, 10.0, "mmap ロードが 10ms 未満であること")
        XCTAssertLessThan(exactMs, 0.2, "完全一致がサブミリ秒であること")
        XCTAssertLessThan(prefixMs, 2.0, "前方一致 (最悪ケース含む) が 2ms 未満であること")
    }
}
