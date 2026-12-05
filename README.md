# 轻聊 QingLiao

一个轻量的 iOS 微信第三方客户端，界面使用 iOS 26/27 的 Liquid Glass。只做这几件事：

- 和好友、群聊收发**文字**
- 收发**图片**、**视频**
- **接收并播放语音**

除此之外的功能都没有做（朋友圈、红包、转账、表情包、文件、通话等）。

## 两种连接方式

| | 网页版协议（默认） | iLink Bot（官方） |
|---|---|---|
| 接口 | `wx.qq.com` 网页版 / UOS 桌面模式 | `ilinkai.weixin.qq.com`（腾讯为 OpenClaw 开放的 ClawBot 接口） |
| 能聊的对象 | **你所有的好友和群** | 只有**发给 ClawBot 的消息**（ClawBot 是扫码后出现的一个独立联系人） |
| 能否主动发起 | 可以，从通讯录选人 | 不行，只能回复对方先发来的消息（需要 `context_token`） |
| 账号风险 | 非官方客户端，有被限制的可能 | 官方接口，风险最低 |
| 语音 | 网页版返回 MP3，直接播放 | 多为 SILK 编码，iOS 不能直接播；有转写时显示文字 |

调研结论：iLink Bot API 登录后拿到的是一个 `xxx@im.bot` 的 **Bot 身份**。`getupdates` 只返回别人发给这个 Bot 的消息，接口里也没有好友列表、群列表或历史消息。所以它**做不到**「用自己的号和好友、群聊天」，只适合做一个低风险的「消息转发入口」。要和好友、群正常聊天，只能用网页版协议。App 里两种都做了，可以在登录页或设置里切换，两边的聊天记录分开保存。

### 网页版登录不了怎么办

很多号登录网页版会提示「为了你的帐号安全，此微信号已不允许登录网页微信」。这时可以在登录页右上角的「登录设置」里打开 **UOS 桌面模式**，并填入 `extspam` 值（从开源项目的 UOS 补丁中获取，例如 wechaty-puppet-wechat）。打开后，登录请求会模拟统信 UOS 桌面版微信。

### 同一台手机怎么扫码

微信和本 App 在同一台 iPhone 上时：点「存到相册」→ 打开微信「扫一扫」→ 右上角从相册选择这张图。也可以「分享」到另一台设备上显示再扫。登录过一次后，会话过期时会先尝试「免扫码登录」，只要在手机上点确认。iLink 模式的二维码可以直接点「在微信中打开」。

## 降低风控的做法

- 网页版只发和官方网页版一样的请求，请求头、参数、长轮询节奏都和网页版一致。不批量拉取、不群发、不做任何自动化操作。
- 能恢复会话就不重新扫码（凭据存在钥匙串，仅本机）。
- 出错时退避重试，不会高频请求。
- iLink 的请求头和 `base_info.channel_version` 与官方 openclaw-weixin 插件对齐。

即便如此，第三方客户端仍有被限制的可能，请自行评估。

## 编译运行

需要 **Xcode 27**（工程的部署目标是 iOS 27.0）。

1. 用 Xcode 打开 `QingLiao.xcodeproj`
2. 在 Signing & Capabilities 里选你的 Team，把 Bundle Identifier `com.example.qingliao` 改成你自己的
3. 选真机运行

工程用的是文件夹同步（Xcode 16+），往 `QingLiao/` 里加文件不需要改工程。如果暂时只有 Xcode 26，把部署目标改成 26.0 也能编译，用到的 Liquid Glass API 都是 iOS 26 就有的。

每次推送，GitHub Actions 会在 macOS 上做一次模拟器编译（`.github/workflows/build.yml`）。

## 代码结构

```
QingLiao/
  App/            入口、根视图、Toast
  Core/           通用模型、后端协议、HTTP、钥匙串、AES-ECB、媒体缓存
  WebWeChat/      网页版协议：扫码/免扫码登录、webwxinit、通讯录、synccheck+webwxsync、收发文字/图片/视频、下载语音/图片/视频
  ILink/          iLink Bot：扫码绑定、getupdates 长轮询、sendmessage、CDN 上传下载（AES-128-ECB）
  Store/          ChatStore：会话、消息、未读、本地记录
  Views/          登录、会话列表、聊天、媒体查看、设置
```

## 已知限制

- iOS 会在 App 进入后台后暂停网络长连接，所以后台收不到消息，也没有推送。回到前台后会自动补收（网页版靠 SyncKey，iLink 靠 `get_updates_buf` 游标）。
- 网页版每次重新扫码登录，好友和群的 ID 都会变。App 会按名字把旧的本地记录挪到新会话上，重名时可能挪不上。
- iLink 的 SILK 语音暂不能播放。
- 网页版和 iLink 的协议都不是公开文档，腾讯随时可能修改。

## 参考

- [Tencent/openclaw-weixin docs/protocol.md](https://github.com/Tencent/openclaw-weixin/blob/main/docs/protocol.md)
- [epiral/weixin-bot protocol-spec](https://github.com/epiral/weixin-bot/blob/main/docs/protocol-spec.md)
