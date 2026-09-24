import Cocoa
import ApplicationServices
import Foundation

// ============================================================
// ReplyPilot Watcher v0.4.0-dev
//
// Default:
//   New incoming message -> GPT -> print 3 candidates
//
// With --fill:
//   New incoming message -> GPT -> print 3 candidates
//   -> fill candidate #1 into WeChat
//   -> NEVER sends automatically
//
// Ctrl+C stops immediately.
// ============================================================

let args = Array(CommandLine.arguments.dropFirst())

let autoFill = args.contains("--fill")
let autoSend = args.contains("--auto")

func loadAutoWhitelist() -> Set<String> {
    let url = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent(".replypilot")
        .appendingPathComponent("whitelist.txt")

    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
        return []
    }

    return Set(
        text.components(separatedBy: .newlines)
            .map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter {
                !$0.isEmpty && !$0.hasPrefix("#")
            }
    )
}

let autoWhitelist = loadAutoWhitelist()

// MARK: - WeChat native emoji

let weChatEmojiCodes: Set<String> = [
    "[微笑]", "[撇嘴]", "[色]", "[发呆]", "[得意]", "[流泪]", "[害羞]", "[闭嘴]",
    "[睡]", "[大哭]", "[尴尬]", "[发怒]", "[调皮]", "[呲牙]", "[惊讶]", "[难过]",
    "[囧]", "[抓狂]", "[吐]", "[偷笑]", "[愉快]", "[白眼]", "[傲慢]", "[困]",
    "[惊恐]", "[憨笑]", "[悠闲]", "[咒骂]", "[疑问]", "[嘘]", "[晕]", "[衰]",
    "[骷髅]", "[敲打]", "[再见]", "[擦汗]", "[抠鼻]", "[鼓掌]", "[坏笑]", "[右哼哼]",
    "[鄙视]", "[委屈]", "[快哭了]", "[阴险]", "[亲亲]", "[可怜]", "[笑脸]", "[生病]",
    "[脸红]", "[破涕为笑]", "[恐惧]", "[失望]", "[无语]", "[嘿哈]", "[捂脸]", "[奸笑]",
    "[机智]", "[皱眉]", "[耶]", "[吃瓜]", "[加油]", "[汗]", "[天啊]", "[Emm]",
    "[社会社会]", "[旺柴]", "[好的]", "[打脸]", "[哇]", "[翻白眼]", "[666]", "[让我看看]",
    "[叹气]", "[苦涩]", "[裂开]", "[嘴唇]", "[爱心]", "[心碎]", "[拥抱]", "[强]",
    "[弱]", "[握手]", "[胜利]", "[抱拳]", "[勾引]", "[拳头]", "[OK]", "[合十]",
    "[啤酒]", "[咖啡]", "[蛋糕]", "[玫瑰]", "[凋谢]", "[菜刀]", "[炸弹]", "[便便]",
    "[月亮]", "[太阳]", "[庆祝]", "[礼物]", "[红包]", "[福]", "[烟花]", "[猪头]",
    "[跳跳]", "[发抖]", "[转圈]"
]

// Keep the model prompt compact to limit token overhead.
// The full set above is used locally for output validation.
let recommendedWeChatEmojiCodes: [String] = [
    "[微笑]", "[发呆]", "[流泪]", "[害羞]", "[呲牙]", "[偷笑]", "[愉快]", "[白眼]",
    "[疑问]", "[捂脸]", "[奸笑]", "[机智]", "[吃瓜]", "[旺柴]", "[好的]", "[打脸]",
    "[哇]", "[翻白眼]", "[666]", "[让我看看]", "[叹气]", "[苦涩]", "[裂开]"
]

let unsupportedMediaPlaceholders: Set<String> = [
    "[图片]",
    "[视频]",
    "[语音]",
    "[文件]",
    "[转发的聊天记录]",
    "[媒体消息]"
]

func bracketTokens(in text: String) -> [String] {
    guard let regex = try? NSRegularExpression(
        pattern: #"\[[^\]\n]{1,20}\]"#
    ) else {
        return []
    }

    let nsText = text as NSString
    let range = NSRange(
        location: 0,
        length: nsText.length
    )

    return regex.matches(
        in: text,
        range: range
    ).map {
        nsText.substring(with: $0.range)
    }
}

func validateGeneratedReply(_ text: String) -> Bool {
    for token in bracketTokens(in: text) {
        guard weChatEmojiCodes.contains(token) else {
            return false
        }
    }

    return true
}

if autoSend && autoWhitelist.isEmpty {
    print("❌ AUTO 白名单为空：~/.replypilot/whitelist.txt")
    exit(2)
}

struct ChatMessage: Equatable {
    let sender: String
    let text: String
}

struct Conversation {
    let chatName: String
    let messages: [ChatMessage]
    let inputElement: AXUIElement
}

// MARK: - Accessibility

func axGet(_ element: AXUIElement, _ attr: CFString) -> CFTypeRef? {
    var value: CFTypeRef?

    guard AXUIElementCopyAttributeValue(
        element,
        attr,
        &value
    ) == .success else {
        return nil
    }

    return value
}

func axString(_ element: AXUIElement, _ attr: CFString) -> String {
    guard let value = axGet(element, attr) else {
        return ""
    }

    return String(describing: value)
}

func findWeChat() -> NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first {
        let name = ($0.localizedName ?? "").lowercased()
        let bundle = ($0.bundleIdentifier ?? "").lowercased()

        return name == "wechat"
            || name == "weixin"
            || name == "微信"
            || bundle.contains("xinwechat")
            || bundle.contains("wechat")
    }
}

// MARK: - Read WeChat

func readConversation(maxMessages: Int = 12) -> Conversation? {
    guard let wechat = findWeChat() else {
        return nil
    }

    let app = AXUIElementCreateApplication(
        wechat.processIdentifier
    )

    guard let windows = axGet(
        app,
        kAXWindowsAttribute as CFString
    ) as? [AXUIElement] else {
        return nil
    }

    var inputCandidates: [(AXUIElement, String)] = []
    var rawTitles: [String] = []
    var visited = 0

    func scan(_ element: AXUIElement, depth: Int = 0) {
        guard depth < 25, visited < 10000 else {
            return
        }

        visited += 1

        let role = axString(
            element,
            kAXRoleAttribute as CFString
        )

        let title = axString(
            element,
            kAXTitleAttribute as CFString
        )

        // WeChat's real message input:
        // AXTextArea + writable AXValue + chat title.
        if role == "AXTextArea" {
            var writable = DarwinBoolean(false)

            let result = AXUIElementIsAttributeSettable(
                element,
                kAXValueAttribute as CFString,
                &writable
            )

            if result == .success,
               writable.boolValue,
               !title.isEmpty {
                inputCandidates.append(
                    (element, title)
                )
            }
        }

        // Chat rows are exposed as AXUnknown + TITLE.
        if role == "AXUnknown", !title.isEmpty {
            rawTitles.append(title)
        }

        if let children = axGet(
            element,
            kAXChildrenAttribute as CFString
        ) as? [AXUIElement] {
            for child in children {
                scan(child, depth: depth + 1)
            }
        }
    }

    for window in windows {
        scan(window)
    }

    guard inputCandidates.count == 1 else {
        return nil
    }

    let input = inputCandidates[0].0
    let chatName = inputCandidates[0].1

    func normalizeMedia(_ raw: String) -> String {
        let s = raw.lowercased()

        if s.contains("photo") {
            return "[图片]"
        }

        if s.contains("video") {
            return "[视频]"
        }

        if s.contains("sticker") {
            return "[表情]"
        }

        if s.contains("voice") {
            return "[语音]"
        }

        if s.contains("file") {
            return "[文件]"
        }

        if s.contains("chat history") {
            return "[转发的聊天记录]"
        }

        return "[媒体消息]"
    }

    var messages: [ChatMessage] = []

    for title in rawTitles {

        // My text: Me:Said:xxx
        if title.hasPrefix("Me:Said:") {
            let text = String(
                title.dropFirst("Me:Said:".count)
            )

            if !text.isEmpty {
                messages.append(
                    ChatMessage(
                        sender: "我",
                        text: text
                    )
                )
            }

            continue
        }

        // My other messages: Me:xxx / Me:Sent aPhoto
        if title.hasPrefix("Me:") {
            let raw = String(
                title.dropFirst(3)
            )

            if raw.hasPrefix("Sent a") {
                messages.append(
                    ChatMessage(
                        sender: "我",
                        text: normalizeMedia(raw)
                    )
                )
            } else if !raw.isEmpty {
                messages.append(
                    ChatMessage(
                        sender: "我",
                        text: raw
                    )
                )
            }

            continue
        }

        // Other person's text.
        let saidPrefix = chatName + "Said:"

        if title.hasPrefix(saidPrefix) {
            let text = String(
                title.dropFirst(saidPrefix.count)
            )

            if !text.isEmpty {
                messages.append(
                    ChatMessage(
                        sender: chatName,
                        text: text
                    )
                )
            }

            continue
        }

        // Other person's media.
        let mediaPrefix = chatName + ":Sent a"

        if title.hasPrefix(mediaPrefix) {
            let raw = String(
                title.dropFirst(chatName.count + 1)
            )

            messages.append(
                ChatMessage(
                    sender: chatName,
                    text: normalizeMedia(raw)
                )
            )

            continue
        }
    }

    return Conversation(
        chatName: chatName,
        messages: Array(messages.suffix(maxMessages)),
        inputElement: input
    )
}

func fingerprint(_ conversation: Conversation) -> String {
    let body = conversation.messages.map {
        "\($0.sender)\u{1F}\($0.text)"
    }.joined(separator: "\u{1E}")

    return conversation.chatName + "\u{1D}" + body
}

// MARK: - AI / Decision Provider

enum ReplyDecisionAction {
    case ignore
    case generate
    case review

    var displayName: String {
        switch self {
        case .ignore:
            return "IGNORE"
        case .generate:
            return "REPLY"
        case .review:
            return "REVIEW"
        }
    }
}

struct ReplyDecision {
    let action: ReplyDecisionAction
    let reason: String?
    let engine: String
    let confidence: Double?

    init(
        action: ReplyDecisionAction,
        reason: String? = nil,
        engine: String = "RuleBased",
        confidence: Double? = nil
    ) {
        self.action = action
        self.reason = reason
        self.engine = engine
        self.confidence = confidence
    }
}

protocol DecisionProvider {
    func decide(
        chatName: String,
        messages: [ChatMessage]
    ) -> ReplyDecision
}

// Deterministic rules always run first.
// These are intentionally conservative and do not call any model.
struct RuleBasedDecisionProvider: DecisionProvider {
    func decide(
        chatName: String,
        messages: [ChatMessage]
    ) -> ReplyDecision {

        guard let latest = messages.last else {
            return ReplyDecision(
                action: .ignore,
                reason: "没有可处理的消息"
            )
        }

        // Never answer ourselves.
        if latest.sender == "我" {
            return ReplyDecision(
                action: .ignore
            )
        }

        // Only true media placeholders are held for review.
        // Built-in WeChat emoji aliases such as [发呆] / [捂脸]
        // continue through the normal decision pipeline.
        if unsupportedMediaPlaceholders.contains(latest.text) {
            return ReplyDecision(
                action: .review,
                reason: "暂不自动处理媒体消息"
            )
        }

        // A normal incoming text is eligible for model routing.
        return ReplyDecision(
            action: .generate
        )
    }
}

struct JevDecisionProvider: DecisionProvider {
    let apiKey: String

    func decide(
        chatName: String,
        messages: [ChatMessage]
    ) -> ReplyDecision {

        let model =
            ProcessInfo.processInfo.environment["JEV_MODEL"]
            ?? "jev-latest"

        let minConfidence =
            Double(
                ProcessInfo.processInfo.environment[
                    "JEV_MIN_CONFIDENCE"
                ] ?? ""
            )
            ?? 0.65

        let recentMessages = Array(messages.suffix(6)).map {
            [
                "sender": $0.sender,
                "text": $0.text
            ]
        }

        let state: [String: Any] = [
            "application": "ReplyPilot",
            "channel": "WeChat",
            "chat_name": chatName,
            "recent_messages": recentMessages
        ]

        let actionQuestion: [String: Any] = [
            "type": "choice",
            "instructions":
                "Decide what ReplyPilot should do with the latest incoming WeChat message, using the recent conversation for context.",
            "criteria": [
                "ignore":
                    "No reply is naturally needed now. Examples include conversation-closing acknowledgements, laughter, low-content reactions, or messages where silence is normal.",
                "reply":
                    "A short natural reply would be useful or expected now. Examples include a direct question, request, new information that merits acknowledgement, or an active back-and-forth conversation.",
                "review":
                    "Do not automate this reply. Human review is preferable because the message is sensitive, high-stakes, ambiguous in a consequential way, asks for money or credentials, could create a significant commitment, or otherwise should not be handled automatically."
            ]
        ]

        let body: [String: Any] = [
            "model": model,
            "state": state,
            "questions": [
                "action": actionQuestion
            ]
        ]

        guard let url = URL(
            string: "https://api.typesafe.ai/v1/systemone"
        ) else {
            return ReplyDecision(
                action: .generate,
                reason: "Jev URL 无效，已回退",
                engine: "RuleBased fallback"
            )
        }

        guard let requestBody = try? JSONSerialization.data(
            withJSONObject: body
        ) else {
            return ReplyDecision(
                action: .generate,
                reason: "Jev 请求无法编码，已回退",
                engine: "RuleBased fallback"
            )
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8

        request.setValue(
            "application/json",
            forHTTPHeaderField: "Content-Type"
        )

        request.setValue(
            "Bearer \(apiKey)",
            forHTTPHeaderField: "Authorization"
        )

        request.httpBody = requestBody

        let semaphore = DispatchSemaphore(value: 0)

        var responseData: Data?
        var responseError: Error?
        var statusCode: Int?

        let task = URLSession.shared.dataTask(with: request) {
            data,
            response,
            error in

            responseData = data
            responseError = error

            if let http = response as? HTTPURLResponse {
                statusCode = http.statusCode
            }

            semaphore.signal()
        }

        task.resume()

        let waitResult = semaphore.wait(
            timeout: .now() + 10
        )

        if waitResult == .timedOut {
            task.cancel()

            print("⚠️ Jev 超时，回退到原有 GPT 判断")

            return ReplyDecision(
                action: .generate,
                reason: "Jev timeout",
                engine: "RuleBased fallback"
            )
        }

        if let error = responseError {
            print(
                "⚠️ Jev 请求失败：\(error.localizedDescription)，"
                + "回退到原有 GPT 判断"
            )

            return ReplyDecision(
                action: .generate,
                reason: "Jev request failed",
                engine: "RuleBased fallback"
            )
        }

        guard statusCode == 200,
              let data = responseData
        else {
            print(
                "⚠️ Jev HTTP \(statusCode ?? -1)，"
                + "回退到原有 GPT 判断"
            )

            return ReplyDecision(
                action: .generate,
                reason: "Jev HTTP error",
                engine: "RuleBased fallback"
            )
        }

        guard
            let json = try? JSONSerialization.jsonObject(
                with: data
            ) as? [String: Any],
            let answers =
                json["answers"] as? [String: Any],
            let actionAnswer =
                answers["action"] as? [String: Any],
            let choice =
                actionAnswer["choice"] as? String,
            let confidence =
                actionAnswer["confidence"] as? Double
        else {
            print("⚠️ Jev 返回无法解析，回退到原有 GPT 判断")

            return ReplyDecision(
                action: .generate,
                reason: "Jev parse failed",
                engine: "RuleBased fallback"
            )
        }

        if confidence < minConfidence {
            return ReplyDecision(
                action: .review,
                reason:
                    "Jev 置信度低于阈值 "
                    + String(format: "%.2f", minConfidence),
                engine: "Jev",
                confidence: confidence
            )
        }

        switch choice.lowercased() {

        case "ignore":
            return ReplyDecision(
                action: .ignore,
                reason: "Jev 判断当前无需回复",
                engine: "Jev",
                confidence: confidence
            )

        case "reply":
            return ReplyDecision(
                action: .generate,
                reason: nil,
                engine: "Jev",
                confidence: confidence
            )

        case "review":
            return ReplyDecision(
                action: .review,
                reason: "Jev 建议人工确认",
                engine: "Jev",
                confidence: confidence
            )

        default:
            print(
                "⚠️ Jev 返回未知 choice：\(choice)，"
                + "回退到原有 GPT 判断"
            )

            return ReplyDecision(
                action: .generate,
                reason: "Unknown Jev choice",
                engine: "RuleBased fallback"
            )
        }
    }
}

// Hybrid routing:
// 1. deterministic rules handle self/media;
// 2. normal incoming text goes to Jev when configured;
// 3. Jev failures fall back to the old GPT-side SKIP/REPLY logic.
struct HybridDecisionProvider: DecisionProvider {
    let rules: RuleBasedDecisionProvider
    let jev: JevDecisionProvider?

    func decide(
        chatName: String,
        messages: [ChatMessage]
    ) -> ReplyDecision {

        let ruleDecision = rules.decide(
            chatName: chatName,
            messages: messages
        )

        guard ruleDecision.action == .generate else {
            return ruleDecision
        }

        guard let jev = jev else {
            return ReplyDecision(
                action: .generate,
                engine: "RuleBased"
            )
        }

        return jev.decide(
            chatName: chatName,
            messages: messages
        )
    }
}

let configuredJevProvider: JevDecisionProvider? = {
    guard
        let apiKey =
            ProcessInfo.processInfo.environment["JEV_API_KEY"],
        !apiKey.isEmpty
    else {
        return nil
    }

    return JevDecisionProvider(apiKey: apiKey)
}()

let decisionProvider: DecisionProvider =
    HybridDecisionProvider(
        rules: RuleBasedDecisionProvider(),
        jev: configuredJevProvider
    )


// MARK: - AI / Language Provider

struct ReplyGenerationResult {
    let replies: [String]
    let inputTokens: Int?
    let outputTokens: Int?
}

protocol LanguageProvider {
    func generateReplies(
        chatName: String,
        messages: [ChatMessage]
    ) -> ReplyGenerationResult?
}

struct OpenAILanguageProvider: LanguageProvider {
    func generateReplies(
        chatName: String,
        messages: [ChatMessage]
    ) -> ReplyGenerationResult? {

        guard let apiKey =
            ProcessInfo.processInfo.environment["OPENAI_API_KEY"],
            !apiKey.isEmpty
        else {
            print("❌ OPENAI_API_KEY 不存在")
            return nil
        }

        let model =
            ProcessInfo.processInfo.environment["OPENAI_MODEL"]
            ?? "gpt-5.6-luna"

        let modelMessages = Array(messages.suffix(6))

        let conversationText = modelMessages.map {
            "\($0.sender)：\($0.text)"
        }.joined(separator: "\n")

        let prompt = """
    你是私人微信回复助手。根据最近聊天判断现在是否需要回复。

    规则：
    - 重点承接最新一句，同时参考上下文。
    - 像真人微信：简短、自然、不作文、不客服。
    - 不编造用户现实状态、经历、位置或承诺。
    - 不要说“刚看到”“刚忙完”等未提供的事实。
    - 不强行提问或开启新话题。
    - 嗯、哈哈、ok、good、好的等短消息，如果不回复也自然，可以 SKIP。
    - 回复可以是普通文字、Unicode emoji，或微信原生表情代码。
    - 微信原生表情只使用下方提供的代码；不要自己创造新的 [表情名]。
    - 表情不是必需的；没有明显合适的就正常回复文字。
    - BEST 是此刻最适合直接发送的回复；ALT1/ALT2 是合理备选。

    只能输出以下两种格式之一：

    SKIP

    或：

    BEST|||最佳回复
    ALT1|||备选1
    ALT2|||备选2

    当前聊天：\(chatName)

    可用的常用微信原生表情：
    \(recommendedWeChatEmojiCodes.joined(separator: " "))

    最近消息：
    \(conversationText)
    """

        guard let url = URL(
            string: "https://api.openai.com/v1/responses"
        ) else {
            return nil
        }

        var request = URLRequest(url: url)

        request.httpMethod = "POST"
        request.timeoutInterval = 45

        request.setValue(
            "application/json",
            forHTTPHeaderField: "Content-Type"
        )

        request.setValue(
            "Bearer \(apiKey)",
            forHTTPHeaderField: "Authorization"
        )

        let body: [String: Any] = [
            "model": model,
            "input": prompt,
            "reasoning": [
                "effort": "none"
            ],
            "text": [
                "verbosity": "low"
            ],
            "max_output_tokens": 120
        ]

        guard let requestBody = try? JSONSerialization.data(
            withJSONObject: body
        ) else {
            return nil
        }

        request.httpBody = requestBody

        let semaphore = DispatchSemaphore(value: 0)

        var responseData: Data?
        var responseError: Error?
        var statusCode: Int?

        URLSession.shared.dataTask(with: request) {
            data,
            response,
            error in

            responseData = data
            responseError = error

            if let http = response as? HTTPURLResponse {
                statusCode = http.statusCode
            }

            semaphore.signal()
        }.resume()

        _ = semaphore.wait(
            timeout: .now() + 50
        )

        if let error = responseError {
            print("❌ GPT 请求失败：\(error.localizedDescription)")
            return nil
        }

        guard let data = responseData else {
            print("❌ GPT 没有返回数据")
            return nil
        }

        guard statusCode == 200 else {
            print("❌ OpenAI HTTP \(statusCode ?? -1)")

            if let text = String(
                data: data,
                encoding: .utf8
            ) {
                print(text)
            }

            return nil
        }

        guard let json =
            try? JSONSerialization.jsonObject(
                with: data
            ) as? [String: Any]
        else {
            print("❌ GPT 返回无法解析")
            return nil
        }

        var outputText = ""

        if let output =
            json["output"] as? [[String: Any]] {

            for item in output {
                guard let content =
                    item["content"] as? [[String: Any]]
                else {
                    continue
                }

                for part in content {
                    if part["type"] as? String == "output_text",
                       let text = part["text"] as? String {
                        outputText += text
                    }
                }
            }
        }

        guard !outputText.isEmpty else {
            print("❌ GPT 返回空文本")
            return nil
        }

        let normalizedOutput = outputText
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if normalizedOutput.uppercased() == "SKIP" {
            var inputTokens: Int?
            var outputTokens: Int?

            if let usage = json["usage"] as? [String: Any] {
                inputTokens = usage["input_tokens"] as? Int
                outputTokens = usage["output_tokens"] as? Int
            }

            return ReplyGenerationResult(
                replies: ["__REPLYPILOT_SKIP__"],
                inputTokens: inputTokens,
                outputTokens: outputTokens
            )
        }

        var replies: [String] = []

        for raw in outputText.components(
            separatedBy: .newlines
        ) {
            let line = raw.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            guard line.hasPrefix("BEST|||")
                || line.hasPrefix("ALT1|||")
                || line.hasPrefix("ALT2|||")
            else {
                continue
            }

            guard let range = line.range(of: "|||") else {
                continue
            }

            let reply = String(
                line[range.upperBound...]
            ).trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            if !reply.isEmpty {
                guard validateGeneratedReply(reply) else {
                    let invalid = bracketTokens(in: reply)
                        .filter { !weChatEmojiCodes.contains($0) }

                    print(
                        "⚠️ GPT 生成了未知方括号代码："
                        + invalid.joined(separator: ", ")
                    )
                    print("为避免 AUTO 误发普通文字，本次回复取消")
                    return nil
                }

                replies.append(reply)
            }
        }

        guard replies.count == 3 else {
            print("❌ 没解析到 3 条候选")
            print(outputText)
            return nil
        }

        var inputTokens: Int?
        var outputTokens: Int?

        if let usage =
            json["usage"] as? [String: Any] {

            inputTokens =
                usage["input_tokens"] as? Int

            outputTokens =
                usage["output_tokens"] as? Int
        }

        return ReplyGenerationResult(
            replies: replies,
            inputTokens: inputTokens,
            outputTokens: outputTokens
        )
    }

}

let languageProvider = OpenAILanguageProvider()

// Compatibility wrapper:
// Keep the watcher code unchanged while v0.4 moves AI behind a provider.
func generateReplies(
    chatName: String,
    messages: [ChatMessage]
) -> ([String], Int?, Int?)? {
    guard let result = languageProvider.generateReplies(
        chatName: chatName,
        messages: messages
    ) else {
        return nil
    }

    return (
        result.replies,
        result.inputTokens,
        result.outputTokens
    )
}


// MARK: - Fill candidate

func fillIfSafe(
    expectedChat: String,
    expectedFingerprint: String? = nil,
    text: String
) -> Bool {

    guard let current = readConversation(
        maxMessages: 12
    ) else {
        print("⚠️ 写入前无法重新确认微信")
        return false
    }

    guard current.chatName == expectedChat else {
        print("⚠️ 你已经切换聊天，取消填入")
        return false
    }

    if let expectedFingerprint = expectedFingerprint {
        guard fingerprint(current) == expectedFingerprint else {
            print("⚠️ GPT 生成期间聊天发生变化，取消本次回复")
            return false
        }
    }

    let existing = axString(
        current.inputElement,
        kAXValueAttribute as CFString
    )

    guard existing.isEmpty else {
        print("⚠️ 输入框已有内容，不覆盖你的草稿")
        return false
    }

    let result = AXUIElementSetAttributeValue(
        current.inputElement,
        kAXValueAttribute as CFString,
        text as CFString
    )

    return result == .success
}

// MARK: - Auto send

func sendFilledReplyIfSafe(
    expectedChat: String,
    expectedFingerprint: String,
    expectedText: String
) -> Bool {

    guard let wechat = findWeChat() else {
        print("⚠️ 找不到微信进程")
        return false
    }

    guard let current = readConversation(
        maxMessages: 12
    ) else {
        print("⚠️ 发送前无法读取微信")
        return false
    }

    guard current.chatName == expectedChat else {
        print("⚠️ 发送前聊天已切换，取消")
        return false
    }

    guard fingerprint(current) == expectedFingerprint else {
        print("⚠️ 发送前出现了新的聊天内容，取消")
        return false
    }

    let draft = axString(
        current.inputElement,
        kAXValueAttribute as CFString
    )

    guard draft == expectedText else {
        print("⚠️ 输入框内容被修改，取消自动发送")
        return false
    }

    // Give the input field focus.
    _ = AXUIElementSetAttributeValue(
        current.inputElement,
        kAXFocusedAttribute as CFString,
        kCFBooleanTrue
    )

    Thread.sleep(forTimeInterval: 0.15)

    // One final safety check after focusing.
    guard let finalCheck = readConversation(
        maxMessages: 12
    ) else {
        print("⚠️ 最终检查失败，取消发送")
        return false
    }

    guard finalCheck.chatName == expectedChat,
          fingerprint(finalCheck) == expectedFingerprint
    else {
        print("⚠️ 最终检查发现聊天发生变化，取消发送")
        return false
    }

    let finalDraft = axString(
        finalCheck.inputElement,
        kAXValueAttribute as CFString
    )

    guard finalDraft == expectedText else {
        print("⚠️ 最终检查发现草稿被修改，取消发送")
        return false
    }

    // Return key = macOS virtual keycode 36.
    guard
        let source = CGEventSource(stateID: .hidSystemState),
        let keyDown = CGEvent(
            keyboardEventSource: source,
            virtualKey: 36,
            keyDown: true
        ),
        let keyUp = CGEvent(
            keyboardEventSource: source,
            virtualKey: 36,
            keyDown: false
        )
    else {
        print("⚠️ 无法创建发送按键事件")
        return false
    }

    keyDown.postToPid(wechat.processIdentifier)
    keyUp.postToPid(wechat.processIdentifier)

    return true
}

// MARK: - Main watcher

guard AXIsProcessTrusted() else {
    print("❌ Terminal 没有辅助功能权限")
    exit(1)
}

guard ProcessInfo.processInfo.environment[
    "OPENAI_API_KEY"
] != nil else {
    print("❌ OPENAI_API_KEY 不存在")
    exit(1)
}

print("")

let appTitle = "ReplyPilot Watcher v0.4.2-dev"
let bannerWidth = max(38, appTitle.count + 8)
let bannerPadding = bannerWidth - appTitle.count
let leftPadding = bannerPadding / 2
let rightPadding = bannerPadding - leftPadding

print("╭" + String(repeating: "─", count: bannerWidth) + "╮")
print(
    "│"
    + String(repeating: " ", count: leftPadding)
    + appTitle
    + String(repeating: " ", count: rightPadding)
    + "│"
)
print("╰" + String(repeating: "─", count: bannerWidth) + "╯")
print("")

if autoSend {
    print("模式：🔥 AUTO")
    print("自动发送白名单：\(autoWhitelist.sorted().joined(separator: ", "))")
} else if autoFill {
    print("模式：辅助 + 自动填入 BEST")
} else {
    print("模式：只生成候选")
}

if autoSend {
    print("⚠️ 白名单联系人将真正自动发送")
} else {
    print("不会自动发送。")
}
if configuredJevProvider != nil {
    let jevModel =
        ProcessInfo.processInfo.environment["JEV_MODEL"]
        ?? "jev-latest"

    let threshold =
        ProcessInfo.processInfo.environment["JEV_MIN_CONFIDENCE"]
        ?? "0.65"

    print("决策引擎：Jev + RuleBased fallback")
    print("Jev 模型：\(jevModel) · 最低置信度：\(threshold)")
} else {
    print("决策引擎：RuleBased（JEV_API_KEY 未设置）")
}

print("语言引擎：OpenAI")
print(
    "微信原生表情：已启用 · 内置 "
    + "\(weChatEmojiCodes.count) 个代码"
)
print("Ctrl+C 随时停止。")
print("")

var currentChat: String?
var lastObservedFingerprint: String?
var lastHandledFingerprint: String?

var pendingFingerprint: String?
var pendingSince: Date?

let pollInterval: TimeInterval = 0.8
let settleTime: TimeInterval = 1.2

while true {

    autoreleasepool {

        guard let conversation = readConversation(
            maxMessages: 12
        ) else {
            Thread.sleep(
                forTimeInterval: pollInterval
            )
            return
        }

        let fp = fingerprint(conversation)

        // First observation / switching conversation:
        // establish baseline, DO NOT reply to old messages.
        if currentChat != conversation.chatName {
            currentChat = conversation.chatName
            lastObservedFingerprint = fp
            lastHandledFingerprint = fp
            pendingFingerprint = nil
            pendingSince = nil

            print("👀 当前聊天：\(conversation.chatName)")
            return
        }

        guard !conversation.messages.isEmpty else {
            return
        }

        // UI changed: start/restart settle timer.
        if fp != lastObservedFingerprint {
            lastObservedFingerprint = fp
            pendingFingerprint = fp
            pendingSince = Date()
            return
        }

        guard
            let pending = pendingFingerprint,
            let since = pendingSince,
            pending == fp,
            Date().timeIntervalSince(since) >= settleTime
        else {
            return
        }

        pendingFingerprint = nil
        pendingSince = nil

        // Already handled this exact state.
        guard fp != lastHandledFingerprint else {
            return
        }

        let latest = conversation.messages.last!

        let decision = decisionProvider.decide(
            chatName: conversation.chatName,
            messages: conversation.messages
        )

        if decision.engine == "Jev" {
            let confidenceText = decision.confidence.map {
                String(format: "%.2f", $0)
            } ?? "?"

            print("")
            print(
                "🧭 Jev：\(decision.action.displayName)"
                + " · confidence \(confidenceText)"
            )
        }

        switch decision.action {

        case .ignore:
            if decision.engine == "Jev",
               let reason = decision.reason,
               !reason.isEmpty {
                print("⏭️ \(reason)")
            }

            lastHandledFingerprint = fp
            return

        case .review:
            print("")

            if unsupportedMediaPlaceholders.contains(latest.text) {
                print("📎 \(conversation.chatName)：\(latest.text)")
            } else {
                print("🟡 需要人工确认 · \(conversation.chatName)")
                print("\(latest.text)")
            }

            if let reason = decision.reason,
               !reason.isEmpty {
                print(reason)
            }

            lastHandledFingerprint = fp
            return

        case .generate:
            break
        }

        print("")
        print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        print("💬 新消息 · \(conversation.chatName)")
        print("\(latest.text)")
        print("")
        print("🤖 生成回复中…")

        guard let generated = generateReplies(
            chatName: conversation.chatName,
            messages: conversation.messages
        ) else {
            lastHandledFingerprint = fp
            return
        }

        let replies = generated.0

        if replies.count == 1,
           replies[0] == "__REPLYPILOT_SKIP__" {

            print("")
            print("⏭️ SKIP：这条消息暂时不需要回复")

            if let i = generated.1,
               let o = generated.2 {
                print("Token：\(i) in / \(o) out")
            }

            print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
            lastHandledFingerprint = fp
            return
        }

        print("")
        print("[1] ⭐ BEST  \(replies[0])")
        print("[2] ALT1    \(replies[1])")
        print("[3] ALT2    \(replies[2])")

        if let i = generated.1,
           let o = generated.2 {
            print("Token：\(i) in / \(o) out")
        }

        if autoSend {

            print("")

            if !autoWhitelist.contains(conversation.chatName) {
                print("🔒 不在 AUTO 白名单，不发送")
            } else {

                print("🔥 AUTO：准备发送 BEST")

                if fillIfSafe(
                    expectedChat: conversation.chatName,
                    expectedFingerprint: fp,
                    text: replies[0]
                ) {

                    print("✍️ BEST 已填入")

                    Thread.sleep(forTimeInterval: 0.25)

                    if sendFilledReplyIfSafe(
                        expectedChat: conversation.chatName,
                        expectedFingerprint: fp,
                        expectedText: replies[0]
                    ) {
                        print("📤 已自动发送")
                    } else {
                        print("🛑 自动发送已取消")
                    }

                } else {
                    print("🛑 自动填入已取消")
                }
            }

        } else if autoFill {

            print("")

            if fillIfSafe(
                expectedChat: conversation.chatName,
                expectedFingerprint: fp,
                text: replies[0]
            ) {
                print("✍️ BEST 已填入微信")
                print("🛑 没有发送")
            } else {
                print("ℹ️ 未自动填入")
            }

        } else {

            print("")
            print("选择 1 / 2 / 3 填入微信")
            print("输入 q 跳过")

            if let choice = readLine()?
                .trimmingCharacters(in: .whitespacesAndNewlines) {

                if choice.lowercased() == "q" {
                    print("⏭️ 已跳过")

                } else if let index = Int(choice),
                          index >= 1,
                          index <= 3 {

                    let selected = replies[index - 1]

                    if fillIfSafe(
                        expectedChat: conversation.chatName,
                        expectedFingerprint: fp,
                        text: selected
                    ) {
                        print("✍️ 候选 #\(index) 已填入微信")
                        print("🛑 没有发送")
                    } else {
                        print("ℹ️ 未填入")
                    }

                } else {
                    print("⚠️ 无效选择，已跳过")
                }
            }
        }

        print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")

        lastHandledFingerprint = fp
    }

    Thread.sleep(
        forTimeInterval: pollInterval
    )
}
