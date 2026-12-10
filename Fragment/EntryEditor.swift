import PhotosUI
import SwiftUI

enum EditorPurpose: Equatable {
    case capture, history, diary
    var title: String {
        switch self {
        case .capture: "记一条"
        case .history: "编辑碎片"
        case .diary: "日记草稿"
        }
    }
}

struct EntryEditor<Header: View>: View {
    @Binding var entry: JournalEntry
    var purpose: EditorPurpose
    var onSave: (UUID) -> Void
    var onDiscard: () -> Void
    @ViewBuilder var header: () -> Header

    @Environment(JournalStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @State private var pending: Task<Void, Never>?
    @State private var dirty = false
    @State private var failure: String?
    @State private var draftFailure = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var failedImports: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var voiceTarget: VoiceTarget?
    @State private var request: AIRequest?
    @State private var selection: TextSelection?
    @State private var replacementRange: Range<String.Index>?
    @State private var originalBody = ""
    @State private var undoBody: (old: String, changed: String)?
    @State private var discardConfirmation = false
    @State private var removedPhoto: (photo: JournalPhoto, index: Int)?
    @State private var tagField = ""
    @State private var categoryName = ""
    @State private var addingCategory = false

    var body: some View {
        Form {
            header()
            Section("发生时间") {
                DatePicker("日期与时间", selection: $entry.occurrence.instant)
                    .environment(\.timeZone, entry.occurrence.zone)
                NavigationLink {
                    List([entry.occurrence.zoneID] + TimeZone.knownTimeZoneIdentifiers.filter { $0 != entry.occurrence.zoneID }, id: \.self) { zone in
                        Button { entry.occurrence.zoneID = zone } label: {
                            HStack {
                                Text(zone)
                                Spacer()
                                if zone == entry.occurrence.zoneID { Image(systemName: "checkmark") }
                            }
                        }
                    }.navigationTitle("发生时区")
                } label: {
                    LabeledContent("时区", value: entry.occurrence.zoneID)
                }
            }
            Section("正文") {
                TextEditor(text: $entry.body, selection: $selection)
                    .frame(minHeight: 128)
                    .accessibilityLabel("正文")
                    .overlay(alignment: .topLeading) {
                        if entry.body.isEmpty {
                            Text("写下这一刻……").foregroundStyle(.tertiary)
                                .padding(.top, 8).padding(.leading, 5).allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                Button("口述", systemImage: "mic") { voiceTarget = .body }
                let writing = store.library.enabledFeatures(.textRewrite)
                if !writing.isEmpty {
                    Menu("文字 AI", systemImage: "sparkles") {
                        ForEach(writing) { feature in Button(feature.title) { prepareText(feature) } }
                    }.disabled(entry.body.trimmed.isEmpty)
                }
                if let undoBody, undoBody.changed == entry.body {
                    Button("撤销 AI 替换") { entry.body = undoBody.old; self.undoBody = nil; selection = nil }
                }
            }
            Section("语音") {
                Button("录一段", systemImage: "waveform") { voiceTarget = .attachment }
                ForEach(entry.audio) { audio in
                    AudioRow(audio: audio, media: store.media)
                }.onDelete { entry.audio.remove(atOffsets: $0) }
            }
            Section("照片") {
                PhotosPicker(selection: $picked, selectionBehavior: .ordered, matching: .images) {
                    Label("添加照片", systemImage: "photo.badge.plus")
                }.disabled(importing)
                if importing { ProgressView("正在导入照片") }
                if !failedImports.isEmpty {
                    Button("重试 \(failedImports.count) 张照片") { beginImport(failedImports) }
                }
                ForEach($entry.photos) { $photo in
                    NavigationLink {
                        PhotoEditor(photo: $photo) { dirty = true; flush() }
                    } label: {
                        HStack {
                            PhotoTile(media: store.media, photo: photo).frame(width: 62, height: 50)
                            Text(photo.caption.trimmed.isEmpty ? "添加说明" : photo.caption).lineLimit(2)
                        }
                    }
                }
                .onDelete { indexes in
                    if let index = indexes.first { removedPhoto = (entry.photos[index], index) }
                    entry.photos.remove(atOffsets: indexes)
                }
                .onMove { entry.photos.move(fromOffsets: $0, toOffset: $1) }
                if let removedPhoto {
                    Button("撤销移除照片") {
                        entry.photos.insert(removedPhoto.photo, at: min(removedPhoto.index, entry.photos.count))
                        self.removedPhoto = nil
                    }
                }
            }
            Section("私人备注") {
                TextEditor(text: $entry.privateNote).frame(minHeight: 82).accessibilityLabel("私人备注")
                Button("口述私人备注", systemImage: "mic") { voiceTarget = .privateNote }
            }
            Section("分类和标签") {
                ForEach(store.library.categories) { category in
                    Toggle(category.name, isOn: Binding(get: { entry.categoryIDs.contains(category.id) }, set: {
                        if $0 { entry.categoryIDs.insert(category.id) } else { entry.categoryIDs.remove(category.id) }
                    }))
                }
                Button("新建分类", systemImage: "plus") { addingCategory = true }
                TextField("标签（用空格或逗号分隔）", text: $tagField)
                    .onChange(of: tagField) { _, value in entry.tags = value.journalTags }
            }
            if draftFailure {
                Section { Button("重试保存草稿") { flush() }.foregroundStyle(.red) }
            }
            if entry.hasContent || dirty || store.draft(id: entry.id) != nil {
                Section { Button("丢弃草稿", role: .destructive) { discardConfirmation = true } }
            }
        }
        .fragmentBackground()
        .navigationTitle(purpose.title)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save).disabled(!entry.hasContent || importing)
            }
            if entry.photos.count > 1 {
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
        }
        .onAppear { tagField = entry.tags.joined(separator: " ") }
        .onChange(of: entry.id) {
            pending?.cancel()
            dirty = false
            draftFailure = false
            tagField = entry.tags.joined(separator: " ")
            undoBody = nil
            removedPhoto = nil
            selection = nil
        }
        .onChange(of: entry) { old, next in
            guard old.id == next.id else { return }
            dirty = true
            pending?.cancel()
            pending = Task {
                do { try await Task.sleep(for: .milliseconds(400)); flush() }
                catch { }
            }
        }
        .onChange(of: phase) { _, value in if value != .active { flush() } }
        .onDisappear { flush() }
        .onChange(of: picked) { _, items in
            if !items.isEmpty { beginImport(items); picked = [] }
        }
        .sheet(item: $voiceTarget) { target in
            VoiceCaptureSheet(target: target, media: store.media) { audio in
                entry.audio.append(audio)
            } onText: { text in
                if target == .privateNote { append(text, to: &entry.privateNote) }
                else if let range = selectedRange(in: entry.body, allowCaret: true) {
                    entry.body.replaceSubrange(range, with: text)
                    selection = nil
                } else { append(text, to: &entry.body) }
            }
        }
        .sheet(item: $request) { snapshot in
            AIReviewSheet(request: snapshot, applyTitle: "应用到正文") { suggestion in
                guard entry.body == originalBody, let replacementRange else { return }
                let before = entry.body
                entry.body.replaceSubrange(replacementRange, with: suggestion)
                undoBody = (before, entry.body)
                selection = nil
            }
        }
        .alert("新建分类", isPresented: $addingCategory) {
            TextField("名称", text: $categoryName)
            Button("取消", role: .cancel) { categoryName = "" }
            Button("添加") {
                do { try store.saveCategory(name: categoryName); categoryName = "" }
                catch { failure = error.localizedDescription }
            }
        }
        .confirmationDialog("丢弃这份草稿？", isPresented: $discardConfirmation, titleVisibility: .visible) {
            Button("丢弃", role: .destructive) { discard() }
        }
        .errorNotice($failure)
    }

    private func selectedRange(in body: String, allowCaret: Bool = false) -> Range<String.Index>? {
        guard let selection, case let .selection(range) = selection.indices,
              range.lowerBound >= body.startIndex, range.upperBound <= body.endIndex,
              allowCaret || !range.isEmpty else { return nil }
        return range
    }

    private func prepareText(_ feature: PromptFeature) {
        let text = entry.body
        let range = selectedRange(in: text) ?? text.startIndex..<text.endIndex
        let selectedText = String(text[range])
        guard !selectedText.trimmed.isEmpty else { return }
        do {
            let profile = store.library.profiles[.text] ?? AIProfile()
            let snapshot = try AIRequest(action: feature.legacyAction ?? feature.kind.action, profile: profile,
                                         prompt: store.library.promptSelection(for: feature).text,
                                         input: ["原文": selectedText], feature: feature)
            originalBody = text
            replacementRange = range
            request = snapshot
        } catch { failure = error.localizedDescription }
    }

    private func beginImport(_ items: [PhotosPickerItem]) {
        guard !importing else { return }
        let id = entry.id
        importing = true
        failedImports = []
        Task {
            defer { importing = false }
            for item in items {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw JournalError.invalidPhoto }
                    guard entry.id == id else { return }
                    let media = store.media
                    let photo = try await Task.detached { try media.importPhoto(data) }.value
                    guard entry.id == id else { return }
                    entry.photos.append(photo)
                    dirty = true
                    flush()
                } catch { failedImports.append(item) }
            }
        }
    }

    private func flush() {
        pending?.cancel()
        pending = nil
        guard dirty else { return }
        do {
            try store.saveDraft(entry, isCapture: purpose == .capture)
            draftFailure = false
            dirty = false
        } catch { draftFailure = true }
    }

    private func save() {
        do {
            let id = try store.saveEntry(entry)
            pending?.cancel()
            dirty = false
            onSave(id)
        } catch { failure = error.localizedDescription }
    }

    private func discard() {
        do {
            try store.discardDraft(id: entry.id)
            pending?.cancel()
            dirty = false
            onDiscard()
        } catch { failure = error.localizedDescription }
    }
}

struct PhotoEditor: View {
    @Environment(JournalStore.self) private var store
    @Binding var photo: JournalPhoto
    var onChange: () -> Void
    @State private var voice: VoiceTarget?
    @State private var request: AIRequest?
    @State private var includeCaption = false
    @State private var failure: String?
    @State private var preparing = false

    var body: some View {
        Form {
            PhotoTile(media: store.media, photo: photo, maxSize: 1600)
            processingSection
            if !photo.variantIDs.isEmpty {
                Section("成片版本") {
                    Picker("展示图", selection: $photo.displayedRefinementID) {
                        Text("原图").tag(nil as UUID?)
                        ForEach(photo.refinements ?? []) { version in
                            Text(version.title).tag(Optional(version.id))
                        }
                        ForEach(photo.editedVersions ?? []) { version in
                            Text(version.title).tag(Optional(version.id))
                        }
                    }
                    DisclosureGroup("处理历史（\(photo.variantIDs.count)）") {
                        ForEach((photo.refinements ?? []).reversed()) { version in
                            DisclosureGroup(version.title) {
                                Text("\(version.prompt.templateName) · \(version.prompt.revisionName)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(version.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                                ForEach(version.applied) { adjustment in
                                    Text("\(adjustment.operation.title) \(adjustment.amount, specifier: "%.2f")")
                                    Text(adjustment.evidence).font(.caption).foregroundStyle(.secondary)
                                }
                                DisclosureGroup("保存时的提示词") {
                                    Text(version.prompt.text).font(.caption).textSelection(.enabled)
                                }
                            }
                        }
                        ForEach((photo.editedVersions ?? []).reversed()) { version in
                            DisclosureGroup(version.title) {
                                Text(version.createdAt.formatted(date: .abbreviated, time: .shortened))
                                LabeledContent("模型", value: version.model)
                                LabeledContent("版本", value: "\(version.prompt.templateName) · \(version.prompt.revisionName)")
                                DisclosureGroup("实际出图指令") {
                                    Text(version.instruction).font(.caption).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
            Section("照片说明") {
                TextEditor(text: $photo.caption).frame(minHeight: 100).accessibilityLabel("照片说明")
                Button("口述", systemImage: "mic") { voice = .caption }
                let reviews = store.library.enabledFeatures(.imageReview)
                if !reviews.isEmpty {
                    Toggle("发送点评时包含照片说明", isOn: $includeCaption)
                        .disabled(photo.caption.trimmed.isEmpty)
                    ForEach(reviews) { feature in
                        Button(feature.title, systemImage: "sparkles") { prepare(feature) }.disabled(preparing)
                    }
                }
            }
            if !photo.critique.isEmpty {
                Section("照片点评") { Text(photo.critique).textSelection(.enabled) }
            }
        }
        .navigationTitle("照片")
        .fragmentBackground()
        .onChange(of: photo) { onChange() }
        .sheet(item: $voice) { target in
            VoiceCaptureSheet(target: target, media: store.media, onText: { append($0, to: &photo.caption) })
        }
        .sheet(item: $request) { snapshot in
            AIReviewSheet(request: snapshot, applyTitle: "保存点评") { photo.critique = $0 }
        }
        .errorNotice($failure)
    }

    @ViewBuilder private var processingSection: some View {
        let refinements = store.library.enabledFeatures(.localRefinement)
        let edits = store.library.enabledFeatures(.imageEdit)
        if !refinements.isEmpty || !edits.isEmpty {
            Section("照片处理") {
                if let natural = refinements.first(where: { $0.id == AIAction.refinement.rawValue }) {
                    refinementLink(natural)
                }
                let styles = refinements.filter { $0.id != AIAction.refinement.rawValue }
                if !styles.isEmpty {
                    DisclosureGroup("更多精修风格") {
                        ForEach(styles) { refinementLink($0) }
                    }
                }
                if !edits.isEmpty {
                    DisclosureGroup("AI 修改与渲染") {
                        ForEach(edits) { feature in
                            NavigationLink {
                                PhotoEditScreen(photo: $photo, feature: feature, onSave: onChange)
                            } label: { Label(feature.title, systemImage: "photo.artframe") }
                        }
                    }
                }
            }
        }
    }

    private func refinementLink(_ feature: PromptFeature) -> some View {
        NavigationLink {
            PhotoRefinementScreen(photo: $photo, onSave: onChange, feature: feature)
        } label: { Label(feature.title, systemImage: "wand.and.stars") }
    }

    private func prepare(_ feature: PromptFeature) {
        preparing = true
        let caption = includeCaption ? photo.caption.trimmed : ""
        let profile = store.library.profiles[.vision] ?? AIProfile()
        let prompt = store.library.promptSelection(for: feature)
        let media = store.media
        let id = photo.displayID
        Task {
            defer { preparing = false }
            do {
                let jpeg = try await Task.detached { try media.sanitizedJPEG(id) }.value
                request = try AIRequest(action: .composition, profile: profile, prompt: prompt.text,
                                        input: caption.isEmpty ? [:] : ["照片说明": caption], image: jpeg, feature: feature)
            } catch { failure = error.localizedDescription }
        }
    }
}

private func append(_ text: String, to field: inout String) {
    if !field.isEmpty { field += "\n" }
    field += text
}
