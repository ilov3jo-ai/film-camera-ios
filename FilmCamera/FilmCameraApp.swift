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
                BootLog.writeSync("UNCAUGHT EXCEPTION: \(exception.name.rawValue) \(exception.reason ?? "") \(exception.callStackSymbols.joined(separator: " | "))")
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
        // 性能专项：串行队列异步写，调用方（主线程/会话
        // 队列）不再等文件系统往返，切模式一串检查点不
        // 卡 UI。顺序由串行队列保证；崩溃瞬间可能丢最后
        // 一两行未落盘检查点，UNCAUGHT 走 writeSync 保底。
        queue.async { append(message) }
    }

    /// 崩溃保底同步写：只给 UNCAUGHT 用，先等队列里
    /// 已排队的异步行落盘再写崩溃行，顺序不乱。
    static func writeSync(_ message: String) {
        queue.sync { append(message) }
    }

    /// queue 独占实际落盘
    private static func append(_ message: String) {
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

/// 四段耗时拆分统计（性能基线，Fu 2026-12-30 同意先动）：
/// 采集拷贝 / 滤镜LUT / 合成玻璃(CPU编码) / 主线程回调，
/// 按模式+热状态标签分桶，记 P50/P95 与超预算次数
/// (>16.7ms / >33.3ms)。每桶攒满 300 样本汇总一行日志，
/// 排序只在汇总时做，逐帧只加锁 append，不卡取景；
/// 日志走 BootLog 异步队列。只记账不改画质/管线。
enum FrameTiming {
    enum Stage: String, CaseIterable {
        case capture, filter, composite, main
    }
    private static let lock = NSLock()
    private static var buckets: [String: [Stage: [Double]]] = [:]
    private static let flushAt = 300
    /// 热状态标签 1 秒缓存（流畅专项）：逐帧读
    /// ProcessInfo 两属性是无谓系统调用，热状态
    /// 本就秒级变化，缓存不影响分桶口径
    private static var cachedThermal = "nominal"
    private static var cachedThermalAt: TimeInterval = 0
    /// 预览帧率上限与热标签同缓存：常态 60、fair 45、
    /// serious/critical/低电量 30（与 CameraView
    /// previewFPS 同口径），帧回调不再逐帧读 ProcessInfo
    private static var cachedFPSCap: Double = 60

    private static func refreshThermalCacheIfNeeded() {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let fresh = now - cachedThermalAt < 1
        lock.unlock()
        guard !fresh else { return }
        let v: String
        let cap: Double
        switch ProcessInfo.processInfo.thermalState {
        case .fair: v = "fair"; cap = 45
        case .serious: v = "serious"; cap = 30
        case .critical: v = "critical"; cap = 30
        default:
            let low = ProcessInfo.processInfo
                .isLowPowerModeEnabled
            v = low ? "lowpower" : "nominal"
            cap = low ? 30 : 60
        }
        lock.lock()
        cachedThermal = v; cachedFPSCap = cap
        cachedThermalAt = now
        lock.unlock()
    }

    static func thermalLabel() -> String {
        refreshThermalCacheIfNeeded()
        lock.lock(); defer { lock.unlock() }
        return cachedThermal
    }

    static func previewFPSCap() -> Double {
        refreshThermalCacheIfNeeded()
        lock.lock(); defer { lock.unlock() }
        return cachedFPSCap
    }

    static func record(_ stage: Stage, ms: Double, label: String) {
        recordBatch([(stage, ms)], label: label)
    }

    /// 多段一次加锁原地 append（流畅专项）：旧版每段
    /// 各加锁 + 整桶字典拷贝，draw 每帧三趟；现一趟
    /// 锁、字典原地改，样本与汇总口径完全不变
    static func recordBatch(_ entries: [(Stage, Double)],
                            label: String) {
        lock.lock()
        var readyBucket: [Stage: [Double]]?
        for (stage, ms) in entries where ms.isFinite && ms >= 0 {
            buckets[label, default: [:]][stage, default: []]
                .append(ms)
            if buckets[label]?[stage]?.count ?? 0 >= flushAt {
                readyBucket = buckets[label]
                buckets[label] = [:]
            }
        }
        lock.unlock()
        if let readyBucket { flush(label: label, bucket: readyBucket) }
    }

    private static func flush(label: String,
                              bucket: [Stage: [Double]]) {
        var parts: [String] = []
        for stage in Stage.allCases {
            guard let s = bucket[stage], !s.isEmpty else { continue }
            let sorted = s.sorted()
            func pct(_ p: Double) -> Double {
                sorted[min(sorted.count - 1,
                           Int(Double(sorted.count) * p))]
            }
            let over16 = s.filter { $0 > 16.7 }.count
            let over33 = s.filter { $0 > 33.3 }.count
            parts.append("\(stage.rawValue) p50=\(String(format: "%.1f", pct(0.5))) p95=\(String(format: "%.1f", pct(0.95))) >16.7:\(over16) >33.3:\(over33) n=\(s.count)")
        }
        guard !parts.isEmpty else { return }
        BootLog.write("frameTiming [\(label)] " + parts.joined(separator: " | "))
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

/// 界面方向锁（横屏相册）：Info.plist 放开横屏只是上限，
/// 实际允许方向由此锁决定——默认恒竖屏（取景/设置/编辑
/// 不被横屏打乱，成片方向仍走设备方向传感器，与界面
/// 方向无关）；进 APP 相册解锁横屏看图，关相册锁回
/// 竖屏并主动请求转回，不等用户把手机转正。
enum OrientationLock {
    static var mask: UIInterfaceOrientationMask = .portrait

    static func set(_ newMask: UIInterfaceOrientationMask) {
        guard mask != newMask else { return }
        mask = newMask
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first
        else { return }
        scene.keyWindow?.rootViewController?
            .setNeedsUpdateOfSupportedInterfaceOrientations()
        // 锁回竖屏时若正横屏，主动请求几何更新转回；
        // 解锁时不强制方向，用户转手机系统自动跟随
        if newMask == .portrait {
            scene.requestGeometryUpdate(
                .iOS(interfaceOrientations: .portrait))
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}

@main
struct FilmCameraApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self)
    private var appDelegate
    @State private var showLaunch = true
    init() {
        BootLog.start()
        BootLog.write("App init")
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .appAppearance()
                .overlay {
                    if showLaunch {
                        LaunchAnimationView { showLaunch = false }
                            .transition(.opacity)
                    }
                }
        }
    }
}

/// 启动动画（Fu 2026-12-29 按 logo 设计）：落日半圆自地平线升起，
/// 四条横线依次亮起，Lueur 与口号淡入，约 1.4 秒后淡出进取景。
/// 纯代码绘制，深浅自动切换；不阻塞相机初始化（叠加层）。
struct LaunchAnimationView: View {
    var onFinish: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var risen = false
    @State private var linesShown = 0
    @State private var textShown = false

    var body: some View {
        ZStack {
            (colorScheme == .dark ? Color.black
             : Color(red: 0.97, green: 0.95, blue: 0.92))
                .ignoresSafeArea()
            VStack(spacing: 0) {
                ZStack {
                    SunsetMark()
                        .fill(RadialGradient(
                            colors: [Color(red: 1, green: 0.66, blue: 0.22),
                                     Color.sunset,
                                     Color(red: 0.93, green: 0.38, blue: 0.10)],
                            center: UnitPoint(x: 0.5, y: 1.0),
                            startRadius: 4, endRadius: 84))
                        .overlay(
                            SunsetMark().stroke(
                                LinearGradient(
                                    colors: [Color(red: 1, green: 0.86, blue: 0.58).opacity(0.85),
                                             Color.sunset.opacity(0.15)],
                                    startPoint: .top, endPoint: .bottom),
                                lineWidth: 2))
                        .shadow(color: Color.sunset.opacity(0.45),
                                radius: 18, x: 0, y: 4)
                        .frame(width: 118, height: 62)
                        .offset(y: risen ? 0 : 46)
                        .opacity(risen ? 1 : 0)
                }
                .frame(height: 62)
                VStack(spacing: 9) {
                    ForEach(0..<4, id: \.self) { i in
                        Capsule()
                            .fill(LinearGradient(
                                colors: [Color(red: 1, green: 0.72, blue: 0.34),
                                         Color.sunset],
                                startPoint: .top, endPoint: .bottom))
                            .frame(width: 118, height: 5)
                            .opacity(linesShown > i ? 1 : 0)
                            .offset(y: linesShown > i ? 0 : 6)
                    }
                }
                .padding(.top, 14)
                Text("Lueur")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(colorScheme == .dark ? .white : .black)
                    .padding(.top, 30)
                    .opacity(textShown ? 1 : 0)
                    .offset(y: textShown ? 0 : 10)
                Capsule().fill(Color.sunset)
                    .frame(width: 30, height: 3)
                    .padding(.top, 12)
                    .opacity(textShown ? 1 : 0)
                Text("Capture the light.")
                    .font(.subheadline)
                    .foregroundStyle((colorScheme == .dark ? Color.white : .black)
                        .opacity(0.55))
                    .padding(.top, 14)
                    .opacity(textShown ? 1 : 0)
                Text("让每一道光，都有自己的表达。")
                    .font(.subheadline)
                    .foregroundStyle((colorScheme == .dark ? Color.white : .black)
                        .opacity(0.55))
                    .padding(.top, 6)
                    .opacity(textShown ? 1 : 0)
                Text("一款更懂光的相机应用")
                    .font(.caption.bold())
                    .foregroundStyle(Color.black.opacity(0.85))
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(Capsule().fill(Color.sunset))
                    .padding(.top, 20)
                    .opacity(textShown ? 1 : 0)
            }
            VStack {
                Spacer()
                Text("© 2026 Fu · Lueur")
                    .font(.caption2)
                    .foregroundStyle((colorScheme == .dark ? Color.white : .black)
                        .opacity(0.35))
                    .padding(.bottom, 28)
                    .opacity(textShown ? 1 : 0)
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.65)) { risen = true }
            for i in 0..<4 {
                withAnimation(.easeOut(duration: 0.3)
                    .delay(0.45 + Double(i) * 0.12)) { linesShown = i + 1 }
            }
            withAnimation(.easeOut(duration: 0.5).delay(0.85)) {
                textShown = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) {
                withAnimation(.easeInOut(duration: 0.35)) { onFinish() }
            }
        }
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.25)) { onFinish() }
        }
        .accessibilityHidden(true)
    }
}
