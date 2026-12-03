import XCTest
@testable import PhraseStore

/// バッチC: 課金整合性。
/// §7 共有拡張は試用終了後にクリップボード履歴へ保存しない。
/// §24 返金・取消で権利を失ったら共有の購入フラグを false に戻す。
final class BillingConsistencyTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "BillingConsistencyTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    // MARK: - §7 共有拡張の試用ゲート

    /// 共有拡張と同じ判定 (PurchaseState → premiumFeaturesEnabled) を状態ごとに作る。
    private func premiumEnabled(_ state: PurchaseState) -> Bool { state.premiumFeaturesEnabled }

    func testExpiredTrialSavesNothingAndDoesNotClaimSuccess() {
        var storeCreated = false
        let outcome = SharedTextImport.importTexts(
            ["共有したテキスト", "https://example.com/"], premiumEnabled: premiumEnabled(.expired),
            makeStore: { storeCreated = true; return ClipboardHistoryStore(defaults: self.defaults) })
        XCTAssertEqual(outcome, .premiumExpired)
        XCTAssertFalse(storeCreated, "試用終了後に保存先へ触れている")
        XCTAssertEqual(ClipboardHistoryStore(defaults: defaults).items, [])
        let message = SharedTextImport.message(for: outcome)
        XCTAssertNotEqual(message, SharedTextImport.message(for: .saved(count: 2)))
        XCTAssertFalse(message.contains("保存しました"), "保存していないのに保存成功の文言: \(message)")
        XCTAssertFalse(SharedTextImport.closesAutomatically(outcome), "案内を読む前に閉じてしまう")
    }

    func testTrialAndUnlockedSaveAsBefore() {
        for state in [PurchaseState.trial(daysLeft: 1), .trial(daysLeft: 7), .unlocked] {
            defaults.removePersistentDomain(forName: suiteName)
            let outcome = SharedTextImport.importTexts(
                ["一つ目", "二つ目"], premiumEnabled: premiumEnabled(state),
                makeStore: { ClipboardHistoryStore(defaults: self.defaults) })
            XCTAssertEqual(outcome, .saved(count: 2), "\(state)")
            XCTAssertEqual(ClipboardHistoryStore(defaults: defaults).items, ["二つ目", "一つ目"], "\(state)")
            XCTAssertEqual(SharedTextImport.message(for: outcome), "クリップボード履歴に保存しました")
            XCTAssertTrue(SharedTextImport.closesAutomatically(outcome))
        }
    }

    func testRecordableFilterRunsAfterGate() {
        // ゲートを通った後は、空白のみ・長すぎるものを除いて保存する (従来どおり)。
        let tooLong = String(repeating: "あ", count: ClipboardHistoryStore.maxLength + 1)
        let outcome = SharedTextImport.importTexts(
            ["  \n", tooLong, "有効"], premiumEnabled: true,
            makeStore: { ClipboardHistoryStore(defaults: self.defaults) })
        XCTAssertEqual(outcome, .saved(count: 1))
        XCTAssertEqual(ClipboardHistoryStore(defaults: defaults).items, ["有効"])
        let empty = SharedTextImport.importTexts(
            ["  ", tooLong], premiumEnabled: true,
            makeStore: { ClipboardHistoryStore(defaults: self.defaults) })
        XCTAssertEqual(empty, .nothingToSave)
        XCTAssertEqual(SharedTextImport.message(for: empty), "保存できるテキストがありませんでした")
        // 試用終了後は、保存できるテキストが無い場合も試用終了の案内を出す (ゲートが先)。
        XCTAssertEqual(SharedTextImport.importTexts(["  "], premiumEnabled: false,
                                                    makeStore: { ClipboardHistoryStore(defaults: self.defaults) }),
                       .premiumExpired)
    }

    func testGateIsFailOpenWhenStateCannotBeRead() {
        // 試用開始日が読めない (Keychain の読み取り失敗) かつ購入フラグも読めない
        // 場合は試用扱い = 保存する。
        let state = PurchaseLogic.evaluate(trialStart: nil, unlocked: false, now: Date())
        XCTAssertTrue(premiumEnabled(state))
    }

    func testShareExtensionTargetIncludesPurchaseState() throws {
        // xcodegen の入力 (project.yml) で、共有拡張ターゲットの sources に
        // PurchaseState.swift と判定ロジックが含まれていること。
        let yaml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        let shareSection = try XCTUnwrap(yaml.components(separatedBy: "\n  NumberKeyShare:\n").last?
            .components(separatedBy: "\n    settings:").first, "NumberKeyShare の sources が見つからない")
        XCTAssertTrue(shareSection.contains("path: Keyboard/PurchaseState.swift"))
        XCTAssertTrue(shareSection.contains("path: Keyboard/SharedTextImport.swift"))
        XCTAssertTrue(shareSection.contains("path: Keyboard/ClipboardHistory.swift"))
        // 生成済みの Xcode プロジェクト (xcodegen の出力, リポジトリ外) での確認は、
        // xcodegen を実行してビルドする手順側で行う。
    }

    func testShareExtensionSharesKeychainGroupWithKeyboard() throws {
        // 試用開始日は Keychain の共有グループ (先頭のアクセスグループ) に入る。
        // 共有拡張が同じグループを持たないと読み取りが常に失敗し、フェイル
        // オープンで常に「試用中」と判定されてゲートが効かない。
        func groups(_ path: String) throws -> [String] {
            let data = try Data(contentsOf: repoRoot.appendingPathComponent(path))
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            return plist?["keychain-access-groups"] as? [String] ?? []
        }
        let keyboard = try groups("Keyboard/NumberKeyKeyboard.entitlements")
        let share = try groups("ShareExtension/ShareExtension.entitlements")
        XCTAssertFalse(keyboard.isEmpty)
        XCTAssertEqual(share.first, keyboard.first, "共有拡張の先頭の Keychain グループがキーボードと違う")
    }

    // MARK: - §24 返金・取消時の購入フラグ

    private func observation(_ productID: String = PurchaseLogic.productID,
                             verified: Bool = true, revoked: Bool = false) -> EntitlementLogic.Observation {
        .init(productID: productID, verified: verified, revoked: revoked)
    }

    private var flag: Bool? { defaults.object(forKey: PurchaseFlags.unlockedKey) as? Bool }

    func testEntitledWritesTrue() {
        let decision = EntitlementLogic.decide([observation()])
        XCTAssertEqual(decision, .entitled)
        PurchaseFlags.apply(decision, in: defaults)
        XCTAssertEqual(flag, true)
    }

    func testNoEntitlementWritesFalse() {
        PurchaseFlags.setUnlocked(true, in: defaults)  // 以前の購入で true が残っている
        // 列挙が空 (返金後・未購入)。
        XCTAssertEqual(EntitlementLogic.decide([]), .notEntitled)
        PurchaseFlags.apply(EntitlementLogic.decide([]), in: defaults)
        XCTAssertEqual(flag, false, "権利が無いのにフラグが true のまま")
        // すべて取消済み。
        PurchaseFlags.setUnlocked(true, in: defaults)
        let revoked = EntitlementLogic.decide([observation(revoked: true), observation(revoked: true)])
        XCTAssertEqual(revoked, .notEntitled)
        PurchaseFlags.apply(revoked, in: defaults)
        XCTAssertEqual(flag, false)
        // 他のプロダクトの権利だけでは解放しない。
        XCTAssertEqual(EntitlementLogic.decide([observation("jp.onejpkey.other")]), .notEntitled)
    }

    func testAnyValidEntitlementAmongSeveralIsEnough() {
        // ファミリー共有などで複数の取引: 1つでも有効なら true。
        let decision = EntitlementLogic.decide([observation(revoked: true), observation(), observation(revoked: true)])
        XCTAssertEqual(decision, .entitled)
        // 検証に失敗した取引が混ざっていても、有効な取引があれば true。
        XCTAssertEqual(EntitlementLogic.decide([observation(verified: false), observation()]), .entitled)
    }

    func testUnreadableEntitlementKeepsCurrentFlag() {
        // 対象プロダクトの取引が検証に失敗し、有効な権利を確認できない:
        // 購入済みの利用者を誤って未購入扱いにしないよう、フラグは書き換えない。
        PurchaseFlags.setUnlocked(true, in: defaults)
        let decision = EntitlementLogic.decide([observation(verified: false)])
        XCTAssertEqual(decision, .indeterminate)
        PurchaseFlags.apply(decision, in: defaults)
        XCTAssertEqual(flag, true)
        // 未購入のまま判定できない場合も、勝手に true にはしない。
        defaults.removeObject(forKey: PurchaseFlags.unlockedKey)
        PurchaseFlags.apply(decision, in: defaults)
        XCTAssertNil(flag)
    }

    func testPurchaseRefundRepurchaseSequence() {
        // 購入 → 返金 → 再購入 の各時点でフラグが正しい値になる。
        let timeline: [([EntitlementLogic.Observation], Bool)] = [
            ([observation()], true),                                  // 購入
            ([observation(revoked: true)], false),                    // 返金
            ([observation(revoked: true), observation()], true),      // 再購入
        ]
        for (observations, expected) in timeline {
            PurchaseFlags.apply(EntitlementLogic.decide(observations), in: defaults)
            XCTAssertEqual(flag, expected)
            // 拡張側の評価もフラグに従う (試用期限切れの端末を想定)。
            let trialStart = Date(timeIntervalSince1970: 0)
            let state = PurchaseLogic.evaluate(trialStart: trialStart, unlocked: flag ?? false, now: Date())
            XCTAssertEqual(state, expected ? .unlocked : .expired)
        }
    }
}
