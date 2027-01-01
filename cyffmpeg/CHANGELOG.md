# Changelog — @cy/harmonyos-ffmpeg

## 1.0.4 — 2027-01-01（hardwareDecode 偏好生效；硬解可用性探测）

- **`hardwareDecode` 设置真正生效**：新增原生导出 `setHwDecodeH(handle, on)`
  （`playback_set_hw_decode`）—— `on=false` 时对原本可硬解的 H.264/H.265 4:2:0 流也强制软解；
  `on=true`（默认）恢复硬解主路径。prepare-time：在下一次 prepare 生效；registry 实例各自持有
  偏好且跨 stop→prepare 存活，legacy 默认槽（handle 0）偏好跨重开继承（pending 值）。
- `FfmpegKernel` 的 `applySetting('hardwareDecode')` 路由到 `native.setHwDecodeH`（此前只存值）。
- **新增可用性探测导出**：`hwDecodeStatus()`（0 可用 / 1 未引入硬解包 / 2 设备无硬解）与
  `isHwDecodeAvailable()`（= 状态 0 时为 true）。设备判据是平台
  `OH_AVCodec_GetCapabilityByCategory(mime, false, HARDWARE)` 对 AVC/HEVC 的查询（经 hwdecode
  的 `cyhw_hw_supported()` 暴露），不是 `cyhw_probe`（其 CreateByMime 可能落软解）。
- 依赖 `@cy/harmonyos-hwdecode` ^1.0.1（提供 `cyhw_hw_supported`）。
- `HwPlayback` 新增两用例：`hw_preference_forces_software_then_restores_hardware`（偏好关→强制
  软解仍出帧；偏好开→回硬解主路径）、`hwdecode_availability_probe`（引入包时可用）。

## 1.0.3 — 2026-12-26（硬解独立包 cyhwdecode；HLS 起播时钟）

- 硬解实现移出本包：新增独立包 `@cy/harmonyos-hwdecode`（`libcyhwdecode.so`），本包只保留
  `hw_bridge.c`（`dlopen/dlsym`）与 `hw_backend.c`（解码接口的硬解 producer + 播放用同步
  `hw_play_*` 客户端）；CMake 不再链接任何 OH_AVCodec 库，`.so`/HAR 内不含平台解码代码。
- `decodeStream(..., use_hw=true)` 对 4:2:0 H.264/H.265 走硬解，失败（含 4:4:4/RGB 流）从运行时
  回退软解并置 `stats.fell_back=1`。
- 播放主路径接入硬解（H.264/H.265 4:2:0/10-bit；`setForceFallback` 或 4:4:4 流保持软解）：
  新增 `renderer_draw_hw`（NV12/NV21/YUV420P）、硬解 seek flush、`decode-fallback` 事件与
  观测导出 `isHwDecodeActive(handle)`。
- 新夹具 `hw-h264-420.mp4` / `hw-h265-420.mp4` / `hw-expected.json` + 软解参考帧
  `hw-ref-*-frame0.bin`；`HwDecode` 5 用例、`HwPlayback` 5 用例（含渲染对软解参考、真实 4K60
  Main10 硬解渲染）。舞台页面补齐 a/b/rebind/shot 表面并 `setRenderFlip(0,true)`。
- 硬解内核修复 10-bit P010：平台报 NV12 实交 16-bit 采样（stride=2×width），`cyhw_get_frame`
  取高字节收敛成紧排 8-bit NV12（修复左半幅拉伸/暗绿偏色）。
- AAC 解码统一走定点 `aac_fixed`（float `aac` 跨 arm64/x86 不 bit-exact，无法做稳定逐帧基线）；
  音频 golden 基线同步用 `aac_fixed` 重生成（`sample_fmt` 记 s32p）。`GoldenDecode` 真机 4/4。
- `Screenshot` 像素比对修复：GL 回读按 bottom-up 翻转行、GL-vs-参考由逐字节改为容差（mean ≤ 8/255，
  与两路径同口径），两个 GL 用例显式 `setRenderFlip(handle,true)`。真机 `Screenshot` 3/3。
- HLS 起播时钟账修复（`playback.c`）：HLS fMP4 demuxer 按段先发全部视频再发音频，内联视频
  pacing 推迟首个音频包→音频时钟锚定晚、起播报告时钟≈0。播放循环加本地启动预卷（首音频包前
  只队列视频不绘制、让 demux 抢先到音频，首音频后 paced 回放；cap/seek/EOF 兜底不丢帧）+
  绘制时位置回退（音频未锚定时位置跟随所画帧，兼顾纯视频 DASH 的 EOF flush）。真机
  HLS/DASH/dash_multi 隔离 4/4、重启后全量 62/63（唯一红 `AudioSpike` 为独立实时回调偶发欠载）。

## 1.0.2 — 2026-12-22（双 ABI 发布件 + 每实例画面比例）

- **双 ABI 发布件**：发布件从 arm64 单 ABI 改为双 ABI（arm64-v8a + x86_64），消费方从 registry 直装即可在模拟器跑，不必再拿本地 fixture 件。代价是包体多带一份 x86_64 的 `.so`（约 10 MB）。`scripts/pack.ps1` 的发布件改名 `cyffmpeg-dual.har`；fixture 件 `cyffmpeg.har` 不变（仍双 ABI + `file:` 依赖）。
- **每实例画面比例**：新增原生导出 `setModeH(handle, mode)` / `modeH(handle)`。`renderMode` 此前只到 owner 的旧式 `setMode`，现在 registry 实例各有自己的 `mode` 字段（与 speed/volume 同列存活：unbind 后仍在，bind 重新喂给 renderer），互不影响。`modeH` 返回实例当前模式（`-1` = 无此实例）。配套播放器包 `@cy/harmonyos-player` 1.0.2。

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