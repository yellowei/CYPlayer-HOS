# Design

## Context

Greenfield 仓库，源项目 `E:\GitHub\CYPlayer`（iOS/ObjC，约 32,000 行）只读参照。动机见 proposal.md - Why。约束：最低兼容 **API 26（HarmonyOS 26.0.0）**，即本机唯一已装 SDK 基线；原定的 API 20 下限已下调，API 20–25 区间不在范围内（已接受取舍）。**交叉编译就在本机 Windows 上做**——本机已装的 OHOS NDK 是 Windows-host 工具链（`llvm\bin\clang.exe`），DevEco Studio 26.0 与 SDK 均在本机；不再假设需要 Linux/WSL/macOS 构建机。

## Goals / Non-Goals

**Goals:**
- 行为契约与 10 个能力的 specs 一致（逐条可验证）。
- 每帧热路径（解码→渲染）全程 native，不逐帧跨 NAPI。
- 列表场景（主打）在 XComponent 回收语义下可靠工作。
- 构建脚本化可复现。
- 交付物是**能被第三方工程直接消费的 HAR**：`ohpm install` 后装上即用，不依赖本仓库的 demo 或测试模块（D19）。

**Non-Goals:**
- 不复刻 Metal 渲染路径（源项目已注释）、不复刻 OpenAL 音频路径（合并为单路径）。
- 不携带 x264/编码器（纯解码，避免 GPL 传染）。
- 不追求与 ObjC 版逐 API 字面兼容（源项目拼写错误如 `generatePreviewImages` 不继承，新 API 用干净命名）。
- 不做 SMB1 兼容承诺（libsmb2 为 SMB2/3）。

## Decisions

### D1: 模块分层——ArkTS 壳 + native 内核 + NAPI 桥
```
ArkTS:  PlayerCore(状态机/设置/回调) ── UI层(ArkUI) ── List集成
            │ 控制指令/事件回调 (NAPI, 低频)
Native: .so = FFmpeg + libsmb2 + sonic + EGL/GLES渲染 + OH_AudioRenderer + OH_AVCodec
```
每帧数据（AVFrame→纹理、PCM→AudioRenderer）只在 native 内流动；跨桥的只有控制、状态、事件。备选：全 ArkTS 实现（系统 API 拼管线）——放弃，倍速不变调与动态帧率需要帧级控制，正是自研内核的存在理由。

### D2: FFmpeg 以"鸿蒙能用"为准，自写交叉编译为主路径
以能实现为主，不是以"离 3.4.2 最近"为准：**主路径是自写交叉编译脚本，在 WSL 里用 Linux-host 的 OHOS clang 15.0.4 编 arm64-v8a 与模拟器 abi**；社区已移植到 OHOS 的 FFmpeg 构建降为备选（本机搜索工具当前不可用，无法可靠评估候选仓）。3.4.2（2017）无人在 OHOS 上验证过，不采用。~~D3 的 smbp 协议要求 FFmpeg ≥ 4.1~~ —— 该约束随 D3 机制改为自研桥而**消失**（它原本是为"FFmpeg 原生 smbp"设的）；版本选择不再被协议绑定，7.1.5 仍按 Open Questions 的结论执行。

**交叉编译工具链（2026-10 实测锁定）**：`clang_linux-x86_64-57fd63-0530_sp3`（华为仓库 `compiler/clang/15.0.4-57fd63_sp3/linux/`，488.4 MiB，sha256 已校验），与 DevEco 随包的 Windows-host clang **同版本号**，故行为可预期——但 2026-10-21 实测：SDK 那个是 `15.0.4 (llvm-project 00dcd9ccdb…)`，我们这个是 `57fd63`，**同版本号、不同 checkout**，不是同一个构建。"可预期"是就华为的 ABI 声明（`compatible_config.json`：API 10+ 锁 clang 15）而言，不是就二进制同一性而言。选它而非后者的理由是**整条链不经过 Windows 进程**——无 interop 依赖，也就没有"宿主内存吃紧时 binfmt_misc 注册被夺走"这一类故障（见记忆 [[wsl-interop-dies-under-host-memory-pressure]]）。

已实测：编译、链接 `.so`、链接 exe、静态库互链全部通过，产物是真 OHOS ELF（musl 解释器 + `.note.ohos.ident` + 正常入口点）；工具链**自给自足**，不需要 CRT shim。两条硬约束：`-fuse-ld=lld` 必需（否则掉回 `/usr/bin/ld`）；sysroot 已拷入 native fs（60 MB，多文件场景比 `/mnt/c` 快约 54×）。FFmpeg configure 会探的 19 项（atomic / sync / pthread / dlopen / visibility / C11 static_assert / NEON / mmap / epoll / eventfd / getauxval / socket / getaddrinfo / setjmp 等）**全部编译+链接通过**。

sysroot 库清单实测：`libc` `libz` **有**（含 `zlib.h`/`zconf.h`/`iconv.h`），`libbz2` `liblzma` **无**。二者在 FFmpeg 里都是默认关闭的 `--enable-` 可选项，spec 未承诺，对视频播放常见路径无影响 → **不为此加组件**，保持关闭。`libm`/`libdl`/`libpthread` 由 musl 折进 libc，`-lm`/`-ldl`/`-pthread` 实测可解析。

**已验证的本机构建配方**（1.3 骨架跑通，`assembleHap` 与 `assembleHar` 均 BUILD SUCCESSFUL）：

```
DEVECO_SDK_HOME = C:\Program Files\Huawei\DevEco Studio\sdk
PATH            = <DevEco>\jbr\bin;<rest>   # 必须排最前——理由见下
node <DevEco>\tools\node\node.exe <DevEco>\tools\hvigor\bin\hvigorw.js \
     --mode module -p product=default assembleHap --no-daemon
```

**打包那一步找 JRE 的事是 PATH 问题，不是 Java 问题（2026-10-20 实测）：** `PackageHap` 调的是**裸 `java`**，解析到 `C:\ProgramData\Oracle\Java\javapath\java.exe`——一个靠注册表项 `Software\JavaSoft\Java Runtime Environment` 去找真 JRE 的桩，没有该注册表项就直接挂（报 "could not find java.dll"）。**设 `JAVA_HOME` 不解决，实测无效——那个桩根本不读它。** 修法是让 `<DevEco>\jbr\bin` 排在 PATH 最前，裸 `java` 直接命中真 JDK，根本不查注册表。配上这个，`assembleHap` 与 `assembleHar` 从 CLI 都是 BUILD SUCCESSFUL。

踩过的坑，别再踩：`hvigor-config.json5` 顶层只认 9 个键（`path`/`excludes`/`dependenciesOverride` 是旧格式，写了 schema 直接失败），`modelVersion` 用 `"6.0.0"`；`compatibleSdkVersion` 在 API 26+ 用纯 `"26.0.0"`，API 10–25 才用 `"5.0.0(12)"` 那种带括号的；模块 `version` 用 `0.1.0` 会触发 SemVer 警告（`1.0.0` 不触发）；`ohpm install` 要先跑一次，否则 HAR 依赖解析不到。

**主机可移植性（2026-10-20 改）**：链上写死的机器路径已全部改为**从脚本自身位置推导**（`REPO`）或**环境变量可覆盖**（`TCROOT`/`SYSROOT`/`PKGCONFIG`，缺省即本机现值——所以这台机器上行为分毫未变：改后单跑 `sonic.sh` 重建，产物与入库的字节一致）。推导处加了断言，`$BUILD/paths.sh` 不存在就退出，因为爬错一层看起来完全像个合理路径（我第一版写成 `../../..`，静默给出 `/mnt/e/GitHub`，而脚本末尾的 `mkdir -p` 会照样把目录建出来）。

换到 macOS 时各部分的账：

| | 情况 |
|---|---|
| 入库的 28 个归档 | **不用重建**——它们是目标码，mac 只负责链进 `.so` |
| ArkTS / HAR / demo / CMakeLists | 原样可用，工具链由 hvigor 注入 |
| `-fuse-ld=lld`、`-fvisibility=hidden`、whole-archive 边界、生成的 `zlib.pc` | 目标侧结论，全部平移（mac 主机链接器是 ld64，更离不开 lld） |
| 独立下载的 clang | **没有 macOS 版**——华为 clang 仓库清一色只有 `linux/`（跨三个版本查过）。mac 上用 SDK 自带的 clang |
| 上面"选 Linux-host clang"那条理由 | **在 mac 上不存在**——它是为了躲 WSL interop / binfmt_misc，纯 Windows 问题 |
| 自编 pkgconf-lite | mac 用系统 pkgconf 即可；但 `PKG_CONFIG_SYSTEM_*` 那两个 env 要留——剪掉 system 目录里的 `-I` 是 pkgconf 核心行为，不是 lite 版特有 |
| sysroot 拷到 native fs | WSL 特有（54× 那条）；mac 上仓库本来就在 native fs |
| `jbr\bin` 排 PATH 首位 | Windows 独有（起因是 Oracle 那个查注册表的 `javapath` 桩）；mac 上没这东西 |
| 模拟器 | **Intel Mac 跑不了**——华为原文"支持 Apple Silicon 芯片，不支持 intel 芯片"（`ide-emulator-requirements.md`，2026-10-21 查证）。所以换到 Intel Mac 等于换一台**只能编译、验不了**的机器 |
| 模拟器 abi（Apple silicon 才有模拟器） | arm64 → 完整 NEON，验的是真代码路径。x86_64 那批归档汇编是关的（configure 原话 "a crippled build"），只在 Windows 本机模拟器上有意义 |

**原先列的"在 mac 上尚未验证的两件事，2026-10-21 都查完了**（走华为自己的 LLM 文档索引：`developer.huawei.com/config/llms.txt` → `docs-deveco-studio.txt` → `.md` 原文直链，curl 可取；WebSearch/WebFetch 对华为中文文档不通）：

- **mac SDK 自带 clang 的版本**：华为随 SDK 打包的 `compatible_config.json` 声明 `ABI_3: clang_version 15, start_api_level 10, end_api_level 9999`——API 10 往上（含 26）锁在 clang 15，且这是**跨平台的 ABI 声明**，不讲 host。所以 mac 版 SDK 给 API 26 出的 clang 落在这个带里。精确 patch 未知，但**这条基本是空谈**：mac 上没有可下载的 clang，只有真要在 mac 上重建归档时才用得到它，而归档已入库。
- **API 26 镜像在 macOS 上有没有**：见上——**Intel 根本没有模拟器**，所以这个问题对 Intel Mac 不存在。

**各主机模拟器要求（华为官方，逐字取）**：

| | Windows | macOS | Linux（**26.0.0 起官方支持**，正是本项目 SDK 版本） |
|---|---|---|---|
| RAM 最低/推荐 | **16 GB / 32 GB** | 8 GB / 16 GB | — |
| CPU | 64 位 + SLAT + AES + VT-x；**不支持在虚拟机里跑**；不支持 ARM Windows；2017 年后型号 | **仅 Apple Silicon，不支持 Intel** | 需 `/dev/kvm` + `/dev/dri` 渲染节点 |
| GPU | OpenGL 4.1；2017 年后集显或 4 GB+ 独显 | OpenGL 4.1 | 依赖 `/dev/dri`；无界面须加 `-noWindow` |

**本机的实测落点**：机器 64 GB 达标，但 `strata`（`G:\Strata-main\engine\strata.exe`，用户自己的应用）占 **44.1 GB**，只剩 4.5 GB——**卡住的是这台机器当前的负载，不是平台**。WSL 里 `/dev/kvm` 有（组 `kvm` 存在但为空，须 `usermod -aG`），`/dev/dri` **一个节点都没有**（`/sys/class/drm` 只有 `version`，`lsmod` 无任何 drm/gpu 模块），所以 **WSL 跑模拟器这条路今天是堵的**。

**内存这笔账现在应该倒过来算**：交叉编译链已完工、归档入库，日常几乎不吃内存；需要 16 GB 的是模拟器。所以是"压低 WSL 配额、把内存还给 Windows 跑模拟器"，不是反过来。

### D3: Samba 换件——libsmb2 + 自研 AVIO 桥（机制已纠正）

**原写的"FFmpeg 原生 `smbp://` 协议对接"是错的，在任何 FFmpeg 版本上都不成立**（2026-10 一手核实：7.1.5 全树搜 `smb2` **0 命中**；master 的 `libavformat/libsmb2.c` **404**；patchwork 搜 libsmb2 **0 patches**）。FFmpeg 唯一的 Samba 路径是 `libsmbclient`，而 configure 给它挂的是 `libsmbclient_protocol_deps="libsmbclient gplv3"` —— 按 configure 里 `die_license_disabled gpl` 与 `die_license_disabled version3` 两道闸，用它就必须 `--enable-gpl --enable-version3`，**D12 的 LGPL 配置当场作废**。

机制改为：**libsmb2 + 我们自己实现的 AVIO 桥**。`avio_alloc_context` 挂 read / seek / size 三个回调，架在 `smb2_pread` / `smb2_lseek` / `smb2_stat` 上——这正是 FFmpeg 自己协议插件的底层机制，不是野路子。spec 原文（"FFmpeg 内核 SHALL 支持**经 libsmb2 实现的** SMB2/3 协议片源，前缀 SHALL 为 `smbp://`"）承诺的是**能力**，从没说这协议由 FFmpeg 原生提供，所以 **spec 不动**。

选 libsmb2 的账（实测，不靠记忆）：**核心零外部依赖**——crypto 自带（aes / aes128ccm / hmac-md5 / md4c / md5 / sha1 / sha224-256 / sha384-512 / usha），krb5·gssapi·libquic·rdma 虽默认 ON 但找不到就自己关掉（CMake 里有 `building without Kerberos` 的显式降级）；**CMakeLists.txt 现成**（本机 autotools 三件套全缺，autotools 那条路还得先补工具）；**装 `libsmb2.pc`**；桥要用的 API（`smb2_init_context` / `smb2_connect_share` / `smb2_open` / `smb2_read` / `smb2_pread` / `smb2_lseek` / `smb2_close` / `smb2_destroy_context`，**外加凭据 setter `smb2_set_user` / `smb2_set_password` / `smb2_set_domain` / `smb2_set_authentication` 与 `smb2_set_timeout` / `smb2_stat` / `smb2_fstat`——原列表把凭据那组漏了，没有它连不上**）**全在**，2026-10-20 两个 ABI 各 16/16 实测。许可证见 D12（lib+include LGPL-2.1+，BSD-2 只有 examples/ 且不入库；**D3 原文写的 MIT 也是错的，已随 D12 纠正**——顺带修：原写的"libdcerpc/ 是 BSD-2"不成立，6.2 树里没有该目录）。代价：约 200–400 行桥归我们维护，seek 语义要做对。协议前缀 breaking（specs 已定），SMB1 老服务器不承诺。

**上机证据（2026-10-21，API 26 x86_64 模拟器）**：桥端到端跑通——TCP 连接 → SMB negotiate → 认证 → tree connect → open → **读穿过我们自己的 read 回调** → size 走 `AVSEEK_SIZE`。两个片源的事先预期值逐字对上：`probe.bin`（任意字节，4096）返回 `size=4096 head=43 59 50 4c 41 59 45 52 2d 50 52 4f 42 45 2d 30`；`test.mp4`（源项目自带，真 `ftypisom` 容器，20955211 字节）返回 `size=20955211 head=00 00 00 18 66 74 79 70 69 73 6f 6d 00 00 00 01`。这一跑顺手钉死三条硬事实：**libsmb2 的 path 参数是共享内相对路径，带前导 `/` 会让 `smb2_open` 失败**；**应用不声明 `ohos.permission.INTERNET` 时 native `socket()` 直接 EPERM(1)**——demo 原先没声明，这条是真修，播放器本来就要联网；`smb2_connect_share` 的报错必须带 libsmb2 自己的错误串 + NT status + errno，否则"网络不通"和"认证被拒"在页面上长得一模一样。测试床落点：本机即 SMB2 服务器（share `share` → `F:\share`，Everyone Full），模拟器经 SLIRP NAT 回连；内置 Guest 是禁用的（error 1331），且 `LimitBlankPasswordUse=1` 把本地账户的空密码限死在控制台登录——所以**空密码走网络永远登不上**，宿主机上 `net use` 能成只是因为它复用了交互登录令牌，不是空密码真过了认证。

**Plan B（桥走不通时）：回到 libsmbclient。** 它是唯一能让 FFmpeg 自己提供协议的路，且与源项目完全一致（连 SMB1 都覆盖）。两条代价要一起认：① 交叉编译 Samba 全家桶（WAF + talloc + tdb + tevent + python 构建工具链）；② **强制 `--enable-gpl --enable-version3`，D12 的 LGPL 配置随之改写**。触发条件：桥的 seek/语义在真机上不成立，或 SMB1 保真度变成硬要求。

### D4: 渲染——XComponent(surface) + EGL/GLESv2，RGB 回退 PixelMap
XComponent 提供 native 表面，NDK 有 EGL/GLESv2 头文件，YUV 以纹理直上（对应源项目 CYPlayerGLView 主路径）；回退路径用 ArkUI Image + PixelMap（对应源项目 RGB fallback）。备选：ArkUI Canvas 逐帧绘制（热路径太慢）、Vulkan（杀鸡用牛刀）。渲染生命周期契约见 render-pipeline specs——这是源项目"addSubview 后必须立刻给 frame"陷阱在鸿蒙的制度化。

### D5: 音频单路径——OH_AudioRenderer + Sonic 原位插入
Sonic 是纯 C 零移植成本，插在解码与 AudioRenderer 之间（与源项目拓扑一致）。备选：OpenSL ES（OHOS 上属遗留层）、纯 ArkTS AudioRenderer 消费 PCM（可行但倍速场景需要 native 侧直喂，少一次跨桥拷贝）。

### D6: 硬解——OH_AVCodec（h264+h265），失败自动回软解
对应源项目 VideoToolbox 路径（仅 h264），鸿蒙上取超集。

### D7: 并发模型——native 侧 pthread mutex + 任务队列，桥接层收锁
源项目 `CYGCDManager` 把全局锁暴露给调用方（README 要求手动 `dispatch_semaphore_wait` 包住 `ffmpeg_main()`）——跨模块约定易被绕过。鸿蒙版把互斥收进库内部，命令行入口对外无锁可用（specs/protocol-support 已定为契约）。NAPI 回调经 threadsafe function 投递。

### D8: 设置——每实例 + 全局默认（清算单例）
源项目单例被两内核共用、多实例互相覆盖是其文档自认的坑；新库无兼容包袱，per-instance settings + global defaults。

### D9: 状态机放 ArkTS 侧，native 只报事件；状态机配 ohosTest
源项目 4700 行解码器 + 状态机零测试兜底（模板测试）。ArkTS 侧状态机是纯逻辑、测试便宜（ohosTest），是唯一便宜的保险；native 侧加解封装/解码 golden-file 冒烟测试。

### D10: 列表集成——播放器实例与视图解耦，bind/unbind 表面
ArkUI List/LazyForEach 回收即表面销毁。设计：播放器实例生命周期独立于 XComponent；提供 bind(surface)/unbind()，表面重建后 re-bind 恢复（契约见 specs/list-playback、render-pipeline）。这是主打场景的架构级设计点，不是实现细节。

D10 的落地边界（2026-10-31 探索定稿，4.2 实现）：**机制/状态分离**。存活项 = 实例结构里的状态机值、位置、倍速、音量/静音、已选轨道；不存活项 = 循环线程、demuxer/解码器/音频通道、渲染槽与缓冲窗口。unbind 拆右边、不碰左边：对播放中的实例，unbind 先 join 循环线程再释放（4.1 的 join 修复是这一步的前提），状态机值原样保留——库不改播放状态，起播/停止由集成方经可见性事件决定。两条竞态由此落定：缓冲中被回收 = unbind join 即取消（本地源秒回；网络源的 join 等待是真机观察点）；seek 中被回收 = 在途 seek 在旧机制上跑完、结果落进位置字段（存活项），re-bind 后位置正确。可见性判定按 specs 口径（LazyForEach 可见集），嵌套取内外两层交集，边沿触发——纯模型 + 薄接线，与 D11 断点模型同形。

### D11: 响应式 UI——ArkUI 断点体系 + 全屏走 window 方向 API
手机/平板/折叠屏/2in1 用断点重排（非逐行翻译 Masonry 布局）；全屏切换用窗口方向 API（对应源项目 AppDelegate 契约——鸿蒙上库内自管，不要求宿主实现回调）。

### D12: 许可证——本库自身 MIT，第三方照实列
清算源仓库 podspec MIT vs 8 个 LGPL 文件头的不一致：**本库自身代码统一 MIT**。第三方组件按实测列，不靠 GitHub 的 spdx 字段（2026-10 逐个读 LICENSE/COPYING 文件核过）：

| 组件 | 许可证 | 备注 |
|---|---|---|
| FFmpeg | **LGPL-3.0-or-later** | **不是 2.1**（2026-10-20 一手核实）：mbedtls 在 configure 的 `EXTERNAL_LIBRARY_VERSION3_LIST` 里，4508 行 `map "die_license_disabled version3" …` 使 `--enable-version3` 成为强制，4513 行 `enabled version3 && { enabled gpl && enable gplv3 || enable lgplv3; }` 随之把它顶到 lgplv3。不启用 GPL-only 组件（x264 不进包），纯解码不触发 GPL |
| libsmb2 | **LGPL-2.1-or-later** | lib + include 部分（COPYING 明写，也正是我们入库的那部分）。BSD-2 只有 **examples/**，且 `ENABLE_EXAMPLES=Off` 不入库。原写"DCE/RPC 那部分是 BSD-2"**不成立**：6.2 树里没有 `libdcerpc/` 目录（顶层只有 examples/include/lib/tests/utils/cmake/packaging），CMake 那个 `ENABLE_LIBDCERPC` 开关指向的源码在此 tag 不存在。**设计原写 MIT，已纠正** |
| sonic | **Apache-2.0** | 仓库是 `waywardgeek/sonic`（`ariastra/sonic` 已 404）。**设计原写 MIT，已纠正** |
| mbedtls | **Apache-2.0**（双许可取 Apache 侧，另一侧是 GPL-2.0+） | TLS 提供方，见 D14 |

"统一 MIT"消不掉义务：静态链进交付 `.so` 的 LGPL 组件现在是**两个，而且不同族**——FFmpeg 是 **LGPL-3.0+**（因 mbedtls，见上表），libsmb2 是 **LGPL-2.1+**。两者对静态链接都要求提供目标文件或源码（各自 §6），但 **LGPL-3 的 §6 多一条"安装信息"**：若产品构成"用户产品"且用户要改库并重编，须给出足以重新链接安装的信息；LGPL-2.1 无此要求。对启动链锁死的设备上的应用，这条要不要兑现要在发布前定，不能当脚注。Apache-2.0 组件（mbedtls 取 Apache 侧、sonic）要保留许可证文本与 NOTICE。

**x264 不进包这条，2026-10-20 重新核过，结论不变**：播放 x264 编码的文件走 FFmpeg **原生** H.264 解码器——`h264_decoder_select` 列的全是 libavcodec 内部组件，且**没有** `h264_decoder_deps`，零外部库。`--enable-libx264` 加的是**编码器**（`libx264_encoder_deps="libx264"`），而本项目不编码：源项目唯一的 x264 引用是 `CYTest.m` 里两行注释掉的死代码。启用它会强制 `--enable-gpl`，把整个交付 `.so` 变成 GPL 组合作品——为一个用不上的编码器付这个价，不值。

### D13: 双内核主从分明——不承诺互换
方案 2。源项目的两内核在事实上并不对等：列表播放机制只长在 AVPlayer 那一边（`CYFFmpegPlayer` 显式把 controlView 的 carrier 置空），字幕与硬解只长在 FFmpeg 那一边。"业务代码可无差别切换内核"是源项目从未兑现过的承诺，本变更不继承它。

鸿蒙这一边的系统能力还改变了账目：系统 AVPlayer **原生即做倍速不变调**（源项目自研内核三条存在理由之一，在鸿蒙上白送），且**不支持 RTSP/SMB**。于是：
- 内核 B（FFmpeg）= 主内核，承载全功能与主打场景。
- 内核 A（系统）= 受限子集，只接系统框架可达的片源；能力差异写进集成文档，不藏在适配层后面。
- 两内核共用的是**表面生命周期契约**（D10 的 bind/unbind），不是渲染管线——内核 A 不经 EGL/GLES，由系统媒体框架直接向同一块表面渲染。

代价：内核 A 的倍速不变调是系统给的，不受本库控制（区间、算法、延迟都跟系统版本走）。若某个鸿蒙版本在这项上回退，内核 A 的行为跟着变，内核 B 不受影响——这条要写进集成文档。

### D14: TLS 提供方——mbedtls（补 1.1 组件清单的漏）
OHOS sysroot 里**没有 OpenSSL**，只有鸿蒙自己的 `libohcrypto` / `libnet_ssl` / HUKS；而 FFmpeg 的 TLS 后端是 openssl / gnutls / mbedtls / schannel / securetransport，**没有一个接得上鸿蒙原生 crypto**。HTTPS 在 `protocol-support` 里有独立 scenario（TLS 建连、证书异常报可区分错误），所以必须自带一个 TLS 库——任务 1.1 的组件清单（FFmpeg + libsmb2 + sonic）漏了它。

选 **mbedtls**：纯 C、CMake 构建（本机 cmake 3.28 现成）、不碰 autotools 不碰 python、许可证干净（双许可取 Apache-2.0 侧）。备选 OpenSSL 功能最全但交叉编译重（perl + 汇编）；GnuTLS 要拖 libgpg-error / libgcrypt / nettle 整条链，放弃。

### D15: HLS 的轨道选择读播放列表，不读流元数据
2.1 的 golden-file 测试第一次跑红时量出来的（2026-10-21，设备侧 vs 原生 ffprobe 基线）。两条都是 FFmpeg HLS 路径自己的行为，不是我们的枚举写错——同一套枚举在 mp4 和 mkv 上与基线逐字段一致，语言标签也在。

- **HLS 里没有任何流带语言。** golden 文件每条轨都要求了 eng/fra/spa，mp4 和 mkv 都带出来了；HLS 路径在写进 fMP4 track 的路上把它们丢了——直接 ffprobe `init_0.mp4`，两条流都答 `und`。语言只剩在 master 的 `EXT-X-MEDIA` 行里。
- **字幕 rendition 在 master 层面不被枚举成流。** 探 master 答 4 条流 = 两个变体各自的 video+audio；`EXT-X-MEDIA:TYPE=SUBTITLES` 是播放列表结构，不进流列表。单独探 `low_vtt.m3u8` 它才答 webvtt——数据在，是 master 这一层看不见。

**结论：`player-core-ffmpeg` 的"字幕轨的枚举与切换"在 HLS 上不能从 avformat 的流列表满足。** 轨道列表必须由播放列表构建（`EXT-X-MEDIA` / `EXT-X-STREAM-INF`），流列表只给单个变体内部的东西。落到实现：2.9（字幕解码与解析）、数据驱动的菜单树、以及任何"按语言选轨"的 UI 都要走这条路。原始测量记在 `tests/golden/expected.md` 的 HLS 一节。

### D16: 能力面——全量构建，承诺以实测清单为准（"万能解码"的账）
`ffmpeg.sh` 的 configure 从来不写 `--disable-everything`：这是一次**全量构建**，白名单只用于链接期的 whole-archive 收窄（CMakeLists 那三个注册表库），不影响编解码器存在与否。2026-12-01 用 `llvm-nm` 从 `third_party/prebuilt/arm64-v8a/lib` 数出来的实测：

| 面 | 数量 | 关键项 |
|---|---|---|
| 解码器 | **509** | `ff_av1_decoder`（FFmpeg 原生 AV1）、`hevc`、`h264`、`vp9`、`vp8`、`mpeg4`、`vc1`、`wmv3`、`prores`、`dnxhd`、`dca`、`truehd`、`flac`、`ape`、`tta` 全在 |
| 解封装器 | **355** | hls / mov / matroska / mpegts / flv / avi / asf / rm / rtsp / ogg / flac / mp3 / wav 全在；**`dash_demuxer` 不在** |
| 协议 | **39** | `ftp` / `http` / `https` / `rtmp(±e/s/t/te/ts)` / `hls` / `srtp` / `tls` / `udp` / `tcp` / `file` 全在；**`sftp_protocol` 不在** |

由此定三条：
- **不为"万能"改构建**。AV1/H.265/VC-1/APE 已经在 18.5 MB 的 `.so` 里，缺的是承诺与验证，不是代码。
- **两个真缺口按需补件**：DASH 解封装要 libxml2（MIT），SFTP 要 libssh（LGPL-2.1）。两者都不触发 GPL，与 D12 的 LGPL 配置相容。
- **x264/x265 是编码器，不进包**（D12 已论）。播放只需要解码器——H.264/H.265 解码 FFmpeg 原生就有，这一点不因为文件名叫 x264 而改变。
- **`dav1d` 暂不加**。FFmpeg 原生 AV1 解码器比 dav1d 慢一截（社区共识，未在本机实测），但加不加要由 4K 软解的实测数字决定，不凭印象先加一个 BSD 组件（见 D17 的性能账）。

**"万能"的真实天花板是吞吐，不是格式**：能解开 ≠ 能实时播。4K AV1/H.265 在手机 SoC 上的软解实时性从未测过，所以它进了 6.3 的账（编解码阶梯），不是一句宣称。

### D17: 协议边界与凭据模型
**进**：HTTP(S)/HLS/DASH/RTMP/RTSP/FTP/SFTP/本地/`smbp`。**出**：WebDAV 的目录浏览、NFS。理由分别是——WebDAV 片源经 `http(s)` 免费可播，**浏览**要 PROPFIND，那是文件管理器自己 HTTP 层的事，不是播放器的；NFS 要再拖一个 libnfs，而当前消费方（文件管理器）的 NAS 命中面是 SMB/SFTP/FTP。

**凭据不能只走 URL**。现状 `smbp://user:pass@host/share/file` 是实测可用形状（ProtocolRegression 就是这条腿），但口令进 URL 会进日志、进错误串、进界面标题。所以：URL 内嵌写法**保留**（不破坏既有调用与测试），另加注入式凭据（`setCredentials`，覆盖 smbp/sftp/ftp），错误与日志里口令一律打码。凭据模型是 `protocol-support` 的一条新 requirement，不是实现细节。

### D18: 分发自包含——符号、运行时、页对齐
2026-12-01 对交付 `.so`（arm64 stripped）的实测：

| 项 | 实测 | 判断 |
|---|---|---|
| 动态依赖（NEEDED） | 全部系统库（napi/z/hilog/vdec/core/codecbase/EGL/native_window/ace_ndk/ohaudio/libc） | 干净，落进任何 app 不缺依赖 |
| 导出全局符号 | **2808**：`mbedtls_*` 1002、`psa_*` 156、`smb2_*` 288、`ff_*` 1144；`av_*` 公共 API **0** | FFmpeg 自身的 hidden 生效了（`-fvisibility=hidden`，ffmpeg.sh 有记录），但静态库的其余符号全漏了出去 |
| 包内 `libc++_shared.so` | 1.2 MB/abi，而 `.so` 的 NEEDED 里没有它 | 纯陪跑，且给宿主制造"两份 C++ 运行时只活一份" |
| LOAD 段对齐 | `0x1000` | 16 KB 页机型是隐患，需按目标设备核实 |

**这条为什么是 SDK 的硬要求**：消费方是文件管理器，它自己很可能也链 mbedtls（SFTP/WebDAV/加密）——两个 `.so` 都导出 `mbedtls_*` 时，先加载的那份赢，版本不同就是静默的 TLS 状态错乱。修法是一次链接器改动（`-Wl,--exclude-libs,ALL`，把静态库符号本地化）+ 打包时不再带 STL 陪跑，不是重构。

### D19: 消费面——组件、单一动词、fixture
现在的"库"是移植工程的产物：能力齐、验收按 demo 走，但**没有一样东西是"给别人用"的**。
- **没有组装好的播放器**。demo 的 `Index.ets`（24 KB）里有一段就是 XComponent + 控制面板 + 手势 + 菜单 + loading + 字幕 + surface 生命周期的手工装配；`ListDemo.ets` 顺手记下了 `cachedCount(0)` 与 `onLoad/onDisappear` 的回收契约。这些是宿主必须抄的作业——收进库，才对得起"HAR 播放器"。
- **两套动词**。`prepare/play/stop`（handle 0）在第二个实例上必失败，理由文案还停在 "native is single-instance until 2.8"——2.8 早做完了，这条文案在骗调试的人。消费方只用 `*On`，那就只留它。
- **导出面是开发史**。`CYPLAYER_SCAFFOLD`、7 个 spike 探针、`setForceFallback`（测试钩子）都在 `Index.ets` 里；文件管理器要的不过六个入口。收窄不是洁癖：导出面就是承诺面，测钩子导出等于对外承诺它。
- **验证要靠别人的工程**。demo 同时是演示、回归台和集成样板，三种角色搅在一起；第四个角色——消费方——要一个独立工程：`ohpm install` + 十几行代码 + 三条断言。这是"能用到别的项目"唯一可执行的证明。

**内核 A 的定位（对消费方）**：文件管理器要的是"打开什么都能播"，这正是内核 B；内核 A 的能力是系统框架的子集，唯一不可替代处是 DRM 与系统级功耗控制。故 D13 的主从关系不变，但消费文档要把内核 A 写成**受限/可选**，不作为万能播放的默认档。

## Risks / Trade-offs

- [XComponent 回收与渲染生命周期是主打场景的最大不确定点] → D10 的 bind/unbind 契约先做 spike 验证（滚动 100 次无泄漏），再铺 UI。
- [FFmpeg/libsmb2 在 OHOS NDK 交叉编译无官方支持，可能踩坑] → 里程碑 M1 先 spike：最小 .so 在真机/模拟器跑通 `av_version_info()` 与 smbp 拉流，失败则早换方案（备选：FFmpeg 7.x 社区 OHOS 移植仓）。
- [4700 行解码器移植量大，无测试基线] → D9 测试先行到状态机与 golden-file 冒烟；移植按"解封装→解码→同步→渲染喂帧"分四段各自可验证。
- [NAPI 热路径拷贝性能] → D1 已约束每帧数据不过桥；若 ArkTS 侧事件风暴（每帧回调）出现，降级为节流事件。
- [libsmb2 不覆盖 SMB1 老服务器（源项目 libsmbclient 覆盖）] → 文档明示 SMB2/3 only；属已接受的行为收窄。
- [自研 AVIO 桥（D3 主路径）的 seek/语义在真机上不成立] → **Plan B：回到 libsmbclient**（账算在 D3）。触发时两条代价一起认：Samba 全家桶交叉编译，以及强制 `--enable-gpl --enable-version3` 改写 D12 的 LGPL 配置。触发之前不动 D12。
- [~~Windows 本机无法交叉编译验证~~ → 已绕开：改用 WSL 里的 **Linux-host** OHOS clang 15.0.4，整条链不经过 Windows 进程，无 interop 依赖（配方见 D2）] → 原担心的"Git Bash 跑 Windows-host clang 属非主流组合"随之消失——`configure` 现在跑在真 bash + Linux-host 编译器上，这正是主流组合。残余风险回到版本组合本身：clang 15.0.4 配 FFmpeg 7.1.5 仍是最没人走过的组合 → 先只编 arm64-v8a 一个 abi 验通再扩第二个。

- [4K 软解实时性是"万能"的真实上限，且从未测过] → 6.3 的编解码阶梯量 AV1/H.265/VP9 在 1080p 与 4K 的实时性；不达标就用硬解（7.7 探 av01/vp9）或如实写进集成文档的已知限制，不用"支持该格式"掩盖"播不动"。
- [新增 libxml2/libssh 两个第三方件] → 两者都是纯 C/CMake、许可证干净（MIT / LGPL-2.1），但交叉编译多两条链，且 SSH 主机密钥校验语义要写对（错的是"连上了"而不是"拒绝了"）。7.4 的验证按"可区分错误"卡。

## Migration Plan

Greenfield，无迁移与回滚负担。里程碑：
- **M1 构建链 spike**：FFmpeg + libsmb2 + sonic + mbedtls 交叉编译 → 最小 .so 上机跑通（含 smbp 冒烟）。
- **M2 内核 B 最小播放**：解封装→解码→EGL 上屏→AudioRenderer 出声，状态机 + ohosTest。
- **M3 UI 层**：控制面板/手势/面板/响应式断点。
- **M4 列表场景**：bind/unbind 生命周期 + 回收压测。
- **M5 内核 A + 打包**：系统内核封装、HAR/ohpm、demo 完善、基线版本（API 26）验证。
- **M6 真机运行**：把设备待办账清零（六条账 + 编解码阶梯）。
- **M7 HAR 消费化 + 能力面承诺**（D16–D19）：分发自包含、公共 API 收窄、`PlayerView`、协议补全（FTP/DASH/SFTP + 凭据注入）、消费方 fixture。方向调整落在这里——不是再开一个 change，因为本 change 的 specs 还没进 `openspec/specs/`，跨 change 改 `protocol-support`/`build-and-package` 没有基线可 MODIFIED。

## Open Questions

- ~~FFmpeg 具体版本~~ **已定：7.1.5**（2026-10）。当前最新是 9.0.2，但配本机 clang 15.0.4 属最没人走过的组合；7.1.5 是被移植最多的分支之一，configure 踩过的坑多。保守备选 6.1.6——若 7.1.5 在 clang 15 上 configure 出问题就退到它。**2026-10-21 按 1.2 的约定升为实测锁定**：`av_version_info() = 7.1.5` 在 API 26 模拟器日志可见（域 `A0c123`），两个 ABI 都已链接进包，`depsReport()` 报 `ffmpeg=7.1.5 mbedtls=3.6.7 zlib=1.3.1 sonic=create/destroy ok`——其中 sonic 那行是对静态链入代码的一次活调用，这正是"静态链接"可被检验的地方。备选 6.1.6 不再需要。
- ohpm 包名与 HAR 命名（`@cy/harmonyos-player`?）：发布前定即可。
