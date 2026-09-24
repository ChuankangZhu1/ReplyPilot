# ReplyPilot Roadmap — Next 5 Versions

> 当前路线只讨论 ReplyPilot 本身。
> 不合并其他项目，不追求全能 Agent。

## v0.4.3 — Stability

### 目标
**别犯低级错误，并且出问题时能定位。**

### 解决
- stale draft 安全清理；
- 新消息导致的 race condition；
- `[表情]` opaque placeholder；
- 模型编造现实状态；
- 暴露 AI / 机器人 / 元叙事；
- prompt 压缩与 token 控制；
- timestamp 日志；
- heartbeat；
- overnight / display sleep 诊断。

### 完成标准
- 连续运行数小时不出现明显逻辑事故；
- 安全取消不会永久堵塞 AUTO；
- 关键事件全部可从日志还原；
- 不需要靠猜测定位黑屏问题。

---

## v0.4.4 — Personalization Foundation

### 目标
**让 RP 能学习“当前主人”，而不是把某一个人的风格写死。**

### 模块
```text
Personalization/
├── UserStyleProfile
├── ContactStyleProfile
├── ExampleBank
├── FeedbackStore
├── StyleContextBuilder
└── ProvenanceTracker
```

### 来源标记
```text
humanManual
humanEditedFromRP
rpAccepted
rpAuto
unknown
```

### 核心规则
- `Conversation Store` 和 `Learning Store` 分离。
- `rpAuto` 默认永远不能作为“主人真实风格”反哺学习。
- 优先学习主人亲手发送、或明显编辑过 RP 草稿后的表达。
- 不要求普通用户理解 fine-tuning / distillation。
- 新用户必须拥有自己的 profile，不继承开发者个人风格。

### 完成标准
- 风格不再硬编码成某一个人的 prompt；
- 每条可学习数据都有 provenance；
- RP 自己生成的消息不会污染人格学习；
- 能保存最基础的全局风格与联系人风格。

---

## v0.4.5 — Identity + Message Queue

### 目标
**先知道“谁是谁”，再稳定处理“发生了什么”。**

### Identity
永久主键：
```text
RPContactID
```

以下都只是身份证据，不是永久主键：
- 微信号；
- 昵称；
- 备注名；
- 头像；
- 会话连续性；
- Accessibility metadata；
- 其他可获得的平台属性。

### 必备能力
```text
IdentityResolver
IdentityHistory
IdentityConfidence
IdentityMerge
```

身份信息大幅变化、无法可靠确认时：
```text
AUTO 暂停
→ 明确通知主人
→ 等待确认
→ 再恢复 / 新建联系人
```

### Queue
连续消息不再每条都立刻调用模型：
```text
pending
settling
processing
ready
sent
skipped
review
```

### 完成标准
- 重名 / 改名 / 微信号变化不直接导致联系人串号；
- 权限绑定 `RPContactID`；
- 身份不确定时宁可暂停 AUTO，也不能错误继承；
- 连续消息能稳定合并、排队和去重。

---

## v0.4.6 — Multi-Conversation + Policy

### 目标
**RP 看很多聊天，但不要让主人处理很多 RP。**

每个联系人独立拥有策略：
```text
AUTO
ASSIST
REVIEW
MONITOR
IGNORE
```

含义：
- `AUTO`：在主人授权边界内直接处理；
- `ASSIST`：安静准备草稿，不主动打扰；
- `REVIEW`：需要主人判断；
- `MONITOR`：观察 / 摘要，但不准备回复；
- `IGNORE`：不处理，不浪费模型资源。

### 渐进式配置
安装时不要求用户配置所有联系人。

RP 可以根据长期行为提出策略调整建议，但**不能偷偷提升自动执行权限**。

### 完成标准
- 当前打开哪个聊天不再决定 RP 能不能看到其他受管联系人；
- 不同联系人使用不同 Policy；
- 大多数消息可以被安静分流；
- 主人不会因为多会话而面对同等数量的确认框。

---

## v0.4.7 — Unified Inbox + Control Center

### 目标
**RP 不反过来制造工作。**

### 关键改变
微信输入框不再承担“草稿数据库”的角色。

```text
Incoming Message
→ Policy
→ RP Queue / Inbox
→ 需要执行时
→ 才进入微信输入框 / 发送
```

### Inbox
```text
ReplyPilot

自动处理        5
无需处理        11
草稿待用        3
需要你决定      1
```

### Control Center
至少能看到：
- Running / Paused；
- WeChat 状态；
- AI 状态；
- 最近处理事件；
- Pending / Review；
- 每个联系人的 Policy；
- AUTO 因身份不确定或系统异常被暂停的原因。

### 停止 / 暂停 / 降级必须通知
特别是以下情况不能静默：
- 联系人身份不确定导致 AUTO 暂停；
- WeChat Accessibility 不可用；
- 关键服务异常；
- RP 进入降级模式；
- RP 被暂停 / 停止自动接管。

### 完成标准
- 用户不需要靠记忆追踪“谁被填过”；
- 10 个待处理联系人不等于 10 次无意义弹窗；
- 重要事项与低价值事务明确分层；
- 主人始终知道 RP 当前是否真的在工作。

---

# 五版本共同目标

五个版本完成后，ReplyPilot 应从：

> 一个能调用 AI 自动回复微信的 Swift 脚本

变成：

> **一个开始具备私人通信管家形态的系统：持续观察、过滤、记忆、准备和执行，在主人授权范围内工作，并只在真正需要主人判断时请示。**
