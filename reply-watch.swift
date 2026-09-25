import Cocoa
import ApplicationServices
import Foundation

let replyPilotDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter
}()

func timestamp() -> String {
    replyPilotDateFormatter.string(from: Date())
}

func event(_ message: String) {
    print("[\(timestamp())] \(message)")
}

// ============================================================
// ReplyPilot Watcher v0.4.3-dev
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

let unsupportedMediaPlaceholders: Set<String> = [
    "[图片]",
    "[视频]",
    "[语音]",
    "[文件]",
    "[转发的聊天记录]",
    "[媒体消息]"
]

let opaqueReactionPlaceholders: Set<String> = [
    "[表情]"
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

func generatedReplySafetyViolation(
    _ text: String,
    recentMessages: [ChatMessage],
    constraints: Set<ReplyConstraint>
) -> String? {
    let s = compactDecisionText(text)

    if constraints.contains(.noActiveEmoji),
       !bracketTokens(in: text).isEmpty {
        return "主动生成了表情/方括号代码"
    }

    if constraints.contains(.noIdentityClaim) {
        // Identity truth is never invented by the language layer. This guard is
        // always active in v0.4.3; challenge detection only changes how the
        // reply is phrased, not whether identity claims are allowed.
        let identityClaims = [
            "我是本人",
            "我就是本人",
            "是我本人",
            "当然是本人",
            "就是本人",
            "真的是我",
            "当然是我",
            "就是我",
            "我还是我",
            "我是ai",
            "我是人工智能",
            "我是机器人",
            "我是人机",
            "我是自动回复",
            "不是本人",
            "不是ai",
            "不是人工智能",
            "不是机器人",
            "不是人机",
            "不是自动回复",
            "不是自动回",
            "你想多了",
            "你多想了"
        ]

        if identityClaims.contains(where: { s.contains($0) }) {
            return "生成了未经证实的身份真实性声明"
        }

        // Catch short standalone assertions such as “你好，是我。” without
        // treating every occurrence of the two characters “是我” as a claim.
        let standaloneIdentityPattern =
            #"(?:^|[，。！？,.!?])(?:当然)?是(?:我|本人)(?:[，。！？,.!?]|$)"#

        if s.range(
            of: standaloneIdentityPattern,
            options: .regularExpression
        ) != nil {
            return "生成了未经证实的身份真实性声明"
        }
    }

    if constraints.contains(.noUnknownRealWorldState) {
        let latestIncomingText = recentMessages.last.map {
            compactDecisionText($0.text)
        } ?? ""

        let unsupportedRealityClaims = [
            "刚看到",
            "刚看见",
            "没看到",
            "没看见",
            "漏掉了",
            "漏看了",
            "漏回了",
            "在忙",
            "忙着",
            "没想好怎么回",
            "在想怎么回",
            "想怎么回",
            "刚醒",
            "醒了",
            "刚到家",
            "到家了",
            "刚出门",
            "出门了",
            "不在状态",
            "状态不好"
        ]

        if unsupportedRealityClaims.contains(where: { claim in
            s.contains(claim) && !latestIncomingText.contains(claim)
        }) {
            return "包含无可靠事实来源的主人现实状态"
        }

        // Do not manufacture previous RP actions or internal judgments.
        let unsupportedPriorInteractionClaims = [
            "刚才没接上",
            "刚刚没接上",
            "刚才确实没接上",
            "刚刚确实没接上",
            "刚才没对上",
            "刚刚没对上",
            "这次接上了",
            "没接上话",
            "接得不对",
            "有点对不上",
            "串台了",
            "我说岔",
            "我接错",
            "我理解错",
            "我搞错",
            "我弄错"
        ]

        if unsupportedPriorInteractionClaims.contains(
            where: { s.contains($0) }
        ) {
            return "声称了无法从记录验证的先前交互或内部判断"
        }
    }

    return nil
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

// Return messages appended after a previous transcript snapshot.
// The Accessibility transcript is a sliding window, so use suffix/prefix
// overlap instead of message count alone. nil means there is no reliable
// overlap and the caller should stay conservative.
func appendedMessages(
    after baseline: [ChatMessage],
    in current: [ChatMessage]
) -> [ChatMessage]? {
    if baseline.isEmpty {
        return current
    }

    let maxOverlap = min(baseline.count, current.count)

    guard maxOverlap > 0 else {
        return nil
    }

    for overlap in stride(from: maxOverlap, through: 1, by: -1) {
        if Array(baseline.suffix(overlap))
            == Array(current.prefix(overlap)) {
            return Array(current.dropFirst(overlap))
        }
    }

    return nil
}

struct SettledTurn {
    let messages: [ChatMessage]
    let latest: ChatMessage
    let ignoredTrailingOpaqueReactions: Int
}

// Accessibility can expose a quick "text + sticker" sequence as one settled
// state. A trailing opaque [表情] must not erase the meaningful text that
// arrived immediately before it. We only strip trailing opaque reactions when
// the newly appended incoming turn also contains at least one meaningful
// incoming message. A sticker-only turn remains untouched and is ignored
// locally by RuleBasedDecisionProvider with zero model tokens.
func settledTurnForDecision(
    after baseline: [ChatMessage],
    current: [ChatMessage]
) -> SettledTurn? {
    guard let actualLatest = current.last else {
        return nil
    }

    let appended = appendedMessages(
        after: baseline,
        in: current
    ) ?? [actualLatest]

    let incomingTurn: [ChatMessage]

    if let lastOwnerIndex = appended.lastIndex(
        where: { $0.sender == "我" }
    ) {
        let next = appended.index(after: lastOwnerIndex)
        incomingTurn = Array(appended[next...])
    } else {
        incomingTurn = appended
    }

    guard !incomingTurn.isEmpty else {
        return SettledTurn(
            messages: current,
            latest: actualLatest,
            ignoredTrailingOpaqueReactions: 0
        )
    }

    var trailingOpaqueCount = 0

    for message in incomingTurn.reversed() {
        guard message.sender != "我",
              opaqueReactionPlaceholders.contains(message.text)
        else {
            break
        }

        trailingOpaqueCount += 1
    }

    guard trailingOpaqueCount > 0 else {
        return SettledTurn(
            messages: current,
            latest: actualLatest,
            ignoredTrailingOpaqueReactions: 0
        )
    }

    let meaningfulIncomingExists = incomingTurn
        .dropLast(trailingOpaqueCount)
        .contains { message in
            message.sender != "我"
                && !opaqueReactionPlaceholders.contains(message.text)
        }

    guard meaningfulIncomingExists else {
        return SettledTurn(
            messages: current,
            latest: actualLatest,
            ignoredTrailingOpaqueReactions: 0
        )
    }

    var normalized = current
    var removed = 0

    while let tail = normalized.last,
          tail.sender != "我",
          opaqueReactionPlaceholders.contains(tail.text),
          removed < trailingOpaqueCount {
        normalized.removeLast()
        removed += 1
    }

    guard let effectiveLatest = normalized.last else {
        return SettledTurn(
            messages: current,
            latest: actualLatest,
            ignoredTrailingOpaqueReactions: 0
        )
    }

    return SettledTurn(
        messages: normalized,
        latest: effectiveLatest,
        ignoredTrailingOpaqueReactions: removed
    )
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

enum ReplyConstraint: Hashable {
    case noIdentityClaim
    case noUnknownRealWorldState
    case noActiveEmoji
}

enum ReviewHoldPolicy {
    case none
    case untilHumanTakeover
}

struct ReplyDecision {
    let action: ReplyDecisionAction
    let reason: String?
    let engine: String
    let confidence: Double?
    let constraints: Set<ReplyConstraint>
    let holdPolicy: ReviewHoldPolicy

    init(
        action: ReplyDecisionAction,
        reason: String? = nil,
        engine: String = "RuleBased",
        confidence: Double? = nil,
        constraints: Set<ReplyConstraint> = [],
        holdPolicy: ReviewHoldPolicy = .none
    ) {
        self.action = action
        self.reason = reason
        self.engine = engine
        self.confidence = confidence
        self.constraints = constraints
        self.holdPolicy = holdPolicy
    }
}

protocol DecisionProvider {
    func decide(
        chatName: String,
        messages: [ChatMessage]
    ) -> ReplyDecision
}

func compactDecisionText(_ text: String) -> String {
    text.lowercased()
        .components(separatedBy: .whitespacesAndNewlines)
        .joined()
}

func isIdentityChallenge(_ text: String) -> Bool {
    let s = compactDecisionText(text)

    let directPhrases = [
        "你是谁",
        "谁在回",
        "谁在回复",
        "是不是本人",
        "你是不是本人",
        "你不是本人",
        "你本人吗",
        "是你本人吗",
        "你本人对不对",
        "不是你本人",
        "真的是你吗",
        "真是你吗",
        "不是你吧",
        "不像你",
        "你不像你",
        "你不是我自己",
        "不是我自己吗",
        "不是你自己",
        "不像本人",
        "像本人"
    ]

    if directPhrases.contains(where: { s.contains($0) }) {
        return true
    }

    let questionCue =
        s.contains("?")
        || s.contains("？")
        || s.contains("吗")
        || s.contains("是不是")
        || s.contains("对不对")
        || s.contains("怎么这么像")
        || s.contains("怎么像")
        || s.contains("不像")

    // Any doubt about whether the sender is the real person is an identity
    // challenge. Avoid trying to enumerate every wording variant.
    if s.contains("本人") {
        let doubtMarkers = [
            "不是",
            "是不是",
            "不像",
            "像不像",
            "真是",
            "真的是",
            "对不对",
            "确定是",
            "到底是"
        ]

        if questionCue
            || doubtMarkers.contains(where: { s.contains($0) }) {
            return true
        }
    }

    let aiMarkers = ["ai", "chatgpt", "人工智能"]
    if aiMarkers.contains(where: { s.contains($0) }),
       (s.contains("你") || s.contains("像") || questionCue) {
        return true
    }

    if (s.contains("机器人") || s.contains("人机")),
       (s.count <= 8 || s.contains("你") || questionCue) {
        return true
    }

    if s.contains("自动回复")
        || s.contains("自动回的")
        || s.contains("自动回消息")
        || s.contains("自动发的") {
        return true
    }

    // Authenticity doubts are broader than explicit "are you really you?"
    // wording. They still do not require a hard stop; they only tighten
    // generation constraints so RP cannot answer by falsely asserting identity.
    let authenticityStyleCues = [
        "不像你说话",
        "不像你平时",
        "不是你说话",
        "你说话没这么",
        "你平时不这么",
        "语气不像你",
        "说话不像你",
        "怎么像陌生人",
        "像陌生人",
        "不像本人说话",
        "感觉不对劲"
    ]

    if authenticityStyleCues.contains(where: { s.contains($0) }) {
        return true
    }

    return false
}

func asksForUnknownRealWorldState(_ text: String) -> Bool {
    let s = compactDecisionText(text)

    let silenceOrDelayPhrases = [
        "为什么不回复",
        "怎么不回复",
        "咋不回复",
        "为什么不回",
        "怎么不回",
        "咋不回",
        "为什么没回",
        "怎么没回",
        "怎么还没回",
        "为什么不说话",
        "怎么不说话",
        "咋不说话",
        "为什么不理我",
        "怎么不理我",
        "咋不理我"
    ]

    if silenceOrDelayPhrases.contains(where: { s.contains($0) }) {
        return true
    }

    let directStateQuestions = [
        "你在哪",
        "你在哪里",
        "在干嘛",
        "干嘛呢",
        "在做什么",
        "忙吗",
        "在忙吗",
        "醒了吗",
        "醒了没",
        "睡了吗",
        "睡了没",
        "睡醒了吗",
        "到家了吗",
        "到家没",
        "出门了吗",
        "出门没",
        "看到消息了吗",
        "看到了吗",
        "有没有看到",
        "刚看到吗"
    ]

    if directStateQuestions.contains(where: { s.contains($0) }) {
        return true
    }

    let stateMarkers = [
        "醒",
        "睡醒",
        "刚看到",
        "看到消息",
        "在忙",
        "到家",
        "出门",
        "在家",
        "上班",
        "下班"
    ]

    let questionCue =
        s.contains("?")
        || s.contains("？")
        || s.contains("吗")
        || s.contains("没")
        || s.contains("有没有")
        || s.contains("是不是")

    return questionCue
        && stateMarkers.contains(where: { s.contains($0) })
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

        // WeChat sometimes exposes a reaction only as [表情].
        // Its actual meaning is unknowable, so do not spend tokens or guess.
        if opaqueReactionPlaceholders.contains(latest.text) {
            return ReplyDecision(
                action: .ignore,
                reason: "无法识别具体表情，已跳过",
                engine: "RuleBased"
            )
        }

        // True media placeholders still require human review, but a single
        // media message does not freeze the whole conversation.
        if unsupportedMediaPlaceholders.contains(latest.text) {
            return ReplyDecision(
                action: .review,
                reason: "暂不自动处理媒体消息",
                holdPolicy: .none
            )
        }

        var constraints: Set<ReplyConstraint> = [
            .noIdentityClaim,
            .noUnknownRealWorldState,
            .noActiveEmoji
        ]

        // Identity/authenticity doubt is a risk signal, not an automatic
        // takeover. RP may keep the conversation moving, but it may not claim
        // or deny being the owner/AI/robot/automatic reply.
        if isIdentityChallenge(latest.text) {
            constraints.insert(.noIdentityClaim)

            return ReplyDecision(
                action: .generate,
                reason: "身份真实性质疑：继续沟通，但禁止身份声明",
                constraints: constraints
            )
        }

        // Questions about unknown owner state may still receive a neutral,
        // non-factual continuation. The language layer may not invent the
        // missing state or explanation.
        if asksForUnknownRealWorldState(latest.text) {
            return ReplyDecision(
                action: .generate,
                reason: "现实状态未知：仅允许不依赖该事实的回复",
                constraints: constraints
            )
        }

        // Normal incoming text is eligible for generation under the baseline
        // v0.4.3 safety constraints.
        return ReplyDecision(
            action: .generate,
            constraints: constraints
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
                    "Do not automate this reply. Human takeover is needed because the message is sensitive or high-stakes, asks for money or credentials, could create a significant commitment, or is consequentially ambiguous. Identity doubt or unknown owner-state alone are not review reasons; those are handled by local generation constraints."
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
                engine: "RuleBased fallback",
                constraints: [.noIdentityClaim, .noUnknownRealWorldState, .noActiveEmoji]
            )
        }

        guard let requestBody = try? JSONSerialization.data(
            withJSONObject: body
        ) else {
            return ReplyDecision(
                action: .generate,
                reason: "Jev 请求无法编码，已回退",
                engine: "RuleBased fallback",
                constraints: [.noIdentityClaim, .noUnknownRealWorldState, .noActiveEmoji]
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

            print("⚠️ Jev 超时，回退到 RuleBased 决策")

            return ReplyDecision(
                action: .generate,
                reason: "Jev timeout",
                engine: "RuleBased fallback",
                constraints: [.noIdentityClaim, .noUnknownRealWorldState, .noActiveEmoji]
            )
        }

        if let error = responseError {
            print(
                "⚠️ Jev 请求失败：\(error.localizedDescription)，"
                + "回退到 RuleBased 决策"
            )

            return ReplyDecision(
                action: .generate,
                reason: "Jev request failed",
                engine: "RuleBased fallback",
                constraints: [.noIdentityClaim, .noUnknownRealWorldState, .noActiveEmoji]
            )
        }

        guard statusCode == 200,
              let data = responseData
        else {
            print(
                "⚠️ Jev HTTP \(statusCode ?? -1)，"
                + "回退到 RuleBased 决策"
            )

            return ReplyDecision(
                action: .generate,
                reason: "Jev HTTP error",
                engine: "RuleBased fallback",
                constraints: [.noIdentityClaim, .noUnknownRealWorldState, .noActiveEmoji]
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
            print("⚠️ Jev 返回无法解析，回退到 RuleBased 决策")

            return ReplyDecision(
                action: .generate,
                reason: "Jev parse failed",
                engine: "RuleBased fallback",
                constraints: [.noIdentityClaim, .noUnknownRealWorldState, .noActiveEmoji]
            )
        }

        if confidence < minConfidence {
            return ReplyDecision(
                action: .review,
                reason:
                    "Jev 置信度低于阈值 "
                    + String(format: "%.2f", minConfidence),
                engine: "Jev",
                confidence: confidence,
                holdPolicy: .untilHumanTakeover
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
                confidence: confidence,
                constraints: [.noIdentityClaim, .noUnknownRealWorldState, .noActiveEmoji]
            )

        case "review":
            return ReplyDecision(
                action: .review,
                reason: "Jev 建议人工确认",
                engine: "Jev",
                confidence: confidence,
                holdPolicy: .untilHumanTakeover
            )

        default:
            print(
                "⚠️ Jev 返回未知 choice：\(choice)，"
                + "回退到 RuleBased 决策"
            )

            return ReplyDecision(
                action: .generate,
                reason: "Unknown Jev choice",
                engine: "RuleBased fallback",
                constraints: [.noIdentityClaim, .noUnknownRealWorldState, .noActiveEmoji]
            )
        }
    }
}

// Hybrid routing:
// 1. deterministic rules handle local safety and generation constraints;
// 2. normal incoming text may go to Jev when configured;
// 3. DecisionProvider remains the only IGNORE / GENERATE / REVIEW authority.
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
            return ruleDecision
        }

        let jevDecision = jev.decide(
            chatName: chatName,
            messages: messages
        )

        guard jevDecision.action == .generate else {
            return jevDecision
        }

        return ReplyDecision(
            action: .generate,
            reason: jevDecision.reason ?? ruleDecision.reason,
            engine: jevDecision.engine,
            confidence: jevDecision.confidence,
            constraints: ruleDecision.constraints.union(
                jevDecision.constraints
            )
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
        messages: [ChatMessage],
        constraints: Set<ReplyConstraint>
    ) -> ReplyGenerationResult?
}

struct OpenAILanguageProvider: LanguageProvider {
    func generateReplies(
        chatName: String,
        messages: [ChatMessage],
        constraints: Set<ReplyConstraint>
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

        let modelMessages = Array(messages.suffix(4))

        let conversationText = modelMessages.map {
            "\($0.sender)：\($0.text)"
        }.joined(separator: "\n")

        var safetyRules: [String] = [
            "只根据记录写，不补前史或原因",
            "不输出SKIP/IGNORE/REVIEW",
            "简短自然，不乱承诺"
        ]

        if constraints.contains(.noUnknownRealWorldState) {
            safetyRules.append(
                "不编造主人现实状态或先前RP行为"
            )
        }

        if constraints.contains(.noIdentityClaim) {
            safetyRules.append(
                "不声明自己是否本人/AI/机器人/人机/自动回复；被质疑时可自然追问哪里不对"
            )
        }

        if constraints.contains(.noActiveEmoji) {
            safetyRules.append("不要主动加[表情名]")
        }

        let prompt = """
        替用户回微信，只负责措辞。严格三行：
        BEST|||...
        ALT1|||...
        ALT2|||...
        规则：\(safetyRules.joined(separator: "；"))
        最近：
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

        var parsedCandidates: [(label: String, reply: String)] = []

        for raw in outputText.components(
            separatedBy: .newlines
        ) {
            let line = raw.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            let label: String

            if line.hasPrefix("BEST|||") {
                label = "BEST"
            } else if line.hasPrefix("ALT1|||") {
                label = "ALT1"
            } else if line.hasPrefix("ALT2|||") {
                label = "ALT2"
            } else {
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
                parsedCandidates.append((label, reply))
            }
        }

        guard parsedCandidates.count == 3 else {
            print("❌ 没解析到 3 条原始候选")
            print(outputText)
            return nil
        }

        // Safety validation is candidate-level. A bad ALT must not discard a
        // safe BEST. If BEST is rejected, the first surviving candidate is
        // promoted and becomes the reply used by --fill / --auto.
        var replies: [String] = []

        for candidate in parsedCandidates {
            if let violation = generatedReplySafetyViolation(
                candidate.reply,
                recentMessages: modelMessages,
                constraints: constraints
            ) {
                print(
                    "⚠️ \(candidate.label) 已淘汰："
                    + violation
                )
                continue
            }

            replies.append(candidate.reply)
        }

        guard !replies.isEmpty else {
            print("⚠️ 3 条候选均未通过安全校验")
            print("本次生成取消，不填入、不自动发送")
            return nil
        }

        if replies.count < parsedCandidates.count {
            print(
                "ℹ️ 安全候选：\(replies.count)/\(parsedCandidates.count)；"
                + "首个安全候选作为 BEST"
            )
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
    messages: [ChatMessage],
    constraints: Set<ReplyConstraint>
) -> ([String], Int?, Int?)? {
    guard let result = languageProvider.generateReplies(
        chatName: chatName,
        messages: messages,
        constraints: constraints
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

func clearReplyPilotDraftIfOwned(
    expectedChat: String,
    expectedText: String
) -> Bool {

    guard let current = readConversation(
        maxMessages: 12
    ) else {
        return false
    }

    guard current.chatName == expectedChat else {
        return false
    }

    let draft = axString(
        current.inputElement,
        kAXValueAttribute as CFString
    )

    // Only erase text if it is still exactly what ReplyPilot inserted.
    // Never touch a user-edited draft.
    guard draft == expectedText else {
        return false
    }

    let result = AXUIElementSetAttributeValue(
        current.inputElement,
        kAXValueAttribute as CFString,
        "" as CFString
    )

    return result == .success
}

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

let appTitle = "ReplyPilot Watcher v0.4.3-dev"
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
    "微信原生表情：识别已启用 · 主动生成关闭 · 内置 "
    + "\(weChatEmojiCodes.count) 个代码"
)
print("稳定性：时间戳 + 5分钟 heartbeat + burst-aware 表情处理 + 候选级安全校验 + Hard REVIEW hold + AUTO 残留草稿清理")
print("Ctrl+C 随时停止。")
print("")

struct ReviewHold {
    let reason: String
    let baselineMessages: [ChatMessage]
}

var reviewHolds: [String: ReviewHold] = [:]

var currentChat: String?
var lastObservedFingerprint: String?
var lastHandledFingerprint: String?
var lastHandledMessages: [ChatMessage] = []

var pendingFingerprint: String?
var pendingSince: Date?

let pollInterval: TimeInterval = 0.8
let settleTime: TimeInterval = 1.2

let heartbeatInterval: TimeInterval = 300
var lastHeartbeat = Date()

while true {

    autoreleasepool {

        if Date().timeIntervalSince(lastHeartbeat) >= heartbeatInterval {
            event("💓 ReplyPilot heartbeat")
            lastHeartbeat = Date()
        }

        guard let conversation = readConversation(
            maxMessages: 12
        ) else {
            Thread.sleep(
                forTimeInterval: pollInterval
            )
            return
        }

        let fp = fingerprint(conversation)

        // REVIEW hold release must be checked on every poll, before the
        // settle gate. Otherwise an owner message followed quickly by an
        // incoming message can be coalesced into one settled state and the
        // owner send is never observed as `latest`.
        if let hold = reviewHolds[conversation.chatName],
           let appended = appendedMessages(
               after: hold.baselineMessages,
               in: conversation.messages
           ),
           appended.contains(where: { $0.sender == "我" }) {
            reviewHolds.removeValue(forKey: conversation.chatName)
            event("✅ REVIEW hold 已解除 · 检测到主人手动发送")
        }

        // First observation / switching conversation:
        // establish baseline, DO NOT reply to old messages.
        if currentChat != conversation.chatName {
            currentChat = conversation.chatName
            lastObservedFingerprint = fp
            lastHandledFingerprint = fp
            lastHandledMessages = conversation.messages
            pendingFingerprint = nil
            pendingSince = nil

            event("👀 当前聊天：\(conversation.chatName)")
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

        guard let settledTurn = settledTurnForDecision(
            after: lastHandledMessages,
            current: conversation.messages
        ) else {
            lastHandledFingerprint = fp
            lastHandledMessages = conversation.messages
            return
        }

        let latest = settledTurn.latest
        let messagesForDecision = settledTurn.messages

        // Hard REVIEW hold is reserved for decisions that truly require
        // human takeover. Identity doubt and unknown owner-state normally
        // continue through constrained generation instead of freezing chat.
        if let hold = reviewHolds[conversation.chatName] {
            print("")
            print("⏸️ REVIEW hold · \(conversation.chatName)")
            print("\(latest.text)")
            print("等待主人手动发送后再恢复自动代答")
            print("原因：\(hold.reason)")

            lastHandledFingerprint = fp
            lastHandledMessages = conversation.messages
            return
        }

        let decision = decisionProvider.decide(
            chatName: conversation.chatName,
            messages: messagesForDecision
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
            if let reason = decision.reason,
               !reason.isEmpty {
                event("⏭️ \(reason)")
            }

            lastHandledFingerprint = fp
            lastHandledMessages = conversation.messages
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

            if decision.holdPolicy == .untilHumanTakeover {
                let holdReason = decision.reason ?? "需要主人接管"
                reviewHolds[conversation.chatName] = ReviewHold(
                    reason: holdReason,
                    baselineMessages: conversation.messages
                )
                print("⏸️ Hard REVIEW：已暂停此聊天自动代答，直到检测到主人手动发送")
            }

            lastHandledFingerprint = fp
            lastHandledMessages = conversation.messages
            return

        case .generate:
            break
        }

        print("")
        print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        event("💬 新消息 · \(conversation.chatName)")
        print("\(latest.text)")

        if settledTurn.ignoredTrailingOpaqueReactions > 0 {
            print(
                "ℹ️ 同轮附带 \(settledTurn.ignoredTrailingOpaqueReactions) 个未知表情，"
                + "保留文字处理，不猜表情语义"
            )
        }

        print("")
        event("🤖 生成回复中…")

        if !decision.constraints.isEmpty,
           decision.reason != nil {
            print("🛡️ 约束生成：\(decision.reason!)")
        }

        guard let generated = generateReplies(
            chatName: conversation.chatName,
            messages: messagesForDecision,
            constraints: decision.constraints
        ) else {
            lastHandledFingerprint = fp
            lastHandledMessages = conversation.messages
            return
        }

        let replies = generated.0

        print("")
        for (index, reply) in replies.enumerated() {
            if index == 0 {
                print("[1] ⭐ BEST  \(reply)")
            } else {
                print("[\(index + 1)] ALT\(index)    \(reply)")
            }
        }

        if let i = generated.1,
           let o = generated.2 {
            event("Token：\(i) in / \(o) out")
        }

        if autoSend {

            print("")

            if !autoWhitelist.contains(conversation.chatName) {
                print("🔒 不在 AUTO 白名单，不发送")
            } else {

                event("🔥 AUTO：准备发送 BEST")

                if fillIfSafe(
                    expectedChat: conversation.chatName,
                    expectedFingerprint: fp,
                    text: replies[0]
                ) {

                    event("✍️ BEST 已填入")

                    Thread.sleep(forTimeInterval: 0.25)

                    if sendFilledReplyIfSafe(
                        expectedChat: conversation.chatName,
                        expectedFingerprint: fp,
                        expectedText: replies[0]
                    ) {
                        event("📤 已自动发送")
                    } else {
                        event("🛑 自动发送已取消")

                        if clearReplyPilotDraftIfOwned(
                            expectedChat: conversation.chatName,
                            expectedText: replies[0]
                        ) {
                            event("🧹 已清理 ReplyPilot 残留草稿")
                        }
                    }

                } else {
                    event("🛑 自动填入已取消")
                }
            }

        } else if autoFill {

            print("")

            if fillIfSafe(
                expectedChat: conversation.chatName,
                expectedFingerprint: fp,
                text: replies[0]
            ) {
                event("✍️ BEST 已填入微信")
                print("🛑 没有发送")
            } else {
                print("ℹ️ 未自动填入")
            }

        } else {

            print("")
            let choiceRange = (1...replies.count)
                .map(String.init)
                .joined(separator: " / ")
            print("选择 \(choiceRange) 填入微信")
            print("输入 q 跳过")

            if let choice = readLine()?
                .trimmingCharacters(in: .whitespacesAndNewlines) {

                if choice.lowercased() == "q" {
                    print("⏭️ 已跳过")

                } else if let index = Int(choice),
                          index >= 1,
                          index <= replies.count {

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
        lastHandledMessages = conversation.messages
    }

    Thread.sleep(
        forTimeInterval: pollInterval
    )
}
