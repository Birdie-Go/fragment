import PhotosUI
import SwiftUI
import UIKit

struct PromptManagerScreen: View {
    @Environment(JournalStore.self) private var store
    @State private var category = PromptCategory.text
    @State private var adding = false

    var body: some View {
        let features = store.library.promptFeatures.filter { $0.kind.category == category }
        List {
            Picker("功能类型", selection: $category) {
                ForEach(PromptCategory.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            Section("内置功能") { rows(features.filter(\.builtin)) }
            Section("我的功能") {
                rows(features.filter { !$0.builtin })
                Button("新增功能", systemImage: "plus") { adding = true }
            }
        }
        .navigationTitle("提示词管理")
        .sheet(isPresented: $adding) { AddPromptFeatureScreen(category: category) }
    }

    private func rows(_ features: [PromptFeature]) -> some View {
        ForEach(features) { feature in
            NavigationLink {
                PromptActionScreen(featureID: feature.id)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(feature.title)
                    Text(feature.kind.title + (feature.isEnabled ? "" : " · 已停用"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct AddPromptFeatureScreen: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let category: PromptCategory
    @State private var kind: PromptKind
    @State private var title = ""
    @State private var prompt = ""
    @State private var failure: String?

    init(category: PromptCategory) {
        self.category = category
        _kind = State(initialValue: category == .text ? .textRewrite : .imageEdit)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("功能名称", text: $title)
                Picker("输入与结果", selection: $kind) {
                    ForEach(PromptKind.allCases.filter { $0.category == category }) { Text($0.title).tag($0) }
                }
                Section("初始提示词") {
                    TextEditor(text: $prompt).frame(minHeight: 150).accessibilityLabel("初始提示词")
                }
            }
            .navigationTitle("新增\(category.title)功能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        do {
                            try store.saveFeature(PromptFeature(id: UUID().uuidString, title: title, kind: kind,
                                                               defaultPrompt: prompt.trimmed))
                            dismiss()
                        } catch { failure = error.localizedDescription }
                    }.disabled(title.trimmed.isEmpty || prompt.trimmed.isEmpty)
                }
            }
            .errorNotice($failure)
        }
    }
}

private struct PromptActionScreen: View {
    @Environment(JournalStore.self) private var store
    let featureID: String
    @State private var creating = false
    @State private var renaming = false
    @State private var trial = false
    @State private var name = ""
    @State private var newTitle = ""
    @State private var failure: String?

    var body: some View {
        if let feature = store.library.promptFeatures.first(where: { $0.id == featureID }) {
            let collection = store.library.promptCollection(for: feature)
            let active = store.library.promptSelection(for: feature)
            List {
                Section("功能") {
                    LabeledContent("输入与结果", value: feature.kind.title)
                    Toggle("启用功能入口", isOn: Binding(get: { feature.isEnabled }, set: { enabled in
                        var next = feature
                        next.isEnabled = enabled
                        save(next)
                    }))
                    if !feature.builtin {
                        Button("重命名功能") { newTitle = feature.title; renaming = true }
                    }
                    Button("试运行", systemImage: "play") { trial = true }
                }
                Section("正在使用") {
                    LabeledContent("模板", value: active.templateName)
                    LabeledContent("版本", value: active.revisionName)
                    DisclosureGroup("示例完整请求") {
                        if let preview = try? examplePreview(feature, active: active) {
                            Text(preview).font(.caption.monospaced()).textSelection(.enabled)
                        } else { Text("请检查对应的 AI 配置。") }
                    }
                }
                Section("默认模板") {
                    DisclosureGroup("查看默认提示词") { Text(feature.defaultPrompt).textSelection(.enabled) }
                    if collection.selectedTemplateID != nil {
                        Button("恢复默认模板") { update(feature) { $0.useFactory() } }
                    }
                    Button("复制为自定义模板", systemImage: "plus") { name = ""; creating = true }
                }
                if !collection.templates.isEmpty {
                    Section("自定义模板") {
                        ForEach(collection.templates) { template in
                            NavigationLink {
                                PromptTemplateScreen(feature: feature, templateID: template.id)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(template.name)
                                    if template.draft != nil { Text("有草稿").font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(feature.title)
            .alert("新建自定义模板", isPresented: $creating) {
                TextField("模板名称", text: $name)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    update(feature) { _ = try $0.createTemplate(name: name, copying: feature.defaultPrompt) }
                }
            }
            .alert("重命名功能", isPresented: $renaming) {
                TextField("功能名称", text: $newTitle)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    var next = feature
                    next.title = newTitle
                    save(next)
                }
            }
            .sheet(isPresented: $trial) { PromptTrialScreen(feature: feature) }
            .errorNotice($failure)
        }
    }

    private func update(_ feature: PromptFeature, _ editing: (inout PromptCollection) throws -> Void) {
        do { try store.updatePrompts(feature, editing: editing) }
        catch { failure = error.localizedDescription }
    }

    private func save(_ feature: PromptFeature) {
        do { try store.saveFeature(feature) }
        catch { failure = error.localizedDescription }
    }

    private func examplePreview(_ feature: PromptFeature, active: PromptSelection) throws -> String {
        let action = feature.kind.action
        let profile = store.library.profiles[action.channel] ?? AIProfile()
        if feature.kind.category == .text {
            return try trialTextRequest(feature, profile: profile, active: active, text: "晚饭后沿河走了一段。")
                .preview(includeImageEncoding: false)
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
            .jpegData(withCompressionQuality: 0.75) { context in
                UIColor.systemMint.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            }
        if feature.kind == .imageEdit {
            let edit = store.library.profiles[.imageEdit] ?? AIProfile.defaults(for: .imageEdit)
            return try ImageEditRequest(profile: edit, instruction: active.text, image: image).preview
        }
        if feature.kind == .localRefinement {
            return try AIRequest.refinement(profile: profile, prompt: active, style: feature.style ?? .adaptive,
                                            image: image, feature: feature).preview(includeImageEncoding: false)
        }
        return try AIRequest(action: action, profile: profile, prompt: active.text,
                             input: [:], image: image, feature: feature).preview(includeImageEncoding: false)
    }
}

private func trialTextRequest(_ feature: PromptFeature, profile: AIProfile, active: PromptSelection,
                              text: String) throws -> AIRequest {
    let input: [String: Any]
    if feature.kind == .diary {
        input = ["日期": Occurrence().day, "材料": [["发生时间": "18:42", "正文": text]]]
    } else {
        let field = feature.kind == .transcriptRepair ? "语音转写" : "原文"
        input = [field: text]
    }
    return try AIRequest(action: feature.kind.action, profile: profile, prompt: active.text,
                         input: input, feature: feature)
}

struct PromptTrialScreen: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let feature: PromptFeature
    @State private var sample = "晚饭后沿河走了一段，大概又等了三分钟。"
    @State private var picked: PhotosPickerItem?
    @State private var photo: JournalPhoto?
    @State private var request: AIRequest?
    @State private var loading = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                if feature.kind.category == .text {
                    Section("示例文字") {
                        TextEditor(text: $sample).frame(minHeight: 120).accessibilityLabel("示例文字")
                    }
                    Button("预览试运行请求", action: prepare).disabled(sample.trimmed.isEmpty)
                } else {
                    PhotosPicker(selection: $picked, matching: .images) {
                        Label("选择试运行照片", systemImage: "photo")
                    }
                    if loading { ProgressView("正在准备照片") }
                    if let binding = Binding($photo) {
                        PhotoTile(media: store.media, photo: binding.wrappedValue)
                        switch feature.kind {
                        case .localRefinement:
                            NavigationLink("试运行精修") {
                                PhotoRefinementScreen(photo: binding, onSave: {}, feature: feature, allowsSaving: false)
                            }
                        case .imageEdit:
                            NavigationLink("试运行图片编辑") {
                                PhotoEditScreen(photo: binding, feature: feature, allowsSaving: false)
                            }
                        default:
                            Button("预览试运行请求", action: prepare)
                        }
                    }
                }
            }
            .navigationTitle("试运行 · " + feature.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task(id: picked) {
                guard let picked else { return }
                loading = true
                defer { if !Task.isCancelled { loading = false } }
                do {
                    guard let bytes = try await picked.loadTransferable(type: Data.self) else { throw JournalError.invalidPhoto }
                    try Task.checkCancellation()
                    removeSamplePhoto()
                    photo = try store.media.importPhoto(bytes)
                } catch {
                    if !Task.isCancelled { failure = error.localizedDescription }
                }
            }
            .sheet(item: $request) { AIReviewSheet(request: $0) }
            .errorNotice($failure)
        }
        .onDisappear { removeSamplePhoto() }
    }

    private func prepare() {
        let active = store.library.promptSelection(for: feature)
        let profile = store.library.profiles[feature.kind.action.channel] ?? AIProfile()
        do {
            if let photo {
                request = try AIRequest(action: .composition, profile: profile, prompt: active.text, input: [:],
                                        image: store.media.sanitizedJPEG(photo.id), feature: feature)
            } else {
                request = try trialTextRequest(feature, profile: profile, active: active, text: sample)
            }
        } catch { failure = error.localizedDescription }
    }

    private func removeSamplePhoto() {
        if let photo { try? FileManager.default.removeItem(at: store.media.photoURL(photo.id)) }
        photo = nil
    }
}

private struct PromptTemplateScreen: View {
    @Environment(JournalStore.self) private var store
    let feature: PromptFeature
    let templateID: UUID
    @State private var failure: String?
    @State private var name = ""
    @State private var renaming = false
    @State private var editingDraft = false
    @State private var choosing = false
    @State private var chosen = Set<UUID>()
    @State private var confirmingTrash = false

    private var collection: PromptCollection { store.library.promptCollection(for: feature) }
    private var template: PromptTemplate? { collection.templates.first { $0.id == templateID } }

    var body: some View {
        List {
            if let template {
                Section("草稿") {
                    if template.draft != nil {
                        Button("继续编辑草稿", systemImage: "pencil") { editingDraft = true }
                    } else if let base = template.active ?? template.available.last {
                        Button("从 \(base.title) 编辑", systemImage: "pencil") { startDraft(base.id) }
                    } else {
                        Text("从回收站恢复一个版本后即可继续编辑。").foregroundStyle(.secondary)
                    }
                }
                Section("版本") {
                    ForEach(template.available.reversed()) { revision in
                        if choosing {
                            Button {
                                if !chosen.insert(revision.id).inserted { chosen.remove(revision.id) }
                            } label: {
                                Label(revision.title, systemImage: chosen.contains(revision.id) ? "checkmark.circle.fill" : "circle")
                            }
                        } else {
                            NavigationLink {
                                PromptVersionScreen(feature: feature, templateID: templateID, revisionID: revision.id)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(revision.title)
                                    if collection.selectedTemplateID == templateID, template.activeID == revision.id {
                                        Text("正在使用").font(.caption).foregroundStyle(Color.fragmentAccent)
                                    } else if let note = revision.note, !note.isEmpty {
                                        Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                    if choosing {
                        Button("移入回收站（\(chosen.count)）", role: .destructive) { confirmingTrash = true }.disabled(chosen.isEmpty)
                    }
                }
                Section {
                    NavigationLink("版本回收站（\(template.trash().count)）") {
                        PromptTrashScreen(feature: feature, templateID: templateID)
                    }
                    Button("重命名模板") { name = template.name; renaming = true }
                }
            }
        }
        .navigationTitle(template?.name ?? feature.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(choosing ? "完成" : "批量选择") { choosing.toggle(); chosen = [] }
                    .disabled(template?.available.isEmpty ?? true)
            }
        }
        .navigationDestination(isPresented: $editingDraft) { PromptDraftScreen(feature: feature, templateID: templateID) }
        .alert("重命名模板", isPresented: $renaming) {
            TextField("模板名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { update { try $0.renameTemplate(templateID, name: name) } }
        }
        .confirmationDialog("移入提示词回收站？", isPresented: $confirmingTrash, titleVisibility: .visible) {
            Button("移入回收站", role: .destructive) {
                if update({ try $0.moveToTrash(in: templateID, revisions: chosen) }) { chosen = []; choosing = false }
            }
        } message: { Text("删除后可在 30 天内恢复。") }
        .errorNotice($failure)
    }

    private func startDraft(_ id: UUID) {
        if update({ try $0.startDraft(in: templateID, from: id) }) { editingDraft = true }
    }

    @discardableResult private func update(_ editing: (inout PromptCollection) throws -> Void) -> Bool {
        do { try store.updatePrompts(feature, editing: editing); return true }
        catch { failure = error.localizedDescription; return false }
    }
}

private struct PromptVersionScreen: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let feature: PromptFeature
    let templateID: UUID
    let revisionID: UUID
    @State private var failure: String?
    @State private var changingMetadata = false
    @State private var confirmingTrash = false
    @State private var editingDraft = false
    @State private var name = ""
    @State private var note = ""

    private var collection: PromptCollection { store.library.promptCollection(for: feature) }
    private var template: PromptTemplate? { collection.templates.first { $0.id == templateID } }
    private var revision: PromptRevision? { template?.available.first { $0.id == revisionID } }

    var body: some View {
        List {
            if let revision {
                Section {
                    Text(revision.text).textSelection(.enabled)
                    if let note = revision.note, !note.isEmpty { LabeledContent("备注", value: note) }
                } header: { Text(revision.date.formatted(date: .abbreviated, time: .shortened)) }
                Section {
                    if collection.selection(defaultPrompt: feature.defaultPrompt).revisionID != revisionID {
                        Button("启用此版本") { update { try $0.use(template: templateID, revision: revisionID) } }
                    }
                    Button("重命名或修改备注") {
                        name = revision.title
                        note = revision.note ?? ""
                        changingMetadata = true
                    }
                    Button(template?.draft == nil ? "从此版本创建草稿" : "继续现有草稿") {
                        if template?.draft != nil || update({ try $0.startDraft(in: templateID, from: revisionID) }) {
                            editingDraft = true
                        }
                    }
                    if let active = template?.active, active.id != revisionID {
                        DisclosureGroup("对比 · \(active.title)") { Text(active.text).textSelection(.enabled) }
                    }
                    Button("移入回收站", role: .destructive) { confirmingTrash = true }
                }
            }
        }
        .navigationTitle(revision?.title ?? "提示词版本")
        .navigationDestination(isPresented: $editingDraft) { PromptDraftScreen(feature: feature, templateID: templateID) }
        .alert("版本名称和备注", isPresented: $changingMetadata) {
            TextField("版本名称", text: $name)
            TextField("备注（可选）", text: $note)
            Button("取消", role: .cancel) {}
            Button("保存") { update { try $0.editVersion(in: templateID, revision: revisionID, name: name, note: note) } }
        }
        .confirmationDialog("移入提示词回收站？", isPresented: $confirmingTrash, titleVisibility: .visible) {
            Button("移入回收站", role: .destructive) {
                if update({ try $0.moveToTrash(in: templateID, revisions: [revisionID]) }) { dismiss() }
            }
        } message: { Text("删除后可在 30 天内恢复。") }
        .errorNotice($failure)
    }

    @discardableResult private func update(_ editing: (inout PromptCollection) throws -> Void) -> Bool {
        do { try store.updatePrompts(feature, editing: editing); return true }
        catch { failure = error.localizedDescription; return false }
    }
}

private struct PromptDraftScreen: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let feature: PromptFeature
    let templateID: UUID
    @State private var text = ""
    @State private var name = ""
    @State private var note = ""
    @State private var activate = true
    @State private var closed = false
    @State private var failure: String?
    @State private var confirmingDiscard = false
    @State private var autosave: Task<Void, Never>?
    @State private var loaded = false

    private var draft: PromptDraft? {
        store.library.promptCollection(for: feature).templates.first { $0.id == templateID }?.draft
    }

    var body: some View {
        Form {
            Section("自动保存草稿") {
                TextEditor(text: $text).frame(minHeight: 250).accessibilityLabel("提示词草稿")
            }
            Section("新版本") {
                TextField("版本名称", text: $name)
                TextField("版本备注（可选）", text: $note)
                Toggle("保存后启用", isOn: $activate)
                Button("保存为新版本") { publish() }
                    .disabled(name.trimmed.isEmpty || text.trimmed.isEmpty || text.trimmed == draft?.baseText.trimmed)
            }
            Button("放弃草稿", role: .destructive) { confirmingDiscard = true }
        }
        .navigationTitle("提示词草稿")
        .onAppear {
            guard !loaded else { return }
            text = draft?.text ?? ""
            loaded = true
        }
        .onChange(of: text) {
            autosave?.cancel()
            autosave = Task {
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled { saveText() }
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase != .active { saveText() }
        }
        .onDisappear { autosave?.cancel(); saveText() }
        .confirmationDialog("放弃这份草稿？", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("放弃草稿", role: .destructive) {
                do {
                    try store.updatePrompts(feature) { try $0.discardDraft(in: templateID) }
                    closed = true
                    dismiss()
                } catch { failure = error.localizedDescription }
            }
        }
        .errorNotice($failure)
    }

    private func saveText() {
        guard loaded, !closed, let draft, draft.text != text else { return }
        do { try store.updatePrompts(feature) { try $0.updateDraft(in: templateID, text: text) } }
        catch { failure = error.localizedDescription }
    }

    private func publish() {
        do {
            try store.updatePrompts(feature) {
                try $0.updateDraft(in: templateID, text: text)
                try $0.publishDraft(in: templateID, name: name, note: note, activate: activate)
            }
            closed = true
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

private struct PromptTrashScreen: View {
    @Environment(JournalStore.self) private var store
    let feature: PromptFeature
    let templateID: UUID
    @State private var failure: String?

    private var revisions: [PromptRevision] {
        store.library.promptCollection(for: feature).templates.first { $0.id == templateID }?.trash() ?? []
    }

    var body: some View {
        List {
            if revisions.isEmpty {
                ContentUnavailableView("回收站为空", systemImage: "trash")
            }
            ForEach(revisions) { revision in
                HStack {
                    VStack(alignment: .leading) {
                        Text(revision.title)
                        if let date = revision.trashedAt {
                            Text("可恢复至 \(date.addingTimeInterval(PromptCollection.trashLifetime).formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("恢复") {
                        do { try store.updatePrompts(feature) { try $0.restore(in: templateID, revision: revision.id) } }
                        catch { failure = error.localizedDescription }
                    }.buttonStyle(.borderless)
                }
            }
        }
        .navigationTitle("版本回收站")
        .errorNotice($failure)
    }
}
