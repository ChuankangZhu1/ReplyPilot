# ReplyPilot Project State

> **用途：这是新窗口 / 新会话进入 ReplyPilot 项目时的第一入口。**
>
> 在讨论架构、版本计划或修改代码前，先阅读：
> 1. `PROJECT_STATE.md`
> 2. `RP_ROADMAP.md`
> 3. `docs/PRODUCT.md`
> 4. `docs/DECISIONS.md`
>
> **仓库文档是项目事实来源（Single Source of Truth），聊天记录只作为辅助。**

## 当前状态

- 稳定基线：`v0.3.2`
- 当前开发方向：`v0.4.x`
- 当前开发分支：`v0.4-multimodel`
- 当前开发阶段：`v0.4.3-dev — Stability`
- 当前核心实现：macOS + Swift + WeChat Accessibility + OpenAI
- 当前产品定位：**Personal Communication Butler / 私人通信管家**

## 已经跑通的能力

- 持续监控当前微信聊天。
- 识别当前聊天联系人。
- `--fill`：生成候选回复并填入微信输入框，不发送。
- `--auto`：对白名单联系人自动发送。
- 自动发送前执行聊天名、fingerprint、输入框状态等安全检查。
- 白名单来自本地配置。
- OpenAI API Key 使用 macOS Keychain。
- OpenAI 语言模型调用已抽象为 `LanguageProvider`。
- 决策层已经开始抽象为 `DecisionProvider`。
- 微信原生表情支持采用文本 alias（例如 `[旺柴]`）路线。
- 已验证安全取消逻辑能阻止“生成期间聊天发生变化”后的错误发送。

## 当前已知问题

### v0.4.3 正在处理

1. **Stale Draft**
   - ReplyPilot 填入草稿后，如果因为新消息导致最终发送被安全取消，RP 自己的草稿可能残留。
   - 下一轮 AUTO 会因为输入框非空而被阻塞。
   - 修复原则：只有“当前聊天仍匹配 + 输入框内容与 RP 预期文本完全一致”时，RP 才能清理自己的草稿。

2. **Opaque Reaction**
   - `[表情]` 可能只是 Accessibility 暴露的未知表情占位符。
   - 不应把它当作有明确语义的内容交给语言模型。
   - 默认本地忽略 / SKIP。

3. **模型编造现实状态**
   - 禁止无依据生成“醒了”“刚看到”“在忙”“到家”“出门”等现实状态。

4. **暴露自动化身份**
   - 回复中不得主动提 AI、机器人、模型、自动回复。
   - 也不要用“我改”“以后注意”“像本人一样说话”等元叙事。

5. **Token 增长**
   - 缩短最近上下文。
   - 缩小微信表情提示列表。
   - 尽量用本地规则过滤不需要进入语言模型的消息。

6. **Overnight / 黑屏问题**
   - 目前尚未确认是系统进入 sleep，还是 Swift 进程仍存活但 WeChat Accessibility tree 在 display sleep 后不刷新。
   - v0.4.3 增加 timestamp + heartbeat，用于诊断。

## 当前暂不解决

以下不进入当前五版本主线：

- 自己训练基础模型。
- 与“花了吗”合并。
- FRIDAY / 全局 Agent Core。
- 万能跨 App Agent。
- 大规模模型蒸馏。

## 下一步

先完成并验证 `v0.4.3`：

```bash
swiftc -typecheck reply-watch.swift
```

然后至少测试：

- `还是我老公`
- `机器人先生`
- `没有逗号的`
- `[表情]`

目标：

- `[表情]` 本地处理，不调用 GPT；
- 不出现 AI / 机器人 / 元叙事；
- 不编造现实状态；
- stale draft 能安全清理；
- 日志带时间戳；
- heartbeat 正常；
- input token 明显下降。

## 开发协作规则

### AI 可以直接决定

- 低风险实现细节。
- 局部重构。
- 命名、日志格式、内部 helper 拆分。
- 不改变产品行为语义的技术实现。

### 必须向主人确认

- 默认联系人策略。
- 自动发送权限边界。
- 隐私 / 数据保留方式。
- 身份识别和自动继承权限的规则。
- 会改变“RP 如何代表主人行事”的行为。
- 高影响 / 难回滚的数据结构决定。
- 任何会扩大自动执行权限的设计。

原则：**技术细节由 AI 消化，真正的产品权力交给主人。**
