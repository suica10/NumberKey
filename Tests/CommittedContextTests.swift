import XCTest
@testable import PhraseStore

/// バッチE §4 / §16(c): LM v3 の文脈 (committedContext) の寿命と隔離。
/// VC (UIKit) は SwiftPM でビルドしないため、VC が従う判断を CommittedContext で
/// 検証する。下の Simulator は KeyboardViewController の配線 (commit /
/// hostInsert / hostDeleteBackward / validateContextAgainstHost /
/// viewWillDisappear / moveCursor / キャプチャ) を写したもの。
final class CommittedContextTests: XCTestCase {

    /// VC の配線の写し。host はホスト文書 (カーソルは常に末尾とする)、
    /// buffer は登録パネルのバッファ。
    private struct Simulator {
        var host = ""
        var buffer: String?
        var context = CommittedContext()
        var learned: [String] = []
        var isCapturing: Bool { buffer != nil }

        private mutating func write(_ text: String) {
            if buffer != nil { buffer! += text } else { host += text }
        }
        /// KeyboardViewController.commit(_:learn:)
        mutating func commit(_ text: String, learn: Bool) {
            let effect = CommittedContext.commitEffect(learn: learn, capturing: isCapturing)
            if effect.learn { learned.append(text) }
            write(text)
            if effect.appendToContext { context.append(text) }
        }
        /// KeyboardViewController.hostInsert(_:) (改行・定型文・ペースト・絵文字等)
        mutating func directInsert(_ text: String) {
            write(text)
            context.append(text, capturing: isCapturing)
        }
        /// KeyboardViewController.hostDeleteBackward() (組成が空の Backspace)
        mutating func backspace() {
            if buffer != nil { if !buffer!.isEmpty { buffer!.removeLast() } }
            else if !host.isEmpty { host.removeLast() }
            context.deleteBackward(capturing: isCapturing)
        }
        /// textDidChange / selectionDidChange (組成なし)
        mutating func hostNotification() { context.validate(hostBefore: host) }
        /// viewWillDisappear
        mutating func disappear() { context.reset() }
        /// フィールド移動・アプリ切替: ホストの文書が丸ごと替わり、通知が来る。
        mutating func switchField(to text: String) { host = text; hostNotification() }
        mutating func beginCapture() { buffer = "" }
        mutating func endCapture() -> String { defer { buffer = nil }; return buffer ?? "" }

        /// 不変条件: 文脈は空か、ホスト文書の末尾と一致する。
        var contextMatchesHost: Bool { context.isEmpty || host.hasSuffix(context.text) }
    }

    // MARK: - §4-1 寿命

    func testViewWillDisappearClearsContext() {
        var sim = Simulator()
        sim.commit("今日は", learn: true)
        XCTAssertEqual(sim.context.text, "今日は")
        sim.disappear()
        XCTAssertTrue(sim.context.isEmpty)
    }

    func testFieldSwitchWithoutCompositionClearsContext() {
        var sim = Simulator()
        sim.commit("機密の単語", learn: true)
        sim.switchField(to: "別アプリの本文")
        XCTAssertTrue(sim.context.isEmpty)
    }

    func testSwitchToEmptyFieldClearsContext() {
        var sim = Simulator()
        sim.commit("機密", learn: true)
        sim.switchField(to: "")
        XCTAssertTrue(sim.context.isEmpty)
    }

    func testUnreadableHostClearsContext() {
        var context = CommittedContext()
        context.append("abc")
        context.validate(hostBefore: nil)
        XCTAssertTrue(context.isEmpty)
    }

    func testCursorMovedAwayClearsContext() {
        var context = CommittedContext()
        context.append("今日は")
        // カーソルを文中へ戻した: 直前テキストが文脈で終わらない。
        context.validate(hostBefore: "今日")
        XCTAssertTrue(context.isEmpty)
    }

    func testNotificationForOwnWriteKeepsContext() {
        var sim = Simulator()
        sim.host = "前からある文。"
        sim.commit("今日は", learn: true)
        sim.hostNotification()
        XCTAssertEqual(sim.context.text, "今日は")
    }

    func testHostBeforeShorterThanContextDiscards() {
        var context = CommittedContext()
        context.append("今日は")
        // 別フィールドの本文がたまたま文脈の末尾と同じ短い文字列でも、
        // 切り詰めと区別できないので残さない (別フィールドの文脈を混ぜない)。
        context.validate(hostBefore: "は")
        XCTAssertTrue(context.isEmpty)
    }

    func testHostBeforeEndingWithContextKeepsIt() {
        var context = CommittedContext()
        context.append("二行目")
        context.validate(hostBefore: "一行目\n二行目")
        XCTAssertEqual(context.text, "二行目")
    }

    func testEmptyContextAfterResetIsEmptyStringForConversion() {
        var context = CommittedContext()
        context.append("x")
        context.reset()
        // 変換には空の文脈が渡る (変換そのものは行われる)。
        XCTAssertEqual(context.text, "")
    }

    // MARK: - §4-2 直接挿入

    func testDirectInsertsKeepContextInSyncWithDocument() {
        var sim = Simulator()
        sim.commit("今日は", learn: true)
        sim.directInsert("\n")                 // 改行
        sim.directInsert("よろしくお願いします。")  // 定型文
        sim.directInsert("https://example.com") // ペースト
        sim.directInsert("😀")                  // 絵文字
        sim.commit("明日", learn: true)
        XCTAssertEqual(sim.context.text, sim.host)
        XCTAssertTrue(sim.contextMatchesHost)
    }

    func testLongDirectInsertIsTruncatedTo120() {
        var sim = Simulator()
        sim.commit("前", learn: true)
        let long = String(repeating: "あいうえお", count: 40) // 200 字
        sim.directInsert(long)
        XCTAssertEqual(sim.context.text.count, CommittedContext.maxLength)
        XCTAssertEqual(sim.context.text, String(long.suffix(CommittedContext.maxLength)))
        XCTAssertTrue(sim.contextMatchesHost)
    }

    // MARK: - §4-3 Backspace

    func testBackspaceOverDirectInsertKeepsContextInSync() {
        var sim = Simulator()
        sim.commit("今日は", learn: true)
        sim.directInsert("\n")
        sim.backspace() // 改行を消す
        XCTAssertEqual(sim.context.text, "今日は")
        sim.directInsert("。")
        sim.backspace()
        sim.backspace() // 確定済みの「は」まで消す
        XCTAssertEqual(sim.context.text, "今日")
        XCTAssertTrue(sim.contextMatchesHost)
    }

    func testBackspaceOverMultiScalarGraphemeDiscardsContext() {
        var sim = Simulator()
        sim.commit("いいね", learn: true)
        sim.directInsert("👍🏽") // 肌色付き: ホストの削除単位が一致する保証が無い
        sim.backspace()
        XCTAssertTrue(sim.context.isEmpty)
    }

    func testBackspacePastContextStartLeavesItEmpty() {
        var sim = Simulator()
        sim.host = "外部の文"
        sim.commit("あ", learn: true)
        sim.backspace()
        sim.backspace() // 文脈より前 (外部の文) を消す
        XCTAssertTrue(sim.context.isEmpty)
        XCTAssertTrue(sim.contextMatchesHost)
    }

    // MARK: - §16(c) キャプチャ中の確定

    func testCommitDuringCaptureIsNotRecordedLearnedOrAddedToContext() {
        var sim = Simulator()
        sim.commit("今日は", learn: true)
        let before = sim.context
        sim.beginCapture()
        sim.commit("ひみつ", learn: true)   // 候補タップ (shouldLearn = true でも)
        sim.directInsert("ことば")          // バッファへの直接入力
        sim.backspace()                     // バッファ内の削除
        XCTAssertEqual(sim.learned, ["今日は"])
        XCTAssertEqual(sim.context, before)
        // 出力そのものはパネルへ行われる。
        XCTAssertEqual(sim.endCapture(), "ひみつこと")
        XCTAssertEqual(sim.context, before)
        XCTAssertEqual(sim.host, "今日は")
    }

    func testCommitOutsideCaptureIsRecordedLearnedAndAppended() {
        var sim = Simulator()
        sim.commit("今日は", learn: true)
        sim.commit("いい", learn: false) // shouldLearn = false の候補 (英字・パック・ユーザー辞書)
        XCTAssertEqual(sim.learned, ["今日は"])
        XCTAssertEqual(sim.context.text, "今日はいい")
    }

    func testInsertingSavedPhraseAfterCaptureFollowsDirectInsertRule() {
        var sim = Simulator()
        sim.commit("宛先:", learn: true)
        sim.beginCapture()
        sim.commit("よろしく", learn: true)
        let phrase = sim.endCapture()
        sim.directInsert(phrase) // 登録した定型文を挿入
        XCTAssertEqual(sim.context.text, "宛先:よろしく")
        XCTAssertTrue(sim.contextMatchesHost)
        XCTAssertTrue(sim.learned == ["宛先:"])
    }

    func testCommitEffectTable() {
        XCTAssertEqual(CommittedContext.commitEffect(learn: true, capturing: true),
                       .init(learn: false, appendToContext: false))
        XCTAssertEqual(CommittedContext.commitEffect(learn: false, capturing: true),
                       .init(learn: false, appendToContext: false))
        XCTAssertEqual(CommittedContext.commitEffect(learn: true, capturing: false),
                       .init(learn: true, appendToContext: true))
        XCTAssertEqual(CommittedContext.commitEffect(learn: false, capturing: false),
                       .init(learn: false, appendToContext: true))
    }
}
