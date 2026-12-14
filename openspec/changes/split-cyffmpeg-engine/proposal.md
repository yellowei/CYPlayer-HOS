# Proposal

## Why

今天 cyplayer 是一个 HAR：UI、状态机、FFmpeg 引擎绑成 10 MB 一体——只需要 AVPlayer 级播放（本地/HTTP/HLS）的消费方被迫背下整个 FFmpeg 引擎，引擎无法成为可选装件。同时 `PlayerCore.ets` 一个文件身兼两职（状态机 + 内核 B 本体），模块边界没有着落点。拆出新模块 `cyffmpeg` 把「播放器」与「引擎」解耦：播放器包轻装（UI + 状态机 + 内核 A），引擎成为选装件（+10 MB，FFmpeg 全协议面），依赖方向锁死单向（cyffmpeg → cyplayer，引擎拿接口词汇）。

## What Changes

- 新增静态库模块 `cyffmpeg`（第二个 HAR 包）：
  - `cyplayer/src/main/cpp/` 全部 28 文件（playback/decode/audio/render/subtitles/demux/协议/NAPI 桥）+ CMakeLists + `third_party/prebuilt` 引用 + `types/` 迁入；
  - `.so` 改名：`libcyplayer_native.so` → `libcyffmpeg.so`（NAPI 模块名随之改；因透传层收口，改名影响面锁死在 cyffmpeg 内）；
  - 新增 `FfmpegKernel`（内核 B 适配器，`implements PlayerKernel`）：今天 PlayerCore 里的全部 native 编排（prepare/play/pause/stop/seek/volume/speed/bind/unbind/destroy/settings/capabilities）下沉到这里；
  - `Index.ets` 导出两类面：native 透传面（probeStreams/smbProbe/screenshot/clocks/instanceStatus/subtitleEvents/avVersion/depsReport 等）+ 模块加载即注册内核 B（副作用自注册）。
- `cyplayer` 保留播放器逻辑：
  - `PlayerCore.ets` 一分为二：状态机（迁移表、设置模型、事件消费）留下，改为内核无关、消费注入的 `PlayerKernel`；native 编排随内核 B 下沉 cyffmpeg；
  - 新增内核注册表 `registerKernel`（cyplayer 导出；cyffmpeg 的 Index.ets 加载时调用注册内核 B）；
  - 内核决议：默认 = 已注册则内核 B，否则内核 A（AVPlayerCore）；显式指定未注册内核 → 明确报错，不静默降级；
  - UI（PlayerView/面板/手势/菜单/Breakpoint/UiSettings/Loading/字幕显示端/Visibility）、AVPlayerCore、PlayerKernel 接口与 PlayerState 词汇、内核 A 全部留在 cyplayer。
- ohpm 交付变两包（同一个组织审核闸，不额外加审）：
  - **已定（2026-12-14 用户拍板，采纳推荐）**：**@cy/harmonyos-player**（播放器，轻）+ **@cy/harmonyos-ffmpeg**（引擎，重），两名 2026-12-14 实测均未被占用；各自首发 1.0.0（新名字开新条目）。改名批次的引用在实现期机械翻回 @cy/harmonyos-player。备选（播放器沿用 @cy/harmonyos-ffmpeg-player）弃用。
  - 审核期构建的 @cy/harmonyos-ffmpeg-player 1.1.0 产物作废，内容作为两个新包的参照。
- **BREAKING**（消费方视角）：import 路径分家——`PlayerView`/状态机/内核 A/注册表来自播放器包，内核 B 与引擎透传来自引擎包；`.so` 改名；单包变两包。
- 测试分家：85 条中 native 重的（协议回归、golden、渲染、音频、hwprobe、截图）归 `cyffmpeg/src/ohosTest`，状态机/UI 的留 `cyplayer/src/ohosTest`；`shared/InjectionRecorder` 两份测试模块各一份；build.ps1 为两模块各产测试 HAP。
- 脚本：`pack.ps1` 只裁 cyffmpeg 的 ABI（唯一带 .so 的包），cyplayer.har 直通；build.ps1 构建两模块。
- fixture/har-consumer：声明两个 file: 依赖，覆盖两种画像（player-only 轻装构建 + 全装构建）。

## Capabilities

### New Capabilities
- `kernel-selection`: 播放器如何拿到内核——内核注册表与自注册（引擎加载即注册）、内核决议（默认已注册则 FFmpeg 否则系统；显式内核选项；请求未注册内核时明确报错）、引擎透传面可独立消费（自定义 UI 路径，不经组装组件）。

### Modified Capabilities
- `consumer-integration`: 公共 API 面横跨两包（播放器包导出组件/状态机/内核 A/注册表，引擎包导出内核 B + 透传面，各自稳定）；安装拓扑（播放器必装 + 引擎选配，两种画像各交付什么）；消费方验证工程覆盖两种画像。
- `build-and-package`: 交付形态由一 HAR 变两 HAR（播放器 = 纯 ArkTS，引擎 = .so + cpp + 第三方账本随引擎包）；pack.ps1 只裁引擎；两模块各产测试 HAP。

## Impact

- **代码**：`cyplayer/` 重构（PlayerCore 一分为二、新增 KernelRegistry、Index.ets 导出面重排）；新增 `cyffmpeg/` 模块（cpp + types + oh-package.json5 + build-profile.json5 + Index.ets + FfmpegKernel）；今天 4 处 `import native from 'libcyplayer_native.so'`（Index/PlayerCore/ControlPanel/PlayerView）收口为 cyffmpeg 透传层 + 内核接口。
- **包**：两个 ohpm 包，各首发 1.0.0；同一组织审核闸（cy 组织认证审核已在排队）。
- **依赖**：cyffmpeg → cyplayer 单向（拿 PlayerKernel/PlayerState 词汇 + registerKernel）；cyplayer 零模块依赖（内核 A 自带）。
- **测试**：85 条分家两个 ohosTest；golden fixture 随 native 重的测试进 cyffmpeg；InjectionRecorder 复制。
- **脚本/打包**：build.ps1、pack.ps1、fixture 依赖声明、dist/ 产物变两份。
- **文档**：docs/integration.md（API 面表、安装拓扑）、README（两包安装方式）、cyffmpeg/README.md + CHANGELOG.md + LICENSE（上架必备三件）、LGPL-3 Installation Information 落字随引擎包。
- **demo（entry）**：同时依赖两模块，演示两种画像与内核切换。
