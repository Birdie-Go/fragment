import CoreText
import SwiftUI
import UIKit

enum ExportError: LocalizedError {
    case empty, textLayout
    var errorDescription: String? {
        switch self {
        case .empty: "请至少选择一项有内容的资料。"
        case .textLayout: "PDF 中有一段文字无法排版。"
        }
    }
}

struct BookOptions: Sendable {
    var title = "我的回忆书"
    var subtitle = ""
    var coverID: UUID?
    var body = true
    var photos = true
    var captions = true
    var categories = false
    var audio = false
    var privateNotes = false
    var newestFirst = false
}

enum BookPDF {
    static func create(records: [JournalEntry], settings: BookOptions, categories: [UUID: String], media: MediaFiles) throws -> URL {
        guard !records.isEmpty else { throw ExportError.empty }
        let output = try ExportFiles.directory().appendingPathComponent("回忆书.pdf")
        let page = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let renderer = UIGraphicsPDFRenderer(bounds: page)
        let sorted = records.sorted { settings.newestFirst ? JournalEntry.recentFirst($0, $1) : JournalEntry.recentFirst($1, $0) }
        var failure: Error?
        let data = renderer.pdfData { context in
            let layout = BookPages(context: context, page: page)
            layout.newPage()
            UIColor(red: 0.91, green: 0.93, blue: 0.89, alpha: 1).setFill()
            context.fill(CGRect(x: 32, y: 32, width: page.width - 64, height: page.height - 75))
            layout.y = 114
            do {
                try layout.text(settings.title.trimmed.isEmpty ? "我的回忆书" : settings.title, size: 32)
                try layout.text(settings.subtitle, size: 17)
                if let id = settings.coverID {
                    try layout.image(id, media: media, maxHeight: 320)
                }
                try layout.text("\(records.count) 条碎片", size: 13)
                for record in sorted {
                    layout.newPage()
                    try layout.text(record.occurrence.display, size: 18)
                    if settings.body { try layout.text(record.body, size: 13) }
                    if settings.categories {
                        let names = record.categoryIDs.compactMap { categories[$0] }.sorted()
                        let tags = record.tags.map { "#\($0)" }
                        try layout.text((names + tags).joined(separator: " · "), size: 11)
                    }
                    if settings.photos {
                        for photo in record.photos {
                            try layout.image(photo.displayID, media: media, maxHeight: 300)
                            if settings.captions { try layout.text(photo.caption, size: 11) }
                        }
                    }
                    if settings.audio {
                        for audio in record.audio { try layout.text("语音 · \(Int(audio.duration.rounded())) 秒", size: 11) }
                    }
                    if settings.privateNotes && !record.privateNote.trimmed.isEmpty {
                        try layout.text("私人备注\n\(record.privateNote)", size: 11)
                    }
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
        try data.write(to: output, options: [.atomic, .completeFileProtection])
        return output
    }
}

private final class BookPages {
    let context: UIGraphicsPDFRendererContext
    let page: CGRect
    let margin: CGFloat = 57
    var y: CGFloat = 57
    var number = 0
    var floor: CGFloat { page.height - 63 }
    var width: CGFloat { page.width - margin * 2 }

    init(context: UIGraphicsPDFRendererContext, page: CGRect) {
        self.context = context
        self.page = page
    }

    func newPage() {
        context.beginPage()
        y = margin
        number += 1
        NSString(string: "\(number)").draw(at: CGPoint(x: page.midX - 5, y: page.height - 37), withAttributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: UIColor.darkGray
        ])
    }

    func text(_ value: String, size: CGFloat) throws {
        guard !value.trimmed.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        let attributed = NSAttributedString(string: value, attributes: [
            .font: UIFont.systemFont(ofSize: size, weight: size >= 18 ? .semibold : .regular),
            .paragraphStyle: paragraph, .foregroundColor: UIColor(white: 0.12, alpha: 1)
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        var offset = 0
        while offset < attributed.length {
            if floor - y < size * 2 { newPage() }
            let room = floor - y
            let rect = CGRect(x: margin, y: page.height - y - room, width: width, height: room)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: attributed.length - offset),
                                                 CGPath(rect: rect, transform: nil), nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else { throw ExportError.textLayout }
            let cg = context.cgContext
            cg.saveGState()
            cg.textMatrix = .identity
            cg.translateBy(x: 0, y: page.height)
            cg.scaleBy(x: 1, y: -1)
            CTFrameDraw(frame, cg)
            cg.restoreGState()
            let measured = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, visible, nil,
                                                                        CGSize(width: width, height: .greatestFiniteMagnitude), nil)
            offset += visible.length
            if offset < attributed.length { newPage() }
            else { y += ceil(measured.height) + 13 }
        }
    }

    func image(_ id: UUID, media: MediaFiles, maxHeight: CGFloat) throws {
        guard let image = media.image(id, maxSize: 1400), image.height > 0, image.width > 0
        else { throw JournalError.invalidPhoto }
        let scale = min(width / CGFloat(image.width), maxHeight / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        if y + size.height + 30 > floor { newPage() }
        UIImage(cgImage: image).draw(in: CGRect(x: (page.width - size.width) / 2, y: y, width: size.width, height: size.height))
        y += size.height + 11
    }
}

enum ExportFiles {
    private static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("FragmentExports", isDirectory: true)
    }

    static func directory() throws -> URL {
        let work = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        return work
    }

    static func prune() {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for folder in folders {
            if let date = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate,
               Date.now.timeIntervalSince(date) > 86_400 {
                try? fm.removeItem(at: folder)
            }
        }
    }
}

struct ShareEntryScreen: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let entry: JournalEntry
    @State private var bodyIncluded = true
    @State private var occurrence = true
    @State private var captions = true
    @State private var tags = false
    @State private var audio = false
    @State private var privateNote = false
    @State private var photos: Set<UUID> = []
    @State private var prepared: ShareItems?
    @State private var failure: String?
    @State private var preparing = false

    var body: some View {
        NavigationStack {
            Form {
                Section("内容") {
                    Toggle("正文", isOn: $bodyIncluded).disabled(entry.body.isEmpty)
                    Toggle("发生时间", isOn: $occurrence)
                    Toggle("所选照片的说明", isOn: $captions).disabled(photos.isEmpty)
                    Toggle("分类和标签", isOn: $tags)
                    Toggle("语音附件", isOn: $audio).disabled(entry.audio.isEmpty)
                    Toggle("私人备注", isOn: $privateNote).disabled(entry.privateNote.isEmpty)
                }
                if !entry.photos.isEmpty {
                    Section("照片") {
                        ForEach(Array(entry.photos.enumerated()), id: \.element.id) { index, photo in
                            Toggle(isOn: Binding(get: { photos.contains(photo.id) }, set: {
                                if $0 { photos.insert(photo.id) } else { photos.remove(photo.id) }
                            })) {
                                HStack {
                                    PhotoTile(media: store.media, photo: photo).frame(width: 52, height: 42)
                                    Text("照片 \(index + 1)")
                                }
                            }
                        }
                    }
                }
                if preparing { ProgressView("准备分享内容") }
                else { Button("预览分享内容", action: prepare) }
            }
            .navigationTitle("选择分享内容")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task { photos = Set(entry.photos.map(\.id)) }
            .sheet(item: $prepared) { SharePreview(items: $0) }
            .errorNotice($failure)
        }
    }

    private func prepare() {
        let selected = entry.photos.filter { photos.contains($0.id) }
        var blocks: [String] = []
        if occurrence { blocks.append(entry.occurrence.display) }
        if bodyIncluded { blocks.append(entry.body) }
        if tags {
            let labels = entry.categoryIDs.compactMap { store.categoryNames[$0] }.sorted()
            blocks.append((labels + entry.tags.map { "#\($0)" }).joined(separator: " · "))
        }
        if captions {
            for (index, photo) in selected.enumerated() where !photo.caption.trimmed.isEmpty {
                blocks.append("照片 \(index + 1) · \(photo.caption)")
            }
        }
        if privateNote && !entry.privateNote.trimmed.isEmpty { blocks.append("私人备注\n\(entry.privateNote)") }
        let text = blocks.filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n")
        let recordings = audio ? entry.audio : []
        let media = store.media
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let output = try await Task.detached {
                    guard !text.isEmpty || !selected.isEmpty || !recordings.isEmpty else { throw ExportError.empty }
                    let directory = try ExportFiles.directory()
                    let images = try selected.enumerated().map { index, photo -> URL in
                        let url = directory.appendingPathComponent("照片 \(index + 1).jpg")
                        try media.sanitizedJPEG(photo.displayID, maxSize: 2500).write(to: url, options: [.atomic, .completeFileProtection])
                        return url
                    }
                    let audioFiles = try recordings.enumerated().map { index, clip -> URL in
                        let url = directory.appendingPathComponent("录音 \(index + 1).m4a")
                        try FileManager.default.copyItem(at: media.audioURL(clip.id), to: url)
                        return url
                    }
                    return ShareItems(text: text, photos: images, audio: audioFiles)
                }.value
                prepared = output
            } catch { failure = error.localizedDescription }
        }
    }
}

private struct ShareItems: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let photos: [URL]
    let audio: [URL]
    var activities: [Any] {
        var items: [Any] = photos + audio
        if !text.isEmpty { items.insert(text, at: 0) }
        return items
    }
}

private struct SharePreview: View {
    @Environment(\.dismiss) private var dismiss
    let items: ShareItems
    @State private var sharing = false
    var body: some View {
        NavigationStack {
            List {
                if !items.text.isEmpty { Text(items.text).textSelection(.enabled) }
                ForEach(items.photos, id: \.self) { file in
                    if let image = UIImage(contentsOfFile: file.path) {
                        Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(file.lastPathComponent)
                    }
                }
                ForEach(items.audio, id: \.self) { Label($0.lastPathComponent, systemImage: "waveform") }
            }
            .navigationTitle("分享预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("分享") { sharing = true } }
            }
            .sheet(isPresented: $sharing) { ActivityPanel(items: items.activities) }
        }
    }
}

private struct ActivityPanel: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
