import UIKit
import UIKit.UIGestureRecognizerSubclass

enum KeyboardAction { case shift, delete, symbols, space, enter, paste }

final class KeyboardKey: UIButton {
    var normalColor: UIColor = .darkGray
    var pressedColor: UIColor = .gray
    /// shadowPath を設定済みのサイズ。サイズが変わったときだけ張り直す。
    var shadowSize: CGSize = .zero
    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? pressedColor : normalColor }
    }
    /// 文字キーの受け持ち矩形 (自身の座標系)。キー面の周囲の隙間まで含む
    /// (KeyHitTiling)。nil のキー (下段など) は従来どおりフレームで判定する。
    var hitArea: CGRect?
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if let hitArea { return hitArea.contains(point) }
        return super.point(inside: point, with: event)
    }
}

/// キー上の水平スワイプを追跡する認識器 (カーソル移動・削除スクラブで共用)。
/// 最初の指だけを追い、開始点からの移動量を track に渡して判定を受け取る。
/// 判定と量子化は SwipeGestures.swift の純粋な型が行う。別の指が触れたら
/// (連打中) 未判定なら失敗させ、その指の入力は通常どおりボタンへ流す。
/// 認識したら cancelsTouchesInView により、追っていた指のボタン操作は
/// キャンセルされる (タップとしての入力は行われない)。
final class KeySwipeGestureRecognizer: UIGestureRecognizer {
    enum Outcome { case undecided, active, failed, finished }
    /// 開始点からの移動量 (dx, dy) を受け取って判定を返す。
    var track: ((Double, Double) -> Outcome)?
    /// 認識する直前 (ボタンへキャンセルが届く前) に呼ぶ。
    var onRecognize: (() -> Void)?
    /// 追跡の終了 (成否によらず) に呼ぶ。トラッカーの初期化に使う。
    var onReset: (() -> Void)?
    private var tracked: UITouch?
    private var start = CGPoint.zero
    var isTracking: Bool { tracked != nil }
    /// 追跡中の指が触れたビュー (キー)。
    var trackedView: UIView? { tracked?.view }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            if tracked == nil, state == .possible {
                tracked = touch
                start = touch.location(in: view)
            } else if touch !== tracked {
                ignore(touch, for: event)
                if state == .possible { state = .failed }
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        let point = tracked.location(in: view)
        switch track?(Double(point.x - start.x), Double(point.y - start.y)) ?? .undecided {
        case .undecided:
            break
        case .active:
            if state == .possible {
                onRecognize?()
                state = .began
            } else if state == .began || state == .changed {
                state = .changed
            }
        case .failed:
            if state == .possible { state = .failed }
        case .finished:
            if state == .began || state == .changed { state = .ended }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        state = (state == .began || state == .changed) ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        state = (state == .began || state == .changed) ? .cancelled : .failed
    }

    override func reset() {
        super.reset()
        tracked = nil
        onReset?()
    }
}

@MainActor
final class KeyboardCanvas: UIView, UIGestureRecognizerDelegate {
    var onText: ((String) -> Void)?
    var onAction: ((KeyboardAction) -> Void)?
    /// 文字キー上の左右スワイプによるカーソル移動 (右=文末方向が正の文字数)。
    var onCursorMove: ((Int) -> Void)?
    /// カーソル移動モードに入ったとき、そのタッチの touchDown で入力済みの
    /// 文字を取り消す (直前の onText 1 回ぶんを巻き戻す)。
    var onRetractText: (() -> Void)?
    var onCaps: (() -> Void)?
    var configureGlobe: ((UIButton) -> Void)?
    var configureSwitchKey: ((UIButton) -> Void)?
    var configureMenu: ((UIButton) -> Void)?
    var configureSpaceMenu: ((UIButton) -> Void)?
    private var settings = LayoutSettings.defaults
    private var characterRows: [[KeyboardKey]] = []
    private var values: [[String]] = []
    /// シフト切替用に configure 時へ先行計算したタイトル表。切替のたびに
    /// uppercased() を全キーへ計算し直さないためのキャッシュ。
    private var normalTitles: [[String]] = []
    private var shiftedTitles: [[String]] = []
    private let shiftImage = UIImage(systemName: "shift")
    private let shiftFillImage = UIImage(systemName: "shift.fill")
    private let capsImage = UIImage(systemName: "capslock.fill")
    private var shiftButton: KeyboardKey?
    private var deleteButton: KeyboardKey?
    private var spaceButton: KeyboardKey?
    private var bottom: [KeyboardKey] = []
    private var popup: UILabel?
    private var shifted = false
    private var symbols = false
    private var japaneseMode = true
    private var dark: Bool { settings.theme == 2 || (settings.theme == 0 && traitCollection.userInterfaceStyle != .light) }
    /// 実効パレット (configure で設定から解決する)。着せ替え OFF では
    /// 現行色と一致する standard になる。
    private var palette = KeyboardPalette.standard(dark: true)
    private var keyColor: UIColor { palette.keyFace.uiColor }

    // MARK: スワイプジェスチャ (カーソル移動・削除スクラブ)
    //
    // 文字キーは従来どおり touchDown で確定する (打鍵の確定タイミング・順序は
    // スワイプ導入前と同一)。押したまま左右へスワイプしてカーソル移動モードに
    // 入ったら、そのタッチの touchDown で入力済みの文字を onRetractText で
    // 取り消してからカーソルを動かす (開始キーの文字は残らない)。
    private var characterKeys: Set<ObjectIdentifier> = []
    /// 直近に touchDown で文字を確定したキー。カーソル移動モードに入った
    /// タッチのキーがこれと同じときだけ取り消す (touchUpInside で確定する
    /// 長押しメニュー付きの数字キーは、キャンセルで入力されないので取り消さない)。
    private var lastCommittedOnDownKey: ObjectIdentifier?
    /// 連打中 (直近の文字キー touchDown 確定から 300 ms 未満) のカーソル移動スワイプ抑止ゲート。
    private var cursorSwipeGate = CursorSwipeTypingGate()
    /// 時刻取得 (テストから決定的に注入可能)。既定は単調増加のシステム稼働時間。
    var swipeClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var cursorTracker = CursorSwipeTracker()
    private var deleteTracker = DeleteSwipeTracker()
    private lazy var cursorSwipe: KeySwipeGestureRecognizer = {
        let recognizer = KeySwipeGestureRecognizer(target: nil, action: nil)
        recognizer.delegate = self
        recognizer.track = { [weak self] dx, dy in
            guard let self else { return .failed }
            return self.handleCursorSwipe(dx: dx, dy: dy, startKey: self.cursorSwipe.trackedView)
        }
        recognizer.onRecognize = { [weak self] in self?.hidePopup() }
        recognizer.onReset = { [weak self] in self?.cursorTracker = CursorSwipeTracker() }
        return recognizer
    }()
    /// カーソル移動スワイプの移動量 1 回ぶんを処理する (認識器の track の本体)。
    /// カーソル移動モードに入った最初の更新では、カーソルを動かす「前に」
    /// 開始キーの touchDown で入力済みの文字を取り消す。先に動かすと VC の
    /// 打鍵通し番号が進み、取り消しが「後続の打鍵あり」と判定されて効かない。
    /// 最初の更新の移動量も捨てずに、取り消し後の状態へ適用する。
    func handleCursorSwipe(dx: Double, dy: Double, startKey: UIView?) -> KeySwipeGestureRecognizer.Outcome {
        let wasPending = cursorTracker.state == .pending
        let steps = cursorTracker.update(dx: dx, dy: dy)
        switch cursorTracker.state {
        case .pending: return .undecided
        case .failed: return .failed
        case .stopped: return .finished
        case .moving:
            if wasPending, let startKey, lastCommittedOnDownKey == ObjectIdentifier(startKey) {
                lastCommittedOnDownKey = nil
                onRetractText?()
            }
            if steps != 0 { onCursorMove?(steps) }
            return .active
        }
    }
    private lazy var deleteSwipe: KeySwipeGestureRecognizer = {
        let recognizer = KeySwipeGestureRecognizer(target: nil, action: nil)
        recognizer.delegate = self
        recognizer.track = { [weak self] dx, dy in
            guard let self else { return .failed }
            let deletions = self.deleteTracker.update(dx: dx, dy: dy)
            switch self.deleteTracker.state {
            case .pending: return .undecided
            case .failed: return .failed
            case .scrubbing:
                for _ in 0..<deletions { self.onAction?(.delete) }
                return .active
            }
        }
        recognizer.onReset = { [weak self] in self?.deleteTracker = DeleteSwipeTracker() }
        return recognizer
    }()

    /// 新しい文字キータッチ開始時にカーソル移動スワイプを許可するかを判定し、
    /// そのタッチ用の `cursorTracker` を準備する。
    /// 連打ウィンドウ (< 300 ms) 内ならトラッカーを最初から `.failed` にして
    /// false を返す (そのタッチは終了まで通常のキー入力のまま)。
    @discardableResult
    func prepareCursorSwipeForTouch(at time: TimeInterval? = nil) -> Bool {
        let now = time ?? swipeClock()
        cursorTracker = cursorSwipeGate.makeTracker(at: now)
        return cursorTracker.state == .pending
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let recognizer = gestureRecognizer as? KeySwipeGestureRecognizer else { return true }
        // 追跡中は別の指も受け取る (連打で未判定のスワイプを失敗させるため)。
        if recognizer.isTracking { return true }
        guard let view = touch.view else { return false }
        if recognizer === cursorSwipe {
            guard !symbols && characterKeys.contains(ObjectIdentifier(view)) else { return false }
            return prepareCursorSwipeForTouch()
        }
        if recognizer === deleteSwipe { return view === deleteButton }
        return true
    }

    func configure(_ settings: LayoutSettings, shifted: Bool, symbols: Bool, japanese: Bool) {
        self.settings = settings; self.shifted = shifted
        self.symbols = symbols; self.japaneseMode = japanese
        palette = settings.resolvedPalette(dark: dark)
        subviews.forEach { $0.removeFromSuperview() }
        popup = nil; characterRows = []; bottom = []; characterKeys = []; lastCommittedOnDownKey = nil
        if cursorSwipe.view == nil { addGestureRecognizer(cursorSwipe) }
        if deleteSwipe.view == nil { addGestureRecognizer(deleteSwipe) }
        lastLayoutFont = -1  // キーを作り直したのでフォントを当て直させる
        // 背景画像は VC のルート側に敷く。画像使用時はキャンバスを透明に
        // してルートの画像を見せ、使わないときは従来どおりパレット背景。
        backgroundColor = settings.usesBackgroundImage ? .clear : palette.background.uiColor
        if symbols {
            // 記号は1画面に統合した (旧2ページ制は廃止)。[ ] { } は専用
            // キーを置かず、( ) キー入力直後の変換候補から選ぶ。残りの
            // ¥ はシフト位置のキーが担う (configure の shiftButton 参照)。
            let mainSymbols = ["-", "/", ":", ";", "(", ")", "$", "&", "@", String(UnicodeScalar(34)!)]
            let secondSymbols = [".", ",", "?", "!", "'", "#", "%", "^", "*", "="]
            let backslash = String(UnicodeScalar(92)!)
            let thirdSymbols = ["_", backslash, "|", "~", "<", ">", "+", "€", "£", "•"]
            let digitRow = japanese ? LayoutSettings.standardRows[0].map(japaneseFullWidth) : LayoutSettings.standardRows[0]
            values = [digitRow,
                      japanese ? mainSymbols.map(japaneseFullWidth) : mainSymbols,
                      japanese ? secondSymbols.map(japaneseFullWidth) : secondSymbols,
                      japanese ? thirdSymbols.map(japaneseFullWidth) : thirdSymbols]
        } else {
            values = LayoutSettings.standardRows
        }
        normalTitles = values
        shiftedTitles = values.map { row in row.map { $0.uppercased() } }
        let alternates = ["1":"!", "2":"@", "3":"#", "4":"$", "5":"%", "6":"^", "7":"&", "8":"*", "9":"(", "0":")",
                          "１":"！", "２":"＠", "３":"＃", "４":"＄", "５":"％", "６":"＾", "７":"＆", "８":"＊", "９":"（", "０":"）"]
        for row in values {
            characterRows.append(row.map { text in
                // 文字キーは touchDown で確定する: touchUpInside だと、離す前に
                // 指が少しでもキー外へ流れると入力が落ちる (ユーザーの
                // 「文字が抜ける」の主因)。長押しメニュー付きの数字キーだけは
                // メニュー選択と二重入力にならないよう従来のまま。
                let commitsOnDown = alternates[text] == nil
                let button = makeKey(text, commitOnDown: commitsOnDown) { [weak self] in
                    guard let self else { return }
                    if commitsOnDown { self.cursorSwipeGate.recordCommit(at: self.swipeClock()) }
                    self.onText?(text)
                }
                characterKeys.insert(ObjectIdentifier(button))
                let id = ObjectIdentifier(button)
                button.addAction(UIAction { [weak self] _ in
                    self?.lastCommittedOnDownKey = commitsOnDown ? id : nil
                }, for: .touchDown)
                button.accessibilityIdentifier = text
                if let alternate = alternates[text] {
                    button.menu = UIMenu(children: [UIAction(title: alternate) { [weak self] _ in self?.onText?(alternate) }])
                }
                button.addAction(UIAction { [weak self, weak button] _ in
                    if let button { self?.showPopup(button) }
                }, for: [.touchDown, .touchDragEnter])
                button.addAction(UIAction { [weak self] _ in self?.hidePopup() },
                                 for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
                return button
            })
        }
        // 記号モードではシフト位置のキーを ¥ キーとして使う (ページ切替が
        // 無くなって空いた枠)。文字キーなので touchDown で確定させる。
        // 値 "¥" は VC 側で日本語モード時に ￥ へ全角化される。
        shiftButton = makeKey(symbols ? (japanese ? "￥" : "¥") : "", commitOnDown: symbols) { [weak self] in
            guard let self else { return }
            if symbols {
                self.cursorSwipeGate.recordCommit(at: self.swipeClock())
                self.onText?("¥")
            } else {
                self.onAction?(.shift)
            }
        }
        shiftButton?.accessibilityLabel = symbols ? "円記号" : "シフト"
        if !symbols {
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleShift(_:)))
            doubleTap.numberOfTapsRequired = 2
            shiftButton?.addGestureRecognizer(doubleTap)
        }
        deleteButton = makeKey("") { [weak self] in self?.onAction?(.delete) }
        deleteButton?.setImage(UIImage(systemName: "delete.left.fill"), for: .normal)
        deleteButton?.accessibilityLabel = "削除"
        let symbolsKey = makeKey(symbols ? "ABC" : "123") { [weak self] in self?.onAction?(.symbols) }
        symbolsKey.accessibilityLabel = symbols ? "英字配列" : "数字と記号"
        configureMenu?(symbolsKey)
        let globe = makeKey("", action: nil)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.accessibilityLabel = "次のキーボード"
        configureGlobe?(globe)
        // iPad では iOS 側の地球キーがキーボード下に出ないため、このままでは
        // One Keyboard から他キーボードへ抜ける手段が無くなる。iPad のとき
        // だけ本物の切替キーを最下段の左端に足す (配線は VC 側で行う)。
        var switchKey: KeyboardKey?
        if UIDevice.current.userInterfaceIdiom == .pad {
            let key = makeKey("", action: nil)
            key.setImage(UIImage(systemName: "keyboard"), for: .normal)
            key.accessibilityLabel = "キーボード切替"
            configureSwitchKey?(key)
            switchKey = key
        }
        let space = makeKey(japanese ? "日本語" : "space") { [weak self] in self?.onAction?(.space) }
        configureSpaceMenu?(space)
        let comma = makeKey(japanese ? "、" : ",", commitOnDown: true) { [weak self] in
            guard let self else { return }
            self.cursorSwipeGate.recordCommit(at: self.swipeClock())
            self.onText?(japanese ? "、" : ",")
        }
        comma.accessibilityLabel = japanese ? "読点" : "comma"
        let period = makeKey(japanese ? "。" : ".", commitOnDown: true) { [weak self] in
            guard let self else { return }
            self.cursorSwipeGate.recordCommit(at: self.swipeClock())
            self.onText?(japanese ? "。" : ".")
        }
        period.accessibilityLabel = japanese ? "句点" : "period"
        let enter = makeKey("return") { [weak self] in self?.onAction?(.enter) }
        enter.accessibilityLabel = "改行"
        let pasteHold = UILongPressGestureRecognizer(target: self, action: #selector(returnHold(_:)))
        enter.addGestureRecognizer(pasteHold)
        spaceButton = space
        bottom = switchKey.map { [$0, symbolsKey, globe, comma, space, period, enter] }
            ?? [symbolsKey, globe, comma, space, period, enter]
        // 再構築前の確定/改行の表示状態を引き継ぐ。
        let composing = lastComposing ?? false
        lastComposing = nil
        setComposing(composing)
        setJapaneseMode(japanese)
        updateShift(shifted, caps: false)
        setNeedsLayout()
    }

    private func makeKey(_ title: String, commitOnDown: Bool = false, action: (() -> Void)?) -> KeyboardKey {
        let key = KeyboardKey(type: .custom)
        key.setTitle(title, for: .normal)
        key.setTitleColor(palette.keyText.uiColor, for: .normal)
        key.tintColor = palette.keyText.uiColor
        key.normalColor = keyColor
        key.pressedColor = palette.keyPressed.uiColor
        key.backgroundColor = key.normalColor
        key.layer.cornerRadius = 5
        key.layer.shadowColor = UIColor.black.cgColor
        key.layer.shadowOpacity = 0.25
        key.layer.shadowRadius = 0.5
        key.layer.shadowOffset = CGSize(width: 0, height: 1)
        key.titleLabel?.adjustsFontSizeToFitWidth = true
        key.titleLabel?.minimumScaleFactor = 0.65
        key.accessibilityLabel = title
        if let action { key.addAction(UIAction { _ in action() }, for: commitOnDown ? .touchDown : .touchUpInside) }
        addSubview(key)
        return key
    }

    // MARK: - 寸法 (自動レイアウトは純正キーボード準拠)
    // 基準幅 1206 = 402pt @3x (iPhone 17)。自動 (keyHeight == 0) では
    // 本体行のキー高 43pt / 行ピッチ 54pt (間隔 11pt) を純正に一致させる。
    // 数字行は純正に無い One Keyboard の補助行なので従来寸法 (38pt @402) を保つ。
    // 手動指定 (keyHeight != 0) は従来どおり全行一律で自動より優先される。
    private func auxKeyHeight(width: CGFloat) -> CGFloat {
        settings.keyHeight == 0 ? min(49, max(32, width * 114 / 1206)) : CGFloat(settings.keyHeight)
    }
    private func mainKeyHeight(width: CGFloat) -> CGFloat {
        settings.keyHeight == 0 ? min(58, max(36, width * 129 / 1206)) : CGFloat(settings.keyHeight)
    }
    private func rowGap(width: CGFloat) -> CGFloat {
        settings.keyHeight == 0 ? min(16, max(8, width * 33 / 1206)) : width * 26 / 1206
    }
    private func rowHeight(_ row: Int, width: CGFloat) -> CGFloat {
        row == 0 ? auxKeyHeight(width: width) : mainKeyHeight(width: width)
    }

    /// キーの影に明示的な shadowPath を与える。パスが無いと、タイトル変更
    /// などでキーが再描画されるたびに Core Animation がレイヤーのアルファ
    /// 形状から影を再計算する (オフスクリーンパス)。形は角丸矩形で固定なので
    /// サイズが変わったときだけ張り直せばよい。
    private func fixShadow(_ key: KeyboardKey) {
        guard key.shadowSize != key.frame.size else { return }
        key.shadowSize = key.frame.size
        key.layer.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: key.frame.size), cornerRadius: 5).cgPath
    }

    func preferredHeight(width: CGFloat) -> CGFloat {
        // 文字行4 + 下段1。記号モードも1画面化で文字行が4行になった。
        let rowCount: CGFloat = 5
        return auxKeyHeight(width: width)
            + mainKeyHeight(width: width) * (rowCount - 1)
            + rowGap(width: width) * (rowCount - 1) + 7
    }

    /// 下段（スペースキーの段）の上端。layoutSubviews の文字行の積み上げ
    /// （上端 3 から数字行＋本体行3つ、各行の後に行間）と同じ式（バッチI 改訂）。
    func bottomRowTop(width: CGFloat) -> CGFloat {
        3 + auxKeyHeight(width: width) + mainKeyHeight(width: width) * 3 + rowGap(width: width) * 4
    }

    private var lastLayoutFont: CGFloat = -1

    override func layoutSubviews() {
        super.layoutSubviews()
        guard characterRows.count == 4, bottom.count == 6 || bottom.count == 7 else { return }
        let width = bounds.width, edge = width * 9 / 1206, gap = width * 20 / 1206
        let verticalGap = rowGap(width: width)
        let keyWidth = (width - 2 * edge - 9 * gap) / 10
        // 行ごとの高さと開始 Y (数字行だけ補助行寸法、他は本体行寸法)。
        let rowHeights = characterRows.indices.map { rowHeight($0, width: width) }
        var rowYs: [CGFloat] = []
        var nextY: CGFloat = 3
        for height in rowHeights { rowYs.append(nextY); nextY += height + verticalGap }
        let bottomHeight = mainKeyHeight(width: width)
        let font = min(26, max(18, width * 66 / 1206))
        // フォントとシンボル設定は幅が変わったときだけ当て直す（レイアウトの
        // たびに全キーへ設定し直すと、それだけで再描画が走って重くなる）。
        let fontsChanged = font != lastLayoutFont
        let sideWidth = keyWidth * 1.34
        for (rowIndex, row) in characterRows.enumerated() {
            let count = row.count
            let rowWidth: CGFloat
            if symbols && rowIndex == 3 {
                let available = width - 2 * edge - 2 * sideWidth - 2 * gap
                rowWidth = min(keyWidth, (available - CGFloat(count - 1) * gap) / CGFloat(count))
            } else {
                rowWidth = keyWidth
            }
            let span = CGFloat(count) * rowWidth + CGFloat(count - 1) * gap
            let start = rowIndex < 2 ? edge : (width - span) / 2
            let y = rowYs[rowIndex]
            for (column, key) in row.enumerated() {
                key.frame = CGRect(x: start + CGFloat(column) * (rowWidth + gap), y: y, width: rowWidth, height: rowHeights[rowIndex])
                fixShadow(key)
                if fontsChanged { key.titleLabel?.font = .systemFont(ofSize: font) }
            }
        }
        let actionRow = 3
        let actionY = rowYs[actionRow]
        shiftButton?.frame = CGRect(x: edge, y: actionY, width: sideWidth, height: rowHeights[actionRow])
        deleteButton?.frame = CGRect(x: width - edge - sideWidth, y: actionY, width: sideWidth, height: rowHeights[actionRow])
        if let shiftButton { fixShadow(shiftButton) }
        if let deleteButton { fixShadow(deleteButton) }
        applyHitTiling(width: width)
        if fontsChanged {
            let icon = UIImage.SymbolConfiguration(pointSize: font + 2, weight: .semibold)
            if symbols {
                shiftButton?.titleLabel?.font = .systemFont(ofSize: font)
            } else {
                shiftButton?.setPreferredSymbolConfiguration(icon, forImageIn: .normal)
            }
            deleteButton?.setPreferredSymbolConfiguration(icon, forImageIn: .normal)
        }
        let weights: [CGFloat] = bottom.count == 7
            ? [110, 120, 110, 100, 460, 100, 242]
            : [120, 110, 100, 460, 100, 242]
        let available = width - 2 * edge - CGFloat(bottom.count - 1) * gap
        var x = edge
        let bottomY = nextY
        for i in bottom.indices {
            let key = bottom[i], w = available * weights[i] / weights.reduce(0, +)
            key.frame = CGRect(x: x, y: bottomY, width: w, height: bottomHeight)
            fixShadow(key)
            if fontsChanged {
                key.titleLabel?.font = .systemFont(ofSize: min(20, max(15, font * 0.82)))
                key.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: font + 3, weight: .regular), forImageIn: .normal)
            }
            x += w + gap
        }
        if fontsChanged { lastLayoutFont = font }
    }

    /// 文字キー領域 (4行・全幅、1行目の上端から4行目の下端まで) を隙間なく
    /// 各キーへ割り当てる。見た目 (フレーム) は変えず、受け持ち矩形だけ設定する。
    private func applyHitTiling(width: CGFloat) {
        var keys = characterRows
        if let shiftButton { keys[3].insert(shiftButton, at: 0) }
        if let deleteButton { keys[3].append(deleteButton) }
        let faces = keys.map { $0.map(\.frame) }
        guard let top = faces.first?.first?.minY, let bottom = faces.last?.first?.maxY else { return }
        let tiles = KeyHitTiling.territories(rows: faces, area: CGRect(x: 0, y: top, width: width, height: bottom - top))
        for (row, tileRow) in zip(keys, tiles) {
            for (key, tile) in zip(row, tileRow) {
                key.hitArea = tile.offsetBy(dx: -key.frame.minX, dy: -key.frame.minY)
            }
        }
    }

    func updateShift(_ shifted: Bool, caps: Bool) {
        self.shifted = shifted
        // 変わるキーだけを書き換える。setTitle はタイトルの再計測と再描画を
        // 伴うため、数字行のように変わらないキーへ毎回呼ぶと切替全体が重くなる。
        // タイトル表は configure 時に先行計算したキャッシュを使う。
        let titles = (shifted && !symbols) ? shiftedTitles : normalTitles
        for (rowIndex, row) in characterRows.enumerated() {
            for (column, button) in row.enumerated() {
                let title = titles[rowIndex][column]
                if button.title(for: .normal) != title {
                    button.setTitle(title, for: .normal)
                }
            }
        }
        if symbols {
            if shiftButton?.image(for: .normal) != nil { shiftButton?.setImage(nil, for: .normal) }
            let title = japaneseMode ? "￥" : "¥"
            if shiftButton?.title(for: .normal) != title { shiftButton?.setTitle(title, for: .normal) }
        } else {
            if shiftButton?.title(for: .normal) != "" { shiftButton?.setTitle("", for: .normal) }
            let image = caps ? capsImage : shifted ? shiftFillImage : shiftImage
            if shiftButton?.image(for: .normal) != image { shiftButton?.setImage(image, for: .normal) }
        }
    }
    func setJapaneseMode(_ japanese: Bool) {
        spaceButton?.setTitle(japanese ? "日本語" : "space", for: .normal)
        spaceButton?.accessibilityLabel = japanese ? "日本語入力" : "スペース"
    }
    private var lastComposing: Bool?
    func setComposing(_ composing: Bool) {
        guard composing != lastComposing else { return }
        lastComposing = composing
        bottom.last?.setTitle(composing ? "確定" : "return", for: .normal)
        bottom.last?.accessibilityLabel = composing ? "確定" : "改行"
    }
    private func showPopup(_ key: UIButton) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        hidePopup()
        let label = UILabel()
        label.text = key.title(for: .normal)
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 32)
        label.textColor = palette.keyText.uiColor
        label.backgroundColor = keyColor
        label.layer.cornerRadius = 8
        label.layer.masksToBounds = true
        label.frame = CGRect(x: key.frame.midX - (key.bounds.width + 18) / 2,
                             y: max(0, key.frame.minY - 43), width: key.bounds.width + 18, height: 48)
        label.isUserInteractionEnabled = false
        label.accessibilityElementsHidden = true
        addSubview(label); popup = label
    }
    private func hidePopup() { popup?.removeFromSuperview(); popup = nil }
    @objc private func doubleShift(_ g: UITapGestureRecognizer) { onCaps?() }
    @objc private func returnHold(_ g: UILongPressGestureRecognizer) {
        if g.state == .began { onAction?(.paste) }
    }
}
