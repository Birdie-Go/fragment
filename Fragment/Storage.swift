import Foundation
import Observation
import SQLite3

enum JournalError: LocalizedError {
    case storage(String), unsupportedVersion, missingEntry, invalidName, invalidPhoto, noContent

    var errorDescription: String? {
        switch self {
        case let .storage(detail): "无法访问本地资料库。\(detail)"
        case .unsupportedVersion: "此资料库来自更新版本的《碎片》。"
        case .missingEntry: "这条记录已移入回收站或不存在。"
        case .invalidName: "请输入未被占用的名称。"
        case .invalidPhoto: "无法读取这张照片。"
        case .noContent: "请先输入文字或添加媒体。"
        }
    }
}

private final class JournalDatabase {
    private let db: OpaquePointer
    private static let version: Int32 = 1
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil)
        guard result == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw JournalError.storage("打开数据库失败（\(result)）。")
        }
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK else {
                throw JournalError.storage("无法读取资料库版本。")
            }
            let step = sqlite3_step(statement)
            let version = sqlite3_column_int(statement, 0)
            sqlite3_finalize(statement)
            guard step == SQLITE_ROW, (0...Self.version).contains(version) else {
                throw JournalError.unsupportedVersion
            }
            if version == 0 {
                let schema = """
                BEGIN IMMEDIATE;
                CREATE TABLE IF NOT EXISTS library (id INTEGER PRIMARY KEY CHECK(id = 1), payload BLOB NOT NULL);
                PRAGMA user_version = 1;
                COMMIT;
                """
                guard sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK else {
                    throw JournalError.storage("无法初始化资料库。")
                }
            }
        } catch {
            sqlite3_close(handle)
            throw error
        }
        db = handle
    }

    deinit { sqlite3_close(db) }

    func load() throws -> JournalLibrary {
        let statement = try prepare("SELECT payload FROM library WHERE id = 1")
        defer { sqlite3_finalize(statement) }
        switch sqlite3_step(statement) {
        case SQLITE_DONE: return JournalLibrary()
        case SQLITE_ROW:
            guard let bytes = sqlite3_column_blob(statement, 0) else { throw failure }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            return try JSONDecoder().decode(JournalLibrary.self, from: data)
        default: throw failure
        }
    }

    func save(_ library: JournalLibrary) throws {
        let data = try JSONEncoder().encode(library)
        guard let size = Int32(exactly: data.count) else { throw JournalError.storage("资料库超出此版本容量。") }
        let statement = try prepare("""
            INSERT INTO library(id, payload) VALUES(1, ?)
            ON CONFLICT(id) DO UPDATE SET payload = excluded.payload
            """)
        defer { sqlite3_finalize(statement) }
        let result = data.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, 1, bytes.baseAddress, size, Self.transient)
        }
        guard result == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw failure }
    }

    private var failure: JournalError {
        .storage("SQLite 错误 \(sqlite3_errcode(db))。")
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else { throw failure }
        return handle
    }
}

@MainActor @Observable
final class JournalStore {
    private(set) var library: JournalLibrary
    let media: MediaFiles
    private let database: JournalDatabase

    init() throws {
        let fm = FileManager.default
        var root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Fragment", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        database = try JournalDatabase(url: root.appendingPathComponent("journal.sqlite"))
        library = try database.load()
        media = try MediaFiles(root: root)
        library.preparePromptCollections()
        media.removeUnreferenced(in: library)
    }

    var categoryNames: [UUID: String] { Dictionary(uniqueKeysWithValues: library.categories.map { ($0.id, $0.name) }) }
    var capture: JournalEntry? { library.drafts.first { $0.id == library.captureID }?.entry }

    func entry(id: UUID) -> JournalEntry? { library.entries.first { $0.id == id && $0.deletedAt == nil } }
    func draft(id: UUID) -> JournalEntry? { library.drafts.first { $0.id == id }?.entry }

    func saveDraft(_ entry: JournalEntry, isCapture: Bool) throws {
        if let saved = draft(id: entry.id), saved == entry, !isCapture || library.captureID == entry.id { return }
        try change {
            $0.drafts.removeAll { $0.id == entry.id }
            $0.drafts.append(JournalDraft(entry: entry, savedAt: .now))
            if isCapture { $0.captureID = entry.id }
        }
    }

    func discardDraft(id: UUID) throws {
        try change {
            $0.drafts.removeAll { $0.id == id }
            if $0.captureID == id { $0.captureID = nil }
        }
    }

    @discardableResult
    func saveEntry(_ entry: JournalEntry) throws -> UUID {
        guard entry.hasContent else { throw JournalError.noContent }
        try change { library in
            var record = entry
            let index = library.entries.firstIndex { $0.id == entry.id }
            let previous = index.map { library.entries[$0] }
            if previous?.deletedAt != nil || (entry.createdAt != nil && previous == nil) { throw JournalError.missingEntry }
            record.categoryIDs.formIntersection(library.categories.map(\.id))
            record.createdAt = previous?.createdAt ?? .now
            record.updatedAt = previous?.updatedAt
            if record != previous { record.updatedAt = .now }
            if let index { library.entries[index] = record } else { library.entries.append(record) }
            library.drafts.removeAll { $0.id == entry.id }
            if library.captureID == entry.id { library.captureID = nil }
        }
        return entry.id
    }

    func moveToTrash(_ ids: Set<UUID>, deleted: Bool) throws {
        try change { library in
            for index in library.entries.indices where ids.contains(library.entries[index].id) {
                library.entries[index].deletedAt = deleted ? .now : nil
            }
        }
    }

    func purge(_ ids: Set<UUID>) throws {
        let targets = Set(library.entries.filter { $0.deletedAt != nil && ids.contains($0.id) }.map(\.id))
        try change {
            $0.entries.removeAll { targets.contains($0.id) }
            $0.drafts.removeAll { targets.contains($0.id) }
        }
    }

    func saveCategory(id: UUID? = nil, name: String) throws {
        let name = name.trimmed
        guard !name.isEmpty, !library.categories.contains(where: { $0.id != id && $0.name.normalized == name.normalized })
        else { throw JournalError.invalidName }
        try change {
            if let index = $0.categories.firstIndex(where: { $0.id == id }) {
                $0.categories[index].name = name
            } else {
                $0.categories.append(JournalCategory(name: name))
            }
        }
    }

    func deleteCategory(_ id: UUID) throws {
        try change { library in
            library.categories.removeAll { $0.id == id }
            for index in library.entries.indices { library.entries[index].categoryIDs.remove(id) }
            for index in library.drafts.indices { library.drafts[index].entry.categoryIDs.remove(id) }
        }
    }

    func updatePrompts(_ action: AIAction, editing: (inout PromptCollection) throws -> Void) throws {
        var next = library.promptCollection(for: action)
        next.purgeExpired()
        try editing(&next)
        guard next != library.promptCollection(for: action) else { return }
        try change { library in
            if library.promptCollections == nil { library.promptCollections = [:] }
            library.promptCollections?[action] = next
        }
    }

    func saveProfile(_ profile: AIProfile, channel: AIChannel) throws {
        try change { $0.profiles[channel] = profile }
    }

    func saveFeature(_ feature: PromptFeature) throws {
        try change { try $0.saveFeature(feature) }
    }

    func updatePrompts(_ feature: PromptFeature, editing: (inout PromptCollection) throws -> Void) throws {
        if let action = feature.legacyAction {
            try updatePrompts(action, editing: editing)
            return
        }
        var next = library.promptCollection(for: feature)
        next.purgeExpired()
        try editing(&next)
        guard next != library.promptCollection(for: feature) else { return }
        try change { library in
            if library.featurePromptCollections == nil { library.featurePromptCollections = [:] }
            library.featurePromptCollections?[feature.id] = next
        }
    }

    private func change(_ update: (inout JournalLibrary) throws -> Void) throws {
        var next = library
        try update(&next)
        try database.save(next)
        library = next
    }
}
