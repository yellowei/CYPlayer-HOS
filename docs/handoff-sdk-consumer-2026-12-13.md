# 交接：CYPlayer-HOS 的 HAR 化（OpenSpec 变更 `sdk-consumer`）

> 写于 2026-12-13，HEAD `cfe6a18`。给接手的会话/同事看：第 1 节是结论，第 4 节是 32 项任务的全表，
> 第 6 节是能直接复制的命令，第 8 节是还没做的事。所有数字都来自本轮实测，未验的会写明"未验"。

## 1. 一句话现状

`E:\GitHub\CYPlayer-HOS` 的鸿蒙播放器已经打成一个**可以 `ohpm install` 给别的工程用的 HAR**（`dist/cyplayer-arm64.har`，10.02 MB），OpenSpec 变更 `sdk-consumer` 的 **32/32 任务全部完成**，`openspec validate` 1/1 通过，状态 `all_done`——技术上可以归档，只差三件外部依赖：真机复测、`ohpm publish` 的凭据、known_hosts 的首次信任 API。

| 维度 | 现状 | 关键数字 |
| --- | --- | --- |
| 变更进度 | 32/32，`all_done` | `openspec instructions apply --change sdk-consumer --json` |
| 校验 | 通过 | `openspec validate sdk-consumer` → 1/1 |
| 模拟器整套 | 绿（4 条既有环境红） | 109 项 / 105 过 |
| 协议回归 | 17/19（2 条既有红） | `ProtocolRegression` |
| HAR | 可被外部工程消费 | 21.20 → **10.02 MB（−52.7%）** |
| 真机 | **不在线**（`5QV0225B26000922` USB 掉线） | 上一轮真机账停在 2026-12-06 |

## 2. 仓库与提交

- 仓库：`E:\GitHub\CYPlayer-HOS`，分支 `main`，HEAD **`cfe6a18`**
- 工作区只剩两件**不该入库**的东西：`M build-profile.json5`（本机签名路径）、`?? CLAUDE.md`（本机说明）
- `dist/`、`scratch/` 都在 `.gitignore` 里：HAR 与取证日志只在本机，不进库
- 本变更相关提交（新 → 旧）：

| 提交 | 内容 |
| --- | --- |
| `cfe6a18` | 2.2 按产物闭合：`.so` 动态导出只剩 `_init`/`_fini` |
| `05ef0a0` | **5.3 凭据 URL 外注入 + 打码；5.4 能力清单成文** |
| `8d59183` | 5.2 真实 ftp/sftp 服务器 + 多分片 DASH + 三处 libssh/mbedTLS 修复 |
| `3a128cd` | 5.1 libxml2 + libssh 交叉编译落地 |
| `f85d516` / `fd0c560` | 重打包 HAR、3.1 真机验证记录 |
| `7217370` | `decodeStream` 立体声 planar 帧崩溃修复 |

## 3. 这个变更在干什么

目标（用户原话）：**"先聚焦播放器 SDK 本身，我最终是要把这个打造成 HAR 包装到别的项目上使用的。"**

OpenSpec 变更 `sdk-consumer`（schema `spec-driven`），目录 `openspec/changes/sdk-consumer/`：

- `proposal.md` / `design.md`（D16/D17/D18/D19/D20 五条决策）/ `acceptance.md`（13 行消费面验收表）
- `specs/`：`build-and-package`、`consumer-integration`、`player-core-ffmpeg`、`protocol-support` 四份能力规格
- `tasks.md`：32 项，M0–M7 分八组

一句话概括七个里程碑：M0 先让真机能打包并清三笔账（RSS/续播时钟/硬件通路）→ M1 分发自包含（符号隐藏、不带 STL 陪跑）→ M2 公共 API 收窄（一套动词、导出面 = 文档）→ M3 组装式 `PlayerView`（回收契约进组件）→ M4 协议与能力面（libxml2/libssh、ftp/sftp/DASH、凭据、能力清单）→ M5 消费方 fixture（独立工程 `ohpm install`）→ M6 硬解面探测 → M7 收尾（回归、验收表、分发体检、发布准备）。

## 4. 32 项任务全表（全部 `[x]`）

### M0 准入（1.1–1.8）

| # | 任务 | 结论 |
| --- | --- | --- |
| 1.1 | 签名配置参数化 | 仓库内不再有绝对证书路径；本机 `assembleHap` 成功 |
| 1.2 | RSS 量法升级（三档对照） | 三档斜率 + 归因写进 `docs/integration.md`；框架保留与库泄漏剥开 |
| 1.3 | 回收续播时钟修复 | 四处叠加缺陷全修（`last_drawn_pts` 初值、重播不 seek、pace 锚点、stop/paused 标志不清）；定向用例 `recycle_resumes_at_the_survived_position` 绿，模拟器 2.520 → 2.809 s |
| 1.4 | 硬件数据通路结论落文档 | 记为平台约束：阶梯过但 `OH_AVBuffer_GetAddr` 回 NULL，两机都 `fell_back 1` |
| 1.5 | 编解码阶梯 | 6 条 4 s/24 fps 素材 + `CodecLadder`；当时 AV1 drawn=0 促成 dav1d 变更（**本轮复测已绿，见 5.4**） |
| 1.6 | 夹具色度（"花屏"） | 根因是生成机 FFmpeg 7.1.5 的 `rgb24→yuv420p` SIMD 破坏色度；`-cpuflags 0` 重生成，色度 51 dB |
| 1.7 | 画面上下颠倒（模拟器） | `QUAD` 把首行映射到 `gl y=-1`；加 `setRenderFlip`，模拟器打开后渐变带 179..212 行对齐参考 |
| 1.8 | 第二次播放黑屏 | 实验 A 否掉 → 每次播放独立 EGL 会话，4 轮 Play/Stop 画面正确 |

### M1 分发自包含（2.1–2.2）

| # | 任务 | 结论 |
| --- | --- | --- |
| 2.1 | 符号与运行时 | 动态 FUNC 2788 → `--exclude-libs,ALL` 后 89 → 加 `-fvisibility=hidden` 后 **2**（`_init`/`_fini`）；`-DOHOS_STL=none` 后 HAR 不再带 `libc++_shared.so`；NEEDED 全是系统库 |
| 2.2 | 宿主同名库互顶 | **改用产物口径闭合**：`llvm-nm -D --defined-only` 只 2 个导出，`mbedtls_*`/`ssh_*`/`ff_*` 一个都没有 → 宿主再链一份 mbedtls 也无从顶掉。没做"两个 TLS 各自握手"的运行时演示（见第 8 节） |

### M2 公共 API 收窄（3.1–3.3）

| # | 任务 | 结论 |
| --- | --- | --- |
| 3.1 | 动词合并 | `*On` 五个动词删除，`prepare/play/pause/resume/stop` 按 handle 路由；真机 `MultiInstance` 6/6 |
| 3.2 | 导出面收窄 | `CYPLAYER_SCAFFOLD`、7 个 spike 探针、`setForceFallback`、`ffmpegCommand` 全部移进 `Internal.ets` |
| 3.3 | API 表成文 | `docs/integration.md` 的 API 表 = `PublicSurface.test.ets` 的 EXPECTED 清单（测试即文档） |

### M3 组装式 PlayerView（4.1–4.2）

| # | 任务 | 结论 |
| --- | --- | --- |
| 4.1 | 抽组件 | `PlayerView` 对外只 9 个字段；面板/手势/菜单/loading/字幕/表面生命周期全在组件内；顺带修掉 `@Prop src` 晚一帧与 `g_default_pending` 不清 |
| 4.2 | 列表 + 回收契约 | `active` 契约进组件；真机回滑实测 `resuming at the survived position 7360000 us`（开窗 29 ms），证明续的是实例自己的时钟 |

### M4 协议与能力面（5.1–5.4）

| # | 任务 | 结论 |
| --- | --- | --- |
| 5.1 | libxml2 / libssh 交叉编译 | libxml2 2.12.10、libssh 0.11.5（`WITH_MBEDTLS=ON`，OpenSSL 0 条导入）；两 ABI `build-all.sh` 全绿（各 18 归档 / 16 `.pc`） |
| 5.2 | ftp/sftp/mpd 真实回归 | 两台 node 床（2121 / 2222）+ 现切多分片 MPD；`ftp`/`sftp` 全流程 clean、DASH 时钟 2.9 s、错口令 `-13`（18–21 ms）vs 连接失败 `-5` |
| 5.3 | 凭据注入 + 打码 | `prepare(url, i, {user,password,verifyHost,knownHosts})`；栈上 URL 副本；`redactUrl()` 导出；`verifyHost` 由 SDK 自查 known_hosts；hilog 搜口令 **0 命中** |
| 5.4 | 能力清单成文 | `docs/capabilities.txt`：两 ABI 均 **506 解码器 / 357 解封装器 / 41 协议**（另 183 编码器）；`integration.md` 同名章节列 41 个协议符号 + 状态表 + 已知缺口 |

### M5 消费方 fixture（6.1–6.4）

| # | 任务 | 结论 |
| --- | --- | --- |
| 6.1 | 独立工程 | `fixture/har-consumer` 只依赖 `file:../libs/cyplayer.har`，`ohpm install` + `assembleHap` 一次通过 |
| 6.2 | 三条断言 | 本地起播、网络起播、列表回滑恢复，三条都有截图与日志 |
| 6.3 | 同步打开卡死 | 2 s 截止挂在 `interrupt_callback`（覆盖 DNS）；静默源 +2.0 s 回 error，进程存活 |
| 6.3b | 异步打开 | `prepareAsync` + `Preparing` 态；native 打开线程 + `cancelPrepare`；实测 +2.03 s 回超时、UI 全程可交互 |
| 6.4 | `LazyForEach` 不出 LEAVE | 改用 `onVisibleAreaChange` 比率回调驱动；`ListDemo` 已改，文档例子同步 |

### M6 硬解面探测（7.1–7.2）

| # | 任务 | 结论 |
| --- | --- | --- |
| 7.1 | `hwProbe` 扩 AV1/VP9 | 真机四条全 `LADDER PASSED`；结论进文档（API 23 起 `video/av1`、`video/vp9` mime 可用） |
| 7.2 | 接线或记录 | 走"记录"分支：缓冲仍不可寻址，不接线；VP9 软解即终态，AV1 软解由 dav1d 承担 |

### M7 收尾（8.1–8.4）

| # | 任务 | 结论 |
| --- | --- | --- |
| 8.1 | 全套回归 | 真机必须带 `-s timeout 60000`（默认 5 s 会造 14 条假红）；模拟器整套 109 项 105 过 |
| 8.2 | 验收表加"消费面" | `acceptance.md` 13 行，每行带可复查证据；三档口径：绿 / 有缺口 / 未接 |
| 8.3 | 分发体检 | HAR 构成量过；`pack.ps1` 出单 ABI |
| 8.4 | 发布准备 | `README.md` + `CHANGELOG.md`；`PublicSurface.test.ets` 把"导出清单 = 文档表"变成测试 |

## 5. 本轮（2026-12-13）新做的三块

### 5.3 凭据 URL 外注入 + 打码（提交 `05ef0a0`）

- **对外形状**：`prepare(url, streamIndex?, options?: MediaOptions)`，`MediaOptions = { user?, password?, verifyHost?, knownHosts? }`；`PlayerView.sourceOptions`；导出 `redactUrl(url)`。
- **native 落点**：`demux.h/.c` 增 `struct demux_media_options` 与 `demux_open_cancellable_opts()`；`splice_userinfo()` 把 `user[:pass]@` 拼进**栈上 URL 副本**（`char effective[1400]`），只活一帧，不进 `p->url`、不进 `err`、不进日志。
- **不做百分号编码**：ffmpeg 协议客户端把 userinfo 原样交服务端，编码等于偷偷改密码；因此口令含 `@ / ? #` 或空格时**直接拒绝**。
- **主机密钥为什么自己做**：ffmpeg 7.1 的 `verifyhost` 是 **TLS** 协议的 AVOption，sftp（libssh）只有 `timeout/truncate/private_key`。所以 `verify_host_key()` 自己起短连接：`ssh_new → ssh_options_set(HOST/PORT/KNOWNHOSTS) → ssh_connect → ssh_session_is_known_server → ssh_disconnect`，在口令发出前给判词 `sftp host key: …`。
- **打码**：`playback.c` 三个日志点统一过 `demux_redact_url()`；ETS 侧 `PlayerView` 的错误行也过 `redactUrl()`。

### 5.4 能力清单（提交 `05ef0a0`）

- 数字口径：`llvm-nm --defined-only libavcodec.a/libavformat.a`，按 `^[0-9a-f]+ [Dd] ff_\w+_(decoder|demuxer|protocol)$` 过滤（**这些是 D 类数据符号，用 `T` 过滤会只剩 4/0/1**）。
- 两 ABI 一致：**506 / 357 / 41**，另 183 编码器（播放器不承诺）。
- `ff_libssh_protocol` 的 URL 名是 **`sftp://`**；`ffrtmpcrypt`/`ffrtmphttp` 对应 `rtmpe`/`rtmpt`——读清单必踩的两处。

### 2.2 符号面用产物闭合（提交 `cfe6a18`）

`libcyplayer_native.so` 动态导出只剩 `_init`/`_fini`；`--exclude-libs,ALL` + `-fvisibility=hidden`（CMakeLists 第 138/144 行）各管一半。对照：2788 → 89 → 2。

## 6. 命令手册（Windows / PowerShell 7）

```powershell
# 构建（默认 debug 字节码 + ohosTest HAP）
cd E:\GitHub\CYPlayer-HOS; .\scripts\build.ps1 test
# 出 release HAR 并裁成 arm64 单 ABI（产物 dist\cyplayer-arm64.har）
.\scripts\build.ps1 release; .\scripts\pack.ps1
# 消费方验证（fixture 装 HAR 后构建）
cd fixture\har-consumer; .\scripts\build.ps1 ..\..\dist\cyplayer-arm64.har

# 设备（hdc 在 DevEco 里）
$hdc = "C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc list targets                        # 模拟器 127.0.0.1:5555；真机 5QV0225B26000922（现在不在线）
& $hdc -t 127.0.0.1:5555 install -r cyplayer\build\default\outputs\ohosTest\cyplayer-ohosTest-signed.hap
& $hdc -t 127.0.0.1:5555 shell "power-shell wakeup"    # ← 必须，见第 7 节坑①
& $hdc -t 127.0.0.1:5555 shell "aa test -b com.yellowei.player -m cyplayer_test -s unittest OpenHarmonyTestRunner -s class ProtocolRegression -s timeout 60000"
#   整套：去掉 -s class …，期望 Tests run: 109, Failure: 2, Error: 2, Pass: 105
```

协议床（`scratch/servers/`，不进库，可能已停）：

```powershell
cd scratch\servers; Start-Process node -ArgumentList "ftp-mini.js"   # ftp 0.0.0.0:2121, cyp / cyp-pass, 根 media\
Start-Process node -ArgumentList "sftp.js"                            # sftp 0.0.0.0:2222, 同一个账号
curl.exe -s -o NUL -w "%{http_code} %{size_download}`n" "ftp://cyp:cyp-pass@127.0.0.1:2121/golden.mp4"   # 期望 226 788930
```

模拟器经 `10.0.2.2` 访问宿主；床的主机公钥（测试里硬编码了一份）：
`ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPn02OkMldoA93WcfC5xHG2AE2aj/b2hgIEzWGKGHB7G`

## 7. 环境与坑（都踩过，别重蹈）

| # | 坑 | 症状 | 处置 |
| --- | --- | --- | --- |
| ① | **模拟器锁屏会销毁 `TestAbility`** | `aa test` 只吐几十行就 `user test finished.`，夹 `TestAbility onDestroy unexpectedly!`；hilog 有 `onWindowStageDestroy → onDestroy`；死亡点每次不同，单类跑又全绿 | 跑前 `power-shell wakeup`，必要时 `uitest uiInput swipe 640 2200 640 700 300` 解屏 |
| ② | `aa test` 默认每用例 5 s 超时 | 14 条"设计上就睡 2–6 s"的用例报 `execute timeout 5000ms`（假红） | **永远带 `-s timeout 60000`** |
| ③ | 模拟器重启后 `hdc target boot` | 屏是灭的，直接触发坑① | 同上，先 wakeup |
| ④ | PowerShell 改文件 | 对 LF 行尾文件用 CRLF 的 `.Replace`/`-replace` 静默不生效 | 优先用 Edit 工具，或按行号 `$l[$i]=…` |
| ⑤ | PowerShell 双引号里的 `$VAR`/`${HOME}` | 传进 WSL 前就被展开 | here-string 用 `@'…'@` |
| ⑥ | `pip install` 走 huaweicloud 镜像 | 长时间无输出 | 别用；交叉编译走 `third_party/build/build-all.sh` |
| ⑦ | Bash 工具在本机不可用 | `Bash` 直接拒执行 | 全部用 PowerShell 7.6.4 |
| ⑧ | WSL `Ubuntu-24.04`（用户 `yellowei`，`~/cybuild`） | 本轮多次 `wsl` 调用卡住/被转后台 | 尽量别依赖；交叉编译只在必要时进 WSL |
| ⑨ | fixture 的 HAP 是 arm64-only | 模拟器 x86_64 装不上：`install parse native so failed` | 只能真机验；模拟器只验证"能编译" |

## 8. 还没做的（按优先级）

1. **真机复测**（`5QV0225B26000922` 现在 USB 掉线）：5.3 的凭据/打码、5.4 无运行时影响、fixture 三条断言、`MultiInstance`、回收续播，都要在 DEL-AL20 上重过一遍。真机是唯一能验 arm64-only HAR 的地方。
2. **`ohpm publish`**：已走到"上传前一步"（本地校验通过、sha512 算出），被 `.ohpmrc` 的 `key_path` / `publish_id` 挡住。包内 `app.bundleName` 原是 demo 的 `com.example.cyplayer`，已改为 `com.yellowei.player`（签名 profile 需按新包名重签）。
3. **known_hosts 的首次信任 API**（`addHostKey` 之类）：5.3 只做了"拿 known_hosts 校验"，没有写入接口；这是产品决定，没猜。
4. **口令内存清零**：栈上副本用完即弃，但没有显式 `memset`；记为已知缺口。
5. **2.2 的运行时演示**：两个 TLS 各自握手的桩工程没做（理由见 2.2 行内说明），真机回来后可以补成回归。
6. **变更归档**：`openspec archive sdk-consumer` 还没执行（会改 spec 基线）。按 `tasks.md` 的 Workflow follow-up，归档后要核对 `consumer-integration` 的 Purpose，并把 fixture 的实际命令回填到 `docs/integration.md`。

## 9. 证据索引（全在 `scratch/`，不进库）

| 文件 | 证明什么 |
| --- | --- |
| `scratch/emulator-suite8.txt` | 本轮整套：109 / 105 过，4 条既有红（14:00） |
| `scratch/hilog-53d.txt` | 本轮 `ProtocolRegression` 19/17 过（13:54） |
| `scratch/hilog-53c.txt` | 5.3 首次全绿取证：注入 clean、错口令 `-13`、verifyHost 两向、`redactUrl` 四形状、搜口令 0 命中 |
| `scratch/emulator-suite5.txt` | 5.3 之后整套（修正前，唯一新红是 `exports_exactly_the_documented_list`） |
| `scratch/emulator-suite6.txt` / `7.txt` | 坑① 现场：锁屏导致 `TestAbility onDestroy`（只有几十行） |
| `scratch/hilog-5*.txt` | 5.2 期间的真机/模拟器长日志（部分 170 MB 级） |
| `scratch/servers/` | 两台协议床 + 主机密钥 + 日志 |

## 10. 交接禁忌

- **不要提交** `build-profile.json5`（本机签名路径）、`cyplayer/BuildProfile.ets`（构建自动生成）、`CLAUDE.md`、`scratch/`、`dist/`。
- **不要动** `build-profile.json5` 的签名段去换包名——本机调试证书按包名 + 三台 UDID 绑定，换了装不上。
- **不要在模拟器上装 fixture 的 HAP**：arm64-only，必然 `install parse native so failed`。
- 跑测前先 `power-shell wakeup`，跑测永远带 `-s timeout 60000`。
- 图省事前先看 `docs/integration.md`：5.1/5.2/5.3/5.4 四节的坑（no-NSS、init 重试、mbedTLS 线程、`ssh_init`、锁屏）都在里面，那不是废话，是花钱买的。
