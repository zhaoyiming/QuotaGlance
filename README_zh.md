# AIprogress

[English](README.md) · **简体中文**

在 Mac 桌面查看 Codex 和 Antigravity 的剩余额度、重置时间，以及 DeepSeek API 余额。支持小号和中号原生小组件。

[安装](#安装)　·　[数据来源](#数据来源)　·　[桌面刷新](#桌面刷新)　·　[重置通知](#codex-系统通知)　·　[凭据与隐私](#凭据与隐私)　·　[开发与验证](#开发与验证)

![小号与中号小组件，使用模拟额度和余额](docs/images/widget-preview.png)

*预览使用模拟数据。百分比表示剩余额度，横杠表示服务未返回对应的额度或重置时间。*

重置时间按北京时间显示。小号在进度条下显示时分，明天标作「明01:35」，更晚的日期标作「1/2 18:59」。中号和主应用同时显示重置时刻和倒计时。「待刷新」表示已到重置时刻，仍在等待新的额度数据。

## 数据来源

| 服务 | 显示内容 | 使用前准备 |
| --- | --- | --- |
| OpenAI Codex | 5 小时、每周额度与重置时间 | 在本机登录 Codex，通过 `account/rateLimits/read` 查询 |
| Google Antigravity | Gemini 和 Claude/GPT 共享额度分别显示 | 在本机登录 `agy`，确认 `agy usage --json` 可用 |
| DeepSeek | API 账户余额 | 在应用内配置 API Key |

“Claude/GPT 共享”指 Antigravity 账户内的额度池，无需单独的 Claude 订阅。应用只提供这三项服务。升级时会过滤旧来源，保留原有密钥。

## 安装

需要 macOS 14 或更高版本，以及带 Swift 6 工具链的完整 Xcode。当前提供源码，供本机编译使用。

```sh
git clone https://github.com/zhaoyiming/AIprogress.git
cd AIprogress
open AIprogress.xcodeproj
```

1. 在 Xcode 的 **Signing & Capabilities** 中，为 `AIprogress`、`QuotaWidget` 和 `PlanQuery` 三个 target 选择自己的同一个开发团队。仓库没有预填签名信息。
2. 回到终端，在仓库目录运行 `LOCAL_COMPACT=1 ./scripts/install.sh`。脚本按本机架构构建、验证签名并安装到 `/Applications`。更新时请先退出旧版 AIprogress。
3. 在应用中启用需要的数据源。右键点按桌面，选择**编辑小组件**，搜索 **AIprogress** 并添加。

## 桌面刷新

桌面小组件右下角的刷新按钮会直接查询已启用的来源。主应用完全退出后也能刷新，无需打开窗口。手动刷新时，Codex、Antigravity、余额和已启用的预告并行查询。主应用在后台时会接手订阅和预告查询。主应用完全退出时，小组件通过内置查询服务按需启动一次无窗口任务。任务只处理当前刷新请求，查完自行退出，无需登录项或常驻进程。若未能接手，小组件会自行完成查询。

订阅查询成功交接后，桌面取到余额即可恢复操作。底部「订阅更新中」表示仍在等待订阅结果。若只有一项订阅先返回，会显示「Codex 已更新」或「Antigravity 已更新」。更新提示最多显示 15 秒。每项结果取回后立即保存。主窗口可见时，窗口逐项更新，桌面合并订阅更新请求以减少系统限流。实际显示时间由 macOS 调度。若刷新中断，两分钟内再次加载小组件会补查缺失的订阅。

主应用和小组件对同一种订阅共用查询，主窗口会采用桌面较新的有效余额，避免重复联网。Antigravity 返回完整有效的额度后即可展示，无需等待查询进程退出。底部「订阅」取各订阅中最早的成功时间，「余额」单独显示 DeepSeek 最近的成功时间。订阅查询失败时保留上次结果。余额查询失败时桌面提示检查密钥、访问受限或刷新失败，应用内保留带时间的历史余额。

### DeepSeek 余额

在 DeepSeek [开放平台](https://platform.deepseek.com/) 创建 API Key 后，粘贴到应用设置并点「验证并保存」。只有官方余额接口返回可解析的余额才会保存新 Key。输入框留空时可用「测试连接」检查已存 Key。修改输入、验证失败或关闭窗口都会保留原 Key。

### Codex 重置预告

中号「订阅总览」只显示 Tibo（[@thsottiaux](https://x.com/thsottiaux)）仍有效的 Codex 额度、增额和重置预告。点标题查看原帖。预告时间区间来自 [codex-reset.com](https://codex-reset.com/)。公开分发版在预告旁提供来源链接。预告和对应的系统通知同时显示原时区和北京时间。例如美西时间 12/29 00:00 – 12/30 00:00 对应北京时间 12/29 16:00 – 12/30 16:00，具体时刻未定。未提供时区时按 UTC 对照，没有截止时间时只标发帖时间。个人 5 小时和每周重置时间仍取自本机订阅。没有预告时自动收起。

可右键编辑小组件，关闭「Tibo 额度预告（中号）」。主应用运行时，只要开启中号预告栏或新重置预告通知，就约每小时并行检查一次 [动态列表](https://codex-reset.com/api/feed) 和 [重置预报](https://codex-reset.com/api/forecast)。按发布时间选取有效预告，撤回、已兑现及纯概率推算不触发提醒。点桌面或主应用的刷新按钮会立即检查预告。两端共用最近结果，按[接口要求](https://codex-reset.com/developers)在 60 秒内合并请求，并遵守服务端指定的重试时间。每次发出请求后，下一次自动检查安排在约一小时后。请求不附带账号、凭据或用量。单一接口失败时仍使用另一接口的结果，为衔接下一轮检查，预告最多保留到本机成功检查后 65 分钟，且不超过来源最近抓取后 70 分钟。窗口结束即隐藏。

### Codex 系统通知

在主应用中点「开启两项通知」并允许 macOS 发送通知。之后可以分别开关这两项提醒。

- **新重置预告**只提醒启用后 Tibo 新发布且仍有效的重置预告，按原帖去重。只要开启此通知，主应用和桌面小组件就会在刷新时检查公开的预告接口，即使中号预告栏已隐藏。增额和额度发放消息仅供查看。
- **我的 Codex 额度已重置**只比较本机当前登录的 Codex 账号查询到的 5 小时和每周额度。剩余比例回升到满额，或回升且重置窗口已向后移动时发送。两个窗口一起恢复只发一条。仅倒计时归零、第三方确认、查询失败或 Antigravity 变化都不会触发。关闭 Codex 来源时暂停个人提醒。

除预告中额外显示的原时区以外，所有时间均使用北京时间。通知随刷新发送，完全退出主应用后由桌面小组件按 macOS 调度检查，休眠或断网会延迟提醒。主应用和小组件共用本机的 `codex-alerts-v1.json`，保存开关、上次 Codex 额度、预告编号和待发提醒，不含凭据。可点「测试桌面通知」检查桌面小组件的通知通道。

### 自动刷新

主应用运行时约每 2 分钟查询 Codex，每 5 分钟查询 Antigravity，唤醒后补查已到期的数据。窗口关闭后仍可在后台检查，完全退出时由桌面小组件接手。订阅总览和通知开启时，小组件会申请约 5 分钟后重新加载，其他布局约 15 分钟，实际时间由 [WidgetKit 调度](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date)。机器睡眠或系统减少刷新次数时可能更晚。需要立即更新时可以点刷新。

组件通过随扩展打包的 PlanQuery XPC 服务按需调用已登录的官方 CLI。服务只接受预设来源名或本次桌面刷新请求的编号。单项查询只返回额度分组、比例和时间，按需任务直接保存同样的结果，不返回账户或令牌。无需添加登录项。

## 凭据与隐私

- Codex 和 Antigravity 使用本机已登录的命令行工具。小组件读取整理后的额度快照。
- 签名构建可在 Xcode 为主应用和小组件同时启用 **Keychain Sharing**，指定同一访问组 `$(AppIdentifierPrefix)io.github.zhaoyiming.AIprogress.shared` 并匹配签名描述文件。退出旧版，先打开主应用。应用将凭据写入钥匙串并回读验证，确认一致才移除原 JSON。冲突副本会保留。升级时请保持访问组不变。
- 无上述权限的构建沿用本地文件。启用钥匙串后会阻止回退写入。手动输入的 DeepSeek API Key 会以**未加密的 JSON** 存在本机小组件容器的 `credentials.json`，文件权限为 `0600`。同一用户权限下的程序仍可能读取它。请勿将该文件、登录凭据或含真实余额的截图提交到仓库或 Issue。
- 查询时各数据源会访问对应服务。预览脚本使用虚构数据，无需登录。

## 开发与验证

```sh
./scripts/test.sh
swift build
LOCAL_COMPACT=1 NO_SIGN=1 ./scripts/build.sh
./scripts/widget-preview.sh
```

`swift build` 编译共享模块 QuotaCore。`build.sh` 构建完整应用和扩展，输出到 `dist/AIprogress.app`。未签名构建仅用于编译验证，实际添加小组件需要签名。预览图由 `scripts/WidgetPreview/main.swift` 渲染。

## 致谢与许可

本项目基于沈凯（skysh3n）的 [ModelQuotaBar](https://github.com/skysh3n/ModelQuotaBar/tree/19b668a6009c0762392c54df67d8596349a5c44e)，加入了 Codex 和 Antigravity 额度查询、组合小组件和轻量构建选项。保留原作者版权声明，按 [MIT 许可证](LICENSE) 发布。
