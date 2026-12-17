# @cy/harmonyos-ffmpeg

CYPlayer 的可选 FFmpeg 引擎包（内核 B）。播放器包 `@cy/harmonyos-player` 必装，本包
选配——装上即得多协议全能力，不装则播放器走系统 AVPlayer（内核 A）照样工作。这就是拆包
存在的理由：消费方可选装。

- ohpm 包名：`@cy/harmonyos-ffmpeg`
- 依赖：`@cy/harmonyos-player`（引擎取它的接口词汇 + registerKernel；方向是引擎 → 播放器，单向）
- 源码仓库：<https://github.com/yellowei/CYPlayer-HOS>

## 安装

```bash
ohpm install @cy/harmonyos-ffmpeg
```

播放器包必装，本包选配：

```json5
// 消费方工程的 entry/oh-package.json5
"dependencies": {
  "@cy/harmonyos-player": "^1.0.0",
  "@cy/harmonyos-ffmpeg": "^1.0.0"
}
```

## 使用

装了就生效——引擎包载入即自注册内核 B，播放器的默认内核解析自动选它，消费方不改任何调用点：

```ts
import { PlayerView } from '@cy/harmonyos-player';
import '@cy/harmonyos-ffmpeg';   // 副作用 import：registerKernel('ffmpeg', …)

PlayerView({ src: url, autoplay: true })   // 默认内核 → 引擎 B（FFmpeg）
```

要强制系统内核（轻 footprint、无 .so、能力子集），给 PlayerView 一个 `kernel: 'system'`：

```ts
PlayerView({ src: url, kernel: 'system' })   // → 内核 A（AVPlayerCore）
```

显式 `'ffmpeg'` 而引擎没装时**报错点名缺装**（不静默降级）——这是 D4 的约定。

## 两画像

| 画像 | 装什么 | 内核 | HAP |
| --- | --- | --- | --- |
| 只装（轻） | 播放器包 | A（系统 AVPlayer） | 无 .so；能力子集：本地 / HTTP(S) / HLS |
| 全装（全） | 两包 | B（FFmpeg） | 带 .so；全协议 + 全能力 |

## 包内内容

- `FfmpegKernel`：实现播放器包的 `PlayerKernel` 接口，复用其 `PlaybackMachine`（不重复状态机）。
- `src/main/cpp/` + `libcyffmpeg.so`：FFmpeg 原生核（EGL/GLES 渲染、NAPI 桥）。
- 原生透传（`avVersion` / `probeStreams` / `playVideo` / `setSpeed` / `screenshot` / …）：与播放器包
  同名同形，供直驱引擎、自建 UI 的消费方。
- 第三方账本随引擎包：`LICENSES/`、`THIRD_PARTY_LICENSES.md`（FFmpeg LGPL-3.0、libsmb2、mbedtls、
  zlib、sonic、dav1d）。

## 构建与打包

```powershell
./scripts/build.ps1            # 源码构建（HAR + demo HAP，调试带 x86_64）
./scripts/pack.ps1             # dist/cyffmpeg-arm64.har（发布形态，arm64）+ cyffmpeg.har（双 ABI，供 fixture）
```

## 许可

MIT（本仓库代码）。FFmpeg 静态链入（LGPL-3.0），重链义务这样履行：仓库带着 FFmpeg 的 configure 行、
交叉编译脚本（`third_party/build/`）与预编译的逐 ABI 对象（`third_party/prebuilt/`），拿着它们就能
重链；没仓库的消费方，向发布者书面索取 Corresponding Source 与重链信息，应请求提供，三年有效。