import SwiftUI

/// ユーザー辞書の管理画面。自分で登録した単語（表記とよみの対）を
/// 一覧・追加・編集・削除する。保存先はキーボード拡張と共有の
/// UserDictionaryStore（App Group）で、ここでの変更は次にキーボードを
/// 開いたときから変換候補に反映される。無料機能なので購入状態に
/// 関係なく常に使える。
struct UserDictionaryView: View {
    private let store = UserDictionaryStore()
    @State private var entries: [UserDictionaryEntry] = []
    @State private var editing: EditingState?

    struct EditingState: Identifiable {
        /// 編集対象の位置。新規登録なら nil。
        var index: Int?
        var reading: String = ""
        var surface: String = ""
        var id: Int { index ?? -1 }
    }

    var body: some View {
        List {
            if entries.isEmpty {
                Section {
                    Text("まだ単語が登録されていません。「＋」から追加できます。登録した単語は、変換候補のいちばん先頭に出ます。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                    Button {
                        editing = EditingState(index: index, reading: entry.reading, surface: entry.surface)
                    } label: {
                        HStack {
                            Text(entry.surface).foregroundStyle(.primary)
                            Spacer()
                            Text(entry.reading).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    // 後ろから消すと残りの位置がずれない。
                    for index in offsets.sorted(by: >) { store.remove(at: index) }
                    refresh()
                }
                .onMove { source, destination in
                    // List の onMove は「移動先の挿入位置」で来る。ストアの
                    // move は「移動先の要素位置」なので、後方移動は1つ引く。
                    guard let from = source.first else { return }
                    let to = destination > from ? destination - 1 : destination
                    store.move(from: from, to: to)
                    refresh()
                }
            }
            Section {
                Text("よみは「かな」で登録してください。キーボードでテキストを選択しているときは、候補バーの本のアイコンからその場で登録もできます。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("ユーザー辞書")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { EditButton() }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editing = EditingState(index: nil)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("単語を追加")
            }
        }
        .sheet(item: $editing) { state in
            UserDictionaryEditorView(store: store, state: state) { refresh() }
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        store.reload()
        entries = store.entries
    }
}

/// 単語の追加・編集シート。検証は UserDictionaryStore 側の規則を使い、
/// 弾かれた理由をその場で見せる。
private struct UserDictionaryEditorView: View {
    let store: UserDictionaryStore
    let state: UserDictionaryView.EditingState
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reading: String
    @State private var surface: String
    @State private var errorMessage: String?

    init(store: UserDictionaryStore, state: UserDictionaryView.EditingState, onSave: @escaping () -> Void) {
        self.store = store
        self.state = state
        self.onSave = onSave
        _reading = State(initialValue: state.reading)
        _surface = State(initialValue: state.surface)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("表記") {
                    TextField("例：東京タワー", text: $surface)
                        .autocorrectionDisabled()
                }
                Section("よみ") {
                    TextField("例：とうきょうたわー", text: $reading)
                        .autocorrectionDisabled()
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.footnote)
                    }
                }
            }
            .navigationTitle(state.index == nil ? "単語を追加" : "単語を編集")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
        }
    }

    private func save() {
        if let error = UserDictionaryStore.validationError(
            reading: reading, surface: surface,
            entries: store.entries, excludingIndex: state.index) {
            switch error {
            case .invalidReading: errorMessage = "よみは「かな」で入力してください。"
            case .invalidSurface: errorMessage = "表記を入力してください（32文字まで）。"
            case .duplicate: errorMessage = "この単語はすでに登録されています。"
            case .full: errorMessage = "辞書の登録上限（\(UserDictionaryStore.maxEntries)件）に達しています。"
            }
            return
        }
        let saved: Bool
        if let index = state.index {
            saved = store.update(at: index, reading: reading, surface: surface)
        } else {
            saved = store.add(reading: reading, surface: surface)
        }
        if saved {
            onSave()
            dismiss()
        } else {
            errorMessage = "保存できませんでした。入力を確認してください。"
        }
    }
}
