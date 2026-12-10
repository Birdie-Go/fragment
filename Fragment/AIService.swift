import Foundation
import Security
import SwiftUI
import UIKit

enum AIError: LocalizedError {
    case endpoint, model, key, keychain(OSStatus), emptyPrompt, emptyResult, response(Int), invalidResponse

    var errorDescription: String? {
        switch self {
        case .endpoint: "请输入有效的 HTTPS Base URL。"
        case .model: "请填写模型名称。"
        case .key: "请先在对应的 AI 配置中填写 API Key。"
        case let .keychain(status): "钥匙串访问失败（\(status)）。"
        case .emptyPrompt: "提示词不能为空。"
        case .emptyResult: "服务没有返回可用的文字。"
        case .response(401), .response(403): "AI 服务拒绝了请求。请检查密钥和服务权限。"
        case .response(402): "AI 服务余额不足。"
        case .response(429): "AI 服务请求过于频繁，请稍后重试。"
        case let .response(status): "AI 服务请求失败（HTTP \(status)）。"
        case .invalidResponse: "无法读取 AI 服务返回的数据。"
        }
    }
}

extension AIProfile {
    func completionURL() throws -> URL { try endpointURL(suffix: "/chat/completions") }

    func imageEditURL() throws -> URL { try endpointURL(suffix: "/images/edits") }

    func requestURL(for channel: AIChannel) throws -> URL {
        try channel == .imageEdit ? imageEditURL() : completionURL()
    }

    private func endpointURL(suffix: String) throws -> URL {
        guard !model.trimmed.isEmpty else { throw AIError.model }
        guard var parts = URLComponents(string: endpoint.trimmed), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else { throw AIError.endpoint }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix(suffix) { path += suffix }
        parts.percentEncodedPath = path
        guard let url = parts.url else { throw AIError.endpoint }
        return url
    }
}

enum AIKeychain {
    private static func query(_ channel: AIChannel, _ url: URL) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Fragment") + ".AI",
            kSecAttrAccount as String: "\(channel.rawValue):\(url.host?.lowercased() ?? ""):\(url.port ?? 443)"
        ]
    }

    static func read(_ channel: AIChannel, _ url: URL) throws -> String? {
        var request = query(channel, url)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw AIError.keychain(status) }
        return (value as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func write(_ value: String, channel: AIChannel, url: URL) throws {
        var request = query(channel, url)
        if value.isEmpty {
            let status = SecItemDelete(request as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AIError.keychain(status) }
            return
        }
        let data = Data(value.utf8)
        let update = SecItemUpdate(request as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw AIError.keychain(update) }
        request[kSecValueData as String] = data
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(request as CFDictionary, nil)
        guard status == errSecSuccess else { throw AIError.keychain(status) }
    }
}

struct AIRequest: Identifiable, Sendable {
    let id = UUID()
    let action: AIAction
    let title: String
    let checksTranscript: Bool
    let url: URL
    let model: String
    let system: String
    let summary: String
    let image: Data?
    let body: Data

    init(action: AIAction, profile: AIProfile, prompt: String, input: [String: Any], image: Data? = nil,
         feature: PromptFeature? = nil) throws {
        self.action = action
        title = feature?.title ?? action.title
        checksTranscript = feature?.kind == .transcriptRepair
        url = try profile.completionURL()
        model = profile.model.trimmed
        let contract: String
        if checksTranscript { contract = "\n\n" + TranscriptCorrection.outputContract }
        else if action == .refinement { contract = "\n\n" + RefinementPlan.outputContract }
        else { contract = "" }
        system = DefaultPrompts.materialRule + "\n\n" + prompt + contract
        self.image = image
        let inputData = try JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        summary = input.isEmpty ? "" : String(decoding: inputData, as: UTF8.self)
        let content: Any
        if let image {
            var items: [[String: Any]] = [["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString()]]]
            if !summary.isEmpty { items.append(["type": "text", "text": summary]) }
            content = items
        } else {
            content = summary
        }
        let messages: [[String: Any]] = [
            ["role": "system", "content": system],
            ["role": "user", "content": content]
        ]
        var payload: [String: Any] = ["model": model, "messages": messages]
        if action == .refinement || checksTranscript { payload["response_format"] = ["type": "json_object"] }
        body = try JSONSerialization.data(withJSONObject: payload,
                                          options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    static func refinement(profile: AIProfile, prompt: PromptSelection, style: RefinementStyle, image: Data,
                           feature: PromptFeature? = nil) throws -> Self {
        let controls: [[String: Any]] = RefinementOperation.allCases.map { operation in
            ["operation": operation.rawValue, "min": operation.limits.lowerBound,
             "max": operation.limits.upperBound, "scope": operation.scope]
        }
        return try Self(action: .refinement, profile: profile, prompt: prompt.text,
                        input: ["风格": style.title, "风格方向": style.direction, "可用操作": controls],
                        image: image, feature: feature)
    }

    func preview(includeImageEncoding: Bool) -> String {
        var json = String(decoding: body, as: UTF8.self)
        if let image, !includeImageEncoding {
            json = json.replacingOccurrences(of: image.base64EncodedString(), with: "[JPEG · \(image.count) 字节]")
        }
        return """
        POST \(url.absoluteString)
        Content-Type: application/json
        Authorization: Bearer ••••••••

        \(json)
        """
    }

    func send() async throws -> String {
        guard let key = try AIKeychain.read(action.channel, url), !key.isEmpty else { throw AIError.key }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw AIError.response(http.statusCode) }
        let envelope = try? JSONDecoder().decode(AIResponse.self, from: data)
        guard let envelope else { throw AIError.invalidResponse }
        guard let result = envelope.choices.first?.message.content?.trimmed, !result.isEmpty else { throw AIError.emptyResult }
        return result
    }
}

private struct AIResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable { var content: String? }
        var message: Message
    }
    var choices: [Choice]
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct AIReviewSheet: View {
    let request: AIRequest
    var applyTitle = "应用"
    var onApply: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var result: String?
    @State private var transcriptIssues: [TranscriptCorrection.Issue] = []
    @State private var failure: String?
    @State private var running: Task<Void, Never>?
    @State private var showEncoding = false

    var body: some View {
        NavigationStack {
            Form {
                Section("发送对象") {
                    LabeledContent("服务", value: request.url.host ?? "")
                    LabeledContent("模型", value: request.model)
                }
                Section("将发送的内容") {
                    if let bytes = request.image, let image = UIImage(data: bytes) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 220)
                    }
                    if !request.summary.isEmpty { Text(request.summary).textSelection(.enabled) }
                }
                DisclosureGroup("将使用的提示词") { Text(request.system).textSelection(.enabled) }
                DisclosureGroup("完整请求") {
                    if request.image != nil { Toggle("显示图片编码", isOn: $showEncoding) }
                    Text(request.preview(includeImageEncoding: showEncoding))
                        .font(.caption.monospaced()).textSelection(.enabled)
                }
                if let result {
                    Section("AI 建议") {
                        Text(result).textSelection(.enabled)
                        if let onApply { Button(applyTitle) { onApply(result); dismiss() } }
                    }
                    if !transcriptIssues.isEmpty {
                        Section("请核对原文疑点") {
                            ForEach(Array(transcriptIssues.enumerated()), id: \.offset) { _, issue in
                                LabeledContent(issue.original, value: issue.reason)
                            }
                        }
                    }
                } else if running != nil {
                    ProgressView("等待 AI 回复")
                    Button("取消请求", role: .cancel) { running?.cancel(); running = nil }
                } else {
                    if let failure { Text(failure).foregroundStyle(.red) }
                    Button(failure == nil ? "发送给 AI" : "重试", action: send)
                }
            }
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onDisappear { running?.cancel() }
        }
    }

    private func send() {
        failure = nil
        running = Task {
            do {
                let text = try await request.send()
                guard !Task.isCancelled else { return }
                if request.checksTranscript {
                    guard let correction = TranscriptCorrection.parse(text) else { throw AIError.invalidResponse }
                    result = correction.correctedText
                    transcriptIssues = correction.issues
                } else {
                    result = text
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
            if !Task.isCancelled { running = nil }
        }
    }
}
