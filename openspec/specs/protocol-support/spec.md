# protocol-support Specification

## Purpose
定义 FFmpeg 内核支持的输入协议面与 ffmpeg 命令行调用能力：网络协议、本地文件、SMB 共享（经 libsmb2 换件）以及命令行入口的并发安全契约。

## Requirements

### Requirement: 网络与本地协议
FFmpeg 内核 SHALL 支持本地文件、HTTP(S)、HLS、DASH、RTMP、RTSP、FTP、SFTP 协议片源的播放。DASH 解封装 SHALL 经 libxml2 实现，SFTP SHALL 经 libssh 实现，二者与既有组件同为静态链入。WebDAV 的目录浏览与 NFS 不在本能力范围（WebDAV 片源经 `http(s)` 直接可播）。

#### Scenario: HLS 直播回放片源
- **WHEN** 播放 m3u8 片源
- **THEN** 正常起播、seek、暂停，行为与本地片源一致

#### Scenario: HTTPS 片源
- **WHEN** 播放 https 片源
- **THEN** TLS 建连成功正常播放，证书异常时报可区分错误

#### Scenario: FTP 片源
- **WHEN** 播放 `ftp://[user:pass@]host/path/file.mp4` 片源
- **THEN** 正常起播；认证失败与网络不可达报出可区分的错误

#### Scenario: SFTP 片源
- **WHEN** 播放 `sftp://[user:pass@]host/path/file.mp4` 片源
- **THEN** 正常起播；主机密钥校验失败与认证失败报出可区分的错误

#### Scenario: DASH 片源
- **WHEN** 播放 mpd 清单片源
- **THEN** 按清单起播，播放位置与时长报告正确；自适应码率切换不在本能力范围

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

### Requirement: 协议凭据注入
对 `smbp`、`sftp`、`ftp` 片源，系统 SHALL 支持在 URL 之外注入凭据（用户、口令、域）。URL 内嵌凭据的既有写法 SHALL 继续可用，但调用方 SHALL NOT 被迫把口令拼进 URL 字符串。

#### Scenario: 凭据不进 URL
- **WHEN** 以凭据注入方式建立 smbp、sftp 或 ftp 连接并播放片源
- **THEN** 正常起播，且错误信息、日志与界面展示中不出现口令明文

#### Scenario: URL 内嵌写法仍可用
- **WHEN** 以 URL 内嵌凭据的旧写法播放 smbp 片源
- **THEN** 行为与注入方式一致，正常起播
