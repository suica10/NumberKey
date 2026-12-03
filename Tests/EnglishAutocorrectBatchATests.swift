import XCTest
@testable import PhraseStore

/// バッチA §9: 自動修正の距離2探索のコスト上限と、区切り文字を先に挿入する段取り。
final class EnglishAutocorrectBatchATests: XCTestCase {
    private static let bundled: EnglishLexicon? = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../Keyboard/english_words.txt")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return EnglishLexicon(data: data)
    }()

    private func bundledLexicon() throws -> EnglishLexicon {
        try XCTUnwrap(Self.bundled, "english_words.txt を読めない")
    }

    // MARK: - 距離2: 結果は旧実装 (edits1 の2回合成の総当たり) と一致する

    func testDistance2MatchesBruteForceOnSmallLexicon() {
        let lexicon = EnglishLexicon(
            words: ["the", "their", "there", "these", "people", "because", "about", "would", "could", "which",
                    "receive", "believe", "friend", "weird", "it's", "don't", "address", "thing", "think"],
            frequencies: [222, 180, 190, 170, 160, 175, 200, 185, 183, 178,
                          137, 150, 140, 130, 160, 170, 145, 150, 160])
        let probes = ["teh", "thier", "becuase", "peopel", "frend", "wierd", "adres", "thnig", "abot",
                      "wuold", "coud", "whcih", "recieev", "beleive", "dont", "its", "thx", "zzzz", "qqq"]
        for probe in probes {
            XCTAssertEqual(lexicon.distance2Correction(for: probe), lexicon.bruteForceDistance2Correction(for: probe),
                           "\(probe) の距離2の結果が旧実装と食い違う")
        }
    }

    func testDistance2MatchesBruteForceOnBundledLexicon() throws {
        let lexicon = try bundledLexicon()
        // 代表的な綴り誤り (距離2を含む) と、長さ3〜7の機械的なゆらぎ。
        var probes = ["becuase", "peopel", "wierd", "thier", "recieve", "untill", "beleive", "goverment",
                      "freind", "tommorow", "wich", "whta", "adn", "teh", "hte", "jsut", "knwo", "abotu",
                      "thnig", "becasue", "probaly", "realy", "definately", "seperate", "occured"]
        let seeds = ["little", "school", "number", "people", "should", "around", "family", "before"]
        for seed in seeds {
            var chars = Array(seed)
            chars.swapAt(1, 2)
            chars[chars.count - 1] = "q"
            probes.append(String(chars))
        }
        for probe in probes where probe.count <= EnglishLexicon.distance2MaxWordLength {
            XCTAssertEqual(lexicon.distance2Correction(for: probe), lexicon.bruteForceDistance2Correction(for: probe),
                           "\(probe) の距離2の結果が旧実装と食い違う")
        }
    }

    func testAutocorrectStillFixesDistance1AndDistance2Cases() throws {
        let lexicon = try bundledLexicon()
        // 距離1の高頻度候補 (頻度 ≥ 50) は従来どおり直る。
        XCTAssertEqual(lexicon.autocorrect(for: "teh"), "the")
        XCTAssertEqual(lexicon.autocorrect(for: "recieve"), "receive")
        // 距離2でしか拾えない代表例も直る (旧実装と同じ修正先)。
        for probe in ["becuase", "peopel"] {
            let expected = lexicon.bruteForceDistance2Correction(for: probe)
            if lexicon.corrections(for: probe, limit: 1).first.map({ lexicon.frequency(of: $0) >= 50 }) != true {
                XCTAssertNotNil(expected, "\(probe) は距離2で直る想定")
                XCTAssertEqual(lexicon.autocorrect(for: probe), expected)
            }
        }
        // ガードは維持: 辞書にある語・3文字未満は直さない。
        XCTAssertNil(lexicon.autocorrect(for: "the"))
        XCTAssertNil(lexicon.autocorrect(for: "te"))
    }

    func testDistance2SearchIsBoundedAndFasterThanBruteForce() throws {
        let lexicon = try bundledLexicon()
        let probes = ["abcdefq", "qwertyu", "zxcvbnm", "becuase", "peopelq", "wierdos", "thierxx"]
        func measure(_ body: (String) -> String?) -> Double {
            let start = ProcessInfo.processInfo.systemUptime
            for probe in probes { _ = body(probe) }
            return (ProcessInfo.processInfo.systemUptime - start) * 1000 / Double(probes.count)
        }
        let fastMs = measure { lexicon.distance2Correction(for: $0) }
        let bruteMs = measure { lexicon.bruteForceDistance2Correction(for: $0) }
        print("BENCH autocorrect distance2 perWord new=\(String(format: "%.2f", fastMs))ms brute=\(String(format: "%.2f", bruteMs))ms")
        // 十万回規模の総当たりが残っていないこと: 旧実装より大幅に速い。
        XCTAssertLessThan(fastMs * 3, bruteMs, "距離2探索が旧実装より大幅に速くなっていない")
    }

    // MARK: - 区切り文字の先挿入

    /// 文書を写した最小モデル。VC の insert → (区切り文字の挿入) → 遅れて
    /// 修正先が届く、の順序を再現する。
    private struct Document {
        var text: String
        mutating func insert(_ value: String) { text += value }
        mutating func deleteBackward(_ count: Int) { text.removeLast(min(count, text.count)) }
    }

    func testDelimiterIsInsertedBeforeCorrectionIsComputed() {
        var document = Document(text: "I saw teh")
        // 1. 挿入前の文書で準備 (探索はまだしない)。
        let request = EnglishLexicon.DeferredAutocorrect.prepare(
            documentBefore: document.text, currentWord: "teh", delimiter: ",")
        XCTAssertNotNil(request)
        // 2. 区切り文字は探索を待たずに挿入される。
        document.insert(",")
        XCTAssertEqual(document.text, "I saw teh,")
        // 3. 修正先が届いたら、挿入済みの区切り文字の手前の語を置き換える。
        let edit = request?.replacement(documentBefore: document.text, corrected: "the")
        XCTAssertEqual(edit?.deleteCount, 4)
        XCTAssertEqual(edit?.insert, "the,")
        if let edit { document.deleteBackward(edit.deleteCount); document.insert(edit.insert) }
        XCTAssertEqual(document.text, "I saw the,")
    }

    func testLateCorrectionIsDroppedWhenDocumentChanged() {
        let request = EnglishLexicon.DeferredAutocorrect.prepare(
            documentBefore: "I saw teh", currentWord: "teh", delimiter: ",")!
        // 探索中に次の打鍵があった: 置き換えない (誤った位置を書き換えない)。
        XCTAssertNil(request.replacement(documentBefore: "I saw teh, a", corrected: "the"))
        XCTAssertNil(request.replacement(documentBefore: "I saw te", corrected: "the"))
        XCTAssertNil(request.replacement(documentBefore: nil, corrected: "the"))
    }

    func testSuppressionIsJudgedOnPreInsertDocument() {
        // メールアドレス・ドメイン・URL 文脈は、区切り文字の先挿入後も直さない。
        XCTAssertNil(EnglishLexicon.DeferredAutocorrect.prepare(
            documentBefore: "rubbish_rubbish@icloud", currentWord: "icloud", delimiter: "."))
        XCTAssertNil(EnglishLexicon.DeferredAutocorrect.prepare(
            documentBefore: "www.icloud", currentWord: "icloud", delimiter: ","))
        XCTAssertNil(EnglishLexicon.DeferredAutocorrect.prepare(
            documentBefore: "https://icloud", currentWord: "icloud", delimiter: "!"))
        // 通常の文では準備される。短すぎる語・英字以外は対象外。
        XCTAssertNotNil(EnglishLexicon.DeferredAutocorrect.prepare(
            documentBefore: "I use icloud", currentWord: "icloud", delimiter: "."))
        XCTAssertNil(EnglishLexicon.DeferredAutocorrect.prepare(
            documentBefore: "go te", currentWord: "te", delimiter: "."))
    }
}
