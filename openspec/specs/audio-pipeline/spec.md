# audio-pipeline Specification

## Purpose
定义音频管线的行为：音频解码播放、倍速不变调处理、音画同步与音量控制，仅保留单条音频路径（源项目的 OpenAL 双路径合并）。

## Requirements

### Requirement: 音频播放
系统 SHALL 播放 FFmpeg 可解码的常见音频编码（AAC、MP3 等）的音频轨，支持播放、暂停、seek 后继续。

#### Scenario: 有声片源正常出声
- **WHEN** 播放含 AAC 音轨的片源
- **THEN** 声音连续无爆音，seek 后音频跟随新位置

### Requirement: 倍速不变调
倍速播放时系统 SHALL 对音频施加变速不变调处理，音调 SHALL 不随倍速改变；纯音频无音轨的片源 SHALL 仅调整视频节奏。

#### Scenario: 2x 倍速音调不变
- **WHEN** 以 2x 倍速播放含音轨片源
- **THEN** 语音音调与 1x 一致，仅节奏加快

### Requirement: 音画同步
正常倍速播放时音画偏移 SHALL 不超过 100ms；倍速与动态降帧期间 SHALL 维持同步不漂移。

#### Scenario: 长时间播放不漂移
- **WHEN** 以 1.5x 倍速连续播放 10 分钟
- **THEN** 音画偏移始终不超过 100ms

### Requirement: 音量与静音
系统 SHALL 提供实例级音量（0–1）与静音开关，行为与系统音量联动互不冲突。

#### Scenario: 静音开关
- **WHEN** 播放中开启静音
- **THEN** 该实例无声，其他应用声音不受影响

### Requirement: 音轨选择
对多音轨片源，系统 SHALL 提供音轨枚举与切换能力，切换 SHALL 在播放中即时生效。

#### Scenario: 播放中切换音轨
- **WHEN** 播放中从音轨 0 切换到音轨 1
- **THEN** 声音立即来自新音轨，画面不中断
