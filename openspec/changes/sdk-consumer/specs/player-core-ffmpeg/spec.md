# Spec Delta

## MODIFIED Requirements

### Requirement: 硬解开关
FFmpeg 内核默认 SHALL 使用软解；调用方开启硬解后，对 h264 与 h265 片源，在系统硬件解码器提供应用可寻址缓冲时 SHALL 使用硬解；不提供时 SHALL 自动回退软解、不中断播放，并上报一次回退事件。

#### Scenario: 硬解 h264
- **WHEN** 开启硬解并播放 h264 片源，且设备的硬解路径提供应用可寻址缓冲
- **THEN** 解码经由系统硬件解码器完成，渲染结果与软解一致

#### Scenario: 硬解不可用回退
- **WHEN** 开启硬解但硬件解码器初始化失败，或其缓冲不可应用寻址
- **THEN** 系统回退软解继续播放，并上报一次回退事件

## ADDED Requirements

### Requirement: 编解码与容器覆盖
默认交付 SHALL 包含 FFmpeg 全量解封装与解码能力，不按白名单裁剪。H.264、H.265、AV1、VP9、VC-1、ProRes 视频与 AAC、FLAC、MP3、Opus、Vorbis、AC-3、DTS、TrueHD、APE 音频 SHALL 可直接解码。实际支持的解码器、解封装器与协议清单 SHALL 以产物实测为准写入集成文档，不支持项一并列明。

#### Scenario: AV1 片源播放
- **WHEN** 播放 AV1 编码片源
- **THEN** 正常起播并输出画面，调用方无需额外配置或换内核

#### Scenario: 非主流编码
- **WHEN** 播放 VC-1 或 APE 等非主流编码片源
- **THEN** 正常解码播放；解码器缺失时报可区分的错误，不得静默黑屏

#### Scenario: 4K 软解的实时性有数字
- **WHEN** 播放 4K AV1 或 4K H.265 片源
- **THEN** 实时性结论来自真机实测并记录在集成文档；达不到实时时由掉帧计数与硬解路径呈现，不表现为无记录的卡顿
