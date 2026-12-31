<div align="center">
  <img src="apps/iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="96" height="96" alt="iTalk app icon" />
  <h1>iTalk</h1>
  <p><strong>Your AI. Your models. Your devices.</strong></p>
  <p>A native, local-first AI workspace for iPhone and Mac, built with SwiftUI and Liquid Glass.<br />
  一个从对话到行动的原生 AI 客户端。语音、文字、本地模型、自定义 API 与跨设备协作。</p>
  <p>
    <a href="https://github.com/Almurat123/italk/releases/latest"><img src="https://img.shields.io/github/v/release/Almurat123/italk?include_prereleases&amp;label=Download%20Mac&amp;color=007AFF" alt="Download the latest iTalk release" /></a>
    <a href="#installation"><img src="https://img.shields.io/badge/iOS-26%2B-007AFF?logo=apple&amp;logoColor=white" alt="iOS 26 or later" /></a>
    <a href="#installation"><img src="https://img.shields.io/badge/macOS-26%2B-24292f?logo=apple&amp;logoColor=white" alt="macOS 26 or later" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache%202.0-4b5563" alt="Apache 2.0 license" /></a>
  </p>
  <p><a href="#features">Features</a> · <a href="#installation">Installation</a> · <a href="#connect-your-own-model">Models &amp; API</a> · <a href="#pair-your-mac">Mac Remote Agent</a> · <a href="#star-history">Star History</a></p>
  <a href="#features"><img src="docs/product/images/cover.jpg" width="100%" alt="iTalk product tour showing real iPhone voice and chat interfaces" /></a>
  <br />
  <p><a href="https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/iTalk-Desktop-0.1.0-beta.1-arm64.dmg"><strong>Download iTalk Desktop for Apple Silicon</strong></a> · <a href="https://github.com/Almurat123/italk/releases/latest">Release notes</a> · <a href="https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/SHA256SUMS.txt">SHA-256</a></p>
  <sub>Mac desktop beta · iOS and watchOS source · No bundled subscription, API key, or model weights.</sub>
</div>

## Features

### 01 · One conversation, two ways to talk / 语音与文字

Start speaking with a tap on the animated voice orb, or switch to text without starting a new conversation. The native composer supports editable dictation, multiple images, attachments and long drafts; your history remains easy to search and revisit.

<details><summary>中文介绍</summary>
从语音球开始对话，随时切换文字输入，保留同一段会话与草稿。支持按住说话、修改转录结果、图片输入和可搜索的历史对话。
</details>

<table>
  <tr>
    <td align="center" width="33%"><a href="docs/product/images/voice.jpg"><img src="docs/product/images/voice.jpg" width="220" alt="Voice orb and microphone" /></a></td>
    <td align="center" width="33%"><a href="docs/product/images/composer.jpg"><img src="docs/product/images/composer.jpg" width="220" alt="Native Liquid Glass chat composer" /></a></td>
    <td align="center" width="33%"><a href="docs/product/images/history.jpg"><img src="docs/product/images/history.jpg" width="220" alt="Searchable conversation history" /></a></td>
  </tr>
  <tr><td align="center"><b>Voice</b><br />语音交互</td><td align="center"><b>Native chat</b><br />原生对话</td><td align="center"><b>History</b><br />会话历史</td></tr>
</table>

### 02 · Models you choose / 模型由你选择

Run supported models locally with Apple Silicon and MLX, including downloadable Qwen models, or connect your own cloud model credentials. The app includes supported domestic provider integrations and a self-hosted gateway for OpenAI-compatible Responses and Chat Completions APIs. Use your own service rather than a bundled account or a mandatory subscription.

<details><summary>中文介绍</summary>
模型中心提供本地模型下载和切换，也可以接入自己的服务与 API Key。支持 DeepSeek、阿里云百炼、智谱、月之暗面、火山方舟、MiniMax 等服务的公开集成；通用兼容 API 可通过自托管网关配置。模型支持范围取决于设备、版本和服务商。
</details>

<table>
  <tr>
    <td align="center" width="50%"><a href="docs/product/images/local-models.jpg"><img src="docs/product/images/local-models.jpg" width="230" alt="Available local models with download sizes" /></a></td>
    <td align="center" width="50%"><a href="docs/product/images/providers.jpg"><img src="docs/product/images/providers.jpg" width="230" alt="Provider selection in the development preview" /></a></td>
  </tr>
  <tr><td align="center"><b>Local model library</b><br />本地模型</td><td align="center"><b>Provider settings</b><br />API 服务商（开发版参考）</td></tr>
</table>

### 03 · Interactive answers and everyday tools / 交互式回答

iTalk can display native interactive components inside a conversation, not just plain text. Use supported skills and tools for tasks such as calendar events, reminders, document lookup and image input. Actions involving personal data or system changes stay behind the relevant permissions and confirmation flows.

<table>
  <tr>
    <td align="center" width="33%"><a href="docs/product/images/chat.jpg"><img src="docs/product/images/chat.jpg" width="220" alt="Interactive travel preference controls inside native chat" /></a></td>
    <td align="center" width="33%"><a href="docs/product/images/permissions.jpg"><img src="docs/product/images/permissions.jpg" width="220" alt="System permission controls" /></a></td>
    <td align="center" width="33%"><a href="docs/product/images/privacy.jpg"><img src="docs/product/images/privacy.jpg" width="220" alt="Privacy and data settings" /></a></td>
  </tr>
  <tr><td align="center"><b>Interactive UI</b><br />对话内表单</td><td align="center"><b>Tools &amp; permissions</b><br />工具与权限</td><td align="center"><b>Data controls</b><br />隐私与数据</td></tr>
</table>

### 04 · Native desktop and paired Mac agent / Mac 桌面端与远程 Agent

The Mac app brings the native chat workspace, downloadable model library, voice controls and workspace tools to Apple Silicon. Pair it with the iPhone app via QR code and a verification code to access supported remote-agent capabilities, including permission-gated screen and computer interaction. The desktop app runs locally; the public build does not include a hosted relay or preconfigured credentials.

<p align="center"><a href="docs/product/images/mac-desktop.png"><img src="docs/product/images/mac-desktop.png" width="860" alt="iTalk Desktop running from the public beta DMG in an isolated clean test environment" /></a><br /><sub>iTalk Desktop · Public beta, fresh workspace before choosing a model / 公开 Beta 真机实拍</sub></p>

### 05 · Companion and developer toolkit / 跨端与开发能力

| Capability | What is included |
| :--- | :--- |
| **Native voice** | Mandarin on-device speech recognition, local speech output, hold-to-talk and text/voice switching. |
| **Local inference** | MLX model library and device-dependent model availability. Mac local inference has been exercised; iPhone model coverage is still being validated. |
| **Agent tools** | Permission-gated Apple tools, task handling, bundled skills and a paired Mac agent. |
| **Interactive UI** | Native conversation controls, image attachments, Markdown and supported formula rendering. |
| **Watch companion** | watchOS 26+ companion source. Build support exists; real-watch feature validation is incomplete. |

<sub>All images are captures of an actual running iTalk app, not generated mockups. iPhone screenshots use deterministic demonstration conversations on a simulator; some development-build settings differ from the public checkout. Mac screenshot is from the verified public beta package. No private conversations or credentials are shown.</sub>

## Installation

### macOS · Download and install

**Requirements / 系统要求:** Apple Silicon (M-series), macOS 26 or later.

1. Download the [latest Mac DMG](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/iTalk-Desktop-0.1.0-beta.1-arm64.dmg) and [SHA-256 checksum](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/SHA256SUMS.txt). / 下载并校验安装包。
2. Verify the file in the download directory / 在下载目录校验文件：

   ```sh
   shasum -a 256 -c SHA256SUMS.txt
   ```

3. Open the DMG and drag **iTalk Desktop** into **Applications**. / 打开 DMG 后拖入“应用程序”。
4. Launch iTalk, choose a local model or configure your API, and install/connect the local agent only if you intend to use paired-device features. / 启动后选择本地模型或配置 API；需要跨设备功能时再连接 Agent。

> **Beta notice / 测试版说明:** The Mac build is ad-hoc signed, not Developer ID signed or Apple-notarized. macOS may block launch. Only open it after verifying the checksum and trusting this repository; do not disable system-wide security protections. No model weights or access keys are bundled. The package was verified on Apple Silicon and opened in an isolated test workspace; not every model or remote feature was tested. 未公证测试版，请核验来源与校验值后再使用。

### iOS / watchOS · Build with Xcode

**Requirements / 系统要求:** iOS 26+, watchOS 26+ for the companion, Xcode 27 with Swift 6 and Metal Toolchain. This release does not include a public IPA or TestFlight invitation. / 当前提供源码安装，不提供可直接分发的 IPA。

```sh
git clone https://github.com/Almurat123/italk.git
cd italk
xcodebuild -downloadComponent MetalToolchain
open iTalk.xcodeproj
```

1. Select the `iTalk` scheme in Xcode and choose your iPhone or a simulator. / 选择 iTalk scheme 与目标设备。
2. For a physical iPhone, choose your own valid development team under **Signing & Capabilities**, then press **Run (⌘R)**. / 真机安装需使用自己的开发者签名。
3. If you add or remove source files, regenerate the project with `node scripts/generate-project.mjs` (Node.js required). / 修改源码文件结构后再生成 Xcode 工程。

The companion Watch source builds through its associated scheme, but physical-watch acceptance remains incomplete.

### Mac source build · For developers

Use the release above for ordinary installation. Developers can also open `apps/MacDesktop/iTalkDesktop.xcodeproj` and build the `iTalkDesktop` scheme. The existing signed development packaging workflow is `scripts/build-mac-desktop.sh` and requires Node.js 22.13+, npm, Rust/Cargo and an authorized Apple Development signing identity. / 从源码构建 Mac 端需配置上述开发环境和自己的签名证书。

## Connect your own model

There are three ways to get started:

| Mode | Setup |
| :--- | :--- |
| **Local model / 本地模型** | Open the model library, download a supported model that fits your device, then select it for chat. |
| **Direct provider / 自有服务商** | Choose a supported provider in model/API settings, where available, and supply your own API credentials and model. |
| **Self-hosted gateway / 自托管网关** | Configure the generic API endpoint, model, and credentials on a server; connect the client using the gateway's HTTPS URL and account token. |

For the self-hosted gateway, use Node.js **22.13 or later**:

```sh
cd server
npm ci
cp .env.example .env
# Edit .env privately: CLIENT_TOKEN, MODEL_PROTOCOL, MODEL_BASE_URL,
# MODEL_ID, MODEL_API_KEY and any required account scopes.
npm start
```

Use an HTTPS endpoint reachable by the device, and a valid account token. Set `MODEL_PROTOCOL` to `responses` or `chat-completions` as appropriate for your provider. Never commit real API keys or tokens. Image-capable models require `MODEL_SUPPORTS_IMAGES=true` plus the appropriate account scope and user permission; check provider compatibility first. The gateway provides usage accounting and receipt-verification infrastructure, but does not include a hosted account, credits or verified production billing.

[Configuration template](server/.env.example) · [Model and provider walkthrough](docs/product/models.md)

## Pair your Mac

1. Install/open **iTalk Desktop** and initialize the local connection service if prompted. / 启动 Mac 桌面端并按需初始化连接服务。
2. On the Mac, open **Devices → Connect phone** or the pairing screen in Settings. / 打开连接手机界面。
3. In iPhone iTalk, open **My Computer / 我的电脑**, scan the pairing QR code, and verify the matching security code on both sides. / 扫码配对并核对安全码。
4. Grant only the screen recording, accessibility, microphone or other permissions required for the tasks you intend to use. / 只授权当前需要的权限。

Use a trusted network. The public managed relay is unconfigured; QR pairing and remote-agent use depend on network reachability and your own relay configuration. The app does not bypass macOS or iOS security protections. / 公共版本不内置托管转发服务，远程连接取决于网络及用户配置。

## Privacy and security

- The local-first workflow supports on-device inference and voice features; cloud processing uses the provider or gateway you configure.
- Supported cloud/tool data-sharing and system permissions are controlled separately. Local memories and conversation history have their own controls.
- The iPhone public image flow re-encodes images as JPEG, strips original metadata, caps size at 1280 px, and requires per-turn confirmation for image sends. Image turns remain in memory and are excluded from saved local history in this snapshot.
- Gateway requests do not store prompt/image bodies in its own turn records; the external provider's handling depends on the service you choose.
- No private credentials, proprietary forwarding configuration, or hosted account are included in the repository or public Mac package.

[Privacy walkthrough](docs/product/privacy.md) · [Conversation walkthrough](docs/product/conversations.md)

## Repository

| Directory | Purpose |
| :--- | :--- |
| [`apps/iOS`](apps/iOS) + [`apps/Shared`](apps/Shared) | Native iPhone SwiftUI app and shared surfaces |
| [`apps/MacDesktop`](apps/MacDesktop) | Native Mac desktop app and local runtime |
| [`apps/Watch`](apps/Watch) | watchOS companion |
| [`Packages`](Packages) | Agent runtime, local MLX inference, speech, Apple tools and remote-agent client |
| [`remote/agent`](remote/agent) | Paired-device agent, tools, permissions and transport |
| [`server`](server) | Self-hosted model API gateway |

Issues and contributions are welcome. Please include your OS version, reproduction steps and public-build details when reporting a problem. Never attach secrets or personal conversations.

## License

Apache 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE) for license and third-party attribution.

## Star History

If iTalk is useful to you, consider starring the project. / 如果 iTalk 对你有帮助，欢迎点亮 Star。

<a href="https://www.star-history.com/#Almurat123/italk&amp;Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date&amp;theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date&amp;theme=light" />
    <img alt="iTalk GitHub star history chart" src="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date" width="100%" />
  </picture>
</a>
