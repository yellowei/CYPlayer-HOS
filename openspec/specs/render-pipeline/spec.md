# render-pipeline Specification

## Purpose
定义视频帧上屏管线的行为。两个内核共用的**只有渲染生命周期契约**（表面就绪/销毁/重建，即 design D10 的 bind/unbind）；YUV 主路径与 RGB 回退路径是 FFmpeg 主内核专属——系统内核不经 EGL/GLES，由系统媒体框架直接向同一块表面渲染。

## Requirements

### Requirement: YUV 主渲染路径
系统 SHALL 通过播放器视图绑定的原生表面渲染 YUV 视频帧；源项目经 OpenGL 渲染的帧格式在鸿蒙上 SHALL 走此主路径。本要求适用于 FFmpeg 主内核。

#### Scenario: YUV 片源走主路径
- **WHEN** 播放解码输出为 YUV 的片源
- **THEN** 帧经主渲染路径上屏，无逐帧拷贝到 UI 层的回退开销

### Requirement: RGB 回退渲染
当帧格式无法走主渲染路径时，系统 SHALL 回退为 RGB 帧经 UI 层图片组件显示，且回退发生时 SHALL 记录一次日志事件（对应源项目的 fallback 行为）。本要求适用于 FFmpeg 主内核。

#### Scenario: 回退可观察
- **WHEN** 解码输出非 YUV 格式帧
- **THEN** 画面经回退路径正常显示，且产生一条回退事件记录

### Requirement: 渲染生命周期
渲染管线 SHALL 跟随视图表面生命周期：表面就绪前不得开始上屏；表面销毁时 SHALL 停止上屏并可安全释放渲染资源；表面重建后 SHALL 能恢复渲染而无需重建播放器实例。本契约对两个内核同等生效。

#### Scenario: 表面未就绪不启动渲染
- **WHEN** 播放器视图尚未获得有效尺寸/表面就调用 play
- **THEN** 渲染在表面就绪后自动开始，播放不因此失败（区别于源项目"addSubview 后必须立刻给 frame 否则播放失败"的陷阱）

#### Scenario: 表面重建后恢复
- **WHEN** 播放中视图表面被销毁后重建（如列表回收）
- **THEN** 渲染在新表面上恢复，播放状态不丢失

### Requirement: 画面适配
系统 SHALL 提供至少三种画面适配模式：等比黑边（letterbox）、等比裁切填充、拉伸填充，且可在播放中切换。

#### Scenario: 播放中切换适配模式
- **WHEN** 播放中将适配从黑边切换为裁切填充
- **THEN** 画面立即按新模式呈现，无花屏或残留

### Requirement: 截图
系统 SHALL 支持对当前帧截图并返回图片数据，两种渲染路径下结果一致。

#### Scenario: 播放中截图
- **WHEN** 播放中调用截图
- **THEN** 返回与当前显示帧一致的图片数据
