import XCTest
@testable import PhraseStore

/// バッチD: 自動修正の抑制判定の範囲 (§2) と、「.」での即時修正をやめて
/// 次の空白で文末ピリオドかを判定する (§3 案A)。
final class EnglishAutocorrectBatchDTests: XCTestCase {
    private let lexicon = EnglishLexicon(
        words: ["the", "cloud", "google", "example", "com", "visit", "hello", "use", "you"],
        frequencies: [222, 114, 150, 140, 120, 130, 170, 160, 180])

    /// VC の英字入力経路を写した最小モデル (区切り文字の扱いだけ)。
    /// 修正先の探索は同期で行う (順序の検証が目的。非同期化はバッチA で検証済み)。
    private struct Typist {
        let lexicon: EnglishLexicon
        var document = ""
        var undo: (original: String, corrected: String, delimiter: String)?

        private var currentWord: String {
            var word = ""
            for character in document.reversed() {
                guard character.isLetter || character == "'" else { break }
                word.insert(character, at: word.startIndex)
            }
            return word
        }

        private mutating func apply(_ request: EnglishLexicon.DeferredAutocorrect?) {
            guard let request, let correction = lexicon.autocorrect(for: request.original.lowercased()),
                  let edit = request.replacement(documentBefore: document, corrected: correction) else { return }
            document.removeLast(edit.deleteCount)
            document += edit.insert
            undo = (request.original + request.suffix, correction + request.suffix, request.delimiter)
        }

        /// 文字キー (区切り文字を含む)。
        mutating func type(_ text: String) {
            for character in text {
                let key = String(character)
                undo = nil
                if key == " " { space(); continue }
                var request: EnglishLexicon.DeferredAutocorrect?
                if EnglishLexicon.DeferredAutocorrect.triggersImmediately(key) {
                    request = .prepare(documentBefore: document, currentWord: currentWord, delimiter: key)
                }
                document += key
                apply(request)
            }
        }

        mutating func space() {
            let request = EnglishLexicon.DeferredAutocorrect.prepareAfterPeriod(documentBefore: document, whitespace: " ")
            document += " "
            apply(request)
        }

        mutating func newline() {
            undo = nil
            let request = EnglishLexicon.DeferredAutocorrect.prepareAfterPeriod(documentBefore: document, whitespace: "\n")
            document += "\n"
            apply(request)
        }

        mutating func backspace() {
            if let undo, document.hasSuffix(undo.corrected + undo.delimiter) {
                document.removeLast((undo.corrected + undo.delimiter).count)
                document += undo.original
                self.undo = nil
                return
            }
            undo = nil
            if !document.isEmpty { document.removeLast() }
        }
    }

    // MARK: - §2 抑制判定は現在の単語を含むトークンだけを見る

    func testPreviousTokenWithDotDoesNotSuppress() {
        XCTAssertFalse(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "Hello. teh", currentWord: "teh"))
        XCTAssertFalse(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "Visit example.com teh", currentWord: "teh"))
        XCTAssertFalse(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "mail me@x.jp teh", currentWord: "teh"))
        XCTAssertFalse(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "see a/b teh", currentWord: "teh"))
        // 連続する空白・タブ・改行の後も同じ。
        XCTAssertFalse(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "Hello.  teh", currentWord: "teh"))
        XCTAssertFalse(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "Hello.\tteh", currentWord: "teh"))
        XCTAssertFalse(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "Hello.\nteh", currentWord: "teh"))
    }

    func testPreviousTokenWithDotStillAutocorrects() {
        var typist = Typist(lexicon: lexicon, document: "Hello. teh")
        typist.type(",")
        XCTAssertEqual(typist.document, "Hello. the,")
        typist = Typist(lexicon: lexicon, document: "Visit example.com teh")
        typist.type(",")
        XCTAssertEqual(typist.document, "Visit example.com the,")
    }

    func testSameTokenMarkersStillSuppress() {
        XCTAssertFalse(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "I use icloud", currentWord: "icloud"))
        XCTAssertTrue(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "rubbish@icloud", currentWord: "icloud"))
        XCTAssertTrue(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "www.example", currentWord: "example"))
        XCTAssertTrue(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "go to https://exmaple", currentWord: "exmaple"))
        // 文頭・空の文書では抑制しない。
        XCTAssertFalse(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "teh", currentWord: "teh"))
        XCTAssertFalse(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "", currentWord: "teh"))
        // 現在の単語自体に記号を含む場合は抑制する。
        XCTAssertTrue(EnglishLexicon.isAutocorrectSuppressed(documentBefore: "a.b", currentWord: "a.b"))
    }

    func testEmailContextStillSuppressedEndToEnd() {
        var typist = Typist(lexicon: lexicon, document: "rubbish@icloud")
        typist.type(",")
        XCTAssertEqual(typist.document, "rubbish@icloud,")
        typist = Typist(lexicon: lexicon, document: "rubbish@icloud")
        typist.type(".com ")
        XCTAssertEqual(typist.document, "rubbish@icloud.com ")
    }

    // MARK: - §3 「.」では即時修正しない

    func testDomainFirstLabelIsKeptWhenTypingDot() {
        var typist = Typist(lexicon: lexicon)
        typist.type("icloud.")
        XCTAssertEqual(typist.document, "icloud.", "「.」を打った瞬間に先頭ラベルが直された")
        typist.type("com ")
        XCTAssertEqual(typist.document, "icloud.com ")
        var second = Typist(lexicon: lexicon)
        second.type("gogle.")
        XCTAssertEqual(second.document, "gogle.")
        second.type("co.jp ")
        XCTAssertEqual(second.document, "gogle.co.jp ")
    }

    func testSentenceEndPeriodIsCorrectedOnSpace() {
        var typist = Typist(lexicon: lexicon)
        typist.type("teh.")
        XCTAssertEqual(typist.document, "teh.")
        typist.space()
        XCTAssertEqual(typist.document, "the. ")
        // 改行で確定しても同じ。
        var other = Typist(lexicon: lexicon, document: "I saw teh.")
        other.newline()
        XCTAssertEqual(other.document, "I saw the.\n")
        // 文中でも、直前の単語に "." があっても (§2) 文末ピリオドなら直る。
        var third = Typist(lexicon: lexicon, document: "Hello. teh.")
        third.space()
        XCTAssertEqual(third.document, "Hello. the. ")
    }

    func testDottedTokenIsNotCorrectedOnSpace() {
        var typist = Typist(lexicon: lexicon)
        typist.type("teh.example ")
        XCTAssertEqual(typist.document, "teh.example ")
        // 末尾がピリオドでも、トークン内に他の "." があれば直さない。
        var dotted = Typist(lexicon: lexicon, document: "see icloud.com.")
        dotted.space()
        XCTAssertEqual(dotted.document, "see icloud.com. ")
        var mail = Typist(lexicon: lexicon, document: "me@icloud.")
        mail.space()
        XCTAssertEqual(mail.document, "me@icloud. ")
    }

    func testNonPeriodDelimitersStillCorrectImmediately() {
        for delimiter in ["?", "!", ","] {
            var typist = Typist(lexicon: lexicon, document: "teh")
            typist.type(delimiter)
            XCTAssertEqual(typist.document, "the" + delimiter)
        }
        XCTAssertFalse(EnglishLexicon.DeferredAutocorrect.triggersImmediately("."))
    }

    func testUndoAfterSentenceEndCorrection() {
        var typist = Typist(lexicon: lexicon)
        typist.type("teh.")
        typist.space()
        XCTAssertEqual(typist.document, "the. ")
        typist.backspace()
        XCTAssertEqual(typist.document, "teh.", "取り消しで元の綴りとピリオドに戻らない")
        // 即時修正の取り消しも従来どおり。
        var comma = Typist(lexicon: lexicon, document: "teh")
        comma.type(",")
        comma.backspace()
        XCTAssertEqual(comma.document, "teh")
    }

    func testUncorrectedPeriodDoesNotAffectFollowingInput() {
        var typist = Typist(lexicon: lexicon)
        typist.type("hello.")
        typist.space()
        XCTAssertEqual(typist.document, "hello. ")   // 辞書にある語は直さない
        typist.type("you")
        XCTAssertEqual(typist.document, "hello. you")
        var short = Typist(lexicon: lexicon)
        short.type("...")
        short.space()
        XCTAssertEqual(short.document, "... ")
    }

    func testPrepareAfterPeriodShape() {
        let request = EnglishLexicon.DeferredAutocorrect.prepareAfterPeriod(documentBefore: "I saw teh.", whitespace: " ")
        XCTAssertEqual(request, .init(original: "teh", suffix: ".", delimiter: " "))
        XCTAssertEqual(request?.replacement(documentBefore: "I saw teh. ", corrected: "the")?.insert, "the. ")
        XCTAssertNil(EnglishLexicon.DeferredAutocorrect.prepareAfterPeriod(documentBefore: "teh", whitespace: " "))
        XCTAssertNil(EnglishLexicon.DeferredAutocorrect.prepareAfterPeriod(documentBefore: "3.", whitespace: " "))
        XCTAssertNil(EnglishLexicon.DeferredAutocorrect.prepareAfterPeriod(documentBefore: nil, whitespace: " "))
    }
}
