# ReplyPilot Decisions

> 这里记录已经确认的产品 / 架构决定。
> 新窗口、新开发会话和未来协作者都应优先遵守这里，而不是根据旧聊天自行推断。
>
> 如果未来要推翻某项决定，应新增一条 Decision 说明原因，不要静默改掉历史。

## D001 — 产品身份
**状态：Accepted**

ReplyPilot 是 **Personal Communication Butler / 私人通信管家**，不是 Autonomous Agent。

## D002 — 主人拥有最终决策权
**状态：Accepted**

> 主人决定 What，RP 负责 How。

RP 可以在既定授权内自动执行，但不能把“被授权执行”解释为“拥有主人级决策权”。

## D003 — 联系人策略不是二元白名单
**状态：Accepted**

长期策略模型：
```text
AUTO
ASSIST
REVIEW
MONITOR
IGNORE
```

## D004 — 微信输入框不是草稿存储
**状态：Accepted**

长期待处理草稿必须进入 RP 自己的 Queue / Inbox。

## D005 — Learning Store 与 Conversation Store 分离
**状态：Accepted**

`Conversation Store` 可包含对话中所有消息，用于理解上下文。
`Learning Store` 只包含可信的主人表达数据，用于学习风格。

## D006 — 每条可学习消息必须有 Provenance
**状态：Accepted**

至少支持：
```text
humanManual
humanEditedFromRP
rpAccepted
rpAuto
unknown
```

## D007 — RP 自动生成的内容默认不能学习成“主人风格”
**状态：Accepted**

`rpAuto` 不进入 Style Example Bank。
`rpAccepted` 只可作为弱正反馈，不等价于主人原创表达。

## D008 — Personalization 必须面向任意用户
**状态：Accepted**

不能把开发者个人语言风格硬编码为产品默认人格。

个性化来自：
```text
Base Model
+ UserStyleProfile
+ ContactStyleProfile
+ ExampleBank
+ Feedback
```

## D009 — RPContactID 是内部永久身份
**状态：Accepted**

微信号、昵称、备注、头像等都不能作为永久数据库主键。

## D010 — 微信号只是 Identity Evidence
**状态：Accepted**

微信号可能变化。身份连续性由多种证据共同判断。

## D011 — 身份不确定时 AUTO 必须暂停并通知主人
**状态：Accepted**

```text
暂停 AUTO
→ 通知主人
→ 请求确认
```

宁可漏掉自动回复，也不能把 A 的自动权限错给 B。

## D012 — AUTO 权限绑定 RPContactID
**状态：Accepted**

策略和权限绑定内部 `RPContactID`，不绑定昵称、微信号或备注名。

## D013 — RP 可以建议调整 Policy，但不能静默升级权限
**状态：Accepted**

提高自动执行权限必须得到主人确认。

## D014 — RP 停止、暂停或降级不能静默
**状态：Accepted**

至少应向用户明确提示：
- AUTO 因身份不确定暂停；
- WeChat 感知失效；
- 关键依赖异常；
- 自动执行进入降级；
- 用户主动暂停 / 停止后的状态变化。

## D015 — 多会话的目标是减少主人工作量
**状态：Accepted**

> RP 看很多人，只把真正需要主人判断的少量事项交给主人。

## D016 — 当前模型不得编造主人的现实状态
**状态：Accepted**

无可靠上下文时禁止生成“醒了”“刚看到”“在忙”“到家”“出门”等现实状态、经历或承诺。

## D017 — 不在回复中暴露自动化身份
**状态：Accepted**

正常代拟回复不得主动提 AI、机器人、模型、自动回复，以及“我会改”“以后注意”“像本人一样说话”等系统元叙事。

## D018 — 开发过程中的提问边界
**状态：Accepted**

AI 可自行处理低风险实现细节。

以下必须向主人确认：
- 权限边界；
- 默认联系人策略；
- 隐私 / 数据保留规则；
- 高影响身份规则；
- 难回滚的数据结构；
- 会改变 RP 如何代表主人行事的产品规则。

## D019 — 当前五版本不扩张到其他项目
**状态：Accepted**

当前阶段只做 ReplyPilot。暂不合并花了吗、FRIDAY Core、其他 Monitor 产品或自研基础模型。
