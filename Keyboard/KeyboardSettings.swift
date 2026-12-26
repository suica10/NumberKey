import Foundation

func japaneseFullWidth(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
        switch scalar.value {
        case 0x21...0x7E: UnicodeScalar(scalar.value + 0xFEE0)!
        case 0x00A5: UnicodeScalar(0xFFE5)!
        default: scalar
        }
    }))
}

/// 全角→半角 (japaneseFullWidth の逆)。対象外の文字は nil。
func halfWidthForm(_ text: String) -> String? {
    guard text.count == 1, let scalar = text.unicodeScalars.first else { return nil }
    switch scalar.value {
    case 0xFF01...0xFF5E: return String(UnicodeScalar(scalar.value - 0xFEE0)!)
    case 0xFFE5: return "¥"
    default: return nil
    }
}

/// 変換モード (バッチN)。デフォルトは現行挙動そのままの「標準」。
public enum ConversionMode: String, Codable, Equatable, CaseIterable, Sendable {
    case standard
    case colloquial

    public var displayName: String {
        switch self {
        case .standard: return "標準"
        case .colloquial: return "話し言葉"
        }
    }

    public var toggled: ConversionMode {
        self == .standard ? .colloquial : .standard
    }
}

/// 変換モードごとの順位付け・辞書パック優先度パラメータ (バッチN)。
/// 後から調整しやすいよう一箇所に集約する。
public struct ConversionModeParameters: Equatable, Sendable {
    /// 常用漢字ボーナスの倍率 (標準 1.0 / 話し言葉 0.5)。
    public let joyoBonusScale: Float
    /// 非常用漢字ペナルティの倍率 (標準 1.0 / 話し言葉 0.5)。
    public let joyoPenaltyScale: Float
    /// 短い読み (< 8文字) でランク > 0 の無変換候補に課す K2 キャップを有効にするか。
    /// 長い読み (>= 8文字) の K3 ハードキャップは常に維持する。
    public let capShortReadingNoConversion: Bool
    /// 話し言葉系辞書パック (SNS・推し活・アニメ・ソシャゲー) の優先度を上げるか。
    public let prioritizeColloquialPacks: Bool
    /// リランク段で有効な話し言葉系パック候補に与えるスコア加算量 (標準 0.0 / 話し言葉 +1.5)。
    public let colloquialPackScoreBoost: Float

    public init(
        joyoBonusScale: Float,
        joyoPenaltyScale: Float,
        capShortReadingNoConversion: Bool,
        prioritizeColloquialPacks: Bool,
        colloquialPackScoreBoost: Float
    ) {
        self.joyoBonusScale = joyoBonusScale
        self.joyoPenaltyScale = joyoPenaltyScale
        self.capShortReadingNoConversion = capShortReadingNoConversion
        self.prioritizeColloquialPacks = prioritizeColloquialPacks
        self.colloquialPackScoreBoost = colloquialPackScoreBoost
    }

    public static let standard = ConversionModeParameters(
        joyoBonusScale: 1.0,
        joyoPenaltyScale: 1.0,
        capShortReadingNoConversion: true,
        prioritizeColloquialPacks: false,
        colloquialPackScoreBoost: 0.0
    )

    public static let colloquial = ConversionModeParameters(
        joyoBonusScale: 0.5,
        joyoPenaltyScale: 0.5,
        capShortReadingNoConversion: false,
        prioritizeColloquialPacks: true,
        colloquialPackScoreBoost: 1.5
    )

    public static func forMode(_ mode: ConversionMode) -> ConversionModeParameters {
        switch mode {
        case .standard: return .standard
        case .colloquial: return .colloquial
        }
    }
}

struct LayoutSettings: Codable, Equatable {
    var version = 1
    /// キー配列は固定 (入れ替え機能は 0.3.27 で廃止)。旧設定に残る rows は
    /// デコード時に無視される。
    static let standardRows: [[String]] = ["1234567890", "qwertyuiop", "asdfghjkl-", "zxcvbnm"].map { line in
        line.map { character in String(character) }
    }
    var keyHeight: Double = 0
    var theme = 2
    var japanese = true
    /// フリックモード (日本語入力を純正準拠のフリック配列にする)。false は
    /// 従来の QWERTY。英数に切り替えた場合は flickMode でも QWERTY 面を使う。
    var flickMode = false
    /// フリックキーのガイド文字 (各キーの上下左右に行き先を小さく表示)。
    /// デフォルト ON (2026-11-27 ユーザー指示)。旧設定にキーが無い場合は
    /// ON としてデコードする。
    var flickGuideLetters = true
    /// 着せ替えのマスター ON/OFF (2026-11-26 確定仕様)。デフォルト OFF で、
    /// OFF の間は背景画像・個別色のどちらも適用されず、従来どおり theme
    /// (システムのライト/ダーク追従) だけで描画する。
    var customizationEnabled = false
    /// 着せ替えの内容 (要素ごとの個別色＋背景画像まわり)。customizationEnabled
    /// が ON のときだけ効く。定義は KeyboardAppearance.swift。
    var customAppearance = CustomAppearance()
    /// ライブ変換 (バッチK)。デフォルト OFF。期限切れ時は強制 OFF。
    var liveConversion = false
    /// 変換モード (バッチN)。デフォルトは「標準」(現行挙動そのまま)。
    var conversionMode: ConversionMode = .standard
    // 定型文はこの共有設定には含めない。キーボード拡張自身の PhraseStore が持ち、
    // App Group の署名状態に左右されないようにするため（旧データの phrases キーは
    // デコード時に無視される。移行は PhraseStore の legacyPhrases が担う）。

    static let defaults = LayoutSettings()
    static let prefix = "NUMBERKEY_LAYOUT_V1:"

    private enum CodingKeys: String, CodingKey { case version, keyHeight, theme, japanese, flickMode, flickGuideLetters, customizationEnabled, customAppearance, liveConversion, conversionMode }
    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
        keyHeight = try values.decodeIfPresent(Double.self, forKey: .keyHeight) ?? 0
        theme = try values.decodeIfPresent(Int.self, forKey: .theme) ?? 2
        japanese = try values.decodeIfPresent(Bool.self, forKey: .japanese) ?? true
        flickMode = try values.decodeIfPresent(Bool.self, forKey: .flickMode) ?? false
        flickGuideLetters = try values.decodeIfPresent(Bool.self, forKey: .flickGuideLetters) ?? true
        customizationEnabled = try values.decodeIfPresent(Bool.self, forKey: .customizationEnabled) ?? false
        customAppearance = try values.decodeIfPresent(CustomAppearance.self, forKey: .customAppearance) ?? CustomAppearance()
        liveConversion = try values.decodeIfPresent(Bool.self, forKey: .liveConversion) ?? false
        conversionMode = try values.decodeIfPresent(ConversionMode.self, forKey: .conversionMode) ?? .standard
    }

    var isValid: Bool {
        version == 1
        && keyHeight.isFinite && (keyHeight == 0 || (32...60).contains(keyHeight))
        && (0...2).contains(theme)
        && customAppearance.isValid
    }
    func exportString() -> String {
        Self.prefix + ((try? JSONEncoder().encode(self)) ?? Data()).base64EncodedString()
    }
    static func decode(_ text: String) -> LayoutSettings? {
        guard text.count < 16_384, text.hasPrefix(prefix),
              let data = Data(base64Encoded: String(text.dropFirst(prefix.count))),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.isValid else { return nil }
        return value
    }
}

struct KeyboardSettings {
    static let appGroupIdentifier = "group.jp.onejpkey.NumberKey"
    /// キーボードが最後に開かれた時刻（本体アプリのセットアップガイドが
    /// 「設定できたか」の判定に使う。書けるのはフルアクセス時だけなので、
    /// 値があること自体がフルアクセス許可済みの証拠になる）。
    static let lastActivatedKey = "keyboard.lastActivatedAt.v1"
    static func recordActivation() {
        UserDefaults(suiteName: appGroupIdentifier)?
            .set(Date().timeIntervalSince1970, forKey: lastActivatedKey)
    }
    static var lastActivatedAt: Date? {
        guard let t = UserDefaults(suiteName: appGroupIdentifier)?
            .object(forKey: lastActivatedKey) as? Double else { return nil }
        return Date(timeIntervalSince1970: t)
    }
    static var sharedContainerAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) != nil
    }
    let defaults: UserDefaults
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: Self.appGroupIdentifier) ?? .standard
    }

    static func migrateLegacyAppPreferences() {
        guard let shared = UserDefaults(suiteName: appGroupIdentifier),
              !shared.bool(forKey: "layout.v1.migratedFromApp") else { return }
        let legacy = UserDefaults.standard
        for key in ["layout.v1", "japanese", "theme"] {
            if let value = legacy.object(forKey: key) { shared.set(value, forKey: key) }
        }
        shared.set(true, forKey: "layout.v1.migratedFromApp")
    }

    static func migrateLegacyExtensionPreferences() {
        guard let shared = UserDefaults(suiteName: appGroupIdentifier) else { return }
        let legacy = UserDefaults.standard
        for key in ["layout.v1", "japanese", "theme"] {
            if shared.object(forKey: key) == nil, let value = legacy.object(forKey: key) {
                shared.set(value, forKey: key)
            }
        }
    }
    var snapshot: LayoutSettings {
        get {
            if let data = defaults.data(forKey: "layout.v1"),
               let value = try? JSONDecoder().decode(LayoutSettings.self, from: data), value.isValid { return value }
            var value = LayoutSettings.defaults
            if defaults.object(forKey: "theme") != nil { value.theme = min(2, max(0, defaults.integer(forKey: "theme"))) }
            return value
        }
        nonmutating set {
            guard newValue.isValid, let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: "layout.v1")
        }
    }
    var japanese: Bool {
        get { defaults.object(forKey: "japanese") as? Bool ?? snapshot.japanese }
        nonmutating set { defaults.set(newValue, forKey: "japanese") }
    }
    func apply(_ value: LayoutSettings) { snapshot = value; japanese = value.japanese }
}

/// 学習リセット要求の世代管理 (バッチK3)。
/// アプリ本体はキーボード拡張の Application Support (NumberKey/KeyboardMemory) を
/// 直接削除できないため、共有 App Group UserDefaults の要求世代を +1 するだけにする。
/// キーボード拡張は起動・再表示時 (組成が空のとき) に未適用世代を検知して 1 回だけ
/// 学習ディレクトリ削除・変換器再生成・選択履歴消去を実行し、適用済み世代を記録する。
struct LearningResetStore {
    static let appGroupID = "group.jp.onejpkey.NumberKey"
    static let requestedGenerationKey = "learningReset.requestedGeneration.v1"
    static let appliedGenerationKey = "learningReset.appliedGeneration.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: Self.appGroupID) ?? .standard
    }

    var requestedGeneration: Int {
        defaults.integer(forKey: Self.requestedGenerationKey)
    }

    var appliedGeneration: Int {
        defaults.integer(forKey: Self.appliedGenerationKey)
    }

    /// アプリ側: 要求世代を +1 するのみ (ファイル削除は行わない)。
    @discardableResult
    func requestReset() -> Int {
        let next = requestedGeneration + 1
        defaults.set(next, forKey: Self.requestedGenerationKey)
        return next
    }

    /// 未適用のリセット要求世代があれば返す (適用済みまたは未要求なら nil)。
    func pendingGeneration() -> Int? {
        let req = requestedGeneration
        return (req > 0 && req != appliedGeneration) ? req : nil
    }

    /// キーボード側: 指定世代のリセット完了を記録する。
    func markApplied(_ generation: Int) {
        defaults.set(generation, forKey: Self.appliedGenerationKey)
    }

    /// 未適用世代があれば performReset を 1 回だけ実行し、適用済み世代を記録する。
    @discardableResult
    func applyPendingIfNeeded(_ performReset: () -> Void) -> Bool {
        guard let generation = pendingGeneration() else { return false }
        performReset()
        markApplied(generation)
        return true
    }
}

/// 変換診断の共有スナップショット (件数・真偽値のみ、ユーザーテキストは一切保存しない, バッチK5)。
struct ConversionDiagnosticsSnapshot: Codable, Equatable {
    var mainResultsCount: Int = 0
    var droppedCount: Int = 0
    var convertedCount: Int = 0
    var rescueTriggered: Bool = false
    var rescueRecovered: Bool = false
    var rankingPath: String = "none"
    var v3Loaded: Bool = false
    var v2Loaded: Bool = false
}

struct ConversionDiagnosticsStore {
    static let storageKey = "conversionDiagnostics.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: LearningResetStore.appGroupID) ?? .standard
    }

    func load() -> ConversionDiagnosticsSnapshot? {
        guard let data = defaults.data(forKey: Self.storageKey) else { return nil }
        return try? JSONDecoder().decode(ConversionDiagnosticsSnapshot.self, from: data)
    }

    func record(_ snapshot: ConversionDiagnosticsSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
