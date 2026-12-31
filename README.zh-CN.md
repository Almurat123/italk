<div align="center">
  <p><a href="README.md">English</a> · <strong>简体中文</strong></p>
  <img src="apps/iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="iTalk" width="88" />
  <h1>iTalk</h1>
  <p><strong>自己的模型，自己的设备，一个原生 AI 工作空间。</strong></p>
  <p>用语音或文字对话，运行本地模型，也可以连接自己的模型接口。<br />为 iPhone 和 Apple 芯片 Mac 打造，采用 SwiftUI 与 Liquid Glass 原生设计。</p>
  <p>
    <a href="https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/iTalk-Desktop-0.1.0-beta.1-arm64.dmg"><img src="https://img.shields.io/badge/%E4%B8%8B%E8%BD%BD%20Mac%20%E7%89%88-007AFF?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="下载 Mac 版" /></a>
    <a href="#安装"><img src="https://img.shields.io/badge/iOS%20%E6%BA%90%E7%A0%81%E5%AE%89%E8%A3%85-24292F?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="iOS 源码安装" /></a>
  </p>
  <p><a href="#功能">功能</a> · <a href="#技术架构">技术架构</a> · <a href="#安装">安装</a> · <a href="#连接自己的模型">模型与接口</a> · <a href="#配对你的-mac">远程智能体</a> · <a href="https://github.com/Almurat123/italk/releases/latest">发布版本</a></p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/product/images/platforms-dark.png" />
    <img src="docs/product/images/platforms-light.png" alt="iTalk 桌面端、iPhone 语音模式与原生交互式对话的真实截图" width="100%" />
  </picture>
  <p><sub>macOS 26+ · iOS 26+ · watchOS 配套源码 · 自定义 Apache 风格许可证</sub></p>
</div>

## 获取 iTalk

| 平台 | 获取方式 |
| :--- | :--- |
| **Mac**（Apple 芯片） | [下载桌面预览版](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/iTalk-Desktop-0.1.0-beta.1-arm64.dmg) · [校验文件](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/SHA256SUMS.txt) |
| **iPhone** | [使用 Xcode 从源码安装](#安装) |
| **Apple Watch** | 提供配套应用源码；真机功能仍在验证中。 |

桌面预览版未经 Apple 公证，公开版本不包含模型权重、接口密钥、托管账号或可直接安装的 iOS IPA 文件。

## 功能

iTalk 是一个原生 AI 客户端和智能体工作空间，而不是另一个固定的聊天机器人。它把模型选择、语音输入、上下文管理、交互界面与设备工具拆成独立能力：同一个对话可以在不同模型之间选择，也可以在用户授权后调用设备能力。重点是让人的意图和设备操作衔接起来，同时让用户知道数据去了哪里。

### 01 · 从说话到完成任务

语音球不是独立的对话模式。语音转录与文字输入共用会话，用户可以编辑识别内容，再继续输入、附加图像或查看历史。界面采用 SwiftUI 原生组件和 Liquid Glass 设计，以较低的交互成本切换输入方式和模型。

<table>
  <tr>
    <td align="center" width="33%"><a href="docs/product/images/voice.jpg"><img src="docs/product/images/voice.jpg" width="230" alt="语音交互" /></a><br /><strong>语音交互</strong><br /><sub>动态语音球与语音状态。</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/composer.jpg"><img src="docs/product/images/composer.jpg" width="230" alt="文字输入" /></a><br /><strong>文字输入</strong><br /><sub>模型、输入与附件选项。</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/history.jpg"><img src="docs/product/images/history.jpg" width="230" alt="会话历史" /></a><br /><strong>会话历史</strong><br /><sub>返回之前的对话。</sub></td>
  </tr>
</table>


语音输入使用 AVAudioEngine 与 SpeechAnalyzer；会话协调器负责音频生命周期、中断和每轮转录。播放由语音合成模块处理，根据所选能力使用本地或配置的服务。音频中断不会自动恢复麦克风采集；识别文本也不等同于已经授权执行的操作。

### 02 · 模型自由与交互式界面

用户可以根据性能、隐私和任务类型选择模型。不是每个模型都需要通过云端，也不是每一个模型都具备工具调用或图像输入能力。运行时依据模型声明的能力选择适用路径。

<table>
  <tr>
    <td align="center" width="33%"><a href="docs/product/images/local-models.jpg"><img src="docs/product/images/local-models.jpg" width="230" alt="本地模型库" /></a><br /><strong>本地模型库</strong><br /><sub>按设备能力选择并下载模型。</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/providers.jpg"><img src="docs/product/images/providers.jpg" width="230" alt="自定义接口" /></a><br /><strong>自定义接口</strong><br /><sub>自行配置服务地址和凭证。</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/chat.jpg"><img src="docs/product/images/chat.jpg" width="230" alt="交互式回答" /></a><br /><strong>交互式回答</strong><br /><sub>对话中直接展示结构化控件。</sub></td>
  </tr>
</table>

支持的生成式界面不只是文字或 Markdown：模型可返回带状态的结构化界面，由应用呈现表单、滑块等控件，并把明确的用户操作交还给运行时。支持范围由当前渲染器和模型能力决定。

### 03 · 原生桌面与设备协作

<img src="docs/product/images/mac-desktop.png" alt="iTalk Mac 原生桌面端真实界面" width="100%" />

Mac 端提供独立的对话、模型与语音工作空间，并可作为配对手机的远程智能体主机。远程执行在目标设备发生，而不是将整个电脑环境复制到手机端。文件、浏览器和电脑交互仍受主机策略与系统授权限制。

<table>
  <tr>
    <td align="center" width="50%"><a href="docs/product/images/privacy.jpg"><img src="docs/product/images/privacy.jpg" width="270" alt="隐私设置" /></a><br /><strong>隐私设置</strong><br /><sub>管理历史、记忆与共享。</sub></td>
    <td align="center" width="50%"><a href="docs/product/images/permissions.jpg"><img src="docs/product/images/permissions.jpg" width="270" alt="工具权限" /></a><br /><strong>工具权限</strong><br /><sub>控制智能体可使用的设备能力。</sub></td>
  </tr>
</table>

以上是实际应用截图：iPhone 模拟器演示及 Mac 公开预览版的空白工作区。部分开发预览界面与公开版本存在差异；不包含私人对话或凭证。技术流程图为原创说明素材，并非运行截图。

## 技术架构

<img src="docs/product/visuals/architecture-zh.svg" alt="iTalk 客户端、智能体、模型与设备能力架构" width="100%" />

系统的核心是把交互层、推理层和执行层分离。界面负责输入与显示，智能体运行时负责上下文、模型调用和工具协调，工具在具备授权的目标环境中执行。这样模型提供商的切换不要求重写原生界面或全部设备能力。

### 模型适配与上下文

| 层级 | 实现与作用 |
| :--- | :--- |
| 客户端 | SwiftUI / 原生 Apple 框架处理会话、语音、模型选择与界面 |
| 模型路由 | [Provider.swift](Packages/AgentRuntime/Sources/AgentRuntime/Provider.swift) 定义与模型服务无关的统一接口及能力 |
| 端侧推理 | [LocalInference](Packages/LocalInference) 提供本地推理相关实现，另有 Apple Foundation Models 适配 |
| 云端接口 | [CloudGatewayProvider.swift](Packages/AgentRuntime/Sources/AgentRuntime/CloudGatewayProvider.swift) 接入兼容网关 |
| 上下文 | [ContextManager.swift](Packages/AgentRuntime/Sources/AgentRuntime/ContextManager.swift) 处理消息预算与上下文整理 |
| 工具合约 | [Tools.swift](Packages/AgentRuntime/Sources/AgentRuntime/Tools.swift) 描述工具参数、能力及权限类别 |

### 智能体如何执行任务

<img src="docs/product/visuals/agent-loop-zh.svg" alt="智能体规划、权限确认、执行、记录与继续的循环" width="100%" />

1. 从会话与任务目标构建模型上下文，并选择可用工具。
2. 模型产生回复或请求工具；运行时验证参数、策略与权限，必要时等待用户确认。
3. 工具执行结果作为新的上下文和可见事件返回，而不是直接视为任务成功。
4. 运行时根据结果继续、检查或结束任务。

[Runner.swift](Packages/AgentRuntime/Sources/AgentRuntime/Runner.swift) 组织运行流程；[ExecutionJournal.swift](Packages/AgentRuntime/Sources/AgentRuntime/ExecutionJournal.swift) 记录操作开始、完成、失败或结果未知等状态；[Store.swift](Packages/AgentRuntime/Sources/AgentRuntime/Store.swift) 提供运行记录存储。[Events.swift](Packages/AgentRuntime/Sources/AgentRuntime/Events.swift) 定义界面可消费的事件。

远程任务的 [执行循环](remote/agent/src/agent/loop.mjs) 在模型步骤及工具结果后保存状态。恢复时只对缺失结果的只读操作进行重试，结果未知的写操作应标记中断并要求检查，避免重复执行。服务端 [v2 接口](server/src/v2/app.mjs) 包含按事件序号恢复的 SSE 流及幂等设计。这些机制不能保证所有网络或模型故障都可无损恢复，也不是无限运行承诺。

### 配对设备与电脑交互

<img src="docs/product/visuals/remote-agent-zh.svg" alt="设备配对、通信、授权与主机执行流程" width="100%" />

配对使用二维码、Ed25519 身份指纹和签名握手，并核对双方的安全码。连接支持局域网 HTTPS、Iroh 及可选的中继隧道；客户端对配对证书进行固定校验。远程请求由主机执行并遵守主机政策，涉及系统权限时仍需使用者授权。公开版未配置托管中继；远程连通性取决于用户环境。

相关实现：[配对](remote/agent/src/pairing.mjs) · [客户端](Packages/RemoteAgent/Sources/RemoteAgent/Client.swift) · [权限协调](remote/agent/src/permission-coordinator.mjs) · [Mac 电脑交互](apps/MacDesktop/Sources/DesktopCuaRuntime.swift)。

### 生成式界面（GenUI）

<img src="docs/product/visuals/genui-zh.svg" alt="从模型结构化输出到原生界面与用户操作" width="100%" />

模型通过受支持的协议描述控件和初始状态，应用解析、规范化与验证后再交给原生渲染器。比如一个简单的滑块可以这样描述：

```json
{"id":"demo","state":{"amount":50},"root":{"type":"slider","label":"数值","bind":"amount","min":0,"max":100,"step":1}}
```

以上为说明性示例。控件交互可更新本地状态；触发模型或设备工具时仍需经过对应的动作与授权流程，不将模型输出当作设备指令直接运行。

相关实现：[界面协议](Packages/AgentRuntime/Sources/AgentRuntime/GenUIWireProtocol.swift) · [解析与验证](Packages/AgentRuntime/Sources/AgentRuntime/GenUICore.swift) · [界面状态](Packages/AgentRuntime/Sources/AgentRuntime/GenUIProjection.swift) · [iOS 渲染](apps/iOS/GenerativeUI.swift) · [交互界面技能](remote/agent/skills/interactive-ui)。

### Apple 原生能力

[AppleSkills](Packages/AppleSkills) 包含日历、联系人、健康、闹钟、文件、媒体、地点及家庭等工具实现。系统授权与智能体操作授权是两层不同的限制。语音相关实现见 [LocalSpeechInput.swift](apps/iOS/LocalSpeechInput.swift)、[VoiceSessionCoordinator.swift](Packages/AssistantCore/Sources/AssistantCore/VoiceSessionCoordinator.swift) 与 [NeuralSpeech](Packages/NeuralSpeech)。


## 安装

### macOS

需要搭载 Apple 芯片的 Mac，系统为 macOS 26 或更高版本。

1. 将 [DMG 安装包](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/iTalk-Desktop-0.1.0-beta.1-arm64.dmg) 与 [SHA-256 校验文件](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/SHA256SUMS.txt) 下载至同一个目录。
2. 在下载目录执行以下命令校验文件：

    ```sh
    shasum -a 256 -c SHA256SUMS.txt
    ```

3. 打开 DMG，将 **iTalk Desktop** 拖入“应用程序”。
4. 启动 iTalk，选择本地模型或连接自己的模型服务。

> [!IMPORTANT]
> 公开桌面预览版使用临时签名，未使用 Developer ID 签名，也未经 Apple 公证，macOS 可能阻止启动。核验校验值并确认信任本项目后再使用，不要关闭系统全局安全保护。安装包已在隔离工作区验证启动，尚未逐项验证所有模型和远程功能。

### iPhone 与 Apple Watch

需要 Xcode 27、Swift 6 和 iOS 26+；手表配套应用面向 watchOS 26+。本次版本不提供公开 TestFlight 链接或可直接安装的 IPA。

```sh
git clone https://github.com/Almurat123/italk.git
cd italk
xcodebuild -downloadComponent MetalToolchain
open iTalk.xcodeproj
```

在 Xcode 选择 `iTalk` 运行方案以及 iPhone 或模拟器。如需真机安装，在“签名与功能”中选择自己合法的开发团队，然后按 **⌘R** 编译运行。如果添加了源码文件，可使用 `node scripts/generate-project.mjs` 重新生成工程。

<details>
<summary>从源码构建 Mac 桌面端</summary>

打开 `apps/MacDesktop/iTalkDesktop.xcodeproj`，选择 `iTalkDesktop` 运行方案。开发版签名与打包脚本为 `scripts/build-mac-desktop.sh`，需要 Node.js 22.13+、npm、Rust/Cargo，以及自己的有效 Apple Development 签名身份。源码不包含任何签名证书。

</details>

## 连接自己的模型

| 使用方式 | 操作方法 |
| :--- | :--- |
| **本地推理** | 打开模型中心，下载适合设备性能的模型。Mac 上的 MLX 本地推理已有验证，iPhone 的模型覆盖范围仍在验证中。 |
| **直接连接服务商** | 在支持的版本中填写自己的服务凭证，例如 DeepSeek、阿里云百炼、智谱、月之暗面、火山方舟、MiniMax。 |
| **通用兼容接口** | 通过自托管网关配置自己的服务地址、模型和密钥，支持兼容 OpenAI Responses 或 Chat Completions 的接口。 |

<details>
<summary>自托管模型网关（Node.js 22.13+）</summary>

```sh
cd server
npm ci
cp .env.example .env
# 在本地填写 CLIENT_TOKEN、MODEL_PROTOCOL、MODEL_BASE_URL、
# MODEL_ID、MODEL_API_KEY 和所需的账号权限范围。
npm start
```

配置客户端可访问的 HTTPS 地址及有效账号令牌。根据服务商要求，将 `MODEL_PROTOCOL` 设置为 `responses` 或 `chat-completions`。确认服务商支持图片输入后，再开启 `MODEL_SUPPORTS_IMAGES=true` 并配置相应账号权限。网关具有用量记录与收据验证基础设施，但不提供托管额度，也尚未验证正式生产计费。

[服务端配置模板](server/.env.example)

</details>

## 配对你的 Mac

1. 打开 iTalk Desktop，按需初始化本地连接服务。
2. 在 Mac 选择“设备 → 连接手机”，或在设置中打开配对页面。
3. 打开 iPhone iTalk 的“我的电脑”，扫描二维码并核对两端显示的安全码。
4. 只授予当前任务所需的系统权限。

公开托管转发服务未配置。配对及远程智能体运行取决于网络连通性与用户自己的转发配置，不会绕过系统安全保护。

## 隐私与安全

本地工作流程支持端侧推理与语音。云端处理使用你配置的服务商或网关，工具访问、数据共享、历史记录和记忆分别控制。公开 iPhone 版的图片发送需要逐次确认，将图片缩放至最长 1280 像素，并在重新编码为 JPEG 时移除原始元数据；图片对话保留在内存中，不写入已保存的历史。网关不会在对话记录中存储提示词和图片原文，外部服务商的数据保留取决于其自身政策。请勿公开接口密钥或令牌。

<details>
<summary>项目目录结构</summary>

| 路径 | 用途 |
| :--- | :--- |
| [`apps/iOS`](apps/iOS) · [`apps/Shared`](apps/Shared) | iPhone 原生界面与共用组件 |
| [`apps/MacDesktop`](apps/MacDesktop) | Mac 工作空间及本地运行环境 |
| [`apps/Watch`](apps/Watch) | 手表配套应用 |
| [`Packages`](Packages) | 智能体运行时、MLX 推理、语音及 Apple 工具 |
| [`remote/agent`](remote/agent) | 配对设备智能体、通信、技能及权限 |
| [`server`](server) | 自托管模型网关 |

</details>

## 参与贡献与开源协议

欢迎提交问题反馈和参与代码贡献。反馈时请提供系统版本、复现步骤和公开版本信息，不要上传密钥或私人对话。新发布的 iTalk 原创内容采用 [带 No Claude 排除条款的自定义 Apache 风格许可证](LICENSE)。该协议不是标准 Apache 2.0，也不是 OSI 认可的开源许可证。该条款针对 Anthropic 及其自动化系统保留相关权利；独立用户仍可在遵守条款的前提下使用自己选择的工具。此前已授予的 Apache 2.0 权利以及第三方许可证保持不变；参见 [NOTICE](NOTICE) 和 [原始 Apache 2.0 正文](LICENSE-APACHE-2.0.txt)。

## 星标趋势

如果 iTalk 对你有帮助，欢迎给项目点亮星标。

<a href="https://www.star-history.com/#Almurat123/italk&amp;Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date&amp;theme=dark" />
    <img alt="iTalk GitHub 星标历史趋势图" src="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date" width="100%" />
  </picture>
</a>
