import Cocoa
import ApplicationServices

guard CommandLine.arguments.count >= 2 else {
    print("用法: swift write-test.swift \"要填入的文字\"")
    exit(1)
}

let text = CommandLine.arguments[1]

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
    print("❌ 没找到正在运行的微信")
    exit(1)
}

let app = AXUIElementCreateApplication(wechat.processIdentifier)

func get(_ element: AXUIElement, _ attribute: CFString) -> CFTypeRef? {
    var value: CFTypeRef?

    guard AXUIElementCopyAttributeValue(
        element,
        attribute,
        &value
    ) == .success else {
        return nil
    }

    return value
}

func stringValue(_ element: AXUIElement, _ attribute: CFString) -> String {
    guard let value = get(element, attribute) else {
        return ""
    }

    return String(describing: value)
}

var writableAreas: [AXUIElement] = []
var visited = 0

func scan(_ element: AXUIElement, depth: Int = 0) {
    guard depth < 20, visited < 5000 else {
        return
    }

    visited += 1

    let role = stringValue(element, kAXRoleAttribute as CFString)

    if role == "AXTextArea" {
        var settable = DarwinBoolean(false)

        let result = AXUIElementIsAttributeSettable(
            element,
            kAXValueAttribute as CFString,
            &settable
        )

        if result == .success && settable.boolValue {
            writableAreas.append(element)
        }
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

guard !writableAreas.isEmpty else {
    print("❌ 没找到可写的微信输入框")
    exit(1)
}

if writableAreas.count > 1 {
    print("⚠️ 找到了多个可写输入框，为安全起见不写入：")

    for area in writableAreas {
        let title = stringValue(area, kAXTitleAttribute as CFString)
        print("  TITLE: \(title)")
    }

    exit(1)
}

let input = writableAreas[0]
let title = stringValue(input, kAXTitleAttribute as CFString)
let existing = stringValue(input, kAXValueAttribute as CFString)

print("✅ 找到微信输入框")
print("当前聊天: \(title.isEmpty ? "未知" : title)")

if !existing.isEmpty {
    print("⚠️ 输入框已经有内容，为避免覆盖草稿，停止")
    print("当前内容: \(existing)")
    exit(1)
}

let result = AXUIElementSetAttributeValue(
    input,
    kAXValueAttribute as CFString,
    text as CFString
)

if result == .success {
    print("✅ 已填入微信输入框")
    print("内容: \(text)")
    print("ℹ️ 没有发送")
} else {
    print("❌ 写入失败，AXError = \(result.rawValue)")
}
