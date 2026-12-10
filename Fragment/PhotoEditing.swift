import Foundation
import ImageIO
import SwiftUI
import UIKit

enum ImageEditError: LocalizedError {
    case noImage, incompatibleCanvas

    var errorDescription: String? {
        switch self {
        case .noImage: "图片服务没有返回可用的图片。请使用支持图片编辑和 Base64 图片输出的模型。"
        case .incompatibleCanvas: "图片服务改变了圈选画布的比例，无法可靠地将结果合回原图。"
        }
    }
}

struct ImageEditRequest: Sendable {
    let url: URL
    let model: String
    let instruction: String
    let image: Data
    let mask: Data?
    let size: String
    let payload: ImageEditPayload

    init(profile: AIProfile, instruction: String, image: Data, mask: Data? = nil,
         size: String = "auto") throws {
        url = try profile.imageEditURL()
        model = profile.model.trimmed
        self.instruction = instruction
        self.image = image
        self.mask = mask
        self.size = size
        payload = ImageEditPayload(model: model, prompt: instruction, image: image, mask: mask, size: size)
    }

    var preview: String {
        """
        POST \(url.absoluteString)
        Authorization: Bearer ••••••••
        Content-Type: multipart/form-data

        model = \(model)
        size = \(size)
        image[] = \(payload.imageFilename) (\(payload.imageMimeType) · \(image.count) 字节)
        \(mask.map { "mask = selection.png (PNG · \($0.count) 字节)\n" } ?? "")prompt =
        \(instruction)
        """
    }

    func send() async throws -> Data {
        guard let key = try AIKeychain.read(.imageEdit, url), !key.isEmpty else { throw AIError.key }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = payload.body
        request.timeoutInterval = 300
        request.setValue("multipart/form-data; boundary=\(payload.boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw AIError.response(http.statusCode) }
        guard let decoded = ImageEditPayload.decodeImage(data),
              let source = CGImageSourceCreateWithData(decoded as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height) else { throw ImageEditError.noImage }
        return decoded
    }
}

struct PhotoEditScreen: View {
    @Environment(JournalStore.self) private var store
    @Binding var photo: JournalPhoto
    let feature: PromptFeature
    var plannedAdjustment: String?
    var refinementPrompt: PromptSelection?
    var allowsSaving = true
    var onSave: () -> Void = {}

    @State private var original: Data?
    @State private var result: Data?
    @State private var request: ImageEditRequest?
    @State private var prompt: PromptSelection?
    @State private var maskCanvas: MaskedPhotoCanvas?
    @State private var maskRect: CGRect?
    @State private var instruction = ""
    @State private var protectedObjects = ""
    @State private var showingOriginal = false
    @State private var job: Task<Void, Never>?
    @State private var savedID: UUID?
    @State private var failure: String?

    var body: some View {
        Form {
            if let original, let image = UIImage(data: original) {
                imageSection(image)
                if let result {
                    if allowsSaving { saveSection(result) }
                    Button("重新准备") { resetRequest() }
                } else if let request {
                    requestSection(request)
                } else {
                    inputSection
                }
            } else {
                if failure == nil { ProgressView("正在读取原图") }
            }
        }
        .navigationTitle(plannedAdjustment == nil ? feature.title : "按精修方案出图")
        .fragmentBackground()
        .task(id: photo.id) {
            do {
                let media = store.media
                let id = photo.id
                original = try await Task.detached { try media.sanitizedJPEG(id) }.value
            } catch { failure = error.localizedDescription }
        }
        .onDisappear { job?.cancel(); job = nil }
        .errorNotice($failure)
    }

    private func imageSection(_ image: UIImage) -> some View {
        Section {
            if let result, let output = UIImage(data: result) {
                Image(uiImage: showingOriginal ? image : output)
                    .resizable().scaledToFit().accessibilityLabel(showingOriginal ? "原图" : "修改后的图片")
                Picker("对比", selection: $showingOriginal) {
                    Text("成片").tag(false)
                    Text("原图").tag(true)
                }.pickerStyle(.segmented)
            } else if feature.requiresMask, request == nil {
                PhotoMaskSelector(image: image, selection: $maskRect)
                if maskRect != nil { Button("清除圈选") { maskRect = nil } }
            } else {
                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("原图")
            }
        }
    }

    private var inputSection: some View {
        Section {
            if feature.requiresMask {
                Text("在原图上拖出矩形，并说明其中需要移除的对象。")
                TextField("要移除的对象", text: $instruction, axis: .vertical)
                TextField("需保护的对象（可选）", text: $protectedObjects, axis: .vertical)
            } else if let plannedAdjustment {
                Text(plannedAdjustment).textSelection(.enabled)
            } else {
                TextField("补充要求（可选）", text: $instruction, axis: .vertical)
            }
            Button("准备出图请求", systemImage: "sparkles", action: prepare)
                .disabled(feature.requiresMask && (maskRect == nil || instruction.trimmed.isEmpty))
        }
    }

    private func requestSection(_ request: ImageEditRequest) -> some View {
        Section {
            LabeledContent("服务", value: request.url.host ?? "")
            LabeledContent("模型", value: request.model)
            DisclosureGroup("完整请求") {
                Text(request.preview).font(.caption.monospaced()).textSelection(.enabled)
            }
            if job == nil {
                Button("发送照片并生成图片", systemImage: "sparkles") { send(request) }
                Button("返回修改") { resetRequest() }
            } else {
                ProgressView("AI 正在生成图片")
                Button("取消请求", role: .cancel) { job?.cancel(); job = nil }
            }
        } header: {
            Text("图片编辑 AI")
        } footer: {
            Text("将发送清除元数据的原图副本和此处显示的指令。")
        }
    }

    private func saveSection(_ data: Data) -> some View {
        Section {
            if let savedID {
                Label("成片已保存", systemImage: "checkmark.circle")
                if photo.displayID != savedID { Button("设为展示图") { setDisplay(savedID) } }
            } else {
                Button("另存成片版本") { save(data, asDisplay: false) }
                Button("保存并设为展示图") { save(data, asDisplay: true) }
            }
        }
    }

    private func prepare() {
        guard let original, let image = UIImage(data: original) else { return }
        do {
            let profile = store.library.profiles[.imageEdit] ?? AIProfile.defaults(for: .imageEdit)
            let selection = refinementPrompt ?? store.library.promptSelection(for: feature)
            let text: String
            if let plannedAdjustment {
                text = """
                对参考照片执行以下已确认的摄影后期方案。只调整方案涉及的光影、色彩和清晰度，
                保留原有构图、画幅、拍摄视角、透视、景深、场景及所有人物和物体。

                \(plannedAdjustment)

                \(PromptFeature.photoPreservation)
                """
            } else if feature.requiresMask {
                text = selection.text + "\n\n仅编辑蒙版透明范围。\n要移除：\(instruction.trimmed)\n务必保留：\(protectedObjects.trimmed)"
            } else {
                text = selection.text + (instruction.trimmed.isEmpty ? "" : "\n\n用户补充要求：\n" + instruction.trimmed)
            }
            let canvas = try maskRect.map { try MaskedPhotoCanvas(image: image, selection: $0) }
            let size = canvas?.sizeName ?? portraitSize(for: profile)
            request = try ImageEditRequest(profile: profile, instruction: text, image: canvas?.photo ?? original,
                                           mask: canvas?.mask, size: size)
            maskCanvas = canvas
            prompt = selection
        } catch { failure = error.localizedDescription }
    }

    private func portraitSize(for profile: AIProfile) -> String {
        guard feature.portraitFrame, profile.model.trimmed == AIProfile.defaults(for: .imageEdit).model else {
            return "auto"
        }
        return "1152x1536"
    }

    private func send(_ request: ImageEditRequest) {
        failure = nil
        job = Task {
            do {
                let edited = try await request.send()
                try Task.checkCancellation()
                guard let output = UIImage(data: edited) else { throw ImageEditError.noImage }
                if let maskCanvas {
                    result = try maskCanvas.merge(output)
                } else if feature.portraitFrame {
                    result = try PhotoImageCanvas.portrait(output)
                } else {
                    // Re-encoding drops any extra metadata returned by a provider.
                    guard let bytes = output.jpegData(compressionQuality: 0.94) else { throw ImageEditError.noImage }
                    result = bytes
                }
                showingOriginal = false
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
            if !Task.isCancelled { job = nil }
        }
    }

    private func save(_ data: Data, asDisplay: Bool) {
        guard let request, let prompt, savedID == nil else { return }
        do {
            let id = try store.media.importPhoto(data).id
            let version = PhotoEditVersion(id: id, title: feature.title + (plannedAdjustment == nil ? "" : " · AI"),
                                           prompt: prompt, instruction: request.instruction, model: request.model)
            photo.editedVersions = (photo.editedVersions ?? []) + [version]
            savedID = id
            if asDisplay { setDisplay(id) } else { onSave() }
        } catch { failure = error.localizedDescription }
    }

    private func setDisplay(_ id: UUID) {
        photo.displayedRefinementID = id
        onSave()
    }

    private func resetRequest() {
        request = nil
        result = nil
        maskCanvas = nil
        prompt = nil
        savedID = nil
        showingOriginal = false
    }
}

private struct PhotoMaskSelector: View {
    let image: UIImage
    @Binding var selection: CGRect?
    @State private var active: CGRect?

    var body: some View {
        Image(uiImage: image).resizable()
            .aspectRatio(image.size.width / image.size.height, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let size = proxy.size
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 3)
                            .onChanged { active = region($0, size: size) }
                            .onEnded {
                                if let rect = region($0, size: size), rect.width >= 0.02, rect.height >= 0.02 {
                                    selection = rect
                                }
                                active = nil
                            })
                    if let rect = active ?? selection {
                        Rectangle().fill(.orange.opacity(0.24))
                            .overlay { Rectangle().strokeBorder(.orange, lineWidth: 2) }
                            .frame(width: rect.width * size.width, height: rect.height * size.height)
                            .position(x: rect.midX * size.width, y: rect.midY * size.height)
                            .allowsHitTesting(false)
                    }
                }
            }
            .accessibilityLabel("原图，拖动选择要处理的区域")
    }

    private func region(_ value: DragGesture.Value, size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0 else { return nil }
        func unit(_ value: CGFloat) -> CGFloat { min(1, max(0, value)) }
        let x = unit(value.startLocation.x / size.width)
        let y = unit(value.startLocation.y / size.height)
        let endX = unit(value.location.x / size.width)
        let endY = unit(value.location.y / size.height)
        return CGRect(x: min(x, endX), y: min(y, endY), width: abs(x - endX), height: abs(y - endY))
    }
}

private enum PhotoImageCanvas {
    static func renderer(_ size: CGSize, opaque: Bool = true) -> UIGraphicsImageRenderer {
        let options = UIGraphicsImageRendererFormat()
        options.scale = 1
        options.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: options)
    }

    static func fit(_ image: CGSize, in canvas: CGSize) -> CGRect {
        let factor = min(canvas.width / image.width, canvas.height / image.height)
        let width = image.width * factor
        let height = image.height * factor
        return CGRect(x: (canvas.width - width) / 2, y: (canvas.height - height) / 2, width: width, height: height)
    }

    static func portrait(_ image: UIImage) throws -> Data {
        let size = CGSize(width: 1200, height: 1600)
        return renderer(size).jpegData(withCompressionQuality: 0.94) { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            image.draw(in: fit(image.size, in: size))
        }
    }
}

private struct MaskedPhotoCanvas {
    let photo: Data
    let mask: Data
    let sizeName: String
    let original: UIImage
    let selection: CGRect
    let size: CGSize
    let imageRect: CGRect

    init(image: UIImage, selection: CGRect) throws {
        original = image
        self.selection = selection
        let ratio = image.size.width / image.size.height
        if ratio > 1.2 { size = CGSize(width: 1536, height: 1024) }
        else if ratio < 0.83 { size = CGSize(width: 1024, height: 1536) }
        else { size = CGSize(width: 1024, height: 1024) }
        sizeName = "\(Int(size.width))x\(Int(size.height))"
        imageRect = PhotoImageCanvas.fit(image.size, in: size)
        let full = CGRect(origin: .zero, size: size)
        let fitted = imageRect
        let cut = Self.scaled(selection, in: fitted)
        photo = PhotoImageCanvas.renderer(size).pngData { context in
            UIColor.black.setFill()
            context.fill(full)
            image.draw(in: fitted)
        }
        mask = PhotoImageCanvas.renderer(size, opaque: false).pngData { context in
            UIColor.white.setFill()
            context.fill(full)
            context.cgContext.clear(cut)
        }
    }

    func merge(_ output: UIImage) throws -> Data {
        guard abs(output.size.width / output.size.height - size.width / size.height) < 0.02 else {
            throw ImageEditError.incompatibleCanvas
        }
        let source = CGRect(origin: .zero, size: original.size)
        let editable = Self.scaled(selection, in: source)
        let scale = source.width / imageRect.width
        let full = CGRect(x: -imageRect.minX * scale, y: -imageRect.minY * scale,
                          width: size.width * scale, height: size.height * scale)
        return PhotoImageCanvas.renderer(source.size).jpegData(withCompressionQuality: 0.94) { context in
            original.draw(in: source)
            context.cgContext.clip(to: editable)
            output.draw(in: full)
        }
    }

    private static func scaled(_ rect: CGRect, in canvas: CGRect) -> CGRect {
        CGRect(x: canvas.minX + rect.minX * canvas.width, y: canvas.minY + rect.minY * canvas.height,
               width: rect.width * canvas.width, height: rect.height * canvas.height)
    }
}
