import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct RefinementPreview: Sendable {
    let original: CGImage
    let refined: CGImage
    let applied: [RefinementAdjustment]
    let strength: RefinementStrength
    let reduced: Bool
}

enum PhotoRefinementRenderer {
    static let version = 1
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [.cacheIntermediates: false, .outputColorSpace: colorSpace])

    static func preview(url: URL, plan: RefinementPlan, strength: RefinementStrength) throws -> RefinementPreview {
        let source = try original(url)
        let scale = min(1, 1440 / max(source.extent.width, source.extent.height))
        let image = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let baseline = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace)
        else { throw RefinementError.render }
        let baselineClipping = clipping(in: image)
        let recipe = plan.recipe(strength: strength)
        let candidate = try apply(recipe, to: image)
        let reduced = clips(candidate, above: baselineClipping)
        let applied = reduced ? plan.recipe(strength: strength, safetyFactor: 0.5) : recipe
        let result = reduced ? try apply(applied, to: image) : candidate
        if reduced && clips(result, above: baselineClipping) { throw RefinementError.clipping }
        guard let preview = context.createCGImage(result, from: result.extent, format: .RGBA8, colorSpace: colorSpace)
        else { throw RefinementError.render }
        return RefinementPreview(original: baseline, refined: preview, applied: applied, strength: strength, reduced: reduced)
    }

    static func save(url: URL, output: URL, applied: [RefinementAdjustment]) throws {
        let source = try original(url)
        let result = try apply(applied, to: source)
        guard !clips(result, above: clipping(in: source)) else { throw RefinementError.clipping }
        guard let data = context.jpegRepresentation(of: result, colorSpace: colorSpace, options: [:])
        else { throw RefinementError.render }
        try data.write(to: output, options: [.atomic, .completeFileProtection])
    }

    private static func original(_ url: URL) throws -> CIImage {
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
              image.extent.width.isFinite, image.extent.height.isFinite,
              image.extent.width > 0, image.extent.height > 0
        else { throw JournalError.invalidPhoto }
        return image
    }

    private static func apply(_ recipe: [RefinementAdjustment], to image: CIImage) throws -> CIImage {
        let amounts = Dictionary(uniqueKeysWithValues: recipe.map { ($0.operation, Float($0.amount)) })
        let extent = image.extent
        var result = image
        if let value = amounts[.exposure] {
            let filter = CIFilter.exposureAdjust()
            filter.inputImage = result
            filter.ev = value
            result = try rendered(filter.outputImage)
        }
        if amounts[.highlights] != nil || amounts[.shadows] != nil {
            let filter = CIFilter.highlightShadowAdjust()
            filter.inputImage = result.clampedToExtent()
            filter.highlightAmount = 1 - (amounts[.highlights] ?? 0)
            filter.shadowAmount = amounts[.shadows] ?? 0
            filter.radius = Float(max(1, min(extent.width, extent.height) * 0.014))
            result = try rendered(filter.outputImage).cropped(to: extent)
        }
        if let value = amounts[.warmth] {
            let filter = CIFilter.colorMatrix()
            filter.inputImage = result
            let shift = CGFloat(value) * 0.33
            filter.rVector = CIVector(x: 1 + shift, y: 0, z: 0, w: 0)
            filter.bVector = CIVector(x: 0, y: 0, z: 1 - shift, w: 0)
            result = try rendered(filter.outputImage)
        }
        if let value = amounts[.saturation] {
            let filter = CIFilter.colorControls()
            filter.inputImage = result
            filter.saturation = 1 + value
            result = try rendered(filter.outputImage)
        }
        if let value = amounts[.detail] {
            let filter = CIFilter.sharpenLuminance()
            filter.inputImage = result.clampedToExtent()
            filter.sharpness = value
            result = try rendered(filter.outputImage).cropped(to: extent)
        }
        return result.cropped(to: extent)
    }

    private static func rendered(_ image: CIImage?) throws -> CIImage {
        guard let image else { throw RefinementError.render }
        return image
    }

    private static func clips(_ image: CIImage, above baseline: (dark: Double, bright: Double)) -> Bool {
        let result = clipping(in: image)
        return result.dark - baseline.dark > 0.015 || result.bright - baseline.bright > 0.015
    }

    private static func clipping(in image: CIImage) -> (dark: Double, bright: Double) {
        let extent = image.extent
        let scale = min(1, 128 / max(extent.width, extent.height))
        let sample = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let width = max(1, Int(sample.extent.width))
        let height = max(1, Int(sample.extent.height))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            context.render(sample, toBitmap: buffer.baseAddress!, rowBytes: width * 4,
                           bounds: bounds, format: .RGBA8, colorSpace: colorSpace)
        }
        var dark = 0
        var bright = 0
        var count = 0
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] >= 250 {
            let luminance = 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1])
                + 0.0722 * Double(pixels[index + 2])
            if luminance <= 3 { dark += 1 }
            if luminance >= 252 { bright += 1 }
            count += 1
        }
        return (Double(dark) / Double(max(1, count)), Double(bright) / Double(max(1, count)))
    }
}

struct PhotoRefinementScreen: View {
    @Environment(JournalStore.self) private var store
    @Binding var photo: JournalPhoto
    let onSave: () -> Void
    let feature: PromptFeature
    var allowsSaving = true
    @State private var strength = RefinementStrength.medium
    @State private var request: AIRequest?
    @State private var prompt: PromptSelection?
    @State private var plan: RefinementPlan?
    @State private var preview: RefinementPreview?
    @State private var job: Task<Void, Never>?
    @State private var progress: String?
    @State private var failure: String?
    @State private var showingOriginal = false
    @State private var savedID: UUID?

    private var style: RefinementStyle { feature.style ?? .adaptive }

    var body: some View {
        Form {
            Section {
                if let preview {
                    Image(decorative: showingOriginal ? preview.original : preview.refined, scale: 1)
                        .resizable().scaledToFit().accessibilityLabel(showingOriginal ? "原图" : "精修预览")
                    Picker("对比", selection: $showingOriginal) {
                        Text("精修").tag(false)
                        Text("原图").tag(true)
                    }.pickerStyle(.segmented)
                } else {
                    PhotoTile(media: store.media, photo: JournalPhoto(id: photo.id), maxSize: 1200)
                }
                LabeledContent("风格", value: feature.style == nil ? feature.title : style.title)
                Picker("强度", selection: $strength) {
                    ForEach(RefinementStrength.allCases) { Text($0.title).tag($0) }
                }.disabled(job != nil)
            }
            if let progress {
                Section { ProgressView(progress) }
            } else if let plan {
                planSection(plan)
                if let preview, allowsSaving { saveSection(preview) }
                if plan.status == .apply {
                    Section("生成成片") {
                        if preview == nil { Button("在手机上渲染") { render(plan) } }
                        NavigationLink("用 AI 按此方案出图") {
                            PhotoEditScreen(photo: $photo, feature: feature, plannedAdjustment: cloudInstructions(plan),
                                            refinementPrompt: prompt, allowsSaving: allowsSaving, onSave: onSave)
                        }
                    }
                }
                Button("重新分析") { reset(); prepare() }
            } else if let request {
                requestSection(request)
            } else {
                Button("准备分析请求", systemImage: "sparkles", action: prepare)
            }
        }
        .navigationTitle(feature.title)
        .fragmentBackground()
        .onChange(of: strength) {
            savedID = nil
            if preview != nil, let plan, plan.status == .apply { render(plan) }
        }
        .onDisappear { job?.cancel(); job = nil; progress = nil }
        .errorNotice($failure)
    }

    private func requestSection(_ request: AIRequest) -> some View {
        Section {
            LabeledContent("服务", value: request.url.host ?? "")
            LabeledContent("模型", value: request.model)
            if let prompt { LabeledContent("版本", value: "\(prompt.templateName) · \(prompt.revisionName)") }
            DisclosureGroup("提示词和请求参数") {
                Text(request.preview(includeImageEncoding: false)).font(.caption.monospaced()).textSelection(.enabled)
            }
            Button("发送照片并生成方案", systemImage: "sparkles") { analyze(request) }
        } header: {
            Text("AI 看图")
        } footer: {
            Text("发送去除元数据的原图副本。看图后可选择在手机上渲染或交给图片编辑 AI 出图。")
        }
    }

    private func planSection(_ plan: RefinementPlan) -> some View {
        Section("精修方案") {
            if let note = plan.note { Text(note) }
            DisclosureGroup("查看精修方案") {
                ForEach(Array(plan.observations.enumerated()), id: \.offset) { Text($0.element) }
                if !plan.preserve.isEmpty { Text("保留 \(plan.preserve.joined(separator: "、"))") }
                ForEach(preview?.applied ?? plan.adjustments) { adjustment in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(adjustment.operation.title) \(adjustment.amount, specifier: "%.2f")").font(.headline)
                        Text(adjustment.evidence)
                        Text(adjustment.effect).foregroundStyle(.secondary)
                    }
                }
            }
            if preview?.reduced == true { Text("已降低强度以保护亮部和暗部细节。").font(.footnote) }
        }
    }

    private func saveSection(_ preview: RefinementPreview) -> some View {
        Section {
            if let savedID {
                Label("精修版本已保存", systemImage: "checkmark.circle")
                if photo.displayedRefinementID != savedID {
                    Button("设为展示图") { photo.displayedRefinementID = savedID; onSave() }
                }
            } else {
                Button("另存精修版本") { save(preview, asDisplay: false) }
                Button("保存并设为展示图") { save(preview, asDisplay: true) }
            }
        }
    }

    private func reset() {
        request = nil
        prompt = nil
        plan = nil
        preview = nil
        savedID = nil
        showingOriginal = false
    }

    private func prepare() {
        let profile = store.library.profiles[.vision] ?? AIProfile()
        let selected = store.library.promptSelection(for: feature)
        let style = style
        let media = store.media
        let id = photo.id
        perform("正在准备照片") {
            let image = try await Task.detached(priority: .userInitiated) { try media.sanitizedJPEG(id) }.value
            try Task.checkCancellation()
            request = try .refinement(profile: profile, prompt: selected, style: style, image: image, feature: feature)
            prompt = selected
        }
    }

    private func analyze(_ request: AIRequest) {
        perform("AI 正在分析画面") {
            let result = try await request.send()
            try Task.checkCancellation()
            let validated = try RefinementPlan.validated(result)
            plan = validated
        }
    }

    private func cloudInstructions(_ plan: RefinementPlan) -> String {
        let preserve = plan.preserve.joined(separator: "、")
        let adjustments = plan.adjustments.map {
            "• \($0.operation.title) \($0.amount)：\($0.effect)（依据：\($0.evidence)）"
        }.joined(separator: "\n")
        return "风格：\(feature.title)\n强度：\(strength.title)\n保留：\(preserve)\n调整：\n\(adjustments)"
    }

    private func render(_ plan: RefinementPlan) {
        preview = nil
        perform("正在本地渲染") { try await generatePreview(plan) }
    }

    private func generatePreview(_ plan: RefinementPlan) async throws {
        let url = store.media.photoURL(photo.id)
        let strength = strength
        progress = "正在本地渲染"
        let result = try await Task.detached(priority: .userInitiated) {
            try PhotoRefinementRenderer.preview(url: url, plan: plan, strength: strength)
        }.value
        try Task.checkCancellation()
        preview = result
        showingOriginal = false
    }

    private func save(_ preview: RefinementPreview, asDisplay: Bool) {
        guard let request, let prompt, let plan, savedID == nil else { return }
        let version = PhotoRefinementVersion(style: style, strength: preview.strength, plan: plan, applied: preview.applied,
                                             prompt: prompt, model: request.model, rendererVersion: PhotoRefinementRenderer.version)
        let media = store.media
        let id = photo.id
        perform("正在保存全尺寸精修图") {
            try await Task.detached(priority: .userInitiated) {
                try PhotoRefinementRenderer.save(url: media.photoURL(id), output: media.photoURL(version.id), applied: version.applied)
            }.value
            try Task.checkCancellation()
            photo.refinements = (photo.refinements ?? []) + [version]
            savedID = version.id
            if asDisplay { photo.displayedRefinementID = version.id }
            onSave()
        }
    }

    private func perform(_ message: String, action: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        progress = message
        failure = nil
        job = Task {
            defer {
                if !Task.isCancelled { job = nil; progress = nil }
            }
            do { try await action() }
            catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
