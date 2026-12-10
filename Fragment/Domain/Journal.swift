import Foundation

enum AIAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case polish, shorten, diary, composition, refinement

    var id: Self { self }

    var title: String {
        switch self {
        case .polish: "轻度润色"
        case .shorten: "简短一点"
        case .diary: "整理为日记"
        case .composition: "AI 构图点评"
        case .refinement: "自然精修"
        }
    }

    var defaultPrompt: String {
        switch self {
        case .polish: DefaultPrompts.polish
        case .shorten: DefaultPrompts.shorten
        case .diary: DefaultPrompts.diary
        case .composition: DefaultPrompts.composition
        case .refinement: DefaultPrompts.refinement
        }
    }

    var channel: AIChannel {
        switch self {
        case .composition, .refinement: .vision
        case .polish, .shorten, .diary: .text
        }
    }
}

enum AIChannel: String, CaseIterable, Codable, Identifiable, Sendable {
    case text, vision, imageEdit
    var id: Self { self }
    var title: String {
        switch self {
        case .text: "文字 AI"
        case .vision: "图片理解 AI"
        case .imageEdit: "图片编辑 AI"
        }
    }
}

struct AIProfile: Codable, Equatable {
    var endpoint = "https://api.deepseek.com"
    var model = "deepseek-flash"

    static func defaults(for channel: AIChannel) -> Self {
        channel == .imageEdit ? Self(endpoint: "https://api.openai.com/v1", model: "gpt-image-2.5-sunburst") : Self()
    }
}

struct Occurrence: Codable, Equatable, Sendable {
    var instant = Date()
    var zoneID = TimeZone.current.identifier

    var zone: TimeZone { TimeZone(identifier: zoneID) ?? .gmt }

    var day: String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: instant)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    var time: String { format("HH:mm") }
    var display: String { format("yyyy年M月d日 HH:mm") }

    private func format(_ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = pattern
        return formatter.string(from: instant)
    }
}

struct JournalCategory: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
}

struct JournalPhoto: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var caption = ""
    var critique = ""
    var refinements: [PhotoRefinementVersion]?
    var displayedRefinementID: UUID?
    var editedVersions: [PhotoEditVersion]?

    var variantIDs: [UUID] { (refinements ?? []).map(\.id) + (editedVersions ?? []).map(\.id) }

    var displayID: UUID {
        guard let displayedRefinementID, variantIDs.contains(displayedRefinementID) else { return id }
        return displayedRefinementID
    }
}

struct JournalAudio: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var duration: TimeInterval
}

struct JournalEntry: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var occurrence = Occurrence()
    var body = ""
    var privateNote = ""
    var categoryIDs: Set<UUID> = []
    var tags: [String] = []
    var photos: [JournalPhoto] = []
    var audio: [JournalAudio] = []
    var diaryDay: String?
    var sourceIDs: [UUID] = []
    var createdAt: Date?
    var updatedAt: Date?
    var deletedAt: Date?

    var hasContent: Bool {
        !body.trimmed.isEmpty || !privateNote.trimmed.isEmpty || !photos.isEmpty || !audio.isEmpty
    }

    var summary: String {
        if !body.trimmed.isEmpty { return body.trimmed }
        if let caption = photos.map(\.caption).first(where: { !$0.trimmed.isEmpty }) { return caption }
        if !photos.isEmpty { return "\(photos.count) 张照片" }
        if !audio.isEmpty { return "\(audio.count) 段语音" }
        return "私人记录"
    }

    static func recentFirst(_ first: JournalEntry, _ second: JournalEntry) -> Bool {
        if first.occurrence.day != second.occurrence.day { return first.occurrence.day > second.occurrence.day }
        if first.occurrence.instant != second.occurrence.instant {
            return first.occurrence.instant > second.occurrence.instant
        }
        if first.createdAt != second.createdAt {
            return (first.createdAt ?? .distantPast) > (second.createdAt ?? .distantPast)
        }
        return first.id.uuidString < second.id.uuidString
    }
}

struct JournalDraft: Codable, Identifiable, Equatable {
    var id: UUID { entry.id }
    var entry: JournalEntry
    var savedAt: Date
}

struct JournalLibrary: Codable {
    var entries: [JournalEntry] = []
    var drafts: [JournalDraft] = []
    var captureID: UUID?
    var categories: [JournalCategory] = []
    var profiles: [AIChannel: AIProfile] = [:]
    var prompts: [AIAction: [PromptRevision]]?
    var promptCollections: [AIAction: PromptCollection]?
    var customPromptFeatures: [PromptFeature]?
    var featurePromptCollections: [String: PromptCollection]?
    var disabledBuiltinFeatures: Set<String>?

    var active: [JournalEntry] { entries.filter { $0.deletedAt == nil }.sorted(by: JournalEntry.recentFirst) }

    func prompt(for action: AIAction) -> String {
        promptCollection(for: action).selection(for: action).text
    }

    func promptCollection(for action: AIAction) -> PromptCollection {
        promptCollections?[action] ?? .migrating(prompts?[action] ?? [])
    }

    var promptFeatures: [PromptFeature] {
        PromptFeature.builtins.map { builtin in
            var feature = builtin
            feature.isEnabled = disabledBuiltinFeatures?.contains(builtin.id) != true
            return feature
        } + (customPromptFeatures ?? [])
    }

    func enabledFeatures(_ kind: PromptKind) -> [PromptFeature] {
        enabledFeatures(in: kind.category).filter { $0.kind == kind }
    }

    func enabledFeatures(in category: PromptCategory) -> [PromptFeature] {
        promptFeatures.filter { $0.kind.category == category && $0.isEnabled }
    }

    func promptCollection(for feature: PromptFeature) -> PromptCollection {
        if let action = feature.legacyAction { return promptCollection(for: action) }
        return featurePromptCollections?[feature.id] ?? PromptCollection()
    }

    func promptSelection(for feature: PromptFeature) -> PromptSelection {
        promptCollection(for: feature).selection(defaultPrompt: feature.defaultPrompt)
    }

    mutating func saveFeature(_ feature: PromptFeature) throws {
        var feature = feature
        feature.title = feature.title.trimmed
        guard !feature.title.isEmpty else { throw PromptLibraryError.invalidName }
        guard !feature.defaultPrompt.trimmed.isEmpty else { throw PromptLibraryError.empty }
        guard !promptFeatures.contains(where: {
            $0.id != feature.id && $0.kind.category == feature.kind.category && $0.title.normalized == feature.title.normalized
        }) else { throw PromptLibraryError.invalidName }
        if feature.builtin {
            var disabled = disabledBuiltinFeatures ?? []
            if feature.isEnabled { disabled.remove(feature.id) } else { disabled.insert(feature.id) }
            disabledBuiltinFeatures = disabled
        } else {
            var features = customPromptFeatures ?? []
            if let index = features.firstIndex(where: { $0.id == feature.id }) {
                features[index] = feature
            } else {
                features.append(feature)
            }
            customPromptFeatures = features
        }
    }

    mutating func preparePromptCollections() {
        for action in AIAction.allCases {
            if promptCollections?[action] == nil, let history = prompts?[action], !history.isEmpty {
                if promptCollections == nil { promptCollections = [:] }
                promptCollections?[action] = .migrating(history)
            }
            promptCollections?[action]?.purgeExpired()
        }
        prompts = nil
        for id in (featurePromptCollections ?? [:]).keys {
            featurePromptCollections?[id]?.purgeExpired()
        }
    }

    func diarySources(on day: String) -> [JournalEntry] {
        active.reversed().filter { $0.diaryDay == nil && $0.occurrence.day == day }
    }
}

struct EntryFilter: Equatable {
    var startDay: String?
    var endDay: String?
    var categories: Set<UUID> = []
    var includePrivate = false

    func contains(_ entry: JournalEntry, query: String, names: [UUID: String]) -> Bool {
        if let startDay, entry.occurrence.day < startDay { return false }
        if let endDay, entry.occurrence.day > endDay { return false }
        if !categories.isEmpty && categories.isDisjoint(with: entry.categoryIDs) { return false }
        let keyword = query.trimmed
        if keyword.isEmpty { return true }
        let searchable = [entry.body] + entry.tags + entry.photos.map(\.caption)
            + entry.categoryIDs.compactMap { names[$0] } + (includePrivate ? [entry.privateNote] : [])
        return searchable.contains { $0.normalized.contains(keyword.normalized) }
    }
}

struct DiaryMaterial: Encodable, Sendable {
    var time: String
    var text: String?
    var captions: [String]?

    enum CodingKeys: String, CodingKey {
        case time = "发生时间"
        case text = "正文"
        case captions = "照片说明"
    }

    init?(_ entry: JournalEntry, includeCaptions: Bool) {
        let notes = includeCaptions ? entry.photos.map(\.caption).filter { !$0.trimmed.isEmpty } : []
        guard !entry.body.trimmed.isEmpty || !notes.isEmpty else { return nil }
        time = entry.occurrence.time
        text = entry.body.trimmed.isEmpty ? nil : entry.body
        captions = notes.isEmpty ? nil : notes
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var normalized: String { folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current) }

    var journalTags: [String] {
        var seen = Set<String>()
        return split(whereSeparator: { $0.isWhitespace || ",，、".contains($0) })
            .map { String($0.drop(while: { $0 == "#" })) }
            .filter { !$0.isEmpty && seen.insert($0.normalized).inserted }
    }
}
