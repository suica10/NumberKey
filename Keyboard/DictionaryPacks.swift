import Foundation

// MARK: - 辞書パック
//
// 工業・アニメ・推し活などの専門辞書。データは種リスト
// (docs/*-dictionary-seed.md) から scripts/build_dictionary_packs.py で生成した
// TSV (読み<TAB>表記) を拡張に同梱する。
//
// 設計 (ユーザーとの合意事項):
// - 辞書ごとに設定で ON/OFF でき、OFF の辞書はデータ自体を読み込まない。
//   読み込み済みの辞書を OFF にした・試用終了で使えなくなった・メモリ警告を
//   受けた場合は、パース済みデータをキャッシュから捨てる (バッチF §11,
//   DictionaryPackLibrary.evict)。再度必要になれば遅延読み込みで読み直す。
//   設定は v0.3.31 からホストアプリで変え、App Group の共有 UserDefaults
//   に置く。キーボードは変更トークンが変わったときだけ値を読み直す。
// - 有効な辞書も初回利用時に遅延ロードする (起動経路に載せない)。
// - SNS パックは候補列の先頭に固定する (変換・リランク・タイポ補正の
//   後段で差し込むので、並び替えでは動かない)。それ以外の有効なパックは
//   候補列の末尾に足し、変換学習の対象にしない。
// - 旧設定 (v0.3.30 まで拡張自身の UserDefaults に保存) は、共有先に値が
//   無い場合に初回だけそのまま引き継ぐ。

enum DictionaryPackID: String, CaseIterable {
    case industrial
    case sns
    case anime
    case company
    case oshikatsuCommon
    case oshikatsuMale
    case oshikatsuFemale
    case socialGame

    var displayName: String {
        switch self {
        case .industrial: return "工業"
        case .sns: return "SNS"
        case .anime: return "アニメ"
        case .company: return "会社名"
        case .oshikatsuCommon: return "推し活・共通"
        case .oshikatsuMale: return "推し活・男性"
        case .oshikatsuFemale: return "推し活・女性"
        case .socialGame: return "ソシャゲー"
        }
    }

    var resourceName: String {
        switch self {
        case .industrial: return "dictionary_industrial"
        case .sns: return "dictionary_sns"
        case .anime: return "dictionary_anime"
        case .company: return "dictionary_company"
        case .oshikatsuCommon: return "dictionary_oshikatsu_common"
        case .oshikatsuMale: return "dictionary_oshikatsu_male"
        case .oshikatsuFemale: return "dictionary_oshikatsu_female"
        case .socialGame: return "dictionary_socialgame"
        }
    }

    /// 話し言葉モード (バッチN) で優先度を上げる話し言葉・エンタメ系パックか。
    /// 工業・会社名などのフォーマル寄りパックは対象外。
    var isColloquialPack: Bool {
        switch self {
        case .sns, .oshikatsuCommon, .oshikatsuMale, .oshikatsuFemale, .anime, .socialGame:
            return true
        case .industrial, .company:
            return false
        }
    }

    /// 初期状態で有効なのは、本人の日常用途である工業と、全員が日常的に使う SNS。
    var defaultEnabled: Bool { self == .industrial || self == .sns }

    /// 英数字パターン (読みが ASCII だけの行) を含むパックか。英字入力の
    /// パターン補完 (patternCompletions) はこれが true のパックだけを引き、
    /// パターンを持たない日本語専用パックを英字の打鍵で読み込まない。
    /// 同梱 TSV との一致は Tests/DictionaryPacksTests が検証する
    /// (パックを再生成してパターンの有無が変わったらここを直すこと)。
    var hasPatternEntries: Bool {
        switch self {
        case .industrial, .oshikatsuCommon, .socialGame, .anime: return true
        case .sns, .company, .oshikatsuMale, .oshikatsuFemale: return false
        }
    }
}

struct DictionaryPackData {
    /// かな読み → 表記 (登録順を保持)。
    private(set) var byReading: [String: [String]] = [:]
    /// 英数字パターン (そのまま型)。入力は小文字化して保持する。
    private(set) var patterns: [(input: String, surface: String)] = []
    /// 前方一致検索用の索引: 読みをソートした配列 (範囲は二分探索で特定する)。
    private(set) var sortedReadings: [String] = []
    /// 読みの登録順 (初出の行番号順)。前方一致の同順位タイブレークに使う。
    private(set) var readingOrder: [String: Int] = [:]

    static func parse(_ data: Data) -> DictionaryPackData {
        guard let text = String(data: data, encoding: .utf8) else { return DictionaryPackData() }
        var result = DictionaryPackData()
        // パターンの重複判定は Set で行う (線形照合の O(n²) をやめる, バッチF §16(a))。
        // 順序は配列 patterns の追加順のまま (初出優先) で、結果は従来と同一。
        var seenPatterns = Set<String>()
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let reading = String(parts[0])
            let surface = String(parts[1])
            guard !reading.isEmpty, !surface.isEmpty else { continue }
            if reading.allSatisfy({ $0.isASCII }) {
                let key = reading.lowercased()
                // 読み (ASCII) にタブは入らない (行を最初のタブで分けている) ので区切りに使える。
                if seenPatterns.insert(key + "\t" + surface).inserted {
                    result.patterns.append((input: key, surface: surface))
                }
            } else {
                if result.byReading[reading] == nil {
                    result.byReading[reading] = []
                    result.readingOrder[reading] = result.readingOrder.count
                }
                if result.byReading[reading]?.contains(surface) != true {
                    result.byReading[reading]?.append(surface)
                }
            }
        }
        result.sortedReadings = result.byReading.keys.sorted()
        return result
    }

    static func loadBundled(_ id: DictionaryPackID) -> DictionaryPackData {
        guard let url = Bundle(for: DictionaryBundleAnchor.self).url(forResource: id.resourceName, withExtension: "tsv"),
              let data = try? Data(contentsOf: url) else { return DictionaryPackData() }
        return parse(data)
    }

    func surfaces(forKana kana: String) -> [String] { byReading[kana] ?? [] }

    /// 前方一致の予測候補。読みが prefix で始まる (ただし prefix と完全一致
    /// する読みは除く — それは surfaces(forKana:) の担当) エントリの表記を、
    /// 読みの短い順 → 登録順に集めて limit 件まで返す。
    /// 範囲の特定はソート済み読み配列への二分探索で、全件走査はしない
    /// (O(log n + 範囲内件数))。最小文字数の判定は呼び出し側の責任。
    func prefixSurfaces(forPrefix prefix: String, limit: Int) -> [String] {
        guard !prefix.isEmpty, limit > 0 else { return [] }
        var lo = 0
        var hi = sortedReadings.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sortedReadings[mid] < prefix { lo = mid + 1 } else { hi = mid }
        }
        var matched: [String] = []
        var i = lo
        while i < sortedReadings.count, sortedReadings[i].hasPrefix(prefix) {
            if sortedReadings[i] != prefix { matched.append(sortedReadings[i]) }
            i += 1
        }
        matched.sort { a, b in
            if a.count != b.count { return a.count < b.count }
            return (readingOrder[a] ?? 0) < (readingOrder[b] ?? 0)
        }
        var result: [String] = []
        for reading in matched {
            for surface in byReading[reading] ?? [] where !result.contains(surface) {
                result.append(surface)
                if result.count >= limit { return result }
            }
        }
        return result
    }

    /// 英字入力へのパターン補完。前方一致する表記を登録順に返す。
    /// 入力済みの文字列そのもの (大文字小文字まで一致) は返さない。
    func patternCompletions(forTyped typed: String) -> [String] {
        let key = typed.lowercased()
        guard key.count >= 2 else { return [] }
        var result: [String] = []
        for pattern in patterns where pattern.input.hasPrefix(key) && pattern.surface != typed {
            if !result.contains(pattern.surface) { result.append(pattern.surface) }
        }
        return result
    }
}

private final class DictionaryBundleAnchor {}

// MARK: - 標準地名辞書 (バッチO: 常時有効・設定トグルなし・Full Unlockゲートなし)

/// 日本郵便データから生成した UTF-8 読み順ソート済み TSV (`dictionary_place.tsv`,
/// 約105k件・3.6MB) をメモリマップして直接二分探索する標準辞書。
/// 全件パースや `[String: [String]]` 構築を行わないため、起動・初回読み込みは
/// サブミリ秒、ダーティメモリ増加もほぼ 0 MB に収まる。
struct StandardPlaceDictionary {
    static let resourceName = "dictionary_place"
    private let data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    var isEmpty: Bool { data.isEmpty }
    var byteCount: Int { data.count }

    static func load(from url: URL) -> StandardPlaceDictionary {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return StandardPlaceDictionary()
        }
        return StandardPlaceDictionary(data: data)
    }

    static func loadBundled() -> StandardPlaceDictionary {
        guard let url = Bundle(for: DictionaryBundleAnchor.self)
            .url(forResource: resourceName, withExtension: "tsv") else {
            return StandardPlaceDictionary()
        }
        return load(from: url)
    }

    /// かな読みに完全一致する表記をファイル順に返す (重複除外)。O(log N)。
    func surfaces(forKana kana: String) -> [String] {
        guard !kana.isEmpty, !data.isEmpty else { return [] }
        let target = Array(kana.utf8)
        return data.withUnsafeBytes { raw -> [String] in
            let buf = raw.bindMemory(to: UInt8.self)
            let n = buf.count
            guard n > 0 else { return [] }
            var pos = Self.lowerBound(in: buf, target: target)
            var result: [String] = []
            while pos < n {
                let (tab, lineEnd, nextPos) = Self.parseLine(in: buf, from: pos)
                if tab < 0 {
                    pos = nextPos
                    continue
                }
                let cmp = Self.compareReading(in: buf, start: pos, end: tab, target: target)
                if cmp != 0 { break }
                let sStart = tab + 1
                if sStart < lineEnd {
                    let surface = String(decoding: buf[sStart..<lineEnd], as: UTF8.self)
                    if !result.contains(surface) { result.append(surface) }
                }
                pos = nextPos
            }
            return result
        }
    }

    /// 読みが prefix で始まる (完全一致は除く) 表記を、読みの短い順 → ファイル順に
    /// limit 件まで返す。範囲特定は二分探索 (O(log N + 範囲内件数)) で、
    /// 表記文字列のデコードはソート後の上位 limit 件のみ行う。
    func prefixSurfaces(forPrefix prefix: String, limit: Int) -> [String] {
        guard !prefix.isEmpty, limit > 0, !data.isEmpty else { return [] }
        let target = Array(prefix.utf8)
        return data.withUnsafeBytes { raw -> [String] in
            let buf = raw.bindMemory(to: UInt8.self)
            let n = buf.count
            guard n > 0 else { return [] }
            var pos = Self.lowerBound(in: buf, target: target)
            var matches: [(readingLen: Int, order: Int, sStart: Int, sEnd: Int)] = []
            var order = 0
            while pos < n {
                let (tab, lineEnd, nextPos) = Self.parseLine(in: buf, from: pos)
                if tab < 0 {
                    pos = nextPos
                    continue
                }
                let rLen = tab - pos
                if !Self.hasPrefix(in: buf, start: pos, end: tab, prefix: target) {
                    break
                }
                if rLen > target.count, tab + 1 < lineEnd {
                    matches.append((readingLen: rLen, order: order, sStart: tab + 1, sEnd: lineEnd))
                    order += 1
                }
                pos = nextPos
            }
            guard !matches.isEmpty else { return [] }
            matches.sort { a, b in
                if a.readingLen != b.readingLen { return a.readingLen < b.readingLen }
                return a.order < b.order
            }
            var result: [String] = []
            result.reserveCapacity(min(limit, matches.count))
            for m in matches {
                let surface = String(decoding: buf[m.sStart..<m.sEnd], as: UTF8.self)
                if !result.contains(surface) {
                    result.append(surface)
                    if result.count >= limit { return result }
                }
            }
            return result
        }
    }

    // MARK: - バイト列二分探索ヘルパ

    private static func lineStart(in buf: UnsafeBufferPointer<UInt8>, at pos: Int) -> Int {
        var i = pos
        while i > 0 && buf[i - 1] != 0x0A { i -= 1 }
        return i
    }

    /// start (行頭) から最初の TAB、改行手前 (CR 除去済み)、次行頭を返す。
    /// TAB が無い行は tab = -1。
    private static func parseLine(
        in buf: UnsafeBufferPointer<UInt8>,
        from start: Int
    ) -> (tab: Int, lineEnd: Int, nextPos: Int) {
        let n = buf.count
        var i = start
        var tab = -1
        while i < n && buf[i] != 0x0A {
            if tab < 0 && buf[i] == 0x09 { tab = i }
            i += 1
        }
        var end = i
        if end > start && buf[end - 1] == 0x0D { end -= 1 }
        let nextPos = (i < n) ? (i + 1) : n
        return (tab, end, nextPos)
    }

    private static func compareReading(
        in buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        target: [UInt8]
    ) -> Int {
        let rLen = end - start
        let tLen = target.count
        let m = min(rLen, tLen)
        for i in 0..<m {
            let a = buf[start + i]
            let b = target[i]
            if a < b { return -1 }
            if a > b { return 1 }
        }
        if rLen < tLen { return -1 }
        if rLen > tLen { return 1 }
        return 0
    }

    private static func hasPrefix(
        in buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        prefix: [UInt8]
    ) -> Bool {
        let rLen = end - start
        let pLen = prefix.count
        guard rLen >= pLen else { return false }
        for i in 0..<pLen {
            if buf[start + i] != prefix[i] { return false }
        }
        return true
    }

    /// 読み >= target となる最初の行頭バイト位置を返す (無ければ buf.count)。
    private static func lowerBound(
        in buf: UnsafeBufferPointer<UInt8>,
        target: [UInt8]
    ) -> Int {
        let n = buf.count
        var lo = 0
        var hi = n
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            let ls = lineStart(in: buf, at: mid)
            let (tab, _, nextPos) = parseLine(in: buf, from: ls)
            if tab < 0 || compareReading(in: buf, start: ls, end: tab, target: target) < 0 {
                lo = nextPos
            } else {
                if ls == lo { return lo }
                hi = ls
            }
        }
        return lo
    }
}

// MARK: - 有効状態の保存

final class DictionaryPackStore {
    // v2: SNS パックを標準 ON で追加したため、保存済み設定がある端末にも
    // 初期状態を一度だけ再適用する (キーを上げると旧設定は読まれなくなる)。
    private static let storageKey = "dictionaryPacks.enabled.v2"
    /// 変更トークン (バッチF §8)。setEnabled のたびに新しい UUID を「本体の
    /// 後に」書く。読む側はトークンが前回と同じなら配列の読み直しと Set の
    /// 再構築を省く (SelectionHistoryStore / UserDictionaryStore と同じ規則)。
    private static let tokenKey = "dictionaryPacks.enabled.v2.token"
    /// App Group (KeyboardSettings.appGroupIdentifier / PurchaseFlags と一致させること)。
    /// ホストアプリのトグルとキーボード拡張が読み書きする共有先。
    private static let appGroupIdentifier = "group.jp.onejpkey.NumberKey"
    private let defaults: UserDefaults
    private var enabled: Set<DictionaryPackID>
    private var loadedToken: String?
    /// 変更の確認 (トークン1つの読み取り) をした回数 (テスト用)。
    private(set) var changeCheckCount = 0
    /// 有効集合の配列を UserDefaults から読み直した回数 (テスト用)。
    private(set) var storageReadCount = 0

    /// - Parameters:
    ///   - defaults: 読み書き先。`nil` なら App Group の共有スイート
    ///     (取得できなければ .standard にフォールバック)。
    ///   - legacyDefaults: v0.3.30 までの保存先 (拡張自身の .standard)。
    ///     共有先に値が無く、こちらに値があれば、初回にそのまま共有先へ
    ///     コピーして使う。`nil` のときは本番経路 (defaults 未指定) のとき
    ///     だけ .standard を指す。
    init(defaults: UserDefaults? = nil, legacyDefaults: UserDefaults? = nil) {
        let resolved = defaults ?? UserDefaults(suiteName: Self.appGroupIdentifier) ?? .standard
        self.defaults = resolved
        // トークン → 本体 の順に読む。
        loadedToken = resolved.string(forKey: Self.tokenKey)
        var initial: Set<DictionaryPackID>?
        if let raw = resolved.stringArray(forKey: Self.storageKey) {
            initial = Set(raw.compactMap(DictionaryPackID.init(rawValue:)))
        } else if let legacy = legacyDefaults ?? (defaults == nil ? UserDefaults.standard : nil),
                  legacy !== resolved,
                  let raw = legacy.stringArray(forKey: Self.storageKey) {
            // 初回移行: 旧設定を共有先へそのまま写す (現在の設定を失わない)。
            initial = Set(raw.compactMap(DictionaryPackID.init(rawValue:)))
            resolved.set(raw, forKey: Self.storageKey)
            let token = UUID().uuidString
            resolved.set(token, forKey: Self.tokenKey)
            loadedToken = token
        }
        enabled = initial ?? Set(DictionaryPackID.allCases.filter { $0.defaultEnabled })
    }

    /// 現在有効なパックの集合。変更トークンが前回から変わっていたときだけ
    /// 共有先の配列を読み直す (ホストアプリ側で切り替えた分もその場で反映
    /// される)。変換1回の中では、これを1回だけ呼んで使い回すこと (§8-2)。
    func enabledPacks() -> Set<DictionaryPackID> {
        changeCheckCount += 1
        let token = defaults.string(forKey: Self.tokenKey)
        if token != loadedToken {
            loadedToken = token
            storageReadCount += 1
            if let raw = defaults.stringArray(forKey: Self.storageKey) {
                enabled = Set(raw.compactMap(DictionaryPackID.init(rawValue:)))
            }
        }
        return enabled
    }

    func isEnabled(_ id: DictionaryPackID) -> Bool {
        enabledPacks().contains(id)
    }

    func setEnabled(_ id: DictionaryPackID, _ value: Bool) {
        // 他プロセスの変更を先に取り込んでから自分の変更を足す。
        var updated = enabledPacks()
        if value { updated.insert(id) } else { updated.remove(id) }
        enabled = updated
        defaults.set(enabled.map { $0.rawValue }.sorted(), forKey: Self.storageKey)
        let token = UUID().uuidString
        defaults.set(token, forKey: Self.tokenKey)
        loadedToken = token
    }
}

// MARK: - 遅延ロードと候補の収集

/// 読み込みの方式。
/// - synchronous: 未読込のパックは呼び出したスレッドでその場で読み込む
///   (単体テスト・ベンチマーク用の従来挙動)。
/// - background: 読み込みとパースは専用の直列キューで行い、候補の収集は
///   読み込み済みのパックだけを使う (未読込のパックはその回は外すだけで、
///   呼び出し側を待たせない)。キーボード拡張はこちらを使う (バッチA §1:
///   打鍵経路 = メインスレッドでアニメパック 1.7MB をパースしない)。
enum DictionaryPackLoading {
    case synchronous
    case background
}

final class DictionaryPackLibrary: @unchecked Sendable {
    /// キーボード拡張が使うプロセス共有のライブラリ (バッチF §11)。VC が
    /// 作り直されてもパース済みデータを読み直さず、プロセス内に複製しない。
    static let shared = DictionaryPackLibrary(loading: .background)

    /// cache / requested は lock で守る (読み込みキューとメインスレッドの両方から触る)。
    private let lock = NSLock()
    private var cache: [DictionaryPackID: DictionaryPackData] = [:]
    /// 読み込みを依頼済み (キュー投入済み) のパック。二重投入を防ぐ。
    private var requested: Set<DictionaryPackID> = []
    /// 標準地名辞書 (バッチO: 常時有効、有料ゲート・ON/OFF対象外)。
    private var placeCache: StandardPlaceDictionary?
    private var placeRequested = false
    private let loader: (DictionaryPackID) -> DictionaryPackData
    private let placeLoader: () -> StandardPlaceDictionary
    private let loading: DictionaryPackLoading
    /// 直列キュー: 複数パックを同時にパースしてメモリを圧迫しないよう逐次読む。
    private let loadQueue = DispatchQueue(label: "jp.onejpkey.NumberKey.dictionaryPacks", qos: .utility)

    init(loading: DictionaryPackLoading = .synchronous,
         loader: @escaping (DictionaryPackID) -> DictionaryPackData = { DictionaryPackData.loadBundled($0) },
         placeLoader: @escaping () -> StandardPlaceDictionary = { StandardPlaceDictionary.loadBundled() }) {
        self.loading = loading
        self.loader = loader
        self.placeLoader = placeLoader
    }

    /// 有効なパックだけを、初回利用時に読み込む。OFF のパックには触れない。
    /// background 方式では未読込なら読み込みを依頼して空を返す
    /// (候補の収集側は availableData で「未読込」と「空のパック」を区別する)。
    func data(for id: DictionaryPackID) -> DictionaryPackData {
        availableData(for: id) ?? DictionaryPackData()
    }

    /// 読み込み済みならそのデータ、未読込なら nil (background 方式では
    /// 同時に読み込みを依頼する)。synchronous 方式では常にその場で読む。
    /// 読み込みに失敗したパック (ファイル欠損・破損) はローダーが空の
    /// データを返し、それをキャッシュするので再試行はしない。
    func availableData(for id: DictionaryPackID) -> DictionaryPackData? {
        lock.lock()
        if let cached = cache[id] { lock.unlock(); return cached }
        lock.unlock()
        switch loading {
        case .synchronous:
            let loaded = loader(id)
            lock.lock()
            if let raced = cache[id] { lock.unlock(); return raced }
            cache[id] = loaded
            lock.unlock()
            return loaded
        case .background:
            requestLoad(id)
            return nil
        }
    }

    /// 読み込み済みか (テスト・診断用)。
    func isLoaded(_ id: DictionaryPackID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cache[id] != nil
    }

    /// 有効なパックの先読みを依頼する (キーボード表示完了後に呼ぶ)。
    /// 有効なパックが無ければ何もしない。有料機能としての可否は呼び出し側が
    /// 判定する (無効な間は呼ばない)。synchronous 方式でも呼び出し元を
    /// 止めないよう、読み込みは常にキューで行う。
    func prefetch(store: DictionaryPackStore) {
        let enabled = store.enabledPacks()
        for id in DictionaryPackID.allCases where enabled.contains(id) {
            requestLoad(id)
        }
    }

    // MARK: 解放 (バッチF §11)
    //
    // パース済みデータは値型 (配列・辞書) なので、収集中の呼び出し側が
    // 取り出したコピーは解放後も参照カウントで生き続け、変換結果は壊れない。
    // 解放したパックは requested からも外すので、次に必要になったときに
    // 通常の遅延読み込み (background ならキュー、synchronous ならその場) で
    // 読み直される。読み込み中に解放した場合は、読み込み完了でいったん
    // キャッシュに入り、次の解放の機会に捨てられる (無効なパックの候補は
    // 収集側が有効集合で絞るので出ない)。

    /// keeping に含まれないパックのデータをキャッシュから捨てる。
    /// OFF にされたパック・試用終了で使えないパック (keeping を空にする)・
    /// メモリ警告時の解放に使う。捨てたパックの一覧を返す (テスト用)。
    @discardableResult
    func evict(keeping: Set<DictionaryPackID>) -> [DictionaryPackID] {
        lock.lock(); defer { lock.unlock() }
        // 読み込み中 (requested だがまだ cache に無い) のパックは触らない
        // (二重にキューへ積まないため)。完了後の次の解放の機会に捨てる。
        let doomed = DictionaryPackID.allCases.filter { !keeping.contains($0) && cache[$0] != nil }
        for id in doomed {
            cache[id] = nil
            requested.remove(id)
        }
        return doomed
    }

    /// キャッシュに読み込み済みのパック (テスト・診断用)。
    var loadedPacks: Set<DictionaryPackID> {
        lock.lock(); defer { lock.unlock() }
        return Set(cache.keys)
    }

    /// 依頼済みの読み込みがすべて終わるまで待つ (テスト用。メインスレッドの
    /// 本番経路からは呼ばないこと)。
    func waitForPendingLoads() {
        loadQueue.sync {}
    }

    /// 標準地名辞書の先読みを依頼する (常時有効・購入状態に依らず呼ぶ)。
    func prefetchStandard() {
        requestPlaceLoad()
    }

    /// 読み込み済みの標準地名辞書を返す。未読込なら background 方式では
    /// キューへ投入して nil、synchronous 方式ではその場で読み込む。
    func availablePlaceData() -> StandardPlaceDictionary? {
        lock.lock()
        if let cached = placeCache { lock.unlock(); return cached }
        lock.unlock()
        switch loading {
        case .synchronous:
            let loaded = placeLoader()
            lock.lock()
            if let raced = placeCache { lock.unlock(); return raced }
            placeCache = loaded
            lock.unlock()
            return loaded
        case .background:
            requestPlaceLoad()
            return nil
        }
    }

    private func requestPlaceLoad() {
        lock.lock()
        guard placeCache == nil, !placeRequested else { lock.unlock(); return }
        placeRequested = true
        lock.unlock()
        loadQueue.async { [self] in
            let loaded = placeLoader()
            lock.lock()
            if placeCache == nil { placeCache = loaded }
            lock.unlock()
        }
    }

    private func requestLoad(_ id: DictionaryPackID) {
        lock.lock()
        guard cache[id] == nil, !requested.contains(id) else { lock.unlock(); return }
        requested.insert(id)
        lock.unlock()
        loadQueue.async { [self] in
            let loaded = loader(id)
            lock.lock()
            if cache[id] == nil { cache[id] = loaded }
            lock.unlock()
        }
    }

    /// 有効な全パック＋標準地名辞書から、かな読みに完全一致する表記を集める。
    func surfaces(forKana kana: String, store: DictionaryPackStore) -> [String] {
        guard !kana.isEmpty else { return [] }
        let enabled = store.enabledPacks()
        var result: [String] = []
        for id in DictionaryPackID.allCases where enabled.contains(id) {
            guard let pack = availableData(for: id) else { continue }
            for surface in pack.surfaces(forKana: kana) where !result.contains(surface) {
                result.append(surface)
            }
        }
        if let place = availablePlaceData(), !place.isEmpty {
            for surface in place.surfaces(forKana: kana) where !result.contains(surface) {
                result.append(surface)
            }
        }
        return result
    }

    /// 変換1回分のパック候補 (バッチF §8-2/§8-3)。
    struct Extras: Equatable {
        var pinned: [String] = []
        var appended: [String] = []
        var predicted: [String] = []
    }

    /// pinned / appended / predicted をまとめて集める。有効集合の取得は
    /// 1回だけで、完全一致 (appended) の収集結果は predicted の除外にも
    /// そのまま使う (再収集しない)。結果は個別の pinnedSurfaces /
    /// appendedSurfaces / predictedSurfaces を順に呼んだ場合と同一。
    func extras(forKana kana: String, store: DictionaryPackStore, mode: ConversionMode = .standard) -> Extras {
        guard !kana.isEmpty else { return Extras() }
        return extras(forKana: kana, enabled: store.enabledPacks(), mode: mode)
    }

    func extras(forKana kana: String, enabled: Set<DictionaryPackID>, mode: ConversionMode = .standard) -> Extras {
        guard !kana.isEmpty else { return Extras() }
        let params = ConversionModeParameters.forMode(mode)
        if !params.prioritizeColloquialPacks {
            let appended = appendedSurfaces(forKana: kana, enabled: enabled)
            return Extras(
                pinned: pinnedSurfaces(forKana: kana, enabled: enabled),
                appended: appended,
                predicted: predictedSurfaces(forKana: kana, enabled: enabled, exact: appended))
        }
        // 話し言葉モード (バッチN): SNS を最先頭に保ちつつ、有効な話し言葉系パックの
        // 完全一致候補も先頭固定帯へ昇格する。また SNS の前方一致候補も予測帯の先頭に
        // 含める。OFF のパックは読み込まない (現行仕様維持)。
        var pinned = pinnedSurfaces(forKana: kana, enabled: enabled)
        var appended: [String] = []
        for id in DictionaryPackID.allCases where id != .sns && enabled.contains(id) {
            guard let pack = availableData(for: id) else { continue }
            for surface in pack.surfaces(forKana: kana) {
                if id.isColloquialPack {
                    if !pinned.contains(surface) { pinned.append(surface) }
                } else {
                    if !pinned.contains(surface) && !appended.contains(surface) { appended.append(surface) }
                }
            }
        }
        // 標準地名辞書 (バッチO): 話し言葉ブースト対象外。常に appended 帯へ合流する。
        if let place = availablePlaceData(), !place.isEmpty {
            for surface in place.surfaces(forKana: kana)
            where !pinned.contains(surface) && !appended.contains(surface) {
                appended.append(surface)
            }
        }
        var predicted: [String] = []
        if kana.count >= 3 {
            let exact = Set(pinned + appended)
            if enabled.contains(.sns), let snsPack = availableData(for: .sns) {
                for surface in snsPack.prefixSurfaces(forPrefix: kana, limit: 10)
                where !exact.contains(surface) && !predicted.contains(surface) {
                    predicted.append(surface)
                    if predicted.count >= 10 { break }
                }
            }
            if predicted.count < 10 {
                for surface in predictedSurfaces(forKana: kana, enabled: enabled, exact: Array(exact))
                where !predicted.contains(surface) {
                    predicted.append(surface)
                    if predicted.count >= 10 { break }
                }
            }
        }
        return Extras(pinned: pinned, appended: appended, predicted: predicted)
    }

    /// 話し言葉モードのリランクブースト対象 (バッチN)。
    /// 有効な話し言葉系パック (SNS 含む) から、該当読みの完全一致表記を集める。
    /// OFF のパックには触れない。
    func colloquialBoostSurfaces(forKana kana: String, enabled: Set<DictionaryPackID>) -> Set<String> {
        guard !kana.isEmpty else { return [] }
        var result = Set<String>()
        for id in DictionaryPackID.allCases where id.isColloquialPack && enabled.contains(id) {
            guard let pack = availableData(for: id) else { continue }
            for surface in pack.surfaces(forKana: kana) {
                result.insert(surface)
            }
        }
        return result
    }

    /// SNS パックの表記だけを集める (候補列の先頭固定用)。
    /// SNS が OFF なら空 (データ自体にも触れない)。
    func pinnedSurfaces(forKana kana: String, store: DictionaryPackStore) -> [String] {
        guard !kana.isEmpty else { return [] }
        return pinnedSurfaces(forKana: kana, enabled: store.enabledPacks())
    }

    private func pinnedSurfaces(forKana kana: String, enabled: Set<DictionaryPackID>) -> [String] {
        guard !kana.isEmpty, enabled.contains(.sns) else { return [] }
        return availableData(for: .sns)?.surfaces(forKana: kana) ?? []
    }

    /// SNS 以外の有効なパックから、かな読みに完全一致する表記をパック順に
    /// 集める (候補列の先頭候補直後への差し込み用)。
    func appendedSurfaces(forKana kana: String, store: DictionaryPackStore) -> [String] {
        guard !kana.isEmpty else { return [] }
        return appendedSurfaces(forKana: kana, enabled: store.enabledPacks())
    }

    private func appendedSurfaces(forKana kana: String, enabled: Set<DictionaryPackID>) -> [String] {
        guard !kana.isEmpty else { return [] }
        var result: [String] = []
        for id in DictionaryPackID.allCases where id != .sns && enabled.contains(id) {
            guard let pack = availableData(for: id) else { continue }
            for surface in pack.surfaces(forKana: kana) where !result.contains(surface) {
                result.append(surface)
            }
        }
        if let place = availablePlaceData(), !place.isEmpty {
            for surface in place.surfaces(forKana: kana) where !result.contains(surface) {
                result.append(surface)
            }
        }
        return result
    }

    /// 前方一致の予測候補。SNS 以外の有効なパックから、読みが kana で
    /// 始まるエントリの表記を集める (合計10件まで)。完全一致で既に出る
    /// 表記は除く。SNS は完全一致の先頭固定のみで、予測には混ぜない。
    /// 誤爆を避けるため、本体の候補列には混ぜず、呼び出し側は下段の
    /// 予測専用帯にのみ置くこと (build 88 の二段構成)。
    func predictedSurfaces(forKana kana: String, store: DictionaryPackStore) -> [String] {
        guard kana.count >= 3 else { return [] }
        let enabled = store.enabledPacks()
        return predictedSurfaces(forKana: kana, enabled: enabled,
                                 exact: appendedSurfaces(forKana: kana, enabled: enabled))
    }

    /// - Parameter exact: 同じ kana の appendedSurfaces の結果 (除外に使う)。
    private func predictedSurfaces(forKana kana: String, enabled: Set<DictionaryPackID>, exact exactList: [String]) -> [String] {
        guard kana.count >= 3 else { return [] }
        let exact = Set(exactList)
        var result: [String] = []
        for id in DictionaryPackID.allCases where id != .sns && enabled.contains(id) {
            guard let pack = availableData(for: id) else { continue }
            for surface in pack.prefixSurfaces(forPrefix: kana, limit: 10)
            where !exact.contains(surface) && !result.contains(surface) {
                result.append(surface)
                if result.count >= 10 { return result }
            }
        }
        if let place = availablePlaceData(), !place.isEmpty {
            for surface in place.prefixSurfaces(forPrefix: kana, limit: 10)
            where !exact.contains(surface) && !result.contains(surface) {
                result.append(surface)
                if result.count >= 10 { return result }
            }
        }
        return result
    }

    /// 本体の候補列にパック候補を統合する。SNS (pinned) は先頭に固定し、
    /// 本体側に同じ表記があっても先頭へ寄せる。SNS 以外 (appended) は
    /// 先頭候補の直後に差し込む。パックはユーザーが明示的に有効化した
    /// 専用語彙で、読みが完全一致した時点で意図はほぼ確定しているため、
    /// 末尾に足すと変換器のノイズ候補の後ろに埋もれて実質使えない
    /// (2026-11-18 実機報告: とよた→トヨタ自動車 が5番手)。
    /// 先頭そのものは変換器の最良候補に譲る (英単語候補の2番手差し込みと
    /// 同じ流儀)。パック表記が本体候補の下位にあれば引き上げる。
    /// 重複は作らない。この統合は変換・リランクの後段でだけ行うので、
    /// SNS が並び替えで後ろに送られることはない。
    /// 前方一致の予測はこの統合には含めない (build 87 では末尾に足して
    /// いたが、末尾では誰の目にも入らず機能が死ぬため、build 88 で
    /// 下段の予測専用帯に分離した。predictedSurfaces が返す集合が
    /// そのまま下段の表示内容になる)。
    static func mergingPacks(into candidates: [String], pinned: [String], appended: [String]) -> [String] {
        var result: [String] = []
        for surface in pinned where !result.contains(surface) { result.append(surface) }
        var rest: [String] = []
        for surface in candidates where !result.contains(surface) && !rest.contains(surface) {
            rest.append(surface)
        }
        if let head = rest.first {
            var zone: [String] = []
            for surface in appended where surface != head && !result.contains(surface) && !zone.contains(surface) {
                zone.append(surface)
            }
            let tail = Array(rest.dropFirst()).filter { !zone.contains($0) }
            result += [head] + zone + tail
        } else {
            for surface in appended where !result.contains(surface) { result.append(surface) }
        }
        return result
    }

    /// 有効なパックのうち英数字パターンを持つものから、英字入力への
    /// パターン補完をパック順に集める。パターンを持たないパックには
    /// 触れない (ローダーを呼ばない)。background 方式では未読込のパックは
    /// その回は外す。
    func patternCompletions(forTyped typed: String, store: DictionaryPackStore) -> [String] {
        guard typed.count >= 2 else { return [] }
        let enabled = store.enabledPacks()
        var result: [String] = []
        for id in DictionaryPackID.allCases where id.hasPatternEntries && enabled.contains(id) {
            guard let pack = availableData(for: id) else { continue }
            for surface in pack.patternCompletions(forTyped: typed) where !result.contains(surface) {
                result.append(surface)
            }
        }
        return result
    }
}
