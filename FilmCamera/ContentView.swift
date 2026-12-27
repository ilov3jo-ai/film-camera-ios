import SwiftUI
import AVFoundation
import CoreMotion
import CoreImage
import MetalKit
import UIKit
import UniformTypeIdentifiers
import ImageIO
import Photos
import CoreLocation

extension Color {
    /// 落日橙黄：与 App 图标落日同色（RGB 255,140,60），全界面统一选中色
    static let sunset = Color(red: 255 / 255, green: 140 / 255, blue: 60 / 255)
}

// MARK: - 统一点选过渡动画（选中态/菜单/预设共用一套手感）
//
// 所有点选类状态变化（预设、风格、相机、分段选项、页签、顶栏菜单）
// 统一走 tapSelect 弹簧：选中底色/描边/文字颜色平滑过渡，不再生硬
// 跳变；按下时按钮轻微缩放回弹（TapPressButtonStyle）。只作用点选，
// 不碰滑杆拖动（GuardedSlider 自有液态阻尼）与下滑/横滑手势。
extension Animation {
    /// 点选选中态过渡：短弹簧，落定干脆不拖泥带水
    static var tapSelect: Animation {
        .spring(response: 0.26, dampingFraction: 0.88)
    }
    /// 面板/菜单呼出收起（与玻璃形变同一节奏）
    static var panelSpring: Animation {
        .spring(response: 0.34, dampingFraction: 0.86)
    }
    /// 整页呈现（相册/编辑/设置/样片）：系统呈现动画之上再叠一层
    /// 淡入+轻微上浮落定，页面内容不再硬切出现
    static var pageSpring: Animation {
        .spring(response: 0.38, dampingFraction: 0.9)
    }
}

/// 全 App 统一的出现/消失过渡（面板/菜单/浮层共用，不再各写各的）：
/// 底部面板上浮、顶栏菜单下坠展开、居中浮层淡入缩放。
extension AnyTransition {
    /// 底部面板（胶片抽屉/六点面板/光圈面板）：自底部上浮 + 淡入
    static var panelRise: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .bottom).combined(with: .opacity)
                .combined(with: .scale(scale: 0.96, anchor: .bottom)),
            removal: .move(edge: .bottom).combined(with: .opacity))
    }
    /// 顶栏二级菜单：自顶栏下方展开 + 淡入，收起反向
    static var menuDrop: AnyTransition {
        .asymmetric(
            insertion: .scale(scale: 0.9, anchor: .top).combined(with: .opacity)
                .combined(with: .move(edge: .top)),
            removal: .scale(scale: 0.95, anchor: .top).combined(with: .opacity))
    }
    /// 居中浮层（引导/倒计时）：淡入 + 轻缩放
    static var fadeScale: AnyTransition {
        .scale(scale: 0.94).combined(with: .opacity)
    }
}

/// 整页入场：fullScreenCover/sheet 的系统动画只管容器，内容本身
/// 原先是硬切出现的；这里给内容叠淡入 + 14pt 上浮 + 0.985 缩放
/// 的弹簧落定（落定后为恒等变换，不影响布局/手势/键盘）。
/// 减弱动态效果开启时只做短淡入。重返页面（onAppear 再触发）
/// 不重播：entered 已为 true。
struct PageEntranceModifier: ViewModifier {
    var distance: CGFloat = 16
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(entered ? 1 : 0)
            .scaleEffect(entered || reduceMotion ? 1 : 0.985)
            .offset(y: entered || reduceMotion ? 0 : distance)
            .onAppear {
                withAnimation(reduceMotion ? .easeOut(duration: 0.2)
                                           : .pageSpring) {
                    entered = true
                }
            }
    }
}

extension View {
    /// 页面内容入场过渡（相册/编辑/设置/样片/版本说明统一）
    func pageEntrance(distance: CGFloat = 16) -> some View {
        modifier(PageEntranceModifier(distance: distance))
    }
}

/// 全 App 点选按压反馈：按下轻缩 + 微淡，松手弹簧弹回。
/// 挂在根视图 buttonStyle 上统一生效，不改变各按钮自身布局/热区，
/// 也不拦截长按收藏、横滑、下滑等手势（ButtonStyle 只管按压视觉）。
struct TapPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.tapSelect, value: configuration.isPressed)
    }
}

/// 锐化开关（带文字状态，Fu 要求一眼看明白）：
/// 开 = 橙色「锐化开」；关 = 灰色斜杠「无锐化」。
struct SharpeningToggle: View {
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 6) {
                ZStack {
                    Image(systemName: "wand.and.stars")
                        .font(.subheadline)
                    if !isOn {
                        Capsule()
                            .fill(Color.gray)
                            .frame(width: 20, height: 2)
                            .rotationEffect(.degrees(-38))
                    }
                }
                Text(isOn ? "锐化开" : "无锐化")
                    .font(.subheadline.bold())
            }
            .foregroundStyle(isOn ? Color.sunset : Color.gray)
        }
        .tint(Color.sunset)
        .animation(.tapSelect, value: isOn)
        .accessibilityLabel(isOn ? "锐化开，原生" : "无锐化，油润自然")
    }
}

// MARK: - 液态玻璃（全 App 统一：菜单/抽屉/面板/胶囊/弹窗）
//
// iOS 26 走原生 glassEffect(.regular.interactive())（可交互玻璃带
// 触摸形变高光）；呼出用 glassEffectID 做按钮 -> 面板的液态形变
// 动画。不用 GlassEffectContainer 包裹融合（会拉变形控件）。
// 旧系统统一降级 ultraThinMaterial 磨玻璃 + 高光描边 + 阴影。

struct LiquidGlassModifier: ViewModifier {
    var cornerRadius: CGFloat = 24
    /// 可交互玻璃（按钮/胶囊）：触摸时液态形变，iOS 26 原生手感
    var interactive: Bool = false
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular,
                                in: RoundedRectangle(cornerRadius: cornerRadius,
                                                     style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: cornerRadius,
                                                 style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [Color.appFill.opacity(0.45), Color.appFill.opacity(0.08),
                                                    Color.appFill.opacity(0.25)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        }
    }
}

// 注意：不用 GlassEffectContainer 包主界面/面板——相邻玻璃融合会把
// 胶囊和圆钮拉变形（真机反馈）。每个按钮/菜单/胶囊各自
// glassEffect(.regular.interactive())，点选自带形变高光，互不融合。

/// 玻璃形变标识：同一 id 的按钮与面板之间呼出/收起时液态形变过渡。
/// id 为 nil 时不参与形变（避免按钮与面板同屏时 id 重复）。
struct GlassMorphModifier: ViewModifier {
    var id: String?
    var namespace: Namespace.ID
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), let id {
            content.glassEffectID(id, in: namespace)
        } else {
            content
        }
    }
}

/// 条件玻璃：选中态实色（原生选择样式）时关掉玻璃，未选中走液态玻璃
struct GlassIfModifier: ViewModifier {
    var enabled: Bool
    var cornerRadius: CGFloat = 999
    func body(content: Content) -> some View {
        if enabled {
            content.liquidGlass(cornerRadius: cornerRadius, interactive: true)
        } else {
            content
        }
    }
}

extension View {
    func liquidGlass(cornerRadius: CGFloat = 24, interactive: Bool = false) -> some View {
        modifier(LiquidGlassModifier(cornerRadius: cornerRadius, interactive: interactive))
    }
    func glassMorphID(_ id: String?, in namespace: Namespace.ID) -> some View {
        modifier(GlassMorphModifier(id: id, namespace: namespace))
    }
    func liquidGlassIf(_ enabled: Bool, cornerRadius: CGFloat = 999) -> some View {
        modifier(GlassIfModifier(enabled: enabled, cornerRadius: cornerRadius))
    }
}

// MARK: - 水印 / 时间戳（样式/位置/自定义文字，拍摄与编辑共用）

extension MarkStyle {
    var uiLabel: String {
        switch self {
        case .off: return "关"
        case .watermark: return "水印"
        case .date: return "日期"
        case .both: return "两者"
        }
    }
    var uiShowsWatermark: Bool { self == .watermark || self == .both }
    var uiShowsDate: Bool { self == .date || self == .both }
}

extension MarkPosition {
    var uiLabel: String {
        switch self {
        case .bottomRight: return "右下"
        case .bottomLeft: return "左下"
        case .topRight: return "右上"
        case .topLeft: return "左上"
        }
    }
    var uiAlignment: Alignment {
        switch self {
        case .bottomRight: return .bottomTrailing
        case .bottomLeft: return .bottomLeading
        case .topRight: return .topTrailing
        case .topLeft: return .topLeading
        }
    }
    var uiIsTop: Bool { self == .topRight || self == .topLeft }
    var uiIsLeft: Bool { self == .bottomLeft || self == .topLeft }
}

/// 时间戳默认文字（用户未自定义时）：'26 12 27 橙色日期戳式。
/// 取景叠层每次 body 重渲染都会调它：按本地日期缓存一天，
/// 不再逐帧新建 DateFormatter（其创建是毫秒级开销）。
private let dateStampCacheLock = NSLock()
private var cachedDateStamp: (day: String, text: String)?
func defaultDateStampText() -> String {
    let now = Date()
    let parts = Calendar.current.dateComponents([.year, .month, .day], from: now)
    let day = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    dateStampCacheLock.lock()
    if let cached = cachedDateStamp, cached.day == day {
        dateStampCacheLock.unlock()
        return cached.text
    }
    dateStampCacheLock.unlock()
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = "'\u{2019}'yy MM dd"
    let text = formatter.string(from: now)
    dateStampCacheLock.lock()
    cachedDateStamp = (day, text)
    dateStampCacheLock.unlock()
    return text
}

/// 水印/日期样式 + 位置 + 时间戳文字编辑。改动即写 adj，
/// 取景/编辑预览叠层与导出绘制都读同一 adj，所见即所得。
struct MarkControlsView: View {
    @Binding var adj: FilmAdjustments
    @Environment(\.colorScheme) private var colorScheme
    /// 设置页浅色模式下文字转深色（深色模式保持原白字）
    private var primaryText: Color { colorScheme == .dark ? .white : .black }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("水印 / 日期").font(.subheadline.bold()).foregroundStyle(primaryText)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    ForEach([MarkStyle.off, .watermark, .date, .both], id: \.uiLabel) { style in
                        markSegment(style.uiLabel, selected: adj.markStyle == style) {
                            adj.markStyle = style
                        }
                    }
                }
            }
            if adj.markStyle != .off {
                HStack(spacing: 8) {
                    Text("位置").font(.footnote).foregroundStyle(primaryText.opacity(0.75))
                        .frame(width: 36, alignment: .leading)
                    HStack(spacing: 6) {
                        ForEach([MarkPosition.bottomRight, .bottomLeft,
                                 .topRight, .topLeft], id: \.uiLabel) { position in
                            markSegment(position.uiLabel,
                                        selected: adj.markPosition == position) {
                                adj.markPosition = position
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .transition(.opacity)
            }
            if adj.markStyle.uiShowsDate {
                HStack(spacing: 8) {
                    Text("文字").font(.footnote).foregroundStyle(primaryText.opacity(0.75))
                        .frame(width: 36, alignment: .leading)
                    TextField(defaultDateStampText(), text: $adj.customDateText)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(primaryText)
                        .tint(Color.sunset)
                        .submitLabel(.done)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                    if !adj.customDateText.isEmpty {
                        Button {
                            adj.customDateText = ""
                            Haptics.impact(.light)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(primaryText.opacity(0.55))
                        }
                        .accessibilityLabel("恢复默认日期")
                    }
                }
                Text("留空用当天日期；预览与成片同位置同文字")
                    .font(.caption2).foregroundStyle(primaryText.opacity(0.45))
            }
        }
        .animation(.tapSelect, value: adj.markStyle)
        .animation(.tapSelect, value: adj.markPosition)
    }

    private func markSegment(_ title: String, selected: Bool,
                             action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact(.light)
            withAnimation(.tapSelect) { action() }
        } label: {
            Text(title)
                .font(.footnote.bold())
                .foregroundStyle(selected ? .black : primaryText.opacity(0.85))
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(selected ? Color.sunset : primaryText.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .animation(.tapSelect, value: selected)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "已选" : "")
    }
}

/// 预览叠层：与导出绘制同一位置/文字/配色，实时可见。
/// 调用方把本视图 frame 到实际画面矩形上。
struct MarkPreviewOverlay: View, Equatable {
    var adj: FilmAdjustments

    var body: some View {
        if !adj.originalMode && adj.markStyle != .off {
            ZStack(alignment: adj.markPosition.uiAlignment) {
                Color.clear
                VStack(alignment: adj.markPosition.uiIsLeft ? .leading : .trailing,
                       spacing: 2) {
                    if adj.markStyle.uiShowsWatermark {
                        Text("Lumen Film")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.appPrimaryText.opacity(0.88))
                            .shadow(color: .black.opacity(0.45), radius: 3)
                    }
                    if adj.markStyle.uiShowsDate {
                        Text(adj.customDateText.isEmpty
                             ? defaultDateStampText() : adj.customDateText)
                            .font(.system(size: 15, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(red: 1.0, green: 0.55, blue: 0.1))
                            .shadow(color: Color(red: 1, green: 0.3, blue: 0).opacity(0.8),
                                    radius: 4)
                    }
                }
                .lineLimit(1)
                .padding(14)
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - 导出 JPEG（像素尺寸严格 = 原图，修 439MP）

/// 439MP 根源：UIGraphicsImageRenderer(size:) 默认 format.scale =
/// 屏幕 scale(3)，size 又是像素尺寸，宽高各乘 3、像素数乘 9
/// （48MP -> 约 439MP）。绘制层已固定 format.scale=1；导出后这里
/// 再校验像素尺寸 = 原图，不一致降采样回原图尺寸，绝不存放大图。
enum MarkExportRenderer {
    static func jpeg(processed: CIImage, adj: FilmAdjustments) -> Data? {
        let extent = processed.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite else { return nil }
        let pixelSize = CGSize(width: extent.width.rounded(),
                               height: extent.height.rounded())
        // 水印/日期由 FilmProcessor.drawMarks 统一绘制（format.scale=1）；
        // 这里再做像素尺寸归一化兜底，双保险防 439MP 复发。
        guard let data = FilmProcessor.shared.renderJPEG(processed, adj: adj)
        else { return nil }
        return ExportImageNormalizer.exactPixelSize(data, target: pixelSize)
    }
}

/// 兜底归一化：导出数据像素尺寸与原图不一致（例如上游渲染又乘了
/// scale）时，用 ImageIO 降采样解码回原图尺寸再编码，绝不把
/// 放大图存进相册。尺寸已一致时原样返回、不重编码。
enum ExportImageNormalizer {
    static func exactPixelSize(_ data: Data, target: CGSize) -> Data {
        let targetW = Int(target.width.rounded())
        let targetH = Int(target.height.rounded())
        guard targetW > 0, targetH > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int
        else { return data }
        if width == targetW && height == targetH { return data }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(targetW, targetH)]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary) else { return data }
        if thumb.width == targetW && thumb.height == targetH {
            return UIImage(cgImage: thumb).jpegData(compressionQuality: 0.98) ?? data
        }
        // 宽高比取整差 1px 时按目标尺寸 scale=1 重绘对齐
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(
            size: CGSize(width: targetW, height: targetH), format: format)
            .image { _ in
                UIImage(cgImage: thumb).draw(
                    in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            }
        return image.jpegData(compressionQuality: 0.98) ?? data
    }

    /// 文件缩略图/看图降采样（ImageIO，不全图进内存）
    static func downsampledImage(url: URL, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// 触感反馈（设置页可关）：统一入口，避免各处直调
enum Haptics {
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "setHaptics") as? Bool ?? true
    }
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard enabled else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
    static func success() {
        guard enabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

/// 液态阻尼滑杆（Fu 要求）：拖动时滑块拉长形变、轨道变粗，
/// 数值带阻尼跟随手指（不瞬间跳），松手弹簧落定；
/// 防误触：只有从滑块附近起手才生效，碰旁边不跳值。
struct GuardedSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var tint: Color = Color.sunset
    // 原生 Slider：UIKit 手势方向判定，竖滑让给 ScrollView、
    // 横滑调值。旧自绘 DragGesture(minimumDistance:2) 把竖滑
    // 全吃掉，编辑参数页右侧（滑杆区）上下滑不动、误触多。
    var body: some View {
        Slider(value: $value, in: range)
            .tint(tint)
            .frame(height: 32)
    }
}

// MARK: - 水平仪（取景水平线，CoreMotion 重力方向）

/// 设备倾斜角（度，竖屏正握为 0）。模拟器无传感器时恒为 0，不崩。
final class LevelMonitor: ObservableObject {
    @Published var rollDegrees: Double = 0
    private let motion = CMMotionManager()

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 0.2
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let gravity = data?.gravity else { return }
            // 量化到 0.25° 并节流发布：rollDegrees 是 @Published，
            // 每次发布都会让整个 ContentView body 重算（顶栏/取景/
            // 底部全量 diff）。静止/微抖时不发布；跨过水平阈值
            // （±1° 变色）时立即发布，保证水平判定不迟滞。
            let raw = atan2(gravity.x, -gravity.y) * 180 / Double.pi
            let quantized = (raw * 4).rounded() / 4
            let crossedLevel = (abs(quantized) < 1) != (abs(self.rollDegrees) < 1)
            if crossedLevel || abs(quantized - self.rollDegrees) >= 0.25 {
                self.rollDegrees = quantized
            }
        }
    }

    func stop() {
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
    }
}

/// 九宫格线（静态内容）：Equatable 后父视图重渲染时整棵跳过 diff，
/// 不随相机状态发布反复重建 Path。
struct GridOverlayView: View, Equatable {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                for i in 1...2 {
                    let x = geo.size.width * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: geo.size.height))
                    let y = geo.size.height * CGFloat(i) / 3
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: geo.size.width, y: y))
                }
            }
            .stroke(Color.appPrimaryText.opacity(0.35), lineWidth: 0.7)
        }
    }
}

/// 水平仪线：只依赖量化后的倾角，Equatable 跳过无关重渲染；
/// 中央长线 + 两侧短线，水平时变黄（原生式）。
struct LevelOverlayView: View, Equatable {
    var rollDegrees: Double
    var body: some View {
        let isLevel = abs(rollDegrees) < 1
        return HStack(spacing: 10) {
            Capsule().frame(width: 18, height: 1)
            Capsule().frame(width: 72, height: 1)
            Capsule().frame(width: 18, height: 1)
        }
        .foregroundStyle(isLevel ? Color.sunset.opacity(0.85) : .white.opacity(0.4))
        .rotationEffect(.degrees(-rollDegrees))
        .animation(.easeOut(duration: 0.12), value: rollDegrees)
    }
}


// MARK: - 质感+颗粒（原生摄影风格，拍摄页与编辑页共用）

/// 原生形式：四档横排选项 + 刻度强度滑杆 + 分隔线右侧颗粒圆形开关。
struct TextureControlsView: View {
    @Binding var adj: FilmAdjustments

    var body: some View {
        VStack(spacing: 16) {
            textureStyleRow

            textureIntensityRow
        }
    }

    private var textureStyleRow: some View {
        HStack(spacing: 8) {
            ForEach(TextureStyle.allCases) { style in
                Button {
                    withAnimation(.tapSelect) {
                        // 颗粒档即颗粒开关：选颗粒开颗粒（滑杆调强度），
                        // 从颗粒切走关颗粒，不再有独立颗粒按钮
                        if style == .grain {
                            adj.grainEnabled = true
                            if adj.grain < 0.05 { adj.grain = 0.5 }
                        } else if adj.texture == .grain {
                            adj.grainEnabled = false
                        }
                        adj.texture = style
                    }
                    Haptics.impact(.light)
                } label: {
                    // 图标与文字横向同行一排四等宽，不竖堆
                    HStack(spacing: 5) {
                        Image(systemName: style.icon)
                            .font(.system(size: 16, weight: .medium))
                        Text(style.label)
                            .font(.caption.bold())
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .foregroundStyle(adj.texture == style ? .black : Color.appPrimaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(adj.texture == style ? Color.white
                                    : Color.appFill.opacity(0.10),
                                in: Capsule())
                    .contentShape(Capsule())
                }
                .animation(.tapSelect, value: adj.texture)
                .accessibilityLabel(style.label)
                .accessibilityValue(adj.texture == style ? "已选" : "")
            }
        }
        .animation(.tapSelect, value: adj.texture)
    }

    /// 强度滑杆：柔肤/光晕 0...65% 封顶（UI 显示 0...100），
    /// 颗粒档滑杆直接调颗粒强度 0...100。下方独立颗粒按钮已取消。
    private var textureIntensityRow: some View {
        let isGrain = adj.texture == .grain
        return VStack(spacing: 6) {
            HStack {
                Text(adj.texture.intensityTitle)
                    .font(.caption).foregroundStyle(Color.appPrimaryText.opacity(0.75))
                Spacer()
                if adj.texture != .standard {
                    Text("\(Int(((isGrain ? adj.grain : adj.textureIntensity / 0.65) * 100).rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.appPrimaryText.opacity(0.75))
                }
            }
            VStack(spacing: 2) {
                if isGrain {
                    // 颗粒单滑杆：大小随强度联动，不再分开调
                    GuardedSlider(value: Binding(
                        get: { adj.grain },
                        set: { adj.grain = $0; adj.grainSize = 0.3 + 0.5 * $0 }),
                                  range: 0...1, tint: Color.appPrimaryText)
                } else {
                    GuardedSlider(value: $adj.textureIntensity, range: 0...0.65, tint: Color.appPrimaryText)
                }
                HStack(spacing: 0) {
                    ForEach(0..<21, id: \.self) { i in
                        Capsule()
                            .fill(Color.appFill.opacity(i % 5 == 0 ? 0.55 : 0.28))
                            .frame(width: 1.5, height: i % 5 == 0 ? 9 : 5)
                        if i < 20 { Spacer() }
                    }
                }
                .padding(.horizontal, 2)
            }
            .opacity(adj.texture == .standard ? 0.3 : 1)
            .disabled(adj.texture == .standard)
        }
    }
}

// MARK: - 风格缩略图预缓存（拍摄页：启动/首次打开后台预生成，打开菜单直接取）

/// 全部风格缩略图的内存缓存：只生成一次（192px 小图，十余张内存可忽略），
/// 之后打开抽屉/六点菜单直接取，不再现算。锁保护，任意线程可读可写。
/// 编辑页不用此缓存（缩略图要反映当前照片），走 StyleThumbnailStrip 原路径。
/// 固定样片（打包进 App 的两张图）：样片/拍摄页缩略图只用它，
/// 不从取景器抓帧，避免每次打开都不一样、看不出滤镜差异。
enum FixedSample {
    static func image(named name: String) -> CIImage? {
        guard let ui = UIImage(named: name) else { return nil }
        return CIImage(image: ui)
    }
    static var primary: CIImage? { image(named: "SampleA") }
}

final class StyleThumbnailCache {
    static let shared = StyleThumbnailCache()
    private let lock = NSLock()
    private var images: [String: UIImage] = [:]
    /// 生成时已加载的 LUT 数；LUT 后到（数量变多）时清缓存重生成，
    /// 避免把「无 LUT 版」缩略图永久缓存。
    private var cubeCount = -1
    private init() {}

    func prepare(cubeCount count: Int) {
        lock.lock(); defer { lock.unlock() }
        if count > cubeCount {
            if cubeCount >= 0 { images.removeAll() }
            cubeCount = count
        }
    }

    func cachedImages() -> [String: UIImage] {
        lock.lock(); defer { lock.unlock() }
        return images
    }

    func store(_ newImages: [String: UIImage]) {
        lock.lock(); defer { lock.unlock() }
        for (id, image) in newImages { images[id] = image }
    }

    var isComplete: Bool {
        let cached = cachedImages()
        return FilmStock.all.allSatisfy { cached[$0.id] != nil }
    }

    /// 后台预生成缺失的风格缩略图（启动后/首次打开菜单时调用，重复调用无副作用）
    func prewarm(baseImage: CIImage, adj: FilmAdjustments,
                 cubeCache: [String: CubeLUT]) {
        prepare(cubeCount: cubeCache.count)
        let cached = cachedImages()
        let missing = FilmStock.all.filter { cached[$0.id] == nil }
        guard !missing.isEmpty else { return }
        Task.detached(priority: .utility) {
            let rendered = StyleThumbnailCache.render(
                baseImage: baseImage, stocks: missing,
                adj: adj, cubeCache: cubeCache)
            StyleThumbnailCache.shared.store(rendered)
        }
    }

    /// 用底图逐个风格渲染缩略图（中心裁方、降采样 192px、去颗粒/暗角，干净可辨）
    static func render(baseImage: CIImage, stocks: [FilmStock],
                       adj: FilmAdjustments,
                       cubeCache: [String: CubeLUT]) -> [String: UIImage] {
        var image = baseImage
        let extent = image.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite else { return [:] }
        let side = min(extent.width, extent.height)
        image = image.cropped(to: CGRect(
            x: extent.midX - side / 2, y: extent.midY - side / 2,
            width: side, height: side))
        if side > 192 {
            let scale = 192 / side
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        var thumbAdj = adj
        thumbAdj.grainEnabled = false
        thumbAdj.vignette = 0
        thumbAdj.lightLeak = 0
        thumbAdj.halation = 0          // 缩略图不带红晕，防过红失真
        thumbAdj.exposure = 0
        thumbAdj.contrast = 1
        thumbAdj.saturation = 1
        thumbAdj.paletteTone = 0
        thumbAdj.paletteColor = 0
        thumbAdj.aperture = 16
        thumbAdj.strength = 0.80 // 逐款覆盖为各自默认强度（见下）
        thumbAdj.originalMode = false
        thumbAdj.texture = .standard
        thumbAdj.markStyle = .off
        var result: [String: UIImage] = [:]
        for item in stocks {
            var itemAdj = thumbAdj
            itemAdj.strength = item.defaultStrength
            let lut = item.cubeName.flatMap { cubeCache[$0] }
            let processed = FilmProcessor.shared.process(
                image, stock: item, adj: itemAdj, cubeLUT: lut, seed: 7)
            if let cg = FilmProcessor.shared.context.createCGImage(
                processed, from: processed.extent) {
                result[item.id] = UIImage(cgImage: cg)
            }
        }
        return result
    }
}

/// 收藏风格的唯一状态源：风格条/相机条/三级色彩配置共用同一实例，
/// 星标一改三处立即刷新排序（此前两处各持一份 @AppStorage 同 key，
/// 跨视图不保证刷新，相机条看不到置顶）。持久化仍用同一 UserDefaults
/// key「favoriteStockIDs」（逗号分隔 stock id），旧数据无缝延续。
final class FavoriteStocksStore: ObservableObject {
    static let shared = FavoriteStocksStore()
    @Published private(set) var ids: Set<String>

    private init() {
        let raw = UserDefaults.standard.string(forKey: "favoriteStockIDs") ?? ""
        ids = Set(raw.split(separator: ",").map(String.init))
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// 切换收藏并落盘；返回切换后是否已收藏
    @discardableResult
    func toggle(_ id: String) -> Bool {
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        UserDefaults.standard.set(ids.sorted().joined(separator: ","),
                                  forKey: "favoriteStockIDs")
        return ids.contains(id)
    }

    /// 收藏置顶、其余保持原顺序（稳定分区，不用 sorted 比较器）
    func ordered(_ stocks: [FilmStock]) -> [FilmStock] {
        stocks.filter { ids.contains($0.id) }
            + stocks.filter { !ids.contains($0.id) }
    }
}

/// 旋转取景框图标（照原相机图手绘）：圆角人像框 + 人头肩剪影 +
/// 右上/左下双弯箭头，表示旋转构图方向。
struct RotateFrameIcon: View {
    var active: Bool = false
    var body: some View {
        let color = active ? Color.sunset : Color.white
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(color, lineWidth: 1.8)
                .frame(width: 20, height: 15)
            VStack(spacing: 1) {
                Circle().fill(color).frame(width: 5, height: 5)
                Capsule().fill(color).frame(width: 10, height: 4)
            }
            Image(systemName: "arrow.turn.up.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(color)
                .offset(x: 13, y: -11)
            Image(systemName: "arrow.turn.down.left")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(color)
                .offset(x: -13, y: 11)
        }
        .frame(width: 34, height: 34)
    }
}

extension FilmStock {
    /// 说明文字去掉相机名前缀：大标题（相机条/三级介绍标题）已写相机名，
    /// 下方风格条/色彩配置只留风格说明，不再重复「诺基亚 808 · …」。
    /// note 形如「诺基亚 808 · 墨绿深蔚 · 浓郁」->「墨绿深蔚 · 浓郁」；
    /// 去前缀后与风格名相同（导入 LUT）时返回空串，避免与标题重字。
    var noteWithoutCameraPrefix: String {
        let stripped = strippingCameraPrefix(from: note)
        return stripped == name ? "" : stripped
    }

    /// 通用去前缀：文字以相机名开头时去掉相机名及随后的分隔符
    func strippingCameraPrefix(from text: String) -> String {
        guard !cameraName.isEmpty, text.hasPrefix(cameraName) else { return text }
        var rest = String(text.dropFirst(cameraName.count))
        for separator in [" · ", "·", "：", ":", " "] {
            if rest.hasPrefix(separator) {
                rest = String(rest.dropFirst(separator.count))
                break
            }
        }
        return rest.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - 风格缩略图条（原生相册「风格」式：实时缩略图、居中选中、圆点指示）

/// 每个胶片/风格用当前照片（编辑页）或取景帧（拍摄页）实时生成小缩略图，
/// 名称在上方、底部圆点指示，滑动居中选择，液态玻璃底。
/// 收藏（星标/长按切换，UserDefaults 存 stock id）排在最前面。
struct StyleThumbnailStrip: View {
    @Binding var stock: FilmStock
    var adj: FilmAdjustments
    var cubeCache: [String: CubeLUT]
    /// 缩略图底图（编辑页=当前照片，拍摄页=取景帧快照）；nil 时渐变占位
    var baseImage: CIImage?
    /// 底图刷新令牌（编辑页换图时 +1，重新生成缩略图）
    var refreshToken: Int = 0
    /// 「自定义」按钮回调（打开二维调色板）；nil 时不显示
    var onCustomize: (() -> Void)? = nil
    /// 拍摄页预缓存模式：直接取 StyleThumbnailCache，不现算（编辑页关）
    var precache: Bool = false
    /// 编辑页紧凑模式：标题/缩略图/圆点整体收缩，面板不压图片
    var compact: Bool = false
    /// 大标题写模拟机型名（编辑页：方框下已有风格类型名，不重复）
    var bigTitleUsesCameraName: Bool = false

    @State private var thumbnails: [String: UIImage] = [:]
    /// 收藏状态源（与相机条/三级菜单共用同一实例，改动即时全界面刷新）
    @ObservedObject private var favorites = FavoriteStocksStore.shared

    /// 收藏置顶，其余保持原顺序
    private var orderedStocks: [FilmStock] {
        favorites.ordered(FilmStock.all)
    }

    private func toggleFavorite(_ item: FilmStock, proxy: ScrollViewProxy) {
        var nowFavorite = false
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
            nowFavorite = favorites.toggle(item.id)
        }
        Haptics.impact(.medium)
        // 收藏后滚到最前让用户亲眼看到置顶（此前只重排不滚动，
        // 视口停在原处，置顶发生在看不见的地方，像没生效）；
        // 取消收藏则滚回该风格本身，避免它跳走后找不到。
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                if nowFavorite, let first = orderedStocks.first {
                    proxy.scrollTo(first.id, anchor: .leading)
                } else {
                    proxy.scrollTo(item.id, anchor: .center)
                }
            }
        }
    }

    private var generationKey: String {
        precache ? "precache-\(cubeCache.count)"
            : "\(refreshToken)-\(Int(adj.paletteTone))-\(Int(adj.paletteColor))-\(Int(adj.paletteIntensity))"
    }

    /// 大标题：编辑页写模拟机型名（类型名在方框下已有）；
    /// 拍摄页写风格名（相机名已在相机条出现，不重复）
    private var bigTitle: String {
        bigTitleUsesCameraName ? stock.cameraName : stock.name
    }

    var body: some View {
        VStack(spacing: compact ? 6 : 10) {
            // 名称在上方（原生式），固定高度防跳动/重合
            VStack(spacing: 2) {
                Text(bigTitle)
                    .font(compact ? .subheadline.bold() : .headline)
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .id(bigTitle)
                    .transition(.opacity)
                Text(stock.noteWithoutCameraPrefix.isEmpty
                     ? " " : stock.noteWithoutCameraPrefix)
                    .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .id(stock.id)
                    .transition(.opacity)
            }
            .frame(height: compact ? 32 : 38)
            .animation(.tapSelect, value: stock.id)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: compact ? 9 : 12) {
                        ForEach(orderedStocks) { item in
                            thumbnail(for: item, proxy: proxy)
                                .id(item.id)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
                }
                .onAppear {
                    proxy.scrollTo(stock.id, anchor: .center)
                }
            }
            .frame(height: compact ? 76 : 92)

            // 底部圆点指示（选中点平滑放大/变亮）
            HStack(spacing: 6) {
                ForEach(orderedStocks) { item in
                    Circle()
                        .fill(stock.id == item.id ? Color.appPrimaryText : Color.appFill.opacity(0.3))
                        .frame(width: stock.id == item.id ? 7 : 5,
                               height: stock.id == item.id ? 7 : 5)
                }
            }
            .frame(height: compact ? 7 : 8)
            .animation(.tapSelect, value: stock.id)

            if let onCustomize {
                Button {
                    Haptics.impact(.light)
                    onCustomize()
                } label: {
                    Text("自定义")
                        .font(compact ? .footnote.bold() : .subheadline.bold())
                        .foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, compact ? 18 : 22)
                        .padding(.vertical, compact ? 6 : 8)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
            }
        }
        .task(id: generationKey) { await generateThumbnails() }
    }

    private func thumbnail(for item: FilmStock, proxy: ScrollViewProxy) -> some View {
        let selected = stock.id == item.id
        let isFavorite = favorites.contains(item.id)
        return ZStack(alignment: .topLeading) {
            Button {
                // 点选即生效：直接写 stock，取景预览下一帧就换影调；
                // 不再用滚动位置反推选中，避免滑动吸附把选择顶回去（看似没作用）
                withAnimation(.tapSelect) { stock = item }
                Haptics.impact(.light)
                withAnimation(.tapSelect) {
                    proxy.scrollTo(item.id, anchor: .center)
                }
            } label: {
                VStack(spacing: compact ? 4 : 5) {
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let image = thumbnails[item.id] {
                                Image(uiImage: image)
                                    .resizable().scaledToFill()
                            } else {
                                LinearGradient(
                                    colors: item.isMonochrome
                                        ? [.white, .gray]
                                        : [Color.appFill.opacity(0.35), Color.appFill.opacity(0.12)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)
                            }
                        }
                        .frame(width: compact ? 50 : 60,
                               height: compact ? 50 : 60)
                        .clipShape(RoundedRectangle(cornerRadius: compact ? 12 : 14,
                                                    style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: compact ? 12 : 14,
                                             style: .continuous)
                                .strokeBorder(selected ? Color.white : .white.opacity(0.25),
                                              lineWidth: selected ? 2.5 : 1))
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: compact ? 15 : 17, weight: .bold))
                                .foregroundStyle(.black, Color.appPrimaryText)
                                .offset(x: 5, y: -5)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        }
                    }
                    Text(item.name)
                        .font(.caption2.weight(selected ? .bold : .regular))
                        .foregroundStyle(selected ? Color.appPrimaryText : Color.appPrimaryText.opacity(0.65))
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(width: compact ? 58 : 68, height: 14)
                }
                .opacity(selected ? 1 : 0.8)
                .scaleEffect(selected ? 1 : 0.97)
                .animation(.tapSelect, value: selected)
            }
            .accessibilityLabel(item.name)
            .accessibilityValue(selected ? "已选" : "")
            .onLongPressGesture(minimumDuration: 0.45) {
                toggleFavorite(item, proxy: proxy)
            }

            // 星标不常显：长按收藏后才出现星标（置顶标识），
            // 再长按取消收藏星标消失；不占点按热区、不挡缩略图
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.sunset)
                    .frame(width: 24, height: 24)
                    .background(.black.opacity(0.45), in: Circle())
                    .offset(x: -5, y: -5)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                    .accessibilityLabel("已收藏 \(item.name)，长按取消")
            }
        }
    }

    /// 缩略图来源：拍摄页先取预缓存（齐全直接用，不现算），
    /// 缺失才后台补生成并回填缓存；编辑页按当前照片现生成。
    private func generateThumbnails() async {
        if precache {
            StyleThumbnailCache.shared.prepare(cubeCount: cubeCache.count)
            let cached = StyleThumbnailCache.shared.cachedImages()
            if !cached.isEmpty { thumbnails = cached }
            if StyleThumbnailCache.shared.isComplete { return }
        }
        // 拍摄页固定样片；编辑页才用当前照片
        guard let baseImage = precache ? FixedSample.primary : baseImage else { return }
        let token = refreshToken
        let currentAdj = adj
        let cache = cubeCache
        let useCache = precache
        let stocksToRender = useCache
            ? FilmStock.all.filter {
                StyleThumbnailCache.shared.cachedImages()[$0.id] == nil }
            : FilmStock.all
        guard !stocksToRender.isEmpty else { return }
        let rendered: [String: UIImage] = await Task.detached(priority: .userInitiated) {
            StyleThumbnailCache.render(baseImage: baseImage, stocks: stocksToRender,
                                       adj: currentAdj, cubeCache: cache)
        }.value
        if useCache {
            StyleThumbnailCache.shared.store(rendered)
            thumbnails = StyleThumbnailCache.shared.cachedImages()
        } else {
            // 底图已刷新则丢弃旧结果，避免串图
            guard token == refreshToken, !rendered.isEmpty else { return }
            thumbnails = rendered
        }
    }
}

// MARK: - 样片对比（整页上原始 / 下效果，三预设对应全）

/// 六点面板「样片」整页：固定样片图（SampleA，Fu 指定图）上半页
/// 原始图、下半页效果图，上下等高、图片完整显示居中、留空均衡。
/// 三预设对应全：原生 = 原始图对原生效果（原片 + 锐化）；
/// 油润 = 原始图对无锐化油润（原片不加锐化）；胶片 = 原始图对
/// 当前相机当前风格，相机条 + 风格条补全，全部风格可达。页内可切三预设预览对应效果，不改变当前拍摄预设；
/// 胶片页选相机/风格回写拍摄页（与此前一致）。
struct CameraSampleSheet: View {
    @Binding var stock: FilmStock
    var adj: FilmAdjustments
    var cubeCache: [String: CubeLUT]
    @Environment(\.dismiss) private var dismiss
    @State private var filteredImage: UIImage?
    @State private var isRendering = true
    /// 页内预览的预设（打开时 = 当前拍摄预设，页内切换只预览）
    @State private var sampleMode: SampleMode

    enum SampleMode: String, CaseIterable, Identifiable {
        case native = "原生", oily = "油润", film = "胶片"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .native: return "sun.max.fill"
            case .oily: return "drop.fill"
            case .film: return "film"
            }
        }
    }

    init(stock: Binding<FilmStock>, adj: FilmAdjustments,
         cubeCache: [String: CubeLUT]) {
        _stock = stock
        self.adj = adj
        self.cubeCache = cubeCache
        // 打开即对应当前预设：原片+锐化=原生，原片无锐化=油润，
        // 非原片=胶片（当前相机当前风格）
        _sampleMode = State(initialValue: adj.originalMode
            ? (adj.sharpeningEnabled ? .native : .oily) : .film)
    }

    /// 切预设/相机/风格/强度/锐化/LUT 后重新渲染下半页
    private var renderKey: String {
        "\(sampleMode.rawValue)|\(stock.id)|\(cubeCache.count)|fixed"
            + "|\(Int(adj.strength * 100))|\(adj.sharpeningEnabled)"
    }

    private var headerTitle: String {
        switch sampleMode {
        case .native: return "原生样片"
        case .oily: return "油润样片"
        case .film: return "\(stock.cameraName) 样片"
        }
    }

    private var headerSubtitle: String {
        switch sampleMode {
        case .native: return "上原始 · 下原生效果（原片 + 锐化，HDR 直出）"
        case .oily: return "上原始 · 下油润效果（无锐化，油润自然）"
        case .film: return "上原始 · 下\(stock.cameraName) · \(stock.name)，强度跟随当前模拟强度"
        }
    }

    private var effectTitle: String {
        switch sampleMode {
        case .native: return "原生效果"
        case .oily: return "油润效果（无锐化）"
        case .film: return "\(stock.cameraName) · \(stock.name)"
        }
    }

    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()
            VStack(spacing: 10) {
                header
                presetStrip
                if sampleMode == .film {
                    cameraStrip
                    styleStrip
                }
                // 整页上下对比：上原始、下效果，各占一半等高，
                // 图片完整显示居中，上下留空均衡
                VStack(spacing: 10) {
                    samplePane(title: "原始",
                               image: UIImage(named: "SampleA"))
                    samplePane(title: effectTitle,
                               image: filteredImage)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
            }
            .padding(.top, 14)
            .padding(.bottom, 14)
            .animation(.tapSelect, value: sampleMode)
        }
        .appAppearance()
        .task(id: renderKey) { await renderSamples() }
    }

    /// 半页样片：标题 + 图片居中完整显示（scaledToFit 不裁切）
    private func samplePane(title: String, image: UIImage?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(height: 20, alignment: .leading)
                .id(title)
                .transition(.opacity)
            ZStack {
                Color.appFill.opacity(0.06)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: .center)
                        // 新渲染图到达时淡入替换，不硬切
                        .id(ObjectIdentifier(image))
                        .transition(.opacity)
                } else if isRendering {
                    ProgressView().tint(Color.appPrimaryText)
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(Color.appPrimaryText.opacity(0.35))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.tapSelect, value: title)
        .accessibilityLabel("样片 \(title)")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headerTitle)
                    .font(.title2.bold()).foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .id(headerTitle)
                    .transition(.opacity)
                Text(headerSubtitle)
                    .font(.caption).foregroundStyle(Color.appPrimaryText.opacity(0.6))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .id(headerSubtitle)
                    .transition(.opacity)
            }
            .animation(.tapSelect, value: headerTitle)
            Spacer(minLength: 8)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
                    .frame(width: 36, height: 36)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            .accessibilityLabel("关闭样片")
        }
        .padding(.horizontal, 16)
    }

    /// 三预设切换（页内预览对应效果，不改变当前拍摄预设）
    private var presetStrip: some View {
        HStack(spacing: 8) {
            ForEach(SampleMode.allCases) { mode in
                let selected = sampleMode == mode
                Button {
                    withAnimation(.tapSelect) { sampleMode = mode }
                    Haptics.impact(.light)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mode.icon)
                            .font(.system(size: 13, weight: .semibold))
                        Text(mode.rawValue).font(.subheadline.bold())
                    }
                    .foregroundStyle(selected ? .black : Color.appPrimaryText)
                    .frame(maxWidth: .infinity).padding(.vertical, 9)
                    .background(selected ? Color.white
                                    : Color.appFill.opacity(0.10),
                                in: Capsule())
                    .overlay(Capsule().strokeBorder(
                        selected ? Color.white : Color.appFill.opacity(0.2),
                        lineWidth: 1))
                    .contentShape(Capsule())
                }
                .animation(.tapSelect, value: selected)
                .accessibilityLabel("样片预设 \(mode.rawValue)")
                .accessibilityValue(selected ? "当前" : "")
            }
        }
        .padding(.horizontal, 16)
    }

    /// 相机横滑条：切相机样片跟随（与六点面板相机条同一阵容）
    private var cameraStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FilmStock.cameras) { cameraItem in
                        let selected = stock.cameraID == cameraItem.id
                        Button {
                            withAnimation(.tapSelect) {
                                if let first = FilmStock.stocks(
                                    forCamera: cameraItem.id).first {
                                    stock = first
                                }
                            }
                            Haptics.impact(.light)
                            withAnimation(.tapSelect) {
                                proxy.scrollTo(cameraItem.id, anchor: .center)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "camera.fill")
                                    .font(.system(size: 13, weight: .medium))
                                Text(cameraItem.name)
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                            }
                            .foregroundStyle(selected ? .black : Color.appPrimaryText)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(selected ? Color.white
                                            : Color.appFill.opacity(0.10),
                                        in: Capsule())
                            .contentShape(Capsule())
                        }
                        .id(cameraItem.id)
                        .animation(.tapSelect, value: selected)
                        .accessibilityLabel(cameraItem.name)
                        .accessibilityValue(selected ? "当前" : "")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 2)
            }
            .onAppear { proxy.scrollTo(stock.cameraID, anchor: .center) }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// 风格横滑条：当前相机全部风格可达（阵容跟随 FilmStock，
    /// 不硬编码），点选即渲染对应风格并回写拍摄页
    private var styleStrip: some View {
        let styles = FilmStock.stocks(forCamera: stock.cameraID)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if styles.isEmpty {
                        // 导入 LUT：无内置风格条，显示当前导入名占位
                        Text(stock.name)
                            .font(.subheadline.bold()).foregroundStyle(.black)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(Color.white, in: Capsule())
                    }
                    ForEach(styles) { item in
                        let selected = stock.id == item.id
                        Button {
                            withAnimation(.tapSelect) { stock = item }
                            Haptics.impact(.light)
                            withAnimation(.tapSelect) {
                                proxy.scrollTo(item.id, anchor: .center)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .transition(.scale(scale: 0.4)
                                            .combined(with: .opacity))
                                }
                                Text(item.name)
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                            }
                            .foregroundStyle(selected ? .black : Color.appPrimaryText)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(selected ? Color.sunset
                                            : Color.appFill.opacity(0.10),
                                        in: Capsule())
                            .contentShape(Capsule())
                        }
                        .id(item.id)
                        .animation(.tapSelect, value: selected)
                        .accessibilityLabel(item.name)
                        .accessibilityValue(selected ? "当前" : "")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 2)
            }
            .onAppear { proxy.scrollTo(stock.id, anchor: .center) }
            .onChange(of: stock.cameraID) { _, _ in
                withAnimation(.tapSelect) {
                    proxy.scrollTo(stock.id, anchor: .center)
                }
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// 效果渲染：原生 = 原片 + 锐化；油润 = 原片无锐化；
    /// 胶片 = 当前相机当前风格（锐化跟随当前开关，默认关）。
    /// 颗粒/暗角/漏光/水印关，曝光对比饱和归零，公平对比。
    private func renderSamples() async {
        let stocks = [stock]
        let cache = cubeCache
        let base = FixedSample.primary
        var sampleAdj = adj
        switch sampleMode {
        case .native:
            sampleAdj.originalMode = true
            sampleAdj.sharpeningEnabled = true
        case .oily:
            sampleAdj.originalMode = true
            sampleAdj.sharpeningEnabled = false
        case .film:
            sampleAdj.originalMode = false
            // 锐化跟随当前开关（胶片默认关，用户手动开则样片同步）
            sampleAdj.sharpeningEnabled = adj.sharpeningEnabled
        }
        sampleAdj.grainEnabled = false
        sampleAdj.vignette = 0
        sampleAdj.lightLeak = 0
        sampleAdj.halation = 0
        sampleAdj.exposure = 0
        sampleAdj.contrast = 1
        sampleAdj.saturation = 1
        sampleAdj.paletteTone = 0
        sampleAdj.paletteColor = 0
        sampleAdj.aperture = 16
        sampleAdj.texture = .standard
        sampleAdj.markStyle = .off
        isRendering = true
        let rendered: [String: UIImage] = await Task.detached(
            priority: .userInitiated) {
            Self.render(baseImage: base, stocks: stocks,
                        adj: sampleAdj, cubeCache: cache)
        }.value
        guard !Task.isCancelled else { return }
        if let image = rendered[stocks[0].id] {
            withAnimation(.tapSelect) { filteredImage = image }
        }
        isRendering = false
    }

    /// 底图中心裁 4:3、降采样到 720px 宽后逐风格过管线
    private static func render(baseImage: CIImage?, stocks: [FilmStock],
                               adj: FilmAdjustments,
                               cubeCache: [String: CubeLUT]) -> [String: UIImage] {
        var image = baseImage ?? syntheticTestImage()
        let extent = image.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite else { return [:] }
        let targetAspect: CGFloat = 4 / 3
        let cropWidth = min(extent.width, extent.height * targetAspect)
        let cropHeight = cropWidth / targetAspect
        image = image.cropped(to: CGRect(
            x: extent.midX - cropWidth / 2, y: extent.midY - cropHeight / 2,
            width: cropWidth, height: cropHeight))
        if cropWidth > 720 {
            let scale = 720 / cropWidth
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        var result: [String: UIImage] = [:]
        for item in stocks {
            let lut = item.cubeName.flatMap { cubeCache[$0] }
            var processed = FilmProcessor.shared.process(
                image, stock: item, adj: adj, cubeLUT: lut, seed: 7)
            if let cg = FilmProcessor.shared.context.createCGImage(
                processed, from: processed.extent) {
                result[item.id] = UIImage(cgImage: cg)
            }
        }
        return result
    }

    /// 合成彩色测试图：蓝天/太阳/远山/绿地/红房子/肤色圆/底部色条，
    /// 常用色都占一块，风格差异一眼可辨（取景帧抓不到时用）
    private static func syntheticTestImage() -> CIImage {
        let size = CGSize(width: 720, height: 540)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let uiImage = UIGraphicsImageRenderer(size: size, format: format)
            .image { _ in
                // 天空：深蔚到浅蓝横条渐变
                for i in 0..<30 {
                    let t = CGFloat(i) / 29
                    UIColor(red: 0.10 + 0.55 * t, green: 0.32 + 0.48 * t,
                            blue: 0.85 - 0.05 * t, alpha: 1).setFill()
                    UIRectFill(CGRect(x: 0, y: CGFloat(i) * 10,
                                      width: 720, height: 11))
                }
                // 太阳
                UIColor(red: 1.0, green: 0.62, blue: 0.18, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 560, y: 42,
                                            width: 92, height: 92)).fill()
                // 远山
                UIColor(red: 0.30, green: 0.38, blue: 0.52, alpha: 1).setFill()
                let mountains = UIBezierPath()
                mountains.move(to: CGPoint(x: 0, y: 300))
                mountains.addLine(to: CGPoint(x: 170, y: 150))
                mountains.addLine(to: CGPoint(x: 320, y: 300))
                mountains.addLine(to: CGPoint(x: 470, y: 175))
                mountains.addLine(to: CGPoint(x: 620, y: 300))
                mountains.addLine(to: CGPoint(x: 720, y: 225))
                mountains.addLine(to: CGPoint(x: 720, y: 300))
                mountains.close()
                mountains.fill()
                // 绿地
                for i in 0..<18 {
                    let t = CGFloat(i) / 17
                    UIColor(red: 0.16 + 0.20 * t, green: 0.52 - 0.10 * t,
                            blue: 0.20, alpha: 1).setFill()
                    UIRectFill(CGRect(x: 0, y: 300 + CGFloat(i) * 10,
                                      width: 720, height: 11))
                }
                // 红房子 + 白门窗
                UIColor(red: 0.78, green: 0.20, blue: 0.14, alpha: 1).setFill()
                UIRectFill(CGRect(x: 440, y: 330, width: 180, height: 120))
                UIColor(red: 0.42, green: 0.16, blue: 0.10, alpha: 1).setFill()
                let roof = UIBezierPath()
                roof.move(to: CGPoint(x: 425, y: 330))
                roof.addLine(to: CGPoint(x: 530, y: 262))
                roof.addLine(to: CGPoint(x: 635, y: 330))
                roof.close()
                roof.fill()
                UIColor.white.setFill()
                UIRectFill(CGRect(x: 505, y: 380, width: 48, height: 70))
                UIRectFill(CGRect(x: 462, y: 352, width: 36, height: 36))
                UIRectFill(CGRect(x: 566, y: 352, width: 36, height: 36))
                // 肤色圆 + 青色肩部（看肤色与中性色）
                UIColor(red: 0.10, green: 0.55, blue: 0.58, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 92, y: 392,
                                            width: 176, height: 96)).fill()
                UIColor(red: 0.96, green: 0.76, blue: 0.62, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 128, y: 282,
                                            width: 104, height: 124)).fill()
                UIColor(red: 0.16, green: 0.10, blue: 0.08, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 124, y: 268,
                                            width: 112, height: 52)).fill()
                // 底部色条：红橙黄绿青蓝品红灰白黑
                let bars: [UIColor] = [
                    UIColor(red: 0.90, green: 0.12, blue: 0.12, alpha: 1),
                    UIColor(red: 0.98, green: 0.55, blue: 0.10, alpha: 1),
                    UIColor(red: 0.98, green: 0.85, blue: 0.15, alpha: 1),
                    UIColor(red: 0.15, green: 0.72, blue: 0.28, alpha: 1),
                    UIColor(red: 0.10, green: 0.75, blue: 0.85, alpha: 1),
                    UIColor(red: 0.12, green: 0.30, blue: 0.90, alpha: 1),
                    UIColor(red: 0.85, green: 0.20, blue: 0.70, alpha: 1),
                    UIColor(white: 0.50, alpha: 1),
                    UIColor.white,
                    UIColor.black,
                ]
                let barWidth = 720 / CGFloat(bars.count)
                for (index, color) in bars.enumerated() {
                    color.setFill()
                    UIRectFill(CGRect(x: CGFloat(index) * barWidth, y: 480,
                                      width: barWidth + 1, height: 60))
                }
            }
        if let ci = CIImage(image: uiImage) { return ci }
        return CIImage(color: CIColor(red: 0.20, green: 0.50, blue: 0.80))
            .cropped(to: CGRect(x: 0, y: 0, width: 720, height: 540))
    }
}

// MARK: - 「自定义」二维调色板（原生摄影风格）

/// 正方形点阵渐变板拖动圆点调色调（纵轴）/颜色（横轴），
/// 顶部胶囊显示 色调/颜色/调色板 数值，底部 - 刻度 + 调强度。
/// 板面等比例缩小为正方形居中（不再横向拉长），拖动映射到整个板面。
struct PalettePadView: View {
    @Binding var adj: FilmAdjustments
    /// 编辑页紧凑模式：与风格/质感/调整面板统一高度内
    var compact: Bool = false

    /// 正方形板边长：等比例缩小，编辑页更紧凑
    private var padSide: CGFloat { compact ? 104 : 118 }

    var body: some View {
        VStack(spacing: compact ? 6 : 8) {
            // 顶部数值胶囊（紧凑单行，不溢出）
            HStack(spacing: 10) {
                valueLabel("色调", adj.paletteTone)
                valueLabel("颜色", adj.paletteColor)
                valueLabel("调色板", adj.paletteIntensity)
                Button {
                    withAnimation(.tapSelect) {
                        adj.paletteTone = 0
                        adj.paletteColor = 0
                        adj.paletteIntensity = 100
                    }
                    Haptics.impact(.medium)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.footnote.bold())
                        .foregroundStyle(Color.appPrimaryText.opacity(0.7))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("重置调色板")
            }
            .font(.footnote)
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 12)
            .frame(height: compact ? 28 : 30)
            .liquidGlass(cornerRadius: 999, interactive: true)

            pad

            // 底部 - 刻度 + 调强度（黄色刻度，原生式）
            HStack(spacing: 10) {
                Button {
                    withAnimation(.tapSelect) { adj.paletteIntensity = max(0, adj.paletteIntensity - 5) }
                } label: {
                    Image(systemName: "minus").font(.subheadline.bold())
                        .foregroundStyle(Color.appPrimaryText)
                        .frame(width: 28, height: 24).contentShape(Rectangle())
                }
                .accessibilityLabel("调色板强度减")
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(0..<21, id: \.self) { i in
                            Capsule()
                                .fill(Double(i) * 5 <= adj.paletteIntensity
                                      ? Color.sunset : Color.appFill.opacity(0.3))
                                .frame(width: 2.5, height: i % 5 == 0 ? 14 : 9)
                            if i < 20 { Spacer() }
                        }
                    }
                    .frame(height: 20)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        let ratio = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                        adj.paletteIntensity = (ratio * 100).rounded()
                    })
                }
                .frame(height: 20)
                Button {
                    withAnimation(.tapSelect) { adj.paletteIntensity = min(100, adj.paletteIntensity + 5) }
                } label: {
                    Image(systemName: "plus").font(.subheadline.bold())
                        .foregroundStyle(Color.appPrimaryText)
                        .frame(width: 28, height: 24).contentShape(Rectangle())
                }
                .accessibilityLabel("调色板强度加")
            }
            .padding(.horizontal, 4)
        }
    }

    private func valueLabel(_ title: String, _ value: Double) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(Color.appPrimaryText.opacity(0.65))
            Text("\(Int(value.rounded()))")
                .fontWeight(.bold).monospacedDigit().foregroundStyle(Color.appPrimaryText)
        }
    }

    /// 正方形点阵渐变板：左浅灰、右暖橙、底部压黑（参考原生截图）。
    /// 板面正方形居中，圆点小巧，拖动位置映射到整个板面（边缘即极值）。
    private var pad: some View {
        GeometryReader { geo in
            let side = min(padSide, max(min(geo.size.width, geo.size.height), 1))
            let width = side
            let height = side
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(white: 0.78),
                                 Color(red: 0.98, green: 0.55, blue: 0.12)],
                        startPoint: .leading, endPoint: .trailing))
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(LinearGradient(
                        colors: [.white.opacity(0.25), .clear, .black.opacity(0.88)],
                        startPoint: .top, endPoint: .bottom))
                // 点阵（正方形铺满）
                Canvas { context, canvasSize in
                    let insetX: CGFloat = 16
                    let insetY: CGFloat = 14
                    let cols = 9, rows = 9
                    let stepX = (canvasSize.width - insetX * 2) / CGFloat(cols)
                    let stepY = (canvasSize.height - insetY * 2) / CGFloat(rows)
                    for row in 0...rows {
                        for col in 0...cols {
                            let center = CGPoint(x: insetX + CGFloat(col) * stepX,
                                                 y: insetY + CGFloat(row) * stepY)
                            let rect = CGRect(x: center.x - 1.75, y: center.y - 1.75,
                                              width: 3.5, height: 3.5)
                            context.fill(Path(ellipseIn: rect),
                                         with: .color(.white.opacity(0.75)))
                        }
                    }
                }
                // 拖动圆点：横轴=颜色，纵轴=色调（上正下负），全板面映射
                Circle()
                    .fill(.white)
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
                    .position(x: (adj.paletteColor + 100) / 200 * width,
                              y: (100 - adj.paletteTone) / 200 * height)
            }
            .frame(width: width, height: height)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.appPrimaryText.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 10, y: 5)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let x = min(max(value.location.x, 0), width)
                let y = min(max(value.location.y, 0), height)
                adj.paletteColor = (x / width * 200 - 100).rounded()
                adj.paletteTone = (100 - y / height * 200).rounded()
            })
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .frame(height: padSide)
    }
}

// MARK: - 底部玻璃图标栏（原生相册编辑式：风格/质感/调整）

enum EditPanelTab: String, CaseIterable, Identifiable {
    case style, texture, adjust
    var id: String { rawValue }
    var label: String {
        switch self {
        case .style: return "风格"
        case .texture: return "质感"
        case .adjust: return "调整"
        }
    }
    var icon: String {
        switch self {
        case .style: return "square.grid.3x3.fill"
        case .texture: return "camera.aperture"
        case .adjust: return "slider.horizontal.3"
        }
    }
}

/// 液态玻璃胶囊底栏，选中项上方黄色小三角 + 高亮（参考原生截图）。
/// 编辑页整体收缩：图标/文字/内边距一并缩小，高度让给图片。
struct NativeEditTabBar: View {
    @Binding var selection: EditPanelTab

    var body: some View {
        HStack(spacing: 0) {
            ForEach(EditPanelTab.allCases) { tab in
                Button {
                    withAnimation(.tapSelect) { selection = tab }
                    Haptics.impact(.light)
                } label: {
                    VStack(spacing: 0) {
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 6))
                            .frame(height: 6)
                            .foregroundStyle(Color.sunset)
                            .opacity(selection == tab ? 1 : 0)
                            .scaleEffect(selection == tab ? 1 : 0.5)
                        Image(systemName: tab.icon)
                            .font(.system(size: 17, weight: .medium))
                            .frame(height: 19)
                            .scaleEffect(selection == tab ? 1.08 : 1)
                        Text(tab.label).font(.caption2)
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .frame(height: 12)
                    }
                    .foregroundStyle(selection == tab ? Color.appPrimaryText : Color.appPrimaryText.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .animation(.tapSelect, value: selection)
                .accessibilityLabel(tab.label)
                .accessibilityValue(selection == tab ? "当前" : "")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 2)
        .frame(maxWidth: .infinity)
        // 圆角取栏高一半（24）：999 超高胶囊在液态玻璃下
        // 两端被裁切（Fu 真机：导航两边不完整），24 才是真胶囊
        .liquidGlass(cornerRadius: 24, interactive: true)
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .animation(.tapSelect, value: selection)
    }
}

/// 拍摄画幅（顶栏画幅图标点按循环，原生式）：4:3 / 1:1 / 16:9
enum CaptureAspect: CaseIterable, Equatable {
    case ratio43, ratio32, square, ratio169
    var label: String {
        switch self {
        case .ratio43: return "4:3"
        case .ratio32: return "3:2"
        case .square: return "1:1"
        case .ratio169: return "16:9"
        }
    }
    /// 宽/高（竖屏）
    var value: CGFloat {
        switch self {
        case .ratio43: return 3.0 / 4.0
        case .ratio32: return 2.0 / 3.0
        case .square: return 1
        case .ratio169: return 9.0 / 16.0
        }
    }
    var next: CaptureAspect {
        switch self {
        case .ratio43: return .ratio32
        case .ratio32: return .square
        case .square: return .ratio169
        case .ratio169: return .ratio43
        }
    }
}

/// 拍摄模式：视频（原始录制）/ 照片（胶片）/ Live（防抖+滤镜）
enum CaptureMode: String, CaseIterable {
    case video = "视频", photo = "照片", live = "Live"
}

/// 取景框顶部按钮的二级菜单（防抖/闪光/Live/画幅/格式像素/HDR/常亮灯/视频格式）：
/// 点顶栏按钮在顶栏正下方展开液态玻璃选择卡，一次只开一个、互不重叠；
/// 再点同一按钮或点菜单外区域收起，点其他顶栏按钮直接切换。
enum TopMenu: Equatable, Hashable {
    case stabilization, flash, live, aspect, format, hdr, torch, videoFormat
    /// 选择卡横向锚点：靠左的按钮卡片靠左，靠右的靠右，中间的居中，
    /// 卡片始终在顶栏下方，不压顶栏、不与底部控件重叠
    var alignment: Alignment {
        switch self {
        // HDR 紧跟闪光灯后（顶栏靠左），选择卡同样靠左展开
        case .stabilization, .flash, .torch, .hdr: return .leading
        case .live, .aspect: return .center
        case .format, .videoFormat: return .trailing
        }
    }
    var cardWidth: CGFloat {
        switch self {
        case .videoFormat: return 292
        case .stabilization, .aspect: return 320
        case .format: return 292
        case .flash, .live, .hdr, .torch: return 264
        }
    }
}

/// 拍摄页：按原生相机排布——顶栏小图标、全屏取景（网格/水平仪/变焦胶囊）、
/// ƒ 光圈 / 大快门 / 六点面板、相册缩略图 / 模式胶囊 / 翻转。
/// 防抖放顶栏最前面（与 Live 解耦，独立开关），像素/格式收进顶栏胶囊弹窗。
/// 所有面板/胶囊/弹窗统一液态玻璃，呼出走玻璃形变动画。
struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var levelMonitor = LevelMonitor()
    @State private var stock: FilmStock = FilmStock.all[0]
    @State private var adj = FilmAdjustments()
    @State private var showAlbum = false
    @State private var toast: String?
    @State private var cubeCache: [String: CubeLUT] = [:]
    @State private var focusPoint: CGPoint?
    /// 对焦点成片归一化坐标（扣 aspect-fill 裁切后），
    /// 光圈预览虚化焦点平面用
    @State private var focusImagePoint: CGPoint?
    @State private var appeared = false
    /// 胶片风格抽屉（ƒ 按钮/取景上滑呼出，默认隐藏）
    @State private var showFilmDrawer = false
    /// 六点面板：胶片/质感（默认打开先看到胶片选项）
    @State private var showControlPanel = false
    /// 二级菜单上拉展开三级（相机介绍/色彩/画质/画幅/相机条）
    @State private var controlExpanded = false
    /// 顶栏二级菜单（一次只开一个，见 TopMenu）
    @State private var topMenu: TopMenu?
    /// 拍摄模式（视频=原始录制；照片=胶片；Live=防抖滤镜相机）
    @State private var captureMode: CaptureMode = .photo
    /// ƒ 光圈滑杆面板
    @State private var showAperturePanel = false

    /// 任一菜单/面板打开：底部主界面控件整体隐藏，防透底重合（Fu 反馈）
    private var anyPanelOpen: Bool {
        showFilmDrawer || showControlPanel || topMenu != nil || showGuide
    }
    /// 画幅 / 网格 / 水平仪 / 曝光滑杆（点按对焦后短暂出现，原生式）
    /// 前置与后置同一套画幅（4:3/3:2/1:1/16:9 全开放可切）
    @State private var aspect: CaptureAspect = .ratio43
    /// 实际取景画幅：前置横构图模拟开启且前置时切 4:3 横构图布局
    /// （竖握拍横图，成片由相机层按横构图裁切，不再二次裁切）；
    /// 其余情况用所选画幅。
    private var effectiveAspectValue: CGFloat {
        if camera.frontLandscapeSim && camera.position == .front {
            return 4.0 / 3.0
        }
        return aspect.value
    }
    private var frontLandscapeActive: Bool {
        camera.frontLandscapeSim && camera.position == .front
    }
    // 设置持久化（设置页同 key 读写，改动即时生效）
    @AppStorage("setGrid") private var showGrid = true
    @AppStorage("setLevel") private var showLevel = true
    @AppStorage("setHistogram") private var showHistogram = false
    @AppStorage("setZebra") private var showZebra = false
    @AppStorage("setMirror") private var mirrorFront = true
    @AppStorage("setRetain") private var retainSettings = true
    @AppStorage("setRaw") private var preferRaw = false
    @AppStorage("setResolution") private var preferResolution = 24
    @AppStorage("setLive") private var preferLive = true
    @AppStorage("setStab") private var preferStab = 2
    @AppStorage("setHDR") private var preferHDR = true   // HDR 默认开（Fu 定版）
    @AppStorage("hdrDefaultOn101") private var hdrDefaultOn101 = false
    @AppStorage("setMarkStyle") private var preferMarkStyle = 0   // 水印/时间戳默认关闭
    @AppStorage("markDefaultOff103") private var markDefaultOff103 = false
    @AppStorage("setMarkPosition") private var preferMarkPosition = 0
    @AppStorage("setMarkText") private var preferMarkText = ""
    @AppStorage("setSound") private var shutterSound = true
    @AppStorage("hasSeenGuide") private var hasSeenGuide = false
    @State private var showSettings = false
    /// 样片对比浮层（六点面板「样片」按钮呼出，三预设对应）
    @State private var showSampleSheet = false
    @State private var showGuide = false
    @State private var guidePage = 0
    @State private var histogramBins: [Double] = []
    @State private var toastToken = 0
    @State private var showExposure = false
    @State private var exposureHideToken = 0
    /// 捏合变焦基准倍率
    @State private var pinchBaseZoom: CGFloat?
    /// 左下相册圆钮缩略图（最近拍/导入的一张）
    @State private var lastThumbnail: UIImage?
    /// 风格抽屉：取景帧快照（生成缩略图）与自定义调色板开关
    @State private var drawerSnapshot: CIImage?
    @State private var drawerSnapshotToken = 0
    @State private var drawerShowsPalette = false
    /// 拍后/导入后进入编辑页
    @State private var editingCapture: CapturedPhoto?
    /// 用户导入的 .cube LUT 名（Documents/LUTs）
    @State private var importedLUTNames: [String] = []
    @State private var showLUTImporter = false
    /// 玻璃形变命名空间（按钮 <-> 面板液态形变）
    @Namespace private var glassNamespace
    /// 按住看原图：取景长按期间预览直通原图，松手恢复模拟
    @State private var holdOriginal = false
    /// 定时拍摄：0=关 / 3 / 10 秒（顶栏按钮循环，视频模式不显示）
    @State private var timerSeconds = 0
    /// 倒计时剩余秒数（nil=未在倒计时）
    @State private var countdownRemaining: Int?
    @State private var countdownTask: Task<Void, Never>?
    @State private var livePressTask: Task<Void, Never>?
    @State private var livePressTriggered = false
    /// 收藏状态源（与风格条共用同一实例，星标一改相机条立即置顶刷新）
    @ObservedObject private var favorites = FavoriteStocksStore.shared

    /// 预览参数：锐化只作用成片，取景预览永不带锐化
    private var previewAdj: FilmAdjustments {
        var a = adj
        a.sharpeningEnabled = false
        return a
    }

    private var cubeLUT: CubeLUT? {
        guard let name = stock.cubeName else { return nil }
        return cubeCache[name]
    }

    /// 面板呼出统一液态弹簧（玻璃形变/融合感）
    private var glassSpring: Animation { .panelSpring }

    var body: some View {
        observedView
            // 全 App 点选按压反馈统一（选中态过渡见 Animation.tapSelect）
            .buttonStyle(TapPressButtonStyle())
            // 外观（跟随系统/浅色/深色）全 App 生效，设置页可改
            .appAppearance()
    }

    /// 修饰符链拆分（避免编译器类型检查超时）：每段不超过约 6 个修饰符。
    /// 观察层分四段串联：生命周期 -> 拍摄偏好同步 -> 成片/取景偏好同步 -> 相机状态回写。
    private var observedView: some View {
        cameraStateSyncView
    }

    /// 段 1：生命周期（出现/导入/直方图任务/消失）
    private var lifecycleView: some View {
        presentedView
            .onAppear { handleAppear() }
            .onChange(of: stock.id) { _, _ in
                adj.strength = stock.defaultStrength
                camera.setLiveFilter(stock: stock, adj: adj, cubeLUT: cubeLUT)
                // 颗粒只认质感「颗粒」按钮：切风格不自动开颗粒
                showToast("\(stock.cameraName) · \(stock.name)")
            }
            .task(id: showHistogram) { await histogramLoop() }
            .onDisappear { levelMonitor.stop(); cancelCountdown() }
    }

    /// 段 2：拍摄偏好 -> 相机（镜像/声音/Live/HDR/RAW/像素）
    private var capturePrefsSyncView: some View {
        lifecycleView
            .onChange(of: mirrorFront) { _, v in camera.setMirrorFront(v) }
            .onChange(of: shutterSound) { _, v in camera.shutterSound = v }
            .onChange(of: preferLive) { _, v in
                camera.setLivePhotoEnabled(v)
            }
            .onChange(of: preferHDR) { _, v in camera.hdrEnabled = v }
            .onChange(of: adj.originalMode) { _, v in
                camera.setOriginalMode(v, sharpeningEnabled: adj.sharpeningEnabled)
            }
            .onChange(of: adj.sharpeningEnabled) { _, v in
                camera.setOriginalMode(adj.originalMode, sharpeningEnabled: v)
            }
            .onChange(of: adj) { _, _ in
                camera.setLiveFilter(stock: stock, adj: adj, cubeLUT: cubeLUT)
            }
            .onChange(of: cubeCache.count) { _, _ in
                camera.setLiveFilter(stock: stock, adj: adj, cubeLUT: cubeLUT)
            }
            .onChange(of: adj.aperture) { _, v in
                camera.setAperture(v)
            }
            .onChange(of: preferRaw) { _, v in
                if v && camera.state == .running && !camera.rawSupported {
                    preferRaw = false   // 不支持时开关回弹，不假装已开
                } else if v != camera.rawEnabled { camera.setRawEnabled(v) }
            }
            .onChange(of: preferResolution) { _, v in
                if let target = PhotoResolution(rawValue: v) { camera.setResolution(target) }
            }
    }

    /// 段 3：防抖/日期戳/水印/水平仪偏好同步
    private var outputPrefsSyncView: some View {
        capturePrefsSyncView
            .onChange(of: preferStab) { _, v in
                if let level = LiveStabilizationLevel(rawValue: v) {
                    camera.setStabilization(level)
                }
            }
            .onChange(of: adj.markStyle) { _, v in preferMarkStyle = Self.markStyleCode(v) }
            .onChange(of: adj.markPosition) { _, v in preferMarkPosition = Self.markPositionCode(v) }
            .onChange(of: adj.customDateText) { _, v in preferMarkText = v }
            .onChange(of: showLevel) { _, v in
                if v { levelMonitor.start() } else { levelMonitor.stop() }
            }
    }

    /// 段 4：相机实际状态 -> 偏好回写（顶栏/设置页保持一致）
    private var cameraStateSyncView: some View {
        outputPrefsSyncView
            .onChange(of: camera.rawEnabled) { _, v in if preferRaw != v { preferRaw = v } }
            .onChange(of: camera.resolution) { _, v in preferResolution = v.rawValue }
            .onChange(of: camera.livePhotoEnabled) { _, v in
                preferLive = v
                if !v && topMenu == .stabilization { topMenu = nil }
            }
            .onChange(of: camera.hdrEnabled) { _, v in preferHDR = v }
            .onChange(of: camera.stabilization) { _, v in preferStab = v.rawValue }
            .onChange(of: camera.liveStabilizationUnavailable) { _, unavailable in
                // 照片防抖变不可用时图标隐藏；菜单正开着就一并收起，
                // 不留一个无入口的悬空菜单（视频模式不触发）
                if unavailable && captureMode != .video
                    && topMenu == .stabilization {
                    withAnimation(glassSpring) { topMenu = nil }
                }
            }
            .onChange(of: showAlbum) { _, open in
                if !open { loadLatestAlbumThumbnail() }
            }
    }

    /// 修饰符链拆分：呈现层（sheet / 全屏编辑）
    private var presentedView: some View {
        mainScene
        .fullScreenCover(isPresented: $showAlbum) {
            AlbumView(cubeCache: cubeCache, stock: stock, adj: adj)
                .pageEntrance()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(adj: $adj, onRewatchGuide: {
                withAnimation(.pageSpring) { showSettings = false }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    guidePage = 0
                    withAnimation(glassSpring) { showGuide = true }
                }
            }, onClearCache: { lastThumbnail = nil })
            .pageEntrance(distance: 8)
        }
        .fullScreenCover(item: $editingCapture) { capture in
            EditView(capture: capture, cubeCache: cubeCache, stock: stock, adj: adj)
                .pageEntrance()
        }
        .sheet(isPresented: $showSampleSheet) {
            // 传 stock 绑定：浮层内切相机/风格样片跟随，选风格回写拍摄页；
            // 打开即对应当前预设（原生/油润/胶片），页内可切预览
            CameraSampleSheet(stock: $stock, adj: adj, cubeCache: cubeCache)
                .pageEntrance(distance: 8)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .fileImporter(isPresented: $showLUTImporter,
                      allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data],
                      allowsMultipleSelection: false) { result in
            handleLUTImport(result)
        }
    }

    /// 主场景（取景 + 面板 + 提示），独立子视图便于类型检查
    private var mainScene: some View {
        // 不用 GlassEffectContainer 包主界面：相邻玻璃融合会把
        // 倍数/模式胶囊和圆钮拉变形、快门外圈缺一块（真机反馈）
        ZStack {
                Color.appBackground.ignoresSafeArea()
                // 极淡光晕给底部玻璃一点折射底色，不抢取景
                Circle().fill(Color.sunset.opacity(0.10)).frame(width: 320, height: 320)
                    .blur(radius: 100).offset(x: -150, y: 380)
                    .allowsHitTesting(false)

                GeometryReader { geo in
                    VStack(spacing: 0) {
                        // 层级淡化：一级菜单（顶栏/底部）被二级面板压住时淡化
                        topBar
                            .opacity(showFilmDrawer || showControlPanel || showGuide ? 0.3 : 1)
                            .allowsHitTesting(!(showFilmDrawer || showControlPanel || showGuide))
                        preview(width: geo.size.width,
                                height: max(240, geo.size.height - 58 - 176))
                        bottomControls
                            .opacity(anyPanelOpen ? 0.18 : 1)
                            .allowsHitTesting(!anyPanelOpen)
                    }
                    .animation(glassSpring, value: anyPanelOpen)
                }

                panelOverlays
                countdownOverlay
                toastOverlay
                errorBanner
        }
        // 面板/菜单/浮层显隐统一弹簧：即使个别状态改动没包
        // withAnimation（如 Live 关闭时顺手收防抖菜单、点齿轮
        // 收菜单），过渡也不硬切
        .animation(glassSpring, value: topMenu)
        .animation(glassSpring, value: showFilmDrawer)
        .animation(glassSpring, value: showControlPanel)
        .animation(glassSpring, value: showAperturePanel)
        .animation(glassSpring, value: showGuide)
        .animation(glassSpring, value: toast)
        .animation(glassSpring, value: camera.errorMessage)
    }

    @ViewBuilder private var panelOverlays: some View {
        if let topMenu {
            topMenuPanel(topMenu)
                .transition(.menuDrop)
                .zIndex(7)
        }

        if showFilmDrawer {
            filmDrawer
                .transition(.panelRise)
                .zIndex(5)
        }

        if showControlPanel {
            controlPanel
                .transition(.panelRise)
                .zIndex(6)
        }

        if showAperturePanel {
            aperturePanel
                .transition(.panelRise)
                .zIndex(4)
        }

        if showGuide {
            guideOverlay
                .transition(.fadeScale)
                .zIndex(10)
        }
    }

    @ViewBuilder private var toastOverlay: some View {
        if let toast {
            VStack {
                Text(toast)
                    .font(.footnote).foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 999)
                    .padding(.horizontal, 24)
                    .padding(.top, 64)
                Spacer()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var errorBanner: some View {
        if let message = camera.errorMessage {
            VStack {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.sunset)
                    Text(message).font(.footnote).foregroundStyle(Color.appPrimaryText)
                    Button {
                        withAnimation(glassSpring) { camera.errorMessage = nil }
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.gray)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .liquidGlass(cornerRadius: 20)
                .padding(.horizontal, 20).padding(.top, 70)
                Spacer()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func handleAppear() {
        guard !appeared else { return }
        appeared = true
        BootLog.write("ContentView onAppear, first frame rendered")
        // 1.0.1 起 HDR 默认开：老安装存的关状态一次性拉回开，之后尊重用户选择
        if !hdrDefaultOn101 {
            hdrDefaultOn101 = true
            preferHDR = true
            camera.hdrEnabled = true
        }
        applyPersistedSettings()
        camera.captureAspect = aspect.value
        loadLatestAlbumThumbnail()
        camera.onCapture = { capture in
            Haptics.impact(.medium)
            updateThumbnail(from: capture.orientedImage)
            saveCaptureDirectly(capture)   // 拍完直接保存，不跳编辑页（Fu 反馈）
        }
        camera.onResolutionMessage = { message in showToast(message) }
        camera.onStabilizationMessage = { message in showToast(message) }
        camera.onVideoMessage = { message in showToast(message) }
        // 首帧只渲染 UI；相机/水平仪/LUT 全部延迟异步初始化，失败走错误界面不崩
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            BootLog.write("deferred camera.start")
            camera.start()
            if showLevel { levelMonitor.start() }
            if !hasSeenGuide {
                guidePage = 0
                withAnimation(glassSpring) { showGuide = true }
            }
        }
        // 风格缩略图预缓存：相机与 LUT 就绪后后台预生成全部风格，
        // 打开抽屉/六点菜单直接取缓存，不现算（失败则首次打开时补生成）
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if let fixed = FixedSample.primary {
                StyleThumbnailCache.shared.prewarm(
                    baseImage: fixed, adj: adj, cubeCache: cubeCache)
            }
        }
        DispatchQueue.global(qos: .utility).async {
            var loaded: [String: CubeLUT] = [:]
            for item in FilmStock.all {
                if let name = item.cubeName, let lut = CubeLUT.load(named: name) {
                    loaded[name] = lut
                }
            }
            // 用户导入的 LUT（Documents/LUTs）一并加载
            var imported: [String] = []
            if let docs = FileManager.default.urls(
                for: .documentDirectory, in: .userDomainMask).first {
                let dir = docs.appendingPathComponent("LUTs")
                let files = (try? FileManager.default.contentsOfDirectory(
                    at: dir, includingPropertiesForKeys: nil)) ?? []
                for url in files where url.pathExtension.lowercased() == "cube" {
                    let name = url.deletingPathExtension().lastPathComponent
                    if let lut = CubeLUT.parse(url: url) {
                        loaded[name] = lut
                        imported.append(name)
                    }
                }
            }
            BootLog.write("LUT load done: \(loaded.count)")
            DispatchQueue.main.async {
                cubeCache = loaded
                importedLUTNames = imported.sorted()
            }
        }
    }

    private static func markStyleCode(_ style: MarkStyle) -> Int {
        switch style {
        case .off: return 0
        case .watermark: return 1
        case .date: return 2
        case .both: return 3
        }
    }
    private static func markStyle(fromCode code: Int) -> MarkStyle {
        switch code {
        case 0: return .off
        case 1: return .watermark
        case 3: return .both
        default: return .date
        }
    }
    private static func markPositionCode(_ position: MarkPosition) -> Int {
        switch position {
        case .bottomRight: return 0
        case .bottomLeft: return 1
        case .topRight: return 2
        case .topLeft: return 3
        }
    }
    private static func markPosition(fromCode code: Int) -> MarkPosition {
        switch code {
        case 1: return .bottomLeft
        case 2: return .topRight
        case 3: return .topLeft
        default: return .bottomRight
        }
    }

    /// 左下相册圆钮缩略图：取 APP 内相册最新一张（无则保持占位图标）
    private func loadLatestAlbumThumbnail() {
        DispatchQueue.global(qos: .utility).async {
            let imageExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png"]
            guard let latest = PhotoSaver.AppAlbum.listItems()
                .first(where: { imageExtensions.contains($0.pathExtension.lowercased()) }),
                  let thumb = ExportImageNormalizer.downsampledImage(
                    url: latest, maxPixelSize: 240)
            else { return }
            DispatchQueue.main.async { lastThumbnail = thumb }
        }
    }

    /// 保留设置开：恢复上次格式/像素/Live/防抖/HDR/镜像/声音/水印日期；
    /// 关：每次启动回到默认（原生「保留设置」行为）
    private func applyPersistedSettings() {
        // 1.0.3：水印/时间戳改默认关闭，老用户存的日期戳一次性清掉，
        // 之后在设置里自己开的照常保留
        if !markDefaultOff103 {
            preferMarkStyle = 0
            markDefaultOff103 = true
        }
        if !retainSettings {
            preferRaw = false; preferResolution = 24; preferLive = true
            preferStab = 2; preferHDR = true; preferMarkStyle = 0
            preferMarkPosition = 0; preferMarkText = ""
            showGrid = true; showLevel = true
            showHistogram = false; showZebra = false
        }
        camera.rawEnabled = preferRaw
        camera.resolution = PhotoResolution(rawValue: preferResolution) ?? .mp24
        camera.livePhotoEnabled = preferLive
        camera.stabilization = LiveStabilizationLevel(rawValue: preferStab) ?? .level2
        camera.hdrEnabled = preferHDR
        camera.mirrorFront = mirrorFront
        camera.shutterSound = shutterSound
        adj.markStyle = Self.markStyle(fromCode: preferMarkStyle)
        adj.markPosition = Self.markPosition(fromCode: preferMarkPosition)
        adj.customDateText = preferMarkText
        camera.setOriginalMode(adj.originalMode,
                               sharpeningEnabled: adj.sharpeningEnabled)
        camera.setAperture(adj.aperture)
    }

    /// 直方图小窗数据：开启时每 0.7 秒用取景帧快照后台算亮度分布
    private func histogramLoop() async {
        while showHistogram && !Task.isCancelled {
            if camera.state == .running, let frame = camera.snapshotFrame() {
                let bins: [Double] = await Task.detached(priority: .utility) {
                    var image = frame
                    if image.extent.width > 96 {
                        let scale = 96 / image.extent.width
                        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    }
                    guard let cg = FilmProcessor.shared.context.createCGImage(
                        image, from: image.extent),
                          let cfData = cg.dataProvider?.data else { return [] }
                    let data = cfData as Data
                    let bpp = max(1, cg.bitsPerPixel / 8)
                    var counts = [Double](repeating: 0, count: 32)
                    var i = 0
                    while i + 2 < data.count {
                        let lum = (0.2126 * Double(data[i]) + 0.7152 * Double(data[i + 1])
                                   + 0.0722 * Double(data[i + 2])) / 255
                        counts[min(31, Int(lum * 32))] += 1
                        i += bpp * 4
                    }
                    let peak = counts.max() ?? 1
                    return counts.map { $0 / max(peak, 1) }
                }.value
                // 变化不明显就不发布：histogramBins 每次赋值都会
                // 让整个 ContentView body 重算，静态场景免重渲染
                if !bins.isEmpty,
                   bins.count != histogramBins.count
                    || zip(bins, histogramBins).contains(where: { abs($0 - $1) > 0.02 }) {
                    histogramBins = bins
                }
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
    }

    private var histogramOverlay: some View {
        Canvas { context, size in
            guard !histogramBins.isEmpty else { return }
            let barWidth = size.width / CGFloat(histogramBins.count)
            for (i, value) in histogramBins.enumerated() {
                let height = max(1, CGFloat(value) * size.height)
                let rect = CGRect(x: CGFloat(i) * barWidth,
                                  y: size.height - height,
                                  width: max(1, barWidth - 1), height: height)
                context.fill(Path(rect), with: .color(Color.appPrimaryText.opacity(0.85)))
            }
        }
        .frame(width: 118, height: 44)
        .padding(8)
        .liquidGlass(cornerRadius: 14)
    }

    /// 新手引导：首次打开出现，可跳过，只出现一次（设置页可重看）
    private var guideOverlay: some View {
        let pages: [(String, String, String)] = [
            ("ƒ", "光圈与风格", "点 ƒ 调模拟光圈（仿原生景深）；取景上滑选模拟相机，横滑缩略图换风格"),
            ("camera.aperture", "六点选相机和质感", "点右下六点选原生/油润/胶片预设与模拟相机/质感，上拉展开三级详情"),
            ("doc.on.doc", "RAW 双存", "顶栏 HEIF 胶囊切普通/RAW 与 12/24/48MP；RAW 存模拟成片 + 原片两张"),
            ("gearshape", "设置", "顶栏齿轮里有网格、水平仪、直方图、斑马纹、镜像前置等，都会记住"),
        ]
        return ZStack(alignment: .center) {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 18) {
                HStack {
                    Spacer()
                    Button("跳过") { finishGuide() }
                        .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText.opacity(0.8))
                }
                Text(pages[guidePage].0 == "ƒ" ? "ƒ" : "")
                    .font(.system(size: 44, weight: .medium, design: .serif)).italic()
                    .foregroundStyle(Color.sunset)
                    .frame(height: pages[guidePage].0 == "ƒ" ? 54 : 0)
                if pages[guidePage].0 != "ƒ" {
                    Image(systemName: pages[guidePage].0)
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(Color.sunset)
                        .frame(height: 54)
                }
                Text(pages[guidePage].1).font(.title3.bold()).foregroundStyle(Color.appPrimaryText)
                    .id("guideTitle-\(guidePage)")
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                Text(pages[guidePage].2)
                    .font(.subheadline).foregroundStyle(Color.appPrimaryText.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 66)
                    .id("guideBody-\(guidePage)")
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                HStack(spacing: 6) {
                    ForEach(0..<pages.count, id: \.self) { i in
                        Circle().fill(i == guidePage ? Color.sunset : .white.opacity(0.3))
                            .frame(width: 7, height: 7)
                            .scaleEffect(i == guidePage ? 1.3 : 1)
                    }
                }
                .animation(glassSpring, value: guidePage)
                Button {
                    if guidePage < pages.count - 1 {
                        withAnimation(glassSpring) { guidePage += 1 }
                    } else { finishGuide() }
                } label: {
                    Text(guidePage < pages.count - 1 ? "下一步" : "开始拍摄")
                        .font(.headline).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(Color.sunset, in: Capsule())
                }
            }
            .padding(24)
            .background(Color.appPanel,
                        in: RoundedRectangle(cornerRadius: 32, style: .continuous))
            .liquidGlass(cornerRadius: 32)
            .padding(.horizontal, 28)
            // 引导卡垂直居中（Fu：之前太靠上）
            .simultaneousGesture(swipeDownToDismiss { finishGuide() })
        }
    }

    private func finishGuide() {
        hasSeenGuide = true
        withAnimation(glassSpring) { showGuide = false }
    }

    /// 最近一张缩略图（后台降采样渲染，不卡 UI）
    private func updateThumbnail(from image: CIImage) {
        DispatchQueue.global(qos: .utility).async {
            var thumb = image
            let extent = thumb.extent
            guard extent.width > 0, extent.height > 0,
                  extent.width.isFinite, extent.height.isFinite else { return }
            let side = min(extent.width, extent.height)
            thumb = thumb.cropped(to: CGRect(x: extent.midX - side / 2,
                                             y: extent.midY - side / 2,
                                             width: side, height: side))
            if side > 160 {
                let scale = 160 / side
                thumb = thumb.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            guard let cg = FilmProcessor.shared.context.createCGImage(
                thumb, from: thumb.extent) else { return }
            let ui = UIImage(cgImage: cg)
            DispatchQueue.main.async { lastThumbnail = ui }
        }
    }

    /// 拍完直接保存：套当前模拟（原片直通）中心裁画幅后先存 APP 内
    /// 相册（RAW/Live 一并），不自动进系统相册；用户在相册查看页点
    /// 「保存到系统相册」才导出。编辑改到相册里点图再进。
    private func saveCaptureDirectly(_ capture: CapturedPhoto) {
        let currentStock = stock, currentAdj = adj, lut = cubeLUT
        let hdrOn = camera.hdrEnabled
        showToast("保存中…")
        Task.detached(priority: .userInitiated) {
            // 原生无修改直通系统原文件：不解码、不重编码，
            // P3/HDR gain map/EXIF/Live 配对标识原样保留，
            // 这是与系统相机同画质的唯一路径。条件任一不满足
            // （胶片/油润去锐化/水印/光圈虚化/画幅裁切/手动
            // 镜像）走下方处理管线。
            let cropNeeded: Bool = {
                guard let aspect = capture.cropAspect, aspect > 0 else {
                    return false
                }
                let e = capture.orientedImage.extent
                return e.height > 0
                    && abs(e.width / e.height - aspect) >= 0.01
            }()
            // HDR 关时原文件仍带 gain map，直通会违背开关，走管线剥离
            if hdrOn, currentAdj.originalMode, currentAdj.sharpeningEnabled,
               currentAdj.markStyle == .off, currentAdj.aperture >= 7.9,
               !cropNeeded, capture.originalDataIsDisplayReady,
               let originalData = capture.originalData {
                do {
                    // 原文件已有 GPS 就不写（写了要重编码一代）；
                    // 无 GPS 才把拍摄位置嵌入（0.98 保 gain map）
                    let needsGPS = PhotoSaver.gpsLocation(from: originalData) == nil
                    _ = try PhotoSaver.AppAlbum.save(
                        jpeg: originalData,
                        rawData: capture.rawData,
                        liveMovieURL: capture.liveURL,
                        location: needsGPS
                            ? (capture.location
                               ?? LocationTracker.shared.latestLocation)
                            : nil,
                        filterName: nil,
                        metadata: nil)
                    await MainActor.run {
                        Haptics.success()
                        showToast(capture.rawData != nil
                                  ? "已存 APP 相册（原文件 + RAW）"
                                  : "已存 APP 相册，点相册可导出")
                    }
                } catch {
                    await MainActor.run {
                        showToast("保存失败，请重试")
                    }
                }
                return
            }
            var base = capture.orientedImage
            if let aspect = capture.cropAspect, aspect > 0 {
                let e = base.extent
                let current = e.width / e.height
                if abs(current - aspect) >= 0.01 {
                    let size = current > aspect
                        ? CGSize(width: e.height * aspect, height: e.height)
                        : CGSize(width: e.width, height: e.width / aspect)
                    base = base.cropped(to: CGRect(
                        x: e.midX - size.width / 2, y: e.midY - size.height / 2,
                        width: size.width, height: size.height))
                }
            }
            let processed = FilmProcessor.shared.process(
                base, stock: currentStock, adj: currentAdj, cubeLUT: lut,
                seed: CGFloat.random(in: 0...100), depth: capture.depthImage, portraitMatte: capture.portraitMatteImage, hairMatte: capture.hairMatteImage, glassesMatte: capture.glassesMatteImage,
                focusPoint: capture.focusPoint)
            // gain map 同步裁切；HDR 关不写、开必保留
            var gainMap = hdrOn ? capture.hdrGainMapImage : nil
            if let gain = gainMap, base.extent != capture.orientedImage.extent,
               capture.orientedImage.extent.width > 0,
               capture.orientedImage.extent.height > 0 {
                let sx = gain.extent.width / capture.orientedImage.extent.width
                let sy = gain.extent.height / capture.orientedImage.extent.height
                let e = base.extent
                gainMap = gain.cropped(to: CGRect(
                    x: (e.origin.x - capture.orientedImage.extent.origin.x) * sx
                        + gain.extent.origin.x,
                    y: (e.origin.y - capture.orientedImage.extent.origin.y) * sy
                        + gain.extent.origin.y,
                    width: e.width * sx, height: e.height * sy))
            }
            // 导出像素 = 裁切后原图尺寸（水印绘制 scale=1，见 MarkExportRenderer）
            // HDR 优先 HEIF+gain map（屏幕高亮），失败回退 JPEG
            guard let jpeg = FilmProcessor.shared.renderHEIF(
                    processed, gainMap: gainMap, adj: currentAdj)
                ?? MarkExportRenderer.jpeg(processed: processed,
                                           adj: currentAdj)
            else {
                await MainActor.run { showToast("保存失败，请重试") }
                return
            }
            do {
                // 地点：拍摄瞬间定格的 capture.location（CameraManager
                // 快门时取 LocationTracker 最新定位），无定格时退而取
                // 保存当下最新定位（拍后数秒内，仍是拍摄地点）
                _ = try PhotoSaver.AppAlbum.save(
                    jpeg: jpeg,
                    rawData: capture.rawData,
                    liveMovieURL: capture.liveURL,
                    location: capture.location
                        ?? LocationTracker.shared.latestLocation,
                    // 滤镜名写 EXIF，相册上滑信息卡快速对比
                    filterName: (currentAdj.originalMode
                        ? "原片"
                        : "\(currentStock.cameraName) · \(currentStock.name)"
                            + " · 强度 \(Int((currentAdj.strength * 100).rounded()))%"),
                    // 相机/镜头/ISO/焦距/EV/光圈/快门写回成片 EXIF
                    metadata: capture.metadata)
                await MainActor.run {
                    Haptics.success()
                    showToast(capture.rawData != nil
                              ? "已存 APP 相册（成片 + RAW）"
                              : "已存 APP 相册，点相册可导出")
                }
            } catch {
                await MainActor.run { showToast("保存失败：\(error.localizedDescription)") }
            }
        }
    }

    // MARK: 顶栏二级菜单（统一液态玻璃选择卡，一次只开一个不重叠）

    /// 点顶栏按钮：开对应二级菜单；再点同一按钮收起；点其他按钮直接切换。
    /// 同时关掉底部面板，避免上下菜单重叠。
    private func toggleTopMenu(_ menu: TopMenu) {
        withAnimation(glassSpring) {
            showFilmDrawer = false
            showControlPanel = false
            showAperturePanel = false
            topMenu = topMenu == menu ? nil : menu
        }
        Haptics.impact(.light)
    }

    private func closeTopMenu() {
        withAnimation(glassSpring) { topMenu = nil }
    }

    /// 任何菜单下滑返回上一级/隐藏（Fu 要求）：纵向下滑过阈值
    /// 且纵向占主导才触发，不抢横滑/滑杆；simultaneous 不挡按钮。
    private func swipeDownToDismiss(_ action: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: 30)
            .onEnded { value in
                if value.translation.height > 60,
                   value.translation.height > abs(value.translation.width) {
                    action()
                }
            }
    }

    /// 二级菜单浮层：顶栏高度区域不拦截点按（可直接切换/收起菜单），
    /// 其余区域点按收起；选择卡贴顶栏正下方展开，不压底部控件。
    private func topMenuPanel(_ menu: TopMenu) -> some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                Color.clear.frame(height: 58)
                    .allowsHitTesting(false)
                Color.black.opacity(0.18)
                    .onTapGesture { closeTopMenu() }
            }
            topMenuCard(menu)
                // 菜单间直接切换（点另一个顶栏按钮）时卡片交叉
                // 展开/收起，不再整卡硬换内容
                .id(menu)
                .transition(.menuDrop)
                .simultaneousGesture(swipeDownToDismiss { closeTopMenu() })
                .padding(.top, 66)
                .frame(maxWidth: .infinity, alignment: menu.alignment)
                .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private func topMenuCard(_ menu: TopMenu) -> some View {
        switch menu {
        case .stabilization: stabilizationMenuCard
        case .flash: flashMenuCard
        case .live: liveMenuCard
        case .aspect: aspectMenuCard
        case .format: formatPanelCard
        case .hdr: hdrMenuCard
        case .torch: torchMenuCard
        case .videoFormat: videoFormatMenuCard
        }
    }

    /// 选择卡外壳：标题 + 分段选项 + 说明，统一液态玻璃
    private func menuCard<Content: View>(_ menu: TopMenu, title: String,
                                         note: String? = nil,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.caption.bold())
                .foregroundStyle(Color.appPrimaryText.opacity(0.65))
            content()
            if let note {
                Text(note).font(.caption2)
                    .foregroundStyle(Color.appPrimaryText.opacity(0.55))
            }
        }
        .padding(18)
        .frame(width: menu.cardWidth)
        .background(Color.appPanel,
                    in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .liquidGlass(cornerRadius: 28)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .onTapGesture {}
    }

    /// 分段选项行（单层：不再套外层液态玻璃胶囊底，
    /// 每个选项自带一层底，选中橙底、未选淡底）
    private func menuSegments<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
    }

    private var stabilizationMenuCard: some View {
        menuCard(.stabilization, title: "防抖",
                 note: captureMode == .live
                    ? "Live 相机防抖恒生效，片段与静图同滤镜"
                    : "视频防抖恒生效，4K 60 最高二级，4K 120 关闭") {
            menuSegments {
                ForEach(LiveStabilizationLevel.allCases) { level in
                    segmentButton(level.label,
                                  selected: camera.stabilization == level) {
                        camera.setStabilization(level)
                        closeTopMenu()
                    }
                }
            }
        }
    }

    private var flashMenuCard: some View {
        menuCard(.flash, title: "闪光灯") {
            menuSegments {
                segmentButton("关闭", selected: camera.flashMode == .off) {
                    camera.flashMode = .off
                    showToast("闪光灯关"); closeTopMenu()
                }
                segmentButton("打开", selected: camera.flashMode == .on) {
                    camera.flashMode = .on
                    showToast("闪光灯开"); closeTopMenu()
                }
                segmentButton("自动", selected: camera.flashMode == .auto) {
                    camera.flashMode = .auto
                    showToast("闪光灯自动"); closeTopMenu()
                }
            }
        }
    }

    private var liveMenuCard: some View {
        menuCard(.live, title: "Live Photo",
                 note: "照片 Live；带防抖去 Live 模式拍") {
            menuSegments {
                segmentButton("关闭", selected: !camera.livePhotoEnabled) {
                    camera.setLivePhotoEnabled(false)
                    showToast("Live Photo 关"); closeTopMenu()
                }
                segmentButton("开启", selected: camera.livePhotoEnabled) {
                    camera.setLivePhotoEnabled(true)
                    showToast("Live Photo 开"); closeTopMenu()
                }
            }
        }
    }

    private var aspectMenuCard: some View {
        menuCard(.aspect, title: "画幅",
                 note: camera.position == .front
                    ? "旋转构图竖握拍 4:3，前置专属" : nil) {
            VStack(alignment: .leading, spacing: 10) {
                menuSegments {
                    ForEach(CaptureAspect.allCases, id: \.label) { option in
                        segmentButton(option.label,
                                      selected: !frontLandscapeActive && aspect == option) {
                            if frontLandscapeActive {
                                camera.setFrontLandscapeSim(false)
                            }
                            withAnimation(glassSpring) { aspect = option }
                            camera.captureAspect = option.value
                            showToast("画幅 \(option.label)")
                            closeTopMenu()
                        }
                    }
                }
                if camera.position == .front {
                    menuSegments {
                        segmentButton("竖构图", selected: !frontLandscapeActive) {
                            camera.setFrontLandscapeSim(false)
                            closeTopMenu()
                        }
                        segmentButton("旋转构图 4:3", selected: frontLandscapeActive) {
                            camera.setFrontLandscapeSim(true)
                            showToast("旋转构图 4:3")
                            closeTopMenu()
                        }
                    }
                }
            }
        }
    }

    private var hdrMenuCard: some View {
        menuCard(.hdr, title: "HDR",
                 note: "开：亮堂保留明暗；关：不写 HDR 高光层") {
            menuSegments {
                segmentButton("关闭", selected: !camera.hdrEnabled) {
                    camera.hdrEnabled = false
                    showToast("HDR 关"); closeTopMenu()
                }
                segmentButton("开启", selected: camera.hdrEnabled) {
                    camera.hdrEnabled = true
                    showToast("HDR 开"); closeTopMenu()
                }
            }
        }
    }

    private var torchMenuCard: some View {
        menuCard(.torch, title: "常亮灯") {
            menuSegments {
                segmentButton("关闭", selected: !camera.torchOn) {
                    camera.setTorch(false); closeTopMenu()
                }
                segmentButton("开启", selected: camera.torchOn) {
                    camera.setTorch(true); closeTopMenu()
                }
            }
        }
    }

    private var videoFormatMenuCard: some View {
        menuCard(.videoFormat,
                 title: captureMode == .live ? "Live 格式" : "视频格式",
                 note: captureMode == .live
                    ? "防抖恒生效，滤镜烘入片段；点按照片，长按 Live"
                    : "原始相机录制，不套滤镜；4K 60 防抖最高二级，4K 120 防抖关闭") {
            VStack(alignment: .leading, spacing: 10) {
                menuSegments {
                    ForEach([VideoFormatOption.hd30, .hd60]) { option in
                        segmentButton(option.label,
                                      selected: camera.videoFormat == option) {
                            camera.setVideoFormat(option)
                            closeTopMenu()
                        }
                    }
                }
                menuSegments {
                    ForEach([VideoFormatOption.uhd30, .uhd60, .uhd120]) { option in
                        segmentButton(option.label,
                                      selected: camera.videoFormat == option) {
                            camera.setVideoFormat(option)
                            closeTopMenu()
                        }
                        .disabled(captureMode == .live && option == .uhd120)
                        .opacity(captureMode == .live && option == .uhd120 ? 0.35 : 1)
                    }
                }
                // 视频防抖收进视频格式菜单（顶栏不再单放防抖按钮）；
                // 选防抖不关菜单，可顺手再选格式，点菜单外收起
                Text("防抖").font(.caption.bold())
                    .foregroundStyle(Color.appPrimaryText.opacity(0.65))
                menuSegments {
                    ForEach(LiveStabilizationLevel.allCases) { level in
                        let greyed = captureMode == .video
                            && camera.videoFormat == .uhd120
                        segmentButton(level.label,
                                      selected: greyed
                                        ? level == .off
                                        : camera.stabilization == level) {
                            camera.setStabilization(level)
                        }
                        .disabled(greyed)
                        .opacity(greyed ? 0.35 : 1)
                    }
                }
            }
        }
    }

    /// 顶栏按钮打开态底衬（对应二级菜单展开时高亮）
    private func topButtonBackground(_ menu: TopMenu) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(topMenu == menu ? Color.appFill.opacity(0.16) : Color.clear)
    }

    // MARK: 顶栏（原生小图标一排：闪光 / HDR / Live / 防抖 / 画幅 / 格式像素）

    private var topBar: some View {
        HStack(spacing: 0) {
            if captureMode == .live {
                // Live 顶栏只留防抖 / 格式 / 设置（Fu 构思）
                stabilizationTopButton
                    .transition(.opacity)
                Spacer()
                if camera.isLiveSynthesizing {
                    Text("合成中").font(.caption.bold())
                        .foregroundStyle(Color.sunset)
                        .transition(.opacity)
                }
                videoFormatTopButton
                    .transition(.opacity)
            } else if captureMode == .video {
                // 视频顶栏：闪光灯常亮 + 视频格式；不显示拍照的 Live/画幅/HEIF/HDR
                torchTopButton
                    .transition(.opacity)
                Spacer()
                if camera.isRecording {
                    HStack(spacing: 6) {
                        Circle().fill(.red).frame(width: 10, height: 10)
                        Text(String(format: "%d:%02d", camera.recordingSeconds / 60,
                                    camera.recordingSeconds % 60))
                            .font(.subheadline.bold().monospacedDigit())
                            .foregroundStyle(Color.appPrimaryText)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .transition(.opacity)
                }
                videoFormatTopButton
                    .transition(.opacity)
            } else {
                flashTopButton
                // HDR 图标紧跟闪光灯后边（Fu 2026-12-27）
                hdrTopButton
                liveTopButton
                // 照片模式防抖不开、图标隐藏（Fu 定版）
                aspectTopButton
                formatTopButton
            }

            // 设置齿轮放最后
            settingsTopButton
        }
        .font(.system(size: 19, weight: .medium))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6).padding(.top, 6).padding(.bottom, 4)
        // 防抖图标显隐时其余按钮平滑补位，不跳不留空；
        // 顶栏各图标状态/打开态统一点选过渡，不生硬跳变
        .animation(.tapSelect, value: camera.livePhotoEnabled)
        .animation(.tapSelect, value: camera.liveStabilizationUnavailable)
        .animation(.tapSelect, value: topMenu)
        .animation(.tapSelect, value: camera.hdrEnabled)
        .animation(.tapSelect, value: camera.flashMode)
        .animation(.tapSelect, value: captureMode)
    }

    /// 防抖按钮：点开二级菜单选 关闭/一级/二级/三级。
    /// 照片模式 Live 开才生效（Live 关显示关闭，菜单内说明）；视频恒生效。
    private var stabilizationTopButton: some View {
        // 图标显示实际生效档（封顶/降级后如实显示，不拿偏好档冒充）
        let level = camera.actualStabilization
        return Button {
            toggleTopMenu(.stabilization)
        } label: {
            VStack(spacing: 1) {
                ZStack {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 17, weight: .medium))
                    if level == .off {
                        Image(systemName: "line.diagonal")
                            .font(.system(size: 20, weight: .bold))
                    }
                }
                Text(level.label)
                    .font(.system(size: 9, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(level != .off ? Color.sunset : .gray)
            .frame(width: 42, height: 48)
            .background(topButtonBackground(.stabilization))
            .contentShape(Rectangle())
        }
        .accessibilityLabel("防抖 \(level.label)，点开选择")
    }

    private var torchTopButton: some View {
        Button {
            toggleTopMenu(.torch)
        } label: {
            Image(systemName: camera.torchOn ? "bolt.fill" : "bolt.slash.fill")
                .foregroundStyle(camera.torchOn ? Color.sunset : .gray)
                .frame(width: 42, height: 48)
                .background(topButtonBackground(.torch))
                .contentShape(Rectangle())
        }
        .accessibilityLabel("常亮灯，点开选择")
    }

    private var videoFormatTopButton: some View {
        Button {
            toggleTopMenu(.videoFormat)
        } label: {
            Text(camera.videoFormat.label)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)
                .frame(width: 84, height: 48)
                .background(topButtonBackground(.videoFormat))
                .contentShape(Rectangle())
        }
        .accessibilityLabel("视频格式 \(camera.videoFormat.label)，点开选择")
    }


    /// ƒ 光圈滑杆面板（仿原生景深控制）：f/1.4...f/16 对数刻度
    private var aperturePanel: some View {
        VStack {
            Spacer()
            VStack(spacing: 10) {
                HStack {
                    Text("光圈").font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                    Spacer()
                    Text(String(format: "ƒ/%.1f", adj.aperture))
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(Color.sunset)
                    Button {
                        withAnimation(glassSpring) {
                            adj.aperture = FilmAdjustments().aperture
                        }
                        Haptics.impact(.light)
                    } label: {
                        Label("恢复默认", systemImage: "arrow.counterclockwise")
                            .font(.caption.bold())
                            .foregroundStyle(abs(adj.aperture - FilmAdjustments().aperture) < 0.01
                                             ? Color.appPrimaryText.opacity(0.35) : Color.sunset)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                    }
                    .disabled(abs(adj.aperture - FilmAdjustments().aperture) < 0.01)
                    .accessibilityLabel("光圈恢复默认 ƒ/8")
                    Button {
                        withAnimation(glassSpring) { showAperturePanel = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.appPrimaryText)
                            .frame(width: 30, height: 30)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                    }
                    .accessibilityLabel("关闭光圈")
                }
                HStack(spacing: 12) {
                    Text("ƒ/1.4").font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.6))
                    GuardedSlider(value: Binding(
                        get: { log2(adj.aperture) },
                        set: { adj.aperture = pow(2, $0) }),
                                  range: log2(1.4)...4)
                    Text("ƒ/16").font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.6))
                }
                Text(captureMode == .video
                     ? "视频原始录制，光圈虚化只作用照片"
                     : "取景预览实时虚化（与成片同一管线），f 越小边缘越虚，ƒ/8 以上全清晰")
                    .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.5))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            .background(Color.appPanel,
                        in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .liquidGlass(cornerRadius: 28)
            .padding(.horizontal, 14)
            // 坐在底部控件上方，不遮快门/模式行
            .padding(.bottom, 196)
            .simultaneousGesture(swipeDownToDismiss {
                withAnimation(glassSpring) { showAperturePanel = false }
            })
        }
    }

    private var settingsTopButton: some View {
        Button {
            withAnimation(.pageSpring) {
                topMenu = nil
                showSettings = true
            }
            Haptics.impact(.light)
        } label: {
            Image(systemName: "gearshape.fill")
                .foregroundStyle(Color.appPrimaryText.opacity(0.85))
                .frame(width: 38, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("设置")
    }

    private var flashTopButton: some View {
        Button {
            toggleTopMenu(.flash)
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: camera.flashMode == .off ? "bolt.slash.fill" : "bolt.fill")
                    .foregroundStyle(camera.flashMode == .off ? .gray : Color.sunset)
                if camera.flashMode == .auto {
                    Text("A").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 14, height: 14)
                        .background(Color.white, in: Circle())
                        .offset(x: 6, y: 4)
                }
            }
            .frame(width: 42, height: 48)
            .background(topButtonBackground(.flash))
            .contentShape(Rectangle())
        }
        .accessibilityLabel("闪光灯，点开选择")
    }

    private var liveTopButton: some View {
        Button {
            toggleTopMenu(.live)
        } label: {
            Image(systemName: camera.livePhotoEnabled ? "livephoto" : "livephoto.slash")
                .foregroundStyle(camera.livePhotoEnabled ? Color.sunset : .gray)
                .frame(width: 42, height: 48)
                .background(topButtonBackground(.live))
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Live Photo，点开选择")
    }

    /// 开始倒计时：大数字逐秒显示，结束自动拍（复用 capturePhoto）
    private func startCountdown() {
        cancelCountdown()
        withAnimation(glassSpring) { countdownRemaining = timerSeconds }
        Haptics.impact(.light)
        countdownTask = Task { @MainActor in
            while let remaining = countdownRemaining, remaining > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                guard let current = countdownRemaining else { return }
                if current <= 1 {
                    countdownRemaining = nil
                    countdownTask = nil
                    Haptics.impact(.medium)
                    camera.capturePhoto()
                } else {
                    countdownRemaining = current - 1
                    Haptics.impact(.light)
                }
            }
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        withAnimation(glassSpring) { countdownRemaining = nil }
    }

    /// 倒计时大数字（可点取消按钮，或再点快门取消）
    @ViewBuilder private var countdownOverlay: some View {
        if let countdownRemaining {
            VStack(spacing: 14) {
                Text("\(countdownRemaining)")
                    .font(.system(size: 96, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.appPrimaryText)
                    .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
                    // 逐秒数字缩放淡入，不硬跳
                    .id(countdownRemaining)
                    .transition(.scale(scale: 1.25).combined(with: .opacity))
                Button {
                    cancelCountdown()
                    Haptics.impact(.light)
                    showToast("定时已取消")
                } label: {
                    Text("取消")
                        .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 22).padding(.vertical, 9)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .accessibilityLabel("取消定时拍摄")
            }
            .transition(.fadeScale)
            .animation(glassSpring, value: countdownRemaining)
        }
    }

    private var aspectTopButton: some View {
        Button {
            toggleTopMenu(.aspect)
        } label: {
            VStack(spacing: 1) {
                Image(systemName: frontLandscapeActive
                      ? "rectangle.ratio.4.to.3" : "rectangle.dashed")
                    .font(.system(size: 17, weight: .medium))
                Text(frontLandscapeActive ? "4:3" : aspect.label)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(frontLandscapeActive ? Color.sunset : Color.appPrimaryText)
            .frame(width: 44, height: 48)
            .background(topButtonBackground(.aspect))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(frontLandscapeActive
                            ? "旋转构图 4:3，点开选择画幅" : "画幅 \(aspect.label)，点开选择")
    }

    private var formatTopButton: some View {
        Button {
            toggleTopMenu(.format)
        } label: {
            VStack(spacing: 0) {
                Text(camera.rawEnabled ? "RAW" : "HEIF")
                    .font(.system(size: 13, weight: .bold))
                Text("\(camera.resolution.rawValue)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText.opacity(0.75))
            }
            .foregroundStyle(camera.rawEnabled ? Color.sunset : Color.appPrimaryText)
            .frame(width: 50, height: 48)
            .background(topButtonBackground(.format))
            .contentShape(Rectangle())
        }
        .accessibilityLabel("格式与像素，点开选择")
    }

    /// HDR 开关常驻：开=黄色 HDR，关=灰色 HDR + 斜杠（与其他关闭按钮一致）
    private var hdrTopButton: some View {
        Button {
            toggleTopMenu(.hdr)
        } label: {
            ZStack {
                Text("HDR")
                    .font(.system(size: 13, weight: .bold))
                if !camera.hdrEnabled {
                    Image(systemName: "line.diagonal")
                        .font(.system(size: 24, weight: .bold))
                }
            }
            .foregroundStyle(camera.hdrEnabled ? Color.sunset : .gray)
            .frame(width: 42, height: 48)
            .background(topButtonBackground(.hdr))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(camera.hdrEnabled ? "HDR 开，点开选择" : "HDR 关，点开选择")
    }

    // MARK: 格式像素二级菜单卡（普通/RAW + 12/24/48MP）

    /// 格式弹窗卡片本体（与定位修饰符拆开，避免长链类型检查超时）
    private var formatPanelCard: some View {
        VStack(alignment: .leading, spacing: 14) {
        Text("格式").font(.caption.bold()).foregroundStyle(Color.appPrimaryText.opacity(0.65))
        // 普通 / RAW：每拍可自由切换，RAW 存胶片成片 + 原始 RAW 两张
        menuSegments {
            segmentButton("普通", selected: !camera.rawEnabled) {
                camera.setRawEnabled(false)
                showToast("普通格式（只存胶片成片）")
            }
            segmentButton("RAW", selected: camera.rawEnabled, tint: Color.sunset) {
                camera.setRawEnabled(true)
                showToast(camera.rawEnabled
                          ? "RAW（存胶片成片 + RAW 原片两张）" : "当前不支持 RAW")
            }
            .disabled(!camera.rawSupported)
            .opacity(camera.rawSupported ? 1 : 0.35)
        }

        Text("像素").font(.caption.bold()).foregroundStyle(Color.appPrimaryText.opacity(0.65))
        menuSegments {
            ForEach(PhotoResolution.allCases) { option in
                segmentButton(option.label, selected: camera.resolution == option) {
                    camera.setResolution(option)
                }
                .disabled(camera.isSwitchingResolution || camera.state != .running
                          || Double(option.rawValue) > camera.availableMaxMP + 6)
                .opacity(Double(option.rawValue) > camera.availableMaxMP + 6 ? 0.35 : 1)
            }
            if camera.isSwitchingResolution {
                ProgressView().tint(Color.appPrimaryText).scaleEffect(0.8)
                    .padding(.horizontal, 4)
            }
        }

        // 脚注跟随实际预设/风格：选原生显示「原生」、油润显示「油润」，
        // 胶片显示当前相机 · 风格，不再残留上次风格名（如浓郁直出）
        Text("\(currentLookName) · 当前 \(camera.maxPhotoSizeText)"
             + (camera.lastCaptureInfo.isEmpty ? "" : " · \(camera.lastCaptureInfo)"))
            .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.55))
            .lineLimit(1).minimumScaleFactor(0.8)
            .id(currentLookName)
            .transition(.opacity)
            .animation(.tapSelect, value: currentLookName)
        }
        .padding(18)
        .frame(width: 292)
        .background(Color.appPanel,
                    in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .liquidGlass(cornerRadius: 28)
        .glassMorphID("formatPanel", in: glassNamespace)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .onTapGesture {}
    }

    /// 单层分段选项：选中橙底黑字、未选淡底白字，无外框套内框，
    /// 等宽铺满一行（与 menuSegments 配套，formatPanelCard 同样走这里）
    private func segmentButton(_ title: String, selected: Bool,
                               tint: Color = Color.sunset,
                               action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact(.light)
            withAnimation(.tapSelect) { action() }
        } label: {
            Text(title)
                .font(.subheadline.bold())
                .foregroundStyle(selected ? .black : Color.appPrimaryText.opacity(0.85))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8).padding(.vertical, 9)
                .background(selected ? tint : Color.appFill.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .scaleEffect(selected ? 1 : 0.98)
        }
        .animation(.tapSelect, value: selected)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "已选" : "")
    }

    // MARK: 取景（全屏宽 + 九宫格 + 水平仪 + 变焦胶囊；未就绪玻璃占位）

    private func preview(width: CGFloat, height: CGFloat) -> some View {
        // 不管什么画幅取景框在可用区上下居中（Fu 反馈：不能贴上边）；
        // 前置横构图时 effectiveAspectValue=4/3，取景框变横条居中
        let aspectHeight = width / effectiveAspectValue
        let previewHeight = min(aspectHeight, height)
        return ZStack {
          VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack {
            if camera.state == .running {
                FilmPreviewView(camera: camera, stock: stock,
                                adj: previewAdj, cubeLUT: cubeLUT,
                                zebra: showZebra && captureMode == .photo
                                    && !adj.originalMode && !holdOriginal,
                                // 取景框原生：视频直通原帧；原片直通，但光圈
                                // 虚化开启时走管线，取景实时看出虚化变化；
                                // 按住看原图时长按直通，松手恢复模拟
                                rawPreview: captureMode == .video || holdOriginal
                                    || (captureMode == .photo && adj.originalMode
                                        && adj.aperture >= 7.9),
                                focusPoint: focusImagePoint,
                                hdrPreview: camera.hdrEnabled
                                    && captureMode != .video,
                                reducedPreview: anyPanelOpen)
                // Equatable：参数没变时 SwiftUI 整棵跳过，
                // 不再因无关状态发布反复 updateUIView
                .equatable()
                .transition(.opacity)
            } else {
                placeholder
                    .transition(.opacity)
            }

            if camera.state == .running && captureMode == .photo && !holdOriginal {
                MarkPreviewOverlay(adj: adj)
                    .equatable()
                    .frame(width: width, height: previewHeight)
                    .transition(.opacity)
            }
            if holdOriginal && captureMode == .photo {
                VStack {
                    Text("原图")
                        .font(.caption.bold()).foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .liquidGlass(cornerRadius: 999)
                        .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            if camera.state == .running && showGrid {
                gridOverlay.allowsHitTesting(false)
                    .transition(.opacity)
            }
            if camera.state == .running && showLevel {
                levelOverlay.allowsHitTesting(false)
                    .transition(.opacity)
            }
            if camera.state == .running && showHistogram {
                VStack {
                    HStack { histogramOverlay; Spacer() }
                    Spacer()
                }
                .padding(12)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            if let focusPoint {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.sunset, lineWidth: 1.5)
                    .frame(width: 64, height: 64)
                    .position(focusPoint)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 1.25).combined(with: .opacity))
            }
            if showExposure && camera.state == .running {
                exposureOverlay
                    .transition(.opacity)
            }
            }
            .frame(width: width, height: previewHeight)
            .clipped()
            Spacer(minLength: 0)
          }
        }
        .frame(width: width, height: height)
        .overlay(alignment: .bottom) {
            // 菜单打开时隐藏变焦胶囊，避免和菜单重合（Fu 反馈）
            if !anyPanelOpen && !showAperturePanel {
                zoomCapsule.padding(.bottom, (height - previewHeight) / 2 + 14)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            // 前置双钮（照原相机图）：左=双箭头扩/收视野（广角全幅/
            // 裁切收窄），右=旋转取景框（人像框+双弯箭头，切竖/横构图）。
            // 仅前置照片模式；后置不出现。原前置 1× 胶囊已取消。
            if camera.position == .front && captureMode == .photo
                && camera.state == .running && !anyPanelOpen && !showAperturePanel {
                HStack(spacing: 14) {
                    Button {
                        withAnimation(.tapSelect) {
                            camera.setFrontWide(!camera.frontWide)
                        }
                        Haptics.impact(.light)
                        showToast(camera.frontWide
                                  ? "扩大视野 · 广角全幅"
                                  : "收窄视野 · 裁切放大")
                    } label: {
                        Image(systemName: camera.frontWide
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(camera.frontWide ? Color.sunset : Color.appPrimaryText)
                            .frame(width: 48, height: 48)
                            .background(.black.opacity(0.45), in: Circle())
                            .liquidGlass(cornerRadius: 999, interactive: true)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(camera.frontWide ? "收窄视野" : "扩大视野")
                    Button {
                        withAnimation(glassSpring) {
                            camera.setFrontLandscapeSim(!camera.frontLandscapeSim)
                        }
                        Haptics.impact(.light)
                        showToast(camera.frontLandscapeSim
                                  ? "4:3 构图" : "竖构图 \(aspect.label)")
                    } label: {
                        RotateFrameIcon(active: frontLandscapeActive)
                            .frame(width: 48, height: 48)
                            .background(.black.opacity(0.45), in: Circle())
                            .liquidGlass(cornerRadius: 999, interactive: true)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(frontLandscapeActive
                                        ? "切回竖构图" : "旋转取景框")
                }
                .padding(.bottom, (height - previewHeight) / 2 + 66)
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { location in
            guard camera.state == .running else { return }
            let topInset = (height - previewHeight) / 2
            guard location.y >= topInset, location.y <= topInset + previewHeight else { return }
            // 对焦框立即出现（不等设备回调），点哪框哪
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                focusPoint = location
            }
            Haptics.impact(.light)
            // 取景框坐标 -> 成片坐标：预览 aspect-fill 裁掉
            // 一部分画面，不扣裁切点边缘会对到画面外侧主体
            let frameAspect = width / max(previewHeight, 1)
            let imageAspect = max(camera.previewAspect, 0.1)
            let visibleW = min(1, frameAspect / imageAspect)
            let visibleH = min(1, imageAspect / frameAspect)
            let nx = location.x / max(width, 1)
            let ny = (location.y - topInset) / max(previewHeight, 1)
            let imagePoint = CGPoint(
                x: 0.5 + (nx - 0.5) * visibleW,
                y: 0.5 + (ny - 0.5) * visibleH)
            focusImagePoint = imagePoint
            camera.focus(at: imagePoint)
            // 点按对焦后短暂出现曝光滑杆（原生式），3.5 秒自动收起
            withAnimation(glassSpring) { showExposure = true }
            scheduleExposureHide()
        }
        .gesture(MagnificationGesture()
            .onChanged { value in
                guard camera.state == .running else { return }
                guard !camera.isCapturing else { return }
                if pinchBaseZoom == nil { pinchBaseZoom = camera.zoom }
                camera.setDisplayZoom((pinchBaseZoom ?? 1) * value)
            }
            .onEnded { _ in pinchBaseZoom = nil })
        .simultaneousGesture(DragGesture(minimumDistance: 40)
            .onEnded { value in
                if value.translation.height < -60 && !showFilmDrawer && captureMode != .video {
                    openFilmDrawer()
                    Haptics.impact(.light)
                }
            })
        // 按住看原图：长按 0.3s 后预览直通原图，松手恢复；
        // simultaneous 不抢点按对焦（tap 仍走 onTapGesture）
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.3, maximumDistance: 12)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .onChanged { value in
                    if case .second(true, _) = value,
                       captureMode == .photo, !adj.originalMode, !holdOriginal {
                        withAnimation(.tapSelect) { holdOriginal = true }
                        Haptics.impact(.light)
                    }
                }
                .onEnded { _ in
                    withAnimation(.tapSelect) { holdOriginal = false }
                })
        .animation(glassSpring, value: effectiveAspectValue)
        // 取景就绪/占位、叠层显隐统一淡入淡出，不硬切
        .animation(glassSpring, value: camera.state)
        .animation(.tapSelect, value: holdOriginal)
        .animation(.tapSelect, value: showGrid)
        .animation(.tapSelect, value: showLevel)
        .animation(.tapSelect, value: showHistogram)
    }

    /// 九宫格线（原生三分线，静态 Equatable 视图）
    private var gridOverlay: some View {
        GridOverlayView().equatable()
    }

    /// 水平仪线（只依赖倾角，Equatable 视图）
    private var levelOverlay: some View {
        LevelOverlayView(rollDegrees: levelMonitor.rollDegrees).equatable()
    }

    /// 曝光条 3.5 秒自动收起（点按对焦/双击恢复默认都重新计时）
    private func scheduleExposureHide() {
        exposureHideToken += 1
        let token = exposureHideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
            if exposureHideToken == token {
                withAnimation(glassSpring) {
                    showExposure = false
                    focusPoint = nil
                }
            }
        }
    }

    /// 双击曝光条恢复默认 0（Fu 2026-12-27）
    private func resetExposureBias() {
        withAnimation(.tapSelect) { camera.setExposureBias(0) }
        Haptics.impact(.medium)
        showToast("曝光已恢复默认 0")
        scheduleExposureHide()
    }

    /// 曝光竖滑杆（玻璃胶囊，点按对焦后出现；双击恢复默认 0）
    private var exposureOverlay: some View {
        HStack {
            Spacer()
            VStack(spacing: 6) {
                Image(systemName: "sun.max.fill")
                    .font(.caption2).foregroundStyle(Color.sunset)
                GuardedSlider(value: Binding(
                    get: { Double(camera.exposureBias) },
                    set: { camera.setExposureBias(Float($0)) }), range: -2...2)
                    .frame(width: 112)
                    .rotationEffect(.degrees(-90))
                    .frame(width: 36, height: 112)
                Text(String(format: "%+.1f", camera.exposureBias))
                    .font(.caption2.monospacedDigit()).foregroundStyle(Color.appPrimaryText)
            }
            .padding(.vertical, 9).padding(.horizontal, 4)
            .liquidGlass(cornerRadius: 999, interactive: true)
            .contentShape(Capsule())
            // 双击整条恢复默认 0；与滑杆拖动共存（拖动不触发双击，
            // 双击不抢拖动），不影响点按对焦/捏合/上滑手势
            .gesture(TapGesture(count: 2).onEnded { resetExposureBias() })
            .padding(.trailing, 10)
            .accessibilityElement(children: .contain)
            .accessibilityHint("双击恢复默认曝光 0")
        }
    }

    /// 变焦胶囊 .5 / 1× / 2 / 5（按设备镜头：无超广角不显示 .5，前置只有 1×）
    @ViewBuilder private var zoomCapsule: some View {
        if camera.position == .front {
            // 前置不用 1× 胶囊：扩/收视野+旋转取景框双钮在取景内
            EmptyView()
        } else {
            backZoomCapsule
        }
    }

    private var backZoomCapsule: some View {
        let stops: [CGFloat] = camera.hasUltraWide ? [0.5, 1, 2, 5] : [1, 2, 5]
        return HStack(spacing: 2) {
            ForEach(stops, id: \.self) { stop in
                let selected = abs(camera.zoom - stop) < 0.26
                Button {
                    Haptics.impact(.light)
                    withAnimation(.tapSelect) { camera.setDisplayZoom(stop) }
                } label: {
                    Text(stop == 0.5 ? ".5" : stop == 1 ? "1×" : "\(Int(stop))")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(selected ? Color.sunset : Color.appPrimaryText)
                        .frame(width: 42, height: 42)
                        .background(selected ? Color.appFill.opacity(0.18) : Color.clear,
                                    in: Circle())
                        .contentShape(Circle())
                        .scaleEffect(selected ? 1.08 : 1)
                }
                .animation(.tapSelect, value: selected)
                .accessibilityLabel("变焦 \(stop) 倍")
                .accessibilityValue(selected ? "当前" : "")
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .liquidGlass(cornerRadius: 999, interactive: true)
        .fixedSize()
        .disabled(camera.state != .running)
        .opacity(camera.state == .running ? 1 : 0.45)
    }

    // MARK: 底部（ƒ 风格 / 大快门 / 六点面板 + 相册 / 模式胶囊 / 翻转）

    private var bottomControls: some View {
        VStack(spacing: 12) {
            shutterRow
            modeRow
        }
        .padding(.top, 14).padding(.bottom, 8)
    }

    private var shutterRow: some View {
        HStack {
            // ƒ 光圈只在照片档（Live/视频占位保快门居中）
            if captureMode != .photo {
                Color.clear.frame(width: 58, height: 58)
            } else {
            Button {
                withAnimation(glassSpring) {
                    showFilmDrawer = false
                    showControlPanel = false
                    topMenu = nil
                    showAperturePanel.toggle()
                }
                Haptics.impact(.light)
            } label: {
                Text("ƒ")
                    .font(.system(size: 20, weight: .medium, design: .serif))
                    .italic()
                    .foregroundStyle(showAperturePanel || adj.aperture < 7.9
                                     ? Color.sunset : Color.appPrimaryText)
                    // 斜体 ƒ 顶部右倾、墨迹超出排版框，显式居中并光学左移 1pt 对齐圆心
                    .offset(x: -1)
                    .frame(width: 58, height: 58, alignment: .center)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            .accessibilityLabel("光圈 \(String(format: "ƒ/%.1f", adj.aperture))")
            }

            Spacer()
            // 大快门：照片=白圆，视频=红圆录制键（录制中变方块）
            Button {
                if captureMode == .live {
                    // 点按/长按由下方手势区分，Button 本身不触发
                } else if captureMode == .video {
                    camera.toggleRecording()
                } else if countdownRemaining != nil {
                    // 倒计时中再点快门 = 取消定时
                    cancelCountdown()
                    showToast("定时已取消")
                } else if timerSeconds > 0 {
                    startCountdown()
                } else {
                    camera.capturePhoto()
                }
                Haptics.impact(.medium)
            } label: {
                // 原生式快门：完整外圈环 + 内圆，不用液态玻璃（会缺一块/变形）
                ZStack {
                    Circle().strokeBorder(Color.appPrimaryText, lineWidth: 4)
                        .frame(width: 76, height: 76)
                    if captureMode == .video {
                        if camera.isRecording {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(.red).frame(width: 32, height: 32)
                        } else {
                            Circle().fill(.red).frame(width: 62, height: 62)
                        }
                    } else if captureMode == .live {
                        // Live 橙圈快门（Fu 构思）：点按照片长按 Live
                        Circle().fill(.white).frame(width: 64, height: 64)
                            .overlay(Circle().strokeBorder(
                                Color.sunset, lineWidth: 5)
                                .frame(width: 64, height: 64))
                    } else {
                        Circle().fill(.white).frame(width: 64, height: 64)
                    }
                }
                .frame(width: 80, height: 80)
                .contentShape(Circle())
            }
            .disabled(camera.state != .running || camera.isCapturing
                      || camera.isSwitchingResolution)
            .opacity(camera.state == .running && !camera.isCapturing ? 1 : 0.45)
            .accessibilityLabel(captureMode == .video
                                ? (camera.isRecording ? "停止录制" : "开始录制")
                                : captureMode == .live
                                ? "Live 快门，点按照片长按 Live" : "快门")
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard captureMode == .live,
                              livePressTask == nil,
                              !camera.isCapturing else { return }
                        livePressTriggered = false
                        livePressTask = Task {
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            guard !Task.isCancelled else { return }
                            await MainActor.run {
                                livePressTriggered = true
                                Haptics.impact(.medium)
                                camera.captureLivePhoto()
                            }
                        }
                    }
                    .onEnded { _ in
                        guard captureMode == .live else { return }
                        livePressTask?.cancel()
                        livePressTask = nil
                        if !livePressTriggered, !camera.isCapturing {
                            Haptics.impact(.medium)
                            camera.captureLiveStill()
                        }
                        livePressTriggered = false
                    })

            Spacer()
            // 六点按钮：胶片/质感面板。视频模式原始录制不套滤镜，隐藏此钮占位
            if captureMode == .video {
                Color.clear.frame(width: 58, height: 58)
                    .transition(.opacity)
            } else {
                Button {
                    if !showControlPanel {
                        drawerSnapshot = camera.snapshotFrame()
                        drawerSnapshotToken += 1
                    }
                    withAnimation(glassSpring) {
                        showFilmDrawer = false
                        topMenu = nil
                        showAperturePanel = false
                        showControlPanel.toggle()
                    }
                    Haptics.impact(.light)
                } label: {
                    // 六个点横向两行三列（Fu 2026-12-27）
                    VStack(spacing: 5) {
                        ForEach(0..<2, id: \.self) { _ in
                            HStack(spacing: 5) {
                                ForEach(0..<3, id: \.self) { _ in
                                    Circle().frame(width: 6, height: 6)
                                }
                            }
                        }
                    }
                    .foregroundStyle(showControlPanel || adj.texture != .standard
                                     ? Color.sunset : Color.appPrimaryText)
                    .frame(width: 58, height: 58)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .accessibilityLabel("相机模拟与质感")
                .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 34)
        // 模式切换：快门内圆（白/红/方块）与六点钮平滑过渡
        .animation(glassSpring, value: captureMode)
        .animation(glassSpring, value: camera.isRecording)
    }

    private var modeRow: some View {
        HStack(spacing: 14) {
            // 相册缩略图圆钮：进 App 自带相册（网格选图 -> 编辑页调整）
            Button {
                withAnimation(.pageSpring) { showAlbum = true }
                Haptics.impact(.light)
            } label: {
                Group {
                    if let lastThumbnail {
                        Image(uiImage: lastThumbnail)
                            .resizable().scaledToFill()
                            .id(ObjectIdentifier(lastThumbnail))
                            .transition(.opacity)
                    } else {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Color.appPrimaryText)
                            .frame(width: 52, height: 52)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                    }
                }
                .frame(width: 52, height: 52)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.appPrimaryText.opacity(0.35), lineWidth: 1))
            }
            .accessibilityLabel("相册")

            // 模式胶囊：视频 / 照片 / Live
            HStack(spacing: 2) {
                ForEach(CaptureMode.allCases, id: \.self) { mode in
                    Button {
                        switchMode(mode)
                    } label: {
                        Text(mode.rawValue)
                            .font(.subheadline.bold())
                            .foregroundStyle(captureMode == mode
                                             ? Color.sunset : Color.appPrimaryText.opacity(0.85))
                            .padding(.horizontal, 20).padding(.vertical, 10)
                            .background(captureMode == mode
                                        ? Color.appFill.opacity(0.16) : Color.clear,
                                        in: Capsule())
                            .scaleEffect(captureMode == mode ? 1.04 : 1)
                    }
                    .animation(.tapSelect, value: captureMode)
                    .disabled((camera.isRecording && mode != .video) || camera.isLiveSynthesizing)
                }
            }
            .padding(4)
            .liquidGlass(cornerRadius: 999, interactive: true)
            .fixedSize()

            // 翻转摄像头圆钮
            Button {
                camera.switchCamera()
                Haptics.impact(.light)
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                    .frame(width: 52, height: 52)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            .disabled(camera.isCapturing)
            .opacity(camera.isCapturing ? 0.35 : 1)
            .accessibilityLabel("翻转摄像头")
        }
        .padding(.horizontal, 22)
    }

    private func switchMode(_ mode: CaptureMode) {
        guard mode != captureMode else { return }
        guard !camera.isRecording, !camera.isLiveSynthesizing else {
            showToast("录制中，先停止录制再切换")
            return
        }
        cancelCountdown()   // 切模式取消未完成的定时，视频不生效
        Haptics.impact(.light)
        withAnimation(glassSpring) {
            captureMode = mode
            showFilmDrawer = false
            showControlPanel = false
            topMenu = nil
            showAperturePanel = false
        }
        camera.setLiveFilter(stock: stock, adj: adj, cubeLUT: cubeLUT)
        switch mode {
        case .video: camera.setVideoMode(true)
        case .live: camera.setLiveMode(true)
        case .photo: camera.setVideoMode(false)
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(spacing: 14) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(Color.appPrimaryText.opacity(0.85))
                Text(statusText)
                    .font(.subheadline).foregroundStyle(Color.appPrimaryText.opacity(0.8))
                    .multilineTextAlignment(.center).padding(.horizontal, 30)
                if camera.state == .denied {
                    Button("去系统设置开启相机") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                } else if case .failed = camera.state {
                    Button("重试") {
                        camera.errorMessage = nil
                        camera.start()
                    }
                    .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                    .padding(.horizontal, 24).padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                } else {
                    ProgressView().tint(Color.appPrimaryText)
                }
            }
            .padding(28)
            .liquidGlass(cornerRadius: 30)
            .padding(36)
        }
    }

    private var statusText: String {
        switch camera.state {
        case .idle, .configuring: return "相机启动中…"
        case .requestingPermission: return "等待相机授权…"
        case .running: return ""
        case .denied: return "相机权限未开启"
        case .failed(let reason): return "相机启动失败：\(reason)"
        }
    }

    // MARK: 风格选择（原生式：取消/完成、缩略图条、自定义调色板、底部图标栏）

    private func openFilmDrawer() {
        // 打开时抓一帧取景画面生成各风格实时缩略图
        drawerSnapshot = camera.snapshotFrame()
        drawerSnapshotToken += 1
        drawerShowsPalette = false
        withAnimation(glassSpring) {
            showControlPanel = false
            topMenu = nil
            showFilmDrawer = true
        }
    }

    private func closeFilmDrawer() {
        withAnimation(glassSpring) {
            showFilmDrawer = false
        }
    }

    private var filmDrawer: some View {
        VStack {
            Spacer()
            VStack(spacing: 14) {
                Capsule().fill(Color.appFill.opacity(0.35)).frame(width: 44, height: 5)
                filmDrawerHeader
                filmDrawerContent
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 18)
            .background(Color.appPanel,
                        in: RoundedRectangle(cornerRadius: 34, style: .continuous))
            .liquidGlass(cornerRadius: 34)
            .glassMorphID("filmDrawer", in: glassNamespace)
            .padding(.horizontal, 10).padding(.bottom, 8)
            .simultaneousGesture(swipeDownToDismiss {
                // 下滑返回上一级：调色盘先回风格条，再下滑才关闭
                if drawerShowsPalette {
                    withAnimation(glassSpring) { drawerShowsPalette = false }
                } else { closeFilmDrawer() }
            })
        }
        .background(Color.black.opacity(0.25).ignoresSafeArea()
            .onTapGesture { closeFilmDrawer() })
    }

    private var filmDrawerHeader: some View {
        // 顶栏：取消（玻璃胶囊）/ 风格 / 完成（黄色胶囊）
        HStack {
            Button {
                if drawerShowsPalette {
                    withAnimation(glassSpring) {
                        drawerShowsPalette = false
                    }
                } else {
                    closeFilmDrawer()
                }
            } label: {
                Text("取消").font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            Spacer()
            Text(drawerShowsPalette ? "自定义" : "相机")
                .font(.headline).foregroundStyle(Color.appPrimaryText.opacity(0.85))
            Spacer()
            Button {
                closeFilmDrawer()
                showToast("\(stock.cameraName) · \(stock.name)")
            } label: {
                Text("完成").font(.subheadline.bold()).foregroundStyle(.black)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(Color.sunset, in: Capsule())
            }
        }
    }

    @ViewBuilder private var filmDrawerContent: some View {
        if adj.originalMode {
            Text("\(currentLookName)预设中：相机模拟不生效，切胶片预设后恢复")
                .font(.subheadline).foregroundStyle(Color.sunset)
                .padding(.vertical, 24)
                .transition(.opacity)
        } else if drawerShowsPalette {
            // 自定义二维调色板，取景实时预览
            PalettePadView(adj: $adj)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        } else {
            VStack(spacing: 14) {
                StyleThumbnailStrip(
                    stock: $stock, adj: adj, cubeCache: cubeCache,
                    baseImage: drawerSnapshot, refreshToken: drawerSnapshotToken,
                    onCustomize: {
                        withAnimation(glassSpring) {
                            drawerShowsPalette = true
                        }
                    },
                    precache: true)
                // 模拟强度：拖动时取景预览实时变化
                HStack(spacing: 12) {
                    Text("模拟强度").font(.subheadline).foregroundStyle(Color.appPrimaryText)
                        .frame(width: 76, alignment: .leading)
                    GuardedSlider(value: $adj.strength, range: 0...1, tint: Color.appPrimaryText)
                    Text("\(Int((adj.strength * 100).rounded()))")
                        .font(.caption.monospacedDigit()).foregroundStyle(Color.appPrimaryText.opacity(0.75))
                        .frame(width: 36, alignment: .trailing)
                }
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    // MARK: 六点面板（二级悬停：原生/油润/胶片预设 + 胶片/质感；上拉三级详情）

    private func closeControlPanel() {
        withAnimation(glassSpring) {
            showControlPanel = false
            controlExpanded = false
        }
    }

    private var controlPanel: some View {
        VStack {
            Spacer()
            VStack(spacing: 10) {
                // 拖拽把手：上拉展开三级，下拉收回二级/关闭
                Capsule().fill(Color.appFill.opacity(0.35)).frame(width: 44, height: 5)
                    .frame(maxWidth: .infinity).frame(height: 18)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 24).onEnded { value in
                        withAnimation(glassSpring) {
                            if value.translation.height < -40 {
                                controlExpanded = true
                            } else if value.translation.height > 40 {
                                if controlExpanded { controlExpanded = false }
                                else { closeControlPanel() }
                            }
                        }
                    })
                    .accessibilityLabel(controlExpanded ? "下拉收回" : "上拉展开相机详情")

                // 一键预设（六点菜单顶部一行三等宽）：原生/油润/胶片
                presetRow

                // 三级展开时二级页签淡化（层级淡化）
                controlPanelHeader
                    .opacity(controlExpanded ? 0.45 : 1)

                if adj.originalMode {
                    // 原生/油润预设只留最少项（锐化），防抖/HDR/Live/
                    // 像素/画幅都在主界面顶部调整，不重复堆选项
                    originalPanel
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    // 模拟相机栏在最上（胶片/质感、原图下方），先选相机再调参数
                    cameraStripSection
                        .opacity(controlExpanded ? 0.45 : 1)
                    if controlExpanded {
                        ScrollView(showsIndicators: false) {
                            cameraDetailPanel
                                .padding(.bottom, 4)
                        }
                        .frame(maxHeight: 540)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else {
                        // 胶片页按内容自然高度收紧，不撑满留空缺
                        // （水印/时间戳移走后下方曾空一大块）
                        controlPanelBody
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }

                if !controlExpanded && !adj.originalMode {
                    Text("上拉查看相机详情")
                        .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.45))
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 12)
            .background(Color.appPanel,
                        in: RoundedRectangle(cornerRadius: 34, style: .continuous))
            .liquidGlass(cornerRadius: 34)
            .glassMorphID("controlPanel", in: glassNamespace)
            // 预设切换时面板内容平滑过渡（原生/油润 <-> 胶片）
            .animation(.tapSelect, value: adj.originalMode)
            .animation(.tapSelect, value: controlExpanded)
            .padding(.horizontal, 10).padding(.bottom, 8)
            .gesture(DragGesture(minimumDistance: 40).onEnded { value in
                // 二级悬停时上拉进三级；三级内滚动优先，只在把手下拉收回
                if !adj.originalMode && !controlExpanded && value.translation.height < -60 {
                    withAnimation(glassSpring) { controlExpanded = true }
                } else if !controlExpanded && value.translation.height > 60 {
                    closeControlPanel()
                }
            })
        }
        .background(Color.black.opacity(0.25).ignoresSafeArea()
            .onTapGesture { closeControlPanel() })
    }

    /// 一键预设当前态：原生=原片+锐化+HDR，油润=原片+无锐化+HDR，
    /// 胶片=原片关（恢复上次模拟风格，stock 不动）
    private var activePreset: String? {
        if !adj.originalMode { return "胶片" }
        guard camera.hdrEnabled else { return nil }
        return adj.sharpeningEnabled ? "原生" : "油润"
    }

    /// 当前实际影调名（格式脚注/提示共用）：原生/油润按预设，
    /// 胶片按当前相机 · 风格；HDR 关时原片仍按锐化分原生/油润
    private var currentLookName: String {
        if adj.originalMode {
            return adj.sharpeningEnabled ? "原生" : "油润"
        }
        return "\(stock.cameraName) · \(stock.name)"
    }

    private var presetRow: some View {
        HStack(spacing: 8) {
            presetButton("原生", icon: "sun.max.fill")
            presetButton("油润", icon: "drop.fill")
            presetButton("胶片", icon: "film")
        }
    }

    private func presetButton(_ title: String, icon: String) -> some View {
        let selected = activePreset == title
        return Button {
            applyPreset(title)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                Text(title).font(.subheadline.bold())
            }
            .foregroundStyle(selected ? .black : Color.appPrimaryText)
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(selected ? Color.white : Color.appFill.opacity(0.10),
                        in: Capsule())
            .overlay(Capsule().strokeBorder(
                selected ? Color.white : Color.appFill.opacity(0.2), lineWidth: 1))
            .contentShape(Capsule())
            .scaleEffect(selected ? 1.03 : 1)
        }
        .animation(.tapSelect, value: selected)
        .accessibilityLabel("预设 \(title)")
        .accessibilityValue(selected ? "当前" : "")
    }

    /// 点按预设即生效：只写 adj/camera 现有状态，同步走现有 onChange
    /// （originalMode/sharpeningEnabled -> setOriginalMode，hdrEnabled -> 偏好回写）
    private func applyPreset(_ title: String) {
        withAnimation(.tapSelect) {
            switch title {
            case "原生":
                adj.sharpeningEnabled = true
                adj.originalMode = true
                camera.hdrEnabled = true
                controlExpanded = false
            case "油润":
                adj.sharpeningEnabled = false
                adj.originalMode = true
                camera.hdrEnabled = true
                controlExpanded = false
            default:   // 胶片：恢复上次模拟风格，锐化默认关（油润）
                adj.originalMode = false
                // 切到胶片强制默认关锐化；之后仍可在三级画质手动开，
                // 下次再点胶片预设会再次回到默认关
                adj.sharpeningEnabled = false
            }
        }
        Haptics.impact(.medium)
        showToast(title == "胶片"
                  ? "胶片：\(stock.cameraName) · \(stock.name)，无锐化"
                  : title == "原生" ? "原生：锐化开，HDR 开"
                  : "油润：无锐化，HDR 开")
    }

    /// 页签行：当前预设标题 + 样片 + 关闭。原生/油润/胶片三预设下
    /// 都不出现原片开关/按钮（Fu 2026-12-27）：切换只走上方三预设，
    /// 胶片里也不要原片开关。
    private var controlPanelHeader: some View {
        HStack(spacing: 8) {
            Text(adj.originalMode
                 ? (adj.sharpeningEnabled ? "原生" : "油润")
                 : "胶片 · 质感")
                .font(.headline).foregroundStyle(Color.appPrimaryText)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                .id(currentLookName)
                .transition(.opacity)
                .animation(.tapSelect, value: currentLookName)

            Spacer(minLength: 0)

            // 样片：三预设对应全（原生/油润/胶片当前相机当前风格，
            // 胶片全部风格可达），打开即对应当前预设
            Button {
                Haptics.impact(.light)
                withAnimation(.pageSpring) { showSampleSheet = true }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 13, weight: .semibold))
                    Text("样片").font(.subheadline.bold())
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .foregroundStyle(Color.appPrimaryText)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .liquidGlass(cornerRadius: 999, interactive: true)
                .contentShape(Capsule())
            }
            .accessibilityLabel("样片对比，上原始下效果")

            Button { closeControlPanel() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
                    .frame(width: 36, height: 36)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            .accessibilityLabel("关闭面板")
        }
        .animation(.tapSelect, value: adj.originalMode)
    }

    /// 胶片与质感合并一页：风格/强度/质感/颗粒/导入 LUT
    private var controlPanelBody: some View {
        VStack(spacing: 10) {
            StyleThumbnailStrip(
                stock: $stock, adj: adj, cubeCache: cubeCache,
                baseImage: drawerSnapshot, refreshToken: drawerSnapshotToken,
                precache: true)
            strengthRow
            TextureControlsView(adj: $adj)
            importedLUTSection
        }
    }

    /// 导入 LUT：文件选择导入 .cube，列表可选可删
    private var importedLUTSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("导入 LUT").font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                Spacer()
                Button {
                    showLUTImporter = true
                    Haptics.impact(.light)
                } label: {
                    Label("导入 .cube", systemImage: "plus.circle.fill")
                        .font(.caption.bold()).foregroundStyle(Color.sunset)
                }
            }
            if importedLUTNames.isEmpty {
                Text("还没有导入的 LUT，点右上角从「文件」选 .cube")
                    .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.5))
            } else {
                ForEach(importedLUTNames, id: \.self) { name in
                    HStack(spacing: 10) {
                        Button {
                            withAnimation(.tapSelect) {
                                stock = FilmStock.importedLUT(name: name)
                            }
                            Haptics.impact(.light)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: stock.cubeName == name
                                      && stock.cameraID == "custom"
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(Color.sunset)
                                Text(name).font(.subheadline).foregroundStyle(Color.appPrimaryText)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Button {
                            deleteImportedLUT(name: name)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                        }
                        .accessibilityLabel("删除 \(name)")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.appFill.opacity(0.07),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }

    private func handleLUTImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let source = urls.first else {
            if case .failure = result { showToast("导入失败，请重试") }
            return
        }
        let name = source.deletingPathExtension().lastPathComponent
        guard source.pathExtension.lowercased() == "cube" else {
            showToast("只支持 .cube 文件")
            return
        }
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        guard let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("LUTs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("\(name).cube")
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: source, to: dest)
        } catch {
            showToast("导入失败：\(error.localizedDescription)")
            return
        }
        guard let lut = CubeLUT.parse(url: dest) else {
            try? FileManager.default.removeItem(at: dest)
            showToast("这个 .cube 解析不了（需 LUT_3D_SIZE）")
            return
        }
        cubeCache[name] = lut
        if !importedLUTNames.contains(name) {
            importedLUTNames.append(name)
            importedLUTNames.sort()
        }
        stock = FilmStock.importedLUT(name: name)
        showToast("已导入并应用 \(name)")
    }

    private func deleteImportedLUT(name: String) {
        if let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(
                at: docs.appendingPathComponent("LUTs/\(name).cube"))
        }
        cubeCache[name] = nil
        importedLUTNames.removeAll { $0 == name }
        if stock.cameraID == "custom" && stock.cubeName == name {
            stock = FilmStock.all[0]
        }
        showToast("已删除 \(name)")
    }

    private var strengthRow: some View {
        HStack(spacing: 12) {
            Text("模拟强度").font(.subheadline).foregroundStyle(Color.appPrimaryText)
                .lineLimit(1)
                .frame(width: 76, alignment: .leading)
            GuardedSlider(value: $adj.strength, range: 0...1, tint: Color.appPrimaryText)
            Text("\(Int((adj.strength * 100).rounded()))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color.appPrimaryText.opacity(0.75))
                .frame(width: 36, alignment: .trailing)
        }
    }

    /// 原生/油润页（最少项）：只留锐化开关（开=原生，关=油润）；
    /// 恢复模拟走上方胶片预设。防抖/HDR/Live/像素/画幅在顶部调整。
    private var originalPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(currentLookName)直拍：胶片与质感不生效，切胶片预设恢复模拟。防抖 / HDR / Live / 像素 / 画幅在主界面顶部调整")
                .font(.caption).foregroundStyle(Color.appPrimaryText.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            SharpeningToggle(isOn: $adj.sharpeningEnabled)
        }
    }

    // MARK: 三级菜单（上拉展开：相机介绍/色彩配置/画质风格/画幅/相机条）
    // 整体风格与二级一致（黑底液态玻璃+落日橙黄），只参考参考图的内容结构。

    private var cameraDetailPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            cameraIntroSection
            colorConfigSection
            qualitySection
            aspectSection
            importedLUTSection
        }
        .opacity(adj.originalMode ? 0.85 : 1)
    }

    private var cameraIntroSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Color.sunset)
                    .frame(width: 64, height: 64)
                    .liquidGlass(cornerRadius: 20)
                VStack(alignment: .leading, spacing: 6) {
                    Text(stock.cameraName)
                        .font(.title2.bold()).foregroundStyle(Color.appPrimaryText)
                    HStack(spacing: 6) {
                        ForEach(stock.cameraTags, id: \.self) { tag in
                            Text(tag).font(.caption.bold())
                                .foregroundStyle(Color.appPrimaryText.opacity(0.85))
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Color.appFill.opacity(0.14), in: Capsule())
                        }
                    }
                }
                Spacer()
            }
            Text(stock.strippingCameraPrefix(from: stock.cameraIntro))
                .font(.subheadline).foregroundStyle(Color.appPrimaryText.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var colorConfigSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("色彩配置").font(.headline).foregroundStyle(Color.appPrimaryText)
            HStack(spacing: 12) {
                ForEach(favorites.ordered(
                    FilmStock.stocks(forCamera: stock.cameraID))) { item in
                    let selected = stock.id == item.id
                    Button {
                        withAnimation(.tapSelect) { stock = item }
                        Haptics.impact(.light)
                    } label: {
                        VStack(spacing: 8) {
                            ZStack(alignment: .bottomTrailing) {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(LinearGradient(
                                        colors: [Color.sunset,
                                                 Color(red: 0.85, green: 0.25, blue: 0.15)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(height: 64)
                                Text(item.name)
                                    .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.black, Color.sunset)
                                        .offset(x: 6, y: 6)
                                        .transition(.scale(scale: 0.5)
                                            .combined(with: .opacity))
                                }
                            }
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(selected ? Color.sunset
                                              : Color.appFill.opacity(0.2),
                                              lineWidth: selected ? 2.5 : 1))
                            Text(item.noteWithoutCameraPrefix)
                                .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.6))
                                .lineLimit(2).multilineTextAlignment(.center)
                                .frame(height: 28)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .animation(.tapSelect, value: selected)
                    .disabled(adj.originalMode)
                    .opacity(adj.originalMode ? 0.4 : 1)
                    .accessibilityLabel(item.name)
                    .accessibilityValue(selected ? "已选" : "")
                }
            }
            .animation(.tapSelect, value: stock.id)
            strengthRow
                .disabled(adj.originalMode)
                .opacity(adj.originalMode ? 0.4 : 1)
        }
    }

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("画质").font(.headline).foregroundStyle(Color.appPrimaryText)
            // 清晰与锐化合并：只有一个锐化开关。胶片默认关（切胶片
            // 预设强制回关），这里可手动开，下次切胶片再回默认关
            SharpeningToggle(isOn: $adj.sharpeningEnabled)
        }
        .disabled(adj.originalMode)
        .opacity(adj.originalMode ? 0.4 : 1)
    }

    private var aspectSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("画幅比例").font(.headline).foregroundStyle(Color.appPrimaryText)
            Text(camera.position == .front
                 ? "前置画幅与后置一致，4:3 / 3:2 / 1:1 / 16:9 都可切"
                 : "4:3 / 3:2 / 1:1 / 16:9，前后置都可切")
                .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.5))
            HStack(spacing: 10) {
                ForEach(CaptureAspect.allCases, id: \.label) { option in
                    let selected = aspect == option && !frontLandscapeActive
                    Button {
                        // 选竖构图画幅即退出前置横构图，所选立即生效
                        withAnimation(glassSpring) {
                            aspect = option
                            if camera.frontLandscapeSim {
                                camera.setFrontLandscapeSim(false)
                            }
                        }
                        camera.captureAspect = option.value
                        Haptics.impact(.light)
                    } label: {
                        Text(option.label)
                            .font(.headline)
                            .foregroundStyle(selected ? .black : Color.appPrimaryText)
                            .frame(maxWidth: .infinity).padding(.vertical, 16)
                            .background(selected ? Color.sunset : Color.appFill.opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 16,
                                                             style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16,
                                                      style: .continuous)
                                .strokeBorder(selected ? Color.sunset
                                              : Color.appFill.opacity(0.2), lineWidth: 1))
                            .scaleEffect(selected ? 1.03 : 1)
                    }
                    .animation(.tapSelect, value: selected)
                    .accessibilityLabel("画幅 \(option.label)")
                    .accessibilityValue(selected ? "已选" : "")
                }
            }
            // 横屏前置选项只在前置摄像头时出现在画幅处，后置不出现
            if camera.position == .front {
                frontLandscapeToggleRow
            }
        }
    }

    /// 前置横构图（仿 iPhone 17 前置横构图）：竖握前置拍 4:3 横图，
    /// 开启且前置时取景框切横构图布局；后置不出现此选项。
    private var frontLandscapeToggleRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("横屏前置").font(.subheadline).foregroundStyle(Color.appPrimaryText)
                Text("竖握前置拍 4:3 横图，取景框同步变横")
                    .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.5))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { camera.frontLandscapeSim },
                set: { on in
                    withAnimation(glassSpring) { camera.setFrontLandscapeSim(on) }
                    Haptics.impact(.light)
                    showToast(on ? "横屏前置开：4:3 横构图"
                                 : "横屏前置关")
                }))
                .labelsHidden()
                .tint(Color.sunset)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .liquidGlass(cornerRadius: 20, interactive: true)
        .accessibilityLabel("横屏前置")
    }

    /// 相机条排序：含收藏风格的相机排前面，其余保持原顺序。
    /// favorites 是共享状态源，星标一改这里立即重排。
    private var orderedCameras: [FilmStock.CameraSimulation] {
        func hasFavorite(_ cameraID: String) -> Bool {
            FilmStock.stocks(forCamera: cameraID).contains { favorites.contains($0.id) }
        }
        return FilmStock.cameras.filter { hasFavorite($0.id) }
            + FilmStock.cameras.filter { !hasFavorite($0.id) }
    }

    private func cameraHasFavorite(_ cameraID: String) -> Bool {
        FilmStock.stocks(forCamera: cameraID).contains { favorites.contains($0.id) }
    }

    /// 模拟相机栏（最上，胶片/质感与原图下方）：横滑选相机，收藏置顶
    private var cameraStripSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(orderedCameras) { cameraItem in
                    let selected = stock.cameraID == cameraItem.id
                    Button {
                        // 点相机优先落到该相机收藏的风格（置顶的意义所在）
                        withAnimation(.tapSelect) {
                            if let first = favorites.ordered(
                                FilmStock.stocks(forCamera: cameraItem.id)).first {
                                stock = first
                            }
                        }
                        Haptics.impact(.light)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "camera.fill")
                                .font(.system(size: 13, weight: .medium))
                            if cameraHasFavorite(cameraItem.id) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(selected ? .black : Color.sunset)
                            }
                            Text(cameraItem.name)
                                .font(.subheadline.bold())
                                .lineLimit(1)
                        }
                        .foregroundStyle(selected ? .black : Color.appPrimaryText)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(selected ? Color.white : Color.appFill.opacity(0.10),
                                    in: Capsule())
                        .overlay(Capsule().strokeBorder(
                            selected ? Color.white : Color.appFill.opacity(0.2), lineWidth: 1))
                    }
                    .animation(.tapSelect, value: selected)
                    .disabled(adj.originalMode)
                    .opacity(adj.originalMode ? 0.4 : 1)
                    .accessibilityLabel(cameraItem.name)
                    .accessibilityValue(selected ? "当前" : "")
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func showToast(_ text: String) {
        toastToken += 1
        let token = toastToken
        withAnimation(glassSpring) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if toastToken == token {
                withAnimation(glassSpring) { toast = nil }
            }
        }
    }
}



// MARK: - Metal 实时预览（与成片同一管线）

/// Equatable：父视图因无关 @Published 发布重渲染时，参数未变的
/// 预览整棵跳过（不调 updateUIView）。cubeLUT 只比维度+数据量
/// （比 Data 全量太贵；同名 LUT 内容被替换的极端情况靠 stock
/// 变化或重进页面刷新，见报告风险项）。
struct FilmPreviewView: UIViewRepresentable, Equatable {
    let camera: CameraManager
    let stock: FilmStock
    let adj: FilmAdjustments
    let cubeLUT: CubeLUT?
    var zebra: Bool = false
    /// 视频模式直通原帧：不套胶片滤镜/颗粒（原始相机）
    var rawPreview: Bool = false
    /// 点按对焦点（成片归一化）：光圈预览虚化焦点平面
    var focusPoint: CGPoint? = nil
    var hdrPreview: Bool = false
    var reducedPreview: Bool = false

    static func == (lhs: FilmPreviewView, rhs: FilmPreviewView) -> Bool {
        lhs.camera === rhs.camera
            && lhs.stock == rhs.stock
            && lhs.adj == rhs.adj
            && lhs.cubeLUT?.id == rhs.cubeLUT?.id
            && lhs.zebra == rhs.zebra
            && lhs.rawPreview == rhs.rawPreview
            && lhs.focusPoint == rhs.focusPoint
            && lhs.hdrPreview == rhs.hdrPreview
            && lhs.reducedPreview == rhs.reducedPreview
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        BootLog.write("FilmPreviewView makeUIView")
        guard let device = FilmProcessor.metalDevice else {
            BootLog.write("Metal device unavailable, fallback view")
            let fallback = UIView()
            fallback.backgroundColor = .black
            return fallback
        }
        let view = MTKView(frame: .zero, device: device)
        view.delegate = context.coordinator
        view.framebufferOnly = false
        // bgra8Unorm（非 _srgb）：CIContext 以显式 sRGB 渲染写入，
        // 数值即 sRGB 编码原样显示；用 _srgb 会二次 gamma 洗淡色彩。
        // rgba16Float + EDR layer：视频 HLG 帧高亮能冲出 SDR 白，
        // 旧 bgra8Unorm 把预览钳在 SDR，屏幕不高亮（录制文件本身
        // 是 Dolby Vision）。拍照/胶片预览仍按 sRGB 渲染不变。
        view.colorPixelFormat = .rgba16Float
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.wantsExtendedDynamicRangeContent = true
        }
        view.depthStencilPixelFormat = .invalid
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        // 60 帧跟手（Fu：丝滑不卡顿）；预览已降采样 960 宽，
        // 16 Pro GPU 余量足，拍照/视频统一 60
        view.preferredFramesPerSecond = 60
        context.coordinator.apply(stock: stock, adj: adj, cubeLUT: cubeLUT,
                                  zebra: zebra, rawPreview: rawPreview,
                                  focusPoint: focusPoint,
                                  hdrPreview: hdrPreview,
                                  reducedPreview: reducedPreview)
        // 初始 colorspace 在这里设好：updateUIView 只在 rawPreview
        // 变化时重设，若以视频直通状态重建预览也不能漏设
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = rawPreview
                ? Coordinator.extendedP3Space
                : FilmProcessor.sRGBSpace
        }
        camera.onFrame = { [weak coordinator = context.coordinator] image in
            if coordinator?.submitFrame(image) == true {
                BootLog.write("first camera frame")
            }
        }
        BootLog.write("MTKView created")
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        // 只在参数真变时写 coordinator（apply 内部逐项比对），
        // colorspace 只在直通/胶片切换时重设，不逐次重渲染重建
        let rawChanged = context.coordinator.apply(
            stock: stock, adj: adj, cubeLUT: cubeLUT, zebra: zebra,
            rawPreview: rawPreview, focusPoint: focusPoint,
            hdrPreview: hdrPreview, reducedPreview: reducedPreview)
        if rawChanged, let metalLayer = view.layer as? CAMetalLayer {
            // 视频直通走 extended linear P3 显示 HLG 高亮；拍照走 sRGB
            metalLayer.colorspace = rawPreview
                ? Coordinator.extendedP3Space
                : FilmProcessor.sRGBSpace
        }
        if let mtk = view as? MTKView, mtk.preferredFramesPerSecond != 60 {
            mtk.preferredFramesPerSecond = 60
        }
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.clearFrame()   // 释放最后一帧，不占像素缓冲
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        /// 视频直通显示色域（缓存：原先 draw 每帧新建 CGColorSpace）
        static let extendedP3Space = CGColorSpace(
            name: CGColorSpace.extendedLinearDisplayP3)

        private let lock = NSLock()
        private var latestImage: CIImage?
        private var frameCounter = 0
        private var hasReceivedFrame = false
        private var stock: FilmStock = FilmStock.all[0]
        private var adj = FilmAdjustments()
        private var cubeLUT: CubeLUT?
        private var zebra = false
        private var rawPreview = false
        private var focusPoint: CGPoint?
        private var hdrPreview = false
        private var reducedPreview = false
        /// 参数版本：任一预览参数真变时 +1，draw 据此判断
        /// 「同一帧是否需要重绘」（参数变了哪怕帧没变也要重绘）
        private var paramsVersion = 0
        private var frameSeed: CGFloat = 0
        private var commandQueue: MTLCommandQueue?

        /// 一帧绘制所需的全部输入，一次加锁快照取齐
        /// （原先 draw 里逐属性加锁 7 次/帧）
        struct Snapshot {
            let image: CIImage
            let stock: FilmStock
            let adj: FilmAdjustments
            let cubeLUT: CubeLUT?
            let zebra: Bool
            let rawPreview: Bool
            let focusPoint: CGPoint?
            let hdrPreview: Bool
            let reducedPreview: Bool
            let frameCounter: Int
            let paramsVersion: Int
        }

        /// 采集线程回调：存帧 + 计数，返回是否首帧（供日志）。
        /// 只保留最新一帧，旧帧直接丢弃，不排队积压。
        func submitFrame(_ image: CIImage) -> Bool {
            lock.lock()
            latestImage = image
            frameCounter += 1
            let isFirst = !hasReceivedFrame
            hasReceivedFrame = true
            lock.unlock()
            return isFirst
        }

        func clearFrame() {
            lock.lock()
            latestImage = nil
            hasReceivedFrame = false
            lock.unlock()
            hasDrawnFullFrame = false
        }

        /// 主线程写入预览参数：逐项比对，真变才赋值并 bump 版本。
        /// 返回 rawPreview 是否变化（调用方据此切 layer colorspace）。
        @discardableResult
        func apply(stock: FilmStock, adj: FilmAdjustments, cubeLUT: CubeLUT?,
                   zebra: Bool, rawPreview: Bool,
                   focusPoint: CGPoint?, hdrPreview: Bool = false,
                   reducedPreview: Bool = false) -> Bool {
            lock.lock()
            var changed = false
            if self.stock != stock { self.stock = stock; changed = true }
            if self.adj != adj { self.adj = adj; changed = true }
            if self.cubeLUT?.id != cubeLUT?.id {
                self.cubeLUT = cubeLUT; changed = true
            }
            if self.zebra != zebra { self.zebra = zebra; changed = true }
            let rawChanged = self.rawPreview != rawPreview
            if rawChanged { self.rawPreview = rawPreview; changed = true }
            if self.focusPoint != focusPoint {
                self.focusPoint = focusPoint; changed = true
            }
            if self.hdrPreview != hdrPreview {
                self.hdrPreview = hdrPreview; changed = true
            }
            if self.reducedPreview != reducedPreview {
                self.reducedPreview = reducedPreview; changed = true
            }
            if changed { paramsVersion += 1 }
            lock.unlock()
            return rawChanged
        }

        func snapshot() -> Snapshot? {
            lock.lock()
            defer { lock.unlock() }
            guard let latestImage else { return nil }
            return Snapshot(image: latestImage, stock: stock, adj: adj,
                            cubeLUT: cubeLUT, zebra: zebra,
                            rawPreview: rawPreview, focusPoint: focusPoint,
                            hdrPreview: hdrPreview,
                            reducedPreview: reducedPreview,
                            frameCounter: frameCounter,
                            paramsVersion: paramsVersion)
        }

        // 上次已呈现的帧/参数/尺寸（只在 draw 的主线程读写）
        private var lastDrawnFrame = -1
        private var lastDrawnParamsVersion = -1
        private var lastDrawnSize = CGSize.zero
        private var lastDrawnAt: TimeInterval = 0
        private var hasDrawnFullFrame = false

        private var drawCount = 0
        private var lastStockID = ""

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            lastDrawnSize = .zero   // 尺寸变了强制重绘，不走跳过
            if drawCount == 0 {
                BootLog.write("drawableSizeWillChange \(Int(size.width))x\(Int(size.height))")
            }
        }

        func draw(in view: MTKView) {
          autoreleasepool {
            guard let snap = snapshot(),
                  snap.image.extent.width > 0, snap.image.extent.height > 0,
                  snap.image.extent.width.isFinite, snap.image.extent.height.isFinite,
                  view.drawableSize.width > 0, view.drawableSize.height > 0,
                  view.drawableSize.width <= 4096, view.drawableSize.height <= 4096
            else { return }
            // 同一帧 + 同一参数 + 同一尺寸已呈现过就跳过：MTKView
            // 60fps 轮询而相机帧率可能只有 30fps，原先每轮都把
            // 同一帧完整跑一遍胶片管线（颗粒种子逐轮变，看似
            // 动画实则烧 GPU/发热）。跳过后颗粒仍随新相机帧
            // 更新（30fps），观感不变；参数/尺寸一变立即重绘。
            // 距上次呈现超过 0.5s 不跳过：切后台/暂停回来时
            // drawable 内容可能已失效，强制重绘一帧兜底
            if hasDrawnFullFrame,
               snap.frameCounter == lastDrawnFrame,
               snap.paramsVersion == lastDrawnParamsVersion,
               view.drawableSize == lastDrawnSize,
               Date().timeIntervalSince1970 - lastDrawnAt < 0.5 {
                return
            }
            guard let drawable = view.currentDrawable else { return }
            var image = snap.image
            if commandQueue == nil { commandQueue = view.device?.makeCommandQueue() }
            guard let commandBuffer = commandQueue?.makeCommandBuffer() else { return }
            drawCount += 1
            let n = drawCount
            if n <= 3 {
                BootLog.write("draw #\(n) begin img=\(Int(image.extent.width))x\(Int(image.extent.height)) drawable=\(Int(view.drawableSize.width))x\(Int(view.drawableSize.height)) tex=\(drawable.texture.width)x\(drawable.texture.height)")
            }
            // 预览降采样：全分辨率逐帧跑胶片管线会爆内存被系统杀掉，
            // 预览只需约 1280px 宽，成片仍走原图全分辨率
            let maxPreviewWidth: CGFloat = snap.reducedPreview ? 640 : snap.rawPreview ? 720 : 854
            if image.extent.width > maxPreviewWidth {
                let scale = maxPreviewWidth / image.extent.width
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            frameSeed += 1
            // 胶片切换即时生效并留日志：选了哪款、预览用的就是哪款
            let currentStock = snap.stock
            if currentStock.id != lastStockID {
                lastStockID = currentStock.id
                BootLog.write("preview stock -> \(currentStock.id)")
            }
            // 首帧先直通渲染验证 drawable 通路，第二帧起才跑完整胶片管线；
            // 若仍崩，日志能区分是渲染通路还是管线滤镜的问题
            var processed = (n == 1 || snap.rawPreview) ? image : FilmProcessor.shared.process(
                image, stock: currentStock, adj: snap.adj, cubeLUT: snap.cubeLUT,
                seed: frameSeed, zebra: snap.zebra, preview: true,
                focusPoint: snap.focusPoint)
            if snap.hdrPreview, !snap.rawPreview, n > 1 {
                processed = processed.applyingFilter(
                    "CIExposureAdjust",
                    parameters: [kCIInputEVKey: 0.28])
            }
            guard processed.extent.width > 0, processed.extent.height > 0,
                  processed.extent.width.isFinite, processed.extent.height.isFinite
            else { return }
            if n <= 3 { BootLog.write("draw #\(n) processed ok") }
            // aspect-fill 到 drawable
            let target = CGRect(origin: .zero, size: view.drawableSize)
            let scale = max(target.width / processed.extent.width,
                            target.height / processed.extent.height)
            guard scale.isFinite, scale > 0 else { return }
            // 缩放+居中合成单个变换（原先两段 transformed 串联，
            // 每帧多建一层 CIImage 节点）
            let dx = (target.width - processed.extent.width * scale) / 2
                - processed.extent.origin.x * scale
            let dy = (target.height - processed.extent.height * scale) / 2
                - processed.extent.origin.y * scale
            let placed = processed.transformed(by: CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale, tx: dx, ty: dy))
            FilmProcessor.shared.context.render(
                placed, to: drawable.texture, commandBuffer: commandBuffer,
                bounds: target,
                colorSpace: snap.rawPreview
                    ? (Self.extendedP3Space ?? FilmProcessor.sRGBSpace)
                    : FilmProcessor.sRGBSpace)
            if n <= 3 {
                commandBuffer.addCompletedHandler { buffer in
                    BootLog.write("draw #\(n) GPU completed status=\(buffer.status.rawValue) error=\(String(describing: buffer.error))")
                }
                BootLog.write("draw #\(n) render encoded, presenting")
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            lastDrawnFrame = snap.frameCounter
            lastDrawnParamsVersion = snap.paramsVersion
            lastDrawnSize = view.drawableSize
            lastDrawnAt = Date().timeIntervalSince1970
            // 首帧直通只是验通路，不算完整帧：下一轮同帧也要
            // 跑完整管线，不能被上面的跳过逻辑吞掉
            if n > 1 || snap.rawPreview { hasDrawnFullFrame = true }
            if n == 3 { BootLog.write("preview stable: 3 frames drawn") }
          }
        }
    }
}

// MARK: - 设置页（参考原生相机设置，液态玻璃列表，全部持久化即时生效）

struct SettingsView: View {
    /// 水印/时间戳只在设置里调，直接绑拍摄 adj，所见即所得
    @Binding var adj: FilmAdjustments
    var onRewatchGuide: () -> Void
    var onClearCache: () -> Void
    @Environment(\.dismiss) private var dismiss

    @AppStorage("setGrid") private var grid = true
    @AppStorage("setLevel") private var level = true
    @AppStorage("setHistogram") private var histogram = false
    @AppStorage("setZebra") private var zebra = false
    @AppStorage("setMirror") private var mirror = true
    @AppStorage("setRetain") private var retain = true
    @AppStorage("setSound") private var sound = true
    @AppStorage("setLocation") private var location = true
    @AppStorage("setHaptics") private var haptics = true
    /// 外观：0 跟随系统 / 1 浅色 / 2 深色（App 根视图同 key 生效）
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = 0
    @Environment(\.colorScheme) private var colorScheme
    @State private var cacheMessage: String?
    @State private var showVersionNotes = false
    // 权限开关与系统授权状态同步（进设置页/从系统设置回来时刷新）
    @State private var photoStatus: PHAuthorizationStatus = PhotoSaver.authorizationStatus
    @State private var locationStatus: CLAuthorizationStatus = .notDetermined
    @State private var permissionAlert: PermissionAlert?
    @Environment(\.scenePhase) private var scenePhase

    private struct PermissionAlert: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    private var photoAuthorized: Bool {
        photoStatus == .authorized || photoStatus == .limited
    }
    private var locationAuthorized: Bool {
        locationStatus == .authorizedWhenInUse || locationStatus == .authorizedAlways
    }

    /// 相册开关直接反映系统权限：打开未授权→弹系统弹窗/提示去设置；
    /// 已授权想关→iOS 不允许 App 内撤销，提示去系统设置（开关保持真实状态）。
    private var photoBinding: Binding<Bool> {
        Binding(get: { photoAuthorized },
                set: { on in handlePhotoToggle(on) })
    }

    /// 位置开关 = 用户意愿（setLocation）且系统已授权，两者都真才亮。
    private var locationBinding: Binding<Bool> {
        Binding(get: { location && locationAuthorized },
                set: { on in handleLocationToggle(on) })
    }

    /// 浅色模式文字转深色，深色保持原白字（取景/编辑照片面仍深色）
    private var primaryText: Color { colorScheme == .dark ? .white : .black }
    private var pageGradient: [Color] {
        colorScheme == .dark
            ? [Color(red: 0.05, green: 0.05, blue: 0.09), .black]
            : [Color(red: 0.97, green: 0.96, blue: 0.95),
               Color(red: 0.92, green: 0.91, blue: 0.90)]
    }

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "版本 \(version)（\(build)）"
    }

    var body: some View {
            ZStack {
                LinearGradient(colors: pageGradient,
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                Circle().fill(Color.sunset.opacity(0.13)).frame(width: 300, height: 300)
                    .blur(radius: 90).offset(x: -140, y: -340)
                    .allowsHitTesting(false)

                VStack(spacing: 14) {
                    HStack {
                        Text("设置").font(.title3.bold())
                            .foregroundStyle(primaryText)
                        Spacer()
                        Button { dismiss() } label: {
                            Text("完成").font(.subheadline.bold()).foregroundStyle(.black)
                                .padding(.horizontal, 18).padding(.vertical, 8)
                                .background(Color.sunset, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 20).padding(.top, 18)

                    ScrollView {
                        VStack(spacing: 16) {
                            appearanceSettingsCard
                            viewfinderSettingsCard
                            markSettingsCard
                            permissionSettingsCard
                            shootingSettingsCard
                            soundSettingsCard
                            generalSettingsCard
                            aboutSettingsCard
                        }
                        .padding(.horizontal, 16).padding(.bottom, 28)
                    }
                }
            }
        .presentationDetents([.large])
        .presentationBackground(colorScheme == .dark ? .black : .white)
        .appAppearance()
        .buttonStyle(TapPressButtonStyle())
        .animation(.tapSelect, value: appearanceRaw)
        .sheet(isPresented: $showVersionNotes) {
            VersionNotesView()
                .pageEntrance(distance: 8)
        }
        .onAppear { syncPermissionStatus() }
        .onChange(of: scenePhase) { _, phase in
            // 从系统设置改完权限回来，开关立刻同步真实状态
            if phase == .active { syncPermissionStatus() }
        }
        .alert(item: $permissionAlert) { alert in
            Alert(title: Text(alert.title),
                  message: Text(alert.message),
                  primaryButton: .default(Text("去系统设置")) {
                      if let url = URL(string: UIApplication.openSettingsURLString) {
                          UIApplication.shared.open(url)
                      }
                  },
                  secondaryButton: .cancel(Text("取消")))
        }
    }

    private func syncPermissionStatus() {
        photoStatus = PhotoSaver.authorizationStatus
        locationStatus = LocationTracker.shared.authorizationStatus
    }

    private func handlePhotoToggle(_ on: Bool) {
        Haptics.impact(.light)
        if on {
            Task { @MainActor in
                photoStatus = await PhotoSaver.requestAuthorizationStatus()
                if photoStatus == .denied || photoStatus == .restricted {
                    permissionAlert = PermissionAlert(
                        title: "相册权限未开启",
                        message: "没有相册权限，照片没法保存到系统相册。请在系统设置里允许 Lumen Film 访问照片。")
                }
            }
        } else if photoAuthorized {
            permissionAlert = PermissionAlert(
                title: "在系统设置里关闭",
                message: "相册权限只能在系统设置里关闭。关闭后照片将无法保存到系统相册。")
        }
    }

    private func handleLocationToggle(_ on: Bool) {
        Haptics.impact(.light)
        if on {
            LocationTracker.shared.requestAuthorization { status in
                locationStatus = status
                switch status {
                case .authorizedWhenInUse, .authorizedAlways:
                    location = true
                    LocationTracker.shared.refresh()
                case .denied, .restricted:
                    location = false
                    permissionAlert = PermissionAlert(
                        title: "位置权限未开启",
                        message: "没有位置权限，照片没法记录拍摄地点。请在系统设置里允许 Lumen Film 使用位置。")
                default:
                    break
                }
            }
        } else {
            location = false
            LocationTracker.shared.stop()
        }
    }

    private var photoStatusText: String {
        switch photoStatus {
        case .authorized: return "已授权：可保存到系统相册"
        case .limited: return "仅所选照片：建议在系统设置改成全部照片"
        case .denied, .restricted: return "未授权：打开开关去系统设置开启"
        case .notDetermined: return "未询问：打开开关弹出授权"
        @unknown default: return "状态未知"
        }
    }

    private var locationStatusText: String {
        switch locationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            return location ? "已授权：照片写入拍摄地点" : "已授权但开关关：不记录位置"
        case .denied, .restricted: return "未授权：打开开关去系统设置开启"
        case .notDetermined: return "未询问：打开开关弹出授权"
        @unknown default: return "状态未知"
        }
    }

    /// 外观：跟随系统 / 浅色 / 深色，持久化并全 App 生效
    /// （App 根 + 各 sheet/全屏页同走 appAppearance 修饰符）
    private var appearanceSettingsCard: some View {
        card("外观") {
            HStack(spacing: 8) {
                ForEach(AppAppearance.allCases) { mode in
                    let selected = appearanceRaw == mode.rawValue
                    Button {
                        withAnimation(.tapSelect) {
                            appearanceRaw = mode.rawValue
                        }
                        Haptics.impact(.light)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 13, weight: .semibold))
                            Text(mode.label).font(.subheadline.bold())
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(selected ? .black : primaryText)
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(selected ? Color.sunset
                                        : primaryText.opacity(0.08),
                                    in: Capsule())
                        .contentShape(Capsule())
                        .scaleEffect(selected ? 1.03 : 1)
                    }
                    .animation(.tapSelect, value: selected)
                    .accessibilityLabel("外观 \(mode.label)")
                    .accessibilityValue(selected ? "当前" : "")
                }
            }
            Text("跟随系统随 iPhone 外观自动切换；取景与照片编辑面保持深色，方便看图。")
                .font(.caption2).foregroundStyle(primaryText.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 水印/时间戳唯一入口（默认关闭）：样式/位置/自定义文字
    private var markSettingsCard: some View {
        card("水印 / 时间戳") {
            MarkControlsView(adj: $adj)
            Text("默认关闭。开启后拍摄预览与成片同位置显示。")
                .font(.caption2).foregroundStyle(primaryText.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var permissionSettingsCard: some View {
        card("权限") {
            toggleRow("相册权限", "photo.on.rectangle", photoBinding)
            Text(photoStatusText)
                .font(.caption2).foregroundStyle(primaryText.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
            toggleRow("地理位置", "location.fill", locationBinding)
            Text(locationStatusText)
                .font(.caption2).foregroundStyle(primaryText.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var viewfinderSettingsCard: some View {
        card("取景") {
            toggleRow("网格", "grid", $grid)
            toggleRow("水平仪", "level", $level)
            toggleRow("直方图", "chart.bar.fill", $histogram)
            toggleRow("过曝斑马纹", "exclamationmark.triangle", $zebra)
            toggleRow("镜像前置", "arrow.left.and.right.righttriangle.left.righttriangle.right", $mirror)
        }
    }

    private var shootingSettingsCard: some View {
        card("拍摄") {
            // 格式/像素/Live/防抖/HDR 在拍摄菜单里调，设置页不重复；
            // 地理位置在上方「权限」卡（与系统授权同步）
            toggleRow("保留设置", "pin.fill", $retain)
            Text("保留设置关：每次打开回到默认格式/像素/影调开关")
                .font(.caption2).foregroundStyle(primaryText.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var soundSettingsCard: some View {
        card("声音与触感") {
            toggleRow("快门声音", "speaker.wave.2.fill", $sound)
            toggleRow("触感反馈", "iphone.radiowaves.left.and.right", $haptics)
        }
    }

    private var generalSettingsCard: some View {
        card("通用") {
            buttonRow("重看新手引导", "questionmark.circle") {
                onRewatchGuide()
            }
            buttonRow("清除缓存", "trash") {
                let freed = PhotoSaver.clearCache()
                onClearCache()
                cacheMessage = freed > 0
                    ? String(format: "已清理 %.1f MB 临时文件",
                             Double(freed) / 1_000_000)
                    : "没有可清理的缓存"
                Haptics.impact(.medium)
            }
            if let cacheMessage {
                Text(cacheMessage)
                    .font(.caption2).foregroundStyle(primaryText.opacity(0.55))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var aboutSettingsCard: some View {
        card("关于") {
            HStack {
                Label("Lumen Film", systemImage: "camera.aperture")
                    .foregroundStyle(primaryText)
                Spacer()
                Text(versionText)
                    .font(.subheadline).foregroundStyle(primaryText.opacity(0.6))
            }
            HStack {
                Label("作者", systemImage: "person.fill")
                    .foregroundStyle(primaryText)
                Spacer()
                Text("Fu × Muse")
                    .font(.subheadline).foregroundStyle(primaryText.opacity(0.6))
            }
            buttonRow("版本更新", "arrow.down.circle") {
                withAnimation(.pageSpring) { showVersionNotes = true }
            }
            Text("Lumen Film 是一款胶片模拟相机：诺基亚 808、哈苏 X2D、iPhone 5s、理光 GR、富士经典、华为 P9 徕卡，自然不锐化、油润直出，支持 RAW 双存与导入 LUT。")
                .font(.caption2).foregroundStyle(primaryText.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func card<Content: View>(_ title: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title).font(.subheadline.bold()).foregroundStyle(primaryText.opacity(0.85))
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 28)
    }

    private func toggleRow(_ title: String, _ icon: String,
                           _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            Label(title, systemImage: icon).foregroundStyle(primaryText)
        }
        .tint(Color.sunset)
    }

    private func buttonRow(_ title: String, _ icon: String,
                           action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact(.light)
            action()
        } label: {
            HStack {
                Label(title, systemImage: icon).foregroundStyle(primaryText)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.bold()).foregroundStyle(primaryText.opacity(0.45))
            }
            .contentShape(Rectangle())
        }
    }
}

/// 版本更新：每版一个可折叠 DisclosureGroup，最新版默认展开（与 VERSION.md 一致）
struct VersionNotesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    private var primaryText: Color { colorScheme == .dark ? .white : .black }
    @State private var expanded101 = true
    @State private var expanded100 = false

    /// 1.0.1：本批 18 项（+ 光圈按钮图标居中）
    private let sections101: [(String, [String])] = [
        ("Live 相机", [
            "底部模式改视频 / 照片 / Live：人像档换 Live 相机，光圈留照片档",
            "Live 相机走视频管线防抖真生效，滤镜烘入片段，点按照片、长按合成前后各 1.5 秒 Live，默认 4K30，顶栏只留防抖/格式/设置",
            "照片模式防抖不开、图标隐藏；视频预览原色不着色、无滤镜行",
            "视频加 4K 120：格式菜单 1080 两档、4K 三档，120 防抖默认关闭变灰，切回恢复",
            "HDR 预览点亮贴近视频界面，成片 gain map 补偿保留，不为 HDR 牺牲色彩",
            "流畅度再优化：弹簧缩短、预览降宽、菜单打开降载、LUT 滤镜缓存；参数变化立即生效不缓存旧值",
            "编辑自定义调色盘可返回/关闭/下滑收起；大图删除移右上角，保存与编辑拉开",
        ]),
        ("界面", [
            "点选按钮统一过渡动画：选中态/菜单/预设/风格平滑切换，按下轻缩回弹，不再生硬",
            "App 图标图形缩小一点，留白更协调（浅色/深色两张同步）",
            "编辑页整体收缩协调：图片下移，取消/保存/风格标题下移不压状态栏，滤镜框与底部导航缩小，图片仍大",
            "拍照顶栏 HDR 图标紧跟闪光灯后边",
            "编辑风格大标题改模拟机型名，类型名在方框下",
            "原生/油润预设下不出现原片按钮",
            "胶片预设下也不出现原片开关",
            "样片三预设对应全：原生对原生效果、油润对无锐化油润、胶片对当前相机当前风格且全部风格可达，整页上原始下效果、等高居中留空均衡",
            "格式菜单脚注跟随实际预设/风格，选原生就显示原生",
            "光圈按钮 ƒ 图标居中对齐圆心",
        ]),
        ("色彩", [
            "删除富士 Provia，富士留 CC/CN/NN 三款",
            "色彩力度再加：13 款 LUT 重烘、默认强度抬高，相机差异更明显，满格仍封顶不过艳",
            "iPhone 5s 古早暖黄减弱，不再发黄",
            "华为 P9 徕卡德味加强：红扎实深沉、绿沉、蓝青冷、影蓝紫高光橙黄、暗部更深",
        ]),
        ("拍摄", [
            "光圈深度虚化改进：系统深度 + 人像/发丝/眼镜抠图喂虚化滤镜做边缘分离，无深度回退贴轮廓小羽化，近景前景也虚",
            "胶片下 HDR 不再减弱：胶片基底压暗高光后逐像素补偿 gain map，高光峰值恢复原 HDR，编辑保存/水印/导出也保留",
            "胶片预设锐化默认关、油润出图，切到胶片自动回关（可手动开）",
            "曝光条对焦时出现、自动收起；调整后双击调节按钮恢复默认 0",
        ]),
        ("设置", [
            "外观设置：跟随系统 / 浅色 / 深色，记住选择并全 App 生效（拍摄/相册/编辑/样片/版本页 chrome 全部跟随，取景与照片面保持深色看图）",
        ]),
        ("画质与对焦", [
            "画质修复：采集恒最高质量多帧融合，不再因无锐化/HDR 关降档；油润改后处理轻去锐化，原生无修改直通系统原文件不重编码（P3/HDR/EXIF/Live 原样），胶片/编辑编码质量提到 0.98，导出不再二次重编码",
            "点按对焦灵敏：对焦框立即出现、点哪对哪（扣取景裁切/前置镜像），单次对焦后同点恢复连续对焦跟随主体，场景大变自动恢复中心连续对焦",
            "光圈虚化再修：深度/抠图原点对齐、焦点框跟点按对焦点、HDR 高光层一并虚化、焦点深度实测（不再写死距离），半径/峰值档位渐进不光晕",
            "Live 开启后防抖图标紧跟 Live 显示实际生效档，关闭隐藏不留空",
            "编辑页图片再下移约 2mm、图框上下收紧，取消/保存与图片错开，底部导航两边完整不裁切",
            "对焦后曝光条整体缩小，双击恢复默认与自动收起不变",
        ]),
        ("流畅与相册", [
            "页面切换不再生硬：相册/编辑/设置/样片/菜单统一弹簧过渡，预览重复帧跳过、减少无谓重绘，操作更跟手",
            "相册大图长按播放 Live，网格长按滑动拖选多张",
            "编辑页图片可捏合放大拖动看颗粒细节，双击复位；RAW 方向修复",
            "理光 GR 正片发灰过曝修复；滤镜强度默认在约三分之二处即达旧版九十多效果，右侧留加力、满格不过艳",
            "Live 防抖改防抖优先选格式并核对真生效，无解时隐藏图标不假装",
        ]),
        ("相册与光圈", [
            "APP 相册可删除（大图单删、多选/全选批量删，均含 Live/RAW 配对并确认），可导入系统照片加滤镜（原数据保 EXIF/HDR）",
            "新手引导卡垂直居中；编辑页图片按宽高比拟合居中下移、取消/保存独立行不压图；编辑参数页整页可上下滑（滑杆改原生方向判定）",
            "光圈虚化重做：深度+对焦点焦平面为主、抠图为辅，宽容差同平面物体全清，引导滤波细化边缘保发丝，深度不可靠时减弱不乱虚主体（人物/物体同一套）",
            "Live 防抖真生效：重配提交后重申连接防抖档位（旧版提交后档位回落）",
            "色彩细节：黑位锚定收敛、轻 vibrance 补低饱和区护肤色，不改性格与强度",
        ]),
    ]

    /// 1.0.0：此前全部修改合并去重（原 1.0.1 大批次 / 1.0.2 全批优化 / 1.0.3 界面收尾及各续批）
    private let sections100: [(String, [String])] = [
        ("模拟相机与色彩", [
            "模拟相机：诺基亚 808、哈苏 X2D、iPhone 5s、理光 GR 正负片、富士 Provia/CC/CN/NN、华为 P9 徕卡标准/鲜艳，照成品图分析烘焙 33 格 .cube LUT 进包",
            "每款相机有自己的色彩性格：色相方向、选择性饱和、曲线、分离色调拉开差异（808 绿往青、5s 绿往黄、CN 影青、NN 高光琥珀、P9 影蓝紫高光橙黄、CC 选择性去饱和、哈苏亮净）",
            "色彩管线统一显式 sRGB：烘焙/预览/成片/导出同一声明，对比图与相机里一致，差异不再被洗掉",
            "模拟强度默认克制偏高、满格封顶在好看上限，拉满也不过艳发红；第二风格是独立性格不是缩放版",
            "导入 .cube LUT：文件选择、列表可选可删；收藏风格长按星标置顶，风格条/相机条即时同步",
            "样片固定图整页对比：上原始、下当前滤镜，放不满居中，横滑切相机跟随；缩略图固定样片预缓存打开即显",
        ]),
        ("拍摄", [
            "原生取景不套处理；一键预设「原生 / 油润 / 胶片」，原片模式独立开关",
            "HDR 默认开且真生效：成片保留 gain map 高光（Adaptive HDR HEIF），视频 HLG/Dolby Vision、预览 EDR 显示高亮",
            "锐化开关真有效：采集恒最高质量多帧融合，开=原生亮堂，关=后处理轻去锐化油润出图；按钮文字标明「锐化开/无锐化」",
            "Live 真生效：原生拍照格式优先、自动切真支持档位、导出配对标识齐全，Live 咔嚓声不录入；照片防抖 Live 开才生效，防抖图标紧跟 Live 后、关时隐藏不留空",
            "防抖分级真生效并提示实际档位；视频防抖收进视频格式菜单，整体减弱、三级差距拉开",
            "光圈模拟景深：拍摄时系统深度采集 + 人像抠图虚化，调节一键恢复默认 ƒ/8；液态阻尼滑杆全套（光圈/曝光/强度/颗粒）",
            "12/24/48MP 与普通/RAW 格式菜单，照片命名与系统一致 IMG_XXXX；地理位置权限 + EXIF GPS，相机/镜头/ISO/焦距/EV/光圈/快门写回成片",
            "前置多画幅 + 竖握横构图模拟，双箭头扩/收视野与旋转取景框；照片方向彻底修复（竖/横拍、前置镜像、RAW）",
            "视频原始录制不套滤镜，格式 1080P 30/60、4K 30/60；取景只套色彩、预览 60 帧，少发热不卡顿",
            "按住取景看原图；定时拍摄；水印/时间戳样式位置可选、文字可自定义，只在设置里出现且默认关闭",
        ]),
        ("界面与交互", [
            "液态玻璃真用 iOS 26 交互式玻璃，点选形变高光；菜单隐藏呼出、互不重叠，层级淡化，任何菜单下滑返回上一级或隐藏",
            "取景框顶部按钮都有二级菜单（防抖/闪光/Live/画幅/格式像素/HDR/常亮灯/视频格式），单层简化不套胶囊，一次只开一个",
            "六点菜单：胶片·质感合并一页、模拟相机栏在最上、颗粒只留一个调节、六点图标横向两行三列、页面按内容收紧无空缺",
            "胶片选择不重复相机名；原片横向、样片靠右，面板选中收橙改白；落日橙黄统一界面色",
            "编辑页：图片占大头、取消/保存固定好点、风格/质感/调整三面板统一高度内部滚动不遮图、调色盘正方形缩小居中、滑杆防误触",
            "版本更新页每版可折叠展开；设置作者 Fu × Muse + 简单介绍",
        ]),
        ("相册与权限", [
            "APP 内置相册：拍摄先存 APP 内，点保存才导出系统相册，保存目的地自选；编辑导出尺寸与原图一致",
            "大图左右滑动看图、放大拖动平移、空白下拉返回；上滑信息卡：滤镜名置顶 + 尺寸/时间/拍摄参数，左右滑跟随刷新快速对比",
            "批量多选导出系统相册（含 Live/RAW 配对）；原片照片进编辑选滤镜即套用",
            "权限开关与系统授权同步：相册/地理位置未授权弹授权、已拒绝提示去系统设置，回来自动刷新",
        ]),
    ]

    var body: some View {
        ZStack {
            LinearGradient(colors: colorScheme == .dark
                               ? [Color(red: 0.05, green: 0.05, blue: 0.09), .black]
                               : [Color(red: 0.97, green: 0.96, blue: 0.95),
                                  Color(red: 0.92, green: 0.91, blue: 0.90)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("版本更新").font(.title3.bold()).foregroundStyle(primaryText)
                        Text("点版本号展开 / 收起")
                            .font(.caption).foregroundStyle(primaryText.opacity(0.55))
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Text("完成").font(.subheadline.bold()).foregroundStyle(.black)
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(Color.sunset, in: Capsule())
                    }
                }
                .padding(.horizontal, 20).padding(.top, 18)

                ScrollView {
                    VStack(spacing: 16) {
                        versionGroup(title: "1.0.1 · 2026-12-27 打磨批",
                                     sections: sections101, expanded: $expanded101)
                        versionGroup(title: "1.0.0 · 初版（此前全部修改合并）",
                                     sections: sections100, expanded: $expanded100)
                        Text("Fu × Muse")
                            .font(.caption).foregroundStyle(primaryText.opacity(0.45))
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, 16).padding(.bottom, 28)
                }
            }
        }
        .presentationDetents([.large])
        .presentationBackground(colorScheme == .dark ? .black : .white)
        .appAppearance()
        .buttonStyle(TapPressButtonStyle())
    }

    private func versionGroup(title: String, sections: [(String, [String])],
                              expanded: Binding<Bool>) -> some View {
        DisclosureGroup(isExpanded: expanded) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(sections, id: \.0) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(section.0)
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.sunset)
                        ForEach(section.1, id: \.self) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Circle().fill(Color.sunset.opacity(0.8))
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 6)
                                Text(item)
                                    .font(.footnote)
                                    .foregroundStyle(primaryText.opacity(0.85))
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            .padding(.top, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(title)
                .font(.headline)
                .foregroundStyle(primaryText)
        }
        .tint(Color.sunset)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 28)
    }
}
