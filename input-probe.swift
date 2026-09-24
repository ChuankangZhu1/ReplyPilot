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

func get(_ e: AXUIElement, _ attr: CFString) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, attr, &value) == .success else {
        return nil
    }
    return value
}

func str(_ e: AXUIElement, _ attr: CFString) -> String {
    guard let value = get(e, attr) else { return "" }
    return String(describing: value)
}

var count = 0

func scan(_ e: AXUIElement, depth: Int = 0) {
    guard depth < 20, count < 5000 else { return }
    count += 1

    let role = str(e, kAXRoleAttribute as CFString)

    if role == "AXTextArea" || role == "AXTextField" {
        let title = str(e, kAXTitleAttribute as CFString)

        var valueSettable = DarwinBoolean(false)
        let result = AXUIElementIsAttributeSettable(
            e,
            kAXValueAttribute as CFString,
            &valueSettable
        )

        print("────────────")
        print("ROLE: \(role)")
        print("TITLE: \(title)")
        print("AXValue 可写: \(result == .success && valueSettable.boolValue)")
    }

    if let children = get(e, kAXChildrenAttribute as CFString) as? [AXUIElement] {
        for child in children {
            scan(child, depth: depth + 1)
        }
    }
}

if let windows = get(app, kAXWindowsAttribute as CFString) as? [AXUIElement] {
    for window in windows {
        scan(window)
    }
}

print("────────────")
print("完成，共扫描 \(count) 个节点")
