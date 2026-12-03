import Foundation

// MARK: - ユーザー辞書
//
// 利用者が自分で登録する単語 (表記とよみの対)。人名・地名・推しの名前など、
// 辞書パックでも変換学習でもカバーしきれない語彙のための基本機能で、
// 有料機能の対象にはしない (購入状態に一切依存しない)。
//
// 設計:
// - 保存先は辞書パック設定・選択履歴と同じ App Group の共有 UserDefaults。
//   ホストアプリで編集し、キーボードは変換のたびに変更トークンを確かめ、
//   変わっていたときだけ読み直す (バッチF §8。アプリ側の編集が次に
//   キーボードを開いたときではなく即座に効く点は従来どおり)。
// - 変換への組み込みは辞書パックの索引 (DictionaryPackData) をそのまま
//   使う。登録内容を TSV にして parse へ渡すだけなので、完全一致の
//   引き方も前方一致の予測も、パックと同一の検証済みコードで動く。
// - 候補列では SNS パックの先頭固定よりさらに前に固定する。ユーザーが
//   明示的に登録した語彙は本人の意図が最も明確なため。統合は変換・
//   リランクの後段で行うので、並び替えや学習で後ろへ送られることはない
//   (SNS の先頭固定と同じ扱い。選択履歴だけは「直近の確定」という
//   別種の意図として従来どおり最終段で勝つ)。

struct UserDictionaryEntry: Codable, Equatable {
    /// よみ (ひらがなに正規化して保持する)。
    var reading: String
    /// 表記 (変換候補として出す文字列そのもの)。
    var surface: String
}

/// 登録・編集の検証で弾く理由。UI 側の案内文の出し分けに使う。
enum UserDictionaryError: Equatable {
    case invalidReading
    case invalidSurface
    case duplicate
    case full
}

final class UserDictionaryStore {
    static let storageKey = "userDictionary.entries.v1"
    /// App Group (DictionaryPackStore / SelectionHistoryStore と一致させること)。
    static let appGroupIdentifier = "group.jp.onejpkey.NumberKey"
    /// 登録件数の上限。個人の辞書としては十分な数で、索引の再構築
    /// (変換のたびの読み直し) が知覚できない範囲に収める。
    static let maxEntries = 500
    static let maxReadingLength = 32
    static let maxSurfaceLength = 32

    private let defaults: UserDefaults
    private(set) var entries: [UserDictionaryEntry] = []

    /// 通常の初期化。App Group が使えれば共有側、使えなければ
    /// .standard にフォールバックする (ClipboardHistoryStore と同じ)。
    convenience init() {
        if let suite = UserDefaults(suiteName: Self.appGroupIdentifier) {
            self.init(defaults: suite)
        } else {
            self.init(defaults: .standard)
        }
    }

    /// 変更トークン (バッチF §8)。保存のたびに新しい UUID を「本体の後に」
    /// 書く。読む側は「トークン → 本体」の順に読み、トークンが前回と同じなら
    /// デコード・正規化を省く (SelectionHistoryStore と同じ規則)。
    static let tokenKey = "userDictionary.entries.v1.token"
    private var loadedToken: String?
    /// JSON デコード＋正規化を行った回数 (テスト用)。
    private(set) var loadCount = 0

    init(defaults: UserDefaults) {
        self.defaults = defaults
        reload()
    }

    /// 無条件に読み直す (CRUD の直前・パネル表示時など、従来どおりの経路)。
    func reload() {
        loadedToken = defaults.string(forKey: Self.tokenKey)
        loadCount += 1
        entries = Self.load(from: defaults)
    }

    /// 変更トークンが前回の読み込みから変わっているときだけ読み直す
    /// (変換完了ごとの経路用, バッチF §8)。読み直したら true。
    @discardableResult
    func reloadIfChanged() -> Bool {
        guard defaults.string(forKey: Self.tokenKey) != loadedToken else { return false }
        reload()
        return true
    }

    private static func load(from defaults: UserDefaults) -> [UserDictionaryEntry] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([UserDictionaryEntry].self, from: data)
        else { return [] }
        return sanitized(decoded)
    }

    /// 保存済みデータの正規化。壊れた・重複した・不正なエントリは
    /// 読み込み時に落とし、登録順は保持する。
    private static func sanitized(_ raw: [UserDictionaryEntry]) -> [UserDictionaryEntry] {
        var result: [UserDictionaryEntry] = []
        // 重複判定は Set で行う (線形照合だと最大500件で O(n²), バッチF §8)。
        var seen = Set<String>()
        for entry in raw {
            let normalized = UserDictionaryEntry(
                reading: normalizedReading(entry.reading),
                surface: normalizedSurface(entry.surface))
            guard isValidReading(normalized.reading), isValidSurface(normalized.surface),
                  seen.insert(normalized.reading + "\t" + normalized.surface).inserted else { continue }
            result.append(normalized)
            if result.count >= maxEntries { break }
        }
        return result
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.storageKey)
            // 本体の後にトークンを書く (読む側の変更検知, バッチF §8)。
            // 自分の書き込みは entries に反映済みなので、読み直しは不要。
            let token = UUID().uuidString
            defaults.set(token, forKey: Self.tokenKey)
            loadedToken = token
        }
    }

    // MARK: 正規化と検証

    /// よみの正規化。前後の空白を取り、カタカナをひらがなへそろえる
    /// (変換対象はひらがなで来るため、索引キーはひらがなで統一する)。
    /// applyingTransform (.hiraganaToKatakana の逆) は使わない: ICU の
    /// 変換は長音符 ー を直前の母音へ展開してしまう (タワー → たわあ)
    /// ため、読みが変わってしまう。カタカナの範囲だけをコードポイント
    /// のずらしで写し、ー と ・ はそのまま残す。
    ///
    /// バッチF §22: ずらしの前に次の2段を行う。
    /// 1. 半角カナ (U+FF61–U+FF9F) だけを1文字ずつ互換分解 (NFKC) で全角へ
    ///    写す (ｶ → カ、ﾞ → 結合濁点 U+3099、ｰ → ー)。文字列全体には NFKC を
    ///    かけない (全角英数などほかの文字まで書き換わるため)。
    /// 2. 全体を NFC で合成する。分離表記の濁点・半濁点 (か + U+3099) は
    ///    合成済み (が) になり、変換対象 (合成済みのかな) と一致する。
    ///    NFC は長音符 ー・中黒 ・ に影響しない。
    /// ヷヸヹヺ (U+30F7–U+30FA。ﾜﾞ も NFC でここへ合成される) とヽヾ は
    /// ひらがなに対応する合成済み文字が無い・ローマ字/フリック入力の変換
    /// 対象に現れないため写さず、isValidReading で .invalidReading になる。
    static func normalizedReading(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var widened = ""
        for scalar in trimmed.unicodeScalars {
            if (0xFF61...0xFF9F).contains(scalar.value) {
                widened += String(Character(scalar)).decomposedStringWithCompatibilityMapping
            } else {
                widened.unicodeScalars.append(scalar)
            }
        }
        var scalars = String.UnicodeScalarView()
        for scalar in widened.precomposedStringWithCanonicalMapping.unicodeScalars {
            if (0x30A1...0x30F6).contains(scalar.value),
               let mapped = UnicodeScalar(scalar.value - 0x60) {
                scalars.append(mapped)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// 表記の正規化。前後の空白・改行だけを取り除く (中身は自由)。
    static func normalizedSurface(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// よみとして受理できるか。ひらがなと長音符・中黒だけを許す。
    /// 漢字やローマ字のよみは、変換対象 (かな文字列) と一致せず
    /// 永遠に候補へ出ないので、登録時点で弾く。
    /// 許可するのは「ひらがなとして割り当て済みのコードポイント」だけで、
    /// ひらがなブロック内の未割当 (U+3040、U+3097、U+3098) は弾く (バッチF §22)。
    static func isValidReading(_ reading: String) -> Bool {
        guard !reading.isEmpty, reading.count <= maxReadingLength else { return false }
        return reading.unicodeScalars.allSatisfy { scalar in
            (0x3041...0x3096).contains(scalar.value)  // ぁ〜ゖ
                || (0x3099...0x309F).contains(scalar.value)  // 濁点・半濁点 (結合/非結合)・ゝゞ・ゟ
                || scalar.value == 0x30FC  // ー (長音符)
                || scalar.value == 0x30FB  // ・ (中黒)
        }
    }

    /// 表記として受理できるか。空と制御文字 (改行・タブを含む) は不可。
    /// TSV 経由で索引化するため、タブと改行は構造を壊すので特に弾く。
    static func isValidSurface(_ surface: String) -> Bool {
        guard !surface.isEmpty, surface.count <= maxSurfaceLength else { return false }
        return !surface.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// 登録・編集の検証。問題があれば理由を返し、無ければ nil。
    /// - Parameter excludingIndex: 編集時に、その位置の自分自身を
    ///   重複判定から外すために指定する。
    static func validationError(reading rawReading: String, surface rawSurface: String,
                                entries: [UserDictionaryEntry], excludingIndex: Int? = nil) -> UserDictionaryError? {
        let reading = normalizedReading(rawReading)
        let surface = normalizedSurface(rawSurface)
        guard isValidReading(reading) else { return .invalidReading }
        guard isValidSurface(surface) else { return .invalidSurface }
        let candidate = UserDictionaryEntry(reading: reading, surface: surface)
        for (index, entry) in entries.enumerated() where entry == candidate {
            if index != excludingIndex { return .duplicate }
        }
        if excludingIndex == nil, entries.count >= maxEntries { return .full }
        return nil
    }

    // MARK: CRUD
    //
    // バッチB §5: 保存先はアプリとキーボード (別プロセス) が共有するため、
    // メモリ上の entries は他方の変更を知らないことがある。すべての変更
    // メソッドは変更の直前に reload し、検証 (重複・上限・よみ) もその最新の
    // 一覧に対して行う。位置で受け取る update / remove / move は、位置を
    // 「reload 前の一覧での位置」とみなして内容 (よみ＋表記) に読み替え、
    // reload 後の一覧で同じ内容を探して適用する (エントリは重複しないので
    // 内容で一意に決まる)。見つからなければ (別プロセスで削除・変更済み)
    // 無音で失敗し、ずれた位置の別エントリには決して適用しない。
    // 同時変更は後勝ちだが、後から保存する側は先の保存を reload で読んで
    // いるので、片方の変更が丸ごと消えることはない。

    @discardableResult
    func add(reading: String, surface: String) -> Bool {
        reload()
        guard Self.validationError(reading: reading, surface: surface, entries: entries) == nil
        else { return false }
        entries.append(UserDictionaryEntry(
            reading: Self.normalizedReading(reading),
            surface: Self.normalizedSurface(surface)))
        persist()
        return true
    }

    /// 位置で指定する編集。位置は reload 前の一覧 (呼び出し側が見ていた一覧) での位置。
    @discardableResult
    func update(at index: Int, reading: String, surface: String) -> Bool {
        guard entries.indices.contains(index) else { return false }
        return update(entries[index], reading: reading, surface: surface)
    }

    /// 内容で指定する編集 (ストア内部用)。original が最新の一覧に無ければ false (何も書き換えない)。
    private func update(_ original: UserDictionaryEntry, reading: String, surface: String) -> Bool {
        reload()
        guard let index = entries.firstIndex(of: original),
              Self.validationError(reading: reading, surface: surface,
                                   entries: entries, excludingIndex: index) == nil
        else { return false }
        entries[index] = UserDictionaryEntry(
            reading: Self.normalizedReading(reading),
            surface: Self.normalizedSurface(surface))
        persist()
        return true
    }

    /// 位置で指定する削除。位置は reload 前の一覧での位置。
    func remove(at index: Int) {
        guard entries.indices.contains(index) else { return }
        remove(entries[index])
    }

    /// 内容で指定する削除 (ストア内部用)。最新の一覧に無ければ何もしない。
    private func remove(_ entry: UserDictionaryEntry) {
        reload()
        guard let index = entries.firstIndex(of: entry) else { return }
        entries.remove(at: index)
        persist()
    }

    /// 位置で指定する並べ替え (移動元の要素を、移動先の要素の位置へ)。
    /// 位置は reload 前の一覧での位置で、内容に読み替えて適用する。
    func move(from source: Int, to destination: Int) {
        guard entries.indices.contains(source), entries.indices.contains(destination),
              source != destination else { return }
        move(entries[source], to: entries[destination])
    }

    /// 内容で指定する並べ替え: item を、最新の一覧で target が今ある位置へ
    /// 移す (target は item の移動方向へ1つずれる)。どちらかが最新の一覧に
    /// 無ければ何もしない (ストア内部用)。
    private func move(_ item: UserDictionaryEntry, to target: UserDictionaryEntry) {
        reload()
        guard item != target,
              let source = entries.firstIndex(of: item),
              let destination = entries.firstIndex(of: target) else { return }
        let moved = entries.remove(at: source)
        entries.insert(moved, at: destination)
        persist()
    }

    // MARK: 変換用データ

    /// 登録内容から辞書パックと同じ索引を組み立てる。エントリが
    /// 無ければ空のデータを返す (候補への影響は一切無くなる)。
    func packData() -> DictionaryPackData {
        guard !entries.isEmpty else { return DictionaryPackData() }
        let tsv = entries.map { "\($0.reading)\t\($0.surface)" }.joined(separator: "\n")
        return DictionaryPackData.parse(Data(tsv.utf8))
    }
}

// MARK: - 候補列への統合 (UIKit 非依存・テスト対象)

enum UserDictionaryCandidates {
    /// 完全一致したユーザー辞書候補を、候補列の最先頭へ固定する。
    /// 辞書パック統合 (SNS 先頭固定) の結果に対して適用する前提で、
    /// SNS 候補よりも前に来る。重複は作らない。
    static func pinningExact(_ exact: [String], into candidates: [String]) -> [String] {
        var pinned: [String] = []
        for surface in exact where !pinned.contains(surface) { pinned.append(surface) }
        guard !pinned.isEmpty else { return candidates }
        return pinned + candidates.filter { !pinned.contains($0) }
    }

    /// 前方一致の予測帯の統合。ユーザー辞書の予測を先頭に置き、
    /// 残りの枠を辞書パックの予測で埋める (合計 limit 件まで)。
    static func mergingPredictions(user: [String], packs: [String], limit: Int = 10) -> [String] {
        var result: [String] = []
        for surface in user + packs where !result.contains(surface) {
            result.append(surface)
            if result.count >= limit { break }
        }
        return result
    }
}
