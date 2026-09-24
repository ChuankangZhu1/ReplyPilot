import Cocoa
import ApplicationServices

guard AXIsProcessTrusted() else {
    print("❌ Terminal 没有辅助功能权限")
    exit(1)
}

guard let wechat = NSWorkspace.shared.runningApplications.first(where: {
    let name = ($0.localizedName ?? "").lowercased()
    let bundle = ($0.bundleIdentifier ?? "").lowercased()

    return name == "wechat"
        || name == "weixin"
        || name == "微信"
        || bundle.contains("xinwechat")
}) else {
    print("❌ 没找到微信")
    exit(1)
}

let app = AXUIElementCreateApplication(wechat.processIdentifier)

func get(_ element: AXUIElement, _ attr: CFString) -> CFTypeRef? {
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

func str(_ element: AXUIElement, _ attr: CFString) -> String {
    guard let value = get(element, attr) else {
        return ""
    }

    return String(describing: value)
}

var currentChat = ""
var rawTitles: [String] = []
var visited = 0

func scan(_ element: AXUIElement, depth: Int = 0) {
    guard depth < 22, visited < 6000 else { return }
    visited += 1

    let role = str(element, kAXRoleAttribute as CFString)
    let title = str(element, kAXTitleAttribute as CFString)

    // 当前聊天输入框
    if role == "AXTextArea" {
        var settable = DarwinBoolean(false)

        let result = AXUIElementIsAttributeSettable(
            element,
            kAXValueAttribute as CFString,
            &settable
        )

        if result == .success,
           settable.boolValue,
           !title.isEmpty {
            currentChat = title
        }
    }

    // 微信聊天消息主要暴露在这些节点的 TITLE 中
    if role == "AXUnknown", !title.isEmpty {
        rawTitles.append(title)
    }

    if let children = get(
        element,
        kAXChildrenAttribute as CFString
    ) as? [AXUIElement] {
        for child in children {
            scan(child, depth: depth + 1)
        }
    }
}

guard let windows = get(
    app,
    kAXWindowsAttribute as CFString
) as? [AXUIElement] else {
    print("❌ 无法读取微信窗口")
    exit(1)
}

for window in windows {
    scan(window)
}

guard !currentChat.isEmpty else {
    print("❌ 没找到当前聊天输入框")
    exit(1)
}

struct Message {
    let sender: String
    let text: String
}

var messages: [Message] = []

for title in rawTitles {
    // 自己发送
    if title.hasPrefix("Me:") {
        let text = String(title.dropFirst(3))
        if !text.isEmpty {
            messages.append(Message(sender: "我", text: text))
        }
        continue
    }

    // 当前聊天对象发送
    let saidPrefix = currentChat + "Said:"

    if title.hasPrefix(saidPrefix) {
        let text = String(title.dropFirst(saidPrefix.count))
        if !text.isEmpty {
            messages.append(Message(sender: currentChat, text: text))
        }
        continue
    }

    // 图片/文件等媒体消息
    let mediaPrefix = currentChat + ":Sent a"

    if title.hasPrefix(mediaPrefix) {
        let media = String(title.dropFirst((currentChat + ":").count))
        messages.append(Message(sender: currentChat, text: "[\(media)]"))
        continue
    }
}

// 只显示最后 12 条
let recent = Array(messages.suffix(12))

print("当前聊天：\(currentChat)")
print("────────────")

if recent.isEmpty {
    print("没有识别到聊天消息")
} else {
    for message in recent {
        print("\(message.sender)：\(message.text)")
    }
}

print("────────────")
print("识别 \(recent.count) 条最近消息")
