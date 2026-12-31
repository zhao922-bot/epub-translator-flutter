# 模型与思考设置

## 从接口选模型

在 **设置 → API** 填写服务商提供的 Chat Completions 地址和密钥，点击 **获取模型**。支持搜索完整 ID 或其中一段，搜索忽略大小写。选中后仍可编辑模型名。关闭弹窗、切换密钥或开始翻译时，未完成的查询会取消。

应用只在你点击查询时请求模型目录。它沿用当前代理，不跟随目录接口的重定向，也不发送书摘。密钥填在 API Key 栏，请先核对地址。请勿在 URL 中拼入密钥。列表只临时保存在内存中，选中模型的思考档位会随设置保存在本机。

- 普通兼容接口请求 `GET <接口基址>/models`，例如 `https://api.openai.com/v1/models`。本机回环地址可留空密钥。
- [DeepSeek 官方目录](https://api-docs.deepseek.com/zh-cn/api/list-models/)使用 `GET https://api.deepseek.com/models`。[OpenRouter](https://openrouter.ai/docs/api_reference/models) 使用 `GET /api/v1/models/user`，按当前用户查询。
- 目录可能包含图像、语音或嵌入模型。能列出模型并不保证能用它翻译。选中后点 **测试** 可验证对话请求，测试可能产生用量。如果接口没有目录权限或不支持查询，可以直接填写 ID。

## 如何选择

**低强度仍会思考。** 有些模型允许单独关掉思考，有些把关闭作为一个强度值，还有些必须思考。界面按当前接口和模型显示选项。只有开关的模型仅显示“思考模式”。强制思考且没有可调档位的模型显示“始终思考”。

| 使用情境 | 建议 |
| --- | --- |
| 首次使用 | 先保留“自动”，试译几段有代表性的正文。开启节省 Token 模式后，普通正文可使用已确认的较低档位或关闭思考。 |
| 希望由服务商决定 | 选“服务商默认”，请求省略强度、思考开关和预算参数。 |
| 优先响应速度 | 如果有“关闭”选项，可以关闭思考。如果没有，选较低的可用档位，再比较译文。 |
| 术语、长句或复杂指代较多 | 试用更高一档，观察耗时、输出上限和试译质量。 |

思考设置与接口地址、模型 ID 一起记忆。切到同名模型的另一家服务时不会自动沿用原来的开关。应用最多记住 64 组最近的设置。显式选择保存的模型配置时，优先使用该配置的设置。改变实际请求参数后，旧译文缓存不一定能复用。

## DeepSeek 为什么有的能关，有的不能

下表以 2026 年 12 月核对的 Chat Completions 文档为准。模型是否仍上架、你的账户能否使用它，取决于具体服务。

| 服务与模型 ID | 思考开关 | 实际强度 |
| --- | --- | --- |
| [DeepSeek 官方](https://api-docs.deepseek.com/zh-cn/quick_start/pricing/) 的 `deepseek-flash`、`deepseek-v4-pro` | 可关，使用 `thinking.type = disabled` | `low`、`high`、`max` |
| 官方暂时保留的 `deepseek-v4-flash`、`deepseek-v4-flash-vision-exp` | 目前由 Flash 提供服务，使用相同开关 | 同 Flash |
| [阿里云百炼](https://help.aliyun.com/zh/model-studio/deepseek-api) 的 `deepseek-v4-pro` | 可关，使用 `enable_thinking = false` | `high`、`max` |
| 百炼的 `deepseek-v4-pro-0813`、`deepseek-v4-flash-0731`、`deepseek-v4.1-flash` | 可关，使用 `enable_thinking = false` | `low`、`high`、`max` |
| [百炼列为仅思考的模型](https://help.aliyun.com/zh/model-studio/deep-thinking)，如 `deepseek-r1-distill-qwen-32b`、`siliconflow/deepseek-r1-0528` | 不可关 | 不推断未公布的档位 |

在 [DeepSeek 官方接口](https://api-docs.deepseek.com/zh-cn/api/create-chat-completion/)关闭思考时，页渡省略 `reasoning_effort`，避免同时发出相互矛盾的设置。旧别名 `deepseek-chat`、`deepseek-reasoner` 的历史行为见[服务商公告](https://api-docs.deepseek.com/zh-cn/news/news260424/)。其他转发地址和新模型不会仅因名称含有 DeepSeek 就获得开关。

### 从旧版本升级

新配置采用 `deepseek-flash`，参见 [DeepSeek 模型与价格表](https://api-docs.deepseek.com/zh-cn/quick_start/pricing/)。已有配置继续保留 `deepseek-v4-flash` 或其他选定的模型 ID。切换到 Custom 后再返回 DeepSeek，页渡会恢复先前选择的模型。服务商当前可用的名称以接口返回为准。切换 ID 后请核对各自的思考设置。

v1.9.1 对 `https://api.edgefn.net/v1` 上的 `DeepSeek-V4-Flash-0731` 有一条兼容规则。“自动”会请求关闭思考，选“服务商默认”可省略该请求。如果目录明确标为必须思考，兼容规则会停止生效。[白山智算文档](https://ai.baishan.com/documents/llm-api.html)展示了多种开关形式，这条历史规则不适用于其他模型或转发服务。

## 新模型上线后

1. 点击 **获取模型**，再选中该模型。即使当前已选中同一 ID，也可以重新选择来更新信息。仅浏览列表不会改动现有设置。
2. 接口明确列出可选强度时，应用按返回值显示，能识别新的短档位名称。接口公布的默认档位会在列表中标出。若接口声明强制思考，关闭选项会隐藏。刷新后不再支持的选择会回到服务商默认。
3. OpenRouter 明确允许设置思考预算时，可以选择具体强度，也可以点 **思考预算（Token）** 指定预算。二者取其一。应用会把过大的预算限制在本次输出上限以内。
4. 如果接口只给了模型名，应用会查找与该地址和 ID 对应的已核对规则。没有规则时，陌生模型默认不附加推理参数。遇到不确定的选项，先用服务商默认。
5. 若已从该服务商的文档确认具体参数，在 **设置自定义推理参数** 中选择对应字段。新档位可选 **其他档位…** 再输入文档中的值，例如 `ultra`。允许小写字母开头、最长 24 个字符的档位名，可含数字、连字符和下划线。不会执行任意 JSON。新协议或新的字段名仍需应用适配。

## 思考能力检测

在 **设置 → API → 思考能力检测** 打开面板。打开、查看上次结果、切换检测项和重试保存都不会调用模型。检测结果不会自动改变翻译参数，也不会在切换模型、启动应用或开始翻译时重新检测。

1. 核对面板显示的服务地址和模型。检测使用此时配置的 API Key、接口和代理。没有公布档位的陌生中转服务需要手动选定要试的字段。候选参数只用于本次测试，不能据此断定服务商支持它们。
2. 选择 2 到 3 项。要验证关闭是否生效，至少选择“关闭”和一个开启项。要比较强度，选择相距较远的两个档位。已知必须思考的模型不提供关闭项。若没有可对照的设置，应用不会发送请求。
3. 查看实际字段、请求上限和费用提示。只有点击 **确认并开始检测** 才发出付费请求。每项最多两次，全程最多 6 次，单次输出上限设为 512 Token。输入、推理和输出如何计费由服务商决定。此上限不承诺账单金额。检测单独产生的用量不计入书籍翻译预算。
4. 查看每项两次上报的推理 Token。明确上报的 `0` 与缺失的 `—` 分开显示。每个接口和模型只保留最近一次完成的结果。点 **重新选择检测项** 可调整对照组，仍需重新确认。

### 如何理解结果

| 结果 | 证据与限制 |
| --- | --- |
| 已验证 | 关闭后两题都明确上报 0，且至少一组开启对照两题都大于 0。比较强度时，两题的差值都至少为 16 Token 且达到较小值的 25%，变化方向一致并符合已知强度顺序。仅对本次样本成立。 |
| 参数被拒绝 | 错误明确指出本组发送的思考字段或取值有问题。组合参数被拒绝时，单独某个字段仍可能可用。普通的 HTTP 400、密钥错误、额度不足和限流都不能证明是档位问题。 |
| 疑似未生效 | 关闭后仍报告推理用量，或两个强度在两道题上的差值均不超过 4 Token 与较大值 10% 中的较大者。题目简单、采样波动和服务商的档位映射都可能产生相近的结果。无法仅凭本次测试确认中转平台是否忽略了参数。 |
| 无法判断 | 未明确返回推理 Token、回复截断、对照不足、差异方向不一致、服务端响应模型变化或请求失败。不会根据响应耗时、答案长度、思考文本、总 Token 或请求成功推算推理用量。 |

两题分别是乘客计数和简单整除题，使用相同的固定提示。各组按顺序逐次发送，第二题反向测试。没有自动重试、提高上限、切换流式模式或跟随重定向。某项已被拒绝、截断或没有用量时不再测该项。剩余可比较项不足两项时提前结束。关闭面板、停止检测、更换凭据或开始翻译都会中止后续请求，已经送达的请求仍可能计费。

接受 `stop`、`end_turn` 和 `eos_token` 等正常结束信号。截断、拒答或过滤后的回答不能作为验证依据。推理用量不得大于输出用量，存在完整计数时输入与输出之和必须等于总数。别名字段冲突、有可见答案却上报零输出等情况也会使样本失效。用量缺失时不会拿预算估算值替代推理证据。

只读取响应 `usage` 中明确给出的 `completion_tokens_details.reasoning_tokens`、`output_tokens_details.reasoning_tokens` 或 `reasoning_tokens`，以非负整数为准。可参考 [OpenAI 的 Chat Completions 用量说明](https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create)和 [OpenRouter 用量说明](https://openrouter.ai/docs/cookbook/administration/usage-accounting)。阈值是页渡的对照规则，不代表服务商保证的性能或统计显著性。

检测不发送书籍、术语表或翻译历史。记录仅保存在本机，使用规范化接口地址和模型 ID 的摘要索引，最多 64 组。保存内容包括时间、选项、推理用量和错误类别或状态码，不含密钥、服务端原文或思考内容。不同密钥使用同一地址和模型时会看到相同的历史记录，请留意时间并按需复测。可用 **清除此条记录** 删除当前结果。

## 接口规则与实现参考

- [DeepSeek](https://api-docs.deepseek.com/zh-cn/api/list-models/) 返回的 `effort.supported_levels` 表示开启思考后的强度，无法据此判断开关。[OpenRouter](https://openrouter.ai/docs/guides/best-practices/reasoning-tokens) 另有 `reasoning.supported_efforts` 和 `mandatory`。部分兼容服务还会返回 `supported_reasoning_efforts`。单独的模型名、推理标记或参数名不能证明支持某个具体值。
- [OpenAI 模型目录](https://developers.openai.com/api/reference/resources/models/methods/list)通常只返回标识与基础信息。已核对的模型还参考了 [OpenAI 模型说明](https://developers.openai.com/api/docs/models)、[Z.AI 思考模式](https://docs.z.ai/guides/capabilities/thinking)、[Google 的 OpenAI 兼容说明](https://ai.google.dev/gemini-api/docs/openai)、[百炼兼容接口](https://help.aliyun.com/zh/model-studio/qwen-api-via-openai-chat-completions/)和[硅基流动接口参数](https://docs.siliconflow.cn/docs/api/chat-completions-post)。
- 交互和实现分别参考了 [LobeHub 的模型旁强度选择器](https://github.com/lobehub/lobehub/blob/67244a2ebea35a4287ce4e29a0735bb66b87dd41/src/features/ModelSelect/ReasoningEffortSelect.tsx)、[Cherry Studio 的参数映射设计](https://github.com/CherryHQ/cherry-studio/blob/37bdc06bcef6cf0938d158ed7d3360939e5674c2/packages/provider-registry/docs/reasoning-control.md)和 [Codex 的模型选择校验](https://github.com/openai/codex/blob/8eb11e410dab255ba2cb9ab4545b73e4805a3e1a/codex-rs/tui/src/chatwidget/model_command.rs)。接口参数以服务商的文档为准。
