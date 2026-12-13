# Spec Delta

## MODIFIED Requirements

### Requirement: 交叉编译链
FFmpeg（7.1.5，LGPL 配置，不含 x264）、libsmb2、sonic、mbedtls、libxml2（DASH 解封装）、libssh（SFTP）SHALL 经 OHOS NDK 交叉编译并静态链入交付的 `.so`；构建 SHALL 脚本化可复现，无手工步骤。

#### Scenario: 干净环境一键构建
- **WHEN** 在干净环境执行构建脚本
- **THEN** 产出全部目标 abi 的 `.so` 与 HAR，无需人工干预

### Requirement: 许可证统一
交付包 SHALL 统一采用 MIT 许可证（清算源项目 MIT/LGPL 文件头不一致问题）；随包附第三方组件（FFmpeg **LGPL-3.0-or-later**、libsmb2 **LGPL-2.1-or-later**、sonic **Apache-2.0**、mbedtls **Apache-2.0**、libxml2 **MIT**、libssh **LGPL-2.1**——逐项按 D12 读 LICENSE/COPYING 实测，不靠 GitHub 的 spdx 字段；新增两件按各自 LICENSE 原文核）许可证清单，纯解码使用不引入 GPL 组件。

#### Scenario: 许可证清单随包
- **WHEN** 检视发布包内容
- **THEN** 含统一 LICENSE 文件与第三方许可证清单，无相互矛盾的声明

## ADDED Requirements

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
