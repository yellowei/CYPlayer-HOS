# build-and-package Specification

## Purpose
定义构建链与交付形态：经 OHOS NDK 交叉编译 FFmpeg/libsmb2/sonic 并链入 HAR，经 ohpm 发布，demo 工程可在 API 26（HarmonyOS 26.0.0）及以上运行。

## Requirements

### Requirement: 交叉编译链
FFmpeg（7.1.5，LGPL 配置，不含 x264）、libsmb2、sonic、mbedtls SHALL 经 OHOS NDK 交叉编译并静态链入交付的 `.so`；构建 SHALL 脚本化可复现，无手工步骤。

#### Scenario: 干净环境一键构建
- **WHEN** 在干净环境执行构建脚本
- **THEN** 产出全部目标 abi 的 `.so` 与 HAR，无需人工干预

### Requirement: 版本兼容范围
交付包 SHALL 声明最低兼容 API 26（HarmonyOS 26.0.0）。低于该基线的设备不在范围内——原 API 20 下限因本机无对应 SDK 基线而下调，为已接受取舍。

#### Scenario: 基线运行
- **WHEN** demo 安装到 API 26（HarmonyOS 26.0.0）设备
- **THEN** 功能可用，无因 API 版本导致的降级

### Requirement: 交付形态
库 SHALL 以 HAR 形式经 ohpm 交付（对标源项目 CocoaPods），并附带可运行的 demo entry 模块演示两个内核与主要特性。

#### Scenario: demo 演示主路径
- **WHEN** 运行 demo 工程
- **THEN** 可分别进入系统内核与 FFmpeg 内核页面，播放本地与远程片源

### Requirement: 许可证统一
交付包 SHALL 统一采用 MIT 许可证（清算源项目 MIT/LGPL 文件头不一致问题）；随包附第三方组件（FFmpeg **LGPL-3.0-or-later**、libsmb2 **LGPL-2.1-or-later**、sonic **Apache-2.0**、mbedtls **Apache-2.0**——逐项按 D12 读 LICENSE/COPYING 实测，不靠 GitHub 的 spdx 字段）许可证清单，纯解码使用不引入 GPL 组件。

#### Scenario: 许可证清单随包
- **WHEN** 检视发布包内容
- **THEN** 含统一 LICENSE 文件与第三方许可证清单，无相互矛盾的声明
