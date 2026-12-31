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
  <p><a href="#功能">功能</a> · <a href="#安装">安装</a> · <a href="#连接自己的模型">模型与接口</a> · <a href="#配对你的-mac">远程智能体</a> · <a href="https://github.com/Almurat123/italk/releases/latest">发布版本</a></p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/product/images/platforms-dark.png" />
    <img src="docs/product/images/platforms-light.png" alt="iTalk 桌面端、iPhone 语音模式与原生交互式对话的真实截图" width="100%" />
  </picture>
  <p><sub>macOS 26+ · iOS 26+ · watchOS 配套源码 · Apache 2.0 开源协议</sub></p>
</div>

## 获取 iTalk

| 平台 | 获取方式 |
| :--- | :--- |
| **Mac**（Apple 芯片） | [下载桌面预览版](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/iTalk-Desktop-0.1.0-beta.1-arm64.dmg) · [校验文件](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/SHA256SUMS.txt) |
| **iPhone** | [使用 Xcode 从源码安装](#安装) |
| **Apple Watch** | 提供配套应用源码；真机功能仍在验证中。 |

桌面预览版未经 Apple 公证，公开版本不包含模型权重、接口密钥、托管账号或可直接安装的 iOS IPA 文件。

## 功能

- **语音与文字，共享同一段对话。** 点击动态语音球开始说话，随时切换文字输入，编辑语音转录、添加图片，或返回之前的对话。
- **模型由你选择。** 通过 MLX 下载支持的本地模型，也可以配置自己的云端 AI 服务，不必绑定指定的模型或服务商。
- **交互式对话。** 在聊天中展示支持的表单、控件、Markdown 和公式，配合权限控制下的工具，协助日历、提醒事项、文件等日常任务。
- **原生 Mac 工作空间。** 独立桌面客户端支持本地模型管理、自定义服务商、语音、工作区工具及可搜索的历史对话。
- **跨设备智能体。** 通过二维码与安全码配对 iPhone 和 Mac，使用支持的远程电脑交互功能，并遵守网络和系统权限限制。
- **本地优先的隐私控制。** 自主选择哪些数据可以提供给云端服务、工具能访问什么，以及是否保留历史对话和记忆。

### 功能界面

<table>
  <tr>
    <td align="center" width="33%"><a href="docs/product/images/local-models.jpg"><img src="docs/product/images/local-models.jpg" width="215" alt="本地模型下载列表" /></a><br /><strong>本地模型</strong><br /><sub>选择并下载支持的模型。</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/chat.jpg"><img src="docs/product/images/chat.jpg" width="215" alt="对话内的原生交互表单" /></a><br /><strong>交互式对话</strong><br /><sub>在同一段会话中完成操作。</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/privacy.jpg"><img src="docs/product/images/privacy.jpg" width="215" alt="隐私与数据控制" /></a><br /><strong>隐私控制</strong><br /><sub>自主决定数据保留与共享范围。</sub></td>
  </tr>
</table>

[语音与对话导览](docs/product/conversations.md) · [模型与接口导览](docs/product/models.md) · [隐私与权限导览](docs/product/privacy.md)

<sub>以上均为运行中的真实应用截图：iPhone 模拟器演示及 Mac 公开预览版的空白工作区。部分开发预览与公开版本界面存在差异，不包含私人对话或密钥。</sub>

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

欢迎提交问题反馈和参与代码贡献。反馈时请提供系统版本、复现步骤和公开版本信息，不要上传密钥或私人对话。项目采用 [Apache 2.0 开源协议](LICENSE)，第三方署名见 [NOTICE](NOTICE)。

## 星标趋势

如果 iTalk 对你有帮助，欢迎给项目点亮星标。

<a href="https://www.star-history.com/#Almurat123/italk&amp;Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date&amp;theme=dark" />
    <img alt="iTalk GitHub 星标历史趋势图" src="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date" width="100%" />
  </picture>
</a>
