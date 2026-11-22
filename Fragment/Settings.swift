import SwiftUI
import UIKit

struct SettingsScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section("资料库") {
                NavigationLink("分类和标签") { CategorySettings() }
                NavigationLink("回收站") { TrashScreen() }
            }
            Section("AI") {
                ForEach(AIChannel.allCases) { channel in
                    NavigationLink(channel.title) { ProfileScreen(channel: channel) }
                }
                NavigationLink("提示词管理") {
                    List(AIAction.allCases) { action in
                        NavigationLink(action.title) { PromptScreen(action: action) }
                    }.navigationTitle("提示词管理")
                }
            }
            Section("关于") {
                LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1")
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
}

private struct CategorySettings: View {
    @Environment(JournalStore.self) private var store
    @State private var editing: JournalCategory?
    @State private var removing: JournalCategory?
    @State private var name = ""
    @State private var editingName = false
    @State private var confirmDelete = false
    @State private var failure: String?

    var body: some View {
        List {
            Section("分类") {
                ForEach(store.library.categories) { category in
                    Button(category.name) { editing = category; name = category.name; editingName = true }
                        .swipeActions {
                            Button("删除", role: .destructive) { removing = category; confirmDelete = true }
                        }
                }
                Button("新建分类", systemImage: "plus") { editing = nil; name = ""; editingName = true }
            }
            Section("标签") {
                ForEach(Array(Set(store.library.active.flatMap(\.tags))).sorted(), id: \.self) { tag in
                    Text("#\(tag)")
                }
            }
        }
        .navigationTitle("分类和标签")
        .alert(editing == nil ? "新建分类" : "重命名分类", isPresented: $editingName) {
            TextField("名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") {
                do { try store.saveCategory(id: editing?.id, name: name) }
                catch { failure = error.localizedDescription }
            }
        }
        .confirmationDialog("删除分类？", isPresented: $confirmDelete, titleVisibility: .visible) {
            if let removing {
                Button("解除分类关联", role: .destructive) {
                    do { try store.deleteCategory(removing.id) }
                    catch { failure = error.localizedDescription }
                }
            }
        } message: {
            if let removing {
                let count = store.library.entries.filter { $0.categoryIDs.contains(removing.id) }.count
                Text("「\(removing.name)」关联了 \(count) 条碎片。删除后仍可查看这些碎片。")
            }
        }
        .errorNotice($failure)
    }
}

private struct TrashScreen: View {
    @Environment(JournalStore.self) private var store
    @State private var chosen: Set<UUID> = []
    @State private var confirmPurge = false
    @State private var failure: String?

    var body: some View {
        List {
            let deleted = store.library.entries.filter { $0.deletedAt != nil }.sorted {
                ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast)
            }
            if deleted.isEmpty { empty("回收站为空") }
            ForEach(deleted) { entry in
                HStack {
                    Toggle(isOn: Binding(get: { chosen.contains(entry.id) }, set: {
                        if $0 { chosen.insert(entry.id) } else { chosen.remove(entry.id) }
                    })) {
                        Text(entry.summary).lineLimit(2)
                    }
                    Button("还原") { restore([entry.id]) }.buttonStyle(.borderless)
                }
            }
            if !chosen.isEmpty {
                Button("还原 \(chosen.count) 条") { restore(chosen) }
                Button("永久删除 \(chosen.count) 条", role: .destructive) { confirmPurge = true }
            }
        }
        .navigationTitle("回收站")
        .confirmationDialog("永久删除所选 \(chosen.count) 条碎片？", isPresented: $confirmPurge, titleVisibility: .visible) {
            Button("永久删除", role: .destructive) {
                do { try store.purge(chosen); chosen = [] }
                catch { failure = error.localizedDescription }
            }
        }
        .errorNotice($failure)
    }

    private func restore(_ ids: Set<UUID>) {
        do { try store.moveToTrash(ids, deleted: false); chosen.subtract(ids) }
        catch { failure = error.localizedDescription }
    }
}

private struct ProfileScreen: View {
    @Environment(JournalStore.self) private var store
    let channel: AIChannel
    @State private var profile = AIProfile()
    @State private var key = ""
    @State private var previousEndpoint: URL?
    @State private var loaded = false
    @State private var saved = false
    @State private var failure: String?
    @State private var test: AIRequest?

    var body: some View {
        Form {
            TextField("HTTPS Base URL", text: $profile.endpoint)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            TextField("模型", text: $profile.model).textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("API Key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("保存配置", action: save)
            Button("恢复默认地址和模型") { profile = AIProfile() }
            Button("测试已保存的配置", action: prepareTest)
            if saved { Label("已保存", systemImage: "checkmark") }
        }
        .navigationTitle(channel.title)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            profile = store.library.profiles[channel] ?? AIProfile()
            if let url = try? profile.completionURL() {
                previousEndpoint = url
                key = (try? AIKeychain.read(channel, url)) ?? ""
            }
        }
        .onChange(of: profile.endpoint) {
            if let next = try? profile.completionURL(),
               next.host != previousEndpoint?.host || next.port != previousEndpoint?.port {
                key = ""
                previousEndpoint = next
            }
            saved = false
        }
        .onChange(of: profile.model) { saved = false }
        .onChange(of: key) { saved = false }
        .sheet(item: $test) { AIReviewSheet(request: $0) }
        .errorNotice($failure)
    }

    private func save() {
        do {
            let url = try profile.completionURL()
            try AIKeychain.write(key.trimmed, channel: channel, url: url)
            try store.saveProfile(profile, channel: channel)
            previousEndpoint = url
            saved = true
        } catch { failure = error.localizedDescription }
    }

    private func prepareTest() {
        do {
            let savedProfile = store.library.profiles[channel] ?? AIProfile()
            if channel == .vision {
                let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).jpegData(withCompressionQuality: 0.8) { context in
                    UIColor.systemGreen.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
                }
                test = try AIRequest(action: .composition, profile: savedProfile, prompt: "用一句话描述测试图片的颜色。",
                                     input: [:], image: image)
            } else {
                test = try AIRequest(action: .polish, profile: savedProfile, prompt: "连接测试。请回复：连接成功。",
                                     input: ["原文": "这是《碎片》的连接测试。"])
            }
        } catch { failure = error.localizedDescription }
    }
}

private struct PromptScreen: View {
    @Environment(JournalStore.self) private var store
    let action: AIAction
    @State private var text = ""
    @State private var failure: String?

    var body: some View {
        Form {
            Section("当前提示词 · 版本 \(versions.count)") {
                TextEditor(text: $text).frame(minHeight: 320).accessibilityLabel("当前提示词")
                Button("保存新版本") { save(text) }.disabled(text.trimmed.isEmpty)
                Button("恢复默认") { save(action.defaultPrompt) }
            }
            DisclosureGroup("示例完整请求 · 使用已保存版本") {
                if let example = try? makeExample() {
                    Text(example.preview(includeImageEncoding: false)).font(.caption.monospaced())
                        .textSelection(.enabled)
                } else { Text("请检查对应的 AI 配置。") }
            }
            Section("历史版本") {
                ForEach(Array(versions.enumerated().reversed()), id: \.element.id) { index, revision in
                    DisclosureGroup("版本 \(index + 1)") {
                        if index > 0 { Text(revision.date.formatted()).font(.caption).foregroundStyle(.secondary) }
                        Text(revision.text).textSelection(.enabled)
                        Button("采用此版本") { save(revision.text) }
                    }
                }
            }
        }
        .navigationTitle(action.title)
        .onAppear { text = store.library.prompt(for: action) }
        .errorNotice($failure)
    }

    private var versions: [PromptRevision] {
        store.library.prompts[action] ?? [PromptRevision(id: defaultID, text: action.defaultPrompt)]
    }

    @State private var defaultID = UUID()

    private func save(_ value: String) {
        do { try store.savePrompt(value, action: action); text = store.library.prompt(for: action) }
        catch { failure = error.localizedDescription }
    }

    private func makeExample() throws -> AIRequest {
        let profile = store.library.profiles[action.channel] ?? AIProfile()
        let prompt = store.library.prompt(for: action)
        switch action {
        case .composition:
            let test = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).jpegData(withCompressionQuality: 0.7) { context in
                UIColor.systemMint.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            }
            return try AIRequest(action: action, profile: profile, prompt: prompt, input: ["照片说明": "水面还留着一点亮光。"], image: test)
        case .diary:
            return try AIRequest(action: action, profile: profile, prompt: prompt,
                                 input: ["日期": "2026-11-22", "材料": [["发生时间": "18:42", "正文": "晚饭后沿河走了一段。"]]])
        case .polish, .shorten:
            return try AIRequest(action: action, profile: profile, prompt: prompt,
                                 input: ["原文": "晚饭后沿河走了一段，大概又等了三分钟。"])
        }
    }
}
