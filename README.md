# Shoter

**Developer By YOHAL** · [官方网站](https://yohal.cn/software/shoter)

当前本机版本：0.4.1 Build 15。macOS 27 起原生菜单默认可能隐藏图片，现明确要求显示各项图标。菜单栏展开菜单的 20 个操作项统一使用原生单色图标，保留系统主题适配与原快捷键列。新截图卡片关闭或闲置超时会直接丢弃未保存的图像，已保存文件不受影响。支持旧矩形回选、线宽与颜色实时修改、八方向缩放，并保留编辑图层以便从卡片重新编辑。

完全本地、注重隐私的 macOS 截图、标注与录屏工具（Bundle ID `com.local.shoter`，
macOS 14.0+，SwiftUI + AppKit）。无账号、无云上传、无联网遥测、无第三方依赖。
所有处理（截图、OCR、标注、录屏、历史）都在本机离线完成。

当前版本：**0.4.1**。Phase 1 已亲测通过；P2–P4 一次性交付后，
0.4.1 改进六处：高亮区域（原聚光灯改名+文字按钮，多区域外压暗）、
色彩选择栏默认自动隐藏（顶部「颜色」按钮手动展开）、裁剪改四角框拖动交互、
贴图右上角边缘悬停显示「取消钉住」按钮、新截图卡片 × 直接丢弃未保存的图像、
顶部菜单默认简体中文且快捷键右对齐成列（设置→通用「界面语言 / Language」
可切换 English，菜单与小卡片立即生效；编辑器与设置其余界面暂为中文，
全界面英文待后续）。

代码地图见 [CODEMAP.md](CODEMAP.md)（每个功能在哪个文件/关键方法）；


## 功能总览

- **截屏**：区域 / 全屏 / 上次区域 / 窗口（悬停高亮）/ All-In-One 浮条 /
  定时截图（倒计时 HUD）/ 滚动长截图（Vision 配准 + 固定边缘排除 + 像素行兜底，
  手动滚动默认，自动滚动需辅助功能授权）。
- **Quick Access 卡片**：左下角 224×146（可缩放设置），默认 1.2x 放大无按钮；
  悬停毛玻璃模糊，左上 × 直接放弃新截图，未提交的历史记录与自动保存均不写盘、
  右上贴图、中央浅色 Copy/Save 胶囊、右下笔形编辑按钮、左下尺寸信息；拖拽出文件。
  闲置 60 秒关闭未提交卡片，保存完成后的文件、历史与卡片生命周期独立。
- **标注编辑器**：12 工具（选择/矩形/实心矩形/椭圆/直线/箭头/文本/打码/
  高亮区域/序号/画笔/荧光笔，单键快捷键；高亮区域可框多个、区域外变暗）、
  色彩栏默认隐藏（顶部「颜色」按钮展开）、裁剪四角框（拖角/拖边/框内移动，
  Enter 应用 Esc 取消，应用后自动居中）/旋转/翻转、叠加图片、
  背景美化（渐变预设/Padding/圆角/阴影/画幅/Auto Balance）、Undo/Redo、
  Drag Me、分享、Pin、Save as、`.shoter` 工程保存/打开（目录包：原图+JSON 图层）。
- **OCR**：框选 Vision 文字识别（简体中文+英文可配）+ 二维码，结果复制剪贴板。
- **桌面贴图**：置顶浮窗，右上角边缘半内半外的取消钉住按钮（悬停显示、移出隐藏），滚轮透明度、
  缩放、方向键微调、右键菜单、穿透锁定（锁定时按钮点不到，菜单栏解锁）。
- **隐藏桌面图标**：桌面层级覆盖壁纸窗口，多屏，鼠标穿透，不改 Finder 设置。
- **录屏**：区域/窗口/全屏，MP4（H.264/HEVC）与 GIF，系统音频内录、
  麦克风（授权后）、帧率/质量、菜单栏计时、点击高亮/按键 HUD/摄像头画中画
  （权限未授时不启用、不弹窗）；轻量视频编辑器（裁剪/分割/导出/导出帧）。
- **历史浏览器**：网格缩略图，恢复标注、复制、删除、保留天数清理。
- **设置 9 面板**：General / Shortcuts（搜索+录制改键+冲突检测）/ Quick Access /
  Wallpaper / Screenshots / Screen Recording / Annotate / Advanced / About，
  含权限诊断（屏幕录制/辅助功能/麦克风/摄像头，点击才请求）。
- **URL Scheme**：`shoter://capture-area`、`capture-fullscreen`、`ocr`、`scrolling`、
  `record`、`record-fullscreen`、`all-in-one`、`pin-clipboard`、`history`、
  `settings`、`toggle-desktop-icons`，供快捷指令/Raycast 本地调用。

## 快捷键（默认，可在设置改）

规格默认 `⌘1/⌘2/⌘V` 与常用键冲突（`⌘V` 不能做全局热键），改用 ⌥⌘ 组合：

| 功能 | 快捷键 |
|---|---|
| 全屏截图 | ⌥⌘1 |
| 区域截图 | ⌥⌘2 |
| 上次区域 | ⌥⌘3 |
| OCR | ⌥⌘T |
| 滚动长截图 | ⌥⌘L |
| 录屏开始/停止 | ⌥⌘R |
| All-In-One | ⌥⌘A |
| 贴图（剪贴板） | ⌥⌘P |
| 历史 | ⌥⌘H |

全局快捷键用 Carbon `RegisterEventHotKey`，不需要辅助功能权限。

## 签名说明（重要）

- `CODE_SIGN_STYLE = Automatic`，用本机 Xcode 已登录 Apple ID 的 Personal Team 签名，
  Bundle ID 固定 `com.local.shoter`。不要用临时 ad-hoc 签名：macOS 权限绑定签名身份，
  ad-hoc 每次编译都被当成新软件，屏幕录制等权限反复失效。保持同一签名身份和 Bundle ID 通常可在更新间保留权限
  （覆盖安装后权限保留已实证）。
- `build.command` 在重新 xcodegen 前提取并持久化已选 `DEVELOPMENT_TEAM`
  到本地 `.development-team`，再生工程不丢 Team。
- App Sandbox 与 Hardened Runtime 有意关闭（本地个人工具）；将来公证分发需再处理。

## 工程结构

```
project.yml                  XcodeGen 工程定义
run.command / build.command  构建入口（解包→生成→构建→签名校验→安装→截图+自测）
Shoter/
  App/                       入口、菜单栏、权限、快捷键、偏好、桌面图标、HUD、自测
  Core/Capture/              ScreenCaptureKit、选区遮罩、滚动拼接、编排
  Core/OCR/                  Vision 文字/二维码识别
  Core/Recording/            SCStream 录屏、GIF、点击/按键/摄像头覆盖层
  Core/Storage/              导出/命名模板/剪贴板、历史
  Features/Annotate/         非破坏性标注模型/渲染/画布/编辑器窗口/工程包
  Features/QuickAccess/      悬浮卡片
  Features/Pin/              桌面贴图
  Features/History/          历史浏览器
  Features/AllInOne/         All-In-One 浮条、倒计时 HUD
  Features/VideoEditor/      轻量视频编辑器
  Features/Settings/         9 面板设置
  Assets.xcassets/           原创主图标与独立菜单栏模板图片
```

## 构建与重跑

需要 macOS 14+、完整 Xcode 与 XcodeGen（例如 Homebrew 安装 `xcodegen`）。在源码目录：

```bash
xcodegen generate
open Shoter.xcodeproj
```

在 Shoter target 的 Signing & Capabilities 启用 Automatically manage signing，选择自己的开发 Team 后在 Xcode 构建运行。也可运行 `./run.command`，它会编译、验证签名、安装到 /Applications 并执行演示截图和自测，请先了解脚本行为。

日志在 `build-log.txt`，验收截图在 `screenshots/`，应用内自测结果在
`~/Library/Application Support/Shoter/self-test.log`。

DEBUG 验收开关（仅 Debug 构建）：`--demo-card`、`--demo-card-hover`、`--demo-editor`、
`--demo-editor-colors`（色彩栏展开态）、`--demo-editor-crop`（裁剪四角框态）、
`--demo-pin`、`--demo-history`、`--open-settings`、`--open-permissions`、
`--settings-tab=<general|shortcuts|quickAccess|wallpaper|screenshots|recording|annotate|advanced|about>`、
`--self-test`（覆盖标注渲染/工程往返/OCR/滚动拼接合成图/GIF/命名模板/格式编码/
高亮多区域压暗/裁剪几何/矩形回选、八方向缩放、1x 与 Retina 预览及 PNG 导出线宽一致性）。
Build 15 本机自测 51/51 PASS，包含 20 个菜单原生模板图标、显式可见性和快捷键检查；Build 13 独立卡片生命周期测试验证复制返回及 60 秒闲置关闭。

## 已知简化 / 未做

- 视频编辑器缩放关键帧未做；录屏分辨率缩放、点击高亮样式、摄像头样式未做成设置。
- 截图 WebP、冻屏、坐标显示、十字准星放大镜未做（设置里不放假开关）。
- 窗口截图 Shift 透明背景切换未做；背景美化自定义壁纸导入未做（预设+参数齐全）。
- 滚动长截图真实网页/编辑器/聊天窗口拼接稳定性待亲测；Build 7 MacBook 自测滚动拼接未通过，其余 14 项通过。

## 源码说明

本仓库公开构建所需的源码与图标资源，不包含本机签名信息、私有数据或预编译安装包。未选定额外的开源许可。

## 开源协议

本项目自研源代码采用 [MIT License](LICENSE) 授权。
