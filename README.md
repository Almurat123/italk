# iTalk

[![iTalk product tour: voice mode and a native chat form running on iPhone Simulator](docs/product/images/cover.jpg)](docs/product/conversations.md)

**一个可以接入自己模型的原生 iPhone AI 客户端。** 在语音球下点麦克风开口说话，或切换到文字继续同一段对话。界面用 SwiftUI 和 Liquid Glass 构建，开发者可以复用这套交互，接入自己的模型服务。

A local-first, open-source SwiftUI AI client for iPhone. Speak or type in the same conversation, choose a local model, or connect your own OpenAI-compatible API through a self-hosted gateway.

## Product tour · 产品导览

**[对话与语音 · Conversations](docs/product/conversations.md)** · **[模型与 API · Models](docs/product/models.md)** · **[隐私与权限 · Privacy](docs/product/privacy.md)**

从左到右：深色对话中的出行表单、可接入的模型服务、云端数据与历史记录的开关。点图查看大图，点上方导览链接分主题浏览。

<p>
  <a href="docs/product/images/chat.jpg"><img src="docs/product/images/chat.jpg" alt="Interactive travel-preference form in chat, dark mode" width="205"></a>
  <a href="docs/product/images/providers.jpg"><img src="docs/product/images/providers.jpg" alt="Model provider settings in the development build" width="205"></a>
  <a href="docs/product/images/privacy.jpg"><img src="docs/product/images/privacy.jpg" alt="Privacy settings for cloud processing, sharing and history" width="205"></a>
</p>

*实拍说明：页面来自正在运行的 iTalk 开发版及其 Xcode UI 测试；对话表单和历史列表使用演示数据。截图不是设计稿，也不代表已调用付费模型。公开源码与开发版部分设置的名称和位置可能不同。*

**Start here:** [Run the app](#run) · [Connect an API](#gateway-setup-still-required) · [License](LICENSE)

**Public snapshot.** Targets iOS 26+ and includes a watchOS 26+ companion and a QR-paired native Mac desktop app and remote agent. Mac MLX inference has been exercised; real-device iPhone and Watch model acceptance is incomplete. No hosted account, provider key or credits are included.

## Run

Open `iTalk.xcodeproj` in Xcode, select your development team, and run the iTalk
scheme on an iPhone. After adding source files, regenerate the project:

```sh
node scripts/generate-project.mjs
xcodebuild -downloadComponent MetalToolchain
npm --prefix server ci
```

The generator preserves the project's selected development team. Set `ITALK_TEAM`
when generating to select a different team. The project currently uses Swift
6 and was built with Xcode 27. Watch targets
compile, but Watch execution has not been verified on a connected watch.

The Mac agent installer archive is generated locally for deployment. Build the
signed Mac desktop app first, then run `node scripts/package-mac-companion.mjs`.

## Implemented

- Voice orb and text chat share the current in-memory conversation. A leading
  history drawer supports search and opening saved messages. Transparent native
  safe-area bars explicitly keep soft scroll edges on iOS 26 and 27. A single
  glass composer grows with text and scrolls at its line limit; long drafts also
  have an expanded editor. Outside taps dismiss the keyboard, text send retains
  typing focus, and input-mode changes preserve the draft. The sidebar uses native
  list rows on a solid navigation surface, with explicit empty/search states.
- An original Metal ceramic sphere moves between the voice scene and the header
  avatar. The identity uses an avatar above a glass name chip, without a dropdown.
  Content blur and shared geometry animate mode changes. Hold-to-talk adds a
  lower-screen gradient wash and cancellation color, beyond the input control.
  Motion, image previews, and editable dictation support light/dark appearance
  and Reduce Motion. Microphone level remains tied to real capture.
- On-device Mandarin SpeechAnalyzer transcription, local speech output, explicit
  audio interruption handling, and stale callback rejection. The audio tap factory
  is deliberately outside main-actor isolation; keep its regression probe.
- Local time/date, permission-gated HealthKit queries, reviewed calendar/reminder
  writes on iPhone, approved local memories, encrypted archive, export/deletion.
- An authenticated gateway with actual provider usage settlement, bounded spending
  reservations, duplicate turn protection, and verified StoreKit credit receipts.

Photos use the system picker, are resized to at most 1280 pixels, and re-encoded as
JPEG without the original metadata. At most three images can be sent after an
explicit per-turn confirmation. Image turns remain in RAM and are excluded from
the saved local history. The gateway does not persist prompt or image bodies;
provider retention depends on the configured provider. Conversation display is
bounded to 80 turns and 12 MB of encoded images.

## Gateway setup still required

Use `server/.env.example` as a private configuration template. Run the service with
Node 22+ using `node --env-file=.env src/main.mjs` from `server/`, behind HTTPS.
Enter that HTTPS URL and an account token in the app's settings, then review and
enable cloud processing. Provider credentials belong on the server.

Set the provider protocol, URL, model, API key, and commercial credit rates. Images
are disabled until `MODEL_SUPPORTS_IMAGES=true`; an image-capable account also
needs the `cloudImages` scope in `CLIENT_ACCOUNTS_JSON`. Text health processing
requires its separate `cloudHealth` scope and user grant. Confirm model compatibility
before enabling images. The client handles both Responses and compatible Chat
Completions through this gateway.

Real purchases require App Store Connect consumable products, the server product
mapping, Apple certificate roots, matching bundle/app identifiers, receipt
verification, and notification delivery. No live payment or paid model request
has been verified in this checkout. Public account provisioning, production
hosting, scheduled memory consolidation, and full Watch voice capture remain
unfinished.
