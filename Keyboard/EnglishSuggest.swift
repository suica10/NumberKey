import Foundation

// 英語入力の補完・自動修正エンジン（Foundation のみ、テスト可能に保つ）。
//
// 単語リストは AOSP LatinIME の英語辞書から生成した english_words.txt
// （"word<TAB>freq"、freq は 0–255 の頻度。生成は scripts/build_english_wordlist.py）。
//
// 補完はソート済み配列の二分探索、修正候補は「1編集の生成＋辞書照合」で出す。
// 距離2の探索は候補数が二乗になるため、自動修正の最終判断でのみ長さ制限付きで行う。

struct EnglishLexicon {
    let words: [String]
    let frequencies: [Int]
    private let frequencyMap: [String: Int]
    /// 自動修正の距離2探索用の表 (makeDistance2Pool 参照)。
    private let distance2Pool: [[Distance2Entry]]

    init(words unsortedWords: [String], frequencies unsortedFrequencies: [Int]) {
        let pairs = zip(unsortedWords, unsortedFrequencies).sorted { $0.0 < $1.0 }
        words = pairs.map { $0.0 }
        frequencies = pairs.map { $0.1 }
        var map: [String: Int] = [:]
        map.reserveCapacity(words.count)
        for (word, frequency) in pairs { map[word] = frequency }
        frequencyMap = map
        distance2Pool = Self.makeDistance2Pool(words: words, frequencies: frequencies)
    }

    init?(data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var parsedWords: [String] = []
        var parsedFrequencies: [Int] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard parts.count == 2, let frequency = Int(parts[1]) else { continue }
            parsedWords.append(String(parts[0]))
            parsedFrequencies.append(frequency)
        }
        guard !parsedWords.isEmpty else { return nil }
        self.init(words: parsedWords, frequencies: parsedFrequencies)
    }

    /// キーボード拡張のバンドルから同梱の単語リストを読む。取れなければ nil（機能オフ）。
    static func loadBundled() -> EnglishLexicon? {
        guard let url = Bundle(for: BundleAnchor.self).url(forResource: "english_words", withExtension: "txt"),
              let data = try? Data(contentsOf: url) else { return nil }
        return EnglishLexicon(data: data)
    }

    func contains(_ word: String) -> Bool { frequencyMap[word] != nil }

    func frequency(of word: String) -> Int { frequencyMap[word] ?? 0 }

    /// 本体辞書 (AOSP 由来) に欠けている現代語・技術語の補助セット。
    /// 英字候補の成立判定と大文字バリアント生成にだけ使い、自動修正には使わない。
    static let supplementaryWords: Set<String> = [
        "ok", "usb", "pdf", "wifi", "iphone", "ipad", "mac", "pc", "app", "apps",
        "url", "web", "blog", "sns", "ai", "vr", "ar", "ios", "android", "windows",
        "google", "apple", "amazon", "youtube", "twitter", "github", "python",
        "swift", "sql", "html", "css", "json", "csv", "hdmi", "dvd", "cd", "tv",
        "hd", "sd", "sim", "id", "api", "cpu", "gpu", "os", "ui", "ux",
        "jpeg", "jpg", "png", "gif", "mp3", "mp4",
    ]

    /// 英単語として成立するか (本体辞書 + 補助セット)。
    func isKnownWord(_ word: String) -> Bool {
        contains(word) || Self.supplementaryWords.contains(word)
    }

    /// 日本語モードで英字候補を候補列の先頭に出すべきか。
    /// 読み (kana = composition.convertTarget) に変換し切れていないローマ字が
    /// 残っている場合にだけ「英字のつもり」とみなす。末尾の "n" は
    /// 「かん」のような保留でありうるので除く。そのうえで、英単語として
    /// 成立するか、ローマ字読みとして成立し得ない綴り (l/q/v/x を含む、
    /// または母音がない) なら先頭に出す。完全にかなへ変換できる綴り
    /// (さけ → sake 等) は対象外で、日本語変換を奪わない。
    func shouldPromoteEnglishCandidate(raw: String, kana: String) -> Bool {
        var reading = kana
        if reading.hasSuffix("n") { reading.removeLast() }
        guard reading.contains(where: { $0.isASCII && $0.isLetter }) else { return false }
        let lowered = raw.lowercased()
        if isKnownWord(lowered) { return true }
        if lowered.contains(where: { "lqvx".contains($0) }) { return true }
        return !lowered.contains(where: { "aeiou".contains($0) })
    }

    /// prefix で始まる単語を頻度順に返す（prefix 自身は除く）。
    func completions(for prefix: String, limit: Int) -> [String] {
        guard !prefix.isEmpty, limit > 0 else { return [] }
        var low = 0
        var high = words.count
        while low < high {
            let mid = (low + high) / 2
            if words[mid] < prefix { low = mid + 1 } else { high = mid }
        }
        // 接頭辞の範囲を走査しながら上位 limit 件だけを保持する。全件を集めて
        // ソートすると、短い接頭辞では毎打鍵で数千件規模の処理になってしまう。
        var top: [(String, Int)] = []
        top.reserveCapacity(limit + 1)
        var index = low
        while index < words.count, words[index].hasPrefix(prefix) {
            if words[index] != prefix {
                let frequency = frequencies[index]
                if top.count < limit {
                    top.append((words[index], frequency))
                } else if let weakest = top.indices.min(by: { top[$0].1 < top[$1].1 }), frequency > top[weakest].1 {
                    top[weakest] = (words[index], frequency)
                }
            }
            index += 1
        }
        return top.sorted { $0.1 > $1.1 }.map { $0.0 }
    }

    /// 編集距離1の生成候補のうち辞書にあるものを頻度順に返す。
    func corrections(for word: String, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var found: [(String, Int)] = []
        for candidate in Self.edits1(word) where candidate != word {
            if let frequency = frequencyMap[candidate] { found.append((candidate, frequency)) }
        }
        found.sort { $0.1 > $1.1 }
        return found.prefix(limit).map { $0.0 }
    }

    /// 候補バーの並び: 入力した単語そのもの（確定用）を先頭に、
    /// 単語が辞書に無ければ修正候補、続いて補完。
    func suggestions(for word: String, limit: Int = 6) -> [String] {
        guard word.count >= 2 else { return [] }
        var result = [word]
        if !contains(word) {
            result += corrections(for: word, limit: 2)
        }
        for completion in completions(for: word, limit: limit) where !result.contains(completion) {
            result.append(completion)
            if result.count >= limit { break }
        }
        return Array(result.prefix(limit))
    }

    /// 日本語モードで打たれたローマ字に対する英字候補。
    /// 入力そのままを常に出し、英単語として成立する場合は先頭大文字も出す。
    /// 補助セットの短い語 (ok / usb / pdf 等) は全大文字も出す。
    func englishCandidates(forRomaji raw: String) -> [String] {
        guard raw.count >= 2, raw.allSatisfy({ ($0.isASCII && $0.isLetter) || $0 == "'" }) else { return [] }
        var result = [raw]
        if isKnownWord(raw) {
            result.append(raw.prefix(1).uppercased() + String(raw.dropFirst()))
            if Self.supplementaryWords.contains(raw), raw.count <= 3 {
                let upper = raw.uppercased()
                if !result.contains(upper) { result.append(upper) }
            }
        }
        return result
    }

    /// 日本語の候補列に英字そのまま候補を差し込んだ結果と、差し込んだ英字候補
    /// そのものを返す (旧 VC.insertEnglishExtras の判定部)。読みに未変換の
    /// ローマ字が残っていて英単語として成立する綴りなら先頭 (「ok」→ おk に
    /// なる問題への対策)、完全にかな変換できる英単語なら2番手、それ以外は
    /// 3番手。英字候補は日本語変換の学習対象にしないため、呼び出し側は
    /// extras を記録して学習から外す。
    func insertingExtras(into list: [String], raw: String, kana: String)
        -> (merged: [String], extras: [String]) {
        let extras = englishCandidates(forRomaji: raw).filter { !list.contains($0) }
        guard !extras.isEmpty else { return (list, []) }
        var merged = list
        let position = shouldPromoteEnglishCandidate(raw: raw, kana: kana)
            ? 0
            : min(isKnownWord(raw) && raw.count >= 3 ? 1 : 2, merged.count)
        merged.insert(contentsOf: extras, at: position)
        return (merged, extras)
    }

    /// 組成全体が「英単語+日本語」の連結だった場合の分割候補 (例: okdatta →
    /// OKだった)。読み (kana) に未変換ローマ字が残っている場合にだけ発動する
    /// ので、完全にかな変換できる日本語 (あした・おかし等) では一切出ない。
    /// tailKana は残りのローマ字を読みに変換する関数 (組成エンジン側の仕事
    /// なので呼び出し側が渡す)。残りの読みにローマ字が残る分割は採用しない。
    /// 分割は最長一致の既知英単語を1つだけ使う。
    func segmentedExtras(raw: String, kana: String, tailKana: (String) -> String?) -> [String] {
        var reading = kana
        if reading.hasSuffix("n") { reading.removeLast() }
        guard reading.contains(where: { $0.isASCII && $0.isLetter }) else { return [] }
        guard raw.count >= 4, raw.allSatisfy({ $0.isASCII && $0.isLetter }),
              raw == raw.lowercased() else { return [] }
        for prefixLength in stride(from: raw.count - 2, through: 2, by: -1) {
            let prefix = String(raw.prefix(prefixLength))
            guard isKnownWord(prefix) else { continue }
            let remainder = String(raw.dropFirst(prefixLength))
            guard let tail = tailKana(remainder),
                  !tail.contains(where: { $0.isASCII && $0.isLetter }) else { continue }
            return englishCandidates(forRomaji: prefix).map { $0 + tail }
        }
        return []
    }

    /// 自動修正をかけてはいけない文脈か。メールアドレス・URL・ドット連結
    /// トークン（ドメイン、ファイル名等）の途中の単語は英単語として直して
    /// はいけない（実害: "rubbish@icloud" の後に "." を打つと icloud が
    /// cloud に化け、メールアドレスが入力できなかった）。
    /// 現在の単語を含むトークン（空白で区切られた1かたまり）内に "@" "." "/"
    /// があれば抑制する。単語の手前が空白か文頭の場合は抑制しない
    /// （直前の別の単語に "." 等があっても関係ない。バッチD §2: 以前は
    /// split が空の部分列を捨てるため、"Hello. teh" で直前の単語 "Hello."
    /// を見て誤って抑制していた）。空白にはタブ・改行も含む。
    static func isAutocorrectSuppressed(documentBefore: String, currentWord: String) -> Bool {
        func hasMarker<S: StringProtocol>(_ text: S) -> Bool {
            text.contains("@") || text.contains(".") || text.contains("/")
        }
        if hasMarker(currentWord) { return true }
        let beforeWord = documentBefore.dropLast(currentWord.count)
        // 単語の手前が文頭・空白なら、トークンの先頭部分は空 (抑制しない)。
        guard let last = beforeWord.last, !last.isWhitespace else { return false }
        let tokenHead = beforeWord.reversed().prefix { !$0.isWhitespace }
        return tokenHead.contains("@") || tokenHead.contains(".") || tokenHead.contains("/")
    }

    /// 区切り文字での自動修正の段取り (バッチA §9)。区切り文字は先に文書へ
    /// 挿入し、修正先の探索はその後 (バックグラウンド) で行う。
    /// 1. prepare: 区切り文字を挿入する「前」の文書で、対象語と抑制判定を
    ///    確定させる (抑制判定の入力が挿入で変わらないように)。
    /// 2. 区切り文字を挿入する (表示は探索を待たない)。
    /// 3. replacement: 修正先が届いた時点の文書が「対象語＋区切り文字」で
    ///    終わっている場合だけ置き換える。その間に別の打鍵があって文書が
    ///    変わっていれば修正しない (誤った位置を書き換えない)。
    ///
    /// 「.」の扱い (バッチD §3, 案A): 「.」はドメイン・ファイル名の区切りでも
    /// あるため、打った瞬間には直さない (icloud.com の icloud が cloud に化けない)。
    /// 判定は次の空白 (スペース・改行) を打った時点で prepareAfterPeriod が行い、
    /// トークンが「単語＋.」(文末のピリオド) のときだけ、その単語を直す。
    /// トークン内に他の "@" "." "/" があれば (teh.example など) 直さない。
    struct DeferredAutocorrect: Equatable {
        /// 修正対象の単語。
        let original: String
        /// 単語と区切り文字の間にあって、置き換え後もそのまま残す文字列
        /// (文末ピリオドを空白で確定する場合の "."。通常は空)。
        var suffix: String = ""
        /// 確定に使った区切り文字。
        let delimiter: String

        init(original: String, suffix: String = "", delimiter: String) {
            self.original = original
            self.suffix = suffix
            self.delimiter = delimiter
        }

        /// 「.」は即時修正の対象にしない (prepareAfterPeriod で次の空白のときに判定する)。
        static func triggersImmediately(_ delimiter: String) -> Bool {
            delimiter.count == 1 && "?!,".contains(delimiter)
        }

        static func prepare(documentBefore: String?, currentWord: String, delimiter: String) -> DeferredAutocorrect? {
            if let documentBefore,
               EnglishLexicon.isAutocorrectSuppressed(documentBefore: documentBefore, currentWord: currentWord) {
                return nil
            }
            guard currentWord.count >= 3,
                  currentWord.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "'") }) else { return nil }
            return DeferredAutocorrect(original: currentWord, delimiter: delimiter)
        }

        /// 空白 (whitespace) を打つ直前の文書が「…単語.」で終わるとき、その単語の
        /// 修正の段取りを返す。単語の判定には「.」を除いたトークンを使うので、
        /// "teh." は直り ("teh" の手前のトークン部分は空)、"teh.example." や
        /// "icloud.com." はトークン内に "." が残るので直らない。
        static func prepareAfterPeriod(documentBefore: String?, whitespace: String) -> DeferredAutocorrect? {
            guard let documentBefore, documentBefore.hasSuffix(".") else { return nil }
            let body = String(documentBefore.dropLast())
            var word = ""
            for character in body.reversed() {
                guard character.isLetter || character == "'" else { break }
                word.insert(character, at: word.startIndex)
            }
            guard !word.isEmpty,
                  let base = prepare(documentBefore: body, currentWord: word, delimiter: whitespace) else { return nil }
            return DeferredAutocorrect(original: base.original, suffix: ".", delimiter: whitespace)
        }

        /// 置き換え内容 (手前から消す文字数と、挿入する文字列)。適用できなければ nil。
        func replacement(documentBefore: String?, corrected: String) -> (deleteCount: Int, insert: String)? {
            let tail = suffix + delimiter
            guard corrected != original, let documentBefore,
                  documentBefore.hasSuffix(original + tail) else { return nil }
            // 対象語の直前が英字なら、別の語の一部になっている (安全側で修正しない)。
            let head = documentBefore.dropLast(original.count + tail.count)
            if let last = head.last, last.isLetter || last == "'" { return nil }
            return (original.count + tail.count, corrected + tail)
        }
    }

    /// 区切り文字での確定時に置き換えてよい確信がある場合だけ修正先を返す（スペースでは使わない）。
    /// 辞書にある単語・短すぎる単語は対象外。距離2は頻度が非常に高い語に限る。
    func autocorrect(for word: String) -> String? {
        guard word.count >= 3, !contains(word) else { return nil }
        if let best = corrections(for: word, limit: 1).first, frequency(of: best) >= 50 {
            return best
        }
        guard word.count <= Self.distance2MaxWordLength else { return nil }
        return distance2Correction(for: word)
    }

    // MARK: 距離2の探索 (バッチA §9)
    //
    // 旧実装は edits1(edits1(word)) の総当たりで、7文字の語では十万個規模の
    // 文字列生成＋辞書照合になっていた。新実装は「頻度 120 以上の語」だけの
    // 小さな表 (distance2Pool) を初期化時に作り、長さが ±2 以内の語について
    // 文字の袋距離 (下界) で大半を落としてから、制限なし Damerau–Levenshtein
    // 距離が 2 以下かを確かめる。
    //
    // 結果は旧実装と一致する: edits1 は 挿入・削除・置換・隣接転置 の1操作で、
    // その2回合成で届く語は「同じ4操作の制限なし DL 距離が 2 以下」の語と
    // 一致する (転置コスト1の2倍 ≥ 挿入+削除 のとき Lowrance–Wagner の DL は
    // 操作グラフ上の最短距離)。edits1 が挿入・置換に使う文字は a–z と ' だけ
    // なので、表もその文字だけから成る語に限る。同頻度の場合だけは旧実装が
    // Set の列挙順 (非決定的) に依存していたので、辞書順で最小の語に固定した。

    static let distance2MaxWordLength = 7
    static let distance2MinFrequency = 120
    private static let distance2Alphabet = 27  // a–z と '

    /// 文字を 0..<27 の添字へ写す (a–z → 0–25, ' → 26)。対象外の文字は nil。
    private static func alphabetIndex(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 0x61...0x7A: return UInt8(scalar.value - 0x61)
        case 0x27: return 26
        default: return nil
        }
    }

    private static func alphabetIndices(_ word: String) -> [UInt8]? {
        var result: [UInt8] = []
        result.reserveCapacity(word.unicodeScalars.count)
        for scalar in word.unicodeScalars {
            guard let index = alphabetIndex(scalar) else { return nil }
            result.append(index)
        }
        return result
    }

    struct Distance2Entry {
        let word: String
        let letters: [UInt8]
        let frequency: Int
    }

    /// 頻度 120 以上・長さ 1〜9・a–z と ' だけの語を長さ別に持つ表。
    /// 添字は語の長さ。語は辞書順 (words が辞書順のため)。
    static func makeDistance2Pool(words: [String], frequencies: [Int]) -> [[Distance2Entry]] {
        let maxLength = distance2MaxWordLength + 2
        var pool = [[Distance2Entry]](repeating: [], count: maxLength + 1)
        for (word, frequency) in zip(words, frequencies) where frequency >= distance2MinFrequency {
            let length = word.unicodeScalars.count
            guard length >= 1, length <= maxLength, let letters = alphabetIndices(word) else { continue }
            pool[length].append(Distance2Entry(word: word, letters: letters, frequency: frequency))
        }
        return pool
    }

    /// 距離2以内で最も頻度の高い語 (頻度 120 以上)。同頻度は辞書順で最小。
    func distance2Correction(for word: String) -> String? {
        guard let typed = Self.alphabetIndices(word), !typed.isEmpty,
              typed.count <= Self.distance2MaxWordLength else { return nil }
        let length = typed.count
        var typedCounts = [Int](repeating: 0, count: Self.distance2Alphabet)
        for letter in typed { typedCounts[Int(letter)] += 1 }
        var counts = typedCounts
        var scratch = Self.DamerauScratch()
        var best: Distance2Entry?
        for candidateLength in max(1, length - 2)...min(distance2Pool.count - 1, length + 2) {
            for entry in distance2Pool[candidateLength] {
                if let current = best, entry.frequency <= current.frequency {
                    // 同頻度なら辞書順で先の語を残す (表は辞書順だが長さ別なので比較が要る)。
                    if entry.frequency < current.frequency || entry.word >= current.word { continue }
                }
                guard entry.letters != typed else { continue }
                // 袋距離 (文字の過不足の大きい方) は DL 距離の下界。
                for i in counts.indices { counts[i] = typedCounts[i] }
                for letter in entry.letters { counts[Int(letter)] -= 1 }
                var surplus = 0, deficit = 0
                for value in counts { if value > 0 { surplus += value } else { deficit -= value } }
                guard max(surplus, deficit) <= 2 else { continue }
                guard scratch.distance(typed, entry.letters, alphabet: Self.distance2Alphabet) <= 2 else { continue }
                best = entry
            }
        }
        return best?.word
    }

    /// 制限なし Damerau–Levenshtein 距離 (Lowrance–Wagner)。作業領域を
    /// 使い回して、候補ごとの配列確保を避ける。
    struct DamerauScratch {
        private var table: [Int] = []
        private var lastRow: [Int] = []

        mutating func distance(_ a: [UInt8], _ b: [UInt8], alphabet: Int) -> Int {
            let n = a.count, m = b.count
            let width = m + 2
            let infinity = n + m
            if table.count < (n + 2) * width { table = [Int](repeating: 0, count: (n + 2) * width) }
            if lastRow.count < alphabet { lastRow = [Int](repeating: 0, count: alphabet) }
            for i in 0..<alphabet { lastRow[i] = 0 }
            table[0] = infinity
            for i in 0...n { table[(i + 1) * width] = infinity; table[(i + 1) * width + 1] = i }
            for j in 0...m { table[j + 1] = infinity; table[width + j + 1] = j }
            if n == 0 { return m }
            if m == 0 { return n }
            for i in 1...n {
                var lastMatchColumn = 0
                for j in 1...m {
                    let i1 = lastRow[Int(b[j - 1])]
                    let j1 = lastMatchColumn
                    let cost: Int
                    if a[i - 1] == b[j - 1] { cost = 0; lastMatchColumn = j } else { cost = 1 }
                    let substitution = table[i * width + j] + cost
                    let insertion = table[(i + 1) * width + j] + 1
                    let deletion = table[i * width + j + 1] + 1
                    let transposition = table[i1 * width + j1] + (i - i1 - 1) + 1 + (j - j1 - 1)
                    table[(i + 1) * width + j + 1] = min(substitution, insertion, deletion, transposition)
                }
                lastRow[Int(a[i - 1])] = i
            }
            return table[(n + 1) * width + m + 1]
        }
    }

    /// 旧実装 (edits1 の2回合成の総当たり)。結果の一致を検証するテスト専用。
    func bruteForceDistance2Correction(for word: String) -> String? {
        var best: (String, Int)?
        for middle in Self.edits1(word) {
            for candidate in Self.edits1(middle) where candidate != word {
                guard let frequency = frequencyMap[candidate], frequency >= Self.distance2MinFrequency else { continue }
                if best == nil || frequency > best!.1 || (frequency == best!.1 && candidate < best!.0) {
                    best = (candidate, frequency)
                }
            }
        }
        return best?.0
    }

    /// 削除・転置・置換・挿入による編集距離1の文字列すべて。
    private static func edits1(_ word: String) -> Set<String> {
        let letters = Array("abcdefghijklmnopqrstuvwxyz'")
        let chars = Array(word)
        var result = Set<String>()
        for i in chars.indices {
            var deleted = chars
            deleted.remove(at: i)
            result.insert(String(deleted))
            if i + 1 < chars.count {
                var swapped = chars
                swapped.swapAt(i, i + 1)
                result.insert(String(swapped))
            }
            for letter in letters {
                var replaced = chars
                replaced[i] = letter
                result.insert(String(replaced))
                var inserted = chars
                inserted.insert(letter, at: i)
                result.insert(String(inserted))
            }
        }
        for letter in letters {
            result.insert(word + String(letter))
        }
        return result
    }
}

private final class BundleAnchor {}
