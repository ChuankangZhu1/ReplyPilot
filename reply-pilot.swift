import Cocoa
import ApplicationServices
import Foundation

// ============================================================
// ReplyPilot v0.1
// Read WeChat -> OpenAI -> choose reply -> fill WeChat
// NEVER sends the message automatically.
// ============================================================

struct ChatMessage {
    let sender: String
    let text: String
}

struct Conversation {
    let chatName: String
    let messages: [ChatMessage]
    let inputElement: AXUIElement
}

// MARK: - Accessibility helpers

func axGet(_ element: AXUIElement, _ attr: CFString) -> CFTypeRef? {
    var value: CFTypeRef?

    let result = AXUIElementCopyAttributeValue(
        element,
        attr,
        &value
    )

    guard result == .success else {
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
    return NSWorkspace.shared.runningApplications.first {
        let name = ($0.localizedName ?? "").lowercased()
        let bundle = ($0.bundleIdentifier ?? "").lowercased()

        return name == "wechat"
            || name == "weixin"
            || name == "微信"
            || bundle.contains("xinwechat")
            || bundle.contains("wechat")
    }
}

// MARK: - Read current conversation

func readConversation(maxMessages: Int = 10) -> Conversation? {
    guard let wechat = findWeChat() else {
        print("❌ 没找到正在运行的微信")
        return nil
    }

    let app = AXUIElementCreateApplication(wechat.processIdentifier)

    guard let focusedRaw = axGet(
        app,
        kAXFocusedWindowAttribute as CFString
    ) else {
        print("❌ 找不到微信当前窗口")
        return nil
    }

    let focusedWindow = focusedRaw as! AXUIElement

    var inputCandidates: [(AXUIElement, String)] = []
    var rawTitles: [String] = []
    var visited = 0

    func scan(_ element: AXUIElement, depth: Int = 0) {
        guard depth < 25, visited < 8000 else {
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

        // Writable AXTextArea = likely WeChat message input box.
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
                inputCandidates.append((element, title))
            }
        }

        // Chat messages currently appear as AXUnknown TITLE values.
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

    scan(focusedWindow)

    guard inputCandidates.count == 1 else {
        if inputCandidates.isEmpty {
            print("❌ 没找到当前聊天输入框")
        } else {
            print("⚠️ 找到多个可写输入框，安全起见停止")
            for (_, title) in inputCandidates {
                print("   - \(title)")
            }
        }
        return nil
    }

    let input = inputCandidates[0].0
    let chatName = inputCandidates[0].1

    var messages: [ChatMessage] = []

    func normalizeMedia(_ raw: String) -> String {
        let lower = raw.lowercased()

        if lower.contains("photo") {
            return "[图片]"
        }

        if lower.contains("video") {
            return "[视频]"
        }

        if lower.contains("sticker") {
            return "[表情]"
        }

        if lower.contains("file") {
            return "[文件]"
        }

        if lower.contains("chat history") {
            return "[转发的聊天记录]"
        }

        if lower.contains("voice") {
            return "[语音]"
        }

        return "[媒体消息]"
    }

    for title in rawTitles {

        // ---------- My messages ----------

        if title.hasPrefix("Me:") {
            let raw = String(title.dropFirst(3))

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

        // ---------- Their text messages ----------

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

        // ---------- Their media messages ----------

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

    let recent = Array(messages.suffix(maxMessages))

    return Conversation(
        chatName: chatName,
        messages: recent,
        inputElement: input
    )
}

// MARK: - OpenAI

func generateReplies(
    chatName: String,
    messages: [ChatMessage]
) -> ([String], Int?, Int?)? {

    guard let apiKey = ProcessInfo.processInfo.environment[
        "OPENAI_API_KEY"
    ], !apiKey.isEmpty else {
        print("❌ 没有 OPENAI_API_KEY")
        print("请先在 Terminal 设置 API key")
        return nil
    }

    let model =
        ProcessInfo.processInfo.environment["OPENAI_MODEL"]
        ?? "gpt-5.6-luna"

    let conversationText = messages
        .map { "\($0.sender)：\($0.text)" }
        .joined(separator: "\n")

    let prompt = """
你是 ReplyPilot，一个私人聊天回复助手。

当前聊天对象：\(chatName)

下面是当前微信最近的聊天记录：

--- 聊天开始 ---
\(conversationText)
--- 聊天结束 ---

任务：
根据聊天上下文，帮“我”生成 3 个可以直接发送的中文回复。

要求：
- 必须像真人聊天，不要有 AI、客服或作文腔。
- 不要复述对方整句话。
- 不要编造聊天记录里不存在的事实。
- 不要擅自做重大承诺。
- 默认回复要短，适合微信。
- 如果对方明显需要安慰，要有情绪回应。
- 如果只是普通聊天，不要莫名其妙过度肉麻。
- 三条回复语气分别是：
  1. 最自然、最稳妥
  2. 更温柔一点
  3. 更轻松、有一点亲密感
- 只输出三行。
- 不要解释。
- 不要 Markdown。
- 严格使用下面格式：

1|||第一条回复
2|||第二条回复
3|||第三条回复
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
        "max_output_tokens": 300
    ]

    do {
        request.httpBody = try JSONSerialization.data(
            withJSONObject: body
        )
    } catch {
        print("❌ 请求编码失败：\(error)")
        return nil
    }

    print("")
    print("🤖 正在让 \(model) 生成回复…")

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

    _ = semaphore.wait(timeout: .now() + 50)

    if let error = responseError {
        print("❌ 网络请求失败：\(error.localizedDescription)")
        return nil
    }

    guard let data = responseData else {
        print("❌ OpenAI 没有返回数据")
        return nil
    }

    guard statusCode == 200 else {
        print("❌ OpenAI API 返回 HTTP \(statusCode ?? -1)")

        if let text = String(data: data, encoding: .utf8) {
            print(text)
        }

        return nil
    }

    guard
        let json = try? JSONSerialization.jsonObject(
            with: data
        ) as? [String: Any]
    else {
        print("❌ 无法解析 OpenAI 响应")
        return nil
    }

    var outputText = ""

    // Responses API output array.
    if let output = json["output"] as? [[String: Any]] {
        for item in output {
            if let content = item["content"] as? [[String: Any]] {
                for part in content {
                    if part["type"] as? String == "output_text",
                       let text = part["text"] as? String {
                        outputText += text
                    }
                }
            }
        }
    }

    // Future/alternate convenience field.
    if outputText.isEmpty,
       let text = json["output_text"] as? String {
        outputText = text
    }

    guard !outputText.isEmpty else {
        print("❌ 模型返回了空文本")
        return nil
    }

    var replies: [String] = []

    for rawLine in outputText
        .components(separatedBy: .newlines) {

        let line = rawLine
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if line.hasPrefix("1|||")
            || line.hasPrefix("2|||")
            || line.hasPrefix("3|||") {

            if let range = line.range(of: "|||") {
                let reply = String(
                    line[range.upperBound...]
                ).trimmingCharacters(
                    in: .whitespacesAndNewlines
                )

                if !reply.isEmpty {
                    replies.append(reply)
                }
            }
        }
    }

    guard replies.count == 3 else {
        print("❌ 没有解析到 3 条回复")
        print("")
        print("模型原始输出：")
        print(outputText)
        return nil
    }

    var inputTokens: Int?
    var outputTokens: Int?

    if let usage = json["usage"] as? [String: Any] {
        inputTokens = usage["input_tokens"] as? Int
        outputTokens = usage["output_tokens"] as? Int
    }

    return (replies, inputTokens, outputTokens)
}

// MARK: - Write to WeChat

func fillReply(
    expectedChat: String,
    text: String
) -> Bool {

    // Re-read right before writing.
    // This prevents writing into the wrong conversation
    // if the user switched chats while GPT was generating.

    guard let conversation = readConversation(
        maxMessages: 1
    ) else {
        return false
    }

    guard conversation.chatName == expectedChat else {
        print("⚠️ 当前聊天已经从 \(expectedChat) 切换到 \(conversation.chatName)")
        print("为防止发错人，已取消写入")
        return false
    }

    let input = conversation.inputElement

    let existing = axString(
        input,
        kAXValueAttribute as CFString
    )

    guard existing.isEmpty else {
        print("⚠️ 输入框已经有草稿，为防止覆盖，已取消")
        print("当前草稿：\(existing)")
        return false
    }

    let result = AXUIElementSetAttributeValue(
        input,
        kAXValueAttribute as CFString,
        text as CFString
    )

    guard result == .success else {
        print("❌ 写入失败，AXError = \(result.rawValue)")
        return false
    }

    return true
}

// MARK: - Main

guard AXIsProcessTrusted() else {
    print("❌ Terminal 没有辅助功能权限")
    exit(1)
}

guard let conversation = readConversation(
    maxMessages: 10
) else {
    exit(1)
}

guard !conversation.messages.isEmpty else {
    print("❌ 当前聊天没有读取到消息")
    exit(1)
}

print("")
print("╭──────────────────────────────╮")
print("│        ReplyPilot v0.1       │")
print("╰──────────────────────────────╯")
print("")
print("当前聊天：\(conversation.chatName)")
print("")
print("最近聊天：")
print("────────────────────────────────")

for message in conversation.messages {
    print("\(message.sender)：\(message.text)")
}

print("────────────────────────────────")

guard let result = generateReplies(
    chatName: conversation.chatName,
    messages: conversation.messages
) else {
    exit(1)
}

let replies = result.0

print("")
print("候选回复：")
print("")
print("[1] \(replies[0])")
print("")
print("[2] \(replies[1])")
print("")
print("[3] \(replies[2])")
print("")

if let inputTokens = result.1,
   let outputTokens = result.2 {
    print("Token：输入 \(inputTokens) / 输出 \(outputTokens)")
    print("")
}

print("输入 1 / 2 / 3 选择")
print("输入 q 取消")
print("")
print("> ", terminator: "")

guard let choice = readLine()?
    .trimmingCharacters(in: .whitespacesAndNewlines)
else {
    exit(0)
}

if choice.lowercased() == "q" {
    print("已取消")
    exit(0)
}

guard let index = Int(choice),
      index >= 1,
      index <= 3 else {
    print("❌ 无效选择")
    exit(1)
}

let selected = replies[index - 1]

print("")
print("选择：\(selected)")
print("")

if fillReply(
    expectedChat: conversation.chatName,
    text: selected
) {
    print("✅ 已填入微信「\(conversation.chatName)」输入框")
    print("🛑 没有发送，请你确认后手动发送")
} else {
    exit(1)
}
