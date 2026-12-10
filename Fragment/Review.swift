import PDFKit
import SwiftUI

struct ReviewHome: View {
    @Environment(JournalStore.self) private var store

    var body: some View {
        List {
            NavigationLink {
                DailyDiaryScreen()
            } label: {
                feature("生成当日日记", subtitle: "今天有 \(store.library.diarySources(on: Occurrence().day).count) 条碎片", symbol: "sparkles")
            }
            NavigationLink {
                BookScreen()
            } label: {
                feature("制作回忆书", subtitle: "跨日期选材，设计封面并预览 PDF", symbol: "book.closed")
            }
        }
        .navigationTitle("回顾")
        .fragmentBackground()
    }

    private func feature(_ title: String, subtitle: String, symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }.padding(.vertical, 12)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.fragmentAccent)
        }
    }
}

private struct DailyDiaryScreen: View {
    @Environment(JournalStore.self) private var store
    @State private var date = Date()
    @State private var selected: Set<UUID> = []
    @State private var includeCaptions = false
    @State private var diaryFeatureID = AIAction.diary.rawValue
    @State private var request: AIRequest?
    @State private var sourceIDs: [UUID] = []
    @State private var requestDate = Occurrence()
    @State private var draft: JournalEntry?
    @State private var draftToOpen: JournalEntry?
    @State private var failure: String?

    private var entries: [JournalEntry] { store.library.diarySources(on: Occurrence(instant: date).day) }
    private var diaryFeatures: [PromptFeature] { store.library.enabledFeatures(.diary) }
    private var diaryFeature: PromptFeature? { diaryFeatures.first { $0.id == diaryFeatureID } ?? diaryFeatures.first }
    private var included: [JournalEntry] {
        entries.filter { selected.contains($0.id) && DiaryMaterial($0, includeCaptions: includeCaptions) != nil }
    }

    var body: some View {
        List {
            Section {
                DatePicker("发生日期", selection: $date, displayedComponents: .date)
                Toggle("纳入所选记录的照片说明", isOn: $includeCaptions)
                if diaryFeatures.count > 1 {
                    Picker("日记功能", selection: Binding(get: { diaryFeature?.id ?? "" }, set: { diaryFeatureID = $0 })) {
                        ForEach(diaryFeatures) { Text($0.title).tag($0.id) }
                    }
                }
            }
            Section("当天的碎片") {
                if entries.isEmpty { empty("这一天还没有碎片") }
                ForEach(entries) { entry in
                    let enabled = DiaryMaterial(entry, includeCaptions: includeCaptions) != nil
                    Toggle(isOn: Binding(get: { enabled && selected.contains(entry.id) }, set: { flag in
                        if flag { selected.insert(entry.id) } else { selected.remove(entry.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.occurrence.time).font(.caption).foregroundStyle(.secondary)
                            Text(enabled ? entry.summary : "没有可发送的文字").lineLimit(3)
                        }
                    }.disabled(!enabled)
                }
            }
            Section {
                Button("预览 AI 请求 · 已选 \(included.count) 条", systemImage: "sparkles", action: prepare)
                    .disabled(included.isEmpty || diaryFeature == nil)
            } footer: { Text("私人备注不会发送给 AI。") }
        }
        .navigationTitle("生成当日日记")
        .fragmentBackground()
        .onAppear { if selected.isEmpty { selectDay() } }
        .onChange(of: date) { selectDay() }
        .sheet(item: $request, onDismiss: {
            if let draft { draftToOpen = draft; self.draft = nil }
        }) { snapshot in
            AIReviewSheet(request: snapshot, applyTitle: "创建日记草稿") { result in
                var entry = JournalEntry(occurrence: requestDate, body: result)
                entry.diaryDay = requestDate.day
                entry.sourceIDs = sourceIDs
                do { try store.saveDraft(entry, isCapture: false); draft = entry }
                catch { failure = error.localizedDescription }
            }
        }
        .sheet(item: $draftToOpen) { DraftEditor(entry: $0, purpose: .diary) }
        .errorNotice($failure)
    }

    private func selectDay() {
        selected = Set(entries.filter { DiaryMaterial($0, includeCaptions: includeCaptions) != nil }.map(\.id))
    }

    private func prepare() {
        guard let feature = diaryFeature else { return }
        do {
            let records = included
            let materials = records.compactMap { DiaryMaterial($0, includeCaptions: includeCaptions) }
            let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(materials))
            let day = Occurrence(instant: date).day
            requestDate = Occurrence(instant: day == Occurrence().day ? .now : day.dateFromJournalDay ?? date)
            sourceIDs = records.map(\.id)
            request = try AIRequest(action: .diary, profile: store.library.profiles[.text] ?? AIProfile(),
                                    prompt: store.library.promptSelection(for: feature).text,
                                    input: ["日期": day, "材料": json], feature: feature)
        } catch { failure = error.localizedDescription }
    }
}

private struct BookScreen: View {
    @Environment(JournalStore.self) private var store
    @State private var selected: Set<UUID> = []
    @State private var filter = EntryFilter()
    @State private var filtering = false

    private var candidates: [JournalEntry] {
        let names = store.categoryNames
        return store.library.active.filter { filter.contains($0, query: "", names: names) }
    }

    private var chosen: [JournalEntry] {
        store.library.active.reversed().filter { selected.contains($0.id) }
    }

    var body: some View {
        List {
            Section {
                Button("按发生日期和分类筛选", systemImage: "line.3.horizontal.decrease.circle") { filtering = true }
                Button("全选当前结果") { selected.formUnion(candidates.map(\.id)) }.disabled(candidates.isEmpty)
                if !selected.isEmpty { Button("取消全部选择") { selected = [] } }
            }
            if candidates.isEmpty { empty("没有符合条件的碎片") }
            ForEach(candidates) { entry in
                Toggle(isOn: Binding(get: { selected.contains(entry.id) }, set: {
                    if $0 { selected.insert(entry.id) } else { selected.remove(entry.id) }
                })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.occurrence.display).font(.caption).foregroundStyle(.secondary)
                        Text(entry.summary).lineLimit(2)
                    }
                }
            }
            let hidden = chosen.count - candidates.filter { selected.contains($0.id) }.count
            if hidden > 0 { Text("\(hidden) 条已选碎片在当前筛选之外").font(.caption).foregroundStyle(.secondary) }
            NavigationLink("下一步 · 已选 \(chosen.count) 条") {
                BookLayoutScreen(entries: chosen)
            }.disabled(chosen.isEmpty)
        }
        .navigationTitle("制作回忆书")
        .fragmentBackground()
        .sheet(isPresented: $filtering) {
            NavigationStack { FilterScreen(filter: $filter) }
        }
    }
}

private struct BookLayoutScreen: View {
    @Environment(JournalStore.self) private var store
    let entries: [JournalEntry]
    @State private var options = BookOptions()
    @State private var preview: ExportedFile?
    @State private var rendering = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section("封面") {
                TextField("书名", text: $options.title)
                TextField("副标题", text: $options.subtitle)
                Picker("封面照片", selection: $options.coverID) {
                    Text("纯色封面").tag(UUID?.none)
                    ForEach(Array(entries.flatMap(\.photos).enumerated()), id: \.element.id) { index, photo in
                        Text(photo.caption.trimmed.isEmpty ? "照片 \(index + 1)" : photo.caption).tag(Optional(photo.id))
                    }
                }
            }
            Section("内容") {
                Toggle("正文", isOn: $options.body)
                Toggle("照片", isOn: $options.photos)
                Toggle("照片说明", isOn: $options.captions).disabled(!options.photos)
                Toggle("分类和标签", isOn: $options.categories)
                Toggle("语音时长", isOn: $options.audio)
                Toggle("私人备注", isOn: $options.privateNotes)
                Toggle("从最近日期开始", isOn: $options.newestFirst)
            }
            if rendering { ProgressView("正在生成 PDF") }
            else { Button("预览回忆书", systemImage: "book", action: render) }
        }
        .navigationTitle("封面与内容")
        .fragmentBackground()
        .sheet(item: $preview) { PDFPreview(file: $0) }
        .errorNotice($failure)
    }

    private func render() {
        let media = store.media, snapshot = options, categories = store.categoryNames
        let records = entries
        rendering = true
        Task {
            defer { rendering = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try BookPDF.create(records: records, settings: snapshot, categories: categories, media: media)
                }.value
                preview = ExportedFile(url: url)
            } catch { failure = error.localizedDescription }
        }
    }
}

struct ExportedFile: Identifiable { let url: URL; var id: URL { url } }

private struct PDFPreview: View {
    @Environment(\.dismiss) private var dismiss
    let file: ExportedFile

    var body: some View {
        NavigationStack {
            PDFDocumentView(url: file.url)
                .navigationTitle("回忆书预览")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { ShareLink(item: file.url) { Label("导出 PDF", systemImage: "square.and.arrow.up") } }
                }
        }
    }
}

private struct PDFDocumentView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}
