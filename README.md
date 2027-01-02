<div align="center">
  <img src="assets/icons/app_icon.png" width="112" height="112" alt="页渡 FolioFerry 图标：书页化作渡船" />
  <h1>页渡 · FolioFerry</h1>
  <p><strong>让好书跨越语言。</strong><br />Great books, in your language.</p>
</div>

[![Release](https://img.shields.io/github/v/release/zhao922-bot/epub-translator-flutter)](https://github.com/zhao922-bot/epub-translator-flutter/releases/latest)
[![CI](https://github.com/zhao922-bot/epub-translator-flutter/actions/workflows/ci.yml/badge.svg)](https://github.com/zhao922-bot/epub-translator-flutter/actions/workflows/ci.yml)
![Windows](https://img.shields.io/badge/Windows-x64-162B43?logo=windows)
![Android](https://img.shields.io/badge/Android-APK-162B43?logo=android)
[![License](https://img.shields.io/github/license/zhao922-bot/epub-translator-flutter)](LICENSE)

**页渡是一款面向 Windows 和 Android 的 AI 电子书翻译工具。** 导入 EPUB、连接自己的模型接口，即可按章节翻译整本书，检查疑似漏译，并导出中文、其他目标语言或双语对照的 EPUB。

从 **1.7** 开始，EPUB Translator Flutter 正式更名为 **页渡 / FolioFerry**，采用“书页化作渡船”的新图标。GitHub 仓库地址保持不变。

## 下载与升级

当前版本为 **1.9.5+69**。可在 [1.9.5 发布页](https://github.com/zhao922-bot/epub-translator-flutter/releases/tag/v1.9.5) 查看更新说明，并下载 [SHA-256 校验文件](https://github.com/zhao922-bot/epub-translator-flutter/releases/download/v1.9.5/SHA256SUMS.txt) 核对安装包。

| 平台 | 下载 | 使用方式 |
| --- | --- | --- |
| Windows 10 / 11 x64 | [EXE 安装包](https://github.com/zhao922-bot/epub-translator-flutter/releases/download/v1.9.5/folioferry-v1.9.5-windows-x64-setup.exe) | 为当前用户安装，可从开始菜单启动 |
| Windows 便携版 | [ZIP 压缩包](https://github.com/zhao922-bot/epub-translator-flutter/releases/download/v1.9.5/folioferry-v1.9.5-windows-x64.zip) | 完整解压后运行 `FolioFerry.exe`，保留同目录 DLL 与 `data` 文件夹 |
| Android | [APK 安装包](https://github.com/zhao922-bot/epub-translator-flutter/releases/download/v1.9.5/folioferry-v1.9.5-android.apk) | 中文系统显示“页渡”，其他系统显示“FolioFerry” |

- **Android 升级**沿用 v1.6.31 起的应用标识与发布签名，可直接覆盖安装同签名的旧版。使用更早或其他签名的版本时，请先备份设置与数据。
- **Windows 升级**：安装包沿用原应用标识，已有安装会继续使用原安装目录；设置、密钥、任务记录和缓存继续从原数据位置读取。
- Windows 安装包目前未进行商业代码签名。若系统提示未知发布者，请核对下载来源及发布页提供的 SHA-256。

## 长任务和手机阅读

- 在工作台或 Android 通知栏可以暂停、继续或停止翻译。暂停后不再发出新请求，已发出的请求仍可能计费。翻译中或暂停时，在 Android 工作台按系统返回键可以留在当前页面或停止并保存进度。前台服务可用时还可转到后台。
- 前台服务运行期间，即使 Android 销毁界面，正在翻译的任务仍可继续调用接口并产生费用。重新打开应用会回到同一任务，暂停的任务仍会保持暂停。若想结束翻译，请点“停止”，不要仅从最近任务中划走应用。关闭通知后，可在应用内操作。
- 最近一次翻译意外中断后，重开工作台可点“检查本地缓存”。先核对上次记录与本次预估可复用的块数，再决定是否继续。检查本身不调用模型。模型、风格、原文或选择范围变化都可能影响复用，最终以运行时校验结果为准。
- 在工作台点“选择章节”即可勾选范围。手机上确认后返回工作台，取消或返回会放弃本次勾选。下次本地检查同一本书时会尝试恢复上次选章，原书或目录变更时会提示重新确认。
- 窄屏预览默认显示正文。点章节标题展开目录，横滑切换章节，底部逐段阅读。阅读设置支持原文、译文、双语、字号和行距。未翻译的段落仍可阅读原文。
- 在任务历史中按书名搜索、按状态筛选，或确认后删除单条记录。删除记录会移除历史入口，保留源书、译本与缓存。

## 批量队列、多模型、术语库与译本管理

- **批量翻译队列**支持排序、跳过、全部暂停、继续与取消。队列内的书共用输出目录，队列 Token 上限与单书预算分别设置。Windows 可多选或拖入多本书。拖入时先列出可加入、重复、无法读取和格式不符的文件，确认后才加入队列。队列空闲时可从单本菜单打开译本或对应的复核报告。失败、中止或等待确认的书可单独重试，仍受单书与队列预算约束。
- **Windows 和 Android 队列草稿**默认关闭。在“批量翻译”中开启“在本机保留未完成队列”后，会保存待处理文件路径、输出目录、模型标识和预算记录。重开后在空队列里点“检查上次的队列草稿”，核对文件、当前模型、目录和预算再确认恢复。恢复不会自动启动翻译，记录的用量可能未计入中断前最后的请求。
- **多模型配置**：在“设置 → 接口”点击“模型配置”，将当前服务商、接口地址、模型、密钥与推理/流式/输出上限保存为命名配置。当前配置的标记会核对密钥和模型参数。可复制已保存的配置，或单独测试连接。测试前需要确认，可能产生 API 费用，不会切换当前配置。密钥保留在本机安全存储中。
- **跨书术语库**：在锁定术语输入框下方打开“管理跨书术语库”，支持保存、搜索、编辑和删除命名术语库。支持导入和导出 UTF-8 编码的 TXT、TSV 和 JSON 文件，文件上限为 1 MiB，正文上限为 10 万个字符。TXT 每行一条规则，TSV 用制表符分隔原词与译名，JSON 包含 `name` 和 `content` 两个字段。导入后先确认名称和正文，保存为新库。应用前可预览冲突，再选择合并或完全替换。
- **译本管理**：在任务历史中点击“译本管理”，按原书分组查看已导出译本、导出模式与复核统计。可从匹配的历史任务打开复核报告，在 Windows 上还能定位文件。打开前会核对已有的 SHA-256 指纹。清理失效项只隐藏缺失的记录，保留任务、报告和指纹。把文件移回原路径并刷新后，记录会重新出现。

## 五步开始

1. 在“设置 → API”中选择 DeepSeek 或 Custom，填写接口地址和 API Key。点击“获取模型”搜索并选用模型，也可手动填写模型 ID。Custom 用于兼容 OpenAI Chat Completions 的服务。使用本机免密接口时可留空密钥，支持 `localhost`、`127.0.0.1` 和 `[::1]`。
2. 测试连接，确认所填模型能返回正常文本。新用户的界面语言和字号默认跟随系统，也可以在“语言与外观”中调整。工作台的“翻译成”单独控制译文语言。
3. 导入 EPUB，选择“仅本地检查”。从工作台或任务页重试失败、已取消的检查也只读取本机文件。选择分析风格时会向所配接口发送书摘，可能产生费用。
4. 选择章节和风格。使用通用风格无需请求模型。在手机底部或桌面右侧查看范围、试译和费用预估。缺少价格时可直接填写当前模型单价。缓存预检查只在本机运行。有单价时，检查后还会显示按剩余工作量折算的费用区间。
5. 开始翻译，完成后查看译本和复核建议。Android 会先将译本保存在应用内。点“保存到下载”后可看到实际文件名，直接打开或再存一份。

检查书籍并按需确认风格后，可一键试译已选章节的前 3 个文本块，也可以自选某一章的起止块或试译整章。试译结果逐块展示原文和译文，继续翻译时沿用原来的章节选择。试译不导出 EPUB，API 用量计入本书预算。

### 选择模型和思考强度

- 新配置默认使用 `deepseek-flash`，升级时保留原来选择的模型 ID。手动更换协议、主机或端口时，如已有密钥，确认切换会清空自定义密钥。取消可恢复原设置。只修改同一来源的路径会保留当前密钥。
- “获取模型”只向当前配置的服务查询列表，不发送书籍内容，也不逐个调用模型。部分接口不开放列表，或会返回嵌入、图像等非对话模型。选好后可点“测试”确认能否对话，这一步可能产生用量。
- “思考强度”和“思考模式”随接口和模型变化。低强度仍会思考。需要关闭时，请选“关闭”。必须思考的模型没有关闭选项。想完全沿用接口设置，可选“服务商默认”。
- 新模型上线后，再点“获取模型”并选择该模型，即可读取接口公布的档位。只返回 ID 的陌生模型默认沿用服务商设置。已确认参数的用户可在“设置自定义推理参数”中按文档填写，选“其他档位…”还能录入新的强度名称。
- 应用按接口地址和模型 ID 分别记忆选择。重新获取并选中同一模型时，会检查旧选项是否仍适用。详见[模型与思考设置](docs/model-reasoning.md)。
- 想核对服务商实际返回的推理用量，可打开[思考能力检测](docs/model-reasoning.md#思考能力检测)。查看历史不发送请求。确认检测后会用两道固定短题进行最多 6 次真实请求，可能产生费用。没有推理用量时显示“无法判断”。

### 规划翻译用量

- 经济方案开启 Token 节省模式，关闭风格分析和语义复核。均衡方案启用风格档案并复核风险段落，高质量方案将复核范围扩大到全部段落。复核仍受请求数和 Token 预算限制。切换前可查看具体改动，手动修改后可保留自定义组合。
- 在接口设置中为当前模型填写每百万 Token 的输入、输出和可选缓存命中价格，支持人民币和美元。工作台根据所选章节的 Token 区间与最低、最高单价粗估费用。本地缓存预检查后，另按未命中文本块的比例估算剩余费用，并保留风格分析和复核的预算余量。各块长度可能不同，实际费用以账单为准。历史用量按当前单价折算，切换模型或服务商未完整返回用量时，估算可能偏离实际账单。
- “最多尝试”包含首次请求。对同一请求，自动兼容和重试共享次数。拆分批次、逐段修复和额外复核会产生独立请求，请使用单书预算控制总用量。
- 本地缓存预检查无需调用模型。同一 EPUB 仅改名或移动后仍可命中。升级前的缓存如保留了相匹配的任务进度，也可继续复用。更换模型、风格或术语后请重新检查。试译与正式翻译的上下文一致且校验通过时可以复用译文。节省模式下，缺少全书记忆的试译缓存会单独保存。实际复用以正式运行时的校验为准，复核等步骤仍可能发起请求。

## 主要功能

| 功能 | 能做什么 |
| --- | --- |
| 整书翻译 | 按章节与文本块组织请求，结合上下文、术语和滚动摘要协助保持连贯 |
| 书籍风格档案 | 从开篇内容分析文体与语气，由你确认或修改后用于后续翻译 |
| 结构与残留检查 | 检查异常回复、疑似漏译和结构问题，重试失败块并记录原因 |
| 缓存与续传 | 复用有效译文，中断后继续；支持在有效缓存基础上切换单语与双语导出 |
| 译文语义复核 | 检查数字、术语及语义风险；可选择自动应用经过独立验证的修正 |
| 人工校对 | 搜索原文、译文或段落编号，确认、修改并导出独立校对版 |
| EPUB 导出 | 尽量保留目录、章节顺序、图片、链接、脚注、代码、公式与原排版 |
| 用量记录 | 展示请求次数、接口返回的输入/输出 token、耗时和缓存命中情况 |

Windows 对至少 1 MiB 的普通 EPUB 文件优先使用系统库计算 SHA-256。系统库不可用时自动用 Dart 重新计算，已有缓存仍使用相同的指纹格式。

Android 的省电策略、后台时限或强制停止仍可能中断任务。进程终止后不会自动重启翻译。请重新打开应用，检查本地缓存或已保存的队列，再手动续译。

## 导出和历史记录

同名译本会自动加上 ` (2)`、` (3)` 等序号。全书翻译和选章翻译各自保留，所有段落均失败时不发布新文件。若另一个任务在写入前抢先生成同名译本，原文件保持不变，任务会给出本次结果的恢复路径。新版任务会在打开、分享或另存前核对译本内容，旧版历史记录可能没有文件指纹。

## 如何理解“完成但有警告”

工作台会分开显示已处理的文本块和待复核数量。一个段落触发多项检查时只计一次。点“定位第一处警告”可查看带警告的原文、译文与标记原因，并前后切换。只有章节信息时会打开相应章节。点“查看全部建议”可逐条处理报告中的建议。

启用残留检查后，如果大量正文逐字照抄原文，即使目标语言和原文使用相同字母，也会提示检查。此项本地检查不会自动发起额外翻译请求。你可以查看这些段落，再决定重试或人工校对。残留规则允许有原文依据的专名、公司名单及附带中文释义的外语短语；它只能识别部分风险，**不能证明整本书的翻译完全准确**。

## 可选复核与人工校对

“译文语义复核”默认关闭。开启后，可优先检查风险段落或检查全部段落，并设置额外请求次数与 token 预算。

- 默认仅保留建议。需要自动修正时，再开启“自动应用已验证的修正”：候选须通过原文证据、HTML 与一致性检查，并由同一配置模型的另一独立请求验证，才会写入本次译文和缓存。
- 自动修正保留原文、修改前后内容和验证理由。未通过验证或预算不足的建议仍保留，不会被强制应用；独立验证会增加 API 请求。
- 需要补审时可从复核页选择“补做复核”，仅本次开启重试，也可在设置中开启“重试上次未通过的复核”；未命中可复用草稿缓存的段落可能重新翻译，并产生额外用量。
- 在“运行概览”或“任务历史”打开检查结果，逐条选择建议，再导出新的复核版 EPUB。
- 也可搜索任意已翻译段落进行人工校对。复杂行内排版采用精确文字替换，以保留链接、强调和脚注。
- 人工选择建议和校对导出时，原译本与翻译缓存保留；取消选择后可重新导出。基准译本变化时，旧建议不会被直接套用。
- 请把译本和旁边的 `.epub.quality.json` 保存在一起。大型报告还有一个同名的 `.epub.quality.json.bin`，其中按章存放原文与译文，移动和备份时也要保留。取消或更改建议后可重新导出，单独分享 EPUB 无需附带报告。
- 新版通常将超过 8 MiB 的复核快照分章存储，校对时先选择章节。单章或索引超过 64 MiB，或分章数据合计超过 1.5 GiB 时将提示报告不可用。旧版单文件报告仍有 64 MiB 的读取上限。

## 模型、费用与数据

页渡不附带模型额度。翻译质量、速度、可用模型和费用取决于你选择的服务商与配置。

- 待翻译文本，以及启用风格分析、摘要或复核时所需的书籍片段，会发送到你配置的 API 服务。
- API Key 使用平台提供的安全存储机制或加密保护；日志对常见凭据进行脱敏。请勿将密钥写入公开仓库。
- 书籍、设置、历史记录和缓存由应用保存在本机；导出的诊断与复核文件可能包含书籍内容。
- 工作量估算与 Token 预算是本地参考值。流式请求优先索取用量。服务商漏报或返回全零占位值时，单书预算会计入估算消耗，最终费用以服务商账单为准。流式内容缺少结束标志时不会作为完整译文缓存。
- 第三方接口支持的参数可能不同。在“设置 → API”选择思考强度，在翻译高级设置中调整输出上限。

## 支持范围

- 当前提供 **Windows x64** 与 **Android APK**；仓库中的 macOS / Linux 工程尚不提供本轮验证过的安装包。
- 输入为无 DRM 的 EPUB；无法处理受 DRM 保护的书籍。
- 原书已有的格式问题、复杂 CSS、字体及阅读器差异，仍可能影响最终显示。
- 建议保留原始 EPUB，并使用有权处理的书籍；重要内容需要人工核对。

## 从源码运行与构建

发布环境使用 **Flutter 3.44.0 / Dart 3.12.0**。确保 `flutter` 和 `dart` 命令可用。

```powershell
git clone https://github.com/zhao922-bot/epub-translator-flutter.git
cd epub-translator-flutter
flutter pub get
flutter run -d windows
```

Windows 需要 Visual Studio 的“使用 C++ 的桌面开发”组件。打包脚本会附带必要的 VC++ 运行库；请使用 64 位 PowerShell，并将仓库放在较短的路径中。

```powershell
# Windows 便携 ZIP
powershell -ExecutionPolicy Bypass -File tool\package_windows.ps1

# Windows EXE 安装包：需 Inno Setup 6.3+，先完成上述打包
ISCC /DAppVersion=1.9.5 /DAppBuild=69 tool\windows_installer.iss

# Android 发布使用 Android SDK 与 JDK 17
# 将 android/key.properties.example 复制为 android/key.properties，填写本机签名配置
flutter build apk --release
```

签名文件与密码不要提交到 Git。发布构建缺少签名配置时会报错，不会自动使用调试签名。

### 可选的 Rust 加速

源码构建可以只用 Flutter。要启用加速，在 `flutter pub get` 之后、`flutter build` 或打包之前执行对应命令。需要稳定版 Rust 和 Cargo。Windows x64 使用 MSVC，Android 使用与 Flutter 3.44 相同的 NDK 28.2.13676358。Android 构建脚本先在 `ANDROID_HOME` 或 `ANDROID_SDK_ROOT` 下查找该版本，也可以通过 `ANDROID_NDK_HOME` 指定安装目录。

```powershell
# Windows x64
dart tool/build_native.dart windows

# Android，首次构建先添加三个目标
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
dart tool/build_native.dart android
```

本地 `tool/package_windows.ps1` 默认先构建 Rust 库。使用 `-SkipBuild` 时也会检查 DLL 的架构和内容是否与本地构建产物一致。原生库放在 `build/folio_native` 下，修改 Rust 源码或执行 `flutter clean` 后需要重新构建。GitHub 发布流程会构建并核对 Windows DLL 和 Android 的三个 ABI。独立的 Windows 翻译程序需要将 `folio_cache.dll` 放到可执行文件旁。

本地加速沿用原有 SHA-256 格式。模型与术语等固定设置达到 512 字节时，程序可复用这部分的哈希状态。Android 还会对至少 1 MiB 的文件分块计算指纹。Windows 大文件继续使用系统 CNG。每个 Dart 隔离区首次加载原生库时会与 Dart 校对结果。未安装原生库、自检不通过或输入超出支持范围时，会使用 Dart。术语匹配、译文检查和模型调用仍由 Dart 处理。

### 本地 EPUB 维护工具

在已执行 `flutter pub get` 的源码目录中运行：

```powershell
dart run tool/repair_epub_xhtml.dart input.epub repaired.epub
dart run tool/rebuild_translated_epub.dart input.epub rebuilt.epub
```

工具通过本机 Flutter 测试运行时执行现有 EPUB 处理逻辑，需要 Flutter SDK 可用。修复工具整理 XHTML，重建工具重新封装现有内容；两者均不调用翻译 API，并拒绝覆盖输入或已有输出。省略参数会打印用法并以状态码 64 退出。

### 图标资源

批准的原图保存在 `assets/branding/folioferry-master.png`。以下脚本从同一原图生成应用内 PNG、Android 各密度图标、自适应图标素材、Windows 多尺寸 ICO 与 macOS 图标：

```powershell
powershell -ExecutionPolicy Bypass -File tool\generate_app_icons.ps1
```

Android 自适应图标由系统套用圆形或圆角蒙版；图案留有安全边距。图标资源的生成只调整尺寸和编码，不重新设计图案。

### 独立翻译引擎

[Dart 入口](lib/translation_engine.dart) 提供 EPUB 检查、风格分析、翻译、导出和本地缓存预检。用 `TranslationEngine.watch()` 订阅任务，重新订阅时会先收到当前快照。界面关闭订阅后，任务仍由引擎管理。只有任务的所有者在结束使用时调用 `close()`。

Flutter 负责提供应用目录、Windows 长路径策略和 Android 后台服务。独立调用时可以向 `TranslationCacheStore` 和 `JobHistoryStore` 传入自己的缓存目录和历史文件。任务历史保留恢复线索，实际复用前仍需核对书籍、选章和每块译文。共享缓存继续使用原有文件格式。单次运行的已验证章节快照按估算大小使用约 2 MiB 内存预算，超出部分暂存到磁盘。

### 开发验证

```powershell
flutter analyze --no-pub
flutter test --no-pub --concurrency=2
dart tool/verify_translation_engine.dart
```

运行 `flutter pub get` 后即可执行上述检查。`dart tool/verify_translation_engine.dart` 生成一本测试书，使用本机模拟接口，验证子进程中断后只翻译缺失段落，并检查再次导出无需模型请求。它不会读取用户的 API 密钥。GitHub CI 还会把这项检查编译成独立可执行程序，并用 EPUBCheck 5.4.0 验证导出样本。真实服务测试默认跳过。历史测试结果见 [更新日志](CHANGELOG.md)。

在 Windows 上还可以验证 Rust 加速和 Dart 回退是否生成一致的缓存键与文件指纹。以下命令同时检查两种运行方式，不需要真实书籍或密钥。

```powershell
cargo test --locked --manifest-path native/folio_cache/Cargo.toml
dart tool/build_native.dart windows
dart compile exe --packages=.dart_tool/package_config.json tool/verify_native_cache.dart -o build/folio_native/check.exe
& ./build/folio_native/check.exe --dart-only
Copy-Item build/folio_native/check.exe build/folio_native/windows/check.exe
& ./build/folio_native/windows/check.exe
```

为兼容旧版数据，Dart 包名、Android applicationId、密钥服务标识及桌面数据目录保留原值。更名时请勿将这些持久化标识与显示名称一并替换。

## English

**FolioFerry** is an AI-powered EPUB translator for Windows and Android. Connect your own compatible API, select chapters, review the book's style, and export a translated or bilingual EPUB. Valid translations can be reused through caching and resume support. Optional semantic review can retain suggestions or, when explicitly enabled, automatically apply source-supported corrections after a separate verification request to the configured model. Manual review and export remain available. Verification and retries can incur additional API usage.

Version 1.7 introduces the **FolioFerry / 页渡** name and the book-and-ferry icon. Existing application identities and data locations are retained for upgrade compatibility. See [Releases](https://github.com/zhao922-bot/epub-translator-flutter/releases/latest) for downloads.

## 反馈与许可

- [提交问题或建议](https://github.com/zhao922-bot/epub-translator-flutter/issues)：请注明版本、系统与复现步骤，分享日志前检查是否含私人书籍内容或凭据。
- [更新日志](CHANGELOG.md)
- 项目使用 [MIT License](LICENSE)。
