import Foundation
#if canImport(Security)
import Security
#endif

/// 販売ビルド（v0.3.30）の購入/トライアル状態。
/// `unlocked` = 買い切り済み、`trial` = 体験期間中（残日数つき）、`expired` = 期限切れ。
enum PurchaseState: Equatable {
    case unlocked
    case trial(daysLeft: Int)
    case expired

    /// 有料機能（定型文・クリップボード履歴・辞書パック）が使えるか。
    /// 2026-11-26 の仕様変更で全面ロックアウトは廃止され、無効化されるのは
    /// `.expired` のときの有料機能だけになった。基本入力（タイピング・変換）は
    /// 状態によらず常時使えるため、この判定を入力パスで使うことはない。
    var premiumFeaturesEnabled: Bool { self != .expired }
}

/// 状態判定の純粋ロジック。StoreKit・Keychain・UserDefaults に依存しないため
/// CI で単体テストできる（Tests/PurchaseStateTests.swift）。
enum PurchaseLogic {
    /// App Store Connect 側で作る非消耗型プロダクト。価格は Connect 側設定。
    static let productID = "jp.onejpkey.NumberKey.full"
    /// 体験期間は 7 日間ちょうど。
    static let trialDuration: TimeInterval = 7 * 24 * 60 * 60
    static var fullTrialDays: Int { Int(trialDuration / 86_400) }

    /// - Parameters:
    ///   - trialStart: Keychain から読めたトライアル開始日時。`nil` は「未記録」
    ///     または「読み取り失敗」のどちらかで、呼び出し側は区別しない。
    ///   - unlocked: App Group の購入済みフラグ。
    /// フェイルオープン原則: `expired`（有料機能の無効化）になるのは
    /// 「trialStart が読めて、7 日を超過し、未購入」が確定したときだけ。
    /// 情報が欠けたら trial 扱いにする。
    static func evaluate(trialStart: Date?, unlocked: Bool, now: Date) -> PurchaseState {
        if unlocked { return .unlocked }
        guard let trialStart else { return .trial(daysLeft: fullTrialDays) }
        let remaining = trialDuration - now.timeIntervalSince(trialStart)
        if remaining <= 0 { return .expired }
        // 残り時間を日単位に切り上げる（開始直後は 7、最後の 24 時間は 1）。
        // 時計が巻き戻って remaining が trialDuration を超えても fullTrialDays に丸める。
        let daysLeft = min(fullTrialDays, Int((remaining / 86_400).rounded(.up)))
        return .trial(daysLeft: daysLeft)
    }
}

/// トライアル開始日時を Keychain に保存する。
/// 保存先はアプリ/拡張共通の keychain-access-groups（エンタイトルメントの先頭に
/// 置いた共有グループ）。クエリにアクセスグループを指定しないことで、先頭の
/// グループが読み書きの対象になる前提にしている。
/// Feather 再署名などでグループが壊れている場合は全操作が失敗し、読み取りは
/// nil（＝trial 扱い）になる。これがフェイルオープンの要。
enum TrialStartStore {
    private static let service = "jp.onejpkey.NumberKey.trial"
    private static let account = "trialStart"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// 開始日時を読む。未記録・読み取り失敗はどちらも nil。
    static func read() -> Date? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8),
              let seconds = TimeInterval(text) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// まだ記録がなければ開始日時を書く（既存の記録は上書きしない＝再インストール
    /// しても Keychain が残る限りトライアルはリセットされない）。
    /// 戻り値は書き込みに成功したかどうか。失敗しても呼び出し側は trial 扱いを続ける。
    @discardableResult
    static func recordStartIfNeeded(now: Date) -> Bool {
        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(String(now.timeIntervalSince1970).utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        return status == errSecSuccess || status == errSecDuplicateItem
    }
}

/// 購入済みフラグは App Group の UserDefaults で共有する。
/// 書き込みはホストアプリ（購入・復元の確認後）だけが行い、拡張は読むだけ。
enum PurchaseFlags {
    // KeyboardSettings.appGroupIdentifier と一致させること（あちらは変更しない）。
    static let appGroupIdentifier = "group.jp.onejpkey.NumberKey"
    static let unlockedKey = "purchase.unlocked.v1"

    /// App Group の UserDefaults (プロセスで1つを使い回す, バッチF §12)。
    /// 値はアクセスのたびに読むので、アプリ側の購入はすぐ反映される。
    static let sharedDefaults = UserDefaults(suiteName: appGroupIdentifier)

    static var isUnlocked: Bool {
        sharedDefaults?.bool(forKey: unlockedKey) ?? false
    }
    static func setUnlocked(_ value: Bool) {
        setUnlocked(value, in: sharedDefaults)
    }
    /// 書き込み先を指定する版 (単体テスト用。本番は上の App Group 版を使う)。
    static func setUnlocked(_ value: Bool, in defaults: UserDefaults?) {
        defaults?.set(value, forKey: unlockedKey)
    }

    /// 権利の再計算結果を共有フラグへ反映する (バッチC §24)。
    /// 権利の有無が確定したときだけ true / false を書き、判定できなかった
    /// ときは今のフラグを維持する (フェイルオープン)。
    static func apply(_ decision: EntitlementLogic.Decision, in defaults: UserDefaults?) {
        guard let value = decision.flagValue else { return }
        setUnlocked(value, in: defaults)
    }
    static func apply(_ decision: EntitlementLogic.Decision) {
        apply(decision, in: sharedDefaults)
    }
}

/// StoreKit の Transaction.currentEntitlements から購入権利の有無を決める
/// 純粋ロジック (バッチC §24)。StoreKit に依存しないので CI で単体テストできる。
/// StoreManager は列挙を最後まで終えてから一度だけ decide し、その結果を
/// PurchaseFlags.apply で1回だけ書き込む (列挙中に逐次書き込まない)。
enum EntitlementLogic {
    /// 列挙で得た1件分の観測。
    struct Observation: Equatable {
        var productID: String
        /// 署名検証に通ったか (StoreKit の .verified)。
        var verified: Bool
        /// 返金・取消済みか (revocationDate が付いている)。
        var revoked: Bool
    }

    enum Decision: Equatable {
        /// 有効な権利が1つ以上ある。
        case entitled
        /// 対象プロダクトの有効な権利が無いことを確認できた (未購入・返金・取消)。
        case notEntitled
        /// 判定できなかった (対象プロダクトの取引が検証に失敗した)。
        /// 購入済みの利用者を誤って未購入扱いにしないよう、フラグを書き換えない。
        case indeterminate

        /// 共有フラグに書く値。判定できなければ nil (書き換えない)。
        var flagValue: Bool? {
            switch self {
            case .entitled: return true
            case .notEntitled: return false
            case .indeterminate: return nil
            }
        }
    }

    /// 対象プロダクトについて、検証済みで取消されていない取引が1つでもあれば
    /// entitled (ファミリー共有などで複数あっても同じ)。それが無く、検証に
    /// 失敗した取引があれば indeterminate。どちらも無ければ notEntitled
    /// (列挙が空・すべて取消済み・他のプロダクトのみ)。
    static func decide(_ observations: [Observation], productID: String = PurchaseLogic.productID) -> Decision {
        let relevant = observations.filter { $0.productID == productID }
        if relevant.contains(where: { $0.verified && !$0.revoked }) { return .entitled }
        if relevant.contains(where: { !$0.verified }) { return .indeterminate }
        return .notEntitled
    }
}

/// トライアル開始日時の Keychain 読み取りを使い回すキャッシュ (バッチF §12)。
/// 開始日時は一度記録されたら変わらない (recordStartIfNeeded は上書きしない)
/// ので、読めた値はプロセスの間そのまま使う。読めなかった (未記録・読み取り
/// 失敗) 場合は覚えず、次回の評価で読み直す (フェイルオープンのまま、記録・
/// 復旧を後から拾える)。購入状態は Keychain ではなく PurchaseFlags
/// (UserDefaults) で毎回読むため、アプリ側での購入・復元の反映は従来どおり。
final class TrialStartCache: @unchecked Sendable {
    static let shared = TrialStartCache(read: TrialStartStore.read,
                                        recordStart: TrialStartStore.recordStartIfNeeded)
    private let lock = NSLock()
    private var cached: Date?
    private let readStore: () -> Date?
    private let recordStore: (Date) -> Bool
    /// Keychain を実際に読んだ回数 (テスト用)。
    private(set) var readCount = 0

    init(read: @escaping () -> Date?, recordStart: @escaping (Date) -> Bool) {
        readStore = read
        recordStore = recordStart
    }

    /// 開始日時。覚えていなければ Keychain を1回読む。
    func value() -> Date? {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        readCount += 1
        cached = readStore()
        return cached
    }

    /// 未記録なら開始日時を記録する。書いた日時は覚えない: 記録関数は
    /// 「既存の記録があった」場合も成功を返すため、now を覚えると実際より
    /// 遅い開始日時を使ってしまう。次回の value() で実際の値を1回読む。
    @discardableResult
    func recordStartIfNeeded(now: Date) -> Bool {
        recordStore(now)
    }
}

/// アプリ/拡張の両方から使う評価ファサード。
enum PurchaseGate {
    /// 読み取り専用の評価。購入済みなら Keychain は読まない。
    static func currentState(now: Date = Date(), trialStart: TrialStartCache = .shared) -> PurchaseState {
        let unlocked = PurchaseFlags.isUnlocked
        if unlocked { return .unlocked }
        return PurchaseLogic.evaluate(trialStart: trialStart.value(), unlocked: false, now: now)
    }

    /// 表示時に呼ぶ評価。トライアル開始が未記録なら、ここで記録して時計を進め始める。
    /// 記録に失敗しても trial として返す（フェイルオープン）。
    /// Keychain の読み取りは1回の評価につき最大1回で、読めた開始日時は
    /// 以後の評価で使い回す (viewDidLoad と viewWillAppear の両方から呼ばれても
    /// 読み取りは増えない, バッチF §12)。
    static func evaluateForDisplay(now: Date = Date(), unlocked: Bool = PurchaseFlags.isUnlocked,
                                   trialStart: TrialStartCache = .shared) -> PurchaseState {
        if unlocked { return .unlocked }
        guard let start = trialStart.value() else {
            trialStart.recordStartIfNeeded(now: now)
            return .trial(daysLeft: PurchaseLogic.fullTrialDays)
        }
        return PurchaseLogic.evaluate(trialStart: start, unlocked: false, now: now)
    }

    /// 有料機能（定型文・クリップボード履歴・辞書パック）が使えるか（読み取り専用）。
    static func premiumFeaturesEnabled(now: Date = Date()) -> Bool {
        currentState(now: now).premiumFeaturesEnabled
    }
}
