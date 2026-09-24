import Cocoa
import ApplicationServices

let options = [
    kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
] as CFDictionary

guard AXIsProcessTrustedWithOptions(options) else {
    print("❌ Terminal 还没有辅助功能权限")
    print("请去：系统设置 → 隐私与安全性 → 辅助功能 → 打开 Terminal")
    exit(1)
}

let apps = NSWorkspace.shared.runningApplications

let wechat = apps.first {
    let name = ($0.localizedName ?? "").lowercased()
    let bundle = ($0.bundleIdentifier ?? "").lowercased()

    return name == "wechat"
        || name == "weixin"
        || name == "微信"
        || bundle.contains("xinwechat")
        || bundle.contains("wechat")
}

guard let app = wechat else {
    print("❌ 没找到正在运行的微信")
    exit(1)
}

print("✅ 找到微信")
print("Name: \(app.localizedName ?? "?")")
print("Bundle: \(app.bundleIdentifier ?? "?")")
print("PID: \(app.processIdentifier)")
print("")

let root = AXUIElementCreateApplication(app.processIdentifier)

func attribute(_ element: AXUIElement, _ name: CFString) -> AnyObject? {
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, name, &value)

    guard error == .success else {
        return nil
    }

    return value
}

var count = 0
let maxNodes = 3000

func dumpElement(_ element: AXUIElement, depth: Int = 0) {
    if count >= maxNodes || depth > 10 {
        return
    }

    count += 1

    let indent = String(repeating: "  ", count: depth)

    let role = attribute(element, kAXRoleAttribute as CFString)
        .map { String(describing: $0) } ?? ""

    let title = attribute(element, kAXTitleAttribute as CFString)
        .map { String(describing: $0) } ?? ""

    let value = attribute(element, kAXValueAttribute as CFString)
        .map { String(describing: $0) } ?? ""

    let description = attribute(element, kAXDescriptionAttribute as CFString)
        .map { String(describing: $0) } ?? ""

    if !role.isEmpty || !title.isEmpty || !value.isEmpty {
        print("\(indent)ROLE: \(role)")

        if !title.isEmpty {
            print("\(indent)TITLE: \(title)")
        }

        if !value.isEmpty {
            print("\(indent)VALUE: \(value)")
        }

        if !description.isEmpty {
            print("\(indent)DESC: \(description)")
        }
    }

    if let children = attribute(
        element,
        kAXChildrenAttribute as CFString
    ) as? [AXUIElement] {

        for child in children {
            dumpElement(child, depth: depth + 1)
        }
    }
}

dumpElement(root)

print("")
print("扫描完成，共检查 \(count) 个 UI 节点")
