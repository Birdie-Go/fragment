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
                    PromptManagerScreen()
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
    @State private var imageTrial = false

    var body: some View {
        Form {
            TextField("HTTPS Base URL", text: $profile.endpoint)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            TextField("模型", text: $profile.model).textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("API Key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("保存配置", action: save)
            Button("恢复默认地址和模型") { profile = AIProfile.defaults(for: channel) }
            Button("测试已保存的配置", action: prepareTest)
            if channel == .imageEdit {
                Text("使用支持 /images/edits 和 Base64 图片输出的服务。").font(.footnote).foregroundStyle(.secondary)
            }
            if saved { Label("已保存", systemImage: "checkmark") }
        }
        .navigationTitle(channel.title)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            profile = store.library.profiles[channel] ?? AIProfile.defaults(for: channel)
            if let url = try? profile.requestURL(for: channel) {
                previousEndpoint = url
                key = (try? AIKeychain.read(channel, url)) ?? ""
            }
        }
        .onChange(of: profile.endpoint) {
            if let next = try? profile.requestURL(for: channel),
               next.host != previousEndpoint?.host || next.port != previousEndpoint?.port {
                key = ""
                previousEndpoint = next
            }
            saved = false
        }
        .onChange(of: profile.model) { saved = false }
        .onChange(of: key) { saved = false }
        .sheet(item: $test) { AIReviewSheet(request: $0) }
        .sheet(isPresented: $imageTrial) {
            if let feature = PromptFeature.builtins.first(where: { $0.id == "watercolor" }) {
                PromptTrialScreen(feature: feature)
            }
        }
        .errorNotice($failure)
    }

    private func save() {
        do {
            let url = try profile.requestURL(for: channel)
            try AIKeychain.write(key.trimmed, channel: channel, url: url)
            try store.saveProfile(profile, channel: channel)
            previousEndpoint = url
            saved = true
        } catch { failure = error.localizedDescription }
    }

    private func prepareTest() {
        if channel == .imageEdit { imageTrial = true; return }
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
