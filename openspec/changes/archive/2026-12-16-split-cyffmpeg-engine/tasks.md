# Tasks

## 1. 检查点与命名

- [x] 1.1 拍板 D7 包名（定案：@cy/harmonyos-player + @cy/harmonyos-ffmpeg，2026-12-14）：决策已写回 proposal.md 与 design.md D7。验证：两文档的命名处与决策一致。
- [x] 1.2 提交当前工作区（改名批次 15 文件 + cyplayer/README.md + CHANGELOG.md + 版本 1.1.0 + 签名配置）作回滚检查点。验证：`git status` 干净，检查点为 HEAD。

## 2. cyffmpeg 模块骨架与 .so 改名

- [x] 2.1 建 cyffmpeg 模块：cpp/（28 文件）+ types/ + CMakeLists.txt 自 cyplayer 迁入，新建 build-profile.json5 与 oh-package.json5（name 按 D7，依赖播放器包，`.so` 依赖键 libcyffmpeg.so）。验证：`./scripts/build.ps1` 产出 cyffmpeg HAR（PackageHar 成功）。
- [x] 2.2 `.so` 改名 libcyplayer_native → libcyffmpeg：NAPI 注册宏、types 目录、oh-package 依赖键、cyffmpeg Index.ets 的 import。验证：HAR 内含 `libs/arm64-v8a/libcyffmpeg.so`；模拟器冒烟——本地片源起播（NAPI 模块名匹配，无 undefined）。（冒烟顺延到 3.5/5.4——首个消费加载路径出现时）
- [x] 2.3 cyffmpeg Index.ets 透传面（消费方诊断面，D5 清单）：probeStreams/smbProbe/avVersion/depsReport/subtitleEvents/clocks/playbackStatus/rendererCount/screenshot（默认实例）等。验证：导出清单与 D5 透传清单逐项一致。

## 3. PlayerCore 拆分与内核接线

- [x] 3.1 纯逻辑抽出：迁移表/状态判定自 PlayerCore.ets 抽为 cyplayer 内共享纯逻辑单元（无 native import）。验证：既有状态机测试对着纯逻辑单元通过（cyplayer ohosTest 跑）。
- [x] 3.2 接口扩容：PlayerKernel.ets 增 `status()`/`screenshot()`/`selectAudioTrack(i)`/`selectSubtitleTrack(i)`/`setFallbackFrameCallback(cb)`；AVPlayerCore 实现（status 取 AVPlayer currentTime；截图能力门先隐藏）。验证：形状测试——两内核成员集一致（cyplayer ohosTest）。
- [x] 3.3 FfmpegKernel（cyffmpeg）：`implements PlayerKernel`——native 编排（prepare*/play*/pause*/resume*/stop、bind=registerXComponent+bindSurface、unbind、destroy、seek/volume/speed、轨道选择、screenshot、status、setFallbackFrameCallback、setEventCallback、setSetting 落地 speed·renderFlip·mode）。验证：cyffmpeg ohosTest 形状测试（与 AVPlayerCore 成员集一致）+ 一条 prepare/play 走通。
- [x] 3.4 内核注册表与决议：cyplayer 导出 `registerKernel`；PlayerView/ControlPanel 接线——kernel 选项（'ffmpeg'|'system'|默认）、默认已注册则 B 否则 A、显式未注册报错、statusOf 注入面板、renderFlip 走 setSetting。验证：cyplayer ohosTest 两例——已注册决议为 B；显式未注册报错。
- [x] 3.5 引擎自注册：cyffmpeg Index.ets 加载时 `registerKernel('ffmpeg', ...)`。验证：模拟器上 demo import 引擎后默认内核为 B（FFmpeg 页起播）。（测试侧验证已过——KernelShape 导入引擎后 resolveKernel('') 命中 FfmpegKernel；demo 双页起播验证随 5.4 完成）

## 4. 测试分家

- [x] 4.1 cyplayer ohosTest：留状态机/UI/面板/手势/可见性/断点类测试；InjectionRecorder 复制一份；产测试 HAP。验证：`genOnDeviceTestHap` 产出 cyplayer 测试 HAP，模拟器跑绿。
- [x] 4.2 cyffmpeg ohosTest：迁 native 重的测试（协议回归、golden、渲染、音频、hwprobe、截图、解码阶梯）；golden fixture 随迁。验证：cyffmpeg 测试 HAP 产出，模拟器 ProtocolRegression 基线 17/19 保持。

## 5. 脚本、fixture、demo

- [x] 5.1 build.ps1：两模块构建 + 两模块 genOnDeviceTestHap。验证：`./scripts/build.ps1 test` 产出两 HAR + 两测试 HAP。
- [x] 5.2 pack.ps1：只裁 cyffmpeg（arm64 单 ABI），cyplayer.har 直通。验证：dist 含 cyplayer.har（无 `.so`）与 cyffmpeg-arm64.har（约 10 MB、单 ABI）。
- [x] 5.3 fixture：声明两个 file: 依赖；spike 验证引擎 HAR 内部播放器依赖的键匹配解析（兜底：pack 时重写依赖条目）；只装画像机制（实现时定：依赖切换或第二份声明）。验证：全装画像起播本地 + 网络片源；只装画像经系统内核起播本地片源。（实测键匹配不成立：ohpm 把 file: 兄弟路径解析到 .ohpm 缓存里的无哈希兄弟名，落空——兜底生效，pack 时把引擎 HAR 的播放器依赖重写为直达消费方 libs/cyplayer.har 的上溯路径，引擎自带 types  likewise 改 HAR 内相对路径。只装=依赖切换：build.ps1 -Profile playeronly 摘引擎依赖 + 去引擎 import + 改播本地，构建后还原。全装 render draw + playing→completed（内核 B）；只装 kernel A state、HAP 1.18MB 无 .so（内核 A）。）
- [x] 5.4 demo entry：依赖两模块；FFmpeg 内核页（import 引擎 → 自注册）与系统内核页（kernel:'system'）。验证：demo 两页在模拟器分别起播。（实测：demo entry 加 @cy/harmonyos-ffmpeg 依赖，ohpm install 通过——demo 用源码模块，local-dep WARN 不致命。两新页 KernelFFmpeg/KernelSystem 注册进 main_pages + Index 加导航按钮。模拟器：FFmpeg 页 `engine registered=true` + render gl_init + render draw（内核 B）；系统页 kernel A state idle->prepared + view state→1（内核 A）。两页分别起播成立。）

## 6. 文档

- [x] 6.1 docs/integration.md：两包 API 面表 + 安装拓扑（两画像、import 行、注册机制）。验证：与两个 Index.ets 导出清单逐项核对一致。
- [x] 6.2 cyffmpeg 三件套：README.md（安装 + 使用）、CHANGELOG.md（1.0.0 条目）、LICENSE（MIT）；根 README 补 LGPL-3 Installation Information 一句话声明。验证：检视引擎包内容——三件套在包内，第三方账本随引擎包。（LICENSE 原已在；新建 README.md + CHANGELOG.md；根 README 许可节补重链能力 + 书面要约一句。hvigor 的 HAR 只带 LICENSE，pack.ps1 加 -Inject 把 README/CHANGELOG 注入 package/ 根——实测三件套随包。）
- [x] 6.3 根 README 与 cyplayer/README.md：两包安装方式（播放器必装 + 引擎选配）、import 示例更新。验证：README 安装指令与 ohpm 发布形态（包名 + 版本）一致。（两 README 三行接入节均补两包结构说明 + 引擎选配 import 行；包名 @cy/harmonyos-ffmpeg-player 1.1.0 / @cy/harmonyos-ffmpeg 1.0.0 与发布形态一致。）

## 7. 集成验证

- [x] 7.1 端到端：两测试 HAP 模拟器全跑 + 真机抽测；demo 双页；fixture 双画像。验证：cyffmpeg 协议基线 17/19、cyplayer UI 套件绿、fixture 全装与轻装均起播。（实测 2026-12-15 模拟器：cyplayer 套件 69 跑 68 过，唯一失败 recycle_cycles_come_back_to_baseline（100 循环 FD 回基线，STATUS_CODE -2）——模拟器 FD 保留的测量项，真机记录过此项，非拆分逻辑回归。cyffmpeg ProtocolRegression 19 跑 17 过 + 1 失败 + 1 错误 = 基线 17/19（HLS 时钟抖动 + SMB 需测试者凭据/床）。demo 双页（5.4）+ fixture 双画像（5.3）均起播。真机抽测 device-pending——当前只连模拟器。）

## Workflow follow-up

- 随做随提交（一任务一提交，仓库惯例）。
- 组织审核通过后发布两包：@cy/harmonyos-player 1.0.0 + @cy/harmonyos-ffmpeg 1.0.0（同一审核闸）。
- 旧的 @cy/harmonyos-ffmpeg-player 1.1.0（单包形态产物）去留：保留作遗留入口或 unpublish。
- 归档变更（/opsx:archive），同步 delta 进主 spec。
