# Shoter 代码地图（CODEMAP）

完全本地的 macOS 截图 / 标注 / 录屏工具。无账号、无云上传、无联网遥测、无第三方依赖，
截图、OCR、标注、录屏、历史全部在本机离线完成。界面与文档均为简体中文，UI 为原创设计。

| 项 | 值 |
|---|---|
| 当前版本 | 0.4.1（`project.yml` 的 `MARKETING_VERSION`） |
| Bundle ID | `com.local.shoter`（固定，勿改，见「签名与权限」） |
| 系统要求 | macOS 14.0+，Apple Silicon / Intel 均可（Xcode 默认架构） |
| 技术栈 | Swift 5.0，SwiftUI + AppKit，ScreenCaptureKit / Vision / CoreImage / AVFoundation |
| 规模 | 52 个 Swift 文件，约 12,800 行；无第三方依赖（不用 SPM / CocoaPods） |
| 源码（Mac） | `~/Developer/Shoter` |
| 源码（VM 暂存） | `~/workspace/shoter/project/`（与 Mac 源码同构，靠源码包同步） |
| 安装位置 | `/Applications/Shoter.app`（菜单栏应用，`LSUIElement`，无 Dock 图标） |
| 构建入口 | Mac 上 `cd ~/Developer/Shoter && ./run.command` |

> 本文件路径均为工程相对路径（工程根 = 含 `project.yml` 的目录）。
> 功能总览与用户向说明见 `README.md`；本文件面向改代码的人，记录每个文件的职责与关键类型/方法。

## 工程结构

```
project.yml                  XcodeGen 工程定义（Bundle ID、版本、签名、Info.plist 属性）
run.command                  构建入口（转调 build.command）
build.command                解包 update.tar.gz → xcodegen → Debug 构建 → 签名校验
                             → 覆盖安装 → DEBUG 截图 → --self-test
README.md                    功能总览、快捷键、签名说明
CODEMAP.md                   本文件
HANDOFF_TO_CODEX.md          给 Codex 的交接提示词
Shoter/
  Info.plist                 由 project.yml 生成属性（URL Scheme、文档类型、权限文案）
  Assets.xcassets/           原创光圈/取景框图标（靛蓝 #5856D6）
  App/                       入口、菜单栏、权限、全局热键、偏好、桌面图标、HUD、自测
  Core/
    Capture/                 ScreenCaptureKit 截屏、选区遮罩、滚动拼接、功能编排
    OCR/                     Vision 文字/条码识别
    Recording/               SCStream 录屏、GIF 编码、点击/按键/摄像头覆盖层
    Storage/                 图片导出/命名模板/剪贴板、本地历史
  Features/
    Annotate/                非破坏性标注：模型/渲染/画布/会话/编辑器/工程包
    QuickAccess/             截图后悬浮卡片（224×146）
    Pin/                     桌面贴图浮窗
    History/                 历史浏览器
    AllInOne/                All-In-One 选区浮条、定时倒计时 HUD
    VideoEditor/             轻量视频编辑器（裁剪/分割/导出）
    Settings/                设置 9 面板 + 权限诊断页
```

命名约定：`XxxMore.swift` 是同一类型的 extension 拆分文件（如 `SettingsStoreMore.swift`
是 `SettingsStore`（含 `UILanguage`/`uiLanguage`） 的扩展），为控制单文件长度而拆，改对应功能时两个文件都要看。

## App 模块（Shoter/App/）

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 应用入口 | `Shoter/App/ShoterApp.swift` | `ShoterApp.main()` | 手写 `NSApplication` 启动（不用 SwiftUI App 生命周期），装 `AppDelegate` |
| 应用代理/路由 | `Shoter/App/AppDelegate.swift` | `AppDelegate`；`applicationDidFinishLaunching`、`wireMenu()`、`wireCards()`、`handleHotKey(_:)`、`handleURL(_:)`、`application(_:openFile:)`、`handleDebugArguments()` | 组装菜单栏、卡片、协调器；分发全局热键动作（fullscreen/area/previousArea/ocr/scrolling/record/allInOne/pinClipboard/history）；处理 `shoter://` URL Scheme 与 `.shoter` 文件打开；DEBUG 开关解析 |
| 菜单栏 | `Shoter/App/MenuBarController.swift` | `MenuBarController`；`install()`、`buildMenu()`、`refreshMenu()`、`setRecordingSeconds(_:)`、`t(_:_:)`、`applyTitle(to:title:shortcut:)`、`showMenuForDemo()` | 状态栏图标与菜单（各截图/录屏/贴图/历史/设置入口），录屏时显示计时；标题默认简体中文、设置可切 English；快捷键 attributed title 右对齐 tab 列（不用 keyEquivalent 防 Carbon 双重触发，设置 ⌘,/退出 ⌘Q 除外）；菜单项动作转发 `CaptureCoordinator` |
| 全局热键 | `Shoter/App/HotKeyManager.swift` | `HotKeyManager.register()` | Carbon `RegisterEventHotKey` 注册，不需辅助功能权限；监听 `.shoterHotKeysChanged` 重新注册 |
| 偏好存储（基础） | `Shoter/App/SettingsStore.swift` | `SettingsStore.shared`、`CardSide`；`cardSide`、`saveDirectory`（默认 `~/Pictures/Shoter`）、`previousArea`、`hasRequestedScreenCapture` | UserDefaults 封装单例，无账号/联网 |
| 偏好存储（扩展） | `Shoter/App/SettingsStoreMore.swift` | `HotKeyBinding`、`Notification.Name` 扩展；`hotKeyBinding(for:)` / `setHotKeyBinding(_:for:)`、`defaultHotKeyBinding(for:)`、各面板设置项的读写、`resetWarningFlags()` | 全部设置项（截图/录屏/标注/卡片/壁纸/高级）与热键绑定的存取；默认热键 ⌥⌘ 组合在此定义 |
| 权限（基础） | `Shoter/App/PermissionsManager.swift` | `PermissionsManager`；`requestScreenCapture()`、`openScreenCaptureSettings()`、`openAccessibilitySettings()`、`openPrivacySettings(anchor:)` | 屏幕录制权限请求与系统设置跳转；只在用户动作时请求 |
| 权限（扩展） | `Shoter/App/PermissionsManagerMore.swift` | `requestAccessibility()`、`requestMicrophone(completion:)`、`requestCamera(completion:)`、`openMicrophoneSettings()`、`openCameraSettings()` | 辅助功能/麦克风/摄像头状态与请求；未授权功能不启用、不弹窗 |
| 隐藏桌面图标 | `Shoter/App/DesktopIconHider.swift` | `DesktopIconHider`；`setHidden(_:)`、`toggle()`、`rebuildWindows()`、`systemWallpaper(for:)` | 桌面层级覆盖壁纸窗口（多屏、鼠标穿透），不改 Finder 设置 |
| 轻提示 HUD | `Shoter/App/HUDPresenter.swift` | `HUDPresenter.show(_:)` / `hide()` | 屏幕上方短暂提示条（如「已复制」、自测结果） |
| 应用内自测 | `Shoter/App/SelfTest.swift` | `SelfTest.run()`（`#if DEBUG`） | `--self-test` 入口，12 项检查，结果写 `self-test.log`，见「自测」一节 |

## Core/Capture 截屏与编排（Shoter/Core/Capture/）

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 功能编排中枢 | `Shoter/Core/Capture/CaptureCoordinator.swift` | `CaptureCoordinator`；`captureArea()` / `captureFullscreen()` / `capturePreviousArea()` / `captureWindow()` / `captureText()`、`scrollingCapture()`、`recordToggle()` / `recordFullscreen()`、`allInOne()`、`selfTimer()`、`pinFromClipboard()` / `pinFromFile()`、`openFromClipboard()` / `openFile()` / `openProjectFile()`、`restoreLastCapture()`、`handleCaptured(image:source:)`、`showCard(image:historyEntry:savedFileURL:)`、`ensurePermission()`、`performCapture(source:operation:)`、`performOCR(rect:screen:)`、`decorateWindowCapture(_:)` | 所有用户动作的统一入口：查权限→选区→截屏→按 After Capture 设置分发（卡片/复制/保存/历史/快门音）；`handleCaptured` 把历史条目与自动保存文件透传给卡片供 × 删除（编辑器 Done 后同一条目）；窗口截图的 padding/阴影/壁纸背景装饰也在这里 |
| 截屏服务 | `Shoter/Core/Capture/ScreenCaptureService.swift` | `CapturedImage`、`WindowInfo`、`CaptureError`、`ScreenCaptureService`；`captureDisplay(_:)`、`captureArea(rect:screen:)`、`captureWindow(windowID:)`、`capturableWindows()`、`displayID(for:)`、`screenUnderMouse()` | ScreenCaptureKit 封装：全屏/区域/单窗口截取与可截窗口枚举 |
| 选区遮罩 | `Shoter/Core/Capture/SelectionOverlayController.swift` | `SelectionMode`、`SelectionResult`、`SelectionOverlayController`；`begin(mode:windows:completion:)`、`cancelSilently()`、鼠标/键盘事件、`drawHint()`、`drawLabel(_:near:)` | 全屏半透明遮罩框选；窗口模式悬停高亮；显示选区尺寸标签；Esc 取消 |
| 滚动拼接算法 | `Shoter/Core/Capture/ScrollStitcher.swift` | `ScrollStitcher`；`estimateShift(previous:current:excludeRightPixels:)`、`stitch(frames:excludeRightPoints:)`、`render(strips:)` | Vision `VNTranslationalImageRegistrationRequest` 估计平移（正负候选都用像素差验证）+ 像素行签名匹配兜底；排除右侧滚动条列与上下各 8% 固定带；总高上限 30,000px；匹配不可靠宁可跳帧不拼错 |
| 滚动截屏控制 | `Shoter/Core/Capture/ScrollingCaptureController.swift` | `ScrollingCaptureController`；`begin(rect:screen:)`、`startTimer()`、`captureNow()`、`handleCaptured(_:)`、`finish()`、`cancel()`、`postAutoScroll()`、`sampledMeanDiff(_:_:)` | 选区边框 + 控制面板（开始/暂停/完成/取消、帧数与高度预览）；定时截帧去重；手动滚动默认，自动滚动需辅助功能授权后发滚轮事件 |

## Core/OCR（Shoter/Core/OCR/）

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 文字/条码识别 | `Shoter/Core/OCR/OCREngine.swift` | `OCRResult`（`text` + `barcodes`）、`OCREngine.recognize(image:languages:keepLineBreaks:detectBarcodes:) async`、`orderedLines(from:)` | Vision `VNRecognizeTextRequest`（默认简体中文+英文，不支持的语言自动过滤）+ `VNDetectBarcodesRequest`；失败返回空结果不抛错；全本地 |

## Core/Recording 录屏（Shoter/Core/Recording/）

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 录屏引擎 | `Shoter/Core/Recording/ScreenRecorder.swift` | `RecordingOptions`（format/fps/quality/systemAudio/microphone/hevc/clickHighlight/keyHUD/camera，`fromSettings()`）、`ScreenRecorder`；`start(area:screen:options:)`、`startWindow(windowID:options:)`、`stop()`、`launchDisplay(...)`、`handleVideoSample(_:)`、`handleGIFFrame(...)`、`prepareMicrophoneSession()`、`videoBitrate(...)`、`makeOutputURL(format:appName:)`；`SCStreamOutput`/`SCStreamDelegate` 与麦克风 `AVCaptureAudioDataOutputSampleBufferDelegate` 扩展 | SCStream 采集 → AVAssetWriter 写 MP4（H.264/HEVC、系统音频内录、麦克风轨）；GIF 模式抽帧缓存；菜单栏计时回调；麦克风未授权时跳过麦克风轨并提示，不弹窗索取 |
| GIF 编码 | `Shoter/Core/Recording/GIFEncoder.swift` | `GIFEncoder.makeGIFData(frames:fps:)`、`writeGIF(frames:fps:to:)`、`addFrames(_:fps:to:)` | ImageIO `CGImageDestination` 写 GIF，帧率上限 15 |
| 录制覆盖层 | `Shoter/Core/Recording/RecordingOverlays.swift` | `ClickHighlightOverlay.showRipple(at:isRightClick:)`、`KeyHUDOverlay.show(text:)` / `displayText(for:)`、`CameraOverlay`、`RecordingOverlays.start(clickHighlightEnabled:keyHUDEnabled:cameraEnabled:)` / `stop()` | 点击波纹、按键 HUD、摄像头画中画三个浮窗；对应权限未授时不启用；单窗口录制时覆盖层不入成片（已知限制） |

## Core/Storage 存储与导出（Shoter/Core/Storage/）

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 历史存储（基础） | `Shoter/Core/Storage/HistoryStore.swift` | `HistoryEntry`、`HistoryStore`；`add(image:source:)`、`entries()`、`image(for:)`、`lastEntry()`、`prune(_:)` | 图片 + `metadata.json` 存 `~/Library/Application Support/Shoter/History/`；按条数上限裁剪 |
| 历史存储（扩展） | `Shoter/Core/Storage/HistoryStoreMore.swift` | `delete(entry:)`、`deleteAll()`、`updateImage(entry:image:)`、`pruneByRetention()`、`fileURL(for:)`、`trashFile(at:)`、`deleteToTrash(entry:)` | 删除/清空/标注回写/按保留天数清理；`trashFile` 移入废纸篓（失败回退直接删除、再失败返回 false），卡片 × 删除共用 |
| 图片导出（基础） | `Shoter/Core/Storage/ImageExporter.swift` | `ImageExporter`；`pngData(from:)`、`savePNG(_:to:fileName:)`、`copyToPasteboard(_:)`、`timestampedFileName()`、`nsImage(from:pointSize:)` | PNG 编码、剪贴板、时间戳文件名 |
| 图片导出（扩展） | `Shoter/Core/Storage/ImageExporterMore.swift` | `data(from:format:jpegQuality:)`、`saveImage(_:to:fileName:)`、`makeFileName(template:appName:format:retina:)`、`copyImageRespectingMode(_:)`、`copyFileToPasteboard(_:)`、`scaledTo1x(_:)`、`addingBorder(_:)` | PNG/JPG/TIFF 编码、命名模板（`{date}`/`{time}`/`{app}`/`{counter}` 等）、剪贴板模式、Retina 1x 缩放、边框 |

## Features/Annotate 标注编辑器（Shoter/Features/Annotate/）

标注是非破坏性的：底图 + `AnnotationItem` 列表，导出时由渲染器合成；可存 `.shoter` 工程再编辑。

工具共 13 个（`AnnotateTool`）：顶部工具栏 12 个标注工具 + 左侧操作组的裁剪。
单键快捷键：`V` 选择/移动、`R` 空心矩形、`F` 实心矩形、`E` 椭圆、`L` 直线、`A` 箭头、
`T` 文本、`P` 隐私打码、`H` 高亮区域、`C` 步骤序号、`D` 自由画笔、`M` 荧光笔、`K` 裁剪；
`B` 背景美化面板。工具栏按钮为图标 + 文字。

0.4.1 编辑器三处改进：

- **高亮区域**（原「聚光灯」改名，内部 kind 仍为 `spotlight`）：可画多个区域，
  渲染时所有区域之外统一压暗，区域内保持原亮度；快捷键 `H`。
- **色彩选择栏默认自动隐藏**：顶部「颜色」按钮手动展开/收起色板
  （`AnnotateSession.showColorBar`，默认 `false`）；上下文选项行（线宽、当前工具样式）常显。
- **裁剪四角框交互**：选中裁剪工具即显示四角框，拖角调整、拖框内移动、
  比例锁定（free/1:1/16:9/4:3）、`Enter` 应用、`Esc` 取消，应用后自动居中 fit。

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 标注模型 | `Shoter/Features/Annotate/AnnotationModel.swift` | `AnnotationItem`（kind/x/y/width/height/points/colorHex/lineWidth/alpha/style/text/fontSize/number/strength/imageData，`translate(dx:dy:)`、`rescale(from:to:)`、`updateBoundsFromPoints()`）、`AnnotatePoint`、`BackgroundSettings`、`AnnotateColor`（`nsColor(hex:)` / `hex(from:)`）、`AnnotateTool`（title/shortcut/symbolName/`toolbarTools`）、`AnnotateBackgroundPreset(s)`、`AnnotateBackgroundLayout.layout(imageSize:settings:)`、`AnnotateImageUtil`（`cropped(_:to:)`、`transformed(_:mode:)`、`pixelSize(of:)`、`scale(of:)`） | 全部 Codable；坐标系约定写在文件头（见「关键约定」）；背景渐变预设与布局计算 |
| 标注渲染 | `Shoter/Features/Annotate/AnnotationRenderer.swift` | `AnnotationRenderer.render(base:items:background:)`、`drawAnnotated(base:items:useCache:)`、`drawItem(_:)`、`drawArrow(item:color:)`、`drawStroke(item:color:)`、`drawText(item:)`、`drawCounter(item:)`、`drawMosaic(item:base:useCache:)`、`drawBackground(settings:in:)`、`invalidateMosaicCache()` | 底图+标注+背景合成导出图；高亮区域多区域外压暗；打码（像素化/模糊）带缓存；画布预览与导出共用同一渲染路径 |
| 编辑会话 | `Shoter/Features/Annotate/AnnotateSession.swift` | `AnnotateSession: ObservableObject`；状态 `baseImage`/`items`/`selectedID`/`tool`/`showColorBar`/`colorHex`/`lineWidth`/`arrowStyle`/`mosaicMode`/`nextCounter`/`cropRect`/`cropAspect`；`addItem(_:)`、`undo()`/`redo()`/`pushUndo()`、`compositeImage()`、`applyCrop()`/`cancelCrop()`、`transformBase(mode:)`（旋转/翻转同步变换标注坐标）、`placeText(at:)`/`placeCounter(at:)`、`copySelected()`/`duplicateSelected()`/`deleteSelected()`、`importOverlayImage()`、`setBackgroundPreset(_:)`/`autoBalanceBackground()`、`copyComposite()`/`saveAs()`/`shareComposite()`/`pinComposite()`/`dragFileURL()`、`saveProject()`、`done()` | 编辑器全部状态与操作；Undo/Redo 快照；Done 把合成图回交调用方（卡片/历史） |
| 画布视图 | `Shoter/Features/Annotate/AnnotateCanvasView.swift` | `AnnotateCanvasView: NSView`；`draw(_:)`、`drawDraftAndSelection(session:)`、`drawCropOverlay(cropRect:imageRect:)`、鼠标/滚轮/捏合事件、`hitTest(point:session:)`、`viewToImage(_:)`、`fitToWindow()`、`setZoom(_:)`/`zoomBy(factor:)`/`zoomAround(viewPoint:newZoom:)` | AppKit 画布：绘制、拖拽创建/移动/缩放标注、裁剪四角框拖角与框内移动、缩放平移；视图↔图片坐标换算 |
| 编辑器界面 | `Shoter/Features/Annotate/AnnotateEditorView.swift` | `AnnotateEditorView: View`（`topToolbar`、`toolButton(tool:)`、上下文选项行、颜色栏、背景面板）、`AnnotateCanvasRepresentable: NSViewRepresentable` | SwiftUI 工具栏（图标+文字）+ 选项行 + 可展开颜色栏/背景面板 + 底部操作条（复制/保存/Drag Me/分享/Pin/Done） |
| 编辑器窗口 | `Shoter/Features/Annotate/AnnotateWindowController.swift` | `AnnotateWindowController`；`open(image:sourceName:onDone:)`、`openProject(url:onDone:)`、`openDemo()`、`installKeyMonitor(session:window:)` | 窗口管理与单键快捷键/Enter 应用裁剪/Esc 取消/Delete 删除等键盘处理 |
| 工程包 | `Shoter/Features/Annotate/ShoterProject.swift` | `ShoterProject.save(base:items:background:to:)`、`load(from:)` | `.shoter` 目录包：`base.png` 原图 + `project.json`（标注+背景 Codable 往返） |

## Features/QuickAccess 悬浮卡片（Shoter/Features/QuickAccess/）

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 卡片视图 | `Shoter/Features/QuickAccess/QuickAccessCardView.swift` | `QuickAccessCardView: View`；`baseCardWidth = 224`、`baseCardHeight = 146`（乘设置缩放）、`dragProvider()`、`save()`/`saveWithPanel()`、`copyFile(_:to:)` | 默认态原图 1.2x 放大无按钮；悬停毛玻璃模糊，左上 ×（tooltip「关闭并删除截图」）、右上贴图、中央 Copy/Save、右下粗笔刷编辑；可拖拽出文件 |
| 卡片面板 | `Shoter/Features/QuickAccess/QuickAccessPanelController.swift` | `QuickAccessPanelController`；`show(image:pixelWidth:pixelHeight:forceHover:fileURL:badgeText:historyEntry:savedFileURL:)`、`deleteAndClose(id:historyEntry:savedFileURL:fileURL:)`、`close(id:)`、`closeAll()`、`layout(animated:)` | 不抢焦点的 NSPanel，默认鼠标屏左下角（可设右下），纵向堆叠；自动关闭/拖拽后关闭按设置。**只有点 × 删除**：历史条目+自动保存文件+文件卡片录屏/GIF 移入废纸篓（去重、失败 HUD 明示）；自动关闭/拖拽/贴图/编辑/隐藏卡片只关不删；手动 Save/Save as 副本不删 |
| 示例图 | `Shoter/Features/QuickAccess/DemoImageFactory.swift` | `DemoImageFactory.makeDemoImage()` | DEBUG 验收用程序化渐变图，无屏幕录制权限也能验卡片/编辑器/自测 |

## Features/Pin 桌面贴图（Shoter/Features/Pin/）

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 贴图浮窗 | `Shoter/Features/Pin/PinWindowController.swift` | `PinWindowController`；`pin(image:)`、`close(entry:)`/`closeAll()`/`unlockAll()`、`setLocked(_:entry:)`、`resize(entry:factor:)`、`fittedSize(for:in:)`、滚轮/捏合/方向键/右键菜单（复制/标注/保存/透明度/重置大小/锁定穿透/关闭） | 无边框置顶浮窗；右上角半内半外、悬停显示的圆形取消钉住按钮（`PinContentView.setUpUnpinButton()`，pin.fill、半透明底悬停变实、tooltip「取消钉住」、点击不触发拖图）；滚轮调不透明度、⌘+滚轮/双指缩放、方向键 1px 微调（Shift 10px）；Lock Mode 后鼠标穿透、按钮点不到（预期，菜单栏「解锁贴图」或再次贴图解锁） |

## Features/History 历史浏览器（Shoter/Features/History/）

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 历史窗口 | `Shoter/Features/History/HistoryWindowController.swift` | `HistoryWindowController`；`show()`、`reload()`/`refresh()`、`annotate(entry:)`、`copy(entry:)`、`delete(entry:)`、`reveal(entry:)`、`clearAll()`、`openHistoryFolder()` | 网格缩略图；恢复标注、复制、删除、Finder 显示、清空（带确认）；数据来自 `HistoryStore` |

## Features/AllInOne（Shoter/Features/AllInOne/）

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 选区浮条 | `Shoter/Features/AllInOne/AllInOneBarController.swift` | `AllInOneBarController.show(near:screen:onPick:)`、`dismiss()`、`closeSilently()` | 框选后在选区下方（空间不足时上方）出现：截图 / OCR / 滚动长截图 / 录屏 / 取消；Esc 或点外部取消 |
| 倒计时 HUD | `Shoter/Features/AllInOne/CountdownHUD.swift` | `CountdownHUD.run(seconds:completion:)`、`cancel()` | 定时截图/录制倒计时大数字，鼠标穿透不激活应用；Esc 取消（仅应用活跃时送达，不为此索取辅助功能） |

## Features/VideoEditor 视频编辑器（Shoter/Features/VideoEditor/）

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 视频编辑窗口 | `Shoter/Features/VideoEditor/VideoEditorWindowController.swift` | `VideoEditorWindowController`；`open(url:)`、`load(url:)`、`togglePlayPause()`、`seek(toSeconds:)`、`setInPoint()`/`setOutPoint()`/`clearRange()`、`addSplitPoint()`/`clearSplits()`/`toggleSelectedSegment()`、`exportMP4()`、`exportCurrentFrame()`、`startExport(asset:to:)`、`runExportSession(composition:to:)`；`NSWindowDelegate` 与片段表 `NSTableViewDataSource/Delegate` 扩展 | AVFoundation 播放 + 入/出点裁剪 + 分割片段保留/丢弃 + 导出 MP4 / 导出当前帧；缩放关键帧未做 |

## Features/Settings 设置（Shoter/Features/Settings/）

侧边栏 9 面板 + 1 个不在侧边栏的权限诊断页（从「关于」页或 `show(tab: .permissions)` 进入）。
打开设置只读权限状态，绝不触发权限弹窗；面板改动经 `SettingsNotifier` 发
`.shoterSettingsChanged`，`AppDelegate` 据此刷新运行时状态。

| 功能 | 文件路径 | 关键类型/方法 | 说明 |
|---|---|---|---|
| 设置根视图 | `Shoter/Features/Settings/SettingsView.swift` | `SettingsTab`（general/shortcuts/quickAccess/wallpaper/screenshots/recording/annotate/advanced/about/permissions，`sidebarTabs` 为前 9 个）、`SettingsView: View` | 侧边栏导航 + 面板内容；`SettingsTab` case 名是契约，勿改 |
| 设置窗口 | `Shoter/Features/Settings/SettingsWindowController.swift` | `SettingsWindowController.show(tab:)` | 单例复用，约 820×560；重复打开只切换面板 |
| 通用 | `Shoter/Features/Settings/GeneralSettingsView.swift` | `GeneralSettingsView: View` | 界面语言 / Language（简体中文默认/English，存 `SettingsStore.uiLanguage`，切换经通知立即重建菜单）、开机自启、菜单栏图标、隐藏桌面图标、快门音效、默认导出目录、After Capture 动作矩阵。语言当前只覆盖菜单与小卡片，编辑器/设置其余界面中文硬编码 |
| 快捷键 | `Shoter/Features/Settings/ShortcutsSettingsView.swift` | `ShortcutsSettingsView: View` | 搜索过滤、点击录制组合键（须含 ⌘/⌥/⌃ 之一，Esc 取消）、冲突红字提示不保存；保存后发 `.shoterHotKeysChanged` |
| Quick Access | `Shoter/Features/Settings/QuickAccessSettingsView.swift` | `QuickAccessSettingsView: View` | 卡片位置、大小缩放、自动关闭、拖拽后行为 |
| 壁纸 | `Shoter/Features/Settings/WallpaperSettingsView.swift` | `WallpaperSettingsView: View` | 隐藏桌面图标与窗口截图背景来源：system/color/gradient/custom |
| 截图 | `Shoter/Features/Settings/ScreenshotsSettingsView.swift` | `ScreenshotsSettingsView: View` | 输出格式与质量、Retina 缩放、边框、鼠标指针、窗口截图 padding/阴影/壁纸、定时秒数 |
| 录屏 | `Shoter/Features/Settings/RecordingSettingsView.swift` | `RecordingSettingsView: View` | 格式、帧率、质量、HEVC、音频源、录制辅助、倒计时；麦克风/摄像头/按键 HUD 权限只读旁注，不弹窗 |
| 标注 | `Shoter/Features/Settings/AnnotateSettingsView.swift` | `AnnotateSettingsView: View` | 默认颜色、打码样式与强度、工程文件保留、画笔平滑 |
| 高级 | `Shoter/Features/Settings/AdvancedSettingsView.swift` | `AdvancedSettingsView: View` | 命名模板、剪贴板模式、历史保留、OCR、All-In-One、贴图外观、URL Scheme 列表、重置警告 |
| 关于 | `Shoter/Features/Settings/AboutSettingsView.swift` | `AboutSettingsView: View` | 版本（读 Bundle）、Bundle ID、功能说明、权限诊断摘要与入口、URL Scheme 概览 |
| 权限诊断 | `Shoter/Features/Settings/PermissionsSettingsView.swift` | `PermissionsSettingsView: View` | 四项权限（屏幕录制/辅助功能/麦克风/摄像头）状态圆点 + 请求/打开系统设置/刷新；只有点「请求权限」才真正请求 |
| 设置共用件 | `Shoter/Features/Settings/SettingsSupport.swift` | `SettingsNotifier`、`SettingsColorHex`、`SettingsPageHeader`、`SettingsNote`、`SettingsValueRow`、`SettingsPermissionDot`、`View` 扩展 | 变更通知统一出口、颜色 hex 转换、各面板共用 SwiftUI 组件 |

## 构建、签名与权限

构建（Mac 上）：

```bash
cd ~/Developer/Shoter
./run.command
```

`run.command` 转调 `build.command`，流程：解包 `update.tar.gz`（如有，保留 build.command 本身）
→ 提取并持久化已选 `DEVELOPMENT_TEAM` 到本地 `.development-team` → `xcodegen generate`
→ Debug 构建（Automatic 签名）→ `codesign` 签名校验 → 构建成功才 `ditto` 覆盖安装到
`/Applications/Shoter.app` → DEBUG 开关逐个截图到 `screenshots/` → 跑 `--self-test`
并打印 `self-test.log` → 正常启动。日志在 `build-log.txt`。
新源码包同步到 Mac 会带隔离标记，首次执行脚本/应用可能触发系统执行风险确认，需用户手动放行。

签名规则（重要，勿违反）：

- `CODE_SIGN_STYLE = Automatic`，用本机 Xcode 已登录 Apple ID 的 **Personal Team**
  （Apple Development）签名。**绝不 ad-hoc 签名**：macOS 权限绑定签名身份，
  ad-hoc 每次编译都被当成新软件，屏幕录制等权限反复失效。
- **Bundle ID 固定 `com.local.shoter`，勿改**：改了同样丢屏幕录制/辅助功能等已授权限。
- `build.command` 在 xcodegen 再生前从现有工程提取 `DEVELOPMENT_TEAM` 并持久化到
  `.development-team`（不进源码包），再生后恢复，避免丢 Team 停在选 Team 步骤。
- App Sandbox 与 Hardened Runtime **有意关闭**（本地个人工具）；将来公证分发需再处理。
- 安装前脚本核实 `/Applications/Shoter.app` 是本脚本上次安装的，否则停下不覆盖。

权限模型：

| 权限 | 用途 | 请求时机 |
|---|---|---|
| 屏幕录制 | 截屏、录屏、滚动截帧 | 首次截屏动作时（`ensurePermission()`），只请求一次 |
| 辅助功能 | 滚动自动滚动、按键 HUD | 用户在权限诊断页点「请求」；未授时相关功能不启用 |
| 麦克风 | 录屏解说音频 | 用户点「请求」；未授时录屏跳过麦克风轨并提示 |
| 摄像头 | 录屏画中画 | 用户点「请求」；未授时不启用 |

原则：打开设置/权限页只读状态，绝不自动弹窗；全局热键用 Carbon，不需辅助功能。

## 数据存储位置

| 数据 | 位置 | 说明 |
|---|---|---|
| 历史图片与索引 | `~/Library/Application Support/Shoter/History/`（含 `metadata.json`） | `HistoryStore` 管理，按条数/保留天数裁剪 |
| 自测日志 | `~/Library/Application Support/Shoter/self-test.log` | `--self-test` 每次覆盖写 |
| 默认导出目录 | `~/Pictures/Shoter` | Save 按钮默认落点，可在设置改（`saveDirectoryPath`） |
| 全部设置 | UserDefaults（`com.local.shoter` 域） | `SettingsStore` 封装；含热键绑定、上次选区、After Capture 等 |
| 标注工程 | 用户选路径的 `.shoter` 目录包 | 内含 `base.png` + `project.json` |
| 录屏文件 | 导出目录下按命名模板生成 | MP4/GIF，文件名走 `ImageExporter.makeFileName` |
| 构建产物（Mac） | 工程目录 `build-log.txt`、`screenshots/`、`.development-team` | `.development-team` 仅本机，不进源码包 |

截图与录屏处理在本机完成：无账号、无云上传、无遥测。关于页官网链接由用户主动打开。

## 快捷键与 URL Scheme

全局热键默认（Carbon 注册，可在设置改键，冲突检测）：

| 功能 | 默认键 | 功能 | 默认键 |
|---|---|---|---|
| 全屏截图 | ⌥⌘1 | 录屏开始/停止 | ⌥⌘R |
| 区域截图 | ⌥⌘2 | All-In-One | ⌥⌘A |
| 上次区域 | ⌥⌘3 | 贴图（剪贴板） | ⌥⌘P |
| OCR | ⌥⌘T | 历史 | ⌥⌘H |
| 滚动长截图 | ⌥⌘L | | |

（规格原默认 `⌘1/⌘2/⌘V` 与常用键冲突，尤其 `⌘V` 不能做全局热键，故改 ⌥⌘ 组合。）

URL Scheme（供快捷指令/Raycast 本地调用，`AppDelegate.handleURL`）：
`shoter://capture-area`、`capture-fullscreen`、`capture-previous`（别名 `previous-area`）、
`capture-window`、`ocr`、`scrolling`、`record`、`record-fullscreen`、`all-in-one`、
`pin-clipboard`、`history`、`settings`、`toggle-desktop-icons`。

## DEBUG 开关

仅 Debug 构建有效（`AppDelegate.handleDebugArguments()`，启动后约 0.6 秒执行），
供构建脚本截图验收与无权限环境验证界面：

| 开关 | 作用 |
|---|---|
| `--demo-card` | 用示例图显示 Quick Access 卡片（默认态） |
| `--demo-card-hover` | 卡片悬停态（毛玻璃 + 四按钮） |
| `--demo-editor` | 打开标注编辑器（示例图 + 示例标注） |
| `--demo-editor-colors` | 编辑器且展开色彩选择栏 |
| `--demo-editor-crop` | 编辑器且进入裁剪四角框状态 |
| `--demo-pin` | 贴一张示例图到桌面 |
| `--demo-history` | 打开历史浏览器 |
| `--demo-menu` | 展开菜单栏菜单（验证中文标题与快捷键右对齐） |
| `--open-settings` | 打开设置（通用面板） |
| `--open-permissions` | 打开权限诊断页 |
| `--settings-tab=<tab>` | 打开设置指定面板（general/shortcuts/quickAccess/wallpaper/screenshots/recording/annotate/advanced/about/permissions） |
| `--self-test` | 跑应用内自测并写 `self-test.log` |

## 自测（--self-test，共 12 项）

`Shoter/App/SelfTest.swift`，不依赖用户在场、不触发权限弹窗；
结果逐行 `PASS/FAIL 名称 详情` 写 `~/Library/Application Support/Shoter/self-test.log`，
末行 `SELF_TEST_DONE passed=N failed=M`。构建脚本会自动跑并打印。

| # | 名称 | 验证内容 |
|---|---|---|
| 1 | `annotate-render` | 空标注 + 背景美化渲染，输出画布大于原图 |
| 2 | `annotate-render-plain` | 无背景渲染输出非空 |
| 3 | `project-roundtrip` | `.shoter` 工程保存→加载往返（图片/标注/背景） |
| 4 | `ocr` | 渲染英文文字图，Vision 识别出关键词 |
| 5 | `scroll-stitch` | 合成 400×1200 长图切重叠帧重拼，高度误差 ≤60 |
| 6 | `gif-encode` | 三帧 GIF 编码，文件头 `GIF` 且体积正常 |
| 7 | `filename-template` | 命名模板展开无残留占位符、扩展名正确 |
| 8 | `format-png` | PNG 编码非空 |
| 9 | `format-jpg` | JPG 编码非空 |
| 10 | `format-tiff` | TIFF 编码非空 |
| 11 | `spotlight-multi` | 双高亮区域渲染像素采样：区域内保持原亮、区域外压暗 |
| 12 | `crop-geometry` | 裁剪角拖动钳制在图片范围内、比例锁定几何正确 |
| 13 | `trash-delete` | 临时文件移入废纸篓后消失 + 历史条目删除往返（文件与元数据均移除） |

## 关键约定

- **标注坐标系**：所有 `AnnotationItem` 用「图片点坐标」，原点在底图左下角、
  x 向右、y 向上（AppKit 原生方向，画布 NSView 不翻转）。背景美化时输出画布比图片大一圈，
  图片在输出中的原点由 `AnnotateBackgroundLayout` 计算；画布换算
  `imagePoint = (viewPoint - pan) / zoom - backgroundOrigin`。渲染与画布必须一致，
  改一处要同步另一处（约定原文在 `AnnotationModel.swift` 文件头）。
- **滚动拼接坐标**：像素行号从图片顶部数起；向下滚动 shift 行后新帧第 r 行 =
  上一帧第 r+shift 行；`estimateShift` 正数=向下、0=相同、负数=回滚、nil=不可靠跳帧
  （约定原文在 `ScrollStitcher.swift` 文件头）。
- **选区坐标**：全局 Cocoa 坐标（原点主屏左下、y 向上）+ 显示器 ID；
  上次区域以此存 UserDefaults。
- **高亮区域内部名**：工具改名「高亮区域」后，`AnnotateTool.spotlight` 与
  `AnnotationItem.kind == "spotlight"` 保持不变，旧工程文件兼容，勿改 rawValue。
- **权限不弹窗原则**：任何界面打开、设置读取、功能预检都不得触发系统权限弹窗；
  只有用户明确动作（首次截屏、点「请求权限」）才请求。未授权功能静默不启用并给出提示。
- **设置契约**：`SettingsTab` case 名、UserDefaults 键名、热键动作名
  （fullscreen/area/previousArea/ocr/scrolling/record/allInOne/pinClipboard/history）
  是跨文件契约，改名要全局同步。
- **构建成功才安装**：`build.command` 在构建或签名校验失败时不覆盖 `/Applications/Shoter.app`；
  手动改构建流程时保持这一条。
- **原创边界**：功能与交互可参考同类产品，代码、图标、文案必须原创，不复刻任何商业软件素材。
