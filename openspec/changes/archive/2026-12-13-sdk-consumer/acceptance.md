# 验收记录 — sdk-consumer（消费面）

本文件回答一个问题：**把 `cyplayer` 当 HAR 装进别的工程，能不能用，用到什么程度，证据在哪。**
"内部实现"的账在 `docs/integration.md`；这里只记消费方看得见的面。

状态口径：**绿** = 消费方按文档接入即可用且有实测；**有缺口** = 可用但边界写死（README 已知限制）；
**未接** = 这次没做，遇到会以明确错误失败。

| 消费面 | 状态 | 证据（可复查） |
| --- | --- | --- |
| 公共 API 面（导出清单） | 绿 | `cyplayer/Index.ets` 六组 + `PlayerView/PlayerViewController/instanceStatus`；`Object.keys` 与文档六表 flatten 的 **58 个运行期名**逐项相等，`ffmpegCommand/decodeStream/setForceFallback` 断言不在公共面——`PublicSurface` 测试 2/2（模拟器 2026-12-05，真机 2026-12-06） |
| 单一控制动词 | 绿 | `prepare/prepareAsync/play/pause/resume/stop/seek` + `selectAudioTrack/selectSubtitleTrack/screenshot` 全按 handle 路由（3.1）；列表里多实例并存无"另一实例占用原生"类拒绝——`MultiInstance` 6/6（真机 2026-12-06，`-s timeout 60000`） |
| 开箱即用组件 | 绿 | `PlayerView` 对外 9 个字段（`src / streamIndex / title / autoplay / showControls / defaultInstance / active / controller / callbacks`），面板/手势/菜单/loading/字幕/表面生命周期都在组件内；demo 首页与 fixture 的"最小接入"都只剩片源与按钮——`PlayerView` 画面正立、配色正确（scratch/w3、r2、r4） |
| 组件内表面回收 | 绿 | `active=false` → `stop()+unbind()`，`active=true` → 重新 bind + 同 URL 重开并续上存活位置；真机日志 `resuming at the survived position 7360000 us`（回滑，片长 8 s，非片尾值）、`7960000 us`（已到片尾），开窗 22–44 ms，无 `THREAD_BLOCK`/`surface registry is full`（scratch/s9-stream.txt、s10-stream.txt） |
| 异步打开（UI 不等网络） | 绿 | `prepareAsync` + `PlayerState.Preparing`；静默源下 JS 线程当场返回，2.0 s 在原生线程报超时，UI 一直可交互（scratch/x1、x2）；真机网络片 `open→prepared 187 ms`（scratch/r4-log.txt） |
| 自包含 HAR | 绿 | `dist/cyplayer-arm64.har` **9.33 MB**（release + 单 ABI），消费方只写 `file:../libs/cyplayer.har`；fixture 的 `oh-package.json5` 只有这一条依赖，没有任何源码路径；HAP 41.87 → **20.06 MB** |
| 消费方工程可构建、可起播 | 绿 | `fixture/har-consumer`：`ohpm install` + `assembleHap` 一次通过；真机（arm64-only HAP）跑通本地片、网络片（`http://192.168.50.220:8123/golden.mp4`）、列表回滑续播（scratch/r1–r4、s9/s10） |
| 协议：本地 / http(s) / HLS / rtmp / rtsp / SMB2 | 绿 | 本地与 HLS 全流程、rtmp/rtsp 编译进（错误分类可证）、`smbp` 在模拟器可达（真机 socket `Operation not permitted`，环境限制）；`ProtocolRegression` 真机 5/7，两条红是 HLS 时钟与 SMB socket |
| 协议：ftp / sftp / mpd(DASH) | **可用** | 2026-12-13 对**真实服务器**跑通：`ftp://` 与 `sftp://` 全流程（open→读→seek→播放）在模拟器上 clean，`sftp` 认证失败 `-13`（18–21 ms）与连接失败 `-5` 可分；DASH 用包内 ffmpeg 现切多分片 MPD（2 个 `SegmentTemplate`）播放时钟 2.9 s。`ProtocolRegression` 14/12 过（两条红为既有 HLS/SMB 账），整套 103/99 过。**真机复测（2026-12-13，WiFi 连通后）**：同一套 19 条 **17 过**，两条红即在册的 HLS 时钟与 SMB `errno 4`——sftp/ftp 连接从「无 WiFi 时 10–25 s 超时」回到 159–643 ms，B 病灶被证伪（是设备没连 WiFi，不是 libssh）。主机密钥校验经 5.3 注入通道覆盖（`verifyHost` 短连接查 known_hosts，正/反两向实测） |
| 凭据：URL 外注入 + 打码 | **可用** | `prepare(url, i, {user,password,verifyHost,knownHosts})`；口令不进 URL，native 栈上副本只活一帧、不进 `p->url`/错误串/日志；`redactUrl()` 导出，三处 URL 日志内置打码，整轮 hilog 搜口令 **0 命中**（`playback: prepared ftp://cyp:***@…`）。`verifyHost` 是 SDK 自起的 libssh 短连接查 `known_hosts`：未知键在发口令前就拒绝，判词 `sftp host key: …`，与认证失败 `-13` 可分；键写进 `knownHosts` 后正过。**没做**：known_hosts 的写入/首次信任 API、口令内存清零 |
| 硬解 | 有缺口（平台） | 真机 AVC/HEVC/AV1/VP9 四条阶梯全 PASS，但框架不交应用可寻址缓冲（`GetAddr` NULL），全部回退软解；`HwDecode` 3/3（真机 2026-12-06） |
| 编码支持 | 有缺口 | H.264/H.265/VP9/AV1 软解可用（AV1 由 dav1d 1.5.4 承担，1080p 实时、4K 节拍路径贴线）；4K 高码率按软解预算 |
| 实例上限 | 有缺口 | 8 实例 / 8 表面槽，超了报 `the surface registry is full`；列表页用 `active` 契约把活动集压到屏上那几项 |
| 发布到 registry | 未完成 | `ohpm publish` 已走到"上传"前一步（本地校验通过、sha512 算出），被 `.ohpmrc` 的 `key_path/publish_id` 挡住；包里 `app.bundleName` 原是 demo 的 `com.example.cyplayer`，已改为 `com.yellowei.player`（签名 profile 需按新包名重签） |

## 这一轮补上的真机账（2026-12-06）

- 4.2 的"回滑恢复 + 1.3 时钟"：真机通过（上表第 4 行；模拟器只证边沿配对，证不了时钟重建）。
- 7.1 的 AV1/VP9 阶梯：真机四条全 PASS（`hwProbe` 1/1）；7.2 取"记录"分支，不接线。
- 8.1 的全套 ohosTest：**`aa test` 必须带 `-s timeout 60000`**（默认 5 s 会把 14 个设计上要睡 2–6 s 的用例判成超时）；带超时后真红只剩 5 条既有账（GoldenDecode 音频 frame[7]、Screenshot 的 GL 回读与两路径差、ProtocolRegression 的 HLS 时钟与 SMB socket），RssTiers/ListScene 两个长测量在真机上未跑完。
- 模拟器整套：**97 项 / 93 过 / 4 非绿**（`three_tier_slope_is_measurable` 超时、`recycle_cycles_come_back_to_baseline` 的 FD 账、HLS 时钟、SMB 不可达——全部既有或环境）。第一次跑在 AudioTrack 处崩了：`decodeStream` 的音频校验和给 `swr_convert` 传单元素指针数组，立体声 planar 帧读栈垃圾（x86_64 SIGSEGV）；改成传整份 `extended_data` 后 AudioTrack 2/2（两台机器），mono 的校验和一位没变。
- 修完重打 HAR（`build.ps1 release` + `pack.ps1`，仍 9.33 MB），fixture 对**新 HAR** 一次编译通过（HAP 20.06 MB）；真机重装这步没做成——设备从 USB 掉线（`hdc list targets` 只剩模拟器），属机器状态，不是库的问题。

## 没做完的（明账）

1. **RssTiers / ListScene 的真机复跑**：长测量套件在 `aa test` 下跑不完（60 s 不够，240 s 无 RESULT 行），真机沿用 2026-11-07 的账。
2. **`ohpm publish`**：差 registry 凭据；包的 `app.bundleName` 是否影响宿主未验证。
3. **known_hosts 首信任 API + 口令内存清零**：known_hosts 的写入/首次信任怎么暴露给宿主是产品决策；口令的 native 栈副本还没做 memset。
