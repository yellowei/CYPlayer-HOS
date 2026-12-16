# kernel-selection Specification

## Purpose

定义播放器如何拿到并选择内核：引擎包加载时自注册 FFmpeg 内核，播放器包持有注册表与决议规则（已注册则 FFmpeg 默认，否则系统内核），引擎透传面可不经组装组件独立消费。

## Requirements

### Requirement: 内核自注册
引擎包 SHALL 在模块加载时把 FFmpeg 内核工厂注册进播放器包的内核注册表；注册表 API SHALL 由播放器包导出，引擎包 SHALL 单向依赖播放器包（取注册 API 与接口词汇）。

#### Scenario: 引擎装毕即注册
- **WHEN** 消费方安装播放器包与引擎包两包，且引擎模块被加载（import）
- **THEN** 注册表中存在 FFmpeg 内核工厂，PlayerView 的决议结果为 FFmpeg 内核

#### Scenario: 引擎未加载时决议回落
- **WHEN** 消费方只安装播放器包，或引擎已安装但从未被加载
- **THEN** 注册表为空，决议回落到系统内核

### Requirement: 内核决议与默认
播放器组件 SHALL 决议其驱动的内核：默认 = 已注册则 FFmpeg 内核，否则系统内核；调用方显式指定的内核 SHALL 优先于默认；指定未注册的内核 SHALL 给出可区分的报错，而非静默降级。

#### Scenario: 引擎在位时 FFmpeg 默认
- **WHEN** 消费方安装引擎（已注册）并放置 PlayerView 且未指定内核
- **THEN** 播放走 FFmpeg 内核，RTMP/SMB 等协议直接可用

#### Scenario: 引擎缺席时系统回落
- **WHEN** 消费方只安装播放器包并放置 PlayerView
- **THEN** 播放走系统内核，本地/HTTP(S)/HLS 片源正常起播

#### Scenario: 指定未注册内核报错
- **WHEN** 调用方指定 FFmpeg 内核而引擎未注册
- **THEN** 报出可区分的「内核未注册」类错误，而非静默回落系统内核

### Requirement: 引擎透传面独立消费
引擎包 SHALL 导出 native 透传面（片源探测、SMB 探测、截图、播放状态、字幕事件、版本报告等）作为稳定公共 API；消费方 SHALL 能不经组装组件直接使用（自定义 UI 路径）。

#### Scenario: 探测直用
- **WHEN** 消费方安装两包后直接调用引擎包的片源探测接口
- **THEN** 返回流信息，不经 PlayerView

#### Scenario: 截图直用
- **WHEN** 消费方（自定义 UI）自行驱动播放并调用引擎包的截图接口
- **THEN** 返回当前帧图像数据