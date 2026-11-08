# player-core-system Specification

## Purpose
定义系统播放器内核（对标源项目 AVPlayer 路径）的行为：它是 FFmpeg 主内核的**受限子集**——控制动词与主内核同名同形，UI 层与每实例设置 API 共用，但能力不对等、不承诺互换。能力边界（系统框架够不着的协议）是本能力的核心内容，不是边缘情况。

## Requirements

### Requirement: 统一控制动词（形状一致，能力不对等）
系统播放器内核 SHALL 暴露与 FFmpeg 内核同名同形的控制接口（prepare/play/pause/seek/stop/倍速/状态回调），使调用方无需为两个内核各写一套适配；系统内核 SHALL 被视为 FFmpeg 内核的子集，本能力 SHALL NOT 承诺业务代码可无差别互换两内核。

#### Scenario: 控制动词形状一致
- **WHEN** 同一段业务代码分别绑定两内核播放同一本地片源
- **THEN** 控制调用与状态回调的形状一致，无需分叉适配代码

#### Scenario: 切换是显式决策且能力可见
- **WHEN** 业务代码从 FFmpeg 内核切到系统内核
- **THEN** 系统内核不支持的能力项按降级规则隐藏或禁用，不静默失效

### Requirement: 协议边界（两内核的分界线）
系统播放器内核 SHALL 支持系统媒体框架可达的片源类型（本地文件、HTTP(S)、HLS）；对系统框架不支持的协议（RTMP、RTSP、smbp），SHALL 在 prepare 阶段返回明确的可区分错误，而非静默失败。这条边界 SHALL 写进面向集成方的文档、SHALL NOT 被适配层抹平——需要这些协议的业务 SHALL 用 FFmpeg 内核。

#### Scenario: 不支持协议明确报错
- **WHEN** 用系统内核 prepare 一个 RTSP 片源
- **THEN** prepare 返回"协议不支持"类错误，实例回到 idle 可继续使用

### Requirement: 共享 UI 与设置
系统播放器内核 SHALL 复用与 FFmpeg 内核相同的 UI 层与每实例设置 API（见 ui-layer、settings-api），面板中不可用项（如内核不支持的清晰度选择）SHALL 自动隐藏或禁用。

#### Scenario: 面板项按内核能力降级
- **WHEN** 系统内核实例的清晰度选择无可用档位
- **THEN** 更多设置面板中清晰度入口隐藏或禁用，其余项正常
