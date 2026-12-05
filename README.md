# CYPlayer-HOS

HarmonyOS 上的双内核视频播放器，打成 HAR 给别的工程 `ohpm install`。

内核是 FFmpeg（软解为主，协议面在 FFmpeg 里），另有一个系统 AVPlayer 适配器（`AVPlayerCore`）
作为受限子集，给需要 DRM/系统集成的场合用。UI 层给的是一个组装好的组件，不是一堆零件。

## 三行接入

```json5
// 消费方工程的 entry/oh-package.json5
"dependencies": { "@cy/harmonyos-player": "file:../libs/cyplayer.har" }
```

```ts
import { PlayerView } from '@cy/harmonyos-player';

PlayerView({ src: url, autoplay: true })
  .width('100%').height(240)
```

列表里再补一个 `active`（是否在屏上），组件自己负责停、放表面、回滑续播：

```ts
PlayerView({ src: url, active: this.vis[i] })
```

需要按钮控制时给一个 `controller`（`play/pause/stop/seekTo/state`）；单实例应用加
`defaultInstance: true`（全进程只许一个持有者）。

## 能做什么

| 面 | 状态 |
| --- | --- |
| 组装式组件 `PlayerView` | XComponent + 面板 + 手势 + 菜单 + loading + 字幕 + 表面生命周期，9 个对外字段 |
| 播放核心 `PlayerCore` | 一套动词（`prepare/play/pause/resume/stop` 按 handle 路由）、轨道切换、截图、倍速、音量 |
| 异步打开 `prepareAsync` | 打开在 native 线程，`preparing → prepared/playing`，UI 不等网络 |
| 协议 | 本地文件、`http(s)`、HLS、`rtmp`、`rtsp`、SMB2（`smbp://`，含 `smbProbe` 验主机与口令） |
| 多实例 | 8 个实例、8 个表面槽；列表场景的回收契约内置 |
| 内核 | FFmpeg 内核（默认）+ 系统 AVPlayer 适配器（子集） |

## 已知限制（先读这段）

- `ftp://`、`sftp://`、mpd/DASH **未接**（libssh/libxml2 交叉编译还没做）；遇到会以"不支持的协议"失败。
- **硬解未接**：当前全部走软解。真机上 AVC/HEVC/AV1/VP9 四个解码器都能起来（`hwProbe` 2026-12-06 全
  PASS），但框架不交应用可寻址缓冲，取不到帧——这是平台约束，不是开关没打开；4K 高码率请按软解预算。
- **AV1 不能播**：这一版 `libavcodec.a` 里没有软件 AV1 解码器（只有 `av1dec` 硬解包装器），dav1d 只进了
  许可还没链进解码阶梯；硬解那条又被上一条挡住。要支持 av01 得单独做 dav1d 交叉编译 + 静态链入。
- ABI：分发包只有 `arm64-v8a`。仓库的调试构建另带 `x86_64` 给模拟器，用 `scripts/pack.ps1` 裁掉。
- 实例上限 8、表面槽 8，超了报 `the surface registry is full`。
- 兼容 SDK：`compatibleSdkVersion 26.0.0`。

## 构建与打包

```powershell
./scripts/build.ps1 release   # HAR（release 字节码）+ demo HAP
./scripts/pack.ps1            # dist/cyplayer-arm64.har（19.76 → 9.33 MB）
./scripts/build.ps1 test      # 追加 ohosTest 的测试 HAP
```

消费方样例在 `fixture/har-consumer`：它只依赖 `file:../libs/cyplayer.har`，没有任何源码路径。

## 文档

- `docs/integration.md` — 公共 API 六组表、状态机、错误码、以及每一条实测记录（含失败与归因）。
- `openspec/` — 变更与规格：需求为什么是现在这样。
- `cyplayer/LICENSES/`、`THIRD_PARTY_LICENSES.md` — 第三方许可（FFmpeg LGPL-3.0、libsmb2、mbedtls、zlib、sonic、dav1d）。

## 许可

MIT（本仓库代码）。第三方组件各自从其许可。
