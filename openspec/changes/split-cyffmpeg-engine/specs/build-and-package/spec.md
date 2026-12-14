# Spec Delta

## MODIFIED Requirements

### Requirement: 交付形态
库 SHALL 以两个 HAR 经 ohpm 交付（对标源项目 CocoaPods）：播放器包（纯 ArkTS——UI、状态机、系统内核、内核注册表）与引擎包（FFmpeg 引擎——`.so`、native 源码、第三方许可证账本；分发包裁剪为 arm64-v8a 单 ABI，x86_64 留在仓库调试构建）。两包各含 MIT LICENSE；demo entry 模块 SHALL 依赖两模块，演示两个内核与主要特性。

#### Scenario: demo 演示主路径
- **WHEN** 运行 demo 工程
- **THEN** 可分别进入系统内核与 FFmpeg 内核页面，播放本地与远程片源

#### Scenario: 引擎包装引擎与账本
- **WHEN** 检视引擎包内容
- **THEN** 含 arm64-v8a 单 ABI `.so`、native 源码与第三方许可证账本（FFmpeg/libsmb2/sonic/mbedtls/zlib 等）；播放器包为纯 ArkTS，不含 `.so`
