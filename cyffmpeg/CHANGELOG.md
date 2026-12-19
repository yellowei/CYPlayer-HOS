# Changelog — @cy/harmonyos-ffmpeg

## 1.0.2 — 2026-12-19（双 ABI 发布件）

发布件从 arm64 单 ABI 改为双 ABI（arm64-v8a + x86_64）：消费方从 registry 直装即可在模拟器跑，
不必再拿本地 fixture 件。代价是包体多带一份 x86_64 的 `.so`（约 10 MB）。`scripts/pack.ps1` 的发布件
改名 `cyffmpeg-dual.har`；fixture 件 `cyffmpeg.har` 不变（仍双 ABI + `file:` 依赖）。代码与 `.so` 不变。

## 1.0.1 — 2026-12-17（文档）

纯文档版，代码与 `.so` 不变：README 补「发布要求」节（4 文件 + 本包特有的发布件/fixture 件依赖分两套表）。播放器包 `@cy/harmonyos-player` 同步发 1.0.1。

## 1.0.0 — 2026-12-15

拆包首发（openspec change `split-cyffmpeg-engine`）。把单 HAR 拆成播放器包（必装）+ 本引擎包
（选配），消费方可按需选画像。

- `FfmpegKernel`：内核 B，实现播放器包的 `PlayerKernel` 接口，复用其 `PlaybackMachine`。
- 载入即自注册：`import '@cy/harmonyos-ffmpeg'` → `registerKernel('ffmpeg', …)`；播放器默认
  内核解析自动选引擎，不改调用点。
- 原生透传（`avVersion` / `depsReport` / `smbProbe` / `probeStreams` / `playVideo` / `setMode` /
  `stopVideo` / `setSpeed` / `clocks` / `playbackStatus` / `seekTo` / `setVolume` / 轨道切换 /
  `screenshot` / `subtitleEvents` / 实例注册表 / …）与播放器包同名同形，供直驱引擎的自定义 UI。
- 依赖方向：引擎 → 播放器（单向）。播放器包零模块依赖——这是可选性的基础。
- `.so` 二进制作物只随本包；播放器包的 `.so` 依赖只解析 types（HAR 内自带）。
- 分发包 `arm64-v8a`（`scripts/pack.ps1` 从双 ABI 裁出）；调试构建另带 `x86_64` 给模拟器。