import Foundation
import LedgeCore

enum L10n {
    static var language: AppLanguage = .system

    static var isChinese: Bool {
        switch language {
        case .chineseSimplified:
            return true
        case .english:
            return false
        case .system:
            guard let preferred = Locale.preferredLanguages.first?.lowercased() else { return false }
            return preferred.hasPrefix("zh")
        }
    }

    static var dateLocale: Locale {
        isChinese ? Locale(identifier: "zh_CN") : Locale(identifier: "en_US")
    }

    static func t(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }

    static func dockOrientationLabel(_ orientation: DockOrientation) -> String {
        switch orientation {
        case .bottom: return t("底部", "Bottom")
        case .left: return t("左侧", "Left")
        case .right: return t("右侧", "Right")
        }
    }

    static func dockStatusSummary(_ snapshot: DockSnapshot) -> String {
        let pos = dockOrientationLabel(snapshot.orientation)
        if isChinese {
            let hideText = snapshot.autohide ? "已自动隐藏" : "常驻显示"
            return "当前位于\(pos) · \(hideText)"
        } else {
            let hideText = snapshot.autohide ? "Auto-hidden" : "Always visible"
            return "Position: \(pos) · \(hideText)"
        }
    }

    static func folderLabel(_ folder: String) -> String {
        switch folder {
        case "Desktop": return t("桌面", "Desktop")
        case "Documents": return t("文稿", "Documents")
        case "Downloads": return t("下载", "Downloads")
        default: return folder
        }
    }
}

