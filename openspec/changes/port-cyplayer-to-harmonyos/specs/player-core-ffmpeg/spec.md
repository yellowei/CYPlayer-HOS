# Spec Delta

## Purpose

定义自研 FFmpeg 解码内核（本库主打内核）的可观察行为：解封装/解码、播放状态机、动态帧率与动态内存控制、硬解开关和倍速播放，供上层 UI 与列表场景消费。

## ADDED Requirements

### Requirement: 播放状态机
系统 SHALL 为 FFmpeg 内核提供显式播放状态机，状态至少包括 idle、prepared、playing、paused、completed、error、stopped，且每次状态迁移 SHALL 通过回调通知调用方。

#### Scenario: 正常播放链路
- **WHEN** 调用方对有效片源依次执行 prepare、play
- **THEN** 状态依次迁移 idle → prepared → playing，且每次迁移都触发状态回调

#### Scenario: 暂停后恢复
- **WHEN** 播放中执行 pause，随后执行 play
- **THEN** 状态迁移为 paused，恢复后回到 playing，播放位置不重置

#### Scenario: 出错可上报
- **WHEN** 片源不可读或解码失败
- **THEN** 状态迁移为 error，回调携带可区分的错误信息，且实例可被重置后再次使用

### Requirement: 动态帧率控制
系统 SHALL 支持解码帧率上限配置，并 SHALL 在系统负载升高时按帧率上限策略丢帧、在负载回落时恢复，以适配不同性能设备。

#### Scenario: 负载升高时降帧
- **WHEN** 设备性能不足以维持当前帧率
- **THEN** 实际渲染帧率下降但播放不中断，音画同步维持

### Requirement: 动态缓冲窗口控制
系统 SHALL 支持缓冲时长窗口配置（下限/上限，单位**秒**；上限小于下限时 SHALL 取下限的 2 倍），窗口超限时 SHALL 收缩缓冲而非无限增长，防止低内存设备崩溃。源项目的"动态内存控制"由本窗口 + 帧率上限 + 解码并发度三者构成，SHALL NOT 引入独立的字节预算。

#### Scenario: 缓冲窗口超限收缩
- **WHEN** 缓冲时长达到配置上限
- **THEN** 系统丢弃非关键帧数据收缩缓冲，播放继续

#### Scenario: 弱网片源靠调大下限起效
- **WHEN** 播放音频帧延迟明显的片源并调大缓冲下限
- **THEN** 音频延迟消失，播放连续

### Requirement: 硬解开关
FFmpeg 内核默认 SHALL 使用软解；调用方开启硬解后，对 h264 与 h265 片源 SHALL 使用系统硬件解码器，硬解不可用时 SHALL 自动回退软解且不中断播放。

#### Scenario: 硬解 h264
- **WHEN** 开启硬解并播放 h264 片源
- **THEN** 解码经由系统硬件解码器完成，渲染结果与软解一致

#### Scenario: 硬解不可用回退
- **WHEN** 开启硬解但硬件解码器初始化失败
- **THEN** 系统回退软解继续播放，并上报一次回退事件

### Requirement: 倍速播放
系统 SHALL 支持 0.5x–2.0x 区间的播放倍速设置（对齐源项目实际可达区间：其档位为 {0.5, 0.75, 1.0, 1.25, 1.5, 2.0}，滑杆 min 0.5 / max 2.0），播放中可动态调整，区间内 SHALL 支持连续取值；音频轨存在时 SHALL 保持音调不变（见 audio-pipeline）。

#### Scenario: 播放中切换倍速
- **WHEN** 播放中把倍速从 1x 调整为 2x
- **THEN** 播放速度立即生效，音调不变，音画同步维持

### Requirement: 预览图生成
系统 SHALL 提供预览图生成开关；开启后 SHALL 能基于片源生成用于进度条悬停/拖动预览的帧图。

#### Scenario: 拖动进度显示预览
- **WHEN** 开关开启且用户在进度条上拖动
- **THEN** 控件上方显示对应时间点的预览图

### Requirement: 字幕轨
FFmpeg 内核 SHALL 支持字幕轨的枚举与切换，并 SHALL 提供 ASS/SSA 事件解析（含样式命令剥离）。源项目已实现解码与解析、缺显示端，本条 SHALL 补齐显示端；字幕 SHALL 在播放中即时上屏，seek 后 SHALL 与新位置对齐。

#### Scenario: 多字幕轨切换
- **WHEN** 播放含多条字幕轨的片源并切换字幕轨
- **THEN** 字幕立即来自新轨，画面不中断

#### Scenario: seek 后字幕对齐
- **WHEN** seek 到新位置
- **THEN** 显示的字幕与新位置对应，不残留旧字幕

### Requirement: 编解码与容器覆盖
默认交付 SHALL 包含 FFmpeg 全量解封装与解码能力，不按白名单裁剪（本次构建实测：**509 个解码器、355 个解封装器**）。H.264、H.265、AV1、VP9、VP8、MPEG-4、VC-1、ProRes、MPEG-2 视频与 AAC、FLAC、MP3、Opus、Vorbis、AC-3/E-AC-3、DTS、TrueHD、APE 音频 SHALL 可直接解码。实际清单 SHALL 以产物实测为准写入集成文档，已知缺口（DASH 解封装、SFTP 协议）SHALL 一并列明。x264/x265 属编码器，不在本库范围（引入即触发 GPL）。

#### Scenario: AV1 片源播放
- **WHEN** 播放 AV1 编码片源
- **THEN** 正常起播并输出画面，调用方无需额外配置或换内核

#### Scenario: 非主流编码
- **WHEN** 播放 VC-1 或 APE 等非主流编码片源
- **THEN** 正常解码播放；解码器缺失时报可区分的错误，不得静默黑屏

#### Scenario: 4K 软解的实时性有数字
- **WHEN** 播放 4K AV1 或 4K H.265 片源
- **THEN** 实时性结论来自真机实测并记录在集成文档；达不到实时时由掉帧计数与硬解路径呈现，SHALL NOT 表现为无记录的卡顿
