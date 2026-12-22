# Spec Delta

## ADDED Requirements

### Requirement: AV1 软解码

FFmpeg 内核 SHALL 通过软件解码器解码 AV1（av01）片源，与 H.264/H.265/VP9 走同一套状态机、缓冲窗口、动态帧率与错误上报；软解 SHALL NOT 依赖平台的 AV1 硬件解码能力。

#### Scenario: 播放在线 AV1 片源

- **WHEN** 调用方 prepare/play 一个有效的 av01 片源
- **THEN** 状态迁移到 playing，帧计数持续增长，`frames_drawn` 在播放结束时与非 AV1 软解路径一样接近总帧数，且不出现 error

#### Scenario: 无 AV1 硬件的设备

- **WHEN** 设备不支持 AV1 硬件解码（或未开启硬解）
- **THEN** AV1 片源仍能解码播放，回退事件不因"没有解码器"而触发

#### Scenario: AV1 seek 与续播

- **WHEN** 在 AV1 播放中 seek，或回收实例后再次 play
- **THEN** 解码从目标位置继续，画面与位置一致，行为与其它软解编解码器相同

#### Scenario: 损坏的 AV1 片源

- **WHEN** av01 片源不可读或码流损坏
- **THEN** 状态迁移为 error 并携带可区分的错误信息，实例可 reset 后复用
