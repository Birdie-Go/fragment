import Foundation

enum PromptCategory: String, CaseIterable, Identifiable {
    case text, image

    var id: Self { self }
    var title: String { self == .text ? "文字" : "图片" }
}

enum PromptKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case textRewrite, transcriptRepair, diary, imageReview, localRefinement, imageEdit

    var id: Self { self }

    var category: PromptCategory {
        switch self {
        case .textRewrite, .transcriptRepair, .diary: .text
        case .imageReview, .localRefinement, .imageEdit: .image
        }
    }

    var title: String {
        switch self {
        case .textRewrite: "原文 → 改写文字"
        case .transcriptRepair: "语音转写 → 修复文字与疑点"
        case .diary: "当日碎片 → 日记"
        case .imageReview: "照片 → 文字建议"
        case .localRefinement: "照片 → 精修方案与成片"
        case .imageEdit: "照片 → AI 编辑成片"
        }
    }

    var action: AIAction {
        switch self {
        case .textRewrite, .transcriptRepair: .polish
        case .diary: .diary
        case .imageReview, .imageEdit: .composition
        case .localRefinement: .refinement
        }
    }
}

struct PromptFeature: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var kind: PromptKind
    var defaultPrompt: String
    var isEnabled = true
    var style: RefinementStyle?
    var requiresMask = false
    var portraitFrame = false

    var builtin: Bool { Self.builtins.contains { $0.id == id } }
    var legacyAction: AIAction? { AIAction(rawValue: id) }

    private static let rewriteRule = """
    只处理提供的原文。保留事实、时间、人名、数量、否定和不确定表达，保留第一人称和说话习惯。
    不补写经历、对话、感悟和情绪。尊重原文的语言。只输出处理后的文字。
    """

    static let photoPreservation = """
    以参考照片为唯一画面依据。保留辨识主体的身份、面部、表情、姿势与比例。保留承载记忆的场景细节。
    只执行本任务授权的改变。不要添加可辨识的新人物、品牌、水印或未经提供的地点与日期。
    """

    private static func legacy(_ action: AIAction, _ kind: PromptKind, title: String? = nil,
                               style: RefinementStyle? = nil) -> Self {
        Self(id: action.rawValue, title: title ?? action.title, kind: kind,
             defaultPrompt: action.defaultPrompt, style: style)
    }

    private static func rewrite(_ id: String, _ title: String, _ instruction: String) -> Self {
        Self(id: id, title: title, kind: .textRewrite, defaultPrompt: instruction + "\n\n" + rewriteRule)
    }

    private static func refinement(_ style: RefinementStyle, _ instruction: String) -> Self {
        Self(id: "refinement." + style.rawValue, title: style.title, kind: .localRefinement,
             defaultPrompt: DefaultPrompts.refinement + "\n\n本风格优先事项\n" + instruction, style: style)
    }

    private static func photoEdit(_ id: String, _ title: String, _ instruction: String,
                                  requiresMask: Bool = false, portraitFrame: Bool = false) -> Self {
        Self(id: id, title: title, kind: .imageEdit, defaultPrompt: instruction + "\n\n" + photoPreservation,
             requiresMask: requiresMask, portraitFrame: portraitFrame)
    }

    static let builtins: [Self] = [
        Self(id: "transcript-repair", title: "转写修复", kind: .transcriptRepair, defaultPrompt: """
        忠实修复语音识别文本。补标点、合理断句，删除无意义的重复，仅纠正上下文明确支持的识别错误。
        保留原有叙述顺序、口吻、否定和不确定表达。对听写可能有误的人名、地点、时间、数量或金额，
        证据不足时维持原词并在疑点中注明理由。无需核对的用词不列为疑点。
        不改写文风，不增加经历、情绪、因果或感悟。你只能读取转写文本，不要声称听过原始录音。
        """),
        legacy(.polish, .textRewrite),
        rewrite("voice-conversational", "自然口语", """
        写得像本人对朋友自然讲述。拆开绕口长句，保留有辨识度的常用词和节奏。
        不为了口语感加入网络用语或夸张感叹。
        """),
        rewrite("voice-essay", "克制散文", """
        用疏密相间的句式和已有具体细节带出情绪。少用形容词，适度留白。
        不虚构景物与感官，不替作者提炼哲理。
        """),
        rewrite("voice-gentle", "温柔叙述", """
        使用平实、柔和的表达与自然衔接，给已有的感受留出空间。
        不把复杂或负面的情绪改写成安慰、感恩或乐观。
        """),
        rewrite("voice-humor", "轻松幽默", """
        用简短节奏和现成细节表现轻松感。只使用原文已经支持的反差。
        不编造笑话、不嘲弄他人，严肃内容保持原来的严肃程度。
        """),
        legacy(.shorten, .textRewrite),
        legacy(.diary, .diary),
        legacy(.composition, .imageReview, title: "图片点评建议"),
        legacy(.refinement, .localRefinement, style: .adaptive),
        refinement(.faithful, "优先保持现场曝光和白平衡，只动有明确证据的区域或亮度段。"),
        refinement(.landscape, "优先观察天气、地景纹理和前中远景。保留雾、逆光及天空渐变，不用整体饱和度替代层次。"),
        refinement(.cinematic, "顺着已有主光保留暗部深度与柔和高光。冷暖关系服从现场光源，不加虚构灯光。"),
        refinement(.portrait, "优先保护肤色、面部高光和自然皮肤纹理。拒绝磨皮、瘦脸与改变身材。"),
        refinement(.food, "保护真实食材颜色。用已有光线和微妙清晰度呈现食材表面质地，避免把可食用颜色推过头。"),
        refinement(.documentary, "保持生活场景已有光色，以柔和高光和克制色彩形成纪实感，不人工制造颗粒或漏光。"),
        photoEdit("clean-up", "精修去杂物", """
        只处理圈选区域内用户明确指定的对象，并用周围可见场景补全遮挡。保护用户指定的保留对象。
        根据原照片的结构、纹理、视角、阴影和景深补全；保留其他人物和物体。原图未授权区域保持原样。
        对补全区域进行自然的色彩、亮度与清晰度匹配，使接缝融入原场景。
        """, requiresMask: true),
        photoEdit("break-frame", "3D 破框摄影", """
        制作竖版 3:4 编辑摄影。将参考照片等比装裱在竖向矩形画框中，外部使用细纹黑纸，留白均衡。
        让原图已有主体或前景自然越过框缘。轮廓连续、遮挡合理、比例真实，并在纸上形成方向一致的柔和接触阴影。
        保留画框内原场景、拍摄视角及光色，温暖中性色只用于外部装裱。不裁关键信息、不复制主体、不增减肢体。
        效果和人物保真冲突时减弱效果。整体精致克制、照片级真实，不添加文字。
        """, portraitFrame: true),
        photoEdit("watercolor", "水彩手账", """
        将原图转换为细腻的水彩手账插画，保留构图、主体辨识轮廓与主要色彩。
        用透明叠色、适度晕染与轻微纸纹表现已有光线，保留适量留白。
        不添加手写字、贴纸或原画面没有的物件。
        """),
        photoEdit("travel-poster", "极简旅行海报", """
        以参考照片为主体制作极简竖式编辑海报。原图保持构图和比例，在外部增加有秩序的留白。
        使用与原图协调的中性色装裱和克制排版。只有用户明确提供地点或日期时才加这些文字，逐字保留，
        缺失信息留白。不要生成其他字样。保留照片内部辨识细节，避免裁去主体。
        """, portraitFrame: true)
    ]
}

struct TranscriptCorrection: Decodable, Equatable {
    struct Issue: Decodable, Equatable {
        let original: String
        let reason: String
    }

    let correctedText: String
    let issues: [Issue]

    enum CodingKeys: String, CodingKey {
        case correctedText = "corrected_text"
        case issues
    }

    static let outputContract = """
    只输出一个 JSON 对象，格式为 {"corrected_text":"修复后的完整文字","issues":[{"original":"原文词句","reason":"需要核对的原因"}]}。
    没有疑点时 issues 为 []。不要把疑点、解释和标记写进 corrected_text。
    """

    static func parse(_ value: String) -> Self? {
        guard let correction = try? JSONDecoder().decode(Self.self, from: Data(value.utf8)),
              !correction.correctedText.trimmed.isEmpty,
              correction.issues.allSatisfy({ !$0.original.trimmed.isEmpty && !$0.reason.trimmed.isEmpty }) else {
            return nil
        }
        return correction
    }
}

struct PhotoEditVersion: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var createdAt = Date()
    let title: String
    let prompt: PromptSelection
    let instruction: String
    let model: String
}

struct ImageEditPayload: Sendable {
    var boundary = "Fragment-\(UUID().uuidString)"
    let model: String
    let prompt: String
    let image: Data
    let mask: Data?
    let size: String

    var imageFilename: String { mask == nil ? "photo.jpg" : "photo.png" }
    var imageMimeType: String { mask == nil ? "image/jpeg" : "image/png" }

    var body: Data {
        var bytes = Data()
        func append(_ value: String) { bytes.append(Data(value.utf8)) }
        func field(_ name: String, _ value: String) {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        func file(_ name: String, _ filename: String, _ type: String, _ data: Data) {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n")
            append("Content-Type: \(type)\r\n\r\n")
            bytes.append(data)
            append("\r\n")
        }
        field("model", model)
        field("prompt", prompt)
        field("size", size)
        file("image[]", imageFilename, imageMimeType, image)
        if let mask { file("mask", "selection.png", "image/png", mask) }
        append("--\(boundary)--\r\n")
        return bytes
    }

    static func decodeImage(_ data: Data) -> Data? {
        struct Response: Decodable {
            struct Output: Decodable { let b64_json: String? }
            let data: [Output]
        }
        guard data.count <= 32 * 1024 * 1024,
              let reply = try? JSONDecoder().decode(Response.self, from: data),
              let encoded = reply.data.first?.b64_json,
              let decoded = Data(base64Encoded: encoded), !decoded.isEmpty else { return nil }
        return decoded
    }
}
