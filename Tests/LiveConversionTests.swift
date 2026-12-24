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

    // MARK: 5. Punctuation handling matches live-OFF (no divergent auto-commit)

    func testPunctuationMatchesLiveOffBehaviour() async {
        // Live ON must NOT take a divergent auto-commit path on 、。！？ (matches live OFF).
        for punct in ["、", "。", "！", "？", "（", "）", "「", "」", "・", "ー", "＠", "1", "a", ",", ".", "!", "?"] {
            XCTAssertFalse(
                LiveConversion.shouldAutoCommitPunctuation(punct, liveActive: true),
                "Live ON must match live OFF (no auto-commit) for \(punct)"
            )
            XCTAssertFalse(
                LiveConversion.shouldAutoCommitPunctuation(punct, liveActive: false),
                "Live OFF must not auto-commit for \(punct)"
            )
        }

        // Device sequence: romaji composition + live conversion + 、 and 。
        // Punctuation must stay at the END of the composition/live display, never at the head.
        for punct in ["、", "。"] {
            let service = ConversionService()
            var composition = ComposingText()
            var liveState = LiveDisplayState()
            var lastCandidates: [String] = []

            for ch in "raibunyuuryokuhenkanttebenri" {
                composition.insertAtCursorPosition(String(ch), inputStyle: .roman2kana)
                _ = liveState.onCompositionChanged(convertTarget: composition.convertTarget)
                let gen = ConversionGeneration.shared.next()
                let res = await service.conversion(for: composition, generation: gen, context: "")
                lastCandidates = res?.candidates ?? []
                let split = LiveConversion.splitTail(composition.convertTarget)
                if !split.tail.isEmpty && !LiveConversion.isBelowConversionThreshold(split) {
                    let prefixTop = await service.prefixTopCandidate(for: split.prefix, generation: gen, context: "")
                    _ = liveState.onConversionResult(
                        convertTarget: composition.convertTarget,
                        pipelineTop: lastCandidates.first,
                        prefixTop: prefixTop
                    )
                } else {
                    _ = liveState.onConversionResult(
                        convertTarget: composition.convertTarget,
                        pipelineTop: lastCandidates.first,
                        prefixTop: nil
                    )
                }
            }

            // Type punctuation via the same .direct insertion path as live OFF
            composition.insertAtCursorPosition(punct, inputStyle: .direct)
            _ = liveState.onCompositionChanged(convertTarget: composition.convertTarget)
            let gen = ConversionGeneration.shared.next()
            let afterPunct = await service.conversion(for: composition, generation: gen, context: "")
            let punctCandidates = afterPunct?.candidates ?? []
            let displayAfterPunct = liveState.onConversionResult(
                convertTarget: composition.convertTarget,
                pipelineTop: punctCandidates.first,
                prefixTop: nil
            )

            // Composition remains active, caret is at end, and punctuation is at the END (never at head)
            XCTAssertFalse(composition.isEmpty, "Composition must remain open just like live OFF")
            XCTAssertEqual(composition.convertTargetCursorPosition, composition.convertTarget.count)
            XCTAssertTrue(composition.convertTarget.hasSuffix(punct), "Composition reading must end with \(punct)")
            XCTAssertFalse(displayAfterPunct.hasPrefix(punct), "Live display must NOT have \(punct) at head; got \(displayAfterPunct)")
            XCTAssertTrue(displayAfterPunct.hasSuffix(punct), "Live display must end with \(punct); got \(displayAfterPunct)")

            // Enter commits the full live display including trailing punctuation
            let committed = LiveConversion.resolveCommit(
                convertTarget: composition.convertTarget,
                conversionReady: true,
                pipelineTop: punctCandidates.first,
                liveState: liveState
            )
            XCTAssertTrue(committed.text.hasSuffix(punct), "Committed text must end with \(punct); got \(committed.text)")
            XCTAssertFalse(committed.text.hasPrefix(punct), "Committed text must NOT start with \(punct); got \(committed.text)")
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

    // MARK: 10. Batch K3 long-reading cap, boundary, history guard, and learning reset

    func testLongReadingCapEvenAtRank0AndNoConvertedFallback() {
        // 1. Reading length >= 8 with katakana at converter rank 0 -> converted candidate first
        let longReading = "あしたはあすのかぜ" // 9 non-ASCII chars
        let candsKata0 = ["アシタハアスノカゼ", "明日は明日の風", "あしたはあすのかぜ", "明日は明日の風邪"]
        let scoresKata0: [Float] = [-4.0, -6.0, -4.5, -6.5]
        let orderKata0 = ConversionService.cappedOrder(
            candidates: candsKata0,
            adjustedScores: scoresKata0,
            reading: longReading
        )
        let resKata0 = orderKata0.map { candsKata0[$0] }
        XCTAssertEqual(resKata0.first, "明日は明日の風", "Converted candidate must beat rank-0 katakana for length >= 8")
        // Capped no-conversion candidates keep relative order below best converted candidate
        XCTAssertEqual(resKata0, ["明日は明日の風", "アシタハアスノカゼ", "あしたはあすのかぜ", "明日は明日の風邪"])

        // Same for hiragana reading at converter rank 0
        let candsHira0 = ["あしたはあすのかぜ", "明日は明日の風", "アシタハアスノカゼ"]
        let scoresHira0: [Float] = [-3.0, -6.0, -4.0]
        let resHira0 = ConversionService.cappedOrder(
            candidates: candsHira0,
            adjustedScores: scoresHira0,
            reading: longReading
        ).map { candsHira0[$0] }
        XCTAssertEqual(resHira0.first, "明日は明日の風", "Converted candidate must beat rank-0 hiragana for length >= 8")

        // 3. No converted candidate exists at length >= 8 -> order unchanged
        let onlyNoConv = ["アシタハアスノカゼ", "あしたはあすのかぜ"]
        let onlyScores: [Float] = [-4.0, -5.0]
        let resOnly = ConversionService.cappedOrder(
            candidates: onlyNoConv,
            adjustedScores: onlyScores,
            reading: longReading
        ).map { onlyNoConv[$0] }
        XCTAssertEqual(resOnly, ["アシタハアスノカゼ", "あしたはあすのかぜ"], "Order must be unchanged when no converted candidate exists")
    }

    func testLongReadingCapBoundary7Vs8AndASCIITailExcluded() {
        // Exactly 7 non-ASCII chars (インターネット): rank-0 katakana preserved
        let reading7 = "いんたーねっと"
        XCTAssertEqual(ConversionService.readingKanaLength(reading7), 7)
        let cands7 = ["インターネット", "印ターネット", "いんたーねっと"]
        let scores7: [Float] = [-4.0, -6.0, -3.0]
        let res7 = ConversionService.cappedOrder(
            candidates: cands7,
            adjustedScores: scores7,
            reading: reading7
        ).map { cands7[$0] }
        XCTAssertEqual(res7.first, "インターネット", "7-kana rank-0 katakana must stay first")

        // 7 non-ASCII + ASCII romaji tail ("いんたーねっとk") -> length is still 7 (< 8)
        let reading7Tail = "いんたーねっとk"
        XCTAssertEqual(ConversionService.readingKanaLength(reading7Tail), 7)
        let cands7Tail = ["インターネットk", "印ターネットk"]
        let scores7Tail: [Float] = [-4.0, -6.0]
        let res7Tail = ConversionService.cappedOrder(
            candidates: cands7Tail,
            adjustedScores: scores7Tail,
            reading: reading7Tail
        ).map { cands7Tail[$0] }
        XCTAssertEqual(res7Tail.first, "インターネットk", "ASCII tail must not count toward length 8 threshold")

        // Exactly 8 non-ASCII chars -> rank-0 katakana IS capped below converted candidate
        let reading8 = "あいうえおかきく"
        XCTAssertEqual(ConversionService.readingKanaLength(reading8), 8)
        let cands8 = ["アイウエオカキク", "愛上岡菊"]
        let scores8: [Float] = [-3.0, -6.0]
        let res8 = ConversionService.cappedOrder(
            candidates: cands8,
            adjustedScores: scores8,
            reading: reading8
        ).map { cands8[$0] }
        XCTAssertEqual(res8.first, "愛上岡菊", "8-kana rank-0 katakana must be capped below converted candidate")
    }

    func testLongReadingCapOnV3V2AndPrefixConversionPaths() async {
        let service = ConversionService()
        let reading = "あしたはあすのかぜ"
        let katakana = "アシタハアスノカゼ"
        var comp = ComposingText()
        comp.insertAtCursorPosition(reading, inputStyle: .direct)

        defer {
            ConversionService.v3ScoreFunctionOverride = nil
            ConversionService.v2ScoreFunctionOverride = nil
        }

        // v3 path: katakana & hiragana scored +100
        ConversionService.v3ScoreFunctionOverride = { candidates, _ in
            candidates.map { ($0 == katakana || $0 == reading) ? 100.0 : -6.0 }
        }
        let v3 = await service.candidates(for: comp, generation: ConversionGeneration.shared.next()) ?? []
        XCTAssertFalse(v3.isEmpty)
        XCTAssertNotEqual(v3.first, katakana, "v3: long reading must not put katakana first")
        XCTAssertNotEqual(v3.first, reading, "v3: long reading must not put hiragana first")

        // Prefix conversion (v3)
        let pV3 = await service.prefixTopCandidate(for: reading, generation: ConversionGeneration.shared.next())
        XCTAssertNotNil(pV3)
        XCTAssertNotEqual(pV3, katakana, "prefix v3: long reading must not put katakana first")
        XCTAssertNotEqual(pV3, reading, "prefix v3: long reading must not put hiragana first")

        // v2 path: katakana & hiragana scored +100
        ConversionService.v3ScoreFunctionOverride = nil
        ConversionService.v2ScoreFunctionOverride = { candidates in
            candidates.map { ($0 == katakana || $0 == reading) ? 100.0 : -6.0 }
        }
        let v2 = await service.candidates(for: comp, generation: ConversionGeneration.shared.next()) ?? []
        XCTAssertFalse(v2.isEmpty)
        XCTAssertNotEqual(v2.first, katakana, "v2: long reading must not put katakana first")
        XCTAssertNotEqual(v2.first, reading, "v2: long reading must not put hiragana first")

        // Prefix conversion (v2)
        let pV2 = await service.prefixTopCandidate(for: reading, generation: ConversionGeneration.shared.next())
        XCTAssertNotNil(pV2)
        XCTAssertNotEqual(pV2, katakana, "prefix v2: long reading must not put katakana first")
        XCTAssertNotEqual(pV2, reading, "prefix v2: long reading must not put hiragana first")
    }

    func testSelectionHistoryPromotionGuard() {
        // Length >= 8: recorded katakana / hiragana choice is NOT promoted above converted candidates
        let longReading = "あしたはあすのかぜ"
        let candidates = ["明日は明日の風", "明日は明日の風邪", "アシタハアスノカゼ", "あしたはあすのかぜ"]
        let blocked = SelectionHistoryStore.applyingHistory(
            ["アシタハアスノカゼ", "あしたはあすのかぜ"],
            to: candidates,
            reading: longReading
        )
        XCTAssertEqual(blocked.first, "明日は明日の風", "History must not promote katakana/hiragana for length >= 8")
        XCTAssertTrue(blocked.contains("アシタハアスノカゼ"), "Demoted katakana remains in candidate list")

        // Length >= 8: converted candidate choice IS still promoted
        let promotedConverted = SelectionHistoryStore.applyingHistory(
            ["アシタハアスノカゼ", "明日は明日の風邪"],
            to: candidates,
            reading: longReading
        )
        XCTAssertEqual(promotedConverted.first, "明日は明日の風邪", "Converted candidate history promotion still works at length >= 8")

        // Length < 8: katakana promotion unchanged
        let shortReading = "らいぶ"
        let shortCands = ["来部", "ライブ", "らいぶ"]
        let shortPromoted = SelectionHistoryStore.applyingHistory(
            ["ライブ"],
            to: shortCands,
            reading: shortReading
        )
        XCTAssertEqual(shortPromoted.first, "ライブ", "Length < 8 katakana promotion remains allowed")
    }

    func testLearningResetGenerationAndExecutionOnce() async throws {
        let suiteName = "jp.onejpkey.NumberKey.test.reset.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nk-reset-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Seed a fake learning file inside KeyboardMemory and a selection history entry
        let sentinelFile = tempDir.appendingPathComponent("learning.dat")
        try Data("polluted".utf8).write(to: sentinelFile)
        let history = SelectionHistoryStore(defaults: defaults, asynchronousSave: false)
        history.record(reading: "あしたはあすのかぜ", choice: "アシタハアスノカゼ")
        XCTAssertEqual(history.choices(for: "あしたはあすのかぜ"), ["アシタハアスノカゼ"])

        // App-side request only increments generation (does NOT delete files or clear history directly)
        let resetStore = LearningResetStore(defaults: defaults)
        XCTAssertNil(resetStore.pendingGeneration())
        let gen1 = resetStore.requestReset()
        XCTAssertEqual(gen1, 1)
        XCTAssertEqual(resetStore.pendingGeneration(), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinelFile.path), "App request must not delete files directly")
        XCTAssertEqual(history.choices(for: "あしたはあすのかぜ"), ["アシタハアスノカゼ"], "App request must not clear history directly")

        // Keyboard-side load detects generation 1 once, clears history & learning directory
        let service = ConversionService(memoryDirectoryURL: tempDir)
        var resetExecutions = 0
        if let pending = resetStore.pendingGeneration() {
            resetExecutions += 1
            history.clear()
            await service.resetLearningData()
            resetStore.markApplied(pending)
        }
        XCTAssertEqual(resetExecutions, 1)
        XCTAssertNil(resetStore.pendingGeneration(), "Same generation must not remain pending")
        XCTAssertTrue(history.choices(for: "あしたはあすのかぜ").isEmpty, "History must be cleared")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sentinelFile.path), "KeyboardMemory contents must be deleted")

        // Second load with same generation does NOT re-run reset
        let ranAgain = resetStore.applyPendingIfNeeded {
            resetExecutions += 1
        }
        XCTAssertFalse(ranAgain)
        XCTAssertEqual(resetExecutions, 1, "Reset must run exactly once per generation")

        // Converter remains functional after reset
        var comp = ComposingText()
        comp.insertAtCursorPosition("きょう", inputStyle: .direct)
        let postReset = await service.candidates(for: comp, generation: ConversionGeneration.shared.next())
        XCTAssertNotNil(postReset)
        XCTAssertFalse(postReset!.isEmpty, "Converter must work normally after resetLearningData")
    }

    // MARK: 11. Batch K4 starvation rescue, empty-composition reset re-check, and generation visibility

    func testStarvationRescueForLongReadingMainAndPrefixPaths() async {
        let service = ConversionService()
        let reading = "らいぶへんかんべんりだよね"
        let katakana = "ライブヘンカンベンリダヨネ"
        var comp = ComposingText()
        comp.insertAtCursorPosition(reading, inputStyle: .direct)

        defer {
            ConversionService.primaryCandidatesOverride = nil
            ConversionService.v3ScoreFunctionOverride = nil
            ConversionService.v2ScoreFunctionOverride = nil
            ConversionService.rescueQueryCount = 0
        }

        // 1. Starved long reading with dropped candidates triggers stopComposition + 1 re-query & puts converted first
        ConversionService.rescueQueryCount = 0
        ConversionService.primaryCandidatesOverride = { _ in (candidates: [katakana, reading], droppedCount: 3) }
        ConversionService.v3ScoreFunctionOverride = { candidates, _ in
            candidates.map { ($0 == katakana || $0 == reading) ? 100.0 : -6.0 }
        }
        let convResult = await service.conversion(for: comp, generation: ConversionGeneration.shared.next())
        XCTAssertNotNil(convResult)
        let rescuedList = convResult!.candidates
        XCTAssertEqual(ConversionService.rescueQueryCount, 1, "Rescue query must run once when starved with dropped > 0")
        XCTAssertNotEqual(rescuedList.first, katakana, "Converted candidate must rank first after rescue + cap")
        XCTAssertNotEqual(rescuedList.first, reading, "Hiragana must not rank first after rescue + cap")
        // Rescue candidates must NOT be recorded as learning targets
        XCTAssertFalse(convResult!.learning.contains(rescuedList.first!), "Rescued candidate must not be a learning target")

        // 2. Prefix conversion path likewise rescues starved long reading when dropped > 0
        ConversionService.rescueQueryCount = 0
        let rescuedPrefix = await service.prefixTopCandidate(for: reading, generation: ConversionGeneration.shared.next())
        XCTAssertEqual(ConversionService.rescueQueryCount, 1, "Prefix path must trigger rescue when starved with dropped > 0")
        XCTAssertNotNil(rescuedPrefix)
        XCTAssertNotEqual(rescuedPrefix, katakana)
        XCTAssertNotEqual(rescuedPrefix, reading)

        // 3. Rescue NOT triggered when droppedCount == 0 (nothing dropped by full-input filter)
        ConversionService.rescueQueryCount = 0
        ConversionService.primaryCandidatesOverride = { _ in (candidates: [katakana, reading], droppedCount: 0) }
        let noDropResult = await service.candidates(for: comp, generation: ConversionGeneration.shared.next())
        XCTAssertEqual(ConversionService.rescueQueryCount, 0, "Rescue must not run when droppedCount == 0")
        XCTAssertEqual(noDropResult, [katakana, reading])

        // 4. Rescue NOT triggered when a converted candidate already exists
        ConversionService.rescueQueryCount = 0
        ConversionService.primaryCandidatesOverride = { _ in (candidates: ["ライブ変換便利だよね", katakana, reading], droppedCount: 2) }
        let normalResult = await service.candidates(for: comp, generation: ConversionGeneration.shared.next())
        XCTAssertEqual(ConversionService.rescueQueryCount, 0, "Rescue must not run when converted candidate exists")
        XCTAssertEqual(normalResult?.first, "ライブ変換便利だよね")

        // 5. Rescue NOT triggered for short reading (< 8 non-ASCII chars)
        let shortReading = "いんたーねっと" // 7 chars
        var shortComp = ComposingText()
        shortComp.insertAtCursorPosition(shortReading, inputStyle: .direct)
        ConversionService.rescueQueryCount = 0
        ConversionService.primaryCandidatesOverride = { _ in (candidates: ["インターネット", shortReading], droppedCount: 2) }
        let shortResult = await service.candidates(for: shortComp, generation: ConversionGeneration.shared.next())
        XCTAssertEqual(ConversionService.rescueQueryCount, 0, "Rescue must not run for readings < 8")
        XCTAssertEqual(shortResult, ["インターネット", shortReading])

        // 6. Merge helper returns original list unchanged when rescue also yields no converted candidate
        let unchanged = ConversionService.mergeRescuedConvertedCandidates(
            original: [katakana, reading],
            rescued: [katakana, reading],
            reading: reading
        )
        XCTAssertEqual(unchanged, [katakana, reading], "Original list returned unchanged if rescue finds no converted candidate")
    }

    func testResetRecheckAtEmptyCompositionAndGenerationVisibility() {
        let suiteName = "jp.onejpkey.NumberKey.test.k4reset.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let resetStore = LearningResetStore(defaults: defaults)
        XCTAssertEqual(resetStore.requestedGeneration, 0)
        XCTAssertEqual(resetStore.appliedGeneration, 0)

        // Request generation 1 while keyboard is open
        _ = resetStore.requestReset()
        XCTAssertEqual(resetStore.requestedGeneration, 1)
        XCTAssertEqual(resetStore.appliedGeneration, 0)

        var appliedCount = 0
        func simulateEmptyCompositionCheck(compositionEmpty: Bool) {
            guard compositionEmpty else { return }
            resetStore.applyPendingIfNeeded {
                appliedCount += 1
            }
        }

        // Mid-composition: must NOT apply
        simulateEmptyCompositionCheck(compositionEmpty: false)
        XCTAssertEqual(appliedCount, 0)
        XCTAssertEqual(resetStore.appliedGeneration, 0)

        // Composition becomes empty (e.g. after commit / delete-to-empty / host-change): applies once
        simulateEmptyCompositionCheck(compositionEmpty: true)
        XCTAssertEqual(appliedCount, 1)
        XCTAssertEqual(resetStore.requestedGeneration, 1)
        XCTAssertEqual(resetStore.appliedGeneration, 1)

        // Repeated empty-composition checks for same generation do NOT re-run
        simulateEmptyCompositionCheck(compositionEmpty: true)
        simulateEmptyCompositionCheck(compositionEmpty: true)
        XCTAssertEqual(appliedCount, 1)

        // Second reset request increments to 2 -> visible as requested 2 / applied 1 until next empty check
        _ = resetStore.requestReset()
        XCTAssertEqual(resetStore.requestedGeneration, 2)
        XCTAssertEqual(resetStore.appliedGeneration, 1)
        simulateEmptyCompositionCheck(compositionEmpty: true)
        XCTAssertEqual(appliedCount, 2)
        XCTAssertEqual(resetStore.requestedGeneration, 2)
        XCTAssertEqual(resetStore.appliedGeneration, 2)
    }

    // MARK: 12. Batch K5 device-path regression (romaji + prefixTopCandidate interleaving)

    func testDevicePathRomajiPrefixInterleavingKeepsConvertedFirst() async {
        let cases: [(romaji: String, reading: String, katakana: String)] = [
            ("raibuhenkanbenridayone", "らいぶへんかんべんりだよね", "ライブヘンカンベンリダヨネ"),
            ("ashitahaasunokaze", "あしたはあすのかぜ", "アシタハアスノカゼ"),
            ("hanashikotobaniyowainokana", "はなしことばによわいのかな", "ハナシコトバニヨワイノカナ"),
        ]

        for item in cases {
            let service = ConversionService()
            var composition = ComposingText()
            var lastCandidates: [String] = []

            for ch in item.romaji {
                composition.insertAtCursorPosition(String(ch), inputStyle: .roman2kana)
                let gen = ConversionGeneration.shared.next()
                let res = await service.conversion(for: composition, generation: gen, context: "")
                lastCandidates = res?.candidates ?? []

                let split = LiveConversion.splitTail(composition.convertTarget)
                if !split.tail.isEmpty && !LiveConversion.isBelowConversionThreshold(split) {
                    _ = await service.prefixTopCandidate(for: split.prefix, generation: gen, context: "")
                }
            }

            XCTAssertEqual(composition.convertTarget, item.reading)
            XCTAssertFalse(lastCandidates.isEmpty, "Expected candidates for \(item.reading)")
            XCTAssertNotEqual(lastCandidates.first, item.katakana, "Must not rank katakana first for \(item.reading); got \(lastCandidates)")
            XCTAssertNotEqual(lastCandidates.first, item.reading, "Must not rank hiragana first for \(item.reading); got \(lastCandidates)")
        }
    }

    func testNoScorerCapNonFiniteSanitizationAndDiagnosticsStore() async {
        // 1. No-scorer fallback path unconditionally applies cappedOrder for long reading
        let service = ConversionService()
        let reading = "あしたはあすのかぜ"
        let katakana = "アシタハアスノカゼ"
        var comp = ComposingText()
        comp.insertAtCursorPosition(reading, inputStyle: .direct)

        ConversionService.v3ScoreFunctionOverride = nil
        ConversionService.v2ScoreFunctionOverride = nil
        ConversionService.scorerOverride = nil
        ConversionService.contextScorerOverride = nil
        ConversionService.primaryCandidatesOverride = { _ in
            (candidates: [katakana, "明日は明日の風", reading], droppedCount: 0)
        }
        var capturedDiag: ConversionDiagnostics?
        ConversionService.diagnosticSink = { capturedDiag = $0 }
        defer {
            ConversionService.primaryCandidatesOverride = nil
            ConversionService.diagnosticSink = nil
        }

        let noScorer = await service.candidates(for: comp, generation: ConversionGeneration.shared.next()) ?? []
        XCTAssertEqual(noScorer.first, "明日は明日の風", "No-scorer fallback must cap rank-0 katakana on long reading")
        XCTAssertEqual(capturedDiag?.rankingPath, "none")
        XCTAssertEqual(capturedDiag?.convertedCount, 1)
        XCTAssertEqual(capturedDiag?.rescueTriggered, false)

        // 2. Non-finite scores (NaN / +inf / -inf) are sanitized deterministically
        let cands = ["アシタハアスノカゼ", "明日は明日の風", "明日は明日の風邪"]
        let mixedScores: [Float] = [.infinity, -5.0, .nan]
        let mixedOrder = ConversionService.cappedOrder(candidates: cands, adjustedScores: mixedScores, reading: reading)
        XCTAssertEqual(mixedOrder.map { cands[$0] }, ["明日は明日の風", "アシタハアスノカゼ", "明日は明日の風邪"])

        let allNonFinite: [Float] = [.nan, .infinity, -.infinity]
        let allNFOrder = ConversionService.cappedOrder(candidates: cands, adjustedScores: allNonFinite, reading: reading)
        // All-non-finite falls back to -rank [-0, -1, -2], then long-reading cap demotes rank-0 katakana below rank-1 converted
        XCTAssertEqual(allNFOrder.map { cands[$0] }, ["明日は明日の風", "アシタハアスノカゼ", "明日は明日の風邪"])

        // 3. Diagnostics store round-trips counts/booleans cleanly
        let suiteName = "jp.onejpkey.NumberKey.test.k5diag.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ConversionDiagnosticsStore(defaults: defaults)
        let snap = ConversionDiagnosticsSnapshot(
            mainResultsCount: 8, droppedCount: 2, convertedCount: 4,
            rescueTriggered: true, rescueRecovered: true, rankingPath: "v3", v3Loaded: true, v2Loaded: true
        )
        store.record(snap)
        XCTAssertEqual(store.load(), snap)
    }
}
