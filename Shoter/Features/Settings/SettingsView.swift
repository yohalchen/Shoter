import AppKit
import SwiftUI

/// 设置面板枚举（契约定义，勿改 case 名）。
/// permissions 不出现在侧边栏，作为内容页从「关于」页或外部 show(tab:) 进入。
enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case shortcuts
    case quickAccess
    case wallpaper
    case screenshots
    case recording
    case annotate
    case advanced
    case about
    case permissions

    var id: String { rawValue }

    /// 侧边栏中文标题。
    var title: String {
        switch self {
        case .general: return "通用"
        case .shortcuts: return "快捷键"
        case .quickAccess: return "悬浮卡片"
        case .wallpaper: return "壁纸"
        case .screenshots: return "截图"
        case .recording: return "录屏"
        case .annotate: return "标注"
        case .advanced: return "高级"
        case .about: return "关于"
        case .permissions: return "权限诊断"
        }
    }

    /// 侧边栏 SF Symbol。
    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "keyboard"
        case .quickAccess: return "rectangle.stack"
        case .wallpaper: return "photo.on.rectangle.angled"
        case .screenshots: return "camera.viewfinder"
        case .recording: return "record.circle"
        case .annotate: return "pencil.tip.crop.circle"
        case .advanced: return "slider.horizontal.3"
        case .about: return "info.circle"
        case .permissions: return "lock.shield"
        }
    }

    /// 侧边栏展示的 9 个面板（不含 permissions）。
    static var sidebarTabs: [SettingsTab] {
        [.general, .shortcuts, .quickAccess, .wallpaper, .screenshots,
         .recording, .annotate, .advanced, .about]
    }
}

/// 设置窗口根视图：左侧边栏导航 + 右侧面板内容。
/// 打开设置只读权限状态，绝不触发任何权限弹窗。
struct SettingsView: View {
    @State private var selectedTab: SettingsTab

    init(selectedTab: SettingsTab = .general) {
        _selectedTab = State(initialValue: selectedTab)
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    SettingsAppIcon(size: 42)
                    Text("Shoter").font(.system(size: 19, weight: .bold, design: .rounded))
                    Spacer()
                }
                .padding(16)
                sidebar
            }
            .background(SettingsPalette.wash)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 230)
        } detail: {
            detailView
                .frame(minWidth: 480, maxWidth: .infinity,
                       minHeight: 420, maxHeight: .infinity)
                .background(SettingsPalette.wash)
        }
        .tint(SettingsPalette.accent)
        .frame(minWidth: 720, minHeight: 480)
    }

    private var sidebar: some View {
        List(selection: sidebarSelection) {
            Section("设置") {
                ForEach(SettingsTab.sidebarTabs) { tab in
                    Label {
                        Text(tab.title)
                    } icon: {
                        Image(systemName: tab.systemImage)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(selectedTab == tab ? AnyShapeStyle(Color.primary) : AnyShapeStyle(SettingsPalette.lens))
                    }
                    .tag(tab)
                }
            }
            // 权限页不在侧边栏常驻；当前正停在权限页时显示一个临时条目，
            // 让用户知道自己在哪，也能点回其它面板。
            if selectedTab == .permissions {
                Section("诊断") {
                    Label(SettingsTab.permissions.title,
                          systemImage: SettingsTab.permissions.systemImage)
                        .tag(SettingsTab.permissions)
                }
            }
        }
        .listStyle(.sidebar)
        .environment(\.defaultMinListRowHeight, 33)
        .scrollContentBackground(.hidden)
    }

    /// List 的 selection 需要 Optional；permissions 时侧边栏有临时条目，
    /// 直接透传即可，用户点其它面板时正常切换。
    private var sidebarSelection: Binding<SettingsTab?> {
        Binding(
            get: { selectedTab },
            set: { newValue in
                if let newValue {
                    selectedTab = newValue
                }
            }
        )
    }

    @ViewBuilder
    private var detailView: some View {
        switch selectedTab {
        case .general:
            GeneralSettingsView()
        case .shortcuts:
            ShortcutsSettingsView()
        case .quickAccess:
            QuickAccessSettingsView()
        case .wallpaper:
            WallpaperSettingsView()
        case .screenshots:
            ScreenshotsSettingsView()
        case .recording:
            RecordingSettingsView()
        case .annotate:
            AnnotateSettingsView()
        case .advanced:
            AdvancedSettingsView()
        case .about:
            AboutSettingsView(onOpenPermissions: { selectedTab = .permissions })
        case .permissions:
            PermissionsSettingsView()
        }
    }
}
