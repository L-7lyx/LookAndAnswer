# LookAndAnswer

一个**自己能逐行审计**的 macOS 小应用：只 “看并回答”。



* 用 Apple **ScreenCaptureKit** 只截「当前窗口」或你**框选的区域**（单帧，不录屏、不录音）。

* 用 Apple **Vision&#x20;**`RecognizeTextRequest` 在**本机**提取文字；只有确实需要看图时，才把截图交给多模态模型。

* 用原生 AppKit 悬浮面板显示答案：半透明、小尺寸（380×210）、**不激活应用、不抢当前焦点**。面板里只有三样：细状态行（右侧带 **⋯ 操作菜单 / ⚙ 设置 / ✕ 隐藏** 三个小按钮）、**可选中复制**的回答框、底部输入框；输入框右键也能弹出同样的菜单，拖面板空白处即可移动。

* 菜单栏一个总开关：左键显示 / 隐藏，右键菜单里可手动暂停、打开设置、**退出**。

* 对屏幕共享 / 录屏隐身（可选，默认开）：同 pluely（Tauri content protection）的做法，把本应用窗口的 `NSWindow.sharingType` 设为 `.none`；悬浮面板、设置窗口、框选遮罩都不会出现在捕获画面里（有效范围见第 3 节，macOS 15+ 有已知限制）。

* 默认**不保存**截图和历史；可配置暂停名单，进入会议、屏幕共享、密码管理器时**自动暂停**；另有「仅允许白名单」模式。

* 第一版只 “看并回答”：**不自动点击、不输入、不操作电脑**。

参考了开源项目 [pluely](https://github.com/iamsrikanthnani/pluely) 的「小悬浮层 + 自带模型 Key + 即时问答」形态，以及它对屏幕共享 “隐身” 的做法（content protection）。仍然保留自己的底线：检测到会议、屏幕共享、密码管理器就自动暂停；不保存历史；本机 OCR 优先。



***

## 1. 它做什么、不做什么

**做：**



| 能力     | 实现                                                                                                                                                                        |
| ------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 截当前窗口  | `SCContentFilter(desktopIndependentWindow:)` + `SCScreenshotManager.captureImage`，只截最近激活的外部应用的主窗口                                                                         |
| 截框选区域  | 全屏半透明遮罩拖出矩形，`SCContentFilter(display:excludingWindows:)` + `configuration.sourceRect`，并把本应用窗口排除在截图外                                                                       |
| 本机 OCR | `RecognizeTextRequest`（Vision 新 Swift API，macOS 15+），中英双语、`.accurate`，结果按阅读顺序拼接                                                                                           |
| 看图才发图  | 默认只发 OCR 文字；用户勾选「带截图」，或 OCR 有效字符 < 24 且设置开启「自动附带」时才附带截图（可关闭）                                                                                                              |
| 悬浮面板   | `NSPanel` 子类（380×210）：`.nonactivatingPanel`、`.statusBar` 层级、`.canJoinAllSpaces`、`.fullScreenAuxiliary`、`becomesKeyOnlyIfNeeded = true`、`NSVisualEffectView(.hudWindow)` + 0.9 透明度。内容只有状态行 + 回答框（`NSTextView`，只读但可选中复制）+ 输入框；输入框右键菜单含「看当前窗口 / 框选区域 / 附带截图 / 停止 / 隐藏并清空 / 设置… / 退出」 |
| 总开关    | 菜单栏图标左键切换面板；右键菜单：显示 / 隐藏、手动暂停、对屏幕共享隐身、设置、退出；全局快捷键 `⌃⌥A`                                                                                                                   |
| 共享隐身   | `CapturePrivacy.swift`：把 `NSWindow.sharingType` 在 `.none`（隐身）与 `.readOnly`（正常）间切换，应用到悬浮面板、设置窗口、框选遮罩；与 pluely / Electron 的 content protection 同一机制                                                                   |
| 自动暂停   | `PausePolicy` 纯函数 + `PrivacyMonitor` 监听 `NSWorkspace` 的前台 / 启动 / 退出通知；每次截图前再复查一次                                                                                          |
| 不落盘    | 截图、OCR 文本、回答只存在于一次运行的内存里；隐藏、自动暂停、手动暂停、退出都会取消任务并清空界面；网络用 ephemeral `URLSession`（无缓存、无 Cookie）                                                                              |

**不做（第一版边界）：**



* 不自动点击、不输入、不控制鼠标键盘：源码里没有 `CGEvent`、`AXUIElement`、`NSPasteboard`、`Process`、`NSAppleScript`。

* 不录音、不采集系统音频、不持续录屏：ScreenCaptureKit 每次只取**一帧**，`capturesAudio = false`。

* 不能**可靠地**防住现代录屏：按 pluely 同款方式设置了 `NSWindow.sharingType = .none`，但 Apple 把它标为 legacy，在 macOS 15 之后基于 ScreenCaptureKit 的录屏 / 会议共享 / 系统截图中可能仍能拍到本应用窗口（详见第 3 节）。本应用不会为此使用私有 API 或注入其他进程。

* 不保存截图、OCR 文本、对话历史、使用统计；没有遥测，没有中间服务器。

* 不读取剪贴板、不监听键盘内容（全局快捷键只用 Carbon `RegisterEventHotKey` 注册一个组合键，不申请 “辅助功能” 权限）。



***

## 2. 数据流（审计主线）



```
左键菜单栏 / ⌃⌥A / 输入框回车 / 输入框右键菜单
          │
          ▼
  PrivacyMonitor.refresh() ──► PausePolicy.evaluate()
          │                         │
          │ 暂停                    │ 允许
          ▼                         ▼
  自动隐藏面板 + 清空        ScreenCaptureKit 截 1 帧（仅内存）
  禁用按钮 + 取消任务               │
  不截图、不联网                    ▼
                          Vision RecognizeTextRequest 本机 OCR（不出本机）
                                    │
                  ┌─────────────────┴─────────────────┐
                  │ 默认：只发 OCR 文字                 │ 需要看图时：
                  │ （请求体里没有 image_url）           │ 用户勾选「带截图」或 OCR 太少且开启自动附带
                  ▼                                     ▼
        POST {BaseURL}/chat/completions     同一接口，多一个 data:image/jpeg;base64 块
                  │                                     │
                  └─────────────────┬───────────────────┘
                                    ▼
                      回答显示在面板；来源行注明“仅发送 OCR 文字 / 已附带截图”
                      隐藏 / 暂停 / 退出 / 下次运行 → 取消任务、清空内存
```

### 数据存在哪里？



| 数据                    | 存在哪                                                                   | 何时清除                       | 用户怎么控制                          |
| --------------------- | --------------------------------------------------------------------- | -------------------------- | ------------------------------- |
| 截图（`CGImage`）         | 仅进程内存（一次运行的闭包 + 本地变量）                                                 | 运行结束、隐藏、暂停、退出即释放           | 不勾「带截图」就不出本机（OCR 太少时自动附带可在设置关闭） |
| OCR 文本、回答             | 仅内存 + 面板 `NSTextView`（可选中复制，复制由你自己按 ⌘C）                          | 隐藏面板 / 自动暂停 / 手动暂停 / 退出时清空 | Esc 或菜单栏图标隐藏；输入框右键菜单「停止」中断进行中的请求 |
| 发给模型的内容               | 你配置的 Base URL                                                         | 不经任何第三方中转                  | 每次运行后来源行会写明是否附带了截图              |
| 设置（Base URL、模型、名单、开关） | `UserDefaults`（`lookAndAnswer.*` 共 8 个键）                              | 手动改回或删除                    | 设置窗口                            |
| API Key               | 本机文件 `~/Library/Application Support/LookAndAnswer/api-key.txt`（0600，仅当前用户可读，不外传、不同步） | 设置里「清除已保存的 Key」或手动删文件 | 设置窗口                            |
| 窗口位置、上次问题             | 不保存（仅本次进程内存）                                                          | 隐藏面板即清空问题和回答               | —                               |

> 提醒：只要你让应用「看并回答」，OCR 文本（或你主动 / 自动附带的截图）就会发给你在设置里填的那个模型接口。这是这个应用唯一的外发数据。想完全离线，可以把 Base URL 指向本机 Ollama / LM Studio（如 
>
> `http://127.0.0.1:11434/v1`
>
> ），API Key 留空。

### 审计时可以直接复查的源码事实



```
cd LookAndAnswer
# 全仓库里与持久化/网络/输入注入相关的调用（应只有下面这些）
grep -rnE "FileManager|\.write\(|Data\(contentsOf|UserDefaults|SecItem|URLSession|CGEvent|AXUIElement|NSPasteboard|AVCapture|Process\(|NSAppleScript|WKWebView|WKScript" Sources
# 隐身功能只调用公开属性，没有私有 API / 进程注入
grep -rn "sharingType" Sources
```

实际命中只有：



* `AnswerEngine.swift`：`URLSessionConfiguration.ephemeral` + `URLSession(configuration:)`（唯一的网络出口）

* `Settings.swift`：`UserDefaults`（只存 8 个普通设置键，不存截图 / 历史）

* `KeychainStore.swift`：`SecItemCopyMatching / SecItemUpdate / SecItemAdd / SecItemDelete`（只存一个 API Key）

没有文件写入、没有 `FileManager`、没有剪贴板、没有事件注入、没有 WebView、没有启动子进程。



***

## 3. 自动暂停与白名单

判定顺序（`PausePolicy.evaluate`，纯函数，已单测）：



1. **只要运行就暂停**名单里的应用出现在运行列表中 → 暂停。默认是屏幕共享 / 远程控制类：`com.apple.ScreenSharing`、TeamViewer、AnyDesk、RealVNC、Chrome Remote Desktop。

2. **前台时暂停**名单里的应用是当前前台应用（排除本应用自己）→ 暂停。默认包含：

* 密码管理器：1Password、Bitwarden、LastPass、Keychain Access、KeePassXC、Dashlane、`com.apple.SecurityAgent`

* 会议 / 通话：Zoom、Microsoft Teams、FaceTime、Webex、腾讯会议、飞书、钉钉、微信、Slack

* 屏幕共享客户端：系统「屏幕共享」、TeamViewer、AnyDesk、RealVNC、Chrome Remote Desktop

1. 打开「仅允许白名单内的应用」后，前台应用不在白名单中 → 暂停。

2. 否则允许。

补充机制：



* **每次截图前都重新判定一次**，不只依赖通知缓存的状态。

* 暂停时：取消进行中的任务、清空并隐藏悬浮面板、禁用输入框、菜单栏图标变成 `eye.slash`；右键菜单顶部显示暂停原因。

* 手动暂停：右键菜单 →「手动暂停自动回答」。

* 设置保存后立即生效，并马上重新判定。

**已知边界（如实说明）：**



* 浏览器里的会议（Google Meet、腾讯会议网页版、飞书网页版）在系统看来就是 Chrome/Safari 进程，不会命中名单。请在设置里把它们加进「前台时暂停」，或打开**仅允许白名单**模式（只把你要用来看资料的应用放进白名单），或手动暂停。

* 会议软件只在后台 / 托盘运行、或窗口最小化时，前台名单不会触发。屏幕共享 / 远程控制已经放进「只要运行就暂停」；如果你希望开着 Zoom 就一直暂停，可以把 `us.zoom.xos` 也加进第二个列表（代价是它开着时无法提问）。

* macOS 的系统密码弹窗（`SecurityAgent`）在默认前台名单里，但系统不总把它当成普通前台应用；需要更强保证时请用白名单模式。

* 不检测锁屏 / 睡眠；多显示器框选只支持在同一块屏幕内拖选；OCR 语言固定为简体中文 + 英文；需要 macOS 15 及以上（Vision 新 `RecognizeTextRequest` Swift API）。

### 对屏幕共享 / 录屏隐身（pluely 同款 content protection）

* **做法**：同 pluely（Tauri `Window.setContentProtected(true)`）/ Electron `setContentProtection(true)`——在 macOS 上底层就是设置窗口的 `NSWindow.sharingType = .none`（关闭时为 `.readOnly`）。实现在 `CapturePrivacy.swift`（`AppSettings.windowSharingType`），没有私有 API、没有进程注入、没有 hook。
* **作用范围**：悬浮面板、设置窗口、框选时的全屏遮罩（`PanelController.applyWindowSharingType`、`SettingsWindowController.applyWindowSharingType`、`RegionSelector.begin(windowSharingType:)`）。
* **开关**：右键菜单栏图标 →「对屏幕共享 / 录屏隐身」，或在设置窗口勾选「对屏幕共享 / 录屏隐身」；**默认开启**，保存后立即生效，不需要重启。
* **已知限制（如实说明）**：
  * Apple 把 `sharingType` 标为 legacy，主要对旧式 `CGDisplayStream` / 部分截图工具有效；macOS 15 Sequoia 起，基于 ScreenCaptureKit 的录屏软件（Zoom / Teams / OBS / QuickTime 新版本）和系统截图**可能仍能拍到**本应用窗口。macOS 15+ 没有公开 API 能可靠阻止 ScreenCaptureKit 捕获，本应用不打算用私有手段绕过。
  * 系统录屏指示灯照样会亮；防不住外部相机 / HDMI 采集。
  * 隐身只隐藏**本应用自己的窗口**，不会隐藏你正在看的东西，也不影响本应用自己的截图流程（本应用截图时本来就会把自身窗口排除）。
* **边界与礼仪**：这个开关是为了让你在被录屏时不必手动关闭面板，**不是用来在会议、面试、考试中隐瞒使用**。进入会议 / 屏幕共享软件时自动暂停仍然生效；在要求申报 AI 使用的场合，隐身不代表合规。

* 默认名单里的 Bundle ID 是常见写法，个别应用版本可能不同，可在设置里核对修改。查看某个 App 的 Bundle ID：

  `mdls -name kMDItemCFBundleIdentifier /Applications/1Password.app`（或 `osascript -e 'id of app "Zoom"'`）。



***

## 4. 构建与运行

环境要求：macOS 15+，安装了 Xcode 或 Command Line Tools。本项目在 **macOS 27.2.1 / Swift 6.4.2（仅 Command Line Tools）/arm64** 上实测编译通过。



```
cd LookAndAnswer
./scripts/setup_local_signing.sh   # 只需一次：创建固定本地签名证书 “LookAndAnswer Local Signer”
./scripts/build_app.sh             # 编译 release、组装并签名 → dist/LookAndAnswer.app
open dist/LookAndAnswer.app
```

首次使用：



1. 菜单栏出现**眼睛图标**（没有 Dock 图标，`LSUIElement = true`）。

2. 点「看当前窗口」或按 `⌃⌥A`，系统会弹出屏幕录制授权 → 到 **系统设置 → 隐私与安全性 → 屏幕与系统音频录制** 打开 **LookAndAnswer**（可能需要退出后重新打开应用）。

3. 右键菜单栏图标 → **设置…**，填写：

* **Base URL**：OpenAI 兼容接口，例如 `https://api.openai.com/v1`；本地模型可填 `http://127.0.0.1:11434/v1`（Ollama）或 LM Studio 的地址。

* **模型**：例如 `gpt-4o-mini` 等支持图片输入（`image_url`）的模型；只发文字时用纯文本模型也可以。

* **API Key**：只写入本机文件 `~/Library/Application Support/LookAndAnswer/api-key.txt`（权限 0600，仅当前用户可读）；本地接口可留空。

* 自动暂停名单、白名单、OCR 太少时自动附带截图的开关、**对屏幕共享 / 录屏隐身**开关（默认开）。

> **为什么不再出现“开关明明开着，却提示没有权限”**：以前是 ad-hoc 签名，每次重新编译 CDHash 都会变，macOS 把新二进制当成另一个应用。现在 `build_app.sh` 默认使用本地固定证书 `LookAndAnswer Local Signer`（`setup_local_signing.sh` 创建的 10 年自签代码签名证书，只导入登录钥匙串；Private Key 不进仓库），签名里的 designated requirement 变成 `identifier "com.lookandanswer.app" and certificate root = H"…"`，重新编译后录屏授权继续有效。
>
> 如果换了证书或删掉过证书，第一次授权仍需要：系统设置 → 隐私与安全性 → 录屏与系统录音 → 把 LookAndAnswer 关一下再打开（或 − 移除后用 + 重新添加 `dist/LookAndAnswer.app`）→ 退出并重开应用。
>
> 想用 Apple 开发者证书时照旧：`SIGN_ID="Apple Development: 你的名字 (TEAMID)" ./scripts/build_app.sh`。
>
> 撤销本地证书：`security delete-certificate -c "LookAndAnswer Local Signer"`。
>
> **API Key 为什么不再放钥匙串**：本机是自签名证书，钥匙串条目的访问控制绑定二进制 cdhash，每次重新编译都会弹系统密码框，没法稳定复用。现在存在 `~/Library/Application Support/LookAndAnswer/api-key.txt`（权限 0600、目录 0700，仅当前用户可读）。要清掉：设置里点「清除已保存的 Key」或直接删文件；脚本写入：`open -n -g -W dist/LookAndAnswer.app --args --import-api-key-file <只含 Key 的临时文件>`，写完删除临时文件。

### 使用方式



| 操作                    | 效果                                      |
| --------------------- | --------------------------------------- |
| 左键点菜单栏眼睛图标            | 显示 / 隐藏面板（隐藏并清空）                        |
| 右键点菜单栏图标              | 菜单：显示 / 隐藏、手动暂停、对屏幕共享 / 录屏隐身、设置…、退出       |
| `⌃⌥A`                 | 显示面板并直接「看当前窗口」                          |
| 输入框回车 / 右键菜单「看当前窗口」   | 截最近激活的外部应用的最大窗口 → 本机 OCR → 回答           |
| 右键菜单「框选区域」            | 全屏遮罩拖一个矩形 → 只截这一块（Esc 或误点取消）            |
| 面板输入框                 | 输入题目或问题（如「第 3 题选什么」），模型把 OCR 文字当作题干/材料并直接给出答案与步骤；留空则用默认题目「请解答屏幕上的题目：先给出最终答案，再写出关键步骤；如果是选择题，请给出正确选项和理由」 |
| 输入框**右键**              | 菜单：看当前窗口 / 框选区域 / 附带截图（勾选 = 强制把截图发给模型；不勾时只有 OCR 少于 24 字符且开启自动附带才会发图）/ 停止 / 隐藏并清空 / **设置…** / 退出 |
| 面板右上角 `⋯` `⚙` `✕`     | `⋯` 弹出操作菜单（内容同上）；`⚙` 打开设置窗口；`✕` 隐藏并清空 |
| 回答框文字                 | 只读但**可选中**：鼠标拖选或 ⌘A 全选，⌘C 复制（右键文本也有系统自带「拷贝」菜单） |
| 拖面板空白处 / 状态行          | 移动面板位置                                 |
| 停止（右键菜单）/ 隐藏 / 暂停 / 退出 | 立刻取消进行中的截图、OCR 或网络请求                    |
| `Esc`（面板可见时，任意焦点）       | 隐藏并清空（面板显示期间临时注册无修饰键 Esc 全局热键，隐藏即注销） |

面板是 `.nonactivatingPanel`：**显示时不会激活本应用、不会抢走当前应用的焦点**；只有你主动点回答框或输入框时，面板才临时接收键盘（此时原应用标题栏仍保持激活样式）。打开设置窗口或进入框选时本应用会临时激活，结束后自动把焦点还给之前的应用。



***

## 5. 代码地图



```
LookAndAnswer/
├── Package.swift                         SwiftPM 清单（macOS 15+，Swift 5 语言模式）
├── Resources/Info.plist                  LSUIElement=true，Bundle ID com.lookandanswer.app
├── scripts/
│   ├── build_app.sh                      编译 + 组装 .app + 签名（默认用固定本地证书）
│   ├── setup_local_signing.sh            一次性地创建/导入本地固定签名证书
│   ├── run_tests.sh                      运行 Swift Testing 测试（兼容仅 CLT）
│   └── mock_openai_server.py             本地 mock，验证请求体有没有带图
├── Sources/LookAndAnswer/
│   ├── main.swift                        NSApplication 入口（另含 --import-api-key-file 维护命令）
│   ├── AppController.swift               总管：菜单栏总开关、面板、运行状态机、暂停联动、设置窗口
│   ├── FloatingPanel.swift               NSPanel 子类 + 面板 UI（半透明 380×210：状态行 + ⋯/⚙/✕ 按钮、可复制的回答框、带右键菜单的输入框、空白处拖动）
│   ├── RegionSelector.swift              全屏框选遮罩、坐标换算
│   ├── ScreenCapturer.swift              ScreenCaptureKit：窗口 / 区域，只截一帧
│   ├── TextRecognizer.swift              Vision RecognizeTextRequest + 阅读顺序整理
│   ├── AnswerEngine.swift                PromptBuilder、图片压缩、OpenAI 兼容请求、ephemeral 会话
│   ├── PausePolicy.swift                 纯函数暂停策略（黑名单、运行即暂停、白名单）
│   ├── PrivacyMonitor.swift              NSWorkspace 监听 + 记录最近外部应用
│   ├── Settings.swift                    默认值、AppSettings、SettingsStore、名单解析
│   ├── CapturePrivacy.swift              content protection：hideFromScreenCapture → NSWindow.SharingType
│   ├── SettingsWindowController.swift    设置窗口
│   ├── APIKeyStore.swift                 API Key 的本机文件读写（api-key.txt，0600）
│   ├── GlobalHotKey.swift                Carbon 全局快捷键 ⌃⌥A
│   └── Models.swift                      CapturedImage / OCRResult / RegionSelection / 错误文案
└── Tests/LookAndAnswerTests/CoreLogicTests.swift   32 个测试（Swift Testing）
```

审计建议顺序（`Sources/` 约 2700 行，含注释与空行）：



1. **有没有偷偷存 / 传**：`AnswerEngine.swift` 的 `ask` + `makeEphemeralSession`；`Settings.swift` 的 `Keys`；`KeychainStore.swift`。

2. **什么时候暂停**：`PausePolicy.swift`（60 行）+ `PrivacyMonitor.swift`；再搜调用点 `ensureAllowed`、`effectiveDecision`（`AppController.swift`）。

3. **面板为什么抢不到焦点**：`FloatingPanel.swift` 顶部的 `FloatingPanel` 类（初始化参数、`becomesKeyOnlyIfNeeded`、`orderFrontRegardless`）。

4. **截图截了什么**：`ScreenCapturer.swift` 两个函数；`RegionSelector.swift` 的坐标换算。

5. **发图条件**：`PromptBuilder.shouldAttachImage`（`AnswerEngine.swift`）；`AppController.askModel` 的忙碌状态文案。

6. **会不会操作电脑**：上面那一条 `grep` 命令，结果里只有 `URLSession` / `UserDefaults` / `SecItem`。

7. **隐身做了什么**：`CapturePrivacy.swift`（不到 20 行）；再 `grep -rn "sharingType" Sources` 看它只在四处出现：面板、设置窗口、框选遮罩、应用控制。



***

## 6. 测试



```
./scripts/run_tests.sh
```

本机实测：**32 个测试 / 8 个套件全部通过**（其中 2 个网络链路测试需要本地 mock 服务，不设环境变量时自动跳过，见下）。测试使用 Swift 6 自带的 Swift Testing（`import Testing`），因为这台机器只有 Command Line Tools、没有 `XCTest.framework`。`run_tests.sh` 会在检测到 CommandLineTools 时显式补上 Swift Testing 的宏插件路径（这是 CLT 下 SwiftPM 增量构建的一个小坑）。

覆盖内容：



* **PausePolicy**：Zoom / 密码管理器在前台暂停；屏幕共享在运行即暂停；普通应用允许；大小写不敏感；白名单模式；黑名单优先；前台为空不崩。

* **SettingsStore**：无存储时用默认值；名单解析（注释、空行、转小写、去重）；显式空列表不会回退成默认名单；读写往返；保存会发通知；隐身开关默认开、关闭后可读回，并正确映射到 `NSWindow.SharingType`（`.none` / `.readOnly`）。

* **PromptBuilder**：`shouldAttachImage` 四种组合；系统提示词只在附带截图时提到截图，并要求以用户输入的问题为准直接给答案（选择题写选项和理由、忽略界面噪声）；用户问题在前、OCR 题干在后；OCR 为空占位；超过 12000 字符截断。

* **AnswerEngine 请求体**：文本请求的 JSON 里**没有** `image_url` / `data:image` / `base64`；附带截图时恰好一个 `image_url` data URL；Base URL 自动补 `/chat/completions`；非法 URL 报错。

* **本机 OCR**：用 CoreText 渲染「Hello Screen 2026」到 `CGImage`，真实调用 `RecognizeTextRequest` 并断言识别出 `Hello` 和 `2026`（本机实测通过）。

* **ImageEncoder**：生成合法 JPEG。

* **网络链路（可选，需本地 mock）**：



```
python3 scripts/mock_openai_server.py 18765 &          # 只监听 127.0.0.1
MOCK_OPENAI_URL=http://127.0.0.1:18765/v1 ./scripts/run_tests.sh
# 断言 mock 服务端看到：只发文字时 IMG=no；带截图时 IMG=yes；路径、模型、Authorization 正确
kill %1
```

**没有被自动化测试覆盖、需要手动验收的部分**：真实 TCC 屏幕录制授权与 ScreenCaptureKit 实际截图（需要你在系统设置里点 “允许”）、悬浮面板的视觉效果与 “不抢焦点”、框选遮罩的鼠标交互、真实模型返回质量。建议按下面清单过一遍。

### 手动验收清单



1. 构建并打开 `.app` → 菜单栏出现眼睛图标，Dock 没有图标。

2. 打开任意有文字的窗口（如 Safari 文章）→ 按 `⌃⌥A` → 首次弹出录屏授权；授权后重启应用 → 面板出现，状态依次显示「正在捕获当前窗口… / 正在本机 OCR / 正在请求模型」→ 回答出现；底部来源行显示「仅发送 OCR 文字」（若 OCR 少于 24 字符则显示「已附带截图」）。

3. 面板显示时，原应用标题栏仍保持激活状态（焦点没被抢走）；点面板输入框之前直接打字不会进到面板里。

4. 点面板右上角 `⋯`（或在输入框上右键）→ 菜单出现 → 点「框选区域」→ 全屏压暗、十字光标 → 拖一个矩形 → 回答；再操作一次按 Esc → 状态「已取消框选」。

5. 点面板右上角 `⚙` → 设置窗口出现（面板先收起）；关掉设置窗口后焦点回到原应用。再点 `⋯` 勾选「附带截图」问一次 → 来源行显示「已附带截图」；再右键取消勾选后恢复正常。回答出现后，用鼠标拖选回答文字 → ⌘C → 粘贴到别处，内容应完整可复制。

6. 把 Zoom 或 1Password 切到前台 → 面板自动消失、菜单栏图标变成带斜杠的眼睛；右键菜单显示「已暂停：… 在前台」；点菜单栏图标只能看到暂停状态，按钮为灰色；切回普通应用后恢复。

7. 设置里打开「仅允许白名单内的应用」，名单只填一个应用 → 切到别的应用即暂停；关掉开关恢复。

8. 点「停止」或隐藏面板 → 请求被取消，回答、问题、来源行全部清空；退出应用后无残留进程。

9. 面板显示时用系统截图（`⌘⇧4` 或 `⌘⇧5` 录屏）拍下整个屏幕 → 画面里**看不到**悬浮面板和设置窗口；右键菜单取消「对屏幕共享 / 录屏隐身」后再试 → 面板重新出现。再用 Zoom / OBS 等 ScreenCaptureKit 软件测一次，确认你所用版本是否仍能拍到（macOS 15+ 很可能拍到，见第 3 节说明）。

10. （可选）设置里填本地 `http://127.0.0.1:11434/v1` + Ollama 模型、Key 留空 → 完全离线可用。



***

## 7. 与 pluely 的差异（为什么这样取舍）



|          | pluely                              | LookAndAnswer                                       |
| -------- | ----------------------------------- | --------------------------------------------------- |
| 技术栈      | Tauri + Rust + React                | 原生 Swift（AppKit + ScreenCaptureKit + Vision），无第三方依赖 |
| 形态       | 约 10MB 悬浮层，自带 API Key、多模型、语音输入、历史记录 | 单文件可执行的小面板，只做「看并回答」                                 |
| 屏幕共享时    | 主打「对屏幕共享 / 录屏不可见」（Tauri content protection：`sharingType = .none`） | 同样提供 content protection（默认开，可关）；同时检测到会议 / 共享 / 密码管理器自动暂停；如实标注 macOS 15+ 的 legacy 限制 |
| 屏幕内容交给模型 | 截图 + 多模态                            | 先本机 OCR，默认只发文字，需要看图才发截图                             |
| 历史       | 持久化对话历史                             | 默认不保存，隐藏即清空                                         |
| 源码状态     | 早期 GPL-3.0 开源，v1 之后改为闭源二进制分发        | 本目录全部源码可审计                                          |

参考来源：[Pluely GitHub](https://github.com/iamsrikanthnani/pluely)、[Pluely 发布页](https://pluely.com/releases/app-v0.1.0)、[Reepo：Pluely 项目说明](https://www.reepo.dev/repo/iamsrikanthnani/pluely)、[Final Round AI：Pluely v1 起改为闭源二进制](https://www.finalroundai.com/blog/open-source-cluely-clones)。

Apple 文档：[ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit)、[RecognizeTextRequest](https://developer.apple.com/documentation/vision/recognizetextrequest)。



***

## 8. 故障排查



| 现象                                  | 原因 / 处理                                                              |
| ----------------------------------- | -------------------------------------------------------------------- |
| 菜单栏是 `eye.slash`，点面板按钮是灰的           | 正在自动暂停（菜单或面板状态行有原因）或手动暂停了；切回普通应用或在右键菜单取消手动暂停                         |
| 提示没有 “屏幕录制” 权限（系统设置里开关是开着的）       | 说明当前二进制的签名和授权时不一致（旧 ad-hoc 构建或重新签过名）。到 系统设置 → 隐私与安全性 → 录屏与系统录音：先把 LookAndAnswer 开关关一下再打开，或 − 移除后用 + 重新添加 `dist/LookAndAnswer.app`；然后退出并重开应用。已用固定本地证书后，正常重新编译不需要再做这一步 |
| 系统还弹旧钥匙串条目的密码框（以前版本留下的） | 新版本 API Key 已改存本机文件，不再读钥匙串；把旧条目删掉即可：`security delete-generic-password -s com.lookandanswer.app -a llm-api-key` |
| 截图失败 / 找不到窗口                        | 目标应用可能已最小化或没有普通窗口；改用「框选区域」                                           |
| HTTP 401 / 403                      | 检查设置里的 API Key、Base URL、模型名                                          |
| HTTP 404                            | Base URL 是否少写了 `/v1` 之类的版本段（应用会自动补 `/chat/completions`）              |
| `⌃⌥A` 没反应                           | 被别的应用占用；菜单栏图标仍然可用。想换快捷键改 `AppController.swift` 里的 `kVK_ANSI_A` / 修饰键 |
| 重新编译后权限失效                           | 先确认 `./scripts/build_app.sh` 输出里签名的身份是 `LookAndAnswer Local Signer`（不是 `-`）；否则运行 `./scripts/setup_local_signing.sh` 后重编并重新授权一次 |
| 开了隐身，Zoom / 录屏里仍看得到面板              | macOS 15+ 的 ScreenCaptureKit 可能忽略 `sharingType = .none`（legacy API，pluely / Electron 同款限制）；系统截图通常有效；无法防摄像头 / HDMI 采集 |
| 运行测试报 `TestingMacros ... not found` | 用 `./scripts/run_tests.sh` 而不是直接 `swift test`（CLT 下需手动补插件路径）         |



***

## 9. 版本

`0.1.3` — 设置入口改回**面板右上角按钮**：`⋯`（操作菜单）/ `⚙`（设置）/ `✕`（隐藏并清空），输入框右键菜单继续保留（并修好非激活面板右键弹不出菜单的问题）；API Key 从钥匙串改存本机 0600 文件 `~/Library/Application Support/LookAndAnswer/api-key.txt`，重新编译不再弹系统密码框。

`0.1.2` — 面板精简为 380×210 的半透明回答框 + 输入框（设置/框选/附带截图/停止/退出都收到输入框右键菜单），回答文字可选中复制；拖动空白处移动；修复 `Esc` 隐藏（面板可见时临时注册全局 Esc 热键）；默认提示词改为「答题助手」；改用本地固定证书签名，解决每次重新编译后“录屏权限开关开着却提示没有权限”；新增 `--import-api-key-file` 维护命令用于重建钥匙串条目。

`0.1.1` — 加入对屏幕共享 / 录屏隐身（pluely 同款 `NSWindow.sharingType = .none`，默认开启，可在右键菜单或设置关闭）。

`0.1.0` — 第一版：只看并回答。没有自动操作、没有历史、没有遥测。