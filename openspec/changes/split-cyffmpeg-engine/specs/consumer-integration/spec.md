# Spec Delta

## MODIFIED Requirements

### Requirement: 公共 API 面
两 HAR 合计 SHALL 导出且仅导出一套稳定的公共 API：播放器包导出组装组件、状态机、系统内核与内核注册表；引擎包导出 FFmpeg 内核与 native 透传面；播放控制 SHALL 仍只有一套动词（同名同形，由各内核提供）；探针、测试钩子与脚手架常量 SHALL NOT 出现在任一包的公共导出中；面向消费方的错误信息 SHALL 与当前实现一致。

#### Scenario: 导出面与文档一致
- **WHEN** 检视两个公共入口文件的导出清单
- **THEN** 与集成文档列出的公共 API 逐项一致，无测试钩子、无探针、无脚手架常量

#### Scenario: 单一控制动词
- **WHEN** 在列表场景创建第二个播放器实例并调用播放控制
- **THEN** 所有实例走同一套动词且行为一致，不出现"另一实例占用原生"类拒绝

### Requirement: 消费方验证工程
仓库 SHALL 提供一个独立于 demo 与测试模块的消费方工程：仅通过 ohpm 安装两个 HAR、以最小代码接入，并可在干净环境一键完成安装与构建，覆盖两种安装画像——全装（FFmpeg 内核）与只装播放器（系统内核）。

#### Scenario: 干净环境接入
- **WHEN** 在干净环境对该工程的全装画像执行安装与构建
- **THEN** 构建通过并可起播一条本地片源与一条网络片源

#### Scenario: 只装播放器画像构建
- **WHEN** 在干净环境对该工程的只装播放器画像（仅声明播放器包依赖）执行安装与构建
- **THEN** 构建通过，且一条本地片源可经系统内核起播

## ADDED Requirements

### Requirement: 安装拓扑与内核可得性
库 SHALL 以两个 ohpm 包交付：播放器包（必装——UI、状态机、系统内核、内核注册表）与引擎包（选配——FFmpeg 内核与透传面）。只装播放器包的消费方 SHALL 得到系统内核画像的播放器（本地/HTTP(S)/HLS）；两包都装的消费方 SHALL 默认得到 FFmpeg 内核（全协议面）。引擎包 SHALL 依赖播放器包（装引擎必然带上播放器）。

#### Scenario: 全装
- **WHEN** 消费方安装播放器包与引擎包，且引擎模块被加载
- **THEN** PlayerView 默认驱动 FFmpeg 内核，RTMP/SMB 等协议直接可用

#### Scenario: 只装播放器
- **WHEN** 消费方只安装播放器包
- **THEN** PlayerView 驱动系统内核，本地/HTTP(S)/HLS 片源正常起播，FFmpeg 独有协议面不可用而非崩溃
