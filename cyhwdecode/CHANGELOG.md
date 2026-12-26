# Changelog — @cy/harmonyos-hwdecode

## 1.0.0 — 2026-12-26（首发：硬解独立包）

4K60 HEVC 真机卡顿的根因是 FFmpeg 软解吞吐不足（~54 fps < 60）。硬解不放进 FFmpeg 的 HAR，
独立成本包（fix-4k-hevc-playback）：

- `libcyhwdecode.so`：OH_AVCodec 同步 buffer 模式视频硬解（H.264/H.265 输入 Annex-B，输出
  NV12/NV21/YUV420P），双 ABI（arm64-v8a + x86_64）。C API 见 `src/main/cpp/include/cyhwdecode.h`。
- **10-bit Main10（P010）收敛**：平台对 Main10 报 NV12 但实交 16-bit 采样（stride=2×width），
  `cyhw_get_frame` 取高字节收敛成紧排 8-bit NV12（修复直读导致的左半幅拉伸/暗绿偏色）。
- ArkTS 面只给身份与能力探测：`hwDecodeVersion()` / `hwDecodeProbe()`（AVC/HEVC/AV1/VP9 的
  OH_AVCodec 起步梯度）。播放逻辑不在本包——引擎包 `@cy/harmonyos-ffmpeg` 运行时
  `dlopen("libcyhwdecode.so")` 使用；没装本包时引擎纯软解。
- 真机 DEL-AL20：`HwDecode` 5/5、`HwPlayback` 5/5、`Playback4K60` 1/1（4K60 HEVC 硬解满
  60 fps、0 丢帧）；真实 `bbb-4k60-hevc.mp4`（Main10）硬解满帧、画面目检正常。