import SwiftUI
import UIKit

struct PromptActionScreen: View {
    @Environment(JournalStore.self) private var store
    let action: AIAction
    @State private var creating = false
    @State private var name = ""
    @State private var failure: String?

    private var collection: PromptCollection { store.library.promptCollection(for: action) }
    private var active: PromptSelection { collection.selection(for: action) }

    var body: some View {
        List {
            Section("正在使用") {
                LabeledContent("模板", value: active.templateName)
                LabeledContent("版本", value: active.revisionName)
                DisclosureGroup("示例完整请求") {
                    if let request = try? makeExample() {
                        Text(request.preview(includeImageEncoding: false))
                            .font(.caption.monospaced()).textSelection(.enabled)
                    } else { Text("请检查对应的 AI 配置。") }
                }
            }
            Section("出厂模板") {
                DisclosureGroup("查看默认提示词") { Text(action.defaultPrompt).textSelection(.enabled) }
                if collection.selectedTemplateID != nil {
                    Button("恢复出厂模板") { update { $0.useFactory() } }
                }
                Button("复制为自定义模板", systemImage: "plus") { name = ""; creating = true }
            }
            if !collection.templates.isEmpty {
                Section("自定义模板") {
                    ForEach(collection.templates) { template in
                        NavigationLink {
                            PromptTemplateScreen(action: action, templateID: template.id)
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
        .navigationTitle(action.title)
        .alert("新建自定义模板", isPresented: $creating) {
            TextField("模板名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("创建") { update { _ = try $0.createTemplate(name: name, copying: action.defaultPrompt) } }
        }
        .errorNotice($failure)
    }

    private func update(_ editing: (inout PromptCollection) throws -> Void) {
        do { try store.updatePrompts(action, editing: editing) }
        catch { failure = error.localizedDescription }
    }

    private func makeExample() throws -> AIRequest {
        let profile = store.library.profiles[action.channel] ?? AIProfile()
        switch action {
        case .composition, .refinement:
            let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).jpegData(withCompressionQuality: 0.7) { context in
                UIColor.systemMint.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
            }
            if action == .refinement {
                return try .refinement(profile: profile, prompt: active, style: .adaptive, image: image)
            }
            return try AIRequest(action: action, profile: profile, prompt: active.text, input: ["照片说明": "水面还留着一点亮光。"], image: image)
        case .diary:
            return try AIRequest(action: action, profile: profile, prompt: active.text,
                                 input: ["日期": "2026-11-22", "材料": [["发生时间": "18:42", "正文": "晚饭后沿河走了一段。"]]])
        case .polish, .shorten:
            return try AIRequest(action: action, profile: profile, prompt: active.text,
                                 input: ["原文": "晚饭后沿河走了一段，大概又等了三分钟。"])
        }
    }
}

private struct PromptTemplateScreen: View {
    @Environment(JournalStore.self) private var store
    let action: AIAction
    let templateID: UUID
    @State private var failure: String?
    @State private var name = ""
    @State private var renaming = false
    @State private var editingDraft = false
    @State private var choosing = false
    @State private var chosen = Set<UUID>()
    @State private var confirmingTrash = false

    private var collection: PromptCollection { store.library.promptCollection(for: action) }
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
                                PromptVersionScreen(action: action, templateID: templateID, revisionID: revision.id)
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
                        PromptTrashScreen(action: action, templateID: templateID)
                    }
                    Button("重命名模板") { name = template.name; renaming = true }
                }
            }
        }
        .navigationTitle(template?.name ?? action.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(choosing ? "完成" : "批量选择") { choosing.toggle(); chosen = [] }
                    .disabled(template?.available.isEmpty ?? true)
            }
        }
        .navigationDestination(isPresented: $editingDraft) { PromptDraftScreen(action: action, templateID: templateID) }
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
        do { try store.updatePrompts(action, editing: editing); return true }
        catch { failure = error.localizedDescription; return false }
    }
}

private struct PromptVersionScreen: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let action: AIAction
    let templateID: UUID
    let revisionID: UUID
    @State private var failure: String?
    @State private var changingMetadata = false
    @State private var confirmingTrash = false
    @State private var editingDraft = false
    @State private var name = ""
    @State private var note = ""

    private var collection: PromptCollection { store.library.promptCollection(for: action) }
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
                    if collection.selection(for: action).revisionID != revisionID {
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
        .navigationDestination(isPresented: $editingDraft) { PromptDraftScreen(action: action, templateID: templateID) }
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
        do { try store.updatePrompts(action, editing: editing); return true }
        catch { failure = error.localizedDescription; return false }
    }
}

private struct PromptDraftScreen: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let action: AIAction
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
        store.library.promptCollection(for: action).templates.first { $0.id == templateID }?.draft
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
                    try store.updatePrompts(action) { try $0.discardDraft(in: templateID) }
                    closed = true
                    dismiss()
                } catch { failure = error.localizedDescription }
            }
        }
        .errorNotice($failure)
    }

    private func saveText() {
        guard loaded, !closed, let draft, draft.text != text else { return }
        do { try store.updatePrompts(action) { try $0.updateDraft(in: templateID, text: text) } }
        catch { failure = error.localizedDescription }
    }

    private func publish() {
        do {
            try store.updatePrompts(action) {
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
    let action: AIAction
    let templateID: UUID
    @State private var failure: String?

    private var revisions: [PromptRevision] {
        store.library.promptCollection(for: action).templates.first { $0.id == templateID }?.trash() ?? []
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
                        do { try store.updatePrompts(action) { try $0.restore(in: templateID, revision: revision.id) } }
                        catch { failure = error.localizedDescription }
                    }.buttonStyle(.borderless)
                }
            }
        }
        .navigationTitle("版本回收站")
        .errorNotice($failure)
    }
}
