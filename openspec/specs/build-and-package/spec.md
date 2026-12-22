# build-and-package Specification

## Purpose
定义构建链与交付形态：经 OHOS NDK 交叉编译 FFmpeg/libsmb2/sonic 并链入 HAR，经 ohpm 发布，demo 工程可在 API 26（HarmonyOS 26.0.0）及以上运行。

## Requirements

### Requirement: 交叉编译链
FFmpeg（7.1.5，LGPL 配置，不含 x264）、libsmb2、sonic、mbedtls、libxml2（DASH 解封装）、libssh（SFTP）、dav1d SHALL 经 OHOS NDK 交叉编译并静态链入交付的 `.so`；构建 SHALL 脚本化可复现，无手工步骤。

#### Scenario: 干净环境一键构建
- **WHEN** 在干净环境执行构建脚本
- **THEN** 产出全部目标 abi 的 `.so` 与 HAR，无需人工干预

#### Scenario: 构建机缺 dav1d 的构建工具
- **WHEN** 构建机没有 meson 或 ninja
- **THEN** 构建脚本在编译开始前失败并打印缺失的工具与安装方式，SHALL NOT 静默产出一个不含 AV1 软解的包

### Requirement: 版本兼容范围
交付包 SHALL 声明最低兼容 API 26（HarmonyOS 26.0.0）。低于该基线的设备不在范围内——原 API 20 下限因本机无对应 SDK 基线而下调，为已接受取舍。

#### Scenario: 基线运行
- **WHEN** demo 安装到 API 26（HarmonyOS 26.0.0）设备
- **THEN** 功能可用，无因 API 版本导致的降级

### Requirement: 交付形态
库 SHALL 以两个 HAR 经 ohpm 交付（对标源项目 CocoaPods）：播放器包（纯 ArkTS——UI、状态机、系统内核、内核注册表）与引擎包（FFmpeg 引擎——`.so`、native 源码、第三方许可证账本；分发包裁剪为 arm64-v8a 单 ABI，x86_64 留在仓库调试构建）。两包各含 MIT LICENSE；demo entry 模块 SHALL 依赖两模块，演示两个内核与主要特性。

#### Scenario: demo 演示主路径
- **WHEN** 运行 demo 工程
- **THEN** 可分别进入系统内核与 FFmpeg 内核页面，播放本地与远程片源

#### Scenario: 引擎包装引擎与账本
- **WHEN** 检视引擎包内容
- **THEN** 含 arm64-v8a 单 ABI `.so`、native 源码与第三方许可证账本（FFmpeg/libsmb2/sonic/mbedtls/zlib 等）；播放器包为纯 ArkTS，不含 `.so`

### Requirement: 许可证统一
交付包 SHALL 统一采用 MIT 许可证（清算源项目 MIT/LGPL 文件头不一致问题）；随包附第三方组件（FFmpeg **LGPL-3.0-or-later**、libsmb2 **LGPL-2.1-or-later**、sonic **Apache-2.0**、mbedtls **Apache-2.0**、dav1d **BSD-2-Clause**、libxml2 **MIT**、libssh **LGPL-2.1**——逐项按 D12 读 LICENSE/COPYING 实测，不靠 GitHub 的 spdx 字段；新增组件按各自 LICENSE 原文核）许可证清单，纯解码使用不引入 GPL 组件。

#### Scenario: 许可证清单随包
- **WHEN** 检视发布包内容
- **THEN** 含统一 LICENSE 文件与第三方许可证清单，无相互矛盾的声明

### Requirement: 分发自包含
交付的 `.so` SHALL 自包含：除 NAPI 入口外 SHALL NOT 导出全局符号（静态链入的第三方库符号 SHALL 本地化）；SHALL NOT 携带自身不依赖的 C++ 运行时库；SHALL 声明并记录 LOAD 段页对齐值。

#### Scenario: 宿主自带同名库不互撞
- **WHEN** 宿主应用自身也静态链入 mbedtls 或 FFmpeg 并加载本库
- **THEN** 两者符号互不覆盖，TLS 与解码行为各自正确

#### Scenario: 包内无多余运行时
- **WHEN** 解包检视 HAR 的 native 库目录
- **THEN** 只有本库 `.so` 与其真实依赖，不出现用不上的 C++ 运行时库

#### Scenario: 页对齐可核对
- **WHEN** 以 readelf 检视交付 `.so`
- **THEN** LOAD 段对齐值与目标设备页大小要求一致，该值记录在集成文档
