<div align="center">
  <p><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>
  <img src="apps/iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="iTalk" width="88" />
  <h1>iTalk</h1>
  <p><strong>Your models. Your devices. One native AI workspace.</strong></p>
  <p>Talk, type, run local models, or connect your own API.<br />Built for iPhone and Apple Silicon Mac with SwiftUI and Liquid Glass.</p>
  <p>
    <a href="https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/iTalk-Desktop-0.1.0-beta.1-arm64.dmg"><img src="https://img.shields.io/badge/Download%20for%20Mac-007AFF?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="Download for Mac" /></a>
    <a href="#installation"><img src="https://img.shields.io/badge/Build%20for%20iOS-24292F?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="Build for iOS" /></a>
  </p>
  <p><a href="#features">Features</a> · <a href="#installation">Installation</a> · <a href="#connect-your-own-model">Models &amp; API</a> · <a href="#pair-your-mac">Remote Agent</a> · <a href="https://github.com/Almurat123/italk/releases/latest">Releases</a></p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/product/images/platforms-dark.png" />
    <img src="docs/product/images/platforms-light.png" alt="Actual iTalk Desktop, native iPhone voice mode and interactive chat" width="100%" />
  </picture>
  <p><sub>macOS 26+ · iOS 26+ · watchOS companion source · Apache 2.0</sub></p>
</div>

## Get iTalk

| Platform | Availability |
| :--- | :--- |
| **Mac** (Apple Silicon) | [Download the desktop beta](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/iTalk-Desktop-0.1.0-beta.1-arm64.dmg) · [Checksum](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/SHA256SUMS.txt) |
| **iPhone** | [Build from source with Xcode](#installation) |
| **Apple Watch** | Companion source included; physical-watch support remains under validation. |

The desktop beta is not Apple-notarized. The public release does not include model weights, API keys, a hosted account, or an installable iOS IPA.

## Features

- **Voice or text, without breaking the conversation.** Talk with the animated voice orb, switch to the native composer, edit dictation, attach images, or pick up a previous thread.
- **Bring your own intelligence.** Download supported MLX models for local inference or configure your own cloud AI service. The model and provider are your choice.
- **Interactive conversations.** Supported forms, controls, Markdown and formulas render within the chat. Permission-gated tools help with reminders, calendars, files and other everyday tasks.
- **Native Mac workspace.** A dedicated desktop client with local model management, configurable providers, voice controls, workspace tools and searchable history.
- **Paired-device Agent.** Connect the iPhone to a Mac with QR pairing and a matching security code. Supported remote computer interaction remains subject to network and system permissions.
- **Local-first privacy controls.** Choose what data is shared with clouds, what tools can access and whether conversation history and memories are saved.

### Inside the app

<table>
  <tr>
    <td align="center" width="33%"><a href="docs/product/images/local-models.jpg"><img src="docs/product/images/local-models.jpg" width="215" alt="Local model download library" /></a><br /><strong>Local models</strong><br /><sub>Choose and download supported models.</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/chat.jpg"><img src="docs/product/images/chat.jpg" width="215" alt="Native interactive form in a conversation" /></a><br /><strong>Interactive chat</strong><br /><sub>Controls and responses in one thread.</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/privacy.jpg"><img src="docs/product/images/privacy.jpg" width="215" alt="Privacy and data controls" /></a><br /><strong>Privacy controls</strong><br /><sub>Review what stays local or is shared.</sub></td>
  </tr>
</table>

[Voice &amp; chat walkthrough](docs/product/conversations.md) · [Model library &amp; APIs](docs/product/models.md) · [Privacy &amp; permissions](docs/product/privacy.md)

<sub>These are actual app captures: iPhone simulator demonstrations and a clean Mac public-beta workspace. Some development-preview screens differ from the public checkout. No personal conversations or credentials are included.</sub>

## Installation

### macOS

Requires an Apple Silicon Mac running macOS 26 or later.

1. Download the [DMG](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/iTalk-Desktop-0.1.0-beta.1-arm64.dmg) and [SHA-256 checksum](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/SHA256SUMS.txt) into the same directory.
2. Verify the download from that directory:

    ```sh
    shasum -a 256 -c SHA256SUMS.txt
    ```

3. Open the DMG and drag **iTalk Desktop** into Applications.
4. Launch iTalk and select a local model or connect your own model service.

> [!IMPORTANT]
> The public Mac beta is ad-hoc signed, not Developer ID signed or notarized. macOS may block launch. Only run it after checking the checksum and trusting the project; do not disable system-wide security protections. The package was tested for startup in an isolated workspace, not every model and remote feature.

### iPhone and Watch

Requires Xcode 27, Swift 6, and iOS 26+; the watchOS companion targets watchOS 26+. There is no public TestFlight link or directly installable IPA in this release.

```sh
git clone https://github.com/Almurat123/italk.git
cd italk
xcodebuild -downloadComponent MetalToolchain
open iTalk.xcodeproj
```

Select the `iTalk` scheme and an iPhone or simulator. For a physical device, choose your own valid development team under **Signing & Capabilities**, then press **Run (⌘R)**. If you add source files, regenerate the project with `node scripts/generate-project.mjs`.

<details>
<summary>Build the Mac desktop app from source</summary>

Open `apps/MacDesktop/iTalkDesktop.xcodeproj` and select the `iTalkDesktop` scheme. The development packaging workflow is `scripts/build-mac-desktop.sh`, which requires Node.js 22.13+, npm, Rust/Cargo, and an authorized Apple Development signing identity. Use your own credentials. No signing identity is distributed with the source.

</details>

## Connect your own model

| Model path | How to start |
| :--- | :--- |
| **Local inference** | Open the model library and download a model that fits your device. Mac MLX inference has been exercised; iPhone model coverage is still being validated. |
| **Direct provider** | Use your own credentials for supported service integrations, including DeepSeek, Alibaba Cloud DashScope, Zhipu, Moonshot, Volcengine, and MiniMax, where available. |
| **Generic compatible API** | Configure your provider's endpoint, model and key through the self-hosted gateway, including OpenAI-compatible Responses or Chat Completions APIs. |

<details>
<summary>Self-host the gateway (Node.js 22.13+)</summary>

```sh
cd server
npm ci
cp .env.example .env
# Edit .env privately: CLIENT_TOKEN, MODEL_PROTOCOL, MODEL_BASE_URL,
# MODEL_ID, MODEL_API_KEY and the required account scopes.
npm start
```

Use an HTTPS address reachable by the client and a valid account token. Set `MODEL_PROTOCOL` to `responses` or `chat-completions` as required by your provider. Configure `MODEL_SUPPORTS_IMAGES=true` and the appropriate account scope only after checking the provider's image support. The gateway includes usage accounting and receipt-verification infrastructure; it does not provide bundled credits or verified production billing.

[Configuration template](server/.env.example)

</details>

## Pair your Mac

1. Open iTalk Desktop and initialize the local connection service when needed.
2. Choose **Devices → Connect phone** on the Mac, or use the pairing screen in Settings.
3. Open the remote-computer screen in iPhone iTalk, scan the QR code, and verify the matching security code on both devices.
4. Grant only the system permissions required for the tasks you want to perform.

The public managed relay is unconfigured. Pairing and remote Agent operation depend on network reachability and your own relay configuration. System security protections are not bypassed.

## Privacy and security

Local workflows support on-device inference and speech. Cloud processing uses your configured provider or gateway. Tool access, data-sharing, history and memory are separately controlled. The public iPhone image flow requests per-turn consent, resizes images to a maximum of 1280 px and removes original metadata during JPEG encoding; image turns are kept in memory and excluded from saved local history. The gateway does not persist prompt or image bodies in turn records; external provider retention depends on its own policies. Never publish API keys or tokens.

<details>
<summary>Project structure</summary>

| Location | Purpose |
| :--- | :--- |
| [`apps/iOS`](apps/iOS) · [`apps/Shared`](apps/Shared) | Native iPhone and shared user interface |
| [`apps/MacDesktop`](apps/MacDesktop) | Mac workspace and local runtime |
| [`apps/Watch`](apps/Watch) | watchOS companion |
| [`Packages`](Packages) | Agent runtime, MLX inference, speech and Apple tools |
| [`remote/agent`](remote/agent) | Paired-device Agent, transport, skills and permissions |
| [`server`](server) | Self-hosted model API gateway |

</details>

## Contributing and license

Issues and contributions are welcome. Please include your OS version, reproduction steps and public-build details without credentials or private conversations. Released under [Apache 2.0](LICENSE); see [NOTICE](NOTICE) for third-party attribution.

## Star History

If iTalk is useful to you, consider giving the project a star.

<a href="https://www.star-history.com/#Almurat123/italk&amp;Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date&amp;theme=dark" />
    <img alt="GitHub star history of iTalk" src="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date" width="100%" />
  </picture>
</a>
