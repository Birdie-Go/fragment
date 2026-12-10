import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct MediaFiles: Sendable {
    let directory: URL

    init(root: URL) throws {
        directory = root.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
    }

    func photoURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id).photo") }
    func audioURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id).m4a") }

    func importPhoto(_ data: Data) throws -> JournalPhoto {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil else { throw JournalError.invalidPhoto }
        let photo = JournalPhoto()
        try data.write(to: photoURL(photo.id), options: [.atomic, .completeFileProtection])
        return photo
    }

    func image(_ id: UUID, maxSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(photoURL(id) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    func sanitizedJPEG(_ id: UUID, maxSize: Int = 1600) throws -> Data {
        guard let image = image(id, maxSize: maxSize),
              let bytes = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw JournalError.invalidPhoto }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw JournalError.invalidPhoto }
        return bytes as Data
    }

    func removeUnreferenced(in library: JournalLibrary) {
        let entries = library.entries + library.drafts.map(\.entry)
        let photoIDs = entries.flatMap { entry in
            entry.photos.flatMap { photo in [photo.id] + (photo.refinements ?? []).map(\.id) }
        }
        let retained = Set(photoIDs.map { photoURL($0).lastPathComponent })
            .union(entries.flatMap { $0.audio.map { audioURL($0.id).lastPathComponent } })
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where ["photo", "m4a"].contains(file.pathExtension) && !retained.contains(file.lastPathComponent) {
            try? fm.removeItem(at: file)
        }
    }
}

struct PhotoTile: View {
    let media: MediaFiles
    let photo: JournalPhoto
    var maxSize = 350
    @State private var thumbnail: CGImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
        }
        .accessibilityLabel(photo.caption.trimmed.isEmpty ? "照片" : photo.caption)
        .task(id: photo.displayID) {
            let id = photo.displayID
            let result = await Task.detached(priority: .userInitiated) { media.image(id, maxSize: maxSize) }.value
            if !Task.isCancelled { thumbnail = result }
        }
    }
}
