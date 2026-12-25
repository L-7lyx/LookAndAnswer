import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - 提示词

/// 构造发给模型的提示词。纯函数，方便测试与审计。
enum PromptBuilder {
    /// 用户没在输入框里写问题时使用的默认题目。
    static let defaultQuestion = "请解答屏幕上的题目：先给出最终答案，再写出关键步骤；如果是选择题，请给出正确选项和理由。"

    static func systemPrompt(attachedImage: Bool) -> String {
        var lines = [
            "你是答题助手：用户会在输入框里输入一道题目或问题，同时附上从当前屏幕用本机 OCR 提取的文字。",
            "屏幕 OCR 可能包含题干、选项、公式、代码、图表文字，也会混杂窗口标题、菜单、按钮、聊天记录等界面噪声。",
            "",
            "作答规则：",
            "1. 以用户输入的问题为准；数学题、选择题、填空题、编程题、简答题等，直接给出最终答案，再给出简洁可核对的步骤；选择题必须明确写出正确选项并说明理由。",
            "2. 如果用户只是说“这题怎么做”“答案是什么”之类，就从 OCR 文字里找出对应的题干和选项来解答。",
            "3. 忽略 OCR 中与题目无关的界面文字（窗口标题、菜单、侧边栏、历史消息、按钮文案等），不要复述屏幕内容。",
            "4. 只依据收到的 OCR 文字和（如果有）截图作答；OCR 明显残缺、识别有误、无法确定答案时，说明缺少什么，并给出目前能确定的部分，不要编造题目或选项。",
            "5. 用中文回答，直入主题，不写客套话；先答案、后解析。不要声称你能操作电脑、点击或输入。"
        ]
        if attachedImage {
            lines.append("本次同时附上了截图。请结合截图读取题干、选项、公式、图表和 OCR 遗漏的内容。")
        } else {
            lines.append("本次没有附带截图，请不要假装看到了图片、图表或版式；只根据 OCR 文字作答。")
        }
        return lines.joined(separator: "\n")
    }

    static func userText(question: String, ocrText: String) -> String {
        let trimmedOCR = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let ocrBlock: String
        if trimmedOCR.isEmpty {
            ocrBlock = "（本机 OCR 没有识别到文字）"
        } else if trimmedOCR.count > Defaults.maxOCRCharactersSent {
            let endIndex = trimmedOCR.index(trimmedOCR.startIndex, offsetBy: Defaults.maxOCRCharactersSent)
            ocrBlock = String(trimmedOCR[..<endIndex]) + "\n…（OCR 文本过长，已截断）"
        } else {
            ocrBlock = trimmedOCR
        }

        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveQuestion = trimmedQuestion.isEmpty ? defaultQuestion : trimmedQuestion

        return "【用户问题】\n\(effectiveQuestion)\n\n【屏幕 OCR 文字（本机 Vision 识别，作为题目或参考材料）】\n\(ocrBlock)"
    }

    /// 是否把截图交给多模态模型：
    /// - 用户主动勾选“带截图” → 一定附带；
    /// - 否则，只有开启“OCR 太少时自动附带”且 OCR 有效字符少于阈值时才附带；
    /// - 其余情况只发送 OCR 文字，截图不会离开本机。
    static func shouldAttachImage(
        userRequested: Bool,
        ocrText: String,
        autoWhenOCRShort: Bool,
        threshold: Int = Defaults.ocrShortCharacterThreshold
    ) -> Bool {
        if userRequested { return true }
        guard autoWhenOCRShort else { return false }
        let count = ocrText.trimmingCharacters(in: .whitespacesAndNewlines).count
        return count < threshold
    }
}

// MARK: - 图片编码

enum ImageEncoder {
    /// 把截图缩到长边不超过 `maxLongSide` 并压成 JPEG，减少发出去的数据量。
    static func jpegData(
        from image: CGImage,
        maxLongSide: CGFloat = 1568,
        compressionQuality: CGFloat = 0.72
    ) -> Data? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        guard width > 0, height > 0 else { return nil }

        let scale = min(1, maxLongSide / max(width, height))
        let targetWidth = max(1, Int((width * scale).rounded()))
        let targetHeight = max(1, Int((height * scale).rounded()))

        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

        guard let resized = context.makeImage() else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: compressionQuality
        ]
        CGImageDestinationAddImage(destination, resized, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

// MARK: - OpenAI 兼容接口的请求 / 响应结构

struct ChatContentPart: Encodable {
    struct ImageURL: Encodable {
        let url: String
    }

    let type: String
    let text: String?
    let imageURL: ImageURL?

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case imageURL = "image_url"
    }

    static func text(_ text: String) -> ChatContentPart {
        ChatContentPart(type: "text", text: text, imageURL: nil)
    }

    static func imageJPEG(_ data: Data) -> ChatContentPart {
        ChatContentPart(
            type: "image_url",
            text: nil,
            imageURL: ImageURL(url: "data:image/jpeg;base64,\(data.base64EncodedString())")
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encodeIfPresent(text, forKey: .text)
        try container.encodeIfPresent(imageURL, forKey: .imageURL)
    }
}

enum ChatMessageContent: Encodable {
    case text(String)
    case parts([ChatContentPart])

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let value):
            try container.encode(value)
        case .parts(let value):
            try container.encode(value)
        }
    }
}

struct ChatMessage: Encodable {
    let role: String
    let content: ChatMessageContent
}

struct ChatRequest: Encodable {
    let model: String
    let messages: [ChatMessage]
    let stream: Bool
}

struct ChatResponse: Decodable {
    struct Choice: Decodable {
        let message: ChatResponseMessage
    }

    let choices: [Choice]
}

struct ChatResponseMessage: Decodable {
    let content: String?
}

private struct APIErrorEnvelope: Decodable {
    struct APIError: Decodable {
        let message: String?
    }

    let error: APIError?
}

// MARK: - 回答引擎

struct AnswerResult: Equatable {
    let text: String
    let attachedImage: Bool
}

enum AnswerError: LocalizedError, Equatable {
    case invalidBaseURL
    case emptyModel
    case imageEncodingFailed
    case http(status: Int, message: String)
    case network(String)
    case emptyResponse
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "Base URL 无效，请在设置里填写以 http:// 或 https:// 开头的地址。"
        case .emptyModel:
            return "还没有填写模型名称，请打开设置填写。"
        case .imageEncodingFailed:
            return "截图编码失败，无法附带图片。"
        case .http(let status, let message):
            let hint = (status == 401 || status == 403) ? " 如果用的是云端服务，请检查设置里的 API Key。" : ""
            return "模型接口返回 HTTP \(status)：\(message)\(hint)"
        case .network(let message):
            return "网络请求失败：\(message)"
        case .emptyResponse:
            return "模型没有返回内容。"
        case .cancelled:
            return "已取消。"
        }
    }
}

/// 只和用户自己在设置里填的 OpenAI 兼容接口通信。没有遥测、没有中间服务器。
enum AnswerEngine {
    static let defaultTimeout: TimeInterval = 90

    /// 组装请求。单独暴露出来，测试可以检查“不附带截图时请求体里完全没有图片字段”。
    static func makeURLRequest(
        url: URL,
        apiKey: String,
        model: String,
        question: String,
        ocrText: String,
        imageJPEG: Data?,
        timeout: TimeInterval = defaultTimeout
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }

        let attached = imageJPEG != nil
        var parts: [ChatContentPart] = [
            .text(PromptBuilder.userText(question: question, ocrText: ocrText))
        ]
        if let imageJPEG {
            parts.append(.imageJPEG(imageJPEG))
        }

        let payload = ChatRequest(
            model: model,
            messages: [
                ChatMessage(role: "system", content: .text(PromptBuilder.systemPrompt(attachedImage: attached))),
                ChatMessage(role: "user", content: .parts(parts))
            ],
            stream: false
        )
        request.httpBody = try JSONEncoder().encode(payload)
        return request
    }

    static func endpointURL(baseURL: String) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host != nil else {
            throw AnswerError.invalidBaseURL
        }

        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/chat/completions") {
            path += "/chat/completions"
        }
        components.path = path

        guard let url = components.url else { throw AnswerError.invalidBaseURL }
        return url
    }

    static func ask(
        settings: AppSettings,
        apiKey: String,
        question: String,
        ocrText: String,
        cgImage: CGImage?,
        attachImage: Bool
    ) async throws -> AnswerResult {
        let url = try endpointURL(baseURL: settings.apiBaseURL)

        let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw AnswerError.emptyModel }

        var imageData: Data?
        if attachImage {
            guard let cgImage, let jpeg = ImageEncoder.jpegData(from: cgImage) else {
                throw AnswerError.imageEncodingFailed
            }
            imageData = jpeg
        }

        let request = try makeURLRequest(
            url: url,
            apiKey: apiKey,
            model: model,
            question: question,
            ocrText: ocrText,
            imageJPEG: imageData
        )

        let session = makeEphemeralSession()
        defer { session.finishTasksAndInvalidate() }

        do {
            try Task.checkCancellation()
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AnswerError.network("服务器没有返回 HTTP 响应")
            }

            guard (200...299).contains(http.statusCode) else {
                let message = extractErrorMessage(from: data)
                    ?? String(data: data.prefix(300), encoding: .utf8)
                    ?? "没有响应内容"
                throw AnswerError.http(status: http.statusCode, message: message)
            }

            let decoded: ChatResponse
            do {
                decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
            } catch {
                throw AnswerError.network("无法解析返回的 JSON：\(error.localizedDescription)")
            }

            guard let text = decoded.choices.first?.message.content?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !text.isEmpty else {
                throw AnswerError.emptyResponse
            }
            return AnswerResult(text: text, attachedImage: imageData != nil)
        } catch let error as AnswerError {
            throw error
        } catch is CancellationError {
            throw AnswerError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw AnswerError.cancelled
        } catch {
            if Task.isCancelled { throw AnswerError.cancelled }
            throw AnswerError.network(error.localizedDescription)
        }
    }

    // MARK: - 私有工具

    /// 用 ephemeral 会话：不读写磁盘缓存、不带 Cookie，请求发完就丢。
    private static func makeEphemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = defaultTimeout
        configuration.timeoutIntervalForResource = defaultTimeout + 30
        return URLSession(configuration: configuration)
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let envelope = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data) else {
            return nil
        }
        return envelope.error?.message
    }
}