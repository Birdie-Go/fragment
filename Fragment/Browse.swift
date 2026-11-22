import SwiftUI

enum BrowseMode: String, CaseIterable, Identifiable {
    case date = "日期", tags = "标签", categories = "分类"
    var id: Self { self }
}

enum BrowseDestination: Hashable {
    case tag(String), category(UUID?), entry(UUID)
}

struct BrowseScreen: View {
    @Binding var path: [BrowseDestination]
    @Environment(JournalStore.self) private var store
    @State private var mode = BrowseMode.date
    @State private var filter = EntryFilter()
    @State private var query = ""
    @State private var filterSheet = false
    @State private var settings = false
    @State private var failure: String?
    @State private var undo: Set<UUID> = []

    private var results: [JournalEntry] {
        let names = store.categoryNames
        return store.library.active.filter { filter.contains($0, query: query, names: names) }
    }

    private var tags: [String] {
        let all = results.flatMap(\.tags)
        var seen = Set<String>()
        return all.filter { seen.insert($0.normalized).inserted }.sorted { $0.localizedCompare($1) == .orderedAscending }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    Picker("查看方式", selection: $mode) {
                        ForEach(BrowseMode.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                }
                if !undo.isEmpty {
                    Button("已移入回收站 · 撤销") {
                        do { try store.moveToTrash(undo, deleted: false); undo = [] }
                        catch { failure = error.localizedDescription }
                    }
                }
                switch mode {
                case .date:
                    TimelineSections(entries: results, onTrash: trash)
                case .tags:
                    if tags.isEmpty { empty("没有标签") }
                    ForEach(tags, id: \.self) { tag in
                        groupRow("#\(tag)", count: results.filter { $0.tags.contains { $0.normalized == tag.normalized } }.count,
                                 destination: .tag(tag))
                    }
                case .categories:
                    ForEach(store.library.categories) { category in
                        groupRow(category.name, count: results.filter { $0.categoryIDs.contains(category.id) }.count,
                                 destination: .category(category.id))
                    }
                    groupRow("未分类", count: results.filter(\.categoryIDs.isEmpty).count, destination: .category(nil))
                }
            }
            .fragmentBackground()
            .navigationTitle("查看")
            .searchable(text: $query, prompt: "搜索正文、照片说明或标签")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("筛选", systemImage: "line.3.horizontal.decrease.circle") { filterSheet = true }
                    Button("设置", systemImage: "gearshape") { settings = true }
                }
            }
            .sheet(isPresented: $filterSheet) {
                NavigationStack { FilterScreen(filter: $filter, includePrivateOption: true) }
            }
            .sheet(isPresented: $settings) { NavigationStack { SettingsScreen() } }
            .navigationDestination(for: BrowseDestination.self) { destination in
                switch destination {
                case let .entry(id): EntryDetail(id: id, onTrash: trash)
                case let .tag(tag):
                    drillDown("#\(tag)", entries: results.filter { $0.tags.contains { $0.normalized == tag.normalized } })
                case let .category(id):
                    drillDown(id.flatMap { store.categoryNames[$0] } ?? "未分类", entries: results.filter {
                        if let id { return $0.categoryIDs.contains(id) }
                        return $0.categoryIDs.isEmpty
                    })
                }
            }
            .errorNotice($failure)
        }
    }

    private func groupRow(_ title: String, count: Int, destination: BrowseDestination) -> some View {
        NavigationLink(value: destination) { LabeledContent(title, value: "\(count) 条") }
    }

    private func drillDown(_ title: String, entries: [JournalEntry]) -> some View {
        List { TimelineSections(entries: entries, onTrash: trash) }
            .navigationTitle(title)
            .searchable(text: $query, prompt: "搜索此分组")
            .fragmentBackground()
    }

    private func trash(_ id: UUID) {
        do { try store.moveToTrash([id], deleted: true); undo = [id] }
        catch { failure = error.localizedDescription }
    }
}

struct TimelineSections: View {
    @Environment(JournalStore.self) private var store
    let entries: [JournalEntry]
    let onTrash: (UUID) -> Void

    var body: some View {
        if entries.isEmpty { empty("没有符合条件的碎片") }
        let byDay = Dictionary(grouping: entries, by: { $0.occurrence.day })
        ForEach(byDay.keys.sorted(by: >), id: \.self) { day in
            Section(day) {
                ForEach(byDay[day, default: []]) { entry in
                    NavigationLink(value: BrowseDestination.entry(entry.id)) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(entry.occurrence.time)
                                if entry.diaryDay != nil { Label("日记", systemImage: "book") }
                                if !entry.audio.isEmpty { Label("\(entry.audio.count) 段语音", systemImage: "waveform") }
                            }.font(.caption).foregroundStyle(.secondary)
                            Text(entry.summary).lineLimit(3)
                            if !entry.photos.isEmpty {
                                HStack {
                                    ForEach(entry.photos.prefix(3)) { photo in
                                        PhotoTile(media: store.media, photo: photo).frame(height: 70).clipped()
                                    }
                                }
                            }
                            let names = store.library.categories.filter { entry.categoryIDs.contains($0.id) }.map(\.name)
                            if !names.isEmpty { Text(names.joined(separator: " · ")).font(.caption).foregroundStyle(Color.fragmentAccent) }
                        }.padding(.vertical, 5)
                    }
                    .swipeActions { Button("删除", role: .destructive) { onTrash(entry.id) } }
                }
            }
        }
    }
}

struct EntryDetail: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    let onTrash: (UUID) -> Void
    @State private var edit = false
    @State private var share = false

    var body: some View {
        Group {
            if let entry = store.entry(id: id) {
                List {
                    Section {
                        Text(entry.occurrence.display).foregroundStyle(.secondary)
                        if !entry.body.trimmed.isEmpty { Text(entry.body).textSelection(.enabled) }
                    }
                    if !entry.photos.isEmpty {
                        Section("照片") {
                            ForEach(entry.photos) { photo in
                                VStack(alignment: .leading, spacing: 8) {
                                    PhotoTile(media: store.media, photo: photo, maxSize: 1500)
                                    if !photo.caption.isEmpty { Text(photo.caption) }
                                    if !photo.critique.isEmpty {
                                        DisclosureGroup("构图点评") { Text(photo.critique).textSelection(.enabled) }
                                    }
                                }
                            }
                        }
                    }
                    if !entry.audio.isEmpty {
                        Section("语音") { ForEach(entry.audio) { AudioRow(audio: $0, media: store.media) } }
                    }
                    if !entry.privateNote.isEmpty {
                        DisclosureGroup("私人备注") { Text(entry.privateNote).textSelection(.enabled) }
                    }
                    if !entry.tags.isEmpty {
                        Section("标签") { Text(entry.tags.map { "#\($0)" }.joined(separator: "  ")) }
                    }
                    Section("时间") {
                        LabeledContent("发生", value: entry.occurrence.display)
                        LabeledContent("发生时区", value: entry.occurrence.zoneID)
                        if let date = entry.createdAt { LabeledContent("录入", value: date.formatted(date: .abbreviated, time: .shortened)) }
                        if let date = entry.updatedAt { LabeledContent("修改", value: date.formatted(date: .abbreviated, time: .shortened)) }
                    }
                }
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("编辑") { edit = true }
                        Menu("更多", systemImage: "ellipsis.circle") {
                            Button("分享", systemImage: "square.and.arrow.up") { share = true }
                            Button("移入回收站", systemImage: "trash", role: .destructive) { onTrash(id); dismiss() }
                        }
                    }
                }
                .sheet(isPresented: $edit) { DraftEditor(entry: store.draft(id: id) ?? entry, purpose: .history) }
                .sheet(isPresented: $share) { ShareEntryScreen(entry: entry) }
            } else { empty("这条碎片已移入回收站") }
        }
        .navigationTitle("碎片详情")
        .fragmentBackground()
    }
}

struct DraftEditor: View {
    @State var entry: JournalEntry
    let purpose: EditorPurpose
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            EntryEditor(entry: $entry, purpose: purpose) { _ in dismiss() } onDiscard: { dismiss() } header: { EmptyView() }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}

struct DraftsScreen: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let selectCapture: (JournalEntry) -> Void
    @State private var editing: JournalEntry?

    var body: some View {
        NavigationStack {
            List {
                let available = store.library.drafts.filter { draft in
                    draft.entry.createdAt == nil || store.entry(id: draft.id) != nil
                }.sorted { $0.savedAt > $1.savedAt }
                if available.isEmpty { empty("没有草稿") }
                ForEach(available) { draft in
                    Button {
                        if draft.entry.createdAt != nil || draft.entry.diaryDay != nil { editing = draft.entry }
                        else { selectCapture(draft.entry) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(draft.entry.hasContent ? draft.entry.summary : "未完成的碎片").lineLimit(2)
                            Text(draft.savedAt.formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("草稿")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .sheet(item: $editing) { entry in
                DraftEditor(entry: entry, purpose: entry.diaryDay == nil ? .history : .diary)
            }
        }
    }
}

struct FilterScreen: View {
    @Binding var filter: EntryFilter
    var includePrivateOption = false
    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var begin = Date()
    @State private var end = Date()
    @State private var startEnabled = false
    @State private var endEnabled = false

    var body: some View {
        Form {
            Section("发生日期") {
                Toggle("设置开始日期", isOn: $startEnabled)
                if startEnabled { DatePicker("开始日期", selection: $begin, displayedComponents: .date) }
                Toggle("设置结束日期", isOn: $endEnabled)
                if endEnabled { DatePicker("结束日期", selection: $end, displayedComponents: .date) }
            }
            Section("分类") {
                ForEach(store.library.categories) { category in
                    Toggle(category.name, isOn: Binding(get: { filter.categories.contains(category.id) }, set: {
                        if $0 { filter.categories.insert(category.id) } else { filter.categories.remove(category.id) }
                    }))
                }
            }
            if includePrivateOption { Toggle("搜索时包含私人备注", isOn: $filter.includePrivate) }
            Button("清空筛选") { filter = EntryFilter(); startEnabled = false; endEnabled = false }
        }
        .navigationTitle("筛选")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            startEnabled = filter.startDay != nil
            endEnabled = filter.endDay != nil
            if let day = filter.startDay { begin = day.dateFromJournalDay ?? .now }
            if let day = filter.endDay { end = day.dateFromJournalDay ?? .now }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("应用") {
                    filter.startDay = startEnabled ? Occurrence(instant: begin).day : nil
                    filter.endDay = endEnabled ? Occurrence(instant: end).day : nil
                    dismiss()
                }.disabled(startEnabled && endEnabled && Occurrence(instant: begin).day > Occurrence(instant: end).day)
            }
        }
    }
}

func empty(_ text: String) -> some View {
    ContentUnavailableView(text, systemImage: "tray")
}

extension String {
    var dateFromJournalDay: Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: "\(self) 12:00")
    }
}
