import Cocoa
import ApplicationServices
import Foundation

// ============================================================
// ReplyPilot Watcher v0.3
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

var autoContact: String? = nil

if let index = args.firstIndex(of: "--auto"),
   index + 1 < args.count {
    autoContact = args[index + 1]
}

if args.contains("--auto") && autoContact == nil {
    print("❌ 用法：swift reply-watch.swift --auto 联系人")
    exit(2)
}

let autoSend = autoContact != nil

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

// MARK: - GPT

func generateReplies(
    chatName: String,
    messages: [ChatMessage]
) -> ([String], Int?, Int?)? {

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

    let conversationText = messages.map {
        "\($0.sender)：\($0.text)"
    }.joined(separator: "\n")

    let prompt = """
你是 ReplyPilot，一个私人微信回复助手。

当前聊天对象：\(chatName)

最近聊天：
--- 
\(conversationText)
---

请根据上下文生成 3 条“我”现在可以直接回复的中文消息。

要求：
- 像真实微信聊天，不要作文腔、客服腔、AI腔。
- 默认短一点。
- 不要复述对方的话。
- 不要编造上下文中没有发生的事情。
- 除非聊天记录明确表明回复延迟，否则禁止说“刚看到”“才看到”“刚忙完”等。
- 必须直接承接对方最新一条消息，不要重新问已经被上下文回答过的问题。
- 对“没事”“okk”“哈哈”“嗯”等短消息，优先自然短回，不要强行展开新话题。
- 不要擅自承诺重要事项。
- 对方需要安慰时要有情绪回应。
- 普通聊天不要突然过度肉麻。
- 先理解“对方最新一句”在整个上下文里的真正含义。
- 最新消息的语义优先级最高，但必须结合前面的聊天理解。
- 不要为了继续聊天而强行提问。
- 如果一句很短的话就足够，不要扩写成长句。
- 不要重新打招呼，除非对方确实刚开始一段新对话。
- 不要说“刚看到”“刚忙完”“才看到”等上下文没有提供的信息。
- 不要无缘无故问“最近好吗”“今天怎么样”等泛化问题。
- 对“没事 / 嗯 / 哈哈 / ok / good / ojbk”等短消息，要自然承接，不要强行开启新话题。
- 先判断这条消息是否真的需要回复。
- 不要为了完成任务而强行回复。
- “嗯 / 哈哈 / ok / good / 晚安”等不能机械地 SKIP，必须结合上下文判断。
- 如果正常真人此刻不回复也完全自然，则只输出 SKIP。
- 如果对方问“你在干嘛”“你在哪”“吃了吗”等涉及用户现实状态的问题，而聊天记录没有答案，禁止编造事实；用不声称未知事实的自然回复，例如“咋啦”“怎么啦”。
- BEST = 你判断此刻最自然、最符合上下文、最适合直接发送的一条。
- ALT1 和 ALT2 = 两个也合理但风格略有不同的备选。
- BEST 不需要最热情，只需要最合适。
- 可以自然使用常见中文、英文缩写和 emoji，但不要刻意使用。
- 不要输出解释。

如果无需回复，严格只输出：
SKIP

如果需要回复，严格只输出：
BEST|||最佳回复
ALT1|||备选回复一
ALT2|||备选回复二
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
        "max_output_tokens": 250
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

        return (
            ["__REPLYPILOT_SKIP__"],
            inputTokens,
            outputTokens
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

    return (
        replies,
        inputTokens,
        outputTokens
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
print("╭──────────────────────────────╮")
print("│    ReplyPilot Watcher v0.3   │")
print("╰──────────────────────────────╯")
print("")

if let contact = autoContact {
    print("模式：🔥 AUTO")
    print("自动发送白名单：\\(contact)")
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

        // Never answer ourselves.
        if latest.sender == "我" {
            lastHandledFingerprint = fp
            return
        }

        // v0.2 doesn't understand images/voice/etc.
        if latest.text.hasPrefix("[") {
            print("")
            print("📎 \(conversation.chatName)：\(latest.text)")
            print("暂不自动处理媒体消息")
            lastHandledFingerprint = fp
            return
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

        if let allowedContact = autoContact {

            print("")

            if conversation.chatName != allowedContact {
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
