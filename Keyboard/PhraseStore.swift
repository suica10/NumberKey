import Foundation

// MARK: - PhraseBook
//
// 定型文はキーボード拡張自身の領域に保存する。
//
// 以前の実装は本体アプリと拡張で App Group の共有 UserDefaults を使っていたため、
// 再署名で App Group を含むプロファイルが外れると、本体で編集した定型文が
// キーボードへ届かなくなり、しかも双方が黙って各自の .standard へフォールバックして
// 食い違うのが見えなかった。
// 定型文の登録・編集をキーボード内で完結させ、拡張自身の UserDefaults.standard に
// 保存すれば、署名方法に依存する共有経路がそもそも存在しない。再署名しても壊れない。

struct PhraseBook: Codable, Equatable {
    var phrases: [String] = []

    static let maxCount = 20
    static let maxLength = 100

    static func isValidPhrase(_ text: String) -> Bool {
        // 改行 (\n) は定型文の中身として正当なので制御文字から除外する。
        // それ以外の制御文字（タブ等）は従来どおり不可。
        !text.isEmpty
            && text.count <= maxLength
            && !text.unicodeScalars.contains(where: { $0 != "\n" && CharacterSet.controlCharacters.contains($0) })
    }

    /// 保存前に通す正規化。空文字と不正な文字列を落とし、上限件数で切る。
    var sanitized: PhraseBook {
        PhraseBook(phrases: Array(phrases.filter(Self.isValidPhrase).prefix(Self.maxCount)))
    }
}

// MARK: - TextBuffer
//
// 定型文の入力先になるテキストバッファの中核（UIKit非依存）。
// 変換中の未確定文字列（marked）と確定済み文字列を分けて持ち、
// BufferDocument が KeyboardDocument プロトコルへ橋渡しする。

struct TextBuffer: Equatable {
    private(set) var committed = ""
    private(set) var marked = ""
    /// committed 内のカーソル位置（文字数）。挿入・削除・未確定テキストは
    /// すべてこの位置を基点にする（従来は末尾固定だった）。
    private(set) var cursor = 0

    /// 画面表示用。未確定テキストはカーソル位置に差し込んで表示する。
    var displayText: String {
        let idx = committed.index(committed.startIndex, offsetBy: cursor)
        return String(committed[..<idx]) + marked + String(committed[idx...])
    }
    /// 表示上のカーソル位置（displayText 内の文字オフセット）。
    /// 未確定テキストはカーソル位置にあるので、その末尾がカーソルになる。
    var displayCursorOffset: Int { cursor + marked.count }
    var isEmpty: Bool { committed.isEmpty && marked.isEmpty }

    /// 既存テキストで初期化する（定型文の編集用）。カーソルは末尾。
    mutating func load(_ text: String) {
        committed = text
        marked = ""
        cursor = text.count
    }

    mutating func setMarked(_ text: String) { marked = text }

    /// 未確定文字列をカーソル位置へ畳む（unmarkText の意味）。
    mutating func unmark() {
        insertIntoCommitted(marked)
        marked = ""
    }

    mutating func insert(_ text: String) {
        if !marked.isEmpty { unmark() }
        insertIntoCommitted(text)
    }

    private mutating func insertIntoCommitted(_ text: String) {
        let idx = committed.index(committed.startIndex, offsetBy: cursor)
        committed.insert(contentsOf: text, at: idx)
        cursor += text.count
    }

    mutating func deleteBackward() {
        if !marked.isEmpty { marked.removeLast() }
        else if cursor > 0 {
            let idx = committed.index(committed.startIndex, offsetBy: cursor - 1)
            committed.remove(at: idx)
            cursor -= 1
        }
    }

    /// カーソルを前後に動かす。範囲外には出ない。
    /// 未確定テキストがある間の移動は変換側のカーソルが担当するので、
    /// ここは確定済みテキスト内だけを動く。
    mutating func moveCursor(_ offset: Int) {
        cursor = min(max(cursor + offset, 0), committed.count)
    }

    /// 保存用に未確定を畳んだ最終文字列。
    func finalText() -> String { displayText }
}

// MARK: - PhraseVariables (バッチL: 定型文の日時変数展開)

enum PhraseVariables {
    /// 定型文編集パネルの挿入チップに表示する変数一覧。
    static let placeholders: [String] = [
        "{yyyy/mm/dd}",
        "{yyyy-mm-dd}",
        "{yyyy年m月d日}",
        "{mm/dd}",
        "{HH:mm}",
    ]

    /// 挿入時・プレビュー時に日時プレースホルダを端末のローカル日時で展開する。
    /// 未知の `{...}` はそのまま残し、プレースホルダを含まない文字列は無変更で返す。
    static func expand(
        _ text: String,
        date: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        guard text.contains("{") else { return text }
        var cal = calendar
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let y = comps.year ?? 0
        let m = comps.month ?? 0
        let d = comps.day ?? 0
        let h = comps.hour ?? 0
        let min = comps.minute ?? 0

        let y4 = String(format: "%04d", y)
        let m2 = String(format: "%02d", m)
        let d2 = String(format: "%02d", d)
        let h2 = String(format: "%02d", h)
        let min2 = String(format: "%02d", min)

        let replacements: [(String, String)] = [
            ("{yyyy/mm/dd}", "\(y4)/\(m2)/\(d2)"),
            ("{yyyy-mm-dd}", "\(y4)-\(m2)-\(d2)"),
            ("{yyyy年m月d日}", "\(y4)年\(m)月\(d)日"),
            ("{mm/dd}", "\(m2)/\(d2)"),
            ("{HH:mm}", "\(h2):\(min2)"),
        ]
        var result = text
        for (token, value) in replacements where result.contains(token) {
            result = result.replacingOccurrences(of: token, with: value)
        }
        return result
    }
}

// MARK: - PhraseStore

final class PhraseStore {
    static let storageKey = "phrases.v2"
    private static let legacyImportedKey = "phrases.v2.legacyImported"
    /// 空のまま保存された定型文を一度だけサンプルで立て直した記録。
    private static let emptyReseedKey = "phrases.v2.emptyReseeded"
    /// 初回起動時のサンプル（バッチL: 先頭に日時変数 `{yyyy/mm/dd}` を同梱）。
    static let seedPhrases = [
        "{yyyy/mm/dd}",
        "よろしくお願いします。",
        "ありがとうございます。",
        "お世話になっております。",
        "確認しました。",
        "後ほどご連絡します。"
    ]

    private let defaults: UserDefaults
    private(set) var book: PhraseBook

    /// - Parameters:
    ///   - defaults: 拡張自身の保存領域。呼び出し側は必ず `.standard`（拡張自身の
    ///     コンテナ）を渡すこと。App Group の suite は使わない。
    ///   - legacyPhrases: 旧実装（共有 LayoutSettings）からの移行用に、旧定型文を
    ///     一度だけ読み出すクロージャ。読めなければ nil を返してよい（その場合は
    ///     サンプルで初期化する。全削除済みの場合は空の配列が返るので尊重される）。
    init(defaults: UserDefaults = .standard, legacyPhrases: () -> [String]? = { nil }) {
        self.defaults = defaults
        let hadStoredBook: Bool
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode(PhraseBook.self, from: data) {
            book = decoded.sanitized
            hadStoredBook = true
        } else {
            hadStoredBook = false
            book = PhraseBook()
            if !defaults.bool(forKey: Self.legacyImportedKey) {
                book = legacyPhrases().map { PhraseBook(phrases: $0).sanitized }
                    ?? PhraseBook(phrases: Self.seedPhrases)
                persist()
                defaults.set(true, forKey: Self.legacyImportedKey)
            }
        }
        // 空の本が保存されたまま固定される経路があった（初期の移行で空リストを
        // 取り込んだ、等）。保存済みの本が空なら一度だけサンプルで立て直す。
        // 立て直し後はフラグが立つので、利用者が意図して全消しした場合は
        // その後の起動で再補充されることはない。
        if hadStoredBook && book.phrases.isEmpty && !defaults.bool(forKey: Self.emptyReseedKey) {
            book = PhraseBook(phrases: Self.seedPhrases)
            persist()
        }
        if !book.phrases.isEmpty {
            defaults.set(true, forKey: Self.emptyReseedKey)
        }
    }

    var phrases: [String] { book.phrases }

    func reload() {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode(PhraseBook.self, from: data) else { return }
        book = decoded.sanitized
    }

    /// 保存前の正規化。改行コードを \n にそろえ（中の改行は維持する）、
    /// 前後の空白・改行だけを取り除く。
    private static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func add(_ text: String) -> Bool {
        let candidate = Self.normalize(text)
        guard PhraseBook.isValidPhrase(candidate), book.phrases.count < PhraseBook.maxCount else { return false }
        book.phrases.append(candidate)
        persist()
        return true
    }

    @discardableResult
    func update(at index: Int, _ text: String) -> Bool {
        guard book.phrases.indices.contains(index) else { return false }
        let candidate = Self.normalize(text)
        guard PhraseBook.isValidPhrase(candidate) else { return false }
        book.phrases[index] = candidate
        persist()
        return true
    }

    func remove(at index: Int) {
        guard book.phrases.indices.contains(index) else { return }
        book.phrases.remove(at: index)
        persist()
    }

    func move(from source: Int, to destination: Int) {
        guard book.phrases.indices.contains(source),
              book.phrases.indices.contains(destination),
              source != destination else { return }
        let item = book.phrases.remove(at: source)
        book.phrases.insert(item, at: destination)
        persist()
    }

    private func persist() {
        book = book.sanitized
        if let data = try? JSONEncoder().encode(book) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
