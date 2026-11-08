# Proposal

## Why

CYPlayer（iOS，Objective-C，约 32,000 行）是一个以 FFmpeg 自研解码内核为主打、同时保留系统播放器内核的双内核播放器 SDK，主打列表播放场景，支持倍速播放、清晰度选择、手势控制和多协议（HTTP/HTTPS/HLS/RTMP/RTSP/Samba）。鸿蒙生态（HarmonyOS 6.0 ≈ API 20 至 HarmonyOS 7）目前没有等价物。但系统能力的差异比 iOS 上窄，账要重算：鸿蒙系统 AVPlayer **原生即做倍速不变调**（源项目自研内核三条存在理由之一，在鸿蒙上是白送的），且**不支持 RTSP/SMB**。所以自研内核的存在理由收窄为两条——帧级动态帧率/动态内存控制、系统框架够不着的协议面；列表集成则是新设计（源项目的列表机制长在系统内核那一边，见 design D13）。本变更把 CYPlayer 的全功能落到鸿蒙的**主内核**上，交付 ohpm 包 + demo 工程。

## What Changes

- 新建鸿蒙工程：HAR 静态库（ohpm 包）+ demo entry 模块，最低兼容 **API 26（HarmonyOS 26.0.0）**——本机唯一已装 SDK 基线，也是 DevEco 26.0 的内置版本。原定的 API 20 下限已下调，API 20–25 区间的设备装不上包，这是明确接受的取舍。
- 双内核，**主从分明**（非对等复刻）：
  - 内核 B（对标 `CYFFmpegPlayer`，**主内核**，全功能）：FFmpeg 交叉编译为 `.so`（经 OHOS NDK），ArkTS 侧状态机 + 解码管线封装。
  - 内核 A（对标 `CYVideoPlayer`/AVPlayer 路径，**受限子集**）：对系统 `@kit.MediaKit` AVPlayer 的封装，只接系统框架可达的片源；控制接口与内核 B 同名同形，但**不承诺业务代码可无差别互换**。
- FFmpeg 从 3.4.2 升级到现代版本（6.x/7.x）重编；Samba 支持从 libsmbclient 换为 libsmb2 + ffmpeg `smbp` 协议（**BREAKING**：协议前缀 `smb://` → `smbp://`）。
- 渲染主路径：XComponent(surface) + EGL/GLES 上屏 YUV；RGB fallback 走 ArkUI Image + PixelMap；Metal 路径不复刻（源项目中本就注释掉）。
- 音频单路径：OH_AudioRenderer（Native Audio）+ Sonic（纯 C，直接交叉编译）实现倍速不变调；OpenAL 路径合并掉。
- 硬解：OH_AVCodec（API 11+），支持 h264/h265（源项目仅 h264，属超集）。
- UI 层用 ArkUI 声明式**响应式重设计**（手机/平板/折叠屏/2in1），非原 Masonry 布局逐行翻译；手势（左右滑动 seek、上下滑动音量/亮度）、控制面板、更多设置面板、清晰度选择、锁屏、Slider、Loading、Prompt 全部复刻。
- 设置 API 从进程级单例改为**每实例设置 + 全局默认值**（**BREAKING**：清算源项目"单例被两个内核共用、多播放器互相覆盖"的已知缺陷）。
- 列表播放（主打场景）：ArkUI List/LazyForEach 集成 + XComponent 生命周期管理。
- 许可证统一为 MIT（清算源仓库 podspec MIT 与 8 个文件头 LGPL v3 的不一致；FFmpeg 侧仅解码不触发 GPL，x264 不进包）。
- ffmpeg 命令行调用能力保留（编进 `.so`，NDK 导出）。

## Capabilities

本项目当前 0 specs，以下全部为新能力，每个对应一个 `specs/<capability-path>/spec.md`：

- `player-core-ffmpeg`: FFmpeg 自研解码内核——解封装/解码线程、播放状态机、动态帧率、动态内存、OH_AVCodec 硬解。
- `player-core-system`: 系统播放器内核——对 @kit.MediaKit AVPlayer 的**受限子集**封装（控制动词与主内核同形，能力不对等，不承诺互换）。
- `render-pipeline`: 渲染管线——XComponent + EGL/GLES YUV 上屏、RGB fallback（PixelMap）、渲染生命周期约束。
- `audio-pipeline`: 音频管线——OH_AudioRenderer 播放、Sonic 倍速不变调、音频/视频同步。
- `ui-layer`: ArkUI 响应式 UI——控制面板、手势（seek/音量/亮度）、更多设置、清晰度选择、锁屏、Slider、Loading、Prompt。
- `protocol-support`: 协议支持——HTTP(S)/HLS/RTMP/RTSP/smbp(libsmb2) + ffmpeg 命令行调用。
- `list-playback`: 列表播放集成——ArkUI List 场景下的多实例管理与 XComponent 生命周期。
- `settings-api`: 设置 API——每实例设置 + 全局默认值、按钮/颜色/字号等可定制项。
- `build-and-package`: 构建与打包——FFmpeg/libsmb2/sonic 构建链（优先采用现成 OHOS 移植构建，自写交叉编译为备选）、HAR/ohpm 打包、demo 工程。

## Impact

- 新增代码：本仓库全部（greenfield；源项目 `E:\GitHub\CYPlayer` 只读参照，不修改）。
- 交叉编译依赖：FFmpeg 6.x/7.x（LGPL 配置）、libsmb2（MIT）、sonic（MIT）——全部静态链入 `.so`。
- 系统 API 面：@kit.MediaKit、@kit.ArkUI（XComponent/手势/List）、Native Audio（OH_AudioRenderer）、OH_AVCodec、EGL/GLESv2、window 方向 API、libuv/pthread。
- 工具链：DevEco Studio 26.0 + OHOS NDK（本机 Windows-host clang），交叉编译在本机跑；CI 化时再考虑 Linux runner。
- 交付物：ohpm 包（HAR）+ demo entry 模块；无 CI 前构建脚本需可复现。
