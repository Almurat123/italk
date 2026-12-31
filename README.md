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
  <p><a href="#features">Features</a> · <a href="#architecture">Architecture</a> · <a href="#installation">Installation</a> · <a href="#connect-your-own-model">Models &amp; API</a> · <a href="#pair-your-mac">Remote Agent</a> · <a href="https://github.com/Almurat123/italk/releases/latest">Releases</a></p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/product/images/platforms-dark.png" />
    <img src="docs/product/images/platforms-light.png" alt="Actual iTalk Desktop, native iPhone voice mode and interactive chat" width="100%" />
  </picture>
  <p><sub>macOS 26+ · iOS 26+ · watchOS companion source · Custom Apache-style license</sub></p>
</div>

## Get iTalk

| Platform | Availability |
| :--- | :--- |
| **Mac** (Apple Silicon) | [Download the desktop beta](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/iTalk-Desktop-0.1.0-beta.1-arm64.dmg) · [Checksum](https://github.com/Almurat123/italk/releases/download/v0.7.0-beta.1/SHA256SUMS.txt) |
| **iPhone** | [Build from source with Xcode](#installation) |
| **Apple Watch** | Companion source included; physical-watch support remains under validation. |

The desktop beta is not Apple-notarized. The public release does not include model weights, API keys, a hosted account, or an installable iOS IPA.

## Features

iTalk is a native AI client and Agent workspace, rather than a chatbot tied to a particular model. Model selection, voice input, context management, rendered interfaces and device tools are independent capabilities. Users can choose the appropriate model and, when authorized, let the Agent work with their devices. The aim is to connect human intent to device actions while keeping data flow visible.

### 01 · From conversation to action

Voice is not a separate conversation. Speech transcription and text input share a thread, so you can edit dictation, continue typing, attach images or return to an earlier exchange. Native SwiftUI and Liquid Glass controls keep input and model selection close to the conversation.

<table>
  <tr>
    <td align="center" width="33%"><a href="docs/product/images/voice.jpg"><img src="docs/product/images/voice.jpg" width="230" alt="Voice interaction" /></a><br /><strong>Voice interaction</strong><br /><sub>Animated voice orb and voice state.</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/composer.jpg"><img src="docs/product/images/composer.jpg" width="230" alt="Composer" /></a><br /><strong>Composer</strong><br /><sub>Model, input and attachment controls.</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/history.jpg"><img src="docs/product/images/history.jpg" width="230" alt="Conversation history" /></a><br /><strong>Conversation history</strong><br /><sub>Return to earlier conversations.</sub></td>
  </tr>
</table>


Speech input uses AVAudioEngine and SpeechAnalyzer. The voice session coordinator manages the audio lifecycle, interruptions and per-turn transcripts. Playback uses the speech synthesis component with the selected local or configured service. Interruptions do not automatically restart microphone capture; a transcript is not an authorization to perform actions.

### 02 · Model choice and interactive responses

Choose models according to performance, privacy and task requirements. Not every model needs cloud access, and not every provider supports tools or image input. The runtime routes requests according to declared capabilities.

<table>
  <tr>
    <td align="center" width="33%"><a href="docs/product/images/local-models.jpg"><img src="docs/product/images/local-models.jpg" width="230" alt="Local model library" /></a><br /><strong>Local model library</strong><br /><sub>Download models suited to your device.</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/providers.jpg"><img src="docs/product/images/providers.jpg" width="230" alt="Custom services" /></a><br /><strong>Custom services</strong><br /><sub>Configure your own endpoint and credentials.</sub></td>
    <td align="center" width="33%"><a href="docs/product/images/chat.jpg"><img src="docs/product/images/chat.jpg" width="230" alt="Interactive responses" /></a><br /><strong>Interactive responses</strong><br /><sub>Structured controls inside a conversation.</sub></td>
  </tr>
</table>

Generative UI goes beyond text or Markdown: the model can describe a supported interface with state, the app renders controls such as forms and sliders, and explicit user interactions return to the runtime. Availability depends on the renderer and the model.

### 03 · Native desktop and paired devices

<img src="docs/product/images/mac-desktop.png" alt="Actual native iTalk Mac desktop workspace" width="100%" />

The Mac client has its own conversation, model and voice workspace, and can act as the host for a paired phone. Remote tools execute on that host rather than copying the computer environment onto the phone. Files, browser activity and desktop interaction remain subject to host policy and system permissions.

<table>
  <tr>
    <td align="center" width="50%"><a href="docs/product/images/privacy.jpg"><img src="docs/product/images/privacy.jpg" width="270" alt="Privacy settings" /></a><br /><strong>Privacy settings</strong><br /><sub>Manage history, memory and sharing.</sub></td>
    <td align="center" width="50%"><a href="docs/product/images/permissions.jpg"><img src="docs/product/images/permissions.jpg" width="270" alt="Tool permissions" /></a><br /><strong>Tool permissions</strong><br /><sub>Control access to device capabilities.</sub></td>
  </tr>
</table>

These are actual app captures: iPhone simulator demonstrations and a clean Mac public-beta workspace. Some development-preview screens differ from the public checkout. No personal conversations or credentials are included. Architecture diagrams are original explanatory illustrations, not screenshots.

## Architecture

<img src="docs/product/visuals/architecture-en.svg" alt="iTalk clients, runtime, providers and device capabilities" width="100%" />

The system separates interaction, inference and execution. The interface accepts input and presents results, the runtime manages context and coordinates model and tool calls, and tools execute in an authorized environment. Switching model providers does not require rewriting the native interface or every device integration.

### Model adapters and context

| Layer | Implementation |
| :--- | :--- |
| Native clients | SwiftUI and Apple frameworks handle conversations, voice, model selection and presentation |
| Model abstraction | [Provider.swift](Packages/AgentRuntime/Sources/AgentRuntime/Provider.swift) defines provider-independent interfaces and capabilities |
| Local inference | [LocalInference](Packages/LocalInference) supports local inference; a separate Apple Foundation Models adapter is present |
| Cloud interface | [CloudGatewayProvider.swift](Packages/AgentRuntime/Sources/AgentRuntime/CloudGatewayProvider.swift) connects a compatible gateway |
| Context | [ContextManager.swift](Packages/AgentRuntime/Sources/AgentRuntime/ContextManager.swift) manages message budgets and context preparation |
| Tool contracts | [Tools.swift](Packages/AgentRuntime/Sources/AgentRuntime/Tools.swift) describes tool parameters and permission classes |

### How the Agent runs a task

<img src="docs/product/visuals/agent-loop-en.svg" alt="Agent planning, permission gates, tool execution, logging and continuation" width="100%" />

1. Build model context from the conversation and task, selecting available tools.
2. Receive an answer or tool request; validate arguments, policy and permissions, pausing for approval when needed.
3. Return the tool result as context and a visible event, rather than assuming the task succeeded.
4. Continue, verify or conclude based on the outcome.

[Runner.swift](Packages/AgentRuntime/Sources/AgentRuntime/Runner.swift) coordinates execution. [ExecutionJournal.swift](Packages/AgentRuntime/Sources/AgentRuntime/ExecutionJournal.swift) records started, completed, failed and unknown outcomes. [Store.swift](Packages/AgentRuntime/Sources/AgentRuntime/Store.swift) implements run storage, and [Events.swift](Packages/AgentRuntime/Sources/AgentRuntime/Events.swift) defines events consumed by the interface.

The remote [Agent loop](remote/agent/src/agent/loop.mjs) persists state after model steps and tool results. Recovery can retry a read-only action with a missing result, but unknown write outcomes are interrupted rather than blindly repeated. The server's [v2 routes](server/src/v2/app.mjs) include cursor-based SSE event recovery and idempotency. These mechanisms do not guarantee seamless recovery from every network or provider failure, or unlimited execution.

### Paired-device communication and computer interaction

<img src="docs/product/visuals/remote-agent-en.svg" alt="Device pairing, transport, permission gate and host execution" width="100%" />

Pairing uses a QR code, Ed25519 identity fingerprint and signed handshake, with a matching code on both devices. Connection paths include local HTTPS, Iroh and an optional relay tunnel; the client pins the paired certificate. The host executes remote requests under its own policy, and system permissions still require user consent. The public managed relay is unconfigured, so reachability depends on the user's environment.

Implementation: [Pairing](remote/agent/src/pairing.mjs) · [Client](Packages/RemoteAgent/Sources/RemoteAgent/Client.swift) · [Permission coordinator](remote/agent/src/permission-coordinator.mjs) · [Mac computer interaction](apps/MacDesktop/Sources/DesktopCuaRuntime.swift).

### Generative UI

<img src="docs/product/visuals/genui-en.svg" alt="Structured model output, native rendering and user interactions" width="100%" />

The model describes supported controls and initial state using a structured protocol. The app parses, normalizes and validates the description before presenting it through the native renderer. For example, an illustrative slider:

```json
{"id":"demo","state":{"amount":50},"root":{"type":"slider","label":"Amount","bind":"amount","min":0,"max":100,"step":1}}
```

Control interactions can update local state. Actions that invoke the model or device tools still go through the appropriate action and authorization flow, rather than interpreting model output as executable device commands.

Implementation: [Wire protocol](Packages/AgentRuntime/Sources/AgentRuntime/GenUIWireProtocol.swift) · [Validation](Packages/AgentRuntime/Sources/AgentRuntime/GenUICore.swift) · [UI state](Packages/AgentRuntime/Sources/AgentRuntime/GenUIProjection.swift) · [iOS renderer](apps/iOS/GenerativeUI.swift) · [Interactive UI skill](remote/agent/skills/interactive-ui).

### Native Apple capabilities

[AppleSkills](Packages/AppleSkills) contains device tool implementations for calendars, contacts, health, alarms, files, media, places and home access. System permissions and Agent action approvals are separate controls. Voice implementation: [LocalSpeechInput.swift](apps/iOS/LocalSpeechInput.swift), [VoiceSessionCoordinator.swift](Packages/AssistantCore/Sources/AssistantCore/VoiceSessionCoordinator.swift) and [NeuralSpeech](Packages/NeuralSpeech).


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

Issues and contributions are welcome. Please include your OS version, reproduction steps and public-build details without credentials or private conversations. New original iTalk material is released under the [custom Apache-style license with a No Claude exclusion](LICENSE). This is not the standard Apache-2.0 license or an OSI-approved open source license. The exclusion reserves rights against Anthropic and its systems; independent users may use their chosen tools for their own purposes subject to the terms. Previous Apache-2.0 grants and third-party licenses remain unchanged; see [NOTICE](NOTICE) and the [original Apache-2.0 text](LICENSE-APACHE-2.0.txt).

## Star History

If iTalk is useful to you, consider giving the project a star.

<a href="https://www.star-history.com/#Almurat123/italk&amp;Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date&amp;theme=dark" />
    <img alt="GitHub star history of iTalk" src="https://api.star-history.com/svg?repos=Almurat123/italk&amp;type=Date" width="100%" />
  </picture>
</a>
