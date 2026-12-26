# CYPlayer-HOS

HarmonyOS 上的双内核视频播放器，打成 HAR 给别的工程 `ohpm install`。

内核是 FFmpeg（软解为主，协议面在 FFmpeg 里），另有一个系统 AVPlayer 适配器（`AVPlayerCore`）
作为受限子集，给需要 DRM/系统集成的场合用。UI 层给的是一个组装好的组件，不是一堆零件。

## 三行接入

```json5
// 消费方工程的 entry/oh-package.json5
"dependencies": { "@cy/harmonyos-player": "file:../libs/cyplayer.har" }
```

两包结构：播放器包 `@cy/harmonyos-player` **必装**；FFmpeg 引擎包 `@cy/harmonyos-ffmpeg`
**选配**——装上得多协议全能力（内核 B），不装走系统 AVPlayer（内核 A，能力子集：本地/HTTP(S)/HLS）。
引擎包装上即自注册，播放器的默认内核解析自动选它，消费方不改调用点；要强制系统内核给
`PlayerView({ kernel: 'system' })`。硬解独立包 `@cy/harmonyos-hwdecode` 随引擎依赖自动带上
（引擎 dlopen 它；没装则引擎纯软解，见下方「硬解」节）。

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
  DASH 走 libxml2 2.12.10。ftp/sftp/smbp 的全流程回归已对本地 docker 测试台跑通
  （2026-12-23 起谁测谁本地起台：`tests/beds/start-bed.ps1`，见 `docs/integration.md` 协议测试台节）。
- **硬解（2026-12-25）**：硬解在独立包 `@cy/harmonyos-hwdecode`（`libcyhwdecode.so`，
  OH_AVCodec 同步 buffer 模式），**不在** `@cy/harmonyos-ffmpeg` 的 HAR 内；引擎运行时
  `dlopen` 桥接，包里没有它时自动走软解。H.264/H.265 4:2:0（含 10-bit）的 `decodeStream`
  和播放主路径都接硬解（NV12/NV21 渲染），初始化或运行中失败回退软解并发 `decode-fallback`
  事件；4:4:4/RGB 流与 `setForceFallback` 保持软解。`isHwDecodeActive(handle)` 可观测。
  打包见 `scripts/pack.ps1`（`dist/cyhwdecode.har`），细节与实测数字见 `docs/integration.md`
  的「硬解独立包 cyhwdecode」节；4K AV1（dav1d）仍是软解预算。
- **4K 软解预算（fix-4k-hevc-playback，2026-12-23）**：视频软解启用受限帧线程
  （`clamp(核数, 1, 4)`，FFmpeg 默认是单线程）；4K60 HEVC Main 已有回归夹具与播放级测试
  （修复前单线程冻结在个位数帧，修复后模拟器连续出帧 ×0.858；真机 DEL-AL20 实测 240/240 满帧、0 丢、
  ×1.000）。解码持续跟不上时
  进入可观察、可恢复的降级（`degraded`/`recovered` 事件 + 公共状态里的 `frames_drawn`/`frames_dropped`），
  不再"进度在走画面停死"。24 fps 的旧 ×1.000 数字只覆盖 24 fps 夹具，别读作 4K60 承诺
  （详见 `docs/integration.md` 的线程策略与 4K60 回归节）。
- ABI：分发包只有 `arm64-v8a`。仓库的调试构建另带 `x86_64` 给模拟器，用 `scripts/pack.ps1` 裁掉。
- 实例上限 8、表面槽 8，超了报 `the surface registry is full`。
- 兼容 SDK：`compatibleSdkVersion 26.0.0`。

## 换一台电脑：克隆下来就能开工

仓库里自带一切"跨机器能带走的"：锁文件（`oh-package-lock.json5`，`ohpm install` 由构建脚本跑）、
全部测试夹具（golden / 4K 编解码阶梯 / 4K60 HEVC / 真实 4K60 片源 48.7 MB）、协议测试台的
docker 脚本与固定主机密钥、`third_party/` 预编译产物。剩下来只缺"这台机器自己的东西"：
DevEco Studio（SDK 装好一次）与 Docker Desktop（跑协议测试台/真实 4K60 片源用），以及 `hdc` 在 PATH 上
（DevEco 的 `sdk\default\openharmony\toolchains`，或 command-line-tools 自带）。

```powershell
pwsh scripts/doctor.ps1                   # 0. 体检：缺什么、装在哪、DEVECO_HOME 怎么覆盖
./scripts/build.ps1 test                  # 1. ohpm install + HAR + demo HAP + 两个测试 HAP
pwsh tests/beds/start-bed.ps1 up          # 2. 本地协议测试台（docker：ftp 2121 / sftp 2222 / smb 4445，账号 cyp / cyp-pass）
hdc -t 127.0.0.1:5555 install -r entry/build/default/outputs/default/entry-default-signed.hap
```

模拟器访问宿主用 `10.0.2.2`（demo 字段与测试的默认值）；真机把宿主 WLAN IP 填进 demo 同一字段，
起台时带 `-PasvAddress <ip>`。容器只停不删、`start-bed.ps1 up` 复用已有容器（详见 `tests/beds/README.md`）。

跑测试（模拟器先亮屏解锁）：

```powershell
hdc -t 127.0.0.1:5555 shell "power-shell wakeup; power-shell setmode 602"
hdc -t 127.0.0.1:5555 shell "uitest uiInput swipe 640 2200 640 700 300"
hdc -t 127.0.0.1:5555 install -r cyffmpeg/build/default/outputs/ohosTest/cyffmpeg-ohosTest-signed.hap
hdc -t 127.0.0.1:5555 shell "aa test -b com.yellowei.player -m cyffmpeg_test -s unittest OpenHarmonyTestRunner -s class ProtocolRegression -s timeout 240000"
```

`cyplayer` 的测试 HAP 在 `cyplayer/build/default/outputs/ohosTest/cyplayer-ohosTest-signed.hap`
（`-m cyplayer_test`）。demo 与测试 HAP 是同一个 bundle，安装会互相覆盖，装完 demo 要跑测试时重装一遍即可。

## Demo（entry 模块）

装 `entry-default-signed.hap` 后从首页进：**4K 专项测试**（`pages/Play4K`）、列表场景、内核演示 ·
FFmpeg、内核演示 · 系统、图标墙。

4K 专项页是 `fix-4k-hevc-playback` 的可播入口：点选即播 4 个本地 4K 阶梯片源（4K60 HEVC 4 s / 240 帧
59.94 fps，三档 4 s / 24 fps 的 HEVC / VP9 / AV1）或经测试台 FTP 的真实 4K60 片源（BBB 10 s ·
Main 10 · 24 Mbps）；实时显示 `drawn / dropped / fps / 位置 / 时长`、状态机状态与 `degraded / recovered`
事件；**一键巡检**顺序播本地 4 项并列出各自出帧率。模拟器实测：4K60 HEVC 51.4 fps（4 vCPU）、
4K HEVC 24.0、4K AV1 14.5、4K VP9 24.0；真实 4K60 档 drawn 0→105、dropped 170、`降级：是`（`degraded` 事件）。

## 构建与打包

```powershell
./scripts/build.ps1 release   # HAR（release 字节码）+ demo HAP
./scripts/pack.ps1            # dist/cyplayer-arm64.har（19.76 → 9.33 MB）
./scripts/build.ps1 test      # 追加 ohosTest 的测试 HAP
pwsh scripts/doctor.ps1       # 换机体检（构建前先跑）
```

消费方样例在 `fixture/har-consumer`：它只依赖 `file:../libs/cyplayer.har`，没有任何源码路径。

## 文档

- `docs/integration.md` — 公共 API 六组表、状态机、错误码、以及每一条实测记录（含失败与归因）。
- `openspec/` — 变更与规格：需求为什么是现在这样。
- `cyplayer/LICENSES/`、`THIRD_PARTY_LICENSES.md` — 第三方许可（FFmpeg LGPL-3.0、libsmb2、mbedtls、zlib、sonic、dav1d）。

## 许可

MIT（本仓库代码）。第三方组件各自从其许可。FFmpeg 静态链入（LGPL-3.0），重链义务以
「重链能力 + 书面要约」履行：仓库带着 configure 行、交叉编译脚本与预编译对象，拿着就能重链；
没仓库的消费方向发布者书面索取 Corresponding Source 与重链信息，应请求提供，三年有效。
