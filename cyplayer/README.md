# CYPlayer-HOS

HarmonyOS 上的双内核视频播放器，打成 HAR 给别的工程 `ohpm install`。

- ohpm 包名：`@cy/harmonyos-player`
- 源码仓库：<https://github.com/yellowei/CYPlayer-HOS>

内核是 FFmpeg（软解为主，协议面在 FFmpeg 里），另有一个系统 AVPlayer 适配器（`AVPlayerCore`）
作为受限子集，给需要 DRM/系统集成的场合用。UI 层给的是一个组装好的组件，不是一堆零件。

## 三行接入

```bash
ohpm install @cy/harmonyos-player
```

```json5
// 消费方工程的 entry/oh-package.json5
"dependencies": { "@cy/harmonyos-player": "^1.0.0" }
```

两包结构：本包（播放器）**必装**；FFmpeg 引擎包 `@cy/harmonyos-ffmpeg` **选配**——装上得多协议
全能力（内核 B），不装走系统 AVPlayer（内核 A，能力子集：本地/HTTP(S)/HLS）。引擎包装上即自注册，
默认内核解析自动选它；要强制系统内核给 `PlayerView({ kernel: 'system' })`。

```ts
import { PlayerView } from '@cy/harmonyos-player';
// 选配：装引擎则加这一行（副作用 import，引擎自注册内核 B）
// import '@cy/harmonyos-ffmpeg';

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
| 协议 | 本地文件、`http(s)`、HLS、`rtmp`、`rtsp`、`ftp`、`sftp`（libssh/mbedTLS）、DASH(`.mpd`, libxml2)、SMB2（`smbp://`，含 `smbProbe` 验主机与口令） |
| 多实例 | 8 个实例、8 个表面槽；列表场景的回收契约内置 |
| 内核 | FFmpeg 内核（默认）+ 系统 AVPlayer 适配器（子集） |

## 已知限制（先读这段）

- `ftp://`、`sftp://`、DASH(`.mpd`) 已编译进库（2026-12-13）：`sftp` 走 libssh 0.11.5 + mbedTLS 后端，
  DASH 走 libxml2 2.12.10。目前验证到"协议在、能起播"这一层（DASH 用手写 MPD + 本地片源跑通；sftp/ftp
  是连接类错误的编译在证明），**真实服务器上的全流程回归还没做**。
- **硬解未接**：当前全部走软解。真机上 AVC/HEVC/AV1/VP9 四个解码器都能起来（`hwProbe` 2026-12-06 全
  PASS），但框架不交应用可寻址缓冲，取不到帧——这是平台约束，不是开关没打开；4K 高码率请按软解预算，
  4K AV1 在节拍路径上尤其紧（数字见 `docs/integration.md` 的 dav1d 节）。
- ABI：ohpm 上的包只带 `arm64-v8a`（真机形态，`scripts/pack.ps1` 从双 ABI 构建裁出，约省一半体积）。
  要在 x86_64 模拟器上跑，从源码仓库构建即可，调试构建自带 `x86_64`。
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

FFmpeg 是静态链入的（LGPL-3.0），重链义务这样履行：仓库里带着 FFmpeg 的 configure 行、
交叉编译脚本（`third_party/build/`）与预编译的逐 ABI 对象（`third_party/prebuilt/`），拿着
它们就能重链；没仓库的消费方，向发布者书面索取 Corresponding Source 与重链信息（对象文件或
构建脚本），应请求提供，三年有效。设备的签名门禁是平台性质，不是许可选择——不主张 boot-chain lock。
