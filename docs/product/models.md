[← iTalk 首页 / Overview](../../README.md) · [对话](conversations.md) · [模型](models.md) · [隐私](privacy.md)

# 模型与 API · Models & providers

**本地使用。** 模型列表把模型名、量化方式、下载大小放在一起。截图中的 Qwen3.5 2B 和 0.8B 均处于可下载状态，并非已经安装或正在运行。

**使用自己的 API。** 右图展示开发版的服务商选择页。公开版本通过自托管网关配置兼容 OpenAI Responses 或 Chat Completions 的服务：在服务端填写服务地址、模型 ID 和自己的 API Key，再在 iTalk 设置中填入网关地址及账户令牌。不要把 Key 写进仓库。

<p>
  <a href="images/local-models.jpg"><img src="images/local-models.jpg" alt="Available Qwen3.5 local models and their download sizes" width="235"></a>
  <a href="images/providers.jpg"><img src="images/providers.jpg" alt="Development-build API provider selection, signed out" width="235"></a>
</p>

The provider picker is shown as a development preview. To connect the public checkout, follow the [gateway setup](../../README.md#gateway-setup-still-required). No API key, provider subscription or model credits are bundled.

[Server configuration template](../../server/.env.example)

**Next → [隐私与权限](privacy.md)**
