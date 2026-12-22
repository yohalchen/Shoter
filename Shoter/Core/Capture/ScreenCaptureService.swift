import AppKit
import Foundation
import ScreenCaptureKit

struct CapturedImage {
    var image: NSImage
    var pixelWidth: Int
    var pixelHeight: Int
}

struct WindowInfo {
    var windowID: CGWindowID
    /// 全局 Cocoa 坐标（原点左下）的窗口矩形。
    var frame: NSRect
    var title: String
    var appName: String
}

enum CaptureError: LocalizedError {
    case displayNotFound
    case windowNotFound
    case cropFailed

    var errorDescription: String? {
        switch self {
        case .displayNotFound: return "找不到要截取的显示器"
        case .windowNotFound: return "找不到要截取的窗口"
        case .cropFailed: return "区域裁剪失败"
        }
    }
}

/// ScreenCaptureKit 封装（macOS 14 的 SCScreenshotManager）。
/// 全屏 / 区域（全屏捕获后裁剪）/ 单窗口三种捕获。
final class ScreenCaptureService {
    static let shared = ScreenCaptureService()
    private init() {}

    // MARK: - 显示器

    func screen(forDisplayID displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return number?.uint32Value == displayID
        }
    }

    func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return CGDirectDisplayID(number?.uint32Value ?? CGMainDisplayID())
    }

    func screenUnderMouse() -> NSScreen {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    // MARK: - 捕获

    /// 截取整块显示器。
    func captureDisplay(_ screen: NSScreen) async throws -> CapturedImage {
        let displayID = displayID(for: screen)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.displayNotFound
        }
        let ownWindows = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier
        }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        let scale = screen.backingScaleFactor
        let config = SCStreamConfiguration()
        config.width = Int(screen.frame.width * scale)
        config.height = Int(screen.frame.height * scale)
        config.showsCursor = SettingsStore.shared.showCursorInCapture
        config.captureResolution = .best

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return CapturedImage(
            image: ImageExporter.nsImage(from: cgImage, pointSize: screen.frame.size),
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height
        )
    }

    /// 截取显示器上的一个区域（全局 Cocoa 坐标）。内部先截全屏再按像素裁剪。
    func captureArea(rect: NSRect, screen: NSScreen) async throws -> CapturedImage {
        let full = try await captureDisplay(screen)
        guard let fullCG = full.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw CaptureError.cropFailed
        }
        let scaleX = CGFloat(fullCG.width) / screen.frame.width
        let scaleY = CGFloat(fullCG.height) / screen.frame.height
        // CGImage 原点在左上，Cocoa 坐标原点在左下，需要翻转 Y。
        let cropRect = CGRect(
            x: (rect.minX - screen.frame.minX) * scaleX,
            y: (screen.frame.maxY - rect.maxY) * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        ).integral
        guard let cropped = fullCG.cropping(to: cropRect) else {
            throw CaptureError.cropFailed
        }
        return CapturedImage(
            image: ImageExporter.nsImage(from: cropped, pointSize: rect.size),
            pixelWidth: cropped.width,
            pixelHeight: cropped.height
        )
    }

    /// 截取单个窗口（基础版：不带壁纸背景、不带阴影 padding，Phase 4 设置里再扩展）。
    func captureWindow(windowID: CGWindowID) async throws -> CapturedImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw CaptureError.windowNotFound
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * scale)
        config.height = Int(window.frame.height * scale)
        config.showsCursor = SettingsStore.shared.showCursorInCapture
        config.captureResolution = .best
        config.ignoreShadowsSingleWindow = true

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return CapturedImage(
            image: ImageExporter.nsImage(from: cgImage, pointSize: window.frame.size),
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height
        )
    }

    /// 当前屏幕上可截取的窗口列表（供窗口悬停高亮）。
    /// SCWindow.frame 是 Quartz 坐标（原点在主屏左上），这里换算成 Cocoa 全局坐标。
    func capturableWindows() async throws -> [WindowInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return content.windows.compactMap { window in
            guard window.isOnScreen,
                  window.windowLayer == 0,
                  window.frame.width > 60,
                  window.frame.height > 40,
                  window.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier
            else { return nil }
            let quartz = window.frame
            let cocoaFrame = NSRect(
                x: quartz.origin.x,
                y: primaryHeight - quartz.origin.y - quartz.height,
                width: quartz.width,
                height: quartz.height
            )
            let appName = window.owningApplication?.applicationName ?? ""
            let title = window.title ?? ""
            return WindowInfo(windowID: window.windowID, frame: cocoaFrame, title: title, appName: appName)
        }
    }
}
