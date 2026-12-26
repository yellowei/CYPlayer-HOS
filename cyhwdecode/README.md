# @cy/harmonyos-hwdecode

CYPlayer 的硬解独立包：OH_AVCodec 视频硬解码（`libcyhwdecode.so`），**刻意不放进 FFmpeg 引擎包**——
平台解码后端不属于 FFmpeg。引擎包 `@cy/harmonyos-ffmpeg` 运行时 `dlopen("libcyhwdecode.so")` 用它；
没装本包时引擎纯软解，装了即得硬解（4:2:0 H.264/H.265 含 10-bit Main10，真机 4K60 HEVC 满 60 fps）。

- ohpm 包名：`@cy/harmonyos-hwdecode`
- 依赖：无（纯平台 OH_AVCodec，不链 FFmpeg）
- 源码仓库：<https://github.com/yellowei/CYPlayer-HOS>

## 安装

```bash
ohpm install @cy/harmonyos-hwdecode
```

通常不必手装——它是引擎包 `@cy/harmonyos-ffmpeg` 的依赖，随引擎自动解析。当前源码仓交付形态为
`dist/cyhwdecode.har`（`scripts/pack.ps1` 产出，双 ABI：arm64-v8a + x86_64），fixture 消费方以
`file:` 依赖直读 `libs/cyhwdecode.har`。

## 使用

消费方一般不直接调本包：装上后引擎的播放主路径与 `decodeStream(..., use_hw)` 自动走硬解，
失败（4:4:4 流 / `setForceFallback` / 运行中解码错误）自动回退软解。本包的 ArkTS 面只给身份与能力探测：

```ts
import { hwDecodeVersion, hwDecodeProbe } from '@cy/harmonyos-hwdecode';

hwDecodeVersion();   // 包版本标识
hwDecodeProbe();     // AVC/HEVC/AV1/VP9 的 OH_AVCodec 起步梯度（failed_at = -1 即全过）
```

引擎侧走 C API（`src/main/cpp/include/cyhwdecode.h`）：同步 buffer 模式，输入
Annex-B、输出 NV12/NV21/YUV420P；10-bit Main10 平台报 NV12 实交 16-bit 采样（P010，stride=2×width），
`cyhw_get_frame` 取高字节收敛成紧排 8-bit NV12。

## 包内内容

- `libcyhwdecode.so`：OH_AVCodec 同步 buffer 模式解码内核（create/configure/start/送包/取帧/flush）。
- `Index.ets`：`hwDecodeVersion` / `hwDecodeProbe`（身份 + 能力探测，不含播放逻辑）。

## 构建与打包

```powershell
./scripts/build.ps1            # 源码构建（随全仓，双 ABI）
./scripts/pack.ps1             # dist/cyhwdecode.har（passthrough）
```

## 许可

MIT（本仓库代码）。只用平台 OH_AVCodec API，无第三方静态链入。