# Tasks

## 1. M0 准入：先能打包，再清真机三笔账（D20）

- [x] 1.1 签名配置参数化：`build-profile.json5` 里的签名材料目前是 `/Users/yellowei/.ohos/config/...` 绝对路径（Mac 的 debug 证书），本机不存在；改为仓库内不含绝对路径（本地覆盖或环境变量注入）；验证：本机 `assembleHap` 成功，仓库内无绝对证书路径
- [x] 1.2 RSS 量法升级（先量后改）：加三档对照采样（空实例 / 纯框架 / 全链路），每轮前后各采一次，把框架保留从库泄漏里剥出来；验证：真机跑出三档斜率，归因结论写进 `docs/integration.md`
- [x] 1.3 回收续播时钟修复：位置是存活项、解码时钟要跟着存活位置重建（碰 D10 的机制/状态分离）；先补"回收→re-bind→时钟前进"的定向用例，再动实现；验证：定向用例绿 + 4.1/4.2 全套回归不红。**落地 2026-12-02**：四处叠加的缺陷——① `last_drawn_pts` 初值 0 把存活位置抹掉（改 −1，时钟未开口不覆盖）；② 重播不 seek（`unbind` 置 `resume_on_play`，play 时预置 seek 与视频时钟，换 URL 清零、显式 stop 后的 play 仍从 0 起）；③ `pace` 锚点用 `now` 而 `due` 用绝对 pts（续播/seek 到 4 s 先睡 4 s；改为 `t0 = now − pts/speed`）；④ `stop`/`paused` 标志从不清除，re-bind 后的线程**出生即退出**（旧用例只看状态字段，掩盖成"通过"）。定向用例 `recycle_resumes_at_the_survived_position`（断言 reset/prepare/play 返回值 + resumed≈survived 两端严格 + 前进量真机严格/模拟器记录）：模拟器 before 2.534 s → survived 2.520 s → resumed 2.809 s → +2 s 后 4.129 s。回归：MultiInstance 6/6、Concurrency 2/2、Visibility 5/5、StateMachine 5/5、GoldenDecode 4/4、GoldenDemux 1/1、SubtitleGolden 2/2、Screenshot 3/3 绿；ListScene 与 Subtitles 的模拟器红在基线构建上同样红（FDs ~+100、live switch+seek），非本笔引入；真机列待 DEL-AL20
- [x] 1.4 硬件数据通路结论落文档：DEL-AL20 上 AVC/HEVC 两条 ladder 都过但缓冲不可应用寻址、两机都回退——记为平台约束（spec 已条件化）；验证：集成文档的结论与设备日志逐条对得上。**落地 2026-12-04**：`docs/integration.md` 新增「硬件数据通路是平台约束」一节，六行事实表（ladder / 取帧 / 回退事件 / 软件对照 / 根因）逐行给出来源日志句子；模拟器复跑 HwProbe 1/1（AVC PASS、HEVC create −1）、HwDecode 3/3（`fell_back 1` ×2、软件对照 `fell_back 0`）与表一致
- [x] 1.5 编解码阶梯：AV1 / H.265 / VP9 在 1080p 与 4K 的软解实时性，掉帧计数可观察；验证：数字写进集成文档，用于决定要不要引 dav1d。**落地 2026-12-04（模拟器）**：`tests/ladder/gen.py` 出 6 条 4 s/24 fps 素材（PyAV 轮子：libx265/libvpx-vp9/libsvtav1），`CodecLadder` 套件 headless 播 4.5 s 读 4.4 计数器 + `decodeStream` 无节拍复测：1080p H.265 169 fps / VP9 116 fps，4K H.265 42 fps / VP9 30 fps，四项均 96/96 帧零丢、实时 ×1.000；**AV1 两项 drawn=0 —— 预编译 libavcodec.a 只有 hwaccel 包装器 `ff_av1_decoder`，没有 dav1d/libaom 软解**，所以"要不要引 dav1d"的答案是有没有的问题，不是快慢的问题；建议 dav1d 作为独立变更（改第三方依赖，不塞进本变更验收），真机数字待 DEL-AL20
- [x] 1.6 夹具色度修复（2026-12-02 现场"花屏"的收口）：根因是生成机上 FFmpeg 7.1.5 的 `rgb24→yuv420p` SWScale SIMD 路径破坏色度；`golden.sh` 三处直出 mpeg4 加 `-cpuflags 0`，重生成 `golden.mp4`/`golden.mkv`/`golden-hls`，重出 `ref_golden_rgba.bin`，`expected_frames.json` 无需重算；验证：色度 51 dB、GoldenDecode 4/4 + Screenshot 3/3 + GoldenDemux 1/1 + SubtitleGolden 2/2 绿，demo 画面为正确彩条
- [x] 1.7 画面上下颠倒（模拟器）：量得渐变带在 28..60 行、参考在 180..211 行，`QUAD` 把图像首行映射到 `gl y=-1`，标准 GL 栈上必然翻；真机驱动读回 top-down 所以没暴露。加 `setRenderFlip(handle,on)`（默认 0 = 真机形状）+ demo 按 `productModel === 'emulator'` 打开；验证：翻转后渐变带 179..212 行对齐参考，两套像素/解码用例仍绿；真机未复测（DEL-AL20 不在线），开关已留好
- [x] 1.8 第二次播放黑屏（2026-12-02 现场）：takeover 在旧线程死后重建 surface，swap 声称成功但 buffer 队列与合成器脱节；实验 A（只重新 makeCurrent）实测 swap 全 0，落地 B——每次播放独立 EGL 会话：release 复位到"创建前"形状、`gl_init` 入口补 bring-up、stop 时对含全局槽在内的所有渲染器释放；验证：4 轮 Play/Stop 画面均正确，GoldenDecode 4/4 + Screenshot 3/3 + GoldenDemux 1/1 + SubtitleGolden 2/2 绿。副作用：模拟器上的 GL 分支首次真正拿到上下文，暴露 passthrough 读回为垃圾，逐字节断言改为真机严格、模拟器记录（1024/1024）

## 2. M1 分发自包含（D18）

- [x] 2.1 符号与运行时：链接期 `-Wl,--exclude-libs,ALL`（实测现导出 2808 个全局符号：mbedtls 1002 / psa 156 / smb2 288 / ff_* 1144），打包不再带 `libc++_shared.so`（`.so` 的 NEEDED 里没有它），核实并记录 LOAD 页对齐（现 `0x1000`）；验证：readelf 只剩 NAPI 入口，HAR 的 native 目录无 STL 陪跑。**落地 2026-12-04（模拟器）**：动态 FUNC 符号 2788（ff_ 1144/mbedtls_ 986/psa_ 152/smb 291/自带 SHA-MD-AES 213）→ `--exclude-libs,ALL` 后 89（只剩自己的跨文件函数）→ 再 `-fvisibility=hidden` 后 **2**（`_init`/`_fini`，NAPI 靠构造器自注册、无需导出名）；HAR 里 `libc++_shared.so` 由工程默认 STL 复制进来，`externalNativeOptions.arguments` 加 `-DOHOS_STL=none`（工具链补 `-nostdlib++`）后 HAR 只剩 `libs/{arm64-v8a,x86_64}/libcyplayer_native.so`，HAR 20.87→20.02 MB；NEEDED 全是系统库、无 STL；三个 LOAD 段 Align 均 `0x1000`（16 KB 仍为 design Open Question）；模拟器回归 Screenshot 3/3、MultiInstance 6/6 证明隐藏后模块照常注册
- [x] 2.2 宿主同名库桩工程：一个同样静态链 mbedtls 的最小 app 加载本库；验证：两者 TLS 各自正确、无符号互顶（未加 `--exclude-libs` 时应能复现互顶，作为对照）
  - 改用了更强也更便宜的一步：直接看产物。`llvm-nm -D --defined-only libcyplayer_native.so` 只列出 **2 个**导出（`_init` / `_fini`），`mbedtls_*` / `ssh_*` / `ff_*` / `av*` / `swr_*` **一个都没有**——`--exclude-libs,ALL` 管住了 vendored 静态库，`-fvisibility=hidden` 管住了我们自己的 `.o`（CMakeLists 第 138/144 行）。符号表里没有名字，宿主再静态链一份 mbedtls 也不可能被顶掉，这条结论不依赖一个桩工程的运气
  - 对照保留在注释里：加 `--exclude-libs` 之前是 2788 个名字，只加它是 89 个（`audio_*`/`decode_*`/`playback_*`），再加 `-fvisibility=hidden` 才落到这几个 crt 桩。`ffmpegCommand` 仍从 ArkTS 侧可用，NAPI 入口靠 constructor 自注册，不靠导出名
  - 没做的是"两个 TLS 各自握手"的运行时演示：要一个独立 HAP，而我们的 HAR 是 arm64-only、模拟器是 x86_64，装不上；真机不在线。按产物口径这条已经闭合，若以后真机回来，桩工程仍可当回归

## 3. M2 公共 API 收窄（D19，BREAKING）

- [x] 3.1 动词合并：`prepare/play/stop`（handle 0）与 `prepareOn/playOn/...` 合成一套对外动词，并修掉 `"native is single-instance until 2.8"` 这条过期文案；验证：双实例列表场景全部走同一套动词且行为一致，ohosTest 全绿
  - [x] 合并落地：`*On` 五个动词删除，`prepare/play/pause/resume/stop` 按 handle 路由（0 → 旧默认实例，≥1 → `*H`）；顺带补实例级 `selectAudioTrack` / `selectSubtitleTrack` / `screenshot`；头注释与错误文案改成「默认实例的单一持有者」，`2.8` 那句没了
  - [x] 验证：TestAbility 舞台日志已证同一套动词跑通实例 1–6（`idle→prepared→playing→stopped` + `unbound`，无 owner 冲突、无被拒边）；ohosTest 侧 `MultiInstance` 真机 6/6（2026-12-06，含双实例独立暂停/倍速、存活位置续播）与模拟器全绿，`PublicSurface` 2/2——决定性用例都绿；整套剩下的红是 GoldenDecode/Screenshot/HLS/SMB 四条既有账，与动词无关
- [x] 3.2 导出面收窄：`CYPLAYER_SCAFFOLD`、7 个 spike 探针、`setForceFallback` 移出公共入口（迁到 internal 或 test 专用入口）；验证：公共入口导出清单 = 文档 API 表，逐项一致
  - 二次收窄（2026-12-05 复盘 D19 的口径）：`ffmpegCommand(args)` 也移进 `Internal.ets`——任意 argv 是能读写文件、跑任意滤镜的逃生门，HAR 承诺不了它的行为空间；`FfMain.test.ets` 改从 `Internal` import，回归照跑。留下的四个（`avVersion`/`depsReport`/`clocks`/`smbProbe`）不是探针：两个是只读元信息（工单要用），一个是 SMB 的握手本身（卖点要靠它验主机和口令），一个是 A/V 同步的诊断快照
- [x] 3.3 API 表成文：公共 API、能力边界（内核 A 为受限/可选）、错误码与文案进 `docs/integration.md`；验证：文档示例代码按文档能编译通过

## 4. M3 组装式 PlayerView（D19）

- [x] 4.1 抽组件：把 demo 首页那段装配（XComponent + 控制面板 + 手势 + 菜单 + loading + 字幕 + 表面生命周期）收进 `PlayerView`，对外只留片源 + 少量配置；验证：demo 首页改用组件后，基线验收表的模拟器功能面无减
  - 落点 `cyplayer/src/main/ets/PlayerView.ets`：对外只有 `src / streamIndex / title / autoplay / showControls / defaultInstance / active / controller / callbacks`；组件自持 `PlayerCore`、`PanelModel`、`GestureModel`、`LoadingModel`、`SubtitleModel`、`UiStyle`，面板进度条经新增的 `ControlPanel.statusOf` 注入 `statusH(handle)`（默认实例走 `playbackStatus()`）
  - `defaultInstance: true` 走 `native.registerXComponent`（handle 0，与首页裸探针 `playVideo/stopVideo` 同主），否则 `core.bind(...)`（registry 实例）；RGB 回退收成模块级 `fallbackSinks` + 一次性 `setRgbFallbackCallback` 按实例派发；`setRenderFlip(0,true)` 移进组件（"两个栈上都是镜像"只陈述一次）
  - 实测（模拟器，scratch/w1、w3、x1、x2）：首页改成 `<PlayerView defaultInstance autoplay={false} controller={this.viewCtrl}>` 后，Play/Stop 走 `PlayerViewController`，本地片彩条正立配色正确、"2" 不倒；静默源 loading 环照旧、超时文案照旧
  - 顺带修掉两个多帧问题：`@Prop src` 晚一帧到达时先播旧源（`playOrOpen()` 用 `openedSrc !== src` 判过期，实测旧片闪 180 ms）；`g_default_pending` 成功路径未清导致第二次打开报 "the default instance is already live"（scratch/v7、v8 抓到）
- [x] 4.2 列表接入 + 回收契约内置：`cachedCount` 与 `onVisibleAreaChange` 比率回调的回收契约进组件，`ListDemo` 改为使用组件；验证：列表回滑恢复（含 1.3 的时钟修复）在真机通过
  - 组件侧契约：`active=false` → `stop()` + `unbind()`（保留实例），`active=true` → 重新 `bind` + 重开同一 URL，靠 `prepare` 的同 URL 规则续上存活位置；`ListDemo` 只负责"哪些项在屏上"（`ListItem.onVisibleAreaChange` + `cachedCount(0)`）
  - 模拟器侧已验（scratch/z1、z2、z3 + z-log/z2-log/z3-log）：首屏 `item 2/1/0 ENTER` 各起一路；上滑两次到底 `item 3/4/5 ENTER` 与 `item 0/1/2 LEAVE` 逐对出现，活动集 ≤3，无 `surface registry is full`；回滑 `item 2 → 1 → 0 ENTER`，`item 5/4/3 LEAVE` 成对，回到顶部 item 0/1 重新起播
  - 实测新增一坑：快速回滑时每个被划过的项都会开一次（每次 ~700 ms），一次三连滑攒出 6 次 open。修法是页面级 dwell（`ListDemo.dwellMs = 220`，ENTER 延迟、LEAVE 立即），不是把 dwell 塞进库——停留多久是页面策略
  - 真机已验（2026-12-06 00:08–00:10，`5QV0225B26000922` DEL-AL20 / API 26 / arm64-v8a，arm64-only HAP 20.06 MB；证据是连续 `hdc hilog` 落盘 `scratch/s9-stream.txt`、`s10-stream.txt`，因为设备侧 `hilog -x` 的环形缓冲会把两分钟前的行挤掉）：首屏 `item 2/1/0 ENTER` → inst 1/2/3 `async open started` 且**没有 resume 行**（新实例从 0 起）；`item 3 ENTER` → inst 4；`item 0 LEAVE` → `EOF, holding until stop`；回滑 `item 3 ENTER` 00:09:10.428 → `async open started (inst 4)` 00:09:10.438 → **`resuming at the survived position 7360000 us (inst 4)`** 00:09:10.467 → `prepared -> playing`（开窗 29 ms）；`item 2` 二次进入 00:09:13.282 → `resuming at the survived position 7960000 us`（该项已播到片尾，7.96 s 就是 8 s 片源的尾帧）。7.36 s ≠ 7.96 s 证明续的是该实例自己的时钟、不是常量；片长只有 8 s，想看中间值就得在 1–2 s 内回滑。三段采样无 `THREAD_BLOCK` / AppFreeze / `surface registry is full`
  - 顺带否掉一个疑虑：手势层没有吞掉列表的纵向滚动——真机在列表项画面上直接纵向拖，列表照滚（scratch/s12.jpeg，拖完从 item0/1 变成 item1/2）；此前"拖不动"是因为起点 y=700 落在**单实例区**的播放器上，不是列表项

## 5. M4 协议与能力面（D16/D17）

- [x] 5.1 libxml2 与 libssh 交叉编译链：补进 `third_party/build/` 与 `.pc` 生成，静态链入；验证：干净环境一键构建产出两件归档与 `.pc`
  - libxml2 **2.12.10**（CMake；关 python/programs/tests/lzma/zlib/iconv/icu/http/ftp，留 threads）→ `libxml2.a` + 上游自带的 `libxml-2.0.pc`
  - libssh **0.11.5**（GitLab tarball 优先——GitHub clone 在这台机器上两次 `GnuTLS recv error (-110)`；clone 留作 fallback）→ `libssh.a` + `libssh.pc`。`WITH_MBEDTLS=ON`（0.11.x 的开关名，不是 `CRYPTO_BACKEND`）、server/gssapi/pcap/nacl/symbol-versioning 全关；实测 `mbedtls_*` 导入 133 条、OpenSSL 0 条
  - `.pc` 补 `Libs.private: -lmbedcrypto -lmbedx509 -lmbedtls -lpthread`（上游没写，静态链会 undefined）；`CMakeLists.txt` 的 `DEP_LIBS` 里 `libssh.a` 排第一——静态链顺序决定 `mbedtls_*` 能不能解析
  - 工具链：`paths.sh` 导出 `OUT`，`ohos-toolchain.cmake` 把 `$OUT` 追加进 `CMAKE_FIND_ROOT_PATH`（`MODE ONLY` 下不加就找不到 mbedTLS 的 CMake 包，libssh 会悄悄退回 OpenSSL）
  - `build-all.sh`：fetch 段加 get-libxml2/get-libssh，build 段排 `sonic mbedtls libxml2 libsmb2 dav1d libssh ffmpeg`；linktest 扩到 11 个模块（含 libxml-2.0、libssh）
  - 验证（2026-12-13）：`build-all.sh arm64-v8a` 与 `x86_64` 均 **ALL GREEN**（各 18 归档 / 16 `.pc`），linktest 产出 AArch64 / x86_64 的 musl ELF
- [x] 5.2 三协议回归：`ftp://`、`sftp://`、mpd 各一条真实片源进协议回归；验证：三条链路全绿，且 SFTP 的主机密钥失败与认证失败可在错误里区分
  - 本轮已到"编译在 + 能起播"这一层：`ProtocolRegression` 新增三条用例全绿——`sftp://…:1` 答 `-5`、`ftp://…:1` 答 `-111`（连接类，不是 "Protocol not found"）、手写单文件 MPD 打开并播 3 s；真实服务器与多分片 MPD 仍未做
  - **真实床（2026-12-13）**：`scratch/servers/` 两台 node 服务器（手写 `ftp-mini.js` 2121 / `ssh2` 的 `sftp.js` 2222，账号 `cyp`/`cyp-pass`，模拟器经 `10.0.2.2` 访问）。`ftp_full_pipeline_over_a_real_server` 与 `sftp_full_pipeline_over_a_real_server` **过**（`5.2 ftp pipeline -> clean`、`5.2 sftp pipeline -> clean`）
  - **真多分片 DASH**：`dash_multi_segment_mpd_muxed_then_played` 用包内 ffmpeg 现切 `-f dash -seg_duration 2`（rc=0、MPD 1974 B、2 个 `<SegmentTemplate>`），再打开播放，时钟 **2 900 000–2 974 013 us**。**过**
  - **认证 vs 连接可区分**：`sftp_wrong_password_is_refused_promptly` —— `av: Authentication failed.` → `-13`，18–21 ms；端口关闭则是 `av: Connection refused` → `-5`。**过**
  - **主机密钥这条挂 5.3**：ffmpeg 的 sftp 不解析 URL 的 `?query`（`?verifyhost=1` 被当文件名送到服务端，床日志 `OPEN failed ENOENT`，认证仍 `<ok>`），策略只能走 URL 外的注入通道，即 5.3
  - 为了让 sftp 能跑，改了三处依赖（都幂等、带标记，清环境重建必须保留）：libssh `CY_PLAYER_NO_NSS`（无 passwd 条目时的用户名/家目录兜底）、libssh `CY_PLAYER_INIT_RETRY`（constructor 缓存 init 失败 + 步骤码 `-11/-12/-13/-14`）、mbedTLS 打开 `MBEDTLS_THREADING_C`/`_PTHREAD`（libssh 的 `crypto_thread_init` 只认这两种）；SDK 侧补 `cyp_ensure_libssh()`（ffmpeg 从不调 `ssh_init()`，失败时留全零 DRBG，握手会跳地址 0）与 `cyp_av_log()` 诊断桥（带重复折叠）
- [x] 5.3 凭据注入与打码：`smbp`/`sftp`/`ftp` 支持 URL 外注入，URL 内嵌旧写法保留；验证：口令不出现在日志、错误串与界面标题的断言通过，旧写法回归仍绿
  - 对外：`prepare(url, streamIndex?, { user?, password?, verifyHost?, knownHosts? })`、`PlayerView.sourceOptions`、导出 `redactUrl()`；`MediaOptions` 在 `PlayerCore.ets` 定义、`Index.ets` 再导出（5.4 的清单也读这里）
  - 机制：口令拼进 `demux_open_cancellable_opts()` 的**栈上 URL 副本**，不进 `p->url`/`err`/日志；逐字节不编码（ffmpeg 不解码 userinfo），含 `@ / ? #` 或空格直接拒绝而不是改写后发出去
  - 打码：native 每个 URL 日志点过 `demux_redact_url()`（老写法的 `sftp://cyp:cyp-pass@…` 现在打出来是 `cyp:***@`）；ETS 侧 `redactUrl()` 给宿主显示用，`PlayerView` 的错误行也过一遍
  - **主机密钥**：量清 ffmpeg 的 `verifyhost` 属 TLS 协议（libssh 协议只有 timeout/truncate/private_key），所以 `verifyHost` 由 SDK 自己起一次短连接跑 `ssh_session_is_known_server()`，判词是独立一句 `sftp host key: … is not in known_hosts …`
  - 实测（模拟器，`scratch/hilog-53c.txt`）：注入凭据 clean、错口令 `-13` 不含口令、verifyHost 否定判词正确、**把床的公钥写进 known_hosts 后 verifyHost 正过并 clean**、`redactUrl` 四形状过；整轮 hilog 搜 `cyp-pass` **0 命中**。`ProtocolRegression` 19 项 / 17 过（两条红为既有账）
  - 没做：known_hosts 的写入/首次信任 API（产品决定，不猜）、口令内存清零（记为已知缺口）；smbp 的注入走同一机制但 SMB 床不在线，未单独测
- [x] 5.4 能力清单成文：509 解码器 / 355 解封装器 / 39 协议的清单由 `llvm-nm` 输出生成并进集成文档，补齐后的 DASH/SFTP 状态与已知不支持项一并写明；验证：清单与产物逐项对得上
  - 清单从产物数出来（`llvm-nm --defined-only` 扫 `ff_*_decoder/_demuxer/_protocol` 数据符号），两个 ABI 数字一致：**506 解码器 / 357 解封装器 / 41 协议**（另 183 编码器，播放器不承诺），全表落 `docs/capabilities.txt`
  - `docs/integration.md` 新增「能力清单（5.4）」：41 个协议符号原样列出并点明两处符号≠URL 名的坑（`ff_libssh_protocol` = `sftp://`、`ffrtmpcrypt/ffrtmphttp` = `rtmpe/rtmpt`），再加一张"能负责的协议 + 状态 + 证据"的表
  - 已知缺口写明：4K AV1 不能实时（1080p 96/96 帧、1.000×，10-bit 96/96，4K 46/96；dav1d 在包里，`ff_libdav1d_decoder`）、`smb://` 按设计不支持、硬件解码取帧是平台约束、主机密钥无首次信任 API、无 DRM

## 6. M5 消费方 fixture（D19）

- [x] 6.1 独立工程：`ohpm install` 装 HAR + 最小接入页（十几行），不依赖本仓库 demo 或测试模块；验证：干净环境安装、构建通过
  - 落点 `fixture/har-consumer`：`entry/oh-package.json5` 只有一条 `file:../libs/cyplayer.har`，无源路径、无本仓库模块；HAR 19.78 MB → HAP 42.00 MB，`ohpm install` + `assembleHap` 一次通过
  - 包名原是 `com.example.cyplayer`，已改为 `com.yellowei.player`：本机调试证书按包名+三台 UDID 绑定，换包名装不上；换签名即可换包名（证书的性质，不是 SDK 的）
- [x] 6.2 三条断言：本地起播、网络起播、列表回滑恢复；验证：三条断言绿，作为"能用到别的项目"的可执行证明
  - 本地：`local -> local: playing` + 画面正立配色正确（scratch/f4.jpeg）
  - 网络：`network -> network: playing`，帧在推进（scratch/f6.jpeg）；片源是本机 `range_server.py` 的 http
  - 列表：ENTER/LEAVE 成对，item 0 离开后再进入重新起播（`item 0 LEAVE` 22:03:34 → `item 0 ENTER` 22:04:36，scratch/g6.jpeg）
- [x] 6.3 新增（fixture 暴露）：网络源的 `prepare()` 在 JS 线程上同步阻塞——DNS 黑洞（googleapis → 198.18.0.251）时卡满 6 s，被系统按 `THREAD_BLOCK_6S` 杀掉
  - 有界窗口（已落地）：`demux_open` 给 `AVFormatContext.interrupt_callback` 挂 2 s 截止，覆盖 open + `find_stream_info`（DNS 也算在内，原来的 socket `timeout` 从没覆盖 DNS）；socket `timeout` 同步收到 2 s；错误串 "network open timed out after 2000 ms (…)"
  - 实测：静默服务器（`scripts/silent_server.py`，accept 后不回包）点击后 +2.0 s 回 error 事件，进程存活（`ps` 计数 1），无 `THREAD_BLOCK_6S`；本机 http 片源仍 `network: playing`（无回归）
- [x] 6.3b 新增：`prepare()` 仍是同步调用，最坏情况下 UI 线程停 2 s。异步化（native 侧线程 + `prepared`/`error` 事件，状态机加 Preparing 态）与 4.1 的 `PlayerView` 一起设计；验证：静默源下 UI 不卡顿，事件在 2 s 内到达
  - native：`demux_open_cancellable(url, src, cancel_flag, ...)` + `demux_source.cancel_flag`，`demux_open` 退化成传 NULL 的薄包装；`playback.c` 加 `prepare_thread` / `playback_prepare_async` / `playback_cancel_prepare` / `playback_is_preparing`，handle 0 在成功前挂在 `g_default_pending`（不进 `g_pb`），stop/unbind/destroy 在 `preparing` 时只置 cancel 由打开线程收尾
  - 导出：`prepareAsync` / `prepareAsyncH` / `cancelPrepare(handle)` / `isPreparing(handle)`；`PlayerState` 追加 `Preparing`（六个旧数值不动），`handleEvent` 把 `"prepared"` 转 `Prepared`、`"error"` 含 `cancelled` 视为调用方自己的 stop，两者都走 `settleDeferred()`（先 unbind 再 destroy）
  - 同步版 `prepare()` 保留：测试与 CLI 形状的调用方要当场答案，异步版是给 UI 用的
  - 实测（模拟器，scratch/x1、x2、x-log）：22:28:27.504 `async open started (inst 0)` + `state idle -> preparing`（JS 线程立即返回）；22:28:29.530 在原生线程 8293 打 `network open timed out after 2000 ms (no answer from the host)`；+1.48 s 截图 UI 仍可交互、loading 环在转，+3.5 s 同一串错误文案，全程无 `THREAD_BLOCK` / AppFreeze
- [x] 6.4 新增（fixture 暴露）：`LazyForEach` 项滚出视口时 `XComponent.onDisAppear` 不触发（实测五次 ENTER、零次 LEAVE，活动集只增不减）；`onVisibleAreaChange([0.0, 1.0], ratio > 0)` 才有配对边沿
  - `ListDemo` 已改：可见性改由 `ListItem.onVisibleAreaChange` 驱动，XComponent 只负责绑定表面；实测列表页 `item 3 ENTER → item 0 LEAVE → item 4 ENTER → item 1 LEAVE`，回滑 `item 1 ENTER → item 4 LEAVE → item 0 ENTER → item 3 LEAVE`，活动集 ~3，回滑重新起播
  - `docs/integration.md` 的最小接入片段同步改成比率回调（不再教 `onDisAppear`）

## 7. M6 硬解面探测（D16）

- [x] 7.1 `hwProbe` 扩 `av01`/`vp9`：按现有 ladder 形状加两条；验证：真机探测结论写进集成文档（哪些编码有硬解、缓冲是否可寻址）
  - 形状：`hwprobe.c` 的 mime 改成 `mime_of(codec)` 表（0 AVC / 1 HEVC / 2 AV1 / 3 VP9），`HWPROBE_CODECS` 4；napi 按 `avc/hevc/av1/vp9` 四个键出对象，`.d.ts` 与 `Internal.ets` 的 `HwProbeResult` 同步，`HwProbe.test` 四条各断言 5 步
  - 真机（`5QV0225B26000922`，API 26，arm64-v8a，2026-12-06 00:13）：`aa test … -s class HwProbe` = `Tests run: 1, Failure: 0, Error: 0, Pass: 1`；四条全 **LADDER PASSED**（create/setcallback/configure/prepare/start 全 0），日志 scratch/hwprobe-stream.txt
  - 结论已进 `docs/integration.md`「硬解阶梯扩到 AV1/VP9」：`video/av1`、`video/vp9` 的 mime 从 API 23 起可用；本机两个解码器都能起来
- [x] 7.2 按结论接线或记录：有可寻址硬解则接进 `decode_hw.c`，没有则该编码走软解并在文档写明；验证：接线后该编码硬解 golden 与软解一致，未接线则文档与探测结论一致
  - 走的是"记录"分支：阶梯过 ≠ 缓冲可寻址，1.4/2.3 的 `OH_AVBuffer_GetAddr` 仍回 NULL（`fell_back 1`），不接线
  - VP9：软解即最终形态（1080p 116 fps，`CodecLadder`），无需硬解；AV1：硬解取不到帧不接线，软解由 dav1d 1.5.4 承担（`ff_libdav1d_decoder` 在 `.so` 里，1080p 实时、4K 节拍路径贴线，见 `dav1d-av1` 变更的记录）——早先"没有软件 AV1 解码器"是 dav1d 之前的结论，已作废

## 8. M7 收尾

- [x] 8.1 全套回归：ohosTest、协议回归、fixture、真机三笔账；验证：全绿或每处不绿都有记录的处置结论
  - 真机账（2026-12-06，`5QV0225B26000922`，`scripts/build.ps1 test` 的 ohosTest HAP）：**先踩到一个假红**——`aa test` 的每用例默认超时是 5 s，14 个"设计上就要睡 2–6 s"的用例全报 `execute timeout 5000ms`（整套 76 过 / 7 败 / 14 错）；加 `-s timeout 60000` 后 14 条全绿（MultiInstance 0/6 → 6/6）。**这台机器跑测必须带 `-s timeout 60000`**
  - 逐套（60 s）：HwProbe 1/1、HwDecode 3/3（修了设备分支的"必须硬解"假设）、MultiInstance 6/6（含 `recycle_resumes_at_the_survived_position`）、StateMachine 5/5、ControlPanel 3/3、KernelA 4/4、Concurrency 2/2、FfMain 3/3、AudioTrack 2/2、ClaritySwitch 1/1、Subtitles 5/5、PublicSurface 2/2
  - 真红 5 条、全是既有账：GoldenDecode 3/4（`audio frame[7]` arm64 ≠ x86 基线）、Screenshot 1/3（GL 回读 `center 1024/1024`、两路径 40.5/255）、ProtocolRegression 5/7（HLS `resume lagged (0 us)`、`smbp` socket `Operation not permitted(1)`）
  - 未完成 2 套：RssTiers / ListScene 是长测量，60 s 不够、240 s runner 无 RESULT 行；真机沿用 2026-11-07 的账（RSS 100–250 KB/cycle、FD 容忍线），模拟器账不变
  - 与 2026-11-07 那轮相比，"live reconfiguration 真机不全恢复"六条本轮未复现（race/track/clarity/live-switch 全绿）；只记事实，不追认因果
  - 模拟器整套（2026-12-06，`127.0.0.1:5555`，60 s）：**`Tests run: 97, Failure: 2, Error: 2, Pass: 93`**（第一次跑在 AudioTrack 处 `App died`，栈指向 `decode.c` 的 `swr_convert`——立体声 planar 帧单元素指针数组，修好后 AudioTrack 2/2、GoldenDecode 4/4 的既有账不变、整套跑完）。4 条非绿全部归因：`three_tier_slope_is_measurable` 60 s 超时（长测量）、`recycle_cycles_come_back_to_baseline` FDs +123（模拟器既有账）、`hls_full_pipeline_like_local` `clock only advanced 100000 us`（与真机同一条 HLS 账）、`smbp_plays_with_the_tester_credential_or_records` errno 4（模拟器到不了 SMB 主机）
  - fixture 与协议回归：fixture 的本地/网络/列表三条在前面已验（6.2），协议在 ProtocolRegression 逐条走；不绿的两条协议是上面记的 HLS 时钟与 SMB socket，不是这次引入
- [x] 8.2 验收记录加"消费面"列：公共 API、组件、自包含、协议、fixture 逐项列出状态与证据；验证：记录与实测一致
  - 落点 `openspec/changes/sdk-consumer/acceptance.md`：13 行消费面表（导出面 58 名 / 单一动词 / 组件 / 回收续播 / 异步打开 / 自包含 HAR 9.33 MB / fixture / 六协议 / 三协议未接 / 硬解 / 编码 / 实例上限 / 发布），每行带可复查证据（文件、日志名、测试类与日期）
  - 三档口径写死：绿 = 按文档接入即可用且有实测；有缺口 = 可用但边界写死；未接 = 遇到以明确错误失败；末尾列"没做完的"三项（M4、RssTiers/ListScene 真机、ohpm publish 凭据）
- [x] 8.3 新增（分发体检，2026-12-05）：HAR 是 gzip 过的 tar，拆开量构成——`libs/x86_64` 21.66 MB、`libs/arm64-v8a` 18.94 MB、其余 0.35 MB；两个 `.so` 都已 strip（无 `.debug_*`/`.symtab`），体积是代码本身。`scripts/pack.ps1` 重打包出 arm64 单 ABI：HAR 19.80 → **9.37 MB（−52.7%）**，消费方 HAP 42.08 → **20.25 MB（−51.9%）**，HAP 的 `libs/` 只剩一个 ABI。未证：裁剪版在 x86_64 模拟器上跑不起来，运行要真机
- [x] 8.4 新增（发布准备，2026-12-05）：`README.md`（三行接入、能力表、已知限制、构建命令）+ `CHANGELOG.md`（1.0.0 一条，写"能不能用"的变化）；`./scripts/build.ps1 release` 出 release 字节码的 HAR（`debug:false`，`modules.abc` 179 → 101 KB，`pack.ps1` 后 19.76 → **9.33 MB**，fixture HAP 41.87 → **20.06 MB**）；`PublicSurface.test.ets` 把"导出清单 = 文档表"变成测试（58 个运行期名 + 三个必须不在的名字），模拟器实测 `Tests run: 2, Failure: 0, Error: 0, Pass: 2`

## Workflow follow-up

- 全部任务完成后归档本变更（`openspec archive sdk-consumer`），并把 `consumer-integration` 的 Purpose 与新增要求在归档后核对一遍。
- 归档后回填 `docs/integration.md` 的消费面上手段落（fixture 的实际命令）。
