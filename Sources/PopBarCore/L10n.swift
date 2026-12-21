import Foundation

/// 极简双语：语言偏好 zh/en 直接生效，"system" 跟随系统首选语言（中文系统用中文，其他用英文）。
/// 偏好由 Kit 侧的 ConfigStore 在配置变化时写进 `preference`。
public enum L10n {
    /// system | zh | en
    nonisolated(unsafe) public static var preference: String = "system"

    public static var isEnglish: Bool {
        switch preference {
        case "en": return true
        case "zh": return false
        default:
            return !(Locale.preferredLanguages.first ?? "en").hasPrefix("zh")
        }
    }

    public static func t(_ zh: String, _ en: String) -> String { isEnglish ? en : zh }

    /// 跟随应用内语言偏好的 Locale（避免在中文 macOS 下切英文时日期/时间仍显示中文）
    public static var locale: Locale { Locale(identifier: isEnglish ? "en_US" : "zh_CN") }

    /// 中英文列表、分号与冒号连接符
    public static var listSeparator: String { isEnglish ? ", " : "、" }
    public static var semicolonSeparator: String { isEnglish ? "; " : "；" }
    public static var colonSeparator: String { isEnglish ? ": " : "：" }

    /// 英文单复数格式化（例如 `1 file` / `3 files`）
    public static func plural(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
        count == 1 ? "1 \(singular)" : "\(count) \(plural ?? singular + "s")"
    }

    /// 按应用内语言偏好格式化日期/时间
    public static func formatDate(_ date: Date,
                                  date dateStyle: Date.FormatStyle.DateStyle = .abbreviated,
                                  time timeStyle: Date.FormatStyle.TimeStyle = .shortened) -> String {
        date.formatted(Date.FormatStyle(date: dateStyle, time: timeStyle).locale(locale))
    }
}
