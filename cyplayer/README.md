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
"dependencies": { "@cy/harmonyos-player": "^1.0.4" }
```

包结构：本包（播放器）**必装**；FFmpeg 引擎包 `@cy/harmonyos-ffmpeg` **选配**——装上得多协议
全能力（内核 B），不装走系统 AVPlayer（内核 A，能力子集：本地/HTTP(S)/HLS）。引擎包装上即自注册，
默认内核解析自动选它；要强制系统内核给 `PlayerView({ kernel: 'system' })`。硬解独立包
`@cy/harmonyos-hwdecode` 随引擎依赖自动带上（引擎运行时 dlopen 它；没装则引擎纯软解）。面板底排
自带「硬解」开关，宿主零接线：可用性跟 hwdecode 包是否引入 + 设备是否有硬解器走，不满足时置灰
并提示原因（「未引入硬解SDK」/「当前设备不支持硬解」）。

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
| 硬解 | 经 `@cy/harmonyos-hwdecode`（随引擎依赖）：4:2:0 H.264/H.265 含 10-bit，真机 4K60 HEVC 满 60 fps；失败自动回退软解（`decode-fallback` 事件） |

## 已知限制（先读这段）

- 协议面已做**真实服务器全流程回归**（2026-12-23 起，本地 docker 测试台 ftp/sftp/smb，
  `ProtocolRegression` 套件）：ftp/sftp 下载播放、SMB2（`smbp://`，支持 `host:port`）、HLS
  全管线（起播时钟随墙钟）、DASH 起播与多段均在真机过账。测试台一键脚本 `tests/beds/start-bed.ps1`。
- **硬解已接**（2026-12-25，独立包 `@cy/harmonyos-hwdecode`，OH_AVCodec 同步 buffer 模式）：
  4:2:0 H.264/H.265（含 10-bit Main10）硬解 + NV12/NV21 渲染，真机 4K60 满帧。范围外仍软解：
  4:4:4 流、AV1/VP9（dav1d 等）、`setForceFallback`；4K AV1 软解在节拍路径上尤其紧
  （数字见 `docs/integration.md` 的 dav1d 节）。
- ABI：本包不含 `.so`；引擎包 `@cy/harmonyos-ffmpeg` 自 1.0.2 起发布件为双 ABI（`arm64-v8a` + `x86_64`），从 registry 直装即可在真机与 x86_64 模拟器上跑（代价是包体多带约 10 MB 的 x86_64 `.so`）。硬解包 `cyhwdecode.har` 同为双 ABI；硬解可用性取决于设备 OH_AVCodec 能力，不可用时引擎自动软解。
- 实例上限 8、表面槽 8，超了报 `the surface registry is full`。
- 兼容 SDK：`compatibleSdkVersion 26.0.0`。

## 依赖版本

静态链入交付 `.so` 的第三方组件（逐项读各自 LICENSE/COPYING 实测，非 GitHub spdx 字段；文本随包在 `LICENSES/`）：

| 组件 | 版本 | 许可 | 用途 |
| --- | --- | --- | --- |
| FFmpeg | 7.1.5 | LGPL-3.0-or-later | 软解核心 + 协议面（mbedtls 强制 `--enable-version3`，落 lgplv3） |
| libsmb2 | 6.2 | LGPL-2.1-or-later | SMB2（`smbp://`，含 `smbProbe`） |
| mbedtls | 3.6.7 | Apache-2.0（取 Apache 侧） | TLS（sftp 的 crypto 后端，不引第二套 TLS） |
| libssh | 0.11.5 | LGPL-2.1 | `sftp://` |
| libxml2 | 2.12.10 | MIT | DASH `.mpd` 解析 |
| dav1d | 1.5.4 | BSD-2-Clause | AV1 软解（FFmpeg 7.1.5 无原生 AV1 解码器，不挂则 AV1 解出 0 帧） |
| sonic | pinned commit（2026-10-20） | Apache-2.0 | 变速不变调（x86_64 上 `SONIC_BYPASS`，arm64 走出货路径） |
| zlib | 1.3.1 | zlib | FFmpeg 依赖 |

账本与重链义务见 `THIRD_PARTY_LICENSES.md`（下方「许可」节摘要）。

## 构建与打包

```powershell
./scripts/build.ps1 release   # HAR（release 字节码）+ demo HAP
./scripts/pack.ps1            # dist/cyplayer.har + cyhwdecode.har（硬解）+ cyffmpeg-dual.har（引擎发布件，双 ABI）
./scripts/build.ps1 test      # 追加 ohosTest 的测试 HAP
```

消费方样例在 `fixture/har-consumer`：它只依赖 `file:../libs/cyplayer.har`，没有任何源码路径。

构建过程钉住的两条机器事实（`scripts/build.ps1` 编码，换机器即生效）：
- **DevEco 的 `jbr\bin` 必须排 PATH 最前**——PackageHap 调裸 `java`，Oracle javapath 桩走注册表找 JRE 会死（`could not find java.dll`），`JAVA_HOME` 救不了（桩不读它）。
- **`DEVECO_SDK_HOME` 指向 SDK；`ohpm install` 须先跑过**（HAR 依赖才解析）。
- 许可文本每次构建镜像进 `resources/rawfile/licenses`（hvigor 只打包模块自身资源，`LICENSES/` 里的到不了 `package/`）。
- 签名：`signing.local.json` 或 `CYP_SIGN_*` 环境变量；都没有 = 无签名构建（HAR 本就不需要签名，demo HAP 故意留 debug）。

## 发布要求

ohpm 发布校验（[publishrequirefile](https://ohpm.openharmony.cn/#/cn/help/publishrequirefile)）要求 `package/` 目录内含 4 个文件，后三者**非空**：

| 文件 | 要求 |
| --- | --- |
| `oh-package.json5` | 必选字段 name / version / description / main；**author 须含 `email` 或 `url`**；license |
| `README.md` | 非空，且含一条 `ohpm install <pkg>` 命令 |
| `LICENSE` | 非空 |
| `CHANGELOG.md` | 非空 |

两条实测坑（2026-12-17，发布 `@cy/harmonyos-player` + `@cy/harmonyos-ffmpeg` 1.0.0 时踩出）：
- **发布件的依赖不能用 `file:` 本地路径**——ohpm 报 `00630022 Local dependency cannot be configured in the package during release`。引擎包对播放器的依赖在发布件里要用版本规格 `^1.0.0`；`scripts/pack.ps1` 因此分两套依赖重写：arm64 发布件用版本规格，双 ABI fixture 件用 `file:` 重写（fixture 直读 `libs/`，无 registry）。
- **debug 构建的 HAR 含源码**（发布时弹 "code asset leakage" 警告）——这是预期：消费方要 `.so` 与重链信息，确认即可，不是错误。

凭据侧：`.ohpmrc` 配 `key_path` / `publish_id` / `crypto_path` / `key_passphrase`（个人中心【认证管理】贴公钥、【复制发布码】得 publish_id）。组织 `cy` 须已认证——否则报 `Failed to verify the OHPM package group`。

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
