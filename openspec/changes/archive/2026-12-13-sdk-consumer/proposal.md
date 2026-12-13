# Proposal

## Why

`port-cyplayer-to-harmonyos` 已归档，9 个能力进了 `openspec/specs/`——但归档的是"移植完成"，不是"能被别人用"。第一个消费方是文件管理器 app 的播放器，它要的是：装上就能播（万能解码 + SMB/SFTP/FTP 网络盘）、不与它自己的 native 库打架、不用抄 150 行装配代码。现状三条都不成立：交付 `.so` 实测导出 **2808 个全局符号**（mbedtls 1002、psa 156、smb2 288、ff_* 1144）、包内跟着一个 `.so` 并不 NEED 的 `libc++_shared.so`、公共导出是开发史（探针 + 测试钩子 + 两套控制动词）、没有组装好的播放器组件、凭据只能塞进 URL。

更硬的一条来自归档前的真机跑（`docs/integration.md` 的 Device-run 节）：**列表回收后的续播时钟在真机上不成立**（回收后位置 0 µs，不续播）、**RSS 每轮线性涨 ~100–250 KB**、**硬件解码的可寻址缓冲在两台机器上都没跑通**。列表回滑续播正是文件管理器的主打场景——带着这三条出厂，装进去就是滚回来黑屏。

## What Changes

- **先清真机三笔账（M0，准入条件）**：回收续播时钟、RSS 线性增长、硬件数据通路。"清"指要么修好、要么按实测把 spec 改成平台条件化措辞（硬件缓冲一条属后者）。
- 分发自包含：链接期 `-Wl,--exclude-libs,ALL` 本地化静态库符号（2808 → 只剩 NAPI 入口）；打包不再带 STL 陪跑；LOAD 页对齐按目标设备核实并记录。
- 公共 API 收窄（**BREAKING**）：`prepare/play/stop` 与 `prepareOn/playOn/...` 合成一套；`CYPLAYER_SCAFFOLD`、7 个 spike 探针、`setForceFallback` 移出 `Index.ets`；修掉 `"native is single-instance until 2.8"` 这条过期文案。
- 新增组装式 `PlayerView`：XComponent + 控制面板 + 手势 + 菜单 + loading + 字幕 + surface 生命周期收进库。
- 协议面补全：`ftp://`（原生已在库内，只差承诺与验证）、`sftp://`（补 libssh）、DASH（补 libxml2）；`smbp`/`sftp`/`ftp` 支持 URL 外凭据注入，口令不进日志与错误串。
- 能力面成文：全量构建的 509 解码器 / 355 解封装器 / 39 协议写进集成文档；4K 软解实时性由真机数字说话（x264/x265 是编码器，不在范围）。
- 硬解面探测扩到 `av01`/`vp9`，按探测结果决定接线，探不到即回退软解。
- 新增消费方 fixture 工程：独立工程 `ohpm install` + 最小接入，证明"能用到别的项目"。
- 签名配置参数化：`build-profile.json5` 目前写死 macOS 绝对路径，本机构建 demo/fixture 会找不到证书。

## Capabilities

### New Capabilities
- `consumer-integration`: 第三方工程消费本 HAR 的契约——公共 API 面、组装式 `PlayerView`、消费方验证工程。

### Modified Capabilities
- `protocol-support`: 网络与本地协议扩到 FTP/DASH/SFTP（WebDAV 浏览与 NFS 明确出界）；新增协议凭据注入要求。
- `build-and-package`: 交叉编译链加 libxml2/libssh；新增分发自包含要求（符号本地化、无 C++ 运行时陪跑、页对齐）；许可证清单补两件。
- `player-core-ffmpeg`: 新增编解码与容器覆盖要求（全量交付、清单成文、4K 实时性有数字）；硬解开关改为平台条件化（可寻址缓冲不可用时回退并上报）。

## Impact

- 代码：`cyplayer/Index.ets`（导出面）、`PlayerCore.ets`（动词合并）、新增 `PlayerView.ets`、`decode_hw.c`（探测结果接线）、`avio_smbp.c` + `demux.c`（凭据注入）。
- 构建：`third_party/build/`（新增 libxml2、libssh 两条链）、`CMakeLists.txt`（`--exclude-libs,ALL`）、`build-profile.json5`（签名参数化/不含绝对路径）、HAR 打包内容。
- 依赖：新增 libxml2（MIT）、libssh（LGPL-2.1）——与 D12 的 LGPL 配置相容，不引入 GPL。
- 交付物：HAR + demo + 新增独立消费方 fixture 工程。
- 首批需重跑的验证：ohosTest 全套、协议回归、真机三笔账、fixture 干净环境构建。
