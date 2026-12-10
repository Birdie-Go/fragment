import Foundation

struct PromptRevision: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var text: String
    var date = Date()
    var name: String?
    var note: String?
    var trashedAt: Date?

    var title: String { name ?? "未命名版本" }
}

struct PromptDraft: Codable, Equatable {
    var text: String
    var baseText: String
}

struct PromptTemplate: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var revisions: [PromptRevision]
    var activeID: UUID?
    var draft: PromptDraft?

    var available: [PromptRevision] { revisions.filter { $0.trashedAt == nil } }
    var active: PromptRevision? { available.first { $0.id == activeID } }

    func trash(now: Date = .now) -> [PromptRevision] {
        revisions.filter { revision in
            revision.trashedAt.map { now.timeIntervalSince($0) < PromptCollection.trashLifetime } ?? false
        }
    }
}

struct PromptSelection: Codable, Equatable, Sendable {
    var templateID: UUID?
    var revisionID: UUID?
    var templateName: String
    var revisionName: String
    var text: String
}

enum PromptLibraryError: LocalizedError {
    case missing, invalidName, empty, unchanged, inUse, draftAlreadyExists

    var errorDescription: String? {
        switch self {
        case .missing: "找不到所选的模板或版本。"
        case .invalidName: "请输入一个有效且未使用的名称。"
        case .empty: "提示词不能为空。"
        case .unchanged: "草稿内容没有变化。"
        case .inUse: "请先启用其他版本或切换到出厂模板。"
        case .draftAlreadyExists: "请先保存或放弃现有草稿。"
        }
    }
}

struct PromptCollection: Codable, Equatable {
    static let trashLifetime: TimeInterval = 30 * 86_400
    var templates: [PromptTemplate] = []
    var selectedTemplateID: UUID?

    static func migrating(_ revisions: [PromptRevision]) -> Self {
        guard !revisions.isEmpty else { return Self() }
        let history = revisions.enumerated().map { index, previous in
            var revision = previous
            revision.name = revision.name ?? "版本 \(index + 1)"
            return revision
        }
        let template = PromptTemplate(name: "我的模板", revisions: history, activeID: history.last?.id)
        return Self(templates: [template], selectedTemplateID: template.id)
    }

    func selection(for action: AIAction) -> PromptSelection {
        selection(defaultPrompt: action.defaultPrompt)
    }

    func selection(defaultPrompt: String) -> PromptSelection {
        if let template = templates.first(where: { $0.id == selectedTemplateID }), let revision = template.active {
            return PromptSelection(templateID: template.id, revisionID: revision.id,
                                   templateName: template.name, revisionName: revision.title, text: revision.text)
        }
        return PromptSelection(templateName: "默认模板", revisionName: "默认", text: defaultPrompt)
    }

    mutating func createTemplate(name: String, copying text: String) throws -> UUID {
        let name = try uniqueName(name, among: templates.map(\.name))
        let initial = PromptRevision(text: text, name: "初始版本")
        let template = PromptTemplate(name: name, revisions: [initial], activeID: initial.id)
        templates.append(template)
        return template.id
    }

    mutating func renameTemplate(_ id: UUID, name: String) throws {
        let index = try templateIndex(id)
        templates[index].name = try uniqueName(name, among: templates.filter { $0.id != id }.map(\.name))
    }

    mutating func useFactory() { selectedTemplateID = nil }

    mutating func use(template id: UUID, revision: UUID) throws {
        let index = try templateIndex(id)
        guard templates[index].available.contains(where: { $0.id == revision }) else { throw PromptLibraryError.missing }
        templates[index].activeID = revision
        selectedTemplateID = id
    }

    mutating func startDraft(in id: UUID, from revision: UUID) throws {
        let index = try templateIndex(id)
        guard templates[index].draft == nil else { throw PromptLibraryError.draftAlreadyExists }
        guard let text = templates[index].available.first(where: { $0.id == revision })?.text
        else { throw PromptLibraryError.missing }
        templates[index].draft = PromptDraft(text: text, baseText: text)
    }

    mutating func updateDraft(in id: UUID, text: String) throws {
        let index = try templateIndex(id)
        guard templates[index].draft != nil else { throw PromptLibraryError.missing }
        templates[index].draft?.text = text
    }

    mutating func discardDraft(in id: UUID) throws {
        let index = try templateIndex(id)
        templates[index].draft = nil
    }

    mutating func publishDraft(in id: UUID, name: String, note: String, activate: Bool) throws {
        let index = try templateIndex(id)
        guard let draft = templates[index].draft else { throw PromptLibraryError.missing }
        let text = draft.text.trimmed
        guard !text.isEmpty else { throw PromptLibraryError.empty }
        guard text != draft.baseText.trimmed else { throw PromptLibraryError.unchanged }
        let name = try uniqueName(name, among: templates[index].revisions.map(\.title))
        let revision = PromptRevision(text: text, name: name, note: note.trimmed)
        templates[index].revisions.append(revision)
        templates[index].draft = nil
        if activate { try use(template: id, revision: revision.id) }
    }

    mutating func editVersion(in id: UUID, revision: UUID, name: String, note: String) throws {
        let index = try templateIndex(id)
        guard let position = templates[index].revisions.firstIndex(where: { $0.id == revision && $0.trashedAt == nil })
        else { throw PromptLibraryError.missing }
        let names = templates[index].revisions.filter { $0.id != revision }.map(\.title)
        templates[index].revisions[position].name = try uniqueName(name, among: names)
        templates[index].revisions[position].note = note.trimmed
    }

    mutating func moveToTrash(in id: UUID, revisions: Set<UUID>, now: Date = .now) throws {
        let index = try templateIndex(id)
        if selectedTemplateID == id, let active = templates[index].activeID, revisions.contains(active) {
            throw PromptLibraryError.inUse
        }
        for position in templates[index].revisions.indices {
            let revision = templates[index].revisions[position]
            if revisions.contains(revision.id), revision.trashedAt == nil {
                templates[index].revisions[position].trashedAt = now
            }
        }
        if templates[index].active == nil { templates[index].activeID = templates[index].available.last?.id }
    }

    mutating func restore(in id: UUID, revision: UUID, now: Date = .now) throws {
        let index = try templateIndex(id)
        guard templates[index].trash(now: now).contains(where: { $0.id == revision }),
              let position = templates[index].revisions.firstIndex(where: { $0.id == revision })
        else { throw PromptLibraryError.missing }
        templates[index].revisions[position].trashedAt = nil
    }

    mutating func purgeExpired(now: Date = .now) {
        for index in templates.indices {
            templates[index].revisions.removeAll { revision in
                revision.trashedAt.map { now.timeIntervalSince($0) >= Self.trashLifetime } ?? false
            }
        }
    }

    private func templateIndex(_ id: UUID) throws -> Int {
        guard let index = templates.firstIndex(where: { $0.id == id }) else { throw PromptLibraryError.missing }
        return index
    }

    private func uniqueName(_ value: String, among names: [String]) throws -> String {
        let name = value.trimmed
        guard !name.isEmpty, name.count <= 80, !names.contains(where: { $0.normalized == name.normalized })
        else { throw PromptLibraryError.invalidName }
        return name
    }
}
