import XCTest
import KanaKanjiConverterModuleWithDefaultDictionary
@testable import KeyboardConversion
@testable import PhraseStore

final class LiveConversionTests: XCTestCase {

    // MARK: 1. Tail extraction

    func testTailExtraction() {
        // No tail (complete kana)
        XCTAssertEqual(LiveConversion.splitTail("きょう"), LiveConversion.Split(prefix: "きょう", tail: ""))
        // Trailing single 'n'
        XCTAssertEqual(LiveConversion.splitTail("かんn"), LiveConversion.Split(prefix: "かん", tail: "n"))
        // Multi-letter tail ("ky", "sh")
        XCTAssertEqual(LiveConversion.splitTail("きょうky"), LiveConversion.Split(prefix: "きょう", tail: "ky"))
        XCTAssertEqual(LiveConversion.splitTail("あsh"), LiveConversion.Split(prefix: "あ", tail: "sh"))
        // All-tail input (no kana prefix yet)
        XCTAssertEqual(LiveConversion.splitTail("k"), LiveConversion.Split(prefix: "", tail: "k"))
        XCTAssertEqual(LiveConversion.splitTail("ky"), LiveConversion.Split(prefix: "", tail: "ky"))
        // Flick / direct kana (no tail, incl. prolonged sound mark)
        XCTAssertEqual(LiveConversion.splitTail("らーめん"), LiveConversion.Split(prefix: "らーめん", tail: ""))
        // Empty
        XCTAssertEqual(LiveConversion.splitTail(""), LiveConversion.Split(prefix: "", tail: ""))
    }

    // MARK: 2. Display composition

    func testDisplayComposition() {
        // Tail empty -> uses pipeline top
        let noTail = LiveConversion.splitTail("きょう")
        XCTAssertEqual(
            LiveConversion.composeDisplay(split: noTail, pipelineTop: "今日", prefixTop: nil),
            LiveConversion.DisplayResult(convertedPart: "今日", displayText: "今日")
        )
        // Tail empty with empty/nil pipeline -> nil (caller holds previous display or falls back to kana)
        XCTAssertNil(LiveConversion.composeDisplay(split: noTail, pipelineTop: nil, prefixTop: nil))
        XCTAssertNil(LiveConversion.composeDisplay(split: noTail, pipelineTop: "", prefixTop: nil))

        // Tail non-empty -> prefixTop + tail
        let withTail = LiveConversion.splitTail("きょうk")
        XCTAssertEqual(
            LiveConversion.composeDisplay(split: withTail, pipelineTop: "今日k", prefixTop: "今日"),
            LiveConversion.DisplayResult(convertedPart: "今日", displayText: "今日k")
        )

        // Empty prefix -> tail only
        let allTail = LiveConversion.splitTail("ky")
        XCTAssertEqual(
            LiveConversion.composeDisplay(split: allTail, pipelineTop: nil, prefixTop: nil),
            LiveConversion.DisplayResult(convertedPart: "", displayText: "ky")
        )

        // Prefix conversion empty -> falls back to kana prefix + tail
        XCTAssertEqual(
            LiveConversion.composeDisplay(split: withTail, pipelineTop: nil, prefixTop: nil),
            LiveConversion.DisplayResult(convertedPart: "きょう", displayText: "きょうk")
        )
        XCTAssertEqual(
            LiveConversion.composeDisplay(split: withTail, pipelineTop: nil, prefixTop: ""),
            LiveConversion.DisplayResult(convertedPart: "きょう", displayText: "きょうk")
        )
    }

    // MARK: 3. Flicker state machine

    func testFlickerStateMachine() {
        var state = LiveDisplayState()

        // Step 1: 'k' -> all-tail shows "k" immediately
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "k"), "k")
        // Step 2: 'y' -> tail extends to "ky" immediately
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "ky"), "ky")
        // Step 3: 'o' -> syllable completes ("きょ"): keeps "ky" until conversion result arrives (no flash to "きょ")
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "きょ"), "ky")
        // Result arrives for "きょ" -> replaces in one step to "挙"
        XCTAssertEqual(state.onConversionResult(convertTarget: "きょ", pipelineTop: "挙", prefixTop: nil), "挙")

        // Step 4: 'u' -> "きょう" completes: keeps "挙" until result arrives (never flashes "きょう")
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "きょう"), "挙")
        // Result arrives -> "今日"
        XCTAssertEqual(state.onConversionResult(convertTarget: "きょう", pipelineTop: "今日", prefixTop: nil), "今日")

        // Step 5: 'k' -> tail extends from "" to "k" with unchanged prefix "きょう": synchronous update to "今日k"
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "きょうk"), "今日k")
        // Step 6: 'y' -> tail extends from "k" to "ky": synchronous update to "今日ky"
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "きょうky"), "今日ky")
        // Step 7: 'o' -> syllable completes ("きょうきょ"): holds "今日ky" until result arrives (no kana flash!)
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "きょうきょ"), "今日ky")
        // Result arrives -> replaces "今日ky" -> "京急" in one step
        XCTAssertEqual(state.onConversionResult(convertTarget: "きょうきょ", pipelineTop: "京急", prefixTop: nil), "京急")
    }

    func testFlickFirstCharUnconvertedThen1To2TransitionNeverFlashesKana() {
        var state = LiveDisplayState()
        // 1 kana ("あ"): stays unconverted even when conversion result ("亜") arrives (K2)
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "あ"), "あ")
        XCTAssertEqual(state.onConversionResult(convertTarget: "あ", pipelineTop: "亜", prefixTop: nil), "あ")
        // 1 -> 2 kana ("あめ"): holds "あ" until result arrives (no flash to "あめ")
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "あめ"), "あ")
        // Result arrives -> jumps directly "あ" -> "雨" in one step
        XCTAssertEqual(state.onConversionResult(convertTarget: "あめ", pipelineTop: "雨", prefixTop: nil), "雨")
        // 2 -> 3 kana ("あめふ"): holds "雨" until result arrives (no flash back to kana)
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "あめふ"), "雨")
        XCTAssertEqual(state.onConversionResult(convertTarget: "あめふ", pipelineTop: "雨降", prefixTop: nil), "雨降")
    }

    func testFirstCharacterUnconvertedDisplayAndCommit() {
        // 1 kana with no tail: unconverted regardless of pipelineTop
        let oneKana = LiveConversion.splitTail("あ")
        XCTAssertEqual(
            LiveConversion.composeDisplay(split: oneKana, pipelineTop: "亜", prefixTop: nil),
            LiveConversion.DisplayResult(convertedPart: "あ", displayText: "あ")
        )
        // 1 kana with tail: unconverted regardless of prefixTop
        let oneKanaTail = LiveConversion.splitTail("あk")
        XCTAssertEqual(
            LiveConversion.composeDisplay(split: oneKanaTail, pipelineTop: "亜k", prefixTop: "亜"),
            LiveConversion.DisplayResult(convertedPart: "あ", displayText: "あk")
        )
        // 2 kana live-converts as before
        let twoKana = LiveConversion.splitTail("あめ")
        XCTAssertEqual(
            LiveConversion.composeDisplay(split: twoKana, pipelineTop: "雨", prefixTop: nil),
            LiveConversion.DisplayResult(convertedPart: "雨", displayText: "雨")
        )

        // QWERTY 1 -> 2 transition ("あ" -> "あm" -> "あめ") holds "あm" without flashing "あめ"
        var qwerty = LiveDisplayState()
        XCTAssertEqual(qwerty.onCompositionChanged(convertTarget: "a"), "a")
        XCTAssertEqual(qwerty.onCompositionChanged(convertTarget: "あ"), "あ")
        XCTAssertEqual(qwerty.onConversionResult(convertTarget: "あ", pipelineTop: "亜", prefixTop: nil), "あ")
        XCTAssertEqual(qwerty.onCompositionChanged(convertTarget: "あm"), "あm")
        XCTAssertEqual(qwerty.onCompositionChanged(convertTarget: "あめ"), "あm")
        XCTAssertEqual(qwerty.onConversionResult(convertTarget: "あめ", pipelineTop: "雨", prefixTop: nil), "雨")

        // Enter on 1 kana commits kana with learnEligible == false
        var state = LiveDisplayState()
        _ = state.onCompositionChanged(convertTarget: "あ")
        _ = state.onConversionResult(convertTarget: "あ", pipelineTop: "亜", prefixTop: nil)
        XCTAssertEqual(
            LiveConversion.resolveCommit(
                convertTarget: "あ",
                conversionReady: true,
                pipelineTop: "亜",
                liveState: state
            ),
            LiveConversion.CommitResolution(text: "あ", learnEligible: false)
        )

        // Enter on 1 kana + trailing 'n' resolves n -> ん with learnEligible == false
        _ = state.onCompositionChanged(convertTarget: "あn")
        XCTAssertEqual(
            LiveConversion.resolveCommit(
                convertTarget: "あn",
                conversionReady: true,
                pipelineTop: "亜n",
                liveState: state
            ),
            LiveConversion.CommitResolution(text: "あん", learnEligible: false)
        )

        // Enter on 1 kana + other tail commits kana + tail with learnEligible == false
        _ = state.onCompositionChanged(convertTarget: "あk")
        XCTAssertEqual(
            LiveConversion.resolveCommit(
                convertTarget: "あk",
                conversionReady: true,
                pipelineTop: "亜k",
                liveState: state
            ),
            LiveConversion.CommitResolution(text: "あk", learnEligible: false)
        )
    }

    // MARK: 4. Commit text resolution

    func testCommitResolution() {
        // Case A: Tail empty, conversion ready -> commits pipeline top with learnEligible = true
        var state = LiveDisplayState()
        state.onConversionResult(convertTarget: "きょう", pipelineTop: "今日", prefixTop: nil)
        XCTAssertEqual(
            LiveConversion.resolveCommit(
                convertTarget: "きょう",
                conversionReady: true,
                pipelineTop: "今日",
                liveState: state
            ),
            LiveConversion.CommitResolution(text: "今日", learnEligible: true)
        )

        // Case B: Trailing 'n' tail -> resolves to ん, learnEligible = false
        state.onCompositionChanged(convertTarget: "きょうn")
        state.onConversionResult(convertTarget: "きょうn", pipelineTop: "今日n", prefixTop: "今日")
        XCTAssertEqual(
            LiveConversion.resolveCommit(
                convertTarget: "きょうn",
                conversionReady: true,
                pipelineTop: "今日n",
                liveState: state
            ),
            LiveConversion.CommitResolution(text: "今日ん", learnEligible: false)
        )

        // Case C: Other tail ("ky") -> commits as-is, learnEligible = false
        var stateKy = LiveDisplayState()
        stateKy.onConversionResult(convertTarget: "きょう", pipelineTop: "今日", prefixTop: nil)
        stateKy.onCompositionChanged(convertTarget: "きょうky")
        stateKy.onConversionResult(convertTarget: "きょうky", pipelineTop: "今日ky", prefixTop: "今日")
        XCTAssertEqual(
            LiveConversion.resolveCommit(
                convertTarget: "きょうky",
                conversionReady: true,
                pipelineTop: "今日ky",
                liveState: stateKy
            ),
            LiveConversion.CommitResolution(text: "今日ky", learnEligible: false)
        )

        // Case D: Enter during conversion wait (conversionReady == false) -> commits displayed live string,
        // does NOT fall back to raw kana, and learnEligible = false
        var waitState = LiveDisplayState()
        waitState.onConversionResult(convertTarget: "きょう", pipelineTop: "今日", prefixTop: nil)
        // Next syllable typed ("きょうは") — conversion not yet arrived, display still "今日"
        _ = waitState.onCompositionChanged(convertTarget: "きょうは")
        XCTAssertEqual(
            LiveConversion.resolveCommit(
                convertTarget: "きょうは",
                conversionReady: false,
                pipelineTop: "今日",
                liveState: waitState
            ),
            LiveConversion.CommitResolution(text: "今日", learnEligible: false)
        )

        // Case E: Enter during conversion wait after synchronous 'n' tail append -> resolves trailing 'n' to ん
        var waitN = LiveDisplayState()
        waitN.onConversionResult(convertTarget: "きょう", pipelineTop: "今日", prefixTop: nil)
        _ = waitN.onCompositionChanged(convertTarget: "きょうn")
        XCTAssertEqual(
            LiveConversion.resolveCommit(
                convertTarget: "きょうn",
                conversionReady: false,
                pipelineTop: nil,
                liveState: waitN
            ),
            LiveConversion.CommitResolution(text: "今日ん", learnEligible: false)
        )
    }

    // MARK: 5. Punctuation auto-commit decision

    func testPunctuationAutoCommit() {
        for punct in ["、", "。", "！", "？"] {
            XCTAssertTrue(LiveConversion.shouldAutoCommitPunctuation(punct, liveActive: true), "Expected auto-commit for \(punct)")
            XCTAssertFalse(LiveConversion.shouldAutoCommitPunctuation(punct, liveActive: false), "Must not auto-commit when live OFF for \(punct)")
        }
        // Other symbols/brackets must NOT auto-commit
        for other in ["（", "）", "「", "」", "・", "ー", "＠", "1", "a", ",", ".", "!", "?"] {
            XCTAssertFalse(LiveConversion.shouldAutoCommitPunctuation(other, liveActive: true), "Must not auto-commit for \(other)")
        }
    }

    // MARK: 6. Live activation predicate

    func testActivationPredicate() {
        // All conditions met -> active
        XCTAssertTrue(LiveConversion.isActive(
            settingEnabled: true, premiumEnabled: true, isJapanese: true,
            compositionEmpty: false, hasSelection: false, cursorAtEnd: true,
            isCapturing: false, englishWordMode: false
        ))
        // Setting OFF
        XCTAssertFalse(LiveConversion.isActive(
            settingEnabled: false, premiumEnabled: true, isJapanese: true,
            compositionEmpty: false, hasSelection: false, cursorAtEnd: true,
            isCapturing: false, englishWordMode: false
        ))
        // Expired (D1)
        XCTAssertFalse(LiveConversion.isActive(
            settingEnabled: true, premiumEnabled: false, isJapanese: true,
            compositionEmpty: false, hasSelection: false, cursorAtEnd: true,
            isCapturing: false, englishWordMode: false
        ))
        // English surface
        XCTAssertFalse(LiveConversion.isActive(
            settingEnabled: true, premiumEnabled: true, isJapanese: false,
            compositionEmpty: false, hasSelection: false, cursorAtEnd: true,
            isCapturing: false, englishWordMode: false
        ))
        // Empty composition
        XCTAssertFalse(LiveConversion.isActive(
            settingEnabled: true, premiumEnabled: true, isJapanese: true,
            compositionEmpty: true, hasSelection: false, cursorAtEnd: true,
            isCapturing: false, englishWordMode: false
        ))
        // Explicit selection present (Space focused a candidate)
        XCTAssertFalse(LiveConversion.isActive(
            settingEnabled: true, premiumEnabled: true, isJapanese: true,
            compositionEmpty: false, hasSelection: true, cursorAtEnd: true,
            isCapturing: false, englishWordMode: false
        ))
        // Interior caret (cursor moved left into composition)
        XCTAssertFalse(LiveConversion.isActive(
            settingEnabled: true, premiumEnabled: true, isJapanese: true,
            compositionEmpty: false, hasSelection: false, cursorAtEnd: false,
            isCapturing: false, englishWordMode: false
        ))
        // Capturing (phrase/user-dict registration panel)
        XCTAssertFalse(LiveConversion.isActive(
            settingEnabled: true, premiumEnabled: true, isJapanese: true,
            compositionEmpty: false, hasSelection: false, cursorAtEnd: true,
            isCapturing: true, englishWordMode: false
        ))
        // English word mode
        XCTAssertFalse(LiveConversion.isActive(
            settingEnabled: true, premiumEnabled: true, isJapanese: true,
            compositionEmpty: false, hasSelection: false, cursorAtEnd: true,
            isCapturing: false, englishWordMode: true
        ))
    }

    // MARK: 7. LayoutSettings persistence

    func testSettingsLegacyDecodeAndRoundTrip() throws {
        // Legacy JSON without liveConversion key decodes to false (D2)
        let legacyJSON = #"{"version":1,"keyHeight":0,"theme":2,"japanese":true,"flickMode":false,"flickGuideLetters":true,"customizationEnabled":false}"#
        let decoded = try JSONDecoder().decode(LayoutSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decoded.liveConversion)
        XCTAssertFalse(LayoutSettings.defaults.liveConversion)

        // Round-trip preserves true
        var enabled = LayoutSettings.defaults
        enabled.liveConversion = true
        let encoded = try JSONEncoder().encode(enabled)
        let roundTripped = try JSONDecoder().decode(LayoutSettings.self, from: encoded)
        XCTAssertTrue(roundTripped.liveConversion)
    }

    // MARK: 8. ConversionService prefixTopCandidate integration

    func testPrefixTopCandidateReturnsConversionAndDoesNotPolluteLearning() async {
        let service = ConversionService()
        let gen = ConversionGeneration.shared.next()
        let top = await service.prefixTopCandidate(for: "きょう", generation: gen, context: "")
        XCTAssertNotNil(top)
        XCTAssertFalse(top!.isEmpty)

        // Stale generation is discarded (returns nil)
        let newerGen = ConversionGeneration.shared.next()
        _ = await service.conversion(for: {
            var c = ComposingText()
            c.insertAtCursorPosition("あ", inputStyle: .direct)
            return c
        }(), generation: newerGen)
        let stale = await service.prefixTopCandidate(for: "きょう", generation: gen, context: "")
        XCTAssertNil(stale)
    }

    // MARK: 9. Batch K2 rerank cap for no-conversion candidates

    func testCappedOrderUnitTailAndRelativeOrder() {
        // Tail form: ライブヘンカn vs reading らいぶへんかn must be capped below rank 0
        let tailCandidates = ["ライブ変換n", "ライブ変かn", "ライブヘンカn", "らいぶへんかn"]
        let tailScores: [Float] = [-6.0, -7.0, -2.0, -3.0]
        let tailOrder = ConversionService.cappedOrder(
            candidates: tailCandidates,
            adjustedScores: tailScores,
            reading: "らいぶへんかn"
        )
        let tailResult = tailOrder.map { tailCandidates[$0] }
        XCTAssertEqual(tailResult.first, "ライブ変換n", "Rank-0 candidate must stay first")
        // Both capped candidates sit below rank 0, preserving relative pre-cap score order and above lower-scoring candidate
        XCTAssertEqual(tailResult, ["ライブ変換n", "ライブヘンカn", "らいぶへんかn", "ライブ変かn"])

        // Rank-0 katakana candidate (こーひー -> コーヒー) is untouched
        let coffeeCandidates = ["コーヒー", "珈琲", "こーひー"]
        let coffeeScores: [Float] = [-5.0, -6.0, -1.0]
        let coffeeOrder = ConversionService.cappedOrder(
            candidates: coffeeCandidates,
            adjustedScores: coffeeScores,
            reading: "こーひー"
        )
        let coffeeResult = coffeeOrder.map { coffeeCandidates[$0] }
        XCTAssertEqual(coffeeResult.first, "コーヒー", "Rank-0 katakana must remain first")
        XCTAssertEqual(coffeeResult, ["コーヒー", "こーひー", "珈琲"])
    }

    func testRerankCapOnV3AndV2PathsForKatakanaAndHiragana() async {
        let service = ConversionService()
        let reading = "らいぶへんかんのどうさは"
        let katakana = "ライブヘンカンノドウサハ"

        var comp = ComposingText()
        comp.insertAtCursorPosition(reading, inputStyle: .direct)

        // Baseline (no scorer override): get converter's own rank-0 candidate
        ConversionService.v3ScoreFunctionOverride = nil
        ConversionService.v2ScoreFunctionOverride = nil
        ConversionService.scorerOverride = nil
        ConversionService.contextScorerOverride = nil
        let baseline = await service.candidates(for: comp, generation: ConversionGeneration.shared.next()) ?? []
        guard let rank0 = baseline.first else {
            XCTFail("Expected non-empty baseline candidates")
            return
        }
        XCTAssertNotEqual(rank0, katakana)
        XCTAssertNotEqual(rank0, reading)

        // 1a. v3 path: scorer strongly favours full katakana transform
        ConversionService.v3ScoreFunctionOverride = { candidates, _ in
            candidates.map { $0 == katakana ? 100.0 : -6.0 }
        }
        defer {
            ConversionService.v3ScoreFunctionOverride = nil
            ConversionService.v2ScoreFunctionOverride = nil
        }
        let v3Katakana = await service.candidates(for: comp, generation: ConversionGeneration.shared.next()) ?? []
        XCTAssertEqual(v3Katakana.first, rank0, "v3: rank-0 candidate must stay first when katakana is scored highest")
        if let kataIdx = v3Katakana.firstIndex(of: katakana) {
            XCTAssertGreaterThan(kataIdx, 0, "v3: katakana must be demoted below rank 0")
        }

        // 1b. v3 path: scorer strongly favours hiragana reading
        ConversionService.v3ScoreFunctionOverride = { candidates, _ in
            candidates.map { $0 == reading ? 100.0 : -6.0 }
        }
        let v3Hiragana = await service.candidates(for: comp, generation: ConversionGeneration.shared.next()) ?? []
        XCTAssertEqual(v3Hiragana.first, rank0, "v3: rank-0 candidate must stay first when hiragana reading is scored highest")
        if let hiraIdx = v3Hiragana.firstIndex(of: reading) {
            XCTAssertGreaterThan(hiraIdx, 0, "v3: hiragana reading must be demoted below rank 0")
        }

        // 1c. v2 fallback path: scorer strongly favours katakana, then hiragana
        ConversionService.v3ScoreFunctionOverride = nil
        ConversionService.v2ScoreFunctionOverride = { candidates in
            candidates.map { $0 == katakana ? 100.0 : -6.0 }
        }
        let v2Katakana = await service.candidates(for: comp, generation: ConversionGeneration.shared.next()) ?? []
        XCTAssertEqual(v2Katakana.first, rank0, "v2: rank-0 candidate must stay first when katakana is scored highest")
        if let kataIdx = v2Katakana.firstIndex(of: katakana) {
            XCTAssertGreaterThan(kataIdx, 0, "v2: katakana must be demoted below rank 0")
        }

        ConversionService.v2ScoreFunctionOverride = { candidates in
            candidates.map { $0 == reading ? 100.0 : -6.0 }
        }
        let v2Hiragana = await service.candidates(for: comp, generation: ConversionGeneration.shared.next()) ?? []
        XCTAssertEqual(v2Hiragana.first, rank0, "v2: rank-0 candidate must stay first when hiragana reading is scored highest")
        if let hiraIdx = v2Hiragana.firstIndex(of: reading) {
            XCTAssertGreaterThan(hiraIdx, 0, "v2: hiragana reading must be demoted below rank 0")
        }

        // 1d. Prefix conversion path applies the same cap (both v3 and v2)
        ConversionService.v2ScoreFunctionOverride = nil
        ConversionService.v3ScoreFunctionOverride = { candidates, _ in
            candidates.map { $0 == katakana ? 100.0 : -6.0 }
        }
        let prefixTopV3 = await service.prefixTopCandidate(for: reading, generation: ConversionGeneration.shared.next())
        XCTAssertEqual(prefixTopV3, rank0, "Prefix conversion (v3) must apply the same no-conversion cap")

        ConversionService.v3ScoreFunctionOverride = nil
        ConversionService.v2ScoreFunctionOverride = { candidates in
            candidates.map { $0 == katakana ? 100.0 : -6.0 }
        }
        let prefixTopV2 = await service.prefixTopCandidate(for: reading, generation: ConversionGeneration.shared.next())
        XCTAssertEqual(prefixTopV2, rank0, "Prefix conversion (v2) must apply the same no-conversion cap")
    }

    func testRank0KatakanaPreservedUnderRerank() async {
        let service = ConversionService()
        var comp = ComposingText()
        comp.insertAtCursorPosition("こーひー", inputStyle: .direct)

        // v3 path: コーヒー is rank 0 and must remain first
        ConversionService.v3ScoreFunctionOverride = { candidates, _ in
            candidates.map { $0 == "コーヒー" ? -2.0 : -5.0 }
        }
        defer {
            ConversionService.v3ScoreFunctionOverride = nil
            ConversionService.v2ScoreFunctionOverride = nil
        }
        let v3Result = await service.candidates(for: comp, generation: ConversionGeneration.shared.next()) ?? []
        XCTAssertEqual(v3Result.first, "コーヒー", "v3: rank-0 katakana word こーひー -> コーヒー must stay first")

        // v2 path: コーヒー is rank 0 and must remain first
        ConversionService.v3ScoreFunctionOverride = nil
        ConversionService.v2ScoreFunctionOverride = { candidates in
            candidates.map { $0 == "コーヒー" ? -2.0 : -5.0 }
        }
        let v2Result = await service.candidates(for: comp, generation: ConversionGeneration.shared.next()) ?? []
        XCTAssertEqual(v2Result.first, "コーヒー", "v2: rank-0 katakana word こーひー -> コーヒー must stay first")
    }
}
