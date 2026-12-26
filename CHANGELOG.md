# Changelog

版本号是给消费方锁依赖用的；每条都写"能不能用"的变化，不写内部重构清单。
公共 API 面见 `docs/integration.md`，那边的表与本文件同一个口径。

## 2026-12-26 发布 — 硬解独立包 cyhwdecode（player/ffmpeg 1.0.3、hwdecode 1.0.0）

4K60 HEVC 真机卡顿的根因是 FFmpeg 软解吞吐不足（~54 fps < 60）。硬解不放进 FFmpeg 的 HAR：

- 新增独立包 `@cy/harmonyos-hwdecode`（`cyhwdecode/`，`libcyhwdecode.so`，OH_AVCodec 同步 buffer 模式，
  H.264/H.265 输入 Annex-B、输出 NV12/NV21/YUV420P）。`scripts/pack.ps1` 产出 `dist/cyhwdecode.har`。
- `@cy/harmonyos-ffmpeg` 通过 `dlopen("libcyhwdecode.so")` 桥接（`hw_bridge.c`），CMake/HAR 都不含
  OH_AVCodec 平台解码库；`cyffmpeg.har` 只带 `libcyffmpeg.so`，依赖 `@cy/harmonyos-hwdecode` 单独安装。
- `decodeStream(..., use_hw)` 与播放主路径都接硬解；播放端新增 NV12/NV21 渲染（`renderer_draw_hw`）、
  硬解 seek（flush+restart）、运行中失败发 `decode-fallback` 事件并回退软解；新增观测
  `isHwDecodeActive(handle)`。`setForceFallback` / 4:4:4 流保持软解。
- 新夹具 `hw-h264-420.mp4` / `hw-h265-420.mp4` + `hw-expected.json` + 软解参考帧
  `hw-ref-*-frame0.bin`（`tests/hw-decode/gen.py`）；新测试 `HwDecode`（5 用例）与 `HwPlayback`
  （5 用例，含 8-bit 渲染对软解参考、真实 4K60 Main10 硬解渲染）。
- **10-bit P010 收敛**：平台对 Main10 报 NV12 但交 16-bit 采样（stride=2×width），`cyhw_get_frame`
  取高字节收敛成紧排 8-bit NV12，修复直读导致的左半幅拉伸/暗绿偏色。
- 真机 DEL-AL20 `HwDecode` 5/5、`HwPlayback` 5/5、`Playback4K60` 1/1（4K60 硬解满 60 fps、0 丢）；
  真实 `bbb-4k60-hevc.mp4`（Main10）硬解满帧、画面目检正常。详见 `docs/integration.md`
  「硬解独立包 cyhwdecode」。
- **AAC 解码改用定点 `aac_fixed`**：float `aac` 在 arm64 NEON 与 x86 之间不 bit-exact，无法做稳定
  的逐帧校验基线；`decodeStream` 与播放音频路径对 AAC 统一走 spec 定点解码器（跨 asm 确定，
  听感无差异），音频 golden 基线同步用 `aac_fixed` 重生成。
- **既有验证套件收尾**：`GoldenDecode` 音频 frame[7] 校验和、`Screenshot` 的 `gl_path_readback` /
  `the_two_paths` 像素比对修复（GL 回读 bottom-up 翻转、GL-vs-参考改为容差比对），真机
  `GoldenDecode` 4/4、`Screenshot` 3/3；全量回归 62/63（唯一红为既有 HLS 时钟账，非本次引入）。
- **HLS 起播时钟账修复**：HLS fMP4 demuxer 按段先发全部视频再发音频，内联视频 pacing 把首个
  音频包推迟一段时长，导致音频时钟锚定晚、起播报告时钟≈0（`hls_full_pipeline_like_local`
  "clock only advanced ~36 ms"）。播放循环加本地启动预卷（首音频包前只队列视频不绘制、让
  demux 抢先到音频，首音频后 paced 回放）+ 绘制时位置回退（音频未锚定时位置跟随所画帧，兼顾
  纯视频 DASH）。真机 HLS/DASH/dash_multi 隔离 4/4、重启后全量 62/63（HLS 时钟随墙钟；唯一红
  为 `AudioSpike` 实时回调梯度偶发欠载，独立于播放路径）。详见 `docs/integration.md`
  「既有验证套件收尾：HLS 起播时钟账」。

## 1.1.0 — 2026-12-13（未发布，协议面补齐）

`ftp://`、`sftp://`、DASH(`.mpd`) 都能用，并且都有真实数据流过的证据。

**接入面**

- 新增 `sftp://`（libssh 0.11.5，crypto 后端 mbedTLS——不引入第二套 TLS）与 `ftp://`（FFmpeg 原生）。
- 新增 DASH `.mpd`（libxml2 2.12.10 解析 MPD）。
- 体积：arm64 `.so` +0.73 MB，release HAR 9.33 → **10.02 MB**。

**凭据**

- `prepare(url, streamIndex?, { user?, password?, verifyHost?, knownHosts? })`：口令可以不出现在 URL 里，`PlayerView` 用 `sourceOptions` 传同一份。
- `redactUrl()` 导出：任何要显示的片源先过它（`sftp://u:***@host/x.mp4`）；native 每个 URL 日志点已内置同一规则，URL 内嵌的老写法也不会漏——实测整轮 hilog 搜口令 **0 命中**。
- `verifyHost` 是真检查：ffmpeg 的 sftp 没有这个开关（`verifyhost` 属于 TLS），SDK 自己起一次 libssh 短连接查 `known_hosts`，判词独立于认证失败；把主机公钥写进 `knownHosts` 后正过。

**实测**

- `ftp://` 与 `sftp://` 对真实服务器跑通 open → 读 → seek → 播放；`sftp` 的错口令是 `-13`（18–21 ms），连接失败是 `-5`。
- DASH 用包内 ffmpeg 现切的多分片 MPD（2 个 `SegmentTemplate`）播放，时钟正常推进。
- 模拟器 `ProtocolRegression` **19 项 / 17 过**（两条红为既有账：HLS 时钟、smbp errno 4）。

**能力清单**

- 从产物数出来（`llvm-nm` 扫 `ff_*_decoder/_demuxer/_protocol` 数据符号，两个 ABI 一致）：**506 解码器 / 357 解封装器 / 41 协议**（另 183 编码器，播放器不承诺）。全表 `docs/capabilities.txt`，读法、符号与 URL 名的差异（`ff_libssh_protocol` 就是 `sftp://`）以及各协议"能负责/只在编译里"的状态写在 `docs/integration.md` 的同名章节。

**还没做**

- known_hosts 的写入/首次信任 API；口令的内存清零（记为已知缺口）。
- 4K AV1 实时：dav1d 已在包里（1080p AV1 96/96 帧 1.000×、10-bit 同样 96/96），4K AV1 模拟器只有 46/96（0.479×），按软解预算排。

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
