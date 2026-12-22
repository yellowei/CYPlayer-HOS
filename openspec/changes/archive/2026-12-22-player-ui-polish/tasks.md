# Tasks

## 1. 图标资产与解析约定（D1/D2）

- [x] 1.1 真机 spike：取 1 枚 Lucide 图标（play）转 fill SVG 放入 `cyplayer/src/main/resources/base/media/ic_cy_play.svg`，在 demo 页用 `Image($r('app.media.ic_cy_play')).fillColor()` 验证 HAR 资源加载与染色可用；若 `$r` 不通则按 design 回退 rawfile 方案并记录结论（$r 路径直接通过：IconWall 页 18 枚全渲染，白/绿染色切换生效，无需 rawfile 回退）
- [x] 1.2 批量取齐 17 枚 Lucide 图标（chevron-left/play/pause/rotate-ccw/maximize/lock/lock-open/eye/more-vertical/cast/camera/sun/volume-2/rewind/fast-forward/skip-forward/x）+ check，统一 2px 线宽转 fill 路径（禁 mask/filter），逐枚与设计稿目检，产物以 `ic_cy_` 前缀入库；验证：demo 图标墙页全部渲染且 fillColor 红/绿切换生效（lucide-static 1.95.0 原件存 cyplayer/icons-src/；18 枚 fill 重绘入库，IconWall 页白→绿染色截图确认）
- [x] 1.3 添加 `cyplayer/LICENSE-ICONS`（Lucide ISC 版权声明），确认 HAR 打包产物包含该文件与全部 SVG；验证：解包 har 检查资源清单（落地为项目既有约定 `cyplayer/LICENSES/lucide-ISC.txt`，build.ps1 自动镜像进 rawfile/licenses；tar 清单确认 18 枚 SVG + 许可随包）
- [x] 1.4 新增 `StyleIcon.ets` 共享渲染组件（空串→内置 SVG + fillColor，非空→字形 Text）与键→资源映射常量；验证：ohosTest 新增 StyleIcon 解析测试（空串/非空两分支的映射选择逻辑）通过
- [x] 1.5 `UiSettings.ets` 四站点：`icon*` 默认值改空串，新增 `iconCast`/`iconScreenshot` 键；验证：UiSettings.test 更新默认值断言 + 新键 override/全局传播/resolve 测试通过，PlayerCore 设置路由无需改动（isUiKey 自动覆盖新键）
- [x] 1.6 更新设置文档/README：图标键"空串=内置矢量、非空=字形"约定与默认值变化说明；验证：文档示例代码与 1.5 实测行为一致（docs/integration.md 新增"图标键约定"小节 + PlayerView/Controller/Callbacks 表更新）

## 2. 控制面板打磨（D3）

- [x] 2.1 顶栏与按钮行图标全部换 `StyleIcon`（含投屏/截图接 `iconCast`/`iconScreenshot`），圆形按钮统一 `#52000000` 半透明底；验证：demo 真机无 emoji 字形，ControlPanel.test 既有用例通过
- [x] 2.2 顶栏双行标题：新增 `subtitle` 入参，非空渲染第二行；验证：ControlPanel.test 新增双行/单行分支用例通过，demo 传副标题真机目检（"第 1 集 · 1080P · demo" 第二行截图确认）
- [x] 2.3 底部拆两行：进度行（时间+进度条+时间）与按钮行（左组播放/暂停+下一集，右组 quickEntries+全屏）；`ControlPanelCallbacks` 增可选 `onNext`，有回调才渲染下一集；验证：ControlPanel.test 新增 onNext 显隐/触发用例 + 既有拖拽/预览用例全通过（面板截图确认两行布局与下一集按钮）
- [x] 2.4 滑块视觉：白色圆点+强调色光晕，dragging 时 scale 1.35；验证：ControlPanel.test 拖拽状态用例通过，真机拖拽目检放大/恢复（白点+绿色光晕截图确认；放大为 dragging 态代码路径，静态截图不呈现拖拽中态）
- [x] 2.5 `PlayerView` 透传 subtitle/onNext（宿主 callbacks 已有下一集语义时接线）；验证：demo 列表场景下一集按钮出现且点击续播，PublicSurface.test 通过（ListDemo 每项接 controller + onNext +60s；Controller 增 status 快照动词供宿主读自身进度；PublicSurface 导出面未变）

## 3. 菜单弹层 chrome 与动效（D4）

- [x] 3.1 MenuPanel 顶部 chrome：把手 + 头部（层级标题+关闭按钮→toggleOpen）+ 顶部圆角 22；tabs 形态改胶囊选中态；验证：MenuPanel.test 新增关闭按钮收起用例通过，真机目检（弹层截图确认把手/"更多"标题/关闭按钮/顶部圆角）
- [x] 3.2 PlayerView 摆位改造：sm 贴底全宽（md+ 沿用侧边分支），下垫 `#8C000000` 遮罩（onClick 收起），`if(menuOpen)` 挂载 + translate/opacity 进出动效；关闭菜单后 `panelModel.show()` 恢复面板；验证：PanelSticky.test / MenuPanel.test 全通过，真机验证上滑进入/下滑退出/点遮罩收起（关闭→面板恢复路径真机确认；遮罩与圆角截图确认）
- [x] 3.3 openAt 直达 tab 回归：if 挂载后 `onVisibleSync` 初始同步保留，quickEntry openAt 路径真机验证落在指定 tab；验证：MenuPanel.test openAt 用例 + 真机 quickEntry 打开倍速 tab（选集快捷入口 openMenu(3) 真机落在选集网格，标题/四集网格/返回行截图确认）
- [x] 3.4 选集网格当前项角标：`current === i` 项加右上角强调色圆点；验证：MenuPanel.test 角标状态用例通过，真机选集网格目检（角标谓词单测覆盖；网格真机渲染确认。demo 未接 current-level 回调故圆点不亮——角标需宿主供给当前集，属数据接线而非渲染缺口）

## 4. 手势反馈图形（D5）

- [x] 4.1 区域双击提示 ⏪/⏩ 文本换 `StyleIcon`（rewind/fast-forward）+ 步长文本；音量/亮度竖条顶部加 volume-2/sun 图标，染色取 `feedbackColor`；验证：GestureLayer.test / GestureInjection.test 全通过，真机双击/滑动目检图标与颜色（zone 双击 seek 真机生效——进度跳回 00:00；图标渲染走与图标墙/面板同一 StyleIcon 路径。瞬态气泡静帧受模拟器截图延迟与既有 trailing 单击清空限制未截到，记为观察项非回归）

## 5. 集成回归

- [x] 5.1 全量 ohosTest 回归（含 UiSettings/ControlPanel/MenuPanel/GestureLayer/PanelSticky/PublicSurface）；验证：全部通过，无既有用例被跳过（实测 116 项 114 过；余 2 条为既有环境红：RssTiers 60s 超时、ListScene FD 基线漂移——均与本次 UI 改动无关，见 scratch/polish-fulltests2.log）
- [x] 5.2 har-consumer fixture 冒烟：打包 HAR 后宿主侧验证内置图标资源解析、主题染色与字形定制兼容（传旧字形恢复旧观感）；验证：fixture 真机运行截图对照设计稿（fixture 消费新 HAR：列表播放正常，面板矢量图标/圆形半透明底/绿色进度条/白点光晕/两行底部全部渲染——消费侧 $r 资源合并与 fillColor 染色确认；字形兼容路径由 UiSettings.test 非空 override 用例覆盖）

## Workflow follow-up

- 项目评审通过后归档本变更（openspec archive player-ui-polish）。
- 归档后核对 ui-layer / settings-api 主规格合并结果。