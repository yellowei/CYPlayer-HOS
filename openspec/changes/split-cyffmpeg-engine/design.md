# Design

## Context

动机见 proposal.md（Why）。当前态的约束事实（本轮实测）：

- `PlayerCore.ets`（574 行）一个文件身兼两职：D9 状态机（纯逻辑）+ 内核 B 本体（`implements PlayerKernel`，native 调用全在它身上）。
- 4 个 ArkTS 文件直接 `import native from 'libcyplayer_native.so'`：Index.ets（透传）、PlayerCore.ets（编排）、ControlPanel.ets（状态轮询）、PlayerView.ets（表面/翻转/回退回调/状态）。
- native 调用点实测清单：PlayerCore 用 prepare*/play*/pause*/resume*/cancelPrepare/stop*/createInstance/bindSurface/unbind/destroyInstance/seek*/setVolume*/setSpeed*/selectAudioTrackH/selectSubtitleTrackH/screenshot/setMode/setEventCallback；PlayerView 用 registerXComponent/setRenderFlip/playbackStatus/statusH/setRgbFallbackCallback；ControlPanel 用 playbackStatus。
- `PlayerKernel.ets` 从 `PlayerCore.ets` import `PlayerState`——接口词汇在机器一侧，依赖方向因此被锁死（见 D1）。
- 包名可用性 2026-12-14 实测：`@cy/harmonyos-player` 与 `@cy/harmonyos-ffmpeg` 均 NOTFOUND（空闲）。

## Goals / Non-Goals

**Goals:**
- 选装拓扑成立：只装播放器包 = 轻装（系统内核）；加装载引擎包 = FFmpeg 默认。
- 依赖单向：cyffmpeg → cyplayer（引擎拿接口词汇 + 注册 API）；cyplayer 零模块依赖。
- `.so` 改名的影响面锁死在 cyffmpeg 内（只有 cyffmpeg 的 Index.ets import `.so`）。
- 播放器层需要的一切 native 能力经内核接口到达（不靠 cyplayer import cyffmpeg）。
- 85 条测试分家后两模块各产测试 HAP，均可上机。
- 两包各首发 1.0.0，走同一个 cy 组织审核闸。

**Non-Goals:**
- 不给内核加新能力（倍速/截图/轨道等的行为不变，只是换了到达路径）。
- 不重写 AVPlayerCore（它保留自己的状态处理，不强制消费共享迁移表——留作后续）。
- 不动 x86_64 调试构建（模拟器画像留在仓库内，pack 只裁分发）。
- 不指望 ohpm 有 optionalDependencies——选装靠「cyplayer 不依赖 cyffmpeg」实现。
- 发布不等审核：代码先落地，两包发布排在组织审核通过之后（与 1.1.0 那次的处理相同）。

## Decisions

### D1 依赖方向：cyffmpeg → cyplayer
选装要求 cyplayer **不得**静态依赖 cyffmpeg（否则装了播放器必拖 10 MB）。于是引擎在上层：cyffmpeg 的 oh-package.json5 依赖播放器包，取其 `PlayerKernel`/`PlayerState` 词汇与 `registerKernel`。备选（cyplayer → cyffmpeg 的「哑引擎」形态）被否：静态依赖杀死轻装画像。

### D2 PlayerCore 一分为二：纯逻辑留下，native 编排下沉
状态机（迁移表、状态判定）从 PlayerCore.ets 抽出为 cyplayer 内的纯逻辑（无 native import），两内核共用；native 编排（prepare*/play*/bind/screenshot/setMode/setEventCallback…）沉为 cyffmpeg 的 `FfmpegKernel`（内核 B，`implements PlayerKernel`，行为对齐今天的 PlayerCore）。AVPlayerCore 保留自己的状态处理（non-goal，不强制接入共享表）。备选（PlayerCore 整体搬进 cyffmpeg）被否：迁移表属「播放器逻辑」，用户画线在 cyplayer 一侧。

### D3 内核注册表 + 加载自注册
cyplayer 导出 `registerKernel(name, factory)` 与决议查询；cyffmpeg 的 Index.ets 在模块加载时调用 `registerKernel('ffmpeg', ...)`（副作用注册）。消费方装引擎后 `import '@cy/harmonyos-ffmpeg'` 一行即启用。备选：cyplayer 动态 import cyffmpeg（try/catch 回落）被否——机制风险高且隐式；静态依赖被 D1 否。

### D4 内核决议规则
默认：已注册则内核 B，否则内核 A。显式指定优先；**指定未注册内核 → 可区分报错**（不静默降级——静默降级是「装了引擎忘了 import」的无声陷阱）。内核 A 缺席不可能（cyplayer 自带）。

### D5 接口扩容：UI 要什么，接口就有什么
规则：**cyplayer 代码调用的 → 上 `PlayerKernel` 接口；消费方诊断用的 → 留 cyffmpeg 透传导出**（probeStreams/smbProbe/avVersion/depsReport/subtitleEvents/rendererCount 等，消费方按需装引擎）。接口新增成员：`status(): PlaybackStatus`（面板/组件轮询）、`screenshot()`、`selectAudioTrack(i)`、`selectSubtitleTrack(i)`、`setFallbackFrameCallback(cb)`（RGB 回退路径）；render flip 走既有 `setSetting('renderFlip', v)`（不扩接口）；`registerXComponent` 收进 `bind()` 内部（FfmpegKernel.bind = registerXComponent + bindSurface）。两内核都实现（D13 形状纪律），不支持项由能力门隐藏（5.2 既有机制）。

### D6 `.so` 改名：libcyplayer_native.so → libcyffmpeg.so
NAPI 模块名随改（cyplayer_napi.c 的注册宏、types/ 目录、oh-package 依赖键、cyffmpeg Index.ets 的 import）。影响面被 D5 的透传收口锁死——cyplayer 侧无人再 import `.so`。备选（保留旧名）被否：拆分后名字名不副实。

### D7 包名（已定，2026-12-14 用户拍板）
**@cy/harmonyos-player**（播放器）+ **@cy/harmonyos-ffmpeg**（引擎）——两名均实测空闲，拆分后语义各自成立。改名批次（@cy/harmonyos-ffmpeg-player）的引用在实现期机械翻回 @cy/harmonyos-player（churn 已知，任务 2.1/3.4/5.x 覆盖）。备选（播放器沿用 @cy/harmonyos-ffmpeg-player，省 churn 但与引擎包名形近）弃用。

### D8 测试分家原则
native 重的（协议回归、golden、渲染、音频、hwprobe、截图、解码阶梯）→ `cyffmpeg/src/ohosTest`；状态机/UI/面板/手势/可见性的 → `cyplayer/src/ohosTest`。`shared/InjectionRecorder` 两份测试模块各放一份（测试模块间不共享）。两模块各产测试 HAP（build.ps1 的 genOnDeviceTestHap 两跑）。golden fixture 随 native 重的测试进 cyffmpeg。

### D9 打包与 fixture
`pack.ps1` 只裁 cyffmpeg（唯一带 `.so`），cyplayer.har 直通。fixture 声明两个 file: 依赖（全装画像）；只装画像用依赖开关机制（任务里定：脚本切换或第二份依赖声明）。风险点：引擎 HAR 内部的播放器依赖（file: 路径）在 fixture 侧按**依赖键匹配**解析——起一个 spike 任务验证，兜底是 pack 时重写引擎 HAR 的依赖条目。

### D10 demo（entry）
同时依赖两模块：FFmpeg 内核页（import 引擎 → 自注册 → 默认内核 B）；系统内核页（显式 `kernel: 'system'`）。两画像都演示。

## Risks / Trade-offs

- [接口扩容后两内核形状漂移] → D13 纪律 + 既有形状测试覆盖两内核，扩容成员纳入同一测试。
- [装了引擎但忘了 import → 无声回落内核 A] → 文档写明一行 import；显式指定内核时报错兜底；demo 双页对照。
- [引擎 HAR 内部 file: 依赖在消费方侧解析失败] → spike 验证键匹配；兜底 pack 时重写依赖条目。
- [`.so` 改名后 NAPI 模块名不匹配 → 运行时 undefined] → 上机冒烟任务（起播一条本地片源）。
- [85 条测试分家 + 两测试 HAP 的构建/签名] → 任务逐个搬，搬一批跑一批。
- [改名 churn：15 文件未提交的改名批次可能被 D7 部分回退] → 迁移第 1 步先 commit 当前态作检查点。
- [LGPL-3 Installation Information 落字] → 账本随引擎包；README 一句话声明（发布前落字，沿用既有提议）。
- [只装播放器画像能力缩水（字幕切换/轨道选择不可用）] → 非新风险：能力门 + player-core-system 的降级规则已覆盖。

## Migration Plan

1. **定名 + 检查点**：用户拍板 D7；commit 当前工作区（改名批次）作回滚点。
2. **搭 cyffmpeg 模块**：cpp/ + types/ 迁入、CMake、build-profile/oh-package、`.so` 改名、Index.ets 透传面 + 自注册。
3. **拆 PlayerCore**：纯逻辑抽出（cyplayer）、FfmpegKernel 成文（cyffmpeg）、接口扩容、注册表、PlayerView/ControlPanel/Index.ets 接线。
4. **测试分家**：两 ohosTest 拆分、InjectionRecorder 复制、两测试 HAP 上机（模拟器 + 真机抽测）。
5. **脚本与 fixture**：build.ps1/pack.ps1 适配、fixture 双依赖 + 画像开关、demo 双内核页。
6. **文档**：docs/integration.md（API 面表、安装拓扑）、README（两包安装）、cyffmpeg 三件套（README/CHANGELOG/LICENSE）。
7. **发布**：两包 ohpm publish（组织审核闸已过的前提下）。

回滚：拆分落在检查点 commit 之上，整体 revert 即回单包形态（1.1.0 产物参照仍在 dist/）。

## Open Questions

- 只装画像的 fixture 机制（依赖切换脚本 vs 第二份声明）——任务阶段定，不改 spec。
- 内核 A 的截图现在接线还是能力门先隐藏——门是安全默认，后续可接。
- AVPlayerCore 是否后续消费共享迁移表——non-goal，留账。
