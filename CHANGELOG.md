# Changelog

版本号是给消费方锁依赖用的；每条都写"能不能用"的变化，不写内部重构清单。
公共 API 面见 `docs/integration.md`，那边的表与本文件同一个口径。

## 1.1.0 — 2026-12-13（未发布，协议面补齐）

协议面补齐：`ftp://`、`sftp://`、DASH(`.mpd`) 都能用了。

**接入面**

- 新增 `sftp://`（libssh 0.11.5，crypto 后端 mbedTLS——不引入第二套 TLS）与 `ftp://`（FFmpeg 原生）。
- 新增 DASH `.mpd`（libxml2 2.12.10 解析 MPD；单文件 Representation 已验证能起播）。
- 体积：arm64 `.so` +0.73 MB，release HAR 9.33 → **10.01 MB**。

**还没做**

- 真实 ftp/sftp 服务器上的全流程（本轮只证到"协议在、连接类错误正确"）；真实多分片 MPD 的回归。

**回归（2026-12-13 晚补）**

- `ftp://` 与 `sftp://` 对**真实服务器**跑通全流程（open → 读 → seek → 播放），`sftp` 的认证失败与连接失败在错误里可区分（`-13` vs `-5`，18–21 ms 给出结论）。
- DASH 用**包内 ffmpeg 现切**的多分片 MPD 验证（2 个 `SegmentTemplate`），播放时钟正常推进。
- 为让 `sftp` 在应用进程里可用，修了三处依赖：libssh 无 passwd 条目时的用户名兜底、libssh 初始化失败可重试、mbedTLS 打开线程支持；SDK 侧补 `ssh_init()` 与 av_log→hilog 诊断桥（重复日志折叠）。模拟器 `ProtocolRegression` 14 项 / 12 过（两条红为既有账），整套 103 项 / 99 过。

**还没做**

- 主机密钥校验（ffmpeg 的 sftp 不解析 URL query，需 5.3 的注入通道）。
- 凭据打码（5.3）与能力清单成文（5.4）。

## 1.0.0 — 2026-12-05

第一个可以给别的工程 `ohpm install` 的版本。

**接入面**

- `PlayerView` 组件：XComponent、控制面板、手势、菜单、loading、字幕、RGB 回退与表面生命周期
  都在组件里；对外只有 `src / streamIndex / title / autoplay / showControls / defaultInstance /
  active / controller / callbacks`。
- `active` 是回收契约：`false` 停止并释放表面（位置、设置存活），`true` 重新绑定并在原位置续播。
- `PlayerViewController`：宿主对组件下命令（`play/pause/stop/seekTo/state`）。
- 公共入口只留承诺面；`ffmpegCommand` 与 7 个 spike 探针移出到 `Internal.ets`（不随包承诺）。

**播放**

- `decodeStream` 的音频校验和路径修正：立体声 planar 帧（AAC 的 fltp）过去把 `extended_data[0]`
  塞进单元素指针数组交给 swresample，右声道读的是栈垃圾——x86_64 模拟器上实测 SIGSEGV（AudioTrack，
  2026-12-06）。现在传整个 plane 数组，并校验 plane 非空；播放器的音频通路本来就是对的，只有这条
  解码 API 中招。
- `prepareAsync()`：打开跑在 native 线程，状态机新增 `Preparing`；网络不通时 UI 不再被停住，
  2 s 截止后以 `error` 事件回来（静默源实测：+2.03 s，进程存活）。
- 一套动词按 handle 路由（`prepare/play/pause/resume/stop`），`*On` 那套已删除。
- `selectAudioTrack` / `selectSubtitleTrack` / `screenshot` 支持实例级调用。

**分发**

- `scripts/pack.ps1`：重打包出 `arm64-v8a` 单 ABI 的 HAR。实测 HAR 19.76 → 9.33 MB（−52.8%），
  消费方 HAP 41.87 → 20.06 MB（−51.9%）。
- release 构建（`./scripts/build.ps1 release`）关掉 `debug` 元信息，字节码 179 → 101 KB。

**还没做**

- `ftp://`、`sftp://`、mpd/DASH；硬解接线；真机上的列表续播验证。

## 0.x — 开发期

2026-10 到 2026-11 的移植与内核建设（ffmpeg 内核、渲染通路、音频、字幕、SMB、多实例、组件化
的前身）。这段没有对外发布，记录在 `openspec/changes/archive/`。
