import Foundation

// MARK: - 選択履歴 (先頭固定)
//
// ユーザーが一度確定した候補を、同じ読みの次回変換で候補列の先頭に
// 並べる (ユーザーの要望: 「一度変換した文字は左から並べれない？」)。
//
// 変換器側の学習 (ConversionService.learn) は従来どおり別に働くが、
// その効果は後段の LM リランクで押し戻され得る。履歴の固定は
// リランク・常用調整・辞書パック統合のすべてが終わった最終段で
// 行い、優先順位は 履歴 > SNS 先頭固定 > その他 とする。
//
// 保存するのは「読み (変換対象のかな文字列そのもの) → 確定した候補」
// の対だけで、ホスト側のテキストや前後の文脈は一切読まない・送らない。
// 保存先は辞書パック設定と同じ App Group の共有 UserDefaults
// (端末内のみ、ネットワーク送信なし)。

// 変更検知と保存 (バッチF §8 / §19):
// - 全読み (最大500件の [[String]]) は、変更トークン (storageKey + ".token")
//   が前回の読み込みから変わったときだけ行う。変化が無ければメモリ上の
//   一覧を使い回す。トークンは保存のたびに新しい UUID にする (連番だと
//   アプリとキーボードが同時に書いたときに同じ値になり、変化を見逃す)。
// - 書き込みは「本体 → トークン」の順、読み込みは「トークン → 本体」の順。
//   この順序なら、古いトークンと新しい本体の組を覚えることはあっても
//   (次回トークン不一致で読み直すだけ)、新しいトークンと古い本体の組を
//   覚えて変化を見逃し続けることは無い。
// - asynchronousSave: true (キーボード) では、メモリ上の一覧は record の
//   その場で更新し、UserDefaults への書き込みだけを専用の直列キューで行う。
//   直列キューなので保存の順序は記録の順序どおりで、各保存はその時点の
//   一覧全体を書くため、最後の保存が最新の内容になる (欠落・逆転なし)。
//   保存待ちがある間は、トークンが自分の書きかけと食い違っても読み直さない
//   (メモリ上の一覧の方が新しい)。flush() で保存待ちを書き切れる。
final class SelectionHistoryStore: @unchecked Sendable {
    private static let storageKey = "selectionHistory.v1"
    private static let tokenKey = "selectionHistory.v1.token"
    /// App Group (DictionaryPackStore / PurchaseFlags と一致させること)。
    private static let appGroupIdentifier = "group.jp.onejpkey.NumberKey"
    /// 1つの読みに保持する候補の上限 (新しい順)。
    static let maxChoicesPerReading = 3
    /// 保持する読みの総数の上限。記録の新しい順に保持し、古いものから捨てる。
    static let maxReadings = 500

    private let defaults: UserDefaults
    private let asynchronousSave: Bool
    private let saveQueue = DispatchQueue(label: "jp.onejpkey.NumberKey.selectionHistory", qos: .utility)
    /// cache / cachedToken / pendingSaves は lock で守る (保存キューからも触る)。
    private let lock = NSLock()
    private var cache: [[String]]?
    private var cachedToken: String?
    private var pendingSaves = 0
    /// UserDefaults から全読みした回数 (テスト用)。
    private(set) var fullLoadCount = 0

    /// - Parameters:
    ///   - defaults: 読み書き先。`nil` なら App Group の共有スイート
    ///     (取得できなければ .standard にフォールバック)。
    ///   - asynchronousSave: true なら保存を直列キューで行う (キーボード用)。
    init(defaults: UserDefaults? = nil, asynchronousSave: Bool = false) {
        self.defaults = defaults ?? UserDefaults(suiteName: Self.appGroupIdentifier) ?? .standard
        self.asynchronousSave = asynchronousSave
    }

    // 保存形式: [[String]]。各要素は [読み, 第1候補, 第2候補, ...] で、
    // 要素 (読み) の並びも候補の並びも「記録が新しい順」。
    /// 現在の一覧。変更トークンが変わっていなければメモリ上のものを返す。
    /// lock を取った状態で呼ぶこと。
    private func currentEntriesLocked() -> [[String]] {
        if let cache, pendingSaves > 0 { return cache }
        let token = defaults.string(forKey: Self.tokenKey)
        if let cache, token == cachedToken { return cache }
        fullLoadCount += 1
        let loaded = (defaults.array(forKey: Self.storageKey) ?? []).compactMap { $0 as? [String] }
        cache = loaded
        cachedToken = token
        return loaded
    }

    private func save(_ entries: [[String]]) {
        let token = UUID().uuidString
        lock.lock()
        cache = entries
        cachedToken = token
        guard asynchronousSave else {
            lock.unlock()
            defaults.set(entries, forKey: Self.storageKey)
            defaults.set(token, forKey: Self.tokenKey)
            return
        }
        pendingSaves += 1
        lock.unlock()
        saveQueue.async { [self] in
            defaults.set(entries, forKey: Self.storageKey)
            defaults.set(token, forKey: Self.tokenKey)
            lock.lock(); pendingSaves -= 1; lock.unlock()
        }
    }

    /// 保存待ちを書き切るまで待つ (キーボードを閉じるとき・テスト用)。
    func flush() {
        saveQueue.sync {}
    }

    /// 選択履歴をすべて消去する (バッチK3: 学習リセット)。
    /// 先行する非同期保存を書き切った上で共有 UserDefaults とキャッシュを空にし、トークンを更新する。
    func clear() {
        flush()
        let token = UUID().uuidString
        lock.lock()
        cache = []
        cachedToken = token
        lock.unlock()
        defaults.removeObject(forKey: Self.storageKey)
        defaults.set(token, forKey: Self.tokenKey)
    }

    /// 確定を記録する。同じ読み・同じ候補の再記録は順位の更新だけになる。
    func record(reading: String, choice: String) {
        guard !reading.isEmpty, !choice.isEmpty else { return }
        lock.lock()
        var entries = currentEntriesLocked()
        lock.unlock()
        var choices: [String] = []
        if let index = entries.firstIndex(where: { $0.first == reading }) {
            choices = Array(entries.remove(at: index).dropFirst())
        }
        choices.removeAll { $0 == choice }
        choices.insert(choice, at: 0)
        choices = Array(choices.prefix(Self.maxChoicesPerReading))
        entries.insert([reading] + choices, at: 0)
        if entries.count > Self.maxReadings {
            entries = Array(entries.prefix(Self.maxReadings))
        }
        save(entries)
    }

    /// 読みに対する記録済み候補 (新しい順)。記録が無ければ空。
    func choices(for reading: String) -> [String] {
        lock.lock()
        let entries = currentEntriesLocked()
        lock.unlock()
        guard let entry = entries.first(where: { $0.first == reading }) else { return [] }
        return Array(entry.dropFirst())
    }

    /// 履歴候補を候補列の先頭へ寄せる (VC の候補統合の最終段)。
    /// 候補列に実在する候補だけを動かし、履歴にあっても変換器が今回
    /// 出していない候補は注入しない。履歴が無い・該当が無ければ
    /// 入力の順序をそのまま返す。
    /// バッチK3: 読みの非 ASCII 文字数が 8 以上かつ変換済み候補が存在するとき、
    /// 無変換候補 (読みそのまま / 全カタカナ変換) は先頭昇格の対象外にする。
    static func applyingHistory(_ choices: [String], to candidates: [String], reading: String = "") -> [String] {
        guard !choices.isEmpty, !candidates.isEmpty else { return candidates }
        let nonASCIICount = reading.reduce(0) { $0 + ($1.isASCII ? 0 : 1) }
        let katakanaReading: String
        let blockNoConversion: Bool
        if nonASCIICount >= 8 {
            katakanaReading = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
            blockNoConversion = candidates.contains { $0 != reading && $0 != katakanaReading }
        } else {
            katakanaReading = reading
            blockNoConversion = false
        }

        var head: [String] = []
        for choice in choices where candidates.contains(choice) && !head.contains(choice) {
            if blockNoConversion && (choice == reading || choice == katakanaReading) {
                continue
            }
            head.append(choice)
        }
        guard !head.isEmpty else { return candidates }
        return head + candidates.filter { !head.contains($0) }
    }
}
