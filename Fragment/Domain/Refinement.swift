import Foundation

enum RefinementStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case adaptive, faithful, landscape, cinematic, portrait, food, documentary

    var id: Self { self }

    var title: String {
        switch self {
        case .adaptive: "摄影大片·自适应"
        case .faithful: "自然还原"
        case .landscape: "风光大片"
        case .cinematic: "电影氛围"
        case .portrait: "杂志人像"
        case .food: "美食大片"
        case .documentary: "胶片纪实"
        }
    }

    var direction: String {
        switch self {
        case .adaptive: "依据实际题材和原有光线选择调整，呈现成熟摄影成片的层次和质感。"
        case .faithful: "仅做有画面依据的曝光和偏色微调，保留现场光色。"
        case .landscape: "保留天气和空气感，强调远近层次与地景质感，保护天空渐变。"
        case .cinematic: "暗部有深度，高光柔和，沿画面已有光色区分冷暖，避免套用橙青色调。"
        case .portrait: "保持自然肤色、脸部光影和真实皮肤纹理。"
        case .food: "保持食材本色，呈现材质及光影层次。"
        case .documentary: "高光柔和，色彩协调，保留生活场景的真实光线。"
        }
    }
}

enum RefinementStrength: String, Codable, CaseIterable, Identifiable, Sendable {
    case light, medium
    var id: Self { self }
    var title: String { self == .light ? "轻度" : "中度" }
    var factor: Double { self == .light ? 0.55 : 1 }
}

enum RefinementOperation: String, Codable, CaseIterable, Sendable {
    case exposure = "exposure_ev"
    case highlights = "highlight_compression"
    case shadows = "shadow_lift"
    case warmth = "warmth"
    case saturation = "saturation"
    case detail = "detail"

    var limits: ClosedRange<Double> {
        switch self {
        case .exposure: -0.35...0.35
        case .highlights: 0...0.30
        case .shadows: 0...0.20
        case .warmth, .saturation: -0.15...0.15
        case .detail: 0...0.18
        }
    }

    var title: String {
        switch self {
        case .exposure: "曝光"
        case .highlights: "压高光"
        case .shadows: "提暗部"
        case .warmth: "冷暖微调"
        case .saturation: "饱和度微调"
        case .detail: "细节锐化"
        }
    }

    var scope: String {
        switch self {
        case .exposure: "全局曝光，单位 EV，正值增加曝光"
        case .highlights: "按亮度压高光，影响画面各处的亮部，正值增加压缩强度"
        case .shadows: "按亮度提亮暗部，影响画面各处的暗部，正值增加提亮强度"
        case .warmth: "全局色彩平衡，正值变暖、负值变冷。数值为应用调整量"
        case .saturation: "全局饱和度，正值增强、负值减弱。数值为相对增量"
        case .detail: "轻度亮度锐化，数值为应用调整量"
        }
    }
}

struct RefinementAdjustment: Codable, Equatable, Identifiable, Sendable {
    var operation: RefinementOperation
    var amount: Double
    var evidence: String
    var effect: String
    var id: RefinementOperation { operation }
}

enum RefinementError: LocalizedError {
    case invalidPlan, render, clipping

    var errorDescription: String? {
        switch self {
        case .invalidPlan: "AI 返回的精修方案格式无效或包含不支持的调整，请重新分析。"
        case .render: "这张照片暂时无法渲染。请检查照片类型或可用空间。"
        case .clipping: "预计会丢失较多亮部或暗部细节，请试更低强度或重新分析。"
        }
    }
}

struct RefinementPlan: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case apply, noChange = "no_change", insufficientInput = "insufficient_input"
    }

    var schemaVersion: Int
    var status: Status
    var observations: [String]
    var preserve: [String]
    var adjustments: [RefinementAdjustment]
    var note: String?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case status, observations, preserve, adjustments, note
    }

    static func validated(_ json: String) throws -> Self {
        let data = Data(json.utf8)
        guard data.count <= 24_000,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys).isSubset(of: ["schema_version", "status", "observations", "preserve", "adjustments", "note"]),
              let actions = object["adjustments"] as? [[String: Any]],
              actions.count <= 3,
              actions.allSatisfy({ Set($0.keys) == ["operation", "amount", "evidence", "effect"] }),
              let plan = try? JSONDecoder().decode(Self.self, from: data),
              plan.schemaVersion == 1,
              plan.observations.count <= 4, plan.preserve.count <= 4,
              (plan.observations + plan.preserve).allSatisfy({ validLabel($0) })
        else { throw RefinementError.invalidPlan }
        if let note = plan.note, !validLabel(note) { throw RefinementError.invalidPlan }
        if plan.status == .apply {
            guard !plan.observations.isEmpty, (1...3).contains(plan.adjustments.count),
                  Set(plan.adjustments.map(\.operation)).count == plan.adjustments.count,
                  plan.adjustments.allSatisfy({ adjustment in
                      adjustment.amount.isFinite && adjustment.amount != 0
                          && adjustment.operation.limits.contains(adjustment.amount)
                          && validLabel(adjustment.evidence) && validLabel(adjustment.effect)
                  })
            else { throw RefinementError.invalidPlan }
        } else {
            guard plan.adjustments.isEmpty, plan.note != nil else { throw RefinementError.invalidPlan }
        }
        return plan
    }

    func recipe(strength: RefinementStrength, safetyFactor: Double = 1) -> [RefinementAdjustment] {
        adjustments.map { item in
            var scaled = item
            scaled.amount *= strength.factor * safetyFactor
            return scaled
        }
    }

    private static func validLabel(_ value: String) -> Bool {
        !value.trimmed.isEmpty && value.count <= 320
    }

    static let outputContract = """
    仅返回 JSON 对象，禁止代码围栏。schema_version 必须为 1。示例展示字段与类型，不能照抄画面内容或数值。
    {"schema_version":1,"status":"apply","observations":["暖光照亮天空，地景位于暗部。"],"preserve":["夕阳暖色与远山空气感"],"adjustments":[{"operation":"highlight_compression","amount":0.18,"evidence":"天空最亮处的渐变变浅","effect":"收住高光并保留暖色"}]}
    apply 时包含一至三项独立调整。operation 必须来自输入的可用操作，amount 为允许范围内的非零数字。只能进行这些全局或按亮度的调整，不提出天空遮罩、去物、裁切、透视矫正或新的局部光源。
    照片已合适时用 no_change。画面信息不足时用 insufficient_input。这两种状态的 adjustments 必须为 []，并用 note 说明原因。
    observations 和 preserve 分别至多四项短句。evidence 指实际可见依据。effect 简明说明预期效果。以中度强度为基准，用户强度由手机换算。
    """
}

struct PhotoRefinementVersion: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var date = Date()
    var style: RefinementStyle
    var strength: RefinementStrength
    var plan: RefinementPlan
    var applied: [RefinementAdjustment]
    var prompt: PromptSelection
    var model: String
    var rendererVersion: Int

    var title: String { "\(style.title) · \(strength.title)" }
}
