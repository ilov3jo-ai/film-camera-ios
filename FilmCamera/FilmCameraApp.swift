import SwiftUI
import UIKit

/// 调试开关单一出口（续批五十四）：详细检查点只在 DEBUG
/// 构建开启，Release（侧载包）只留崩溃定位必需的
/// BootLog.write 检查点——那是给 Fu 定位闪退的产品
/// 诊断，不是调试残留，不随发布关闭。全仓审计：
/// 无 print、无调试叠加层/水印/帧率探针。
enum DebugFlags {
    static let verboseCheckpoints: Bool = {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }()
}

/// 启动打点日志：写到 Documents/crashlog.txt（「文件」App 里可查看/分享）。
/// 闪退后看最后一行停在哪一步，即可定位。
enum BootLog {
    /// 高频/非关键检查点：仅 DEBUG 写，Release 零开销
    static func verbose(_ message: @autoclosure () -> String) {
        guard DebugFlags.verboseCheckpoints else { return }
        write(message())
    }
    private static let queue = DispatchQueue(label: "film.camera.bootlog")
    private static var started = false

    static func start() {
        queue.sync {
            guard !started else { return }
            started = true
            NSSetUncaughtExceptionHandler { exception in
                BootLog.write("UNCAUGHT EXCEPTION: \(exception.name.rawValue) \(exception.reason ?? "") \(exception.callStackSymbols.joined(separator: " | "))")
            }
        }
        write("=== launch \(Date()) iOS \(UIDevice.current.systemVersion) \(UIDevice.current.model) ===")
    }

    /// 常驻日志句柄（续批五十二，queue 独占）：旧版每行
    /// 都查目录+开文件+seek+关文件，切模式一串检查点
    /// 在会话队列同步做十余次文件系统往返。句柄常驻后
    /// 每行只剩一次 write 系统调用，崩溃时已写数据在
    /// 内核缓冲里不丢，检查点定位能力不变。
    private static var handle: FileHandle?

    private static func openHandle() -> FileHandle? {
        guard let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first
        else { return nil }
        let url = docs.appendingPathComponent("crashlog.txt")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path,
                                           contents: nil)
        }
        guard let h = try? FileHandle(forWritingTo: url) else {
            return nil
        }
        _ = try? h.seekToEnd()
        return h
    }

    static func write(_ message: String) {
        // 同步落盘：异步写在崩溃瞬间会丢最后几行检查点，定位不到崩溃点。
        // 只在关键节点调用，频率低，同步开销可接受。
        queue.sync {
            let line = "[\(Date())] \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            if handle == nil { handle = openHandle() }
            do {
                try handle?.write(contentsOf: data)
            } catch {
                // 句柄失效（文件被删/移动）：重开一次再写，
                // 不让后续检查点整段丢失
                try? handle?.close()
                handle = openHandle()
                try? handle?.write(contentsOf: data)
            }
        }
    }
}

/// 外观模式（设置页「外观」）：跟随系统 / 浅色 / 深色。
/// 选择持久化在 UserDefaults（setAppearance），App 根视图与各
/// sheet/全屏页统一走 appAppearance() 修饰符，全 App 生效；
/// 取景/编辑照片面本身保持深色底（原生相机式，方便看图），
/// 系统控件、玻璃材质、设置/版本页随外观切换。
enum AppAppearance: Int, CaseIterable, Identifiable {
    case system = 0, light, dark
    var id: Int { rawValue }
    static let storageKey = "setAppearance"
    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }
    /// nil = 跟随系统
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 把持久化的外观选择应用到视图层级（根视图/sheet/全屏页共用，
/// 保证 presented 页面也跟随同一外观，不漏页）
struct AppAppearanceModifier: ViewModifier {
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = 0
    func body(content: Content) -> some View {
        content.preferredColorScheme(
            AppAppearance(rawValue: appearanceRaw)?.colorScheme)
    }
}

extension View {
    func appAppearance() -> some View {
        modifier(AppAppearanceModifier())
    }
}

/// 全 App 动态色：preferredColorScheme 只改系统控件/材质，
/// 写死的 Color.black 背景 + .white 文字不会跟随——这正是
/// 「浅色只有设置页生效」的根源。界面 chrome（背景/面板/
/// 文字/填充）统一走下面按 trait 解析的动态色，浅色真变浅、
/// 深色保持原样；取景/照片面本身仍可保持深色（看图需要）。
extension Color {
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? dark : light
        })
    }
    /// 页面底色：浅色系统灰白 / 深色纯黑
    static var appBackground: Color {
        dynamic(light: UIColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 1),
                dark: .black)
    }
    /// 面板/菜单底：与 AppTheme.panelBacking 同令牌同浓度
    /// （续批七十五配色统一：浅色暖灰白/深色深灰黑 0.86，
    /// 不再浅 0.88 深 0.72 两套）
    static var appPanel: Color {
        dynamic(light: UIColor(red: 247/255, green: 244/255, blue: 238/255, alpha: 0.86),
                dark: UIColor(red: 18/255, green: 18/255, blue: 20/255, alpha: 0.86))
    }
    /// 主文字（原 .white）：浅色近黑 / 深色白
    static var appPrimaryText: Color {
        dynamic(light: UIColor(white: 0.08, alpha: 1), dark: .white)
    }
    /// 弱填充（原 Color.white.opacity(x) 的底衬）：浅色黑雾 / 深色白雾，
    /// alpha 由调用方 .opacity 再乘
    static var appFill: Color {
        dynamic(light: UIColor(white: 0, alpha: 1),
                dark: UIColor(white: 1, alpha: 1))
    }
}

@main
struct FilmCameraApp: App {
    init() {
        BootLog.start()
        BootLog.write("App init")
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .appAppearance()
        }
    }
}
