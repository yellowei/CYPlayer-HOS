# protocol-support Specification

## Purpose
定义 FFmpeg 内核支持的输入协议面与 ffmpeg 命令行调用能力：网络协议、本地文件、SMB 共享（经 libsmb2 换件）以及命令行入口的并发安全契约。

## Requirements

### Requirement: 网络与本地协议
FFmpeg 内核 SHALL 支持本地文件、HTTP(S)、HLS、RTMP、RTSP 协议片源的播放。

#### Scenario: HLS 直播回放片源
- **WHEN** 播放 m3u8 片源
- **THEN** 正常起播、seek、暂停，行为与本地片源一致

#### Scenario: HTTPS 片源
- **WHEN** 播放 https 片源
- **THEN** TLS 建连成功正常播放，证书异常时报可区分错误

### Requirement: SMB 共享协议
FFmpeg 内核 SHALL 支持经 libsmb2 实现的 SMB2/3 协议片源，片源前缀 SHALL 为 `smbp://`（源项目为 libsmbclient 的 `smb://`，属 BREAKING 变更）。

#### Scenario: smbp 片源播放
- **WHEN** 播放 `smbp://host/share/file.mp4` 片源
- **THEN** 正常起播；使用旧 `smb://` 前缀时 SHALL 报"协议不支持"类错误并提示改用 `smbp://`

### Requirement: ffmpeg 命令行调用
系统 SHALL 暴露 ffmpeg 命令行式调用入口（等价于源项目 `ffmpeg_main(argc, argv)`），供截帧、转码等任务使用。

#### Scenario: 命令行截帧
- **WHEN** 以 ffmpeg 参数数组调用命令行入口截取指定时间点的一帧
- **THEN** 命令正常执行并产出文件，返回码为 0

### Requirement: 命令行调用并发安全
命令行入口与播放内核并发使用时，系统 SHALL 内部保证共享资源的互斥；调用方 SHALL 无需手动加锁（源项目要求调用方手动持有全局锁，属改进）。

#### Scenario: 播放中并发执行命令行任务
- **WHEN** 播放进行中并发调用命令行入口执行截帧
- **THEN** 两者均正常完成，无解码管线崩溃或数据竞争症状
