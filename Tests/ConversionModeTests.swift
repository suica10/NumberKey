import XCTest
import KanaKanjiConverterModuleWithDefaultDictionary
@testable import KeyboardConversion
@testable import PhraseStore

final class ConversionModeTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "ConversionModeTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        ConversionService.primaryCandidatesOverride = nil
        ConversionService.v3ScoreFunctionOverride = nil
        ConversionService.v2ScoreFunctionOverride = nil
        ConversionService.scorerOverride = nil
        ConversionService.contextScorerOverride = nil
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    // MARK: - 1. モード永続化と双方向同期

    func testDefaultModeIsStandardAndLegacyJSONDecodesToStandard() throws {
        XCTAssertEqual(LayoutSettings.defaults.conversionMode, .standard)
        XCTAssertEqual(ConversionMode.standard.displayName, "標準")
        XCTAssertEqual(ConversionMode.colloquial.displayName, "話し言葉")
        XCTAssertEqual(ConversionMode.standard.toggled, .colloquial)
        XCTAssertEqual(ConversionMode.colloquial.toggled, .standard)

        // conversionMode キーを持たない旧設定 JSON は .standard としてデコードされる。
        let legacyJSON = #"{"version":1,"keyHeight":0,"theme":2,"japanese":true}"#
        let decoded = try JSONDecoder().decode(LayoutSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.conversionMode, .standard)
    }

    func testModePersistsAcrossRestartsAndSyncsBidirectionally() {
        let keyboardSettings = KeyboardSettings(defaults: defaults)
        let appSettings = KeyboardSettings(defaults: defaults)

        XCTAssertEqual(keyboardSettings.snapshot.conversionMode, .standard)
        XCTAssertEqual(appSettings.snapshot.conversionMode, .standard)

        // キーボード側で「話し言葉」へ切替 → アプリ側で読める
        var kbSnap = keyboardSettings.snapshot
        kbSnap.conversionMode = .colloquial
        keyboardSettings.apply(kbSnap)
        XCTAssertEqual(appSettings.snapshot.conversionMode, .colloquial)

        // 再起動相当の新インスタンスでも保持される
        let restarted = KeyboardSettings(defaults: defaults)
        XCTAssertEqual(restarted.snapshot.conversionMode, .colloquial)

        // アプリ側で「標準」へ戻す → キーボード側で読める
        var appSnap = appSettings.snapshot
        appSnap.conversionMode = .standard
        appSettings.apply(appSnap)
        XCTAssertEqual(keyboardSettings.snapshot.conversionMode, .standard)
    }

    // MARK: - 2. 集約パラメータと順位付け効果

    func testParametersDifferBetweenStandardAndColloquial() {
        let std = ConversionModeParameters.forMode(.standard)
        let col = ConversionModeParameters.forMode(.colloquial)

        XCTAssertEqual(std.joyoBonusScale, 1.0)
        XCTAssertEqual(std.joyoPenaltyScale, 1.0)
        XCTAssertTrue(std.capShortReadingNoConversion)
        XCTAssertFalse(std.prioritizeColloquialPacks)
        XCTAssertEqual(std.colloquialPackScoreBoost, 0.0)

        XCTAssertLessThan(col.joyoBonusScale, std.joyoBonusScale)
        XCTAssertLessThan(col.joyoPenaltyScale, std.joyoPenaltyScale)
        XCTAssertFalse(col.capShortReadingNoConversion)
        XCTAssertTrue(col.prioritizeColloquialPacks)
        XCTAssertGreaterThan(col.colloquialPackScoreBoost, 0.0)
    }

    func testColloquialWeakensJoyoWeightSoKatakanaCanWin() async {
        let service = ConversionService()
        // 「マジ」 (漢字なし, joyo=0) vs 「真面」 (常用漢字, standard joyo=+1.5, colloquial joyo=+0.75)
        // LM スコア差: マジ (-4.0) vs 真面 (-5.1)
        // 標準: 真面 = -5.1 + 1.5 - 0.0 = -3.6 > マジ = -4.0 + 0 - 0.5 = -4.5 → 真面が先頭
        // 話し言葉: 真面 = -5.1 + 0.75 - 0.0 = -4.35, マジ = -4.0 + 0 - 0.5 = -4.5 ...
        // 差が 1.0 のケース: 真面 (-5.2), マジ (-4.0)
        // 標準: 真面 = -5.2 + 1.5 = -3.7 > マジ = -4.0 - 0.5 = -4.5 → 真面
        // 話し言葉 (さらに非無変換): 漢字候補「真」(-5.6) vs カタカナ混じり「マヂ」(-4.0)
        // 標準: 真 = -5.6 + 1.5 = -4.1 > マヂ = -4.0 - 0.5 = -4.5 → 真
        // 話し言葉: 真 = -5.6 + 0.75 = -4.85 < マヂ = -4.0 - 0.5 = -4.5 → マヂ
        ConversionService.primaryCandidatesOverride = { _ in
            (candidates: ["真", "マヂ"], droppedCount: 0)
        }
        ConversionService.v3ScoreFunctionOverride = { candidates, _ in
            candidates.map { $0 == "真" ? Float(-5.6) : Float(-4.0) }
        }
        var comp = ComposingText()
        comp.insertAtCursorPosition("まじ", inputStyle: .direct)

        let stdResult = await service.conversion(for: comp, generation: 1, mode: .standard)
        XCTAssertEqual(stdResult?.candidates.first, "真")

        let colResult = await service.conversion(for: comp, generation: 2, mode: .colloquial)
        XCTAssertEqual(colResult?.candidates.first, "マヂ")
    }

    func testColloquialRelaxesShortNoConversionCapButKeepsK3LongCap() {
        // 短い読み (2文字): ランク1の無変換「マジ」のスコアがランク0「真」より高い場合
        let shortCandidates = ["真", "マジ"]
        let shortScores: [Float] = [-5.0, -4.0]
        let stdShort = ConversionService.cappedOrder(
            candidates: shortCandidates, adjustedScores: shortScores, reading: "まじ", capShortReading: true)
        XCTAssertEqual(shortCandidates[stdShort[0]], "真") // 標準: K2 キャップ維持

        let colShort = ConversionService.cappedOrder(
            candidates: shortCandidates, adjustedScores: shortScores, reading: "まじ", capShortReading: false)
        XCTAssertEqual(shortCandidates[colShort[0]], "マジ") // 話し言葉: 短文無変換の抑制を弱める

        // 長い読み (8文字以上): K3 ハードキャップは話し言葉モードでも必ず維持する
        let longReading = "あしたはあすのかぜ"
        let longCandidates = ["アシタハアスノカゼ", "明日は明日の風"]
        let longScores: [Float] = [-3.0, -6.0]
        let colLong = ConversionService.cappedOrder(
            candidates: longCandidates, adjustedScores: longScores, reading: longReading, capShortReading: false)
        XCTAssertEqual(longCandidates[colLong[0]], "明日は明日の風")
    }

    // MARK: - 3. SNSパック・話し言葉系パックの優先度

    func testSNSPackCandidateRanksHigherInColloquialModeThanStandardMode() async {
        // SNS パックに「リプ欄」が入っている状態で、変換候補の2番手に「リプ欄」があるケース。
        // 標準モードではリランクブースト無しで「利府欄」が1位、「リプ欄」が2位。
        // 話し言葉モードでは SNS パック候補「リプ欄」がブーストされて1位に上がる。
        let library = DictionaryPackLibrary { id in
            switch id {
            case .sns: return DictionaryPackData.parse(Data("りぷらん\tリプ欄\nりぷらんみ\tリプ欄見\n".utf8))
            default: return DictionaryPackData()
            }
        }
        let enabled: Set<DictionaryPackID> = [.sns]
        let boost = library.colloquialBoostSurfaces(forKana: "りぷらん", enabled: enabled)
        XCTAssertTrue(boost.contains("リプ欄"))

        let service = ConversionService()
        ConversionService.primaryCandidatesOverride = { _ in
            (candidates: ["利府欄", "リプ欄"], droppedCount: 0)
        }
        ConversionService.v3ScoreFunctionOverride = { candidates, _ in
            // ほぼ同点だがランクプライア (-0.5) により標準では 利府欄 が 1 位
            candidates.map { $0 == "利府欄" ? Float(-5.0) : Float(-4.9) }
        }
        var comp = ComposingText()
        comp.insertAtCursorPosition("りぷらん", inputStyle: .direct)

        let std = await service.conversion(for: comp, generation: 10, mode: .standard, boostedSurfaces: boost)
        let col = await service.conversion(for: comp, generation: 11, mode: .colloquial, boostedSurfaces: boost)

        let stdIndex = std?.candidates.firstIndex(of: "リプ欄")
        let colIndex = col?.candidates.firstIndex(of: "リプ欄")
        XCTAssertEqual(stdIndex, 1)
        XCTAssertEqual(colIndex, 0)
        XCTAssertLessThan(colIndex ?? Int.max, stdIndex ?? -1)
    }

    func testColloquialModePromotesEnabledColloquialPacksAndSNSPredictionsWithoutLoadingDisabledPacks() {
        var loadedPacks: Set<DictionaryPackID> = []
        let library = DictionaryPackLibrary { id in
            loadedPacks.insert(id)
            switch id {
            case .sns:
                return DictionaryPackData.parse(Data("おつかれ\tおつ\nおつかれさま\tおつかれさまです\n".utf8))
            case .oshikatsuCommon:
                return DictionaryPackData.parse(Data("おつかれ\tお疲れ様でした推し\n".utf8))
            case .industrial:
                return DictionaryPackData.parse(Data("おつかれ\t工業用語\n".utf8))
            case .anime:
                return DictionaryPackData.parse(Data("おつかれ\t未有効アニメ\n".utf8))
            default:
                return DictionaryPackData()
            }
        }
        // anime は OFF。OFF のパックは読み込まれないこと。
        let enabled: Set<DictionaryPackID> = [.sns, .oshikatsuCommon, .industrial]

        let stdExtras = library.extras(forKana: "おつかれ", enabled: enabled, mode: .standard)
        XCTAssertEqual(stdExtras.pinned, ["おつ"])
        XCTAssertTrue(stdExtras.appended.contains("お疲れ様でした推し"))
        XCTAssertFalse(stdExtras.predicted.contains("おつかれさまです")) // 標準: SNS は予測に出ない

        let colExtras = library.extras(forKana: "おつかれ", enabled: enabled, mode: .colloquial)
        XCTAssertEqual(colExtras.pinned, ["おつ", "お疲れ様でした推し"]) // 話し言葉: 推し活も先頭帯へ昇格
        XCTAssertEqual(colExtras.appended, ["工業用語"]) // 工業パックは昇格しない
        XCTAssertTrue(colExtras.predicted.contains("おつかれさまです")) // 話し言葉: SNS 前方一致も予測先頭へ
        XCTAssertFalse(loadedPacks.contains(.anime)) // OFF パックは未読込
    }
}
