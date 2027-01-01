# Changelog

版本号是给消费方锁依赖用的；每条都写"能不能用"的变化，不写内部重构清单。
公共 API 面见 `docs/integration.md`，那边的表与本文件同一个口径。

> **2026-12-16 拆包（openspec change `split-cyffmpeg-engine`）**：单 HAR 拆成播放器包
> `@cy/harmonyos-player`（必装，无 .so，内核 A + 全部 UI）+ FFmpeg 引擎包 `@cy/harmonyos-ffmpeg`
> （选配，带 .so，内核 B，载入即自注册）。播放器包从 `@cy/harmonyos-ffmpeg-player` 改名，新名字开
> 新条目、首发 1.0.0——协议面与能力即下方 1.1.0 条目，另加拆包本身：引擎独立成包、内核可选装
> （只装播放器走系统 AVPlayer，装引擎得多协议全能力）。引擎包自己的 CHANGELOG 在 `cyffmpeg/CHANGELOG.md`。

## 1.0.4 — 2027-01-01（SDK 内置硬解/软解开关）

公共 API 只增不改；配套引擎包 `@cy/harmonyos-ffmpeg` ^1.0.4（硬解经新包
`@cy/harmonyos-hwdecode` ^1.0.1，随引擎依赖自动带上）。

**新增：播放器控件自带「硬解」开关（宿主零接线，开箱即用）**

- `ControlPanel` 底排内置「硬解」chip：可用时显示「硬解·开 / 硬解·关」、点击切换；不可用时置灰
  （灰字、仅显示「硬解」），点击给出原因提示，**不隐藏按钮**。
- 可用性双门控（native `hwDecodeStatus()` 三态）：0 可用 = 已引入 `@cy/harmonyos-hwdecode`
  且设备有硬件解码器；1 = 未引入硬解SDK（提示「未引入硬解SDK」）；2 = 设备无硬解器（模拟器/
  纯软解设备，提示「当前设备不支持硬解」）。**引入包但设备不支持时同样置灰**。
- 切换语义：写 `hardwareDecode` 设置 → 重开生效（prepare-time；registry 实例同 URL 续播）：
  内核 B 提示「已切换为硬解优先 / 已切换为软解」；内核 A（AVPlayer 自管解码）如实提示
  「当前内核自管解码，偏好已记录（对 FFmpeg 内核生效）」。
- `hardwareDecode` 设置默认值改为 `true`（硬解主路径；不合条件的流/设备由引擎自动回退软解）。
- `PlayerViewController` 新增 `setHardwareDecode(on)` 与只读 `hwDecodeActive()`。
- `ControlPanelCallbacks` 新增可选 `onToggleHwDecode` / `onHwUnavailable(reason)`；裸 ControlPanel
  仍渲染 chip 的可用状态（回调可接可不接）。
- 原生声明同步：`setHwDecodeH` / `isHwDecodeAvailable` / `hwDecodeStatus`。

## 1.0.3 — 2026-12-27（全屏/进度条修复；帧计数与降级观测）

公共 API 只增不改；配套引擎包 `@cy/harmonyos-ffmpeg` ^1.0.3（硬解经新包
`@cy/harmonyos-hwdecode` ^1.0.0，随引擎依赖自动带上）。

**修复**

- 全屏往返画面错位、全屏返回无效、播放/暂停图标不刷新（2026-12-22 晚于 1.0.2 发布点的三处 UI 修复）。
- 进度条从左到右加载（此前从中间往两端长）。
- **进度条点按/拖动 seek 到点击位置**（2026-12-27，替换审核中的旧 1.0.3 件）：此前任意位置
  点按/拖动后播放从最左边开始——pan 把 `e.offsetX`（相对手势起点的位移）当条内绝对坐标映射，
  任何微小移动都 seek 到 ≈0；纯点按不满足 pan 的 5 vp 触发距离、完全无响应。改为
  `fingerList[0].globalX - 条全局左缘` 的绝对坐标，并给条加 `onClick` 点按 seek（点按即定位，
  拖动预览松手提交的既有语义不变）。真机 uitest 实证：8 s 片源点中间 → seek 4.000 s、
  点 3/4 → 6.010 s、拖到 x=800 松手 → 6.578 s（绝对落点）。详见 `docs/integration.md`
  「进度条点按/拖动 seek 坐标修复」。

**观测（additive，旧消费方不受影响）**

- `PlaybackStatus` 新增可选字段 `frames_drawn` / `frames_dropped`：内核 B 两条 handle 路径
  （legacy `status()` 与 `instanceStatus`）都透传，与 `statusH` 同源；内核 A 无帧计数，答 -1。
- 持续解码滞后的可恢复降级契约：`degraded` / `recovered` 事件 + `isDegraded(handle)` 只读观察
  （引擎侧实现，本包声明同步）；阈值内部常量，无公共设置项。
- 原生声明同步：`audioVolumeForTest` / `setVolume` 等音量通路（引擎 1.0.3 的默认满音量修复配套）。

## 1.0.2 — 2026-12-22（交互与视觉打磨；每实例画面比例）

UI 层对齐设计稿：出厂外观与交互补齐，公共 API 只增不改。

**交互**

- 进度条成为拖拽目标：加厚圆角轨道 + 跟随旋钮 + 拖拽气泡（可读时间）+ 两端时间；拖动只预览，松手才发唯一一次 `seekTo`。
- 分区双击：左 1/3 快退、右 1/3 快进（步长 `doubleTapStep`，默认 10 s），中央保留播放/暂停；长按进入倍速（`longPressSpeed`，默认 2×），松手恢复常速。
- 音量/亮度改为侧边竖条反馈（右音量、左亮度）；音量灵敏度分母改为全高——全高拖动 = 全量程，与设备宽度无关。
- 暂停期间面板不自动隐藏（`panelStayOnPause`）；全屏态锁屏键随真值渲染，锁定即隐藏整个面板并显示居中解锁胶囊（面板不超时）。
- 「更多」按钮接活：`PlayerView` 自持 `MenuModel`，可直接开菜单；菜单一级为横向 tabs，子项支持 chips / grid（`MenuEntry.layout`，类型 `MenuLayout`）。
- 面板新增中央播放键、宿主配置的快捷入口（`QuickEntry`）、投屏按钮（仅按钮 + 回调）、下一集入口。

**画面比例**

- `renderMode` 走每实例通路（原生 `setModeH` / `modeH`）：registry 实例各自持有画面比例，unbind/rebind 后存活，互不影响——需配套 `@cy/harmonyos-ffmpeg` ^1.0.2。

**视觉**

- 内置 Lucide 矢量图标（ISC，随包分发）：`icon*` 设置键默认值改为空串 = 内置 SVG（经 `fillColor` 随主题染色）；宿主传非空字符串仍按字形文本渲染（旧定制不破）。新增 `iconCast`、`iconScreenshot` 键。
- 主题键 `accentColor / panelBg / chipBg / activeBg` 进入 `UiStyle`（默认值即设计稿配色：强调色 `#3ddc97`、面板 `#171a22`）。
- 渐变 scrim、面板显隐动效、菜单弹层（拖拽把手、标题 + 关闭、胶囊标签页、进出动效、选集网格「正在播放」角标）、手势反馈图形化（分区双击闪示、长按倍速旗标、确认 toast 自动消失）。
- 新增导出 `formatTimeUs`（µs → `01:23:45`，未知时长 `--:--`）。

引擎包 `@cy/harmonyos-ffmpeg` 同步发 1.0.2（双 ABI 发布件 + 每实例 renderMode 原生接口）。

## 1.0.1 — 2026-12-17（文档）

纯文档版，代码与 `.so` 不变：README 补「依赖版本」表（8 个静态链入组件 + 许可）、「构建与打包」补构建过程钉住的机器事实、新增「发布要求」节（4 文件 + oh-package.json5 必选字段 + 发布件依赖用版本规格不用 `file:`）。引擎包 `@cy/harmonyos-ffmpeg` 同步发 1.0.1。

## 1.1.0 — 2026-12-13（首个 ohpm 发布；协议面补齐）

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

收口基线：当时定为「可以给别的工程 `ohpm install`」的版本。实际首发上架的是 1.1.0
（协议面补齐后直接上架），1.0.0 没有单独上过 ohpm。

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
