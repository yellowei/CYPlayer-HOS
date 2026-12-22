# Design

## Context

动机见 proposal.md - Why。约束现状：

- UI 层全部在 `cyplayer` HAR 内，组件读 `resolveUi()` 出的 `UiStyle`；图标目前是 `UiStyle.icon*` 字符串字形，经 `Text()` 渲染。设置键走 PlayerCore 的 D8 机制（`isUiKey` 路由，全局默认 → 实例单向传播），四个 switch 站点在 `UiSettings.ets`（`UI_KEYS` / `uiDefault` / `setUiDefault` / `resolveUi`）。
- `ControlPanel` 底部目前是单行混排（播放键 + 时间 + 进度条 + 快捷 chips + 全屏同排）；顶栏单行标题；投屏 📶 与截图 ◉ 是硬编码字形。
- `MenuPanel` 已有 `MenuLayout`（tabs/chips/grid/rows）与 `openAt`，但无弹层 chrome；`PlayerView` 中它是 **Stack 居中卡片**（代码注释明示 bottom-sheet 摆位是后续项），无遮罩、无进出动效，靠 `Visibility` 切换。
- `GestureLayer` 反馈已有形态（seek pill / 音量亮度条 / flashSide / boost 旗标 / toast），但方向图形是 ⏪⏩ emoji 文本。
- ArkUI 限制（项目已实测的教训沿用）：`Image.fillColor()` 只替换 SVG 的 `fill`，不染 `stroke`；覆盖层必须 `HitTestMode.None/Transparent` 否则吃点击；`@Prop` 才会把父组件重渲染传到子组件；ArkTS 禁结构化类型，接口逐字段拷贝。

## Goals / Non-Goals

**Goals:**

- 出厂图标全部矢量化、可随主题染色，且保留"非空字符串 = 字形定制"的旧契约。
- 控制面板 / 菜单弹层 / 手势反馈的呈现细节对齐设计稿。
- 纯逻辑（键解析、显隐、布局）留在可 ohosTest 直测的模型层，组件只做薄渲染——沿用现有分层。

**Non-Goals:**

- 不动手势识别、内核、播放状态机与任何 native 代码。
- 不新增运行时第三方依赖；不做图标在线下载/动态换肤包。
- 不实现投屏/下一集的业务机制（仍只提供入口 + 宿主回调）。
- 不做 md+ 侧边面板形态的重新设计（沿用 `layout.menuSidePanel` 现有分支，仅 sm 底部弹层加 chrome 与动效）。

## Decisions

### D1 图标源：Lucide（ISC），离线 stroke→fill 转换后静态打包

设计稿 SVG 即 Lucide/Feather 风格描边，取 Lucide 逐一对应（chevron-left、play、pause、rotate-ccw、maximize、lock、lock-open、eye、more-vertical、cast、camera、sun、volume-2、rewind、fast-forward、skip-forward、x、check）。转换用 Inkscape CLI（`--actions="select-all;object-stroke-to-path;export-filename:..."`）或等效工具把 stroke 转成 fill 轮廓，产物为纯 `<path fill>` SVG（禁用 mask/filter/clipPath，保证 `fillColor` 可染）。产物提交进 `cyplayer/src/main/resources/base/media/`，命名前缀 `ic_cy_` 防与宿主资源名冲突；ISC 版权声明放 `cyplayer/LICENSE-ICONS`（随 HAR 分发）。

替代方案：Material Symbols 填充式（零转换但风格偏离设计稿，弃）；iconfont TTF（`Text` 可染色但引入字体资产与码点维护成本，且字形定制契约会混淆，弃）。

### D2 图标解析约定：空串 = 内置 SVG，非空 = 字形文本

`UiStyle.icon*` 默认值全部改 `''`。渲染侧新增一个共享 `@Builder`/组件 `StyleIcon`（放 `UiSettings.ets` 旁的新文件 `StyleIcon.ets`）：入参 = 键值字符串 + 内置资源 + 尺寸 + 颜色；`value === ''` 走 `Image($r('app.media.ic_cy_*')).fillColor(color)`，否则走 `Text(value)`（旧路径原样）。键→资源映射表文件级常量。这样九个旧键 + 两个新键共用一条解析规则，`settings-api` 的"图标定制生效"场景不变。

新增 `iconCast` / `iconScreenshot` 走既有四站点 + `isUiKey` 路由，D8 机制零改动。默认值从字形变空串是唯一的可观察默认值变化，在 README/设置文档标注。

### D3 ControlPanel：两行底部 + 双行标题 + 可选下一集

- 顶栏：`title` 下加可选 `subtitle: string = ''`，非空才渲染第二行（11fp、次要色）。
- 底部拆两行：进度行（左时间 + 进度条 + 右时间）；按钮行左组 = 播放/暂停 + 下一集（`callbacks.onNext?` 存在才渲染），右组 = `quickEntries` chips + 全屏。拖拽/预览/缓冲逻辑不动，只挪渲染位置。
- 圆形图标按钮统一 `backgroundColor('#52000000')`（设计稿 rgba(0,0,0,.32)）——组件级常量，不进设置键（避免键爆炸；主题键已覆盖强调/面板/胶囊）。
- 滑块：白色 `Circle` + `border` 强调色光晕（或 `shadow` 强调色），`dragging` 时 `.scale({x:1.35,y:1.35})`；`knobX` 逻辑不变。

### D4 MenuPanel chrome + PlayerView 摆位/遮罩/动效

- `MenuPanel` 内部顶部加 chrome：把手（42×4 圆角条）、头部（当前层级标题 + 关闭按钮 → `model.toggleOpen()`）、tabs 形态改胶囊样式（`borderRadius(999)` 胶囊、选中 `activeBg`+强调色文字）；容器顶部圆角 22。
- `PlayerView`：MenuPanel 外包一层底部对齐容器（sm：贴底全宽；md+ 沿用 `menuSidePanel` 右侧摆位），其下垫半透明遮罩 `#8C000000`，遮罩 `onClick → menu.toggleOpen()`，`HitTestMode` 默认（遮罩就该吃点击）；弹层进出用 `TransitionEffect.translate({y:'100%'}).combine(OPACITY)` + 遮罩 OPACITY，`if(this.menuOpen)` 挂载/卸载驱动（替换 `Visibility` 切换，注意 4.3 的 `@Prop` 教训——改为 if 挂载后 `onVisibleSync` 的初始同步仍保留）。
- 选集网格：`current === i` 项除 `activeBg` 外加右上角 6vp 强调色圆点角标。
- 打开菜单隐藏控制面板的既有互斥逻辑（onMore → panelModel.hide）不变；关闭菜单后 `panelModel.show()` 恢复（现状是等下一次点击，顺手补齐）。

### D5 GestureLayer 反馈图形

⏪/⏩ 文本改 `StyleIcon`（rewind/fast-forward）+ 步长文本；音量/亮度竖条顶部加 volume-2/sun 图标。反馈模型（feedbackKind/toast/flashSide）零改动，纯渲染替换；`feedbackColor` 仍是图标染色来源。

## Risks / Trade-offs

- [stroke→fill 转换保真度] → 转换后逐枚与设计稿并排目检；线宽统一 2px 源文件；转换失败的个别图标手工用 fill 路径重绘（16 枚以内，成本可控）。
- [HAR 内 `$r` 资源在宿主侧解析异常] → 任务 1 先做真机 spike：HAR 资源 + `fillColor` 在 demo 与 har-consumer fixture 双端验证，再铺全量图标；若 `$r` 不通，回退 rawfile + `Image('resources/rawfile/...')` 方案（映射表集中一处，切换成本低）。
- [默认值改空串影响读取默认值的宿主] → 属文档化的行为变化；字形定制路径保留，宿主传旧字形即恢复旧观感；UiSettings.test 断言同步更新。
- [MenuPanel 从 Visibility 改 if 挂载引入的状态同步回归] → 保留 `onVisibleSync` 与 `openAt` 路径，MenuPanel.test / PanelSticky.test 全量回归；真机验证 openAt 直达 tab。
- [遮罩吃点击导致手势层失效] → 遮罩仅在 menuOpen 时挂载，关闭即卸载；沿用"覆盖层必须显式声明 HitTestMode"的既有教训。

## Migration Plan

单 HAR 内改动，无数据/协议迁移。合入顺序：图标资产与解析约定（任务 1-2）先行，组件渲染（任务 3-5）随后，最后全量 ohosTest + har-consumer 冒烟。回滚 = revert 变更提交；宿主侧无需改动（未定制图标的宿主自动获得新外观，定制过的宿主行为不变）。

## Open Questions

（无——资源加载路径的备选已在 D2/风险项内定好回退方案，不影响规格与任务拆分。）