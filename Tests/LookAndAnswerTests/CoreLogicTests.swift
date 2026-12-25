import Testing
import Foundation
import CoreGraphics
import CoreText
import AppKit
@testable import LookAndAnswer

// 说明：这台机器只装了 Command Line Tools，没有 XCTest.framework，
// 所以测试用 Swift 6 自带的 Swift Testing（`import Testing`），`swift test` 直接可跑。

@Suite("暂停策略 PausePolicy")
struct PausePolicyTests {
    @Test("Zoom 在前台时暂停")
    func zoomInFrontmostPauses() {
        let decision = AppSettings.default.pausePolicy.evaluate(
            frontmostBundleID: "us.zoom.xos",
            runningBundleIDs: ["com.apple.finder"]
        )
        #expect(decision == .pause(reason: "us.zoom.xos 在前台"))
    }

    @Test("密码管理器在前台时暂停")
    func passwordManagerInFrontmostPauses() {
        let decision = AppSettings.default.pausePolicy.evaluate(
            frontmostBundleID: "com.1password.1password",
            runningBundleIDs: ["com.apple.finder"]
        )
        #expect(decision == .pause(reason: "com.1password.1password 在前台"))
    }

    @Test("屏幕共享在运行就暂停，即使前台是普通应用")
    func screenSharingRunningPausesEvenIfFrontmostIsAllowed() {
        let decision = AppSettings.default.pausePolicy.evaluate(
            frontmostBundleID: "com.apple.finder",
            runningBundleIDs: ["com.apple.finder", "com.apple.ScreenSharing"]
        )
        #expect(decision == .pause(reason: "com.apple.ScreenSharing 正在运行"))
    }

    @Test("普通应用允许")
    func normalAppIsAllowed() {
        let decision = AppSettings.default.pausePolicy.evaluate(
            frontmostBundleID: "com.apple.finder",
            runningBundleIDs: ["com.apple.finder", "com.lookandanswer.app"]
        )
        #expect(decision == .allow)
    }

    @Test("Bundle ID 比较不区分大小写")
    func bundleIDComparisonIsCaseInsensitive() {
        let policy = PausePolicy(
            pauseWhenFrontmost: ["US.ZOOM.XOS"],
            pauseWhenRunning: [],
            whitelistOnly: false,
            allowList: []
        )
        #expect(
            policy.evaluate(frontmostBundleID: "us.zoom.xos", runningBundleIDs: [])
                == .pause(reason: "us.zoom.xos 在前台")
        )
    }

    @Test("白名单模式下，不在白名单的前台应用会暂停")
    func whitelistModePausesUnlistedApp() {
        var settings = AppSettings.default
        settings.whitelistOnly = true
        settings.allowList = ["com.apple.Safari"]

        let policy = settings.pausePolicy
        #expect(
            policy.evaluate(frontmostBundleID: "com.apple.finder", runningBundleIDs: [])
                == .pause(reason: "com.apple.finder 不在白名单中")
        )
        #expect(policy.evaluate(frontmostBundleID: "com.apple.Safari", runningBundleIDs: []) == .allow)
    }

    @Test("黑名单优先于白名单")
    func blackListWinsOverWhitelist() {
        var settings = AppSettings.default
        settings.whitelistOnly = true
        settings.allowList = ["us.zoom.xos"]

        #expect(
            settings.pausePolicy.evaluate(frontmostBundleID: "us.zoom.xos", runningBundleIDs: [])
                == .pause(reason: "us.zoom.xos 在前台")
        )
    }

    @Test("拿不到前台应用时不会崩，默认允许")
    func missingFrontmostAppAllows() {
        #expect(
            AppSettings.default.pausePolicy.evaluate(frontmostBundleID: nil, runningBundleIDs: [])
                == .allow
        )
    }
}

@Suite("设置读写 SettingsStore")
struct SettingsStoreTests {
    private func makeStore() -> (store: SettingsStore, defaults: UserDefaults, suiteName: String) {
        let suiteName = "LookAndAnswerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (SettingsStore(defaults: defaults), defaults, suiteName)
    }

    @Test("什么都没存时返回默认设置")
    func loadReturnsDefaultsWhenNothingStored() {
        let (store, defaults, suiteName) = makeStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        #expect(store.load() == AppSettings.default)
    }

    @Test("解析名单：去空行、去注释、转小写、去重")
    func parseBundleListTrimsCommentsAndDeduplicates() {
        let text = """
        # 密码管理器
        com.1password.1password

          com.bitwarden.desktop
        COM.1PASSWORD.1PASSWORD
        # us.zoom.xos
        """
        #expect(
            SettingsStore.parseBundleList(text)
                == ["com.1password.1password", "com.bitwarden.desktop"]
        )
    }

    @Test("显式保存空名单后，读回来仍然是空，而不是默认名单")
    func explicitlyEmptyListStaysEmpty() {
        let (store, defaults, suiteName) = makeStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var settings = AppSettings.default
        settings.pauseWhenFrontmost = []
        settings.pauseWhenRunning = []
        store.save(settings)

        let loaded = store.load()
        #expect(loaded.pauseWhenFrontmost.isEmpty)
        #expect(loaded.pauseWhenRunning.isEmpty)
    }

    @Test("保存后再读取，设置保持一致")
    func saveAndLoadRoundTrip() {
        let (store, defaults, suiteName) = makeStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var settings = AppSettings.default
        settings.apiBaseURL = "http://127.0.0.1:11434/v1"
        settings.model = "qwen-vl"
        settings.whitelistOnly = true
        settings.allowList = ["com.apple.safari"]
        settings.autoAttachImageWhenOCRShort = false
        settings.hideFromScreenCapture = false
        store.save(settings)

        #expect(store.load() == settings)
    }

    @Test("对屏幕共享隐身默认开启；关闭后能读回，并映射为 NSWindow.sharingType")
    func stealthSettingMapsToWindowSharingType() {
        let (store, defaults, suiteName) = makeStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AppSettings.default.hideFromScreenCapture)
        #expect(AppSettings.default.windowSharingType == .none)

        var settings = AppSettings.default
        settings.hideFromScreenCapture = false
        #expect(settings.windowSharingType == .readOnly)
        store.save(settings)

        let loaded = store.load()
        #expect(loaded.hideFromScreenCapture == false)
        #expect(loaded.windowSharingType == .readOnly)
    }

    @Test("保存会发出设置变更通知")
    func savePostsChangeNotification() async {
        let (store, defaults, suiteName) = makeStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        await confirmation("settingsDidChange") { confirm in
            let token = NotificationCenter.default.addObserver(
                forName: .lookAndAnswerSettingsDidChange,
                object: store,
                queue: nil
            ) { _ in
                confirm()
            }
            defer { NotificationCenter.default.removeObserver(token) }
            store.save(.default)
        }
    }
}

@Suite("提示词 PromptBuilder")
struct PromptBuilderTests {
    @Test("用户主动勾选带截图 → 一定附带")
    func attachWhenUserRequests() {
        #expect(
            PromptBuilder.shouldAttachImage(
                userRequested: true,
                ocrText: String(repeating: "字", count: 500),
                autoWhenOCRShort: false
            )
        )
    }

    @Test("OCR 太短且开启自动附带 → 附带")
    func autoAttachWhenOCRIsShort() {
        #expect(
            PromptBuilder.shouldAttachImage(
                userRequested: false,
                ocrText: "只有几个字",
                autoWhenOCRShort: true,
                threshold: 24
            )
        )
    }

    @Test("OCR 达到阈值 → 不自动附带")
    func noAutoAttachWhenOCRLongEnough() {
        #expect(
            !PromptBuilder.shouldAttachImage(
                userRequested: false,
                ocrText: String(repeating: "字", count: 24),
                autoWhenOCRShort: true,
                threshold: 24
            )
        )
    }

    @Test("关闭自动附带且用户没勾选 → 绝不附带")
    func noAutoAttachWhenDisabledAndNotRequested() {
        #expect(
            !PromptBuilder.shouldAttachImage(
                userRequested: false,
                ocrText: "",
                autoWhenOCRShort: false,
                threshold: 24
            )
        )
    }

    @Test("系统提示词只在实际附带截图时提到截图")
    func systemPromptMentionsScreenshotOnlyWhenAttached() {
        let withImage = PromptBuilder.systemPrompt(attachedImage: true)
        let withoutImage = PromptBuilder.systemPrompt(attachedImage: false)
        #expect(withImage.contains("附上了截图"))
        #expect(withoutImage.contains("没有附带截图"))
        #expect(!withoutImage.contains("附上了截图"))
    }

    @Test("OCR 为空时使用占位符，问题为空时使用默认问题")
    func userTextUsesPlaceholderWhenOCRIsEmpty() {
        let text = PromptBuilder.userText(question: "  ", ocrText: " \n ")
        #expect(text.contains("（本机 OCR 没有识别到文字）"))
        #expect(text.contains(PromptBuilder.defaultQuestion))
    }

    @Test("超过上限的 OCR 文本会被截断")
    func userTextTruncatesOverlongOCR() {
        let longOCR = String(repeating: "a", count: Defaults.maxOCRCharactersSent + 500)
        let text = PromptBuilder.userText(question: "解释一下", ocrText: longOCR)
        #expect(text.contains("已截断"))
        #expect(!text.contains(longOCR))

        let expected = "【用户问题】\n解释一下\n\n【屏幕 OCR 文字（本机 Vision 识别，作为题目或参考材料）】\n"
            + String(repeating: "a", count: Defaults.maxOCRCharactersSent)
            + "\n…（OCR 文本过长，已截断）"
        #expect(text == expected)
    }

    @Test("系统提示词要求把输入当题目直接作答，默认问题也要求给出答案")
    func systemPromptAnswersUserQuestion() {
        let prompt = PromptBuilder.systemPrompt(attachedImage: false)
        #expect(prompt.contains("答题助手"))
        #expect(prompt.contains("最终答案"))
        #expect(prompt.contains("正确选项"))
        #expect(prompt.contains("忽略 OCR 中与题目无关的界面文字"))

        let text = PromptBuilder.userText(question: "第 3 题选什么？", ocrText: "3. 下列哪个是质数？A. 9 B. 15 C. 17 D. 21")
        // 用户问题在前，OCR 题干/材料在后
        let questionRange = text.range(of: "【用户问题】\n第 3 题选什么？")
        let ocrRange = text.range(of: "【屏幕 OCR 文字（本机 Vision 识别，作为题目或参考材料）】\n3. 下列哪个是质数？")
        #expect(questionRange != nil)
        #expect(ocrRange != nil)
        #expect(questionRange!.lowerBound < ocrRange!.lowerBound)

        let defaultText = PromptBuilder.userText(question: "", ocrText: "题干")
        #expect(defaultText.contains(PromptBuilder.defaultQuestion))
        #expect(PromptBuilder.defaultQuestion.contains("最终答案"))
        #expect(PromptBuilder.defaultQuestion.contains("正确选项"))
    }
}

@Suite("请求构造 AnswerEngine")
struct AnswerRequestTests {
    private let endpoint = URL(string: "https://example.com/v1/chat/completions")!

    private func bodyJSON(_ request: URLRequest) throws -> [String: Any] {
        let data = try #require(request.httpBody)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("Base URL 会自动补上 /chat/completions")
    func endpointURLAppendsChatCompletions() throws {
        #expect(
            try AnswerEngine.endpointURL(baseURL: "https://api.openai.com/v1/").absoluteString
                == "https://api.openai.com/v1/chat/completions"
        )
        #expect(
            try AnswerEngine.endpointURL(baseURL: "http://127.0.0.1:11434/v1").absoluteString
                == "http://127.0.0.1:11434/v1/chat/completions"
        )
        #expect(
            try AnswerEngine.endpointURL(baseURL: "https://example.com/v1/chat/completions").absoluteString
                == "https://example.com/v1/chat/completions"
        )
    }

    @Test("非法 Base URL 会被拒绝")
    func endpointURLRejectsInvalidValues() {
        #expect(throws: AnswerError.invalidBaseURL) {
            try AnswerEngine.endpointURL(baseURL: "ftp://example.com/v1")
        }
        #expect(throws: AnswerError.invalidBaseURL) {
            try AnswerEngine.endpointURL(baseURL: "not a url")
        }
        #expect(throws: AnswerError.invalidBaseURL) {
            try AnswerEngine.endpointURL(baseURL: "")
        }
    }

    @Test("不附带截图时，请求体里完全没有任何图片字段")
    func textOnlyRequestContainsNoImageAtAll() throws {
        let request = try AnswerEngine.makeURLRequest(
            url: endpoint,
            apiKey: "sk-test",
            model: "test-model",
            question: "这道题怎么做？",
            ocrText: "1 + 1 = ?",
            imageJPEG: nil
        )

        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")

        let bodyString = String(data: try #require(request.httpBody), encoding: .utf8) ?? ""
        #expect(!bodyString.contains("image_url"))
        #expect(!bodyString.contains("data:image"))
        #expect(!bodyString.contains("base64"))

        let json = try bodyJSON(request)
        #expect(json["model"] as? String == "test-model")
        #expect(json["stream"] as? Bool == false)

        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 2)
        #expect(messages[0]["role"] as? String == "system")
        #expect(messages[1]["role"] as? String == "user")

        let userContent = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(userContent.count == 1)
        #expect(userContent[0]["type"] as? String == "text")
        #expect(userContent[0]["image_url"] == nil)
    }

    @Test("附带截图时只多出一个 image_url 数据块")
    func imageRequestAddsExactlyOneDataURLPart() throws {
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let request = try AnswerEngine.makeURLRequest(
            url: endpoint,
            apiKey: "",
            model: "vision-model",
            question: "",
            ocrText: "",
            imageJPEG: fakeJPEG
        )

        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)

        let json = try bodyJSON(request)
        let messages = try #require(json["messages"] as? [[String: Any]])
        let userContent = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(userContent.count == 2)
        #expect(userContent[0]["type"] as? String == "text")
        #expect(userContent[1]["type"] as? String == "image_url")

        let imageURL = try #require(userContent[1]["image_url"] as? [String: Any])
        let url = try #require(imageURL["url"] as? String)
        #expect(url.hasPrefix("data:image/jpeg;base64,"))
        #expect(url.hasSuffix(fakeJPEG.base64EncodedString()))

        let system = try #require(messages[0]["content"] as? String)
        #expect(system.contains("附上了截图"))
    }
}

@Suite("OCR 阅读顺序")
struct OCRReadingOrderTests {
    typealias Line = TextRecognizer.Line

    @Test("先按行从上到下，同一行内从左到右")
    func arrangeReadingOrderSortsRowsTopToBottomAndLeftToRight() {
        let lines = [
            Line(text: "bottom", box: CGRect(x: 0.1, y: 0.10, width: 0.2, height: 0.05)),
            Line(text: "top-right", box: CGRect(x: 0.6, y: 0.80, width: 0.2, height: 0.05)),
            Line(text: "top-left", box: CGRect(x: 0.1, y: 0.82, width: 0.2, height: 0.05))
        ]
        let ordered = TextRecognizer.arrangeReadingOrder(lines).map(\.text)
        #expect(ordered == ["top-left", "top-right", "bottom"])
    }

    @Test("空输入返回空数组")
    func arrangeReadingOrderHandlesEmptyInput() {
        #expect(TextRecognizer.arrangeReadingOrder([]).isEmpty)
    }
}

@Suite("图片编码 ImageEncoder")
struct ImageEncoderTests {
    @Test("能生成合法的 JPEG 数据")
    func jpegEncodingProducesJPEGData() throws {
        let context = try #require(CGContext(
            data: nil,
            width: 8,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        let image = try #require(context.makeImage())

        let data = try #require(ImageEncoder.jpegData(from: image, maxLongSide: 4))
        #expect(Array(data.prefix(2)) == [0xFF, 0xD8])
        #expect(data.count > 20)
    }
}
@Suite("网络链路（需要本地 mock 服务）")
struct AnswerEngineNetworkTests {
    private func makeImage() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: 8,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        return try #require(context.makeImage())
    }

    @Test(
        "只发 OCR 文字时，服务端收到的请求里没有 image_url",
        .enabled(if: ProcessInfo.processInfo.environment["MOCK_OPENAI_URL"] != nil)
    )
    func textOnlyRequestAgainstMockServer() async throws {
        let base = try #require(ProcessInfo.processInfo.environment["MOCK_OPENAI_URL"])
        var settings = AppSettings.default
        settings.apiBaseURL = base
        settings.model = "mock-model"

        let result = try await AnswerEngine.ask(
            settings: settings,
            apiKey: "sk-mock",
            question: "测试问题",
            ocrText: "屏幕 OCR 内容",
            cgImage: try makeImage(),
            attachImage: false
        )

        #expect(result.attachedImage == false)
        #expect(result.text == "IMG=no AUTH=Bearer sk-mock MODEL=mock-model PATH=/v1/chat/completions")
    }

    @Test(
        "附带截图时，服务端收到一个 image_url",
        .enabled(if: ProcessInfo.processInfo.environment["MOCK_OPENAI_URL"] != nil)
    )
    func imageRequestAgainstMockServer() async throws {
        let base = try #require(ProcessInfo.processInfo.environment["MOCK_OPENAI_URL"])
        var settings = AppSettings.default
        settings.apiBaseURL = base
        settings.model = "mock-model"

        let result = try await AnswerEngine.ask(
            settings: settings,
            apiKey: "sk-mock",
            question: "这张图是什么颜色？",
            ocrText: "",
            cgImage: try makeImage(),
            attachImage: true
        )

        #expect(result.attachedImage == true)
        #expect(result.text == "IMG=yes AUTH=Bearer sk-mock MODEL=mock-model PATH=/v1/chat/completions")
    }
}


@Suite("本机 OCR（Apple Vision）")
struct TextRecognizerTests {
    @Test("能识别出渲染图片里的英文和数字")
    func recognizesRenderedText() async throws {
        let width = 960
        let height = 220
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica" as CFString, 56, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        ]
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: "Hello Screen 2026", attributes: attributes)
        )
        context.textPosition = CGPoint(x: 30, y: 85)
        CTLineDraw(line, context)

        let image = try #require(context.makeImage())
        let result = try await TextRecognizer.recognize(cgImage: image)

        #expect(result.text.contains("Hello"))
        #expect(result.text.contains("2026"))
        #expect(result.lineCount >= 1)
    }
}
