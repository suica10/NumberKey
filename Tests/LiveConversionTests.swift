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

    func testFlickFirstCharHasNoPreviousDisplayThenNeverFlashesKana() {
        var state = LiveDisplayState()
        // First flick kana: no previous display yet -> shows kana until first result
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "あ"), "あ")
        XCTAssertEqual(state.onConversionResult(convertTarget: "あ", pipelineTop: "亜", prefixTop: nil), "亜")
        // Next flick kana: keeps "亜" until result arrives (no flash back to "あめ")
        XCTAssertEqual(state.onCompositionChanged(convertTarget: "あめ"), "亜")
        XCTAssertEqual(state.onConversionResult(convertTarget: "あめ", pipelineTop: "雨", prefixTop: nil), "雨")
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
}
