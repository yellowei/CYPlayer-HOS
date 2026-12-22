# Proposal

## Why

设计稿（移动端播放器UI.html）的交互行为已由 player-ui-design 与 refine-player-ux 两个变更落地，但出厂外观仍是 Unicode 字符/emoji 字形图标（‹ ▶ ⏸ 🔒 📶 ◉ ⏪），跨设备渲染不一致、无法随主题染色，且与控制层/弹层的若干视觉细节（双行标题、底部两行布局、滑块光晕、弹层头部与动效）仍与设计稿有差距。本变更把"最后一层视觉"补齐：引入免费开源矢量图标体系并完成呈现细节打磨。

## What Changes

- 内置开源图标集：取自 Lucide（ISC 许可，与设计稿描边风格一致），离线转换为 fill 路径 SVG 后作为 HAR 资源打包；所有图标经 `Image().fillColor()` 随主题染色（强调色/白色）。
- 图标定制兼容约定：`icon*` 设置键默认值改为空串（= 内置 SVG）；宿主传非空字符串仍按字形文本渲染（保留现有定制行为，非破坏）。默认值从字形字符变为空串属可观察行为变化，但出厂外观升级为矢量图标。
- 新增 `iconCast`（投屏）与 `iconScreenshot`（截图）设置键，替换面板中硬编码的 📶 与 ◉。
- 控制面板呈现细节：顶栏双行标题（主标题 + 副标题）、圆形半透明按钮底、底部改两行布局（进度行 / 按钮行：左组播放暂停 + 下一集，右组快捷入口 + 全屏）、新增下一集入口（宿主提供回调时显示）、进度滑块白点 + 强调色光晕 + 拖拽放大。
- 菜单弹层呈现细节：顶部拖拽把手、标题 + 关闭按钮头部、胶囊式标签页、顶部圆角、上滑进入/下滑退出动效与半透明遮罩、选集网格"正在播放"角标。
- 手势反馈图形化：区域双击提示（⏪/⏩ 文本）、亮度/音量指示中的图形改用内置图标。

## Capabilities

### New Capabilities

（无）

### Modified Capabilities

- `ui-layer`：控制面板要求补充双行标题、两行底部布局、下一集入口、滑块拖拽视觉；更多设置面板要求补充弹层头部（把手/标题/关闭）、胶囊标签页与进出动效、选集网格播放角标；加载与提示要求补充反馈图形使用内置图标。
- `settings-api`：可定制项要求补充图标键的"空串 = 内置矢量图标、非空 = 字形文本"解析约定，新增投屏/截图图标键。

## Impact

- 代码：`cyplayer/src/main/ets/ControlPanel.ets`、`MenuPanel.ets`、`GestureLayer.ets`、`UiSettings.ets`、`PlayerView.ets`（弹层遮罩/动效挂载点）；新增 `cyplayer/src/main/resources/base/media/` 图标 SVG 资源与许可声明文件。
- API：`ControlPanel` 新增 subtitle、onNext 可选入参；`UiStyle`/`UI_KEYS` 增加 iconCast/iconScreenshot；`icon*` 默认值语义变化（默认空串）。
- 依赖：不新增运行时依赖；图标为一次性离线转换后静态打包（Lucide ISC 版权声明随 HAR 分发）。
- 测试：UiSettings.test（默认值/解析约定）、ControlPanel.test、MenuPanel.test、GestureLayer.test 相应扩展；现有手势/内核规格不动。