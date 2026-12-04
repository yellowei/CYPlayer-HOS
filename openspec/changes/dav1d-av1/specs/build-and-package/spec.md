# Spec Delta

## MODIFIED Requirements

### Requirement: 交叉编译链

FFmpeg（7.1.5，LGPL 配置，不含 x264）、libsmb2、sonic、mbedtls、dav1d SHALL 经 OHOS NDK 交叉编译并静态链入交付的 `.so`；构建 SHALL 脚本化可复现，无手工步骤。

#### Scenario: 干净环境一键构建

- **WHEN** 在干净环境执行构建脚本
- **THEN** 产出全部目标 abi 的 `.so` 与 HAR，无需人工干预

#### Scenario: 构建机缺 dav1d 的构建工具

- **WHEN** 构建机没有 meson 或 ninja
- **THEN** 构建脚本在编译开始前失败并打印缺失的工具与安装方式，SHALL NOT 静默产出一个不含 AV1 软解的包

### Requirement: 许可证统一

交付包 SHALL 统一采用 MIT 许可证（清算源项目 MIT/LGPL 文件头不一致问题）；随包附第三方组件（FFmpeg **LGPL-3.0-or-later**、libsmb2 **LGPL-2.1-or-later**、sonic **Apache-2.0**、mbedtls **Apache-2.0**、dav1d **BSD-2-Clause**——逐项按 D12 读 LICENSE/COPYING 实测，不靠 GitHub 的 spdx 字段）许可证清单，纯解码使用不引入 GPL 组件。

#### Scenario: 许可证清单随包

- **WHEN** 检视发布包内容
- **THEN** 含统一 LICENSE 文件与第三方许可证清单，无相互矛盾的声明
