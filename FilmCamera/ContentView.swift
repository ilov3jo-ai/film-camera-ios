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
    /// 底部面板（胶片抽屉/六点面板）：自底部上浮 + 淡入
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
// iOS 26 走原生 glassEffect(.regular[.tint][.interactive])（大玻璃：
// 面板/菜单/按钮全覆盖，选中落日橙染色；玻璃下绝不垫不透明底色，
// 否则折射被盖住看不见——续批二十四根因。可交互玻璃带
// 触摸形变高光）；呼出用 glassEffectID 做按钮 -> 面板的液态形变
// 动画。续批二十：顶栏/底栏/浮层按钮组用 GlassEffectContainer
// 分组（spacing 小、只包按钮组不包主界面/取景/快门/相册网格，
// 防相邻玻璃大面积融合拉变形）；旧系统降级 ultraThinMaterial
// 磨玻璃 + 高光描边 + 阴影，容器退化为普通分组无视觉差。

struct LiquidGlassModifier: ViewModifier {
    var cornerRadius: CGFloat = 24
    /// 可交互玻璃（按钮/胶囊）：触摸时液态形变，iOS 26 原生手感
    var interactive: Bool = false
    /// 染色玻璃（选中/主操作）：落日橙 tint 的真玻璃，
    /// 不再实色填充盖住折射（续批二十四大玻璃）
    var tint: Color? = nil
    /// 透明玻璃（拖动放大气泡）：clear 折射最强、几乎不
    /// 染色不雾化，底下内容被透镜放大（续批二十七）
    var clearGlass: Bool = false
    @available(iOS 26.0, *)
    private func makeGlass() -> Glass {
        var glass: Glass = clearGlass ? .clear : .regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            // regular 大玻璃：面板/菜单/按钮统一；tint 只染
            // 玻璃本体，interactive 触摸形变高光
            content.glassEffect(makeGlass(),
                                in: RoundedRectangle(cornerRadius: cornerRadius,
                                                     style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: cornerRadius,
                                                 style: .continuous))
                .background((tint ?? Color.clear).opacity(tint == nil ? 0 : 0.72),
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

/// 液态玻璃按钮组容器：iOS 26 GlassEffectContainer 让组内
/// 玻璃共享采样/形变过渡；只用于顶栏、底栏、相册/编辑
/// 顶底栏与浮层按钮组。spacing 取小值控制融合距离，
/// 不包主界面、取景、快门（原生环不变形）与相册网格
/// 角标（每格套玻璃性能红线）。旧系统原样透传。
struct LiquidGlassContainer<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content
    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    /// 把已排好的按钮组收进液态玻璃容器（见上）。
    func liquidGlassContainer(spacing: CGFloat = 8) -> some View {
        LiquidGlassContainer(spacing: spacing) { self }
    }
}

/// 大液态玻璃面（续批二十四）：顶/底 Dock、抽屉、菜单卡、
/// 编辑面板等大面积表面统一走这里——regular 大玻璃铺满整面，
/// 拍摄/编辑面恒深色 scheme（玻璃在取景/照片上恒深底白字，
/// 不随浅色外观变白雾看不清；设置/样片/版本页不走此面）。
/// 玻璃下绝不垫不透明/半透明底色，折射直接透取景画面。
struct LiquidGlassSurface<Content: View>: View {
    var cornerRadius: CGFloat = 32
    var tint: Color? = nil
    var interactive: Bool = false
    @ViewBuilder var content: Content
    var body: some View {
        content
            .environment(\.colorScheme, .dark)
            .liquidGlass(cornerRadius: cornerRadius,
                         interactive: interactive, tint: tint)
    }
}

extension View {
    /// 大玻璃面修饰版（Dock/抽屉/面板/菜单卡）
    func liquidGlassSurface(cornerRadius: CGFloat = 32,
                            tint: Color? = nil,
                            interactive: Bool = false) -> some View {
        LiquidGlassSurface(cornerRadius: cornerRadius, tint: tint,
                           interactive: interactive) { self }
    }
}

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

/// 条件玻璃：enabled=选中走落日橙染色玻璃，未选中走普通玻璃，
/// 两态都是真玻璃（旧版选中实色盖玻璃已废）
struct GlassIfModifier: ViewModifier {
    var enabled: Bool
    var cornerRadius: CGFloat = 999
    func body(content: Content) -> some View {
        content.liquidGlass(cornerRadius: cornerRadius, interactive: true,
                            tint: enabled ? Color.sunset : nil)
    }
}

extension View {
    func liquidGlass(cornerRadius: CGFloat = 24, interactive: Bool = false,
                     tint: Color? = nil, clearGlass: Bool = false) -> some View {
        modifier(LiquidGlassModifier(cornerRadius: cornerRadius,
                                     interactive: interactive, tint: tint,
                                     clearGlass: clearGlass))
    }
    func glassMorphID(_ id: String?, in namespace: Namespace.ID) -> some View {
        modifier(GlassMorphModifier(id: id, namespace: namespace))
    }
    func liquidGlassIf(_ enabled: Bool, cornerRadius: CGFloat = 999) -> some View {
        modifier(GlassIfModifier(enabled: enabled, cornerRadius: cornerRadius))
    }
}

/// 拖动放大液态气泡（续批二十七，Fu 截图式）：按下选择器
/// thumb 展开成大号透明玻璃圆泡，clear 玻璃折射底下胶囊、
/// 泡内当前档标签放大显示（透镜感），边缘一圈色散高光；
/// 拖动跟手、松手收缩消失。旧系统降级磨玻璃+描边，
/// 放大标签仍在。纯视觉层不吃手势。
struct LiquidDragBubble: View {
    var diameter: CGFloat
    var label: String
    var fontSize: CGFloat
    var body: some View {
        ZStack {
            Color.clear
                .frame(width: diameter, height: diameter)
                .liquidGlass(cornerRadius: diameter / 2,
                             interactive: true, clearGlass: true)
            // 色散边缘：青/品红/黄低透明角向渐变描边，
            // 模拟透镜边缘的彩色折射光（截图气泡特征）
            Circle()
                .strokeBorder(
                    AngularGradient(
                        colors: [Color.cyan.opacity(0.55),
                                 Color(red:1,green:0,blue:1).opacity(0.35),
                                 Color.yellow.opacity(0.45),
                                 Color.cyan.opacity(0.55)],
                        center: .center),
                    lineWidth: 1.6)
                .frame(width: diameter, height: diameter)
            Circle()
                .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8)
                .frame(width: diameter - 3, height: diameter - 3)
            Text(label)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(Color.sunset)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
        .allowsHitTesting(false)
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
struct MarkControlsView: View, Equatable {
    /// 只比水印相关字段：设置页其它开关/adj 其它字段变化时整棵跳过
    static func == (lhs: MarkControlsView, rhs: MarkControlsView) -> Bool {
        lhs.adj.markStyle == rhs.adj.markStyle
            && lhs.adj.markPosition == rhs.adj.markPosition
            && lhs.adj.customDateText == rhs.adj.customDateText
    }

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
                            Image(systemName: "xmark")
                                .font(.caption.bold())
                                .foregroundStyle(primaryText.opacity(0.75))
                                .frame(width: 28, height: 28)
                                .liquidGlass(cornerRadius: 999, interactive: true)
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
                .liquidGlass(cornerRadius: 999, interactive: true, tint: selected ? Color.sunset : nil)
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

    /// 只比叠层真正用到的字段：曝光/强度等滑杆拖动时 adj 全量
    /// 变化不再让水印叠层跟着重算（合成 Equatable 会比全字段）
    static func == (lhs: MarkPreviewOverlay, rhs: MarkPreviewOverlay) -> Bool {
        lhs.adj.originalMode == rhs.adj.originalMode
            && lhs.adj.markStyle == rhs.adj.markStyle
            && lhs.adj.markPosition == rhs.adj.markPosition
            && lhs.adj.customDateText == rhs.adj.customDateText
    }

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
        guard let data = FilmProcessor.shared.renderEncodedData(processed, adj: adj)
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
        // HEIF（带 HDR gain map）尺寸不一致也绝不转 JPEG
        // 归一化——转码丢 gain map 且扩展名契约被破坏；
        // renderHEIFData 输出尺寸恒等于 extent，此处不一致
        // 只可能是取整差，原样返回保 HDR，落盘按魔数 .HEIC。
        if PhotoSaver.isHEIF(data) { return data }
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
    // 常驻 generator：临时创建不 prepare 时 Taptic Engine
    // 冷启动，轻震经常没感觉（Live 长按无震动根源）。
    private static let lightGenerator =
        UIImpactFeedbackGenerator(style: .light)
    private static let mediumGenerator =
        UIImpactFeedbackGenerator(style: .medium)
    private static let heavyGenerator =
        UIImpactFeedbackGenerator(style: .heavy)
    /// 按下瞬间预热，触发时刻震感立即到位
    static func prepareLight() {
        guard enabled else { return }
        if Thread.isMainThread {
            lightGenerator.prepare()
        } else {
            DispatchQueue.main.async { lightGenerator.prepare() }
        }
    }
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard enabled else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { impact(style) }
            return
        }
        let generator: UIImpactFeedbackGenerator
        switch style {
        case .light: generator = lightGenerator
        case .medium: generator = mediumGenerator
        case .heavy: generator = heavyGenerator
        default: generator = lightGenerator
        }
        generator.prepare()
        generator.impactOccurred(intensity: 1.0)
    }
    /// 系统级轻震双弹跳（Live 长按结束反馈）
    static func doubleLight() {
        guard enabled else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { doubleLight() }
            return
        }
        mediumGenerator.prepare()
        mediumGenerator.impactOccurred(intensity: 1.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            mediumGenerator.prepare()
            mediumGenerator.impactOccurred(intensity: 1.0)
        }
    }
    static func success() {
        guard enabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

/// 按下/抬起上报的 ButtonStyle：touch down 即回调，
/// 不依赖 DragGesture 与 Button 的手势竞争结果
/// （Live 长按震动一直没感觉：simultaneousGesture
/// 的 onChanged 在真机被 Button 吞掉不触发）。
struct PressReportingButtonStyle: ButtonStyle {
    var onPressChange: (Bool) -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                onPressChange(pressed)
            }
    }
}

/// 液态阻尼滑杆（Fu 要求）：拖动时滑块拉长形变、轨道变粗，
/// 数值带阻尼跟随手指（不瞬间跳），松手弹簧落定；
/// 防误触：只有从滑块附近起手才生效，碰旁边不跳值。
struct GuardedSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var tint: Color = Color.sunset
    /// 拖动开始/结束回调（编辑页松手立即冲刷最后一帧渲染，
    /// 不等防抖窗口）；nil 时行为与旧版完全一致
    var onEditingChanged: ((Bool) -> Void)? = nil
    // 原生 Slider：UIKit 手势方向判定，竖滑让给 ScrollView、
    // 横滑调值。旧自绘 DragGesture(minimumDistance:2) 把竖滑
    // 全吃掉，编辑参数页右侧（滑杆区）上下滑不动、误触多。
    var body: some View {
        Slider(value: $value, in: range,
               onEditingChanged: { editing in onEditingChanged?(editing) })
            .tint(tint)
            .frame(height: 32)
    }
}

// MARK: - 水平仪（取景水平线，CoreMotion 重力方向）

/// 曝光条隐藏计时节流盒子（见 scheduleApertureHide）
final class ApertureHideBox {
    var lastScheduledAt: TimeInterval = 0
}

/// 设备倾斜角（度，竖屏正握为 0）。模拟器无传感器时恒为 0，不崩。
final class LevelMonitor: ObservableObject {
    @Published var rollDegrees: Double = 0
    private let motion = CMMotionManager()

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 0.05
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let gravity = data?.gravity else { return }
            // 量化到 0.25° 并节流发布：发布只被 LevelOverlayHost
            // 观察（ContentView 不再订阅），20Hz 更新也只重绘
            // 三根小线，水平线跟手不迟滞。静止/微抖时不发布；
            // 跨过水平阈值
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

/// 水平仪观察隔离层：只有本视图订阅 LevelMonitor 发布，
/// ContentView 持引用不订阅，倾角更新不再重算整个拍摄页
struct LevelOverlayHost: View {
    @ObservedObject var monitor: LevelMonitor
    var body: some View {
        LevelOverlayView(rollDegrees: monitor.rollDegrees).equatable()
    }
}

/// 直方图数据仓：发布只被 HistogramOverlayHost 观察，
/// ContentView 不订阅，bins 更新不再重算整个拍摄页
final class HistogramStore: ObservableObject {
    @Published var bins: [Double] = []
}

struct HistogramOverlayHost: View {
    @ObservedObject var store: HistogramStore
    var body: some View {
        HistogramBarsView(bins: store.bins).equatable()
            .frame(width: 118, height: 44)
            .padding(8)
            .liquidGlass(cornerRadius: 14)
    }
}

/// 直方图柱（只依赖 bins，Equatable 跳过无关重渲染）
struct HistogramBarsView: View, Equatable {
    var bins: [Double]
    var body: some View {
        Canvas { context, size in
            guard !bins.isEmpty else { return }
            let barWidth = size.width / CGFloat(bins.count)
            for (i, value) in bins.enumerated() {
                let height = max(1, CGFloat(value) * size.height)
                let rect = CGRect(x: CGFloat(i) * barWidth,
                                  y: size.height - height,
                                  width: max(1, barWidth - 1), height: height)
                context.fill(Path(rect),
                             with: .color(Color.appPrimaryText.opacity(0.85)))
            }
        }
    }
}

/// 通用刻度行（静态/量化输入，Equatable 后滑杆拖动不重建 21 根刻度）
struct TickRowView: View, Equatable {
    /// 已点亮刻度数（0...21）；静态刻度传 -1（全灰两档）
    var litCount: Int = -1
    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<21, id: \.self) { i in
                Capsule()
                    .fill(litCount >= 0
                          ? (i < litCount ? Color.sunset
                             : Color.appFill.opacity(0.3))
                          : Color.appFill.opacity(i % 5 == 0 ? 0.55 : 0.28))
                    .frame(width: litCount >= 0 ? 2.5 : 1.5,
                           height: litCount >= 0
                               ? (i % 5 == 0 ? 14 : 9)
                               : (i % 5 == 0 ? 9 : 5))
                if i < 20 { Spacer() }
            }
        }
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
struct TextureControlsView: View, Equatable {
    @Binding var adj: FilmAdjustments

    /// 只比本视图用到的字段：强度/曝光等其它滑杆拖动时整棵跳过，
    /// 自身滑杆（颗粒/质感强度）变化仍同帧更新
    static func == (lhs: TextureControlsView, rhs: TextureControlsView) -> Bool {
        lhs.adj.texture == rhs.adj.texture
            && lhs.adj.grain == rhs.adj.grain
            && lhs.adj.textureIntensity == rhs.adj.textureIntensity
    }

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
                    .liquidGlass(cornerRadius: 999, interactive: true,
                                    tint: adj.texture == style ? Color.sunset : nil)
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
                TickRowView().equatable()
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
    /// 样片只解码一次并缓存：旧版每次取都新建 CIImage，
    /// 样片页 body 每帧还重取 UIImage(named:)
    static let primaryUIImage: UIImage? = UIImage(named: "SampleA")
    static let primary: CIImage? = primaryUIImage.flatMap { CIImage(image: $0) }
    static func image(named name: String) -> CIImage? {
        name == "SampleA" ? primary
            : UIImage(named: name).flatMap { CIImage(image: $0) }
    }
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
        // 其余字段也归一：缩略图只由 stock+LUT+调色板决定，
        // 缓存 key 不漏参数（清晰度/锐化/颗粒大小等不串图）
        thumbAdj.clarity = 0
        thumbAdj.sharpeningEnabled = false
        thumbAdj.grainSize = 0.5
        thumbAdj.textureIntensity = 0
        thumbAdj.paletteIntensity = 100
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
struct StyleThumbnailStrip: View, Equatable {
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
    /// 已滚到的风格 id：相机条/外部改 stock 时风格条跟随居中；
    /// 本条点选时先记下再改 stock，onChange 见同 id 不重复滚，
    /// 两条横滑互相 scrollTo 不成环（scrollTo 本身不改选中）。
    @State private var lastScrolledStockID: String?
    /// 收藏状态源（与相机条/三级菜单共用同一实例，改动即时全界面刷新）
    @ObservedObject private var favorites = FavoriteStocksStore.shared

    /// 只比本条真正依赖的输入：强度/曝光等滑杆拖动（adj 全量变）
    /// 不再重建整条缩略图；选风格/调色板/LUT/底图变化同帧更新。
    /// 内部 @State 缩略图与收藏发布不受影响，照常刷新。
    static func == (lhs: StyleThumbnailStrip, rhs: StyleThumbnailStrip) -> Bool {
        lhs.stock == rhs.stock
            && lhs.adj.paletteTone == rhs.adj.paletteTone
            && lhs.adj.paletteColor == rhs.adj.paletteColor
            && lhs.cubeCache.mapValues(\.id) == rhs.cubeCache.mapValues(\.id)
            && lhs.baseImage === rhs.baseImage
            && lhs.refreshToken == rhs.refreshToken
            && lhs.precache == rhs.precache
            && lhs.compact == rhs.compact
            && lhs.bigTitleUsesCameraName == rhs.bigTitleUsesCameraName
            && (lhs.onCustomize == nil) == (rhs.onCustomize == nil)
    }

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
        precache ? "precache-" + cubeCache.values.map(\.id).sorted().joined(separator: ",")
            : "\(refreshToken)-\(Int(adj.paletteTone))-\(Int(adj.paletteColor))"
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
                    lastScrolledStockID = stock.id
                    proxy.scrollTo(stock.id, anchor: .center)
                }
                // 相机条选了别的相机/风格（stock 外部变化）时，
                // 风格条跟随滚到新选中项居中（双向同步的这一向）
                .onChange(of: stock.id) { _, newID in
                    guard lastScrolledStockID != newID else { return }
                    lastScrolledStockID = newID
                    withAnimation(.tapSelect) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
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
                // 先记已滚 id，onChange(stock.id) 见同 id 跳过，
                // 不与这里的 scrollTo 叠加成两次滚动
                lastScrolledStockID = item.id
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
                                .strokeBorder(selected ? Color.sunset : .white.opacity(0.25),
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
        "\(sampleMode.rawValue)|\(stock.id)"
            + "|\(stock.cubeName.flatMap { cubeCache[$0]?.id } ?? "-")|fixed"
            + "|\(adj.strength)|\(adj.sharpeningEnabled)"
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
                               image: FixedSample.primaryUIImage)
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
                    .liquidGlass(cornerRadius: 999, interactive: true,
                                        tint: selected ? Color.sunset : nil)
                    .overlay(Capsule().strokeBorder(
                        selected ? Color.sunset.opacity(0.65) : Color.appFill.opacity(0.2),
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
                            .liquidGlass(cornerRadius: 999, interactive: true,
                                        tint: selected ? Color.sunset : nil)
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
            // 风格条/外部改了相机时相机条跟随居中（双向同步）
            .onChange(of: stock.cameraID) { _, newID in
                withAnimation(.tapSelect) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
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
                            .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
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
                            .liquidGlass(cornerRadius: 999, interactive: true,
                                        tint: selected ? Color.sunset : nil)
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
            .onChange(of: stock.id) { _, newID in
                withAnimation(.tapSelect) {
                    proxy.scrollTo(newID, anchor: .center)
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
        sampleAdj.clarity = 0
        sampleAdj.grainSize = 0.5
        sampleAdj.textureIntensity = 0
        sampleAdj.paletteIntensity = 100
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
/// 调色板点阵（静态内容，Equatable 后拖动时整棵跳过）
struct PaletteDotGridView: View, Equatable {
    var body: some View {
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
    }
}

struct PalettePadView: View, Equatable {
    @Binding var adj: FilmAdjustments

    /// 只比调色板三值：其它参数滑杆拖动时整棵跳过
    static func == (lhs: PalettePadView, rhs: PalettePadView) -> Bool {
        lhs.adj.paletteTone == rhs.adj.paletteTone
            && lhs.adj.paletteColor == rhs.adj.paletteColor
            && lhs.adj.paletteIntensity == rhs.adj.paletteIntensity
            && lhs.compact == rhs.compact
    }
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
                    TickRowView(litCount: Int(adj.paletteIntensity / 5) + 1)
                        .equatable()
                        .frame(height: 20)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        let ratio = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                        let next = (ratio * 100).rounded()
                        if next != adj.paletteIntensity {
                            adj.paletteIntensity = next
                        }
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
                // 点阵（静态 Equatable 子视图，拖动圆点时不重绘 100 个点）
                PaletteDotGridView().equatable()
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
                // 量化值没变不写 adj：避免同格内拖动反复触发
                // 全页重算与取景参数下发
                let nextColor = (x / width * 200 - 100).rounded()
                let nextTone = (100 - y / height * 200).rounded()
                if nextColor != adj.paletteColor {
                    adj.paletteColor = nextColor
                }
                if nextTone != adj.paletteTone {
                    adj.paletteTone = nextTone
                }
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
        case .texture: return "sparkles"
        case .adjust: return "slider.horizontal.3"
        }
    }
}

/// 液态玻璃胶囊底栏，选中项上方黄色小三角 + 高亮（参考原生截图）。
/// 编辑页整体收缩：图标/文字/内边距一并缩小，高度让给图片。
struct NativeEditTabBar: View, Equatable {
    @Binding var selection: EditPanelTab
    @Namespace private var tabGlassNamespace

    static func == (lhs: NativeEditTabBar, rhs: NativeEditTabBar) -> Bool {
        lhs.selection == rhs.selection
    }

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
                    .foregroundStyle(selection == tab ? .black : Color.appPrimaryText.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .liquidGlass(cornerRadius: 999, interactive: true,
                                 tint: selection == tab ? Color.sunset : nil)
                    .glassMorphID(selection == tab ? "editTabSelected" : nil,
                                  in: tabGlassNamespace)
                    .contentShape(Rectangle())
                }
                .animation(.tapSelect, value: selection)
                .accessibilityLabel(tab.label)
                .accessibilityValue(selection == tab ? "当前" : "")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        // 编辑底 Dock 大玻璃面（恒深色）；圆角取栏高一半
        // （24）：999 超高胶囊两端被裁切（Fu 真机反馈）
        .liquidGlassSurface(cornerRadius: 24, interactive: true)
        .liquidGlassContainer(spacing: 6)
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
    case stabilization, flash, aspect, format, hdr, torch, videoFormat
    /// 玻璃形变 id：顶栏按钮（菜单关时）与菜单卡（开时）
    /// 同 id 互斥出现，呼出/收起液态形变
    var morphID: String { "topMenu-\(self)" }
    /// 选择卡横向锚点：靠左的按钮卡片靠左，靠右的靠右，中间的居中，
    /// 卡片始终在顶栏下方，不压顶栏、不与底部控件重叠
    var alignment: Alignment {
        switch self {
        // HDR 紧跟闪光灯后（顶栏靠左），选择卡同样靠左展开
        case .stabilization, .flash, .torch, .hdr: return .leading
        case .aspect: return .center
        case .format, .videoFormat: return .trailing
        }
    }
    var cardWidth: CGFloat {
        switch self {
        case .videoFormat: return 292
        case .stabilization, .aspect: return 320
        case .format: return 292
        case .flash, .hdr, .torch: return 264
        }
    }
}

/// 拍摄页：按原生相机排布——顶栏小图标、全屏取景（网格/水平仪/变焦胶囊）、
/// 曝光补偿 / 大快门 / 六点面板、相册缩略图 / 模式胶囊 / 翻转。
/// Live 防抖在 Live 顶栏；纯视频顶栏只有常亮灯/格式/设置。
/// 所有面板/胶囊/弹窗统一液态玻璃，呼出走玻璃形变动画。
struct ContentView: View {
    @StateObject private var camera = CameraManager()
    /// 只持引用不订阅发布（订阅在 LevelOverlayHost），倾角更新不重算本页
    @State private var levelMonitor = LevelMonitor()
    @State private var stock: FilmStock = FilmStock.all[0]
    @State private var adj = FilmAdjustments()
    @State private var showAlbum = false
    @State private var toast: String?
    @State private var cubeCache: [String: CubeLUT] = [:]
    @State private var focusPoint: CGPoint?
    /// 对焦点成片归一化坐标（扣 aspect-fill 裁切后），
    /// 供预览/成片管线定位焦点用
    @State private var focusImagePoint: CGPoint?
    @State private var appeared = false
    /// 胶片风格抽屉（取景上滑呼出，默认隐藏）
    @State private var showFilmDrawer = false
    /// 六点面板：胶片/质感（默认打开先看到胶片选项）
    @State private var showControlPanel = false
    /// 二级菜单上拉展开三级（相机介绍/色彩/画质/画幅/相机条）
    @State private var controlExpanded = false
    /// 顶栏二级菜单（一次只开一个，见 TopMenu）
    @State private var topMenu: TopMenu?
    /// 拍摄模式（视频=原始录制；照片=胶片；Live=防抖滤镜相机）
    @State private var captureMode: CaptureMode = .photo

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
    @AppStorage("setLiveStab") private var preferLiveStab = 0   // Live 防抖默认关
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
    /// 只持引用不订阅发布（订阅在 HistogramOverlayHost）
    @State private var histogramStore = HistogramStore()
    @State private var toastToken = 0
    @State private var showAperture = false
    /// 对焦后曝光小太阳（原生式）：焦点框右侧小黄太阳，
    /// 上下拖动调曝光，无竖条胶囊滑杆
    @State private var showFocusExposure = false
    @State private var focusExposureToken = 0
    /// 小太阳拖动起点曝光值与跟手偏移（松手回中，曝光保留）
    @State private var focusExposureDragStart: Float?
    @State private var focusExposureSunOffset: CGFloat = 0
    @State private var apertureHideToken = 0
    /// 上次排曝光条隐藏的时间（引用盒子，赋值不触发重渲染）：
    /// 滑杆每帧都排一个 asyncAfter 是无谓的定时器堆积
    @State private var apertureHideBox = ApertureHideBox()
    /// 捏合变焦基准倍率
    @State private var pinchBaseZoom: CGFloat?
    /// 左下相册圆钮缩略图（最近拍/导入的一张）
    @State private var lastThumbnail: UIImage?
    /// 缩略图刷新令牌：删除/导入/编辑保存的通知刷新与拍摄直达
    /// 缩略图竞态时只认最新一次，旧结果不覆盖新图
    @State private var thumbnailToken = 0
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
    /// 可拖液态选择器（续批二十六）：拖动中 thumb 中心 x 与
    /// 最近档 index；nil=未拖，thumb 停在当前选中档
    @State private var zoomDragX: CGFloat?
    @State private var zoomDragIndex: Int?
    @State private var modeDragX: CGFloat?
    @State private var modeDragIndex: Int?
    /// 按住看原图：取景长按期间预览直通原图，松手恢复模拟
    @State private var holdOriginal = false
    /// 定时拍摄：0=关 / 3 / 10 秒（顶栏按钮循环，视频模式不显示）
    @State private var timerSeconds = 0
    /// 倒计时剩余秒数（nil=未在倒计时）
    @State private var countdownRemaining: Int?
    @State private var countdownTask: Task<Void, Never>?
    @State private var livePressTask: Task<Void, Never>?
    @State private var livePressTriggered = false
    @State private var liveHapticTrigger = false
    /// 收藏状态源（与风格条共用同一实例，星标一改相机条立即置顶刷新）
    @ObservedObject private var favorites = FavoriteStocksStore.shared
    /// 相机条已滚到的相机 id（与风格条 lastScrolledStockID 同理：
    /// 风格条选了别的相机时相机条跟随，本条点选先记 id 防重复滚）
    @State private var lastScrolledCameraID: String?

    /// 预览参数：锐化只作用成片，取景预览永不带锐化
    private var previewAdj: FilmAdjustments {
        var a = adj
        a.sharpeningEnabled = false
        // 光圈开时预览实时虚化（Vision 缓存掩膜低清近似，
        // 成片用真实深度）；关时恒 16 原生取景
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
            .onChange(of: preferLiveStab) { _, v in
                if let level = LiveStabilizationLevel(rawValue: v) {
                    camera.setLiveStabilization(level)
                }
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
            .onChange(of: preferRaw) { _, v in
                if v && camera.state == .running && !camera.rawSupported {
                    preferRaw = false   // 不支持时开关回弹，不假装已开
                } else if v != camera.rawEnabled { camera.setRawEnabled(v) }
            }
            .onChange(of: preferResolution) { _, v in
                if let target = PhotoResolution(rawValue: v) { camera.setResolution(target) }
            }
    }

    /// 段 3：日期戳/水印/水平仪偏好同步（视频无防抖偏好）
    private var outputPrefsSyncView: some View {
        capturePrefsSyncView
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
            .onChange(of: camera.liveStabilization) { _, v in
                preferLiveStab = v.rawValue
            }
            .onChange(of: camera.hdrEnabled) { _, v in preferHDR = v }
            .onChange(of: camera.liveStabilizationUnavailable) { _, unavailable in
                // 防抖变不可用时菜单正开着就一并收起，
                // 不留一个无入口的悬空菜单（纯视频无防抖菜单）
                if unavailable && captureMode == .live
                    && topMenu == .stabilization {
                    withAnimation(glassSpring) { topMenu = nil }
                }
            }
            .onChange(of: showAlbum) { _, open in
                if !open { loadLatestAlbumThumbnail() }
            }
            // 相册内删除/导入/编辑保存即时刷新左下缩略图，
            // 不等相册关闭（删掉最新一张后圆钮不再留旧图）
            .onReceive(NotificationCenter.default.publisher(
                for: .albumContentsChanged)) { _ in
                loadLatestAlbumThumbnail()
            }
            .onChange(of: editingCapture?.id) { _, newID in
                if newID == nil { loadLatestAlbumThumbnail() }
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
        // 大玻璃容器（续批二十四）：spacing=6 小融合距离，
        // 只有相邻/同 id 形变（顶栏按钮->菜单卡、六点->
        // 面板、选中模式/变焦）才融合，远距离玻璃互不拉扯；
        // 快门本体不套玻璃外圈不变形。拍摄面恒深色 scheme。
        LiquidGlassContainer(spacing: 6) {
        ZStack {
                Color.appBackground.ignoresSafeArea()
                // 极淡光晕给底部玻璃一点折射底色，不抢取景
                // 径向渐变代替 blur：同等柔光晕，不走离屏模糊通道
                // （取景 60fps 下每帧合成省一次大半径 blur）
                Circle().fill(RadialGradient(
                    colors: [Color.sunset.opacity(0.10), .clear],
                    center: .center, startRadius: 0, endRadius: 160))
                    .frame(width: 320, height: 320)
                    .offset(x: -150, y: 380)
                    .allowsHitTesting(false)

                GeometryReader { geo in
                    VStack(spacing: 0) {
                        // 层级淡化：一级菜单（顶栏/底部）被二级面板压住时淡化
                        topBar
                            .opacity(showFilmDrawer || showControlPanel || showGuide ? 0.3 : 1)
                            .allowsHitTesting(!(showFilmDrawer || showControlPanel || showGuide))
                        preview(width: geo.size.width,
                                height: max(240, geo.size.height - 72 - 198))
                        bottomControls
                            .opacity(anyPanelOpen ? 0.18 : 1)
                            .allowsHitTesting(!anyPanelOpen)
                    }
                    .animation(glassSpring, value: anyPanelOpen)
                }

                panelOverlays
                // 浮层层级审计：面板 5/6、顶栏菜单 7、引导 10；
                // 倒计时/提示/错误条恒在面板之上不被压住（8/9）
                countdownOverlay.zIndex(8)
                toastOverlay.zIndex(9)
                errorBanner.zIndex(9)
        }
        // 面板/菜单/浮层显隐统一弹簧：即使个别状态改动没包
        // withAnimation（如 Live 关闭时顺手收防抖菜单、点齿轮
        // 收菜单），过渡也不硬切
        .animation(glassSpring, value: topMenu)
        .animation(glassSpring, value: showFilmDrawer)
        .animation(glassSpring, value: showControlPanel)
        .animation(glassSpring, value: showAperture)
        .animation(glassSpring, value: showGuide)
        .animation(glassSpring, value: toast)
        .animation(glassSpring, value: camera.errorMessage)
        }
        .environment(\.colorScheme, .dark)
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

    /// 左下相册圆钮缩略图：取 APP 内相册最新一张；相册空了
    /// （如删光）必须清掉旧图回占位图标，旧版 guard 直接
    /// return 会把已删照片留在圆钮上（Fu 反馈）。
    private func loadLatestAlbumThumbnail() {
        thumbnailToken += 1
        let token = thumbnailToken
        DispatchQueue.global(qos: .utility).async {
            let imageExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png"]
            let latest = PhotoSaver.AppAlbum.listItems()
                .first(where: { imageExtensions.contains($0.pathExtension.lowercased()) })
            let thumb = latest.flatMap {
                ExportImageNormalizer.downsampledImage(url: $0, maxPixelSize: 240)
            }
            DispatchQueue.main.async {
                guard thumbnailToken == token else { return }
                lastThumbnail = thumb
            }
        }
    }

    /// 保留设置开：恢复上次格式/像素/Live 防抖/HDR/镜像/声音/水印日期；
    /// 关：每次启动回到默认（原生「保留设置」行为）
    private func applyPersistedSettings() {
        // 1.0.3：水印/时间戳改默认关闭，老用户存的日期戳一次性清掉，
        // 之后在设置里自己开的照常保留
        if !markDefaultOff103 {
            preferMarkStyle = 0
            markDefaultOff103 = true
        }
        if !retainSettings {
            preferRaw = false; preferResolution = 24; preferLiveStab = 0
            preferHDR = true; preferMarkStyle = 0
            preferMarkPosition = 0; preferMarkText = ""
            showGrid = true; showLevel = true
            showHistogram = false; showZebra = false
        }
        camera.rawEnabled = preferRaw
        camera.resolution = PhotoResolution(rawValue: preferResolution) ?? .mp24
        camera.liveStabilization = LiveStabilizationLevel(rawValue: preferLiveStab) ?? .off
        camera.hdrEnabled = preferHDR
        camera.mirrorFront = mirrorFront
        camera.shutterSound = shutterSound
        adj.markStyle = Self.markStyle(fromCode: preferMarkStyle)
        adj.markPosition = Self.markPosition(fromCode: preferMarkPosition)
        adj.customDateText = preferMarkText
        camera.setOriginalMode(adj.originalMode,
                               sharpeningEnabled: adj.sharpeningEnabled)
        camera.apertureValue = adj.aperture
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
                // 变化不明显就不发布：发布只重绘直方图小窗
                // （HistogramOverlayHost 隔离订阅），静态场景免重渲染
                if !bins.isEmpty,
                   bins.count != histogramStore.bins.count
                    || zip(bins, histogramStore.bins).contains(where: { abs($0 - $1) > 0.02 }) {
                    histogramStore.bins = bins
                }
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
    }

    private var histogramOverlay: some View {
        HistogramOverlayHost(store: histogramStore)
    }

    /// 新手引导：首次打开出现，可跳过，只出现一次（设置页可重看）
    private var guideOverlay: some View {
        let pages: [(String, String, String)] = [
            ("camera.aperture", "光圈与风格", "点快门左侧光圈钮调 ƒ 值景深虚化（双击关闭）；取景上滑选模拟相机，横滑缩略图换风格"),
            ("circle.grid.3x3.fill", "六点选相机和质感", "点右下六点选原生/油润/胶片预设与模拟相机/质感，上拉展开三级详情"),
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
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                Image(systemName: pages[guidePage].0)
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(Color.sunset)
                    .frame(height: 54)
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
                        .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                }
            }
            .padding(24)
            .liquidGlassSurface(cornerRadius: 32)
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
        thumbnailToken += 1
        let token = thumbnailToken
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
            DispatchQueue.main.async {
                guard thumbnailToken == token else { return }
                lastThumbnail = ui
            }
        }
    }

    /// 拍完直接保存：套当前模拟（原片直通）中心裁画幅后先存 APP 内
    /// 相册（RAW/Live 一并），不自动进系统相册；用户在相册查看页点
    /// 「保存到系统相册」才导出。编辑改到相册里点图再进。
    private func saveCaptureDirectly(_ capture: CapturedPhoto) {
        let currentStock = stock, lut = cubeLUT
        let currentAdj = adj   // 光圈保留：成片虚化
        let hdrOn = camera.hdrEnabled
        showToast("保存中…")
        Task.detached(priority: .userInitiated) {
            // 原生无修改直通系统原文件：不解码、不重编码，
            // P3/HDR gain map/EXIF/Live 配对标识原样保留，
            // 这是与系统相机同画质的唯一路径。条件任一不满足
            // （胶片/油润去锐化/水印/画幅裁切/手动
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
               currentAdj.aperture >= 15.9,
               currentAdj.markStyle == .off,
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
                        metadata: nil,
                        liveContentIdentifier: capture.liveContentIdentifier)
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
            // 光圈深度/抠图同步裁切（与 gain map 同理按比例）
            func croppedAux(_ aux: CIImage?) -> CIImage? {
                guard let aux, base.extent != capture.orientedImage.extent,
                      capture.orientedImage.extent.width > 0,
                      capture.orientedImage.extent.height > 0
                else { return aux }
                let sx = aux.extent.width / capture.orientedImage.extent.width
                let sy = aux.extent.height / capture.orientedImage.extent.height
                let e = base.extent
                return aux.cropped(to: CGRect(
                    x: (e.origin.x - capture.orientedImage.extent.origin.x) * sx
                        + aux.extent.origin.x,
                    y: (e.origin.y - capture.orientedImage.extent.origin.y) * sy
                        + aux.extent.origin.y,
                    width: e.width * sx, height: e.height * sy))
            }
            let processed = FilmProcessor.shared.process(
                base, stock: currentStock, adj: currentAdj, cubeLUT: lut,
                seed: CGFloat.random(in: 0...100),
                focusPoint: capture.focusPoint,
                depthImage: croppedAux(capture.depthImage),
                matteImage: croppedAux(capture.matteImage),
                focalLengthMM: DepthSidecar.focalLengthMM(
                    fromMetadata: capture.metadata),
                visionDepthFallback: true)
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
            // Live 静图无 gain map 也走 HEIF 对齐原生格式
            // （旧链路回退 JPEG）；编码失败再回退 JPEG
            guard let jpeg = FilmProcessor.shared.renderHEIF(
                    processed, gainMap: gainMap, adj: currentAdj)
                ?? (capture.isLiveCameraCapture
                    ? FilmProcessor.shared.renderHEIFStill(
                        processed, adj: currentAdj)
                    : nil)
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
                    // 相机/镜头/ISO/焦距/EV/快门写回成片 EXIF
                    metadata: capture.metadata,
                    liveContentIdentifier: capture.liveContentIdentifier,
                    depthSidecar: DepthSidecar.make(
                        aperture: currentAdj.aperture,
                        focus: capture.focusPoint,
                        depth: croppedAux(capture.depthImage),
                        matte: croppedAux(capture.matteImage),
                        focalLengthMM: DepthSidecar.focalLengthMM(
                            fromMetadata: capture.metadata),
                        originalData: capture.originalData))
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
            showAperture = false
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
        .liquidGlassSurface(cornerRadius: 28)
        .glassMorphID(menu.morphID, in: glassNamespace)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .onTapGesture {}
    }

    /// 分段选项行（单层：不再套外层液态玻璃胶囊底，
    /// 每个选项自带一层底，选中橙底、未选淡底）
    private func menuSegments<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
    }

    /// 防抖菜单只属于 Live 相机；纯视频模式无防抖入口。
    private var stabilizationMenuCard: some View {
        menuCard(.stabilization, title: "防抖",
                 note: "Live 防抖默认关闭，手动开启；片段与静图同滤镜") {
            menuSegments {
                ForEach(LiveStabilizationLevel.allCases) { level in
                    segmentButton(level.label,
                                  selected: camera.liveStabilization == level) {
                        camera.setLiveStabilization(level)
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
                    ? "滤镜烘入片段；点按照片，长按 Live；防抖在顶栏手动开"
                    : "原生相机录制，不套滤镜、不要防抖") {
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
            }
        }
    }


    // MARK: 顶栏（照片闪光/HDR/画幅/格式；Live 帧率/防抖；视频常亮/格式）

    private var topBar: some View {
        HStack(spacing: 0) {
            if captureMode == .live {
                // Live 顶栏：帧率 / 防抖 / 设置，防抖在设置与
                // 帧率之间（Fu 定版），默认关手动开
                Spacer()
                if camera.isLiveSynthesizing {
                    Text("合成中").font(.caption.bold())
                        .foregroundStyle(Color.sunset)
                        .transition(.opacity)
                }
                videoFormatTopButton
                    .transition(.opacity)
                stabilizationTopButton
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
                    .liquidGlass(cornerRadius: 999)
                    .transition(.opacity)
                }
                videoFormatTopButton
                    .transition(.opacity)
            } else {
                // 照片档无 Live 图标（Fu 定版）：闪光灯移到
                // 原 Live 位置（HDR 之后）
                hdrTopButton
                flashTopButton
                aspectTopButton
                formatTopButton
            }

            // 设置齿轮放最后
            settingsTopButton
        }
        .font(.system(size: 19, weight: .medium))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8).padding(.vertical, 5)
        // 顶部 Dock 大玻璃面：整条顶栏一块 regular 玻璃，
        // 内嵌按钮玻璃在容器内形变融合（续批二十四）
        .liquidGlassSurface(cornerRadius: 26)
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
        // 防抖图标显隐时其余按钮平滑补位，不跳不留空；
        // 顶栏各图标状态/打开态统一点选过渡，不生硬跳变
        .animation(.tapSelect, value: camera.liveStabilizationUnavailable)
        .animation(.tapSelect, value: topMenu)
        .animation(.tapSelect, value: camera.hdrEnabled)
        .animation(.tapSelect, value: camera.flashMode)
        .animation(.tapSelect, value: captureMode)
    }

    /// Live 防抖按钮：点开二级菜单选 关闭/一级/二级/三级。
    /// 只在 Live 顶栏出现；纯视频模式无此按钮。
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
            .liquidGlass(cornerRadius: 14, interactive: true,
                         tint: topMenu == .stabilization ? Color.sunset : nil)
            .glassMorphID(topMenu == .stabilization ? nil : TopMenu.stabilization.morphID,
                          in: glassNamespace)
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
                .liquidGlass(cornerRadius: 14, interactive: true,
                         tint: topMenu == .torch ? Color.sunset : nil)
            .glassMorphID(topMenu == .torch ? nil : TopMenu.torch.morphID,
                          in: glassNamespace)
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
                .liquidGlass(cornerRadius: 14, interactive: true,
                         tint: topMenu == .videoFormat ? Color.sunset : nil)
            .glassMorphID(topMenu == .videoFormat ? nil : TopMenu.videoFormat.morphID,
                          in: glassNamespace)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("视频格式 \(camera.videoFormat.label)，点开选择")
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
                .liquidGlass(cornerRadius: 14, interactive: true)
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
            .liquidGlass(cornerRadius: 14, interactive: true,
                         tint: topMenu == .flash ? Color.sunset : nil)
            .glassMorphID(topMenu == .flash ? nil : TopMenu.flash.morphID,
                          in: glassNamespace)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("闪光灯，点开选择")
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
            .liquidGlass(cornerRadius: 14, interactive: true,
                         tint: topMenu == .aspect ? Color.sunset : nil)
            .glassMorphID(topMenu == .aspect ? nil : TopMenu.aspect.morphID,
                          in: glassNamespace)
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
            .liquidGlass(cornerRadius: 14, interactive: true,
                         tint: topMenu == .format ? Color.sunset : nil)
            .glassMorphID(topMenu == .format ? nil : TopMenu.format.morphID,
                          in: glassNamespace)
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
            .liquidGlass(cornerRadius: 14, interactive: true,
                         tint: topMenu == .hdr ? Color.sunset : nil)
            .glassMorphID(topMenu == .hdr ? nil : TopMenu.hdr.morphID,
                          in: glassNamespace)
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
        .liquidGlassSurface(cornerRadius: 28)
        .glassMorphID(TopMenu.format.morphID, in: glassNamespace)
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
                .liquidGlass(cornerRadius: 14, interactive: true, tint: selected ? tint : nil)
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
            if captureMode == .video, !camera.videoPipelineReady {
                // 懒加载占位：管线就绪校验通过前不绑定原生
                // 预览层（冷启动直点视频/切档重配期间），
                // 不拿未就绪会话句柄硬绑防闪退黑屏
                ZStack {
                    Color.black.opacity(0.55)
                    VStack(spacing: 14) {
                        ProgressView().tint(Color.appPrimaryText)
                        Text("视频准备中…")
                            .font(.subheadline)
                            .foregroundStyle(Color.appPrimaryText.opacity(0.8))
                    }
                }
                .transition(.opacity)
            } else if camera.state == .running, captureMode == .video {
                // 视频原生管线：预览层直连会话，不套帧处理
                NativeVideoPreviewView(session: camera.captureSession)
                    .transition(.opacity)
            } else if camera.state == .running {
                FilmPreviewView(camera: camera, stock: stock,
                                adj: previewAdj, cubeLUT: cubeLUT,
                                zebra: showZebra && captureMode == .photo
                                    && !adj.originalMode && !holdOriginal,
                                // 取景框原生：视频直通原帧；原片直通；
                                // 按住看原图时长按直通，松手恢复模拟
                                rawPreview: captureMode == .video || holdOriginal
                                    || (captureMode == .photo && adj.originalMode
                                        && adj.aperture >= 15.9),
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
                // 原生对焦框：黄色方框 + 四边中点内 tick
                ZStack {
                    Rectangle()
                        .stroke(Color.yellow, lineWidth: 1.2)
                        .frame(width: 68, height: 68)
                    ForEach(0..<4, id: \.self) { i in
                        Rectangle()
                            .fill(Color.yellow)
                            .frame(width: i % 2 == 0 ? 1.2 : 7,
                                   height: i % 2 == 0 ? 7 : 1.2)
                            .offset(x: i == 1 ? -30.5 : (i == 3 ? 30.5 : 0),
                                    y: i == 0 ? -30.5 : (i == 2 ? 30.5 : 0))
                    }
                }
                .shadow(color: .black.opacity(0.35), radius: 1)
                .position(focusPoint)
                .allowsHitTesting(false)
                .transition(.scale(scale: 1.25).combined(with: .opacity))
            }
            if showAperture && camera.state == .running {
                apertureOverlay
                    .transition(.opacity)
            }
            if showFocusExposure, let focusPoint,
               camera.state == .running, captureMode == .photo {
                focusExposureSun(at: focusPoint, width: width)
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
            if !anyPanelOpen {
                zoomCapsule.padding(.bottom, (height - previewHeight) / 2 + 14)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            // 前置双钮（照原相机图）：左=双箭头扩/收视野（广角全幅/
            // 裁切收窄），右=旋转取景框（人像框+双弯箭头，切竖/横构图）。
            // 仅前置照片模式；后置不出现。原前置 1× 胶囊已取消。
            if camera.position == .front && captureMode == .photo
                && camera.state == .running && !anyPanelOpen {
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
            // 对焦后曝光小太阳短暂出现（原生式），3.5s 自动藏
            withAnimation(.tapSelect) { showFocusExposure = true }
            focusExposureSunOffset = 0
            scheduleFocusExposureHide()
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
        LevelOverlayHost(monitor: levelMonitor)
    }


    /// 曝光小太阳自动隐藏（拖动续时；拖动中不藏）
    private func scheduleFocusExposureHide() {
        focusExposureToken += 1
        let token = focusExposureToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
            if focusExposureToken == token,
               focusExposureDragStart == nil {
                withAnimation(.tapSelect) {
                    showFocusExposure = false
                }
            }
        }
    }

    /// 对焦曝光小太阳（原生式）：焦点框右侧小黄太阳，
    /// 上下拖动（任意行程、无轨道胶囊）调曝光补偿，
    /// 太阳跟手移动、松手回中；双击太阳归零。
    /// 命中区透明放大好拖，视觉只有小太阳本身。
    private func focusExposureSun(at point: CGPoint,
                                  width: CGFloat) -> some View {
        let x = min(point.x + 56, width - 24)
        return Image(systemName: "sun.max.fill")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(Color.yellow)
            .shadow(color: .black.opacity(0.45), radius: 2)
            .frame(width: 52, height: 72)
            .contentShape(Rectangle())
            .position(x: x, y: point.y + focusExposureSunOffset)
            // 全局坐标：太阳跟手移动时本地坐标会漂移反馈
            .gesture(DragGesture(minimumDistance: 0,
                                 coordinateSpace: .global)
                .onChanged { value in
                    if focusExposureDragStart == nil {
                        focusExposureDragStart = camera.exposureBias
                    }
                    let start = focusExposureDragStart
                        ?? camera.exposureBias
                    // 上拖变亮、下拖变暗；约 160pt 走满全程
                    let limits = camera.exposureBiasLimits
                    let span = max(limits.upperBound
                                   - limits.lowerBound, 0.1)
                    let delta = Float(-value.translation.height
                                      / 160) * span
                    camera.setExposureBias(
                        min(max(start + delta, limits.lowerBound),
                            limits.upperBound))
                    focusExposureSunOffset = min(
                        max(value.translation.height, -72), 72)
                }
                .onEnded { _ in
                    focusExposureDragStart = nil
                    withAnimation(.tapSelect) {
                        focusExposureSunOffset = 0
                    }
                    scheduleFocusExposureHide()
                })
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                camera.setExposureBias(0)
                Haptics.impact(.medium)
                scheduleFocusExposureHide()
            })
            .accessibilityLabel("曝光补偿，上下拖动调整，双击归零")
    }

    /// 光圈面板自动收起（按钮呼出给 6s 慢慢调；
    /// 拖动滑杆/双击归零都重新计时，拖到一半不消失）
    private func scheduleApertureHide(after delay: TimeInterval = 3.5) {
        // 拖动中每帧调用：1 秒内只排一次（隐藏时刻最多提前
        // 不到 1 秒，松手后仍有约 5 秒可调，不影响操作）
        let now = Date().timeIntervalSince1970
        if delay > 4, now - apertureHideBox.lastScheduledAt < 1 {
            return
        }
        apertureHideBox.lastScheduledAt = now
        apertureHideToken += 1
        let token = apertureHideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            if apertureHideToken == token {
                withAnimation(glassSpring) {
                    showAperture = false
                }
            }
        }
    }

    /// 光圈档位（ƒ 值）：16=关，1.4 最强虚化
    private static let apertureStops: [Double] =
        [1.4, 1.8, 2, 2.8, 4, 5.6, 8, 16]

    private func apertureLabel(_ f: Double) -> String {
        if f >= 15.9 { return "关" }
        return f == f.rounded() ? "ƒ/\(Int(f))"
            : String(format: "ƒ/%.1f", f)
    }

    /// 双击光圈面板关闭虚化（ƒ/16 全清晰）
    private func resetAperture() {
        withAnimation(.tapSelect) {
            adj.aperture = 16
            camera.apertureValue = 16
        }
        Haptics.impact(.medium)
        showToast("光圈已关，全清晰")
        scheduleApertureHide()
    }

    /// 光圈面板：横滑杆 ƒ/1.4...ƒ/8/关（对数刻度档位吸附），
    /// 双击关闭。预览实时虚化（Vision 掩膜），成片真实深度。
    private var apertureOverlay: some View {
        VStack {
            Spacer()
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Text("光圈").font(.caption2.bold())
                    Text(apertureLabel(adj.aperture))
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(adj.aperture < 15.9
                                         ? Color.sunset
                                         : Color.appPrimaryText)
                }
                .foregroundStyle(Color.appPrimaryText)
                GuardedSlider(value: Binding(
                    get: { log2(adj.aperture) },
                    set: { v in
                        let raw = pow(2.0, v)
                        let snapped = Self.apertureStops.min {
                            abs(log2($0 / raw)) < abs(log2($1 / raw))
                        } ?? 16
                        if snapped != adj.aperture {
                            adj.aperture = snapped
                            camera.apertureValue = snapped
                            Haptics.impact(.light)
                        }
                        scheduleApertureHide(after: 6)
                    }),
                    range: (log2(1.4) ... log2(16.0)))
                    .frame(width: 220)
                HStack {
                    Text("ƒ/1.4").font(.caption2)
                    Spacer()
                    Text("关").font(.caption2)
                }
                .foregroundStyle(Color.appPrimaryText)
                .frame(width: 220)
            }
            .padding(.vertical, 8).padding(.horizontal, 14)
            .liquidGlassSurface(cornerRadius: 20, interactive: true)
            .padding(.bottom, 68)
        }
        .simultaneousGesture(
            TapGesture(count: 2).onEnded { resetAperture() })
        .accessibilityElement(children: .contain)
        .accessibilityHint("光圈滑杆，左大光圈虚化强，右关，双击关闭")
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
        // 可拖液态选择器（Fu 红圈：按道理都可以拖动）：
        // thumb 染色玻璃跟手横移，跨档轻震+即时切倍率，
        // 松手吸附最近档；点按任意档同样生效（minimumDistance 0）
        let stops: [CGFloat] = camera.hasUltraWide ? [0.5, 1, 2, 5] : [1, 2, 5]
        let item: CGFloat = 42, spacing: CGFloat = 2, pad: CGFloat = 6
        let step = item + spacing
        let width = item * CGFloat(stops.count) + spacing * CGFloat(stops.count - 1) + pad * 2
        let centers = stops.indices.map { pad + item / 2 + CGFloat($0) * step }
        // 未拖时 thumb 按当前倍率对数插值（捏合连续变焦也跟随）
        let restX: CGFloat = {
            let z = min(max(camera.zoom, stops.first ?? 1), stops.last ?? 5)
            for i in 1..<stops.count where z <= stops[i] {
                let t = CGFloat((log(Double(z)) - log(Double(stops[i - 1]))) / (log(Double(stops[i])) - log(Double(stops[i - 1]))))
                return centers[i - 1] + (centers[i] - centers[i - 1]) * t
            }
            return centers.last ?? pad + item / 2
        }()
        let activeIndex = zoomDragIndex
            ?? stops.indices.min(by: { abs(stops[$0] - camera.zoom) < abs(stops[$1] - camera.zoom) }) ?? 0
        return ZStack(alignment: .leading) {
            Color.clear.frame(width: width, height: item + 8)
                .liquidGlassSurface(cornerRadius: 999, interactive: true)
            // 液态 thumb：落日橙染色玻璃，拖动跟手、松手吸附；
            // 按下展开放大气泡时 thumb 退淡，气泡唱主角
            Color.clear.frame(width: item, height: item)
                .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                .glassMorphID("selectedZoom", in: glassNamespace)
                .scaleEffect(zoomDragX == nil ? 1.08 : 1.18)
                .opacity(zoomDragX == nil ? 1 : 0.35)
                .offset(x: (zoomDragX ?? restX) - item / 2)
            HStack(spacing: spacing) {
                ForEach(Array(stops.enumerated()), id: \.offset) { i, stop in
                    Text(stop == 0.5 ? ".5" : stop == 1 ? "1×" : "\(Int(stop))")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(i == activeIndex ? .black : Color.appPrimaryText)
                        .opacity(zoomDragX != nil && i == activeIndex ? 0.2 : 1)
                        .frame(width: item, height: item)
                }
            }
            .padding(.horizontal, pad)
            // 放大液态气泡：按下展开大号透明玻璃泡折射胶囊，
            // 泡内倍率放大，拖动跟手（续批二十七）
            if let dragX = zoomDragX {
                LiquidDragBubble(
                    diameter: 86,
                    label: stops[activeIndex] == 0.5 ? ".5"
                        : stops[activeIndex] == 1 ? "1×"
                        : "\(Int(stops[activeIndex]))",
                    fontSize: 24)
                    .offset(x: dragX - 43,
                            y: -(86 - (item + 8)) / 2)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .frame(width: width, height: item + 8)
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard camera.state == .running else { return }
                let x = min(max(v.location.x, centers.first ?? 0), centers.last ?? width)
                // 首次按下弹簧展开气泡，拖动中直接跟手不带动画
                if zoomDragX == nil {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.72)) {
                        zoomDragX = x
                    }
                } else {
                    zoomDragX = x
                }
                let idx = centers.indices.min(by: { abs(centers[$0] - x) < abs(centers[$1] - x) }) ?? 0
                if idx != zoomDragIndex {
                    zoomDragIndex = idx
                    Haptics.impact(.light)
                    camera.setDisplayZoom(stops[idx])
                }
            }
            .onEnded { _ in
                withAnimation(.tapSelect) { zoomDragX = nil; zoomDragIndex = nil }
            })
        .disabled(camera.state != .running)
        .opacity(camera.state == .running ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("变焦选择器，可拖动或点按")
        .accessibilityValue("\(camera.zoom) 倍")
    }

    // MARK: 底部（曝光补偿 / 大快门 / 六点面板 + 相册 / 模式胶囊 / 翻转）

    private var bottomControls: some View {
        // 底部 Dock 大玻璃面：快门行+模式行整块 regular
        // 玻璃（快门本体仍原生环不套玻璃），选中模式/
        // 变焦染色玻璃在容器内形变（续批二十四）
        VStack(spacing: 10) {
            shutterRow
            modeRow
        }
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 10)
        .liquidGlassSurface(cornerRadius: 36)
        .padding(.horizontal, 10).padding(.bottom, 6)
    }

    private var shutterRow: some View {
        HStack {
            // 光圈钮只在照片档（Fu：曝光按钮改回光圈，曝光
            // 三杆面板删）。点按呼出/收起光圈滑杆；开虚化时
            // 显示 ƒ 值并变落日橙。Live/视频占位保快门居中。
            if captureMode != .photo {
                Color.clear.frame(width: 58, height: 58)
            } else {
            Button {
                withAnimation(glassSpring) {
                    showFilmDrawer = false
                    showControlPanel = false
                    topMenu = nil
                    showAperture.toggle()
                }
                if showAperture { scheduleApertureHide(after: 6) }
                Haptics.impact(.light)
            } label: {
                // 光圈钮：关时 ƒ 图标，开时 ƒ 值
                Group {
                    if adj.aperture < 15.9 {
                        Text(apertureLabel(adj.aperture))
                            .font(.system(size: 15, weight: .bold)
                                .monospacedDigit())
                    } else {
                        Image(systemName: "camera.aperture")
                            .font(.system(size: 21, weight: .semibold))
                    }
                }
                .foregroundStyle(showAperture || adj.aperture < 15.9
                                 ? .black : Color.appPrimaryText)
                .frame(width: 58, height: 58, alignment: .center)
                .liquidGlass(cornerRadius: 999, interactive: true,
                             tint: showAperture || adj.aperture < 15.9
                                 ? Color.sunset : nil)
            }
            .disabled(camera.state != .running)
            .opacity(camera.state == .running ? 1 : 0.45)
            .accessibilityLabel("光圈调节，点开滑杆，双击关闭")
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
                // Live 震动在 touch down（PressReporting
                // 回调）触发，这里不重复震
                if captureMode != .live {
                    Haptics.impact(.medium)
                }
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
            .buttonStyle(PressReportingButtonStyle { pressed in
                // Live 震动新策略（Fu 定版）：touch down
                // 即震一下，不等长按判定、不依赖手势成功；
                // 长按触发合成后定时双震收尾
                guard captureMode == .live else { return }
                if pressed {
                    guard livePressTask == nil,
                          !camera.isCapturing else { return }
                    // sensoryFeedback 对照（GPT 审查）：与
                    // generator 双路触发，任一路生效即有感；
                    // prepare 预热在 impact 内已做
                    liveHapticTrigger.toggle()
                    Haptics.impact(.medium)
                    livePressTriggered = false
                    livePressTask = Task {
                        try? await Task.sleep(
                            nanoseconds: 400_000_000)
                        guard !Task.isCancelled else { return }
                        await MainActor.run {
                            livePressTriggered = true
                            camera.captureLivePhoto()
                            DispatchQueue.main.asyncAfter(
                                deadline: .now() + 1.6) {
                                Haptics.doubleLight()
                            }
                        }
                    }
                } else {
                    livePressTask?.cancel()
                    livePressTask = nil
                    if !livePressTriggered, !camera.isCapturing {
                        camera.captureLiveStill()
                    }
                    livePressTriggered = false
                }
            })
            .sensoryFeedback(trigger: liveHapticTrigger) { _, _ in
                Haptics.enabled ? .impact(weight: .medium) : nil
            }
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
                        showAperture = false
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
                    .foregroundStyle(showControlPanel ? .black
                                     : adj.texture != .standard
                                     ? Color.sunset : Color.appPrimaryText)
                    .frame(width: 58, height: 58)
                    .liquidGlass(cornerRadius: 999, interactive: true,
                                 tint: showControlPanel ? Color.sunset : nil)
                    .glassMorphID(showControlPanel ? nil : "controlPanel",
                                  in: glassNamespace)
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

            // 模式胶囊：视频 / 照片 / Live（可拖液态选择器，
            // Fu 红圈：thumb 跟手、跨档轻震、松手吸附并切换，
            // 点按同样切换；录制/合成中拖到别档松手明示拦截）
            modeCapsule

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

    private var modeCapsule: some View {
        let modes = CaptureMode.allCases
        let item: CGFloat = 70, height: CGFloat = 40, spacing: CGFloat = 2, pad: CGFloat = 4
        let step = item + spacing
        let width = item * CGFloat(modes.count) + spacing * CGFloat(modes.count - 1) + pad * 2
        let centers = modes.indices.map { pad + item / 2 + CGFloat($0) * step }
        let current = modes.firstIndex(of: captureMode) ?? 1
        let activeIndex = modeDragIndex ?? current
        return ZStack(alignment: .leading) {
            Color.clear.frame(width: width, height: height + pad * 2)
                .liquidGlass(cornerRadius: 999, interactive: true)
            Color.clear.frame(width: item, height: height)
                .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                .glassMorphID("selectedMode", in: glassNamespace)
                .scaleEffect(modeDragX == nil ? 1.04 : 1.1)
                .opacity(modeDragX == nil ? 1 : 0.35)
                .offset(x: (modeDragX ?? centers[current]) - item / 2)
            HStack(spacing: spacing) {
                ForEach(Array(modes.enumerated()), id: \.offset) { i, mode in
                    Text(mode.rawValue)
                        .font(.subheadline.bold())
                        .foregroundStyle(i == activeIndex
                                         ? .black : Color.appPrimaryText.opacity(0.85))
                        .opacity(modeDragX != nil && i == activeIndex ? 0.2 : 1)
                        .frame(width: item, height: height)
                }
            }
            .padding(pad)
            // 放大液态气泡：按下展开、拖动跟手、松手收缩
            // 吸附切模式；泡心略上抬不压屏幕底（续批二十七）
            if let dragX = modeDragX {
                LiquidDragBubble(diameter: 94,
                                 label: modes[activeIndex].rawValue,
                                 fontSize: 22)
                    .offset(x: dragX - 47,
                            y: -(94 - (height + pad * 2)) / 2 - 8)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .frame(width: width, height: height + pad * 2)
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                let x = min(max(v.location.x, centers.first ?? 0), centers.last ?? width)
                // 首次按下弹簧展开气泡，拖动中直接跟手不带动画
                if modeDragX == nil {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.72)) {
                        modeDragX = x
                    }
                } else {
                    modeDragX = x
                }
                let idx = centers.indices.min(by: { abs(centers[$0] - x) < abs(centers[$1] - x) }) ?? current
                if idx != modeDragIndex {
                    modeDragIndex = idx
                    Haptics.impact(.light)
                }
            }
            .onEnded { _ in
                let idx = modeDragIndex ?? current
                withAnimation(.tapSelect) { modeDragX = nil; modeDragIndex = nil }
                // 松手吸附后才切管线（拖动中不反复重配会话）；
                // 录制/合成拦截与提示走 switchMode 原逻辑
                if modes[idx] != captureMode { switchMode(modes[idx]) }
            })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("拍摄模式选择器，可拖动或点按")
        .accessibilityValue(captureMode.rawValue)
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
            showAperture = false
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
            .liquidGlassSurface(cornerRadius: 30)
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
            showAperture = false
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
            .liquidGlassSurface(cornerRadius: 34)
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
                    .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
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
            PalettePadView(adj: $adj).equatable()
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
                    precache: true).equatable()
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
            .liquidGlassSurface(cornerRadius: 34)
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
            .liquidGlass(cornerRadius: 999, interactive: true,
                                        tint: selected ? Color.sunset : nil)
            .glassMorphID(selected ? "selectedPreset" : nil, in: glassNamespace)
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
                precache: true).equatable()
            strengthRow
            TextureControlsView(adj: $adj).equatable()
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
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .liquidGlass(cornerRadius: 999, interactive: true)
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
                                .font(.caption).foregroundStyle(Color.appPrimaryText.opacity(0.75))
                                .frame(width: 32, height: 32)
                                .liquidGlass(cornerRadius: 999, interactive: true)
                        }
                        .accessibilityLabel("删除 \(name)")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .liquidGlass(cornerRadius: 14, interactive: true)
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
                                .liquidGlass(cornerRadius: 999)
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
                            .liquidGlass(cornerRadius: 16, interactive: true, tint: selected ? Color.sunset : nil)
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
    /// 相机 -> 风格 id 集（静态预计算）：面板开着拖滑杆时 body
    /// 反复重算，旧版每次都 filter 全风格表建新数组
    private static let stockIDsByCamera: [String: Set<String>] = {
        var map: [String: Set<String>] = [:]
        for item in FilmStock.all {
            map[item.cameraID, default: []].insert(item.id)
        }
        return map
    }()

    private var orderedCameras: [FilmStock.CameraSimulation] {
        FilmStock.cameras.filter { cameraHasFavorite($0.id) }
            + FilmStock.cameras.filter { !cameraHasFavorite($0.id) }
    }

    private func cameraHasFavorite(_ cameraID: String) -> Bool {
        guard let ids = Self.stockIDsByCamera[cameraID] else { return false }
        return !ids.isDisjoint(with: favorites.ids)
    }

    /// 模拟相机栏（最上，胶片/质感与原图下方）：横滑选相机，收藏置顶。
    /// 与下方风格条双向滚动同步：点相机 -> stock 变 -> 风格条
    /// onChange 跟随居中；点风格（跨相机）-> stock.cameraID 变 ->
    /// 本条 onChange 跟随居中。scrollTo 不改选中，不成环；
    /// lastScrolledCameraID 去重本条点选与 onChange 的同一次滚动。
    private var cameraStripSection: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(orderedCameras) { cameraItem in
                        let selected = stock.cameraID == cameraItem.id
                        Button {
                            lastScrolledCameraID = cameraItem.id
                            // 点相机优先落到该相机收藏的风格（置顶的意义所在）
                            withAnimation(.tapSelect) {
                                if let first = favorites.ordered(
                                    FilmStock.stocks(forCamera: cameraItem.id)).first {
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
                            .liquidGlass(cornerRadius: 999, interactive: true,
                                        tint: selected ? Color.sunset : nil)
                            .overlay(Capsule().strokeBorder(
                                selected ? Color.sunset.opacity(0.65) : Color.appFill.opacity(0.2), lineWidth: 1))
                        }
                        .id(cameraItem.id)
                        .animation(.tapSelect, value: selected)
                        .disabled(adj.originalMode)
                        .opacity(adj.originalMode ? 0.4 : 1)
                        .accessibilityLabel(cameraItem.name)
                        .accessibilityValue(selected ? "当前" : "")
                    }
                }
                .padding(.vertical, 2)
            }
            .onAppear {
                lastScrolledCameraID = stock.cameraID
                proxy.scrollTo(stock.cameraID, anchor: .center)
            }
            .onChange(of: stock.cameraID) { _, newID in
                guard lastScrolledCameraID != newID else { return }
                lastScrolledCameraID = newID
                withAnimation(.tapSelect) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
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
/// 视频模式原生预览：AVCaptureVideoPreviewLayer 直连会话，
/// 系统默认管线（Fu 定版），不套滤镜/帧处理，帧率与录制
/// 档位天然一致，HDR 点亮由系统预览层负责。
struct NativeVideoPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass {
            AVCaptureVideoPreviewLayer.self
        }
        var previewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }
    }
    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        Self.applyRotation(view.previewLayer)
        return view
    }
    func updateUIView(_ view: PreviewUIView, context: Context) {
        if view.previewLayer.session !== session {
            view.previewLayer.session = session
        }
        Self.applyRotation(view.previewLayer)
    }
    /// 销毁顺序：切出视频先解绑预览层与会话，再让系统
    /// 回收视图——不留指向重配中会话的残留句柄
    static func dismantleUIView(_ view: PreviewUIView,
                                coordinator: ()) {
        view.previewLayer.session = nil
    }
    /// 预览层方向恒竖屏 90：连接不存在/未启用/不支持
    /// 时跳过不硬设（切视频瞬间会话正在重配，连接可能
    /// 暂缺，updateUIView 会在重配后再次调用补设）
    private static func applyRotation(
        _ layer: AVCaptureVideoPreviewLayer) {
        guard let conn = layer.connection, conn.isEnabled,
              conn.isActive,
              conn.videoRotationAngle != 90,
              conn.isVideoRotationAngleSupported(90) else { return }
        conn.videoRotationAngle = 90
    }
}

struct FilmPreviewView: UIViewRepresentable, Equatable {
    let camera: CameraManager
    let stock: FilmStock
    let adj: FilmAdjustments
    let cubeLUT: CubeLUT?
    var zebra: Bool = false
    /// 视频模式直通原帧：不套胶片滤镜/颗粒（原始相机）
    var rawPreview: Bool = false
    /// 点按对焦点（成片归一化）：预览管线焦点定位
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
        // 初始 colorspace 在这里设好：updateUIView 只在直通/HDR
        // 状态变化时重设，若以视频直通状态重建预览也不能漏设。
        // HDR 预览必须走扩展色域 layer：sRGB layer 会把 >1 的
        // 高光钳回 SDR 白，曝光再加也只是洗淡（旧版问题）。
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = (rawPreview || hdrPreview)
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
        // colorspace 只在直通/HDR 状态切换时重设，不逐次重建
        let spaceChanged = context.coordinator.apply(
            stock: stock, adj: adj, cubeLUT: cubeLUT, zebra: zebra,
            rawPreview: rawPreview, focusPoint: focusPoint,
            hdrPreview: hdrPreview, reducedPreview: reducedPreview)
        if spaceChanged, let metalLayer = view.layer as? CAMetalLayer {
            // 视频直通/HDR 预览走 extended linear P3 显示 EDR 高亮；
            // HDR 关的胶片预览走 sRGB 与成片一致
            metalLayer.colorspace = (rawPreview || hdrPreview)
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
        /// 返回直通/HDR 状态是否变化（调用方据此切 layer colorspace）。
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
            let hdrChanged = self.hdrPreview != hdrPreview
            if self.focusPoint != focusPoint {
                self.focusPoint = focusPoint; changed = true
            }
            if hdrChanged { self.hdrPreview = hdrPreview; changed = true }
            if self.reducedPreview != reducedPreview {
                self.reducedPreview = reducedPreview; changed = true
            }
            if changed { paramsVersion += 1 }
            lock.unlock()
            return rawChanged || hdrChanged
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

        /// 高光掩膜增亮：亮度掩膜（0.55 以下为 0、0.9 以上近 1
        /// 平滑过渡）把曝光增亮只压在高光区，增亮版与原图按
        /// 掩膜混合；overallEV 是全图轻抬（原生贴近视频亮度，
        /// 胶片只给 0.05 防洗色）。预览降采样尺寸下每帧多跑
        /// 4 个小滤镜，GPU 余量内；任一步失败回退原图不崩。
        static func hdrHighlightBoost(_ image: CIImage,
                                      overallEV: Double,
                                      highlightEV: Double) -> CIImage {
            let base = overallEV == 0 ? image : image.applyingFilter(
                "CIExposureAdjust", parameters: [kCIInputEVKey: overallEV])
            let luminance = base.applyingFilter(
                "CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                    "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                    "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            let mask = luminance.applyingFilter(
                "CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0),
                    "inputPoint1": CIVector(x: 0.55, y: 0),
                    "inputPoint2": CIVector(x: 0.75, y: 0.35),
                    "inputPoint3": CIVector(x: 0.9, y: 0.8),
                    "inputPoint4": CIVector(x: 1, y: 1)])
            let boosted = base.applyingFilter(
                "CIExposureAdjust", parameters: [kCIInputEVKey: highlightEV])
            return boosted.applyingFilter(
                "CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: base,
                    kCIInputMaskImageKey: mask])
        }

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
            if snap.adj.aperture < 15.9, !snap.rawPreview {
                FilmProcessor.shared.submitPreviewDepthFrame(image)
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
            if snap.hdrPreview, n > 1 {
                // HDR 预览增亮（Fu：原生预览要像视频一样亮堂，
                // 胶片不能洗色）：旧版只给胶片 +0.28EV 全图曝光
                // 且 layer 是 sRGB，高光钳在 SDR 白、中间调被洗；
                // 原生直通更被 !rawPreview 排除、完全没增亮。
                // 现在：高光掩膜加权增亮——亮部冲进 EDR headroom，
                // 中间调/暗部基本不动，胶片色彩不洗；原生（直通）
                // 整体再 +0.18EV + 更强高光，贴近视频 HLG 亮度。
                processed = Self.hdrHighlightBoost(
                    processed,
                    overallEV: snap.rawPreview ? 0.18 : 0.05,
                    highlightEV: snap.rawPreview ? 0.85 : 0.55)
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
                colorSpace: (snap.rawPreview || snap.hdrPreview)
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
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.2"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "版本 \(version)（\(build)）"
    }

    var body: some View {
            ZStack {
                LinearGradient(colors: pageGradient,
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                Circle().fill(RadialGradient(
                    colors: [Color.sunset.opacity(0.13), .clear],
                    center: .center, startRadius: 0, endRadius: 150))
                    .frame(width: 300, height: 300)
                    .offset(x: -140, y: -340)
                    .allowsHitTesting(false)

                VStack(spacing: 14) {
                    HStack {
                        Text("设置").font(.title3.bold())
                            .foregroundStyle(primaryText)
                        Spacer()
                        Button { dismiss() } label: {
                            Text("完成").font(.subheadline.bold()).foregroundStyle(.black)
                                .padding(.horizontal, 18).padding(.vertical, 8)
                                .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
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
                        .liquidGlass(cornerRadius: 999, interactive: true, tint: selected ? Color.sunset : nil)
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
            MarkControlsView(adj: $adj).equatable()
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
            .padding(.horizontal, 12).padding(.vertical, 10)
            .liquidGlass(cornerRadius: 16, interactive: true)
            .contentShape(Rectangle())
        }
    }
}

/// 版本更新：每版一个可折叠 DisclosureGroup，最新版默认展开（与 VERSION.md 一致）
struct VersionNotesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    private var primaryText: Color { colorScheme == .dark ? .white : .black }
    @State private var expanded102 = true
    @State private var expanded101 = false
    @State private var expanded100 = false

    /// 1.0.2：续批十一至二十合并（光圈景深、视频修复、稳定性、液态玻璃）
    private let sections102: [(String, [String])] = [
        ("续批二十七", [
            "变焦/模式拖动放大液态气泡：按下展开透明玻璃泡折射胶囊，档位标签放大",
            "气泡跟手拖动、跨档轻震，松手收缩吸附；边缘色散彩边",
        ]),
        ("续批二十六", [
            "变焦与模式胶囊可拖：液态 thumb 跟手横移，跨档轻震",
            "松手吸附最近档，点按照常；捏合变焦 thumb 同步跟随",
        ]),
        ("续批二十五", [
            "对焦曝光改原生式：黄色对焦框四边 tick，框右小黄太阳上下拖调明暗",
            "去掉大竖条胶囊滑杆，太阳跟手移动松手回中，双击归零",
        ]),
        ("续批二十四", [
            "液态大玻璃：顶/底 Dock、抽屉、菜单、编辑面板整块玻璃面，折射透取景",
            "选中态落日橙染色玻璃，按钮到面板、选中胶囊液态形变",
            "拍摄/编辑玻璃恒深色，浅色外观下也看得清",
        ]),
        ("续批二十三", [
            "视频入口再收紧：卸下输出的连接不再硬设旋转/镜像/防抖",
            "切视频先收敛输出再切预设，格式/帧时长相同不重复下发",
        ]),
        ("续批二十二", [
            "Live 静图信息对齐原生：焦距不再 65535mm，镜头显示主相机与等效焦距",
            "Live 静图改 HEIF 格式保存导出，不再 JPEG",
        ]),
        ("续批二十一", [
            "滤镜管线加固：LUT 滤镜缓存有界+稳定指纹，导入多款不占内存不串色",
            "HDR gain map 裁切后宽高比对齐，导出不再把 HEIF 转 JPEG 丢高光",
            "调色微调：P9 鲜艳少死黑红橙更足、CN 绿回收、5s 古早蓝少青",
        ]),
        ("续批二十", [
            "性能：处理缓存升级小 LRU，并发渲染/保存不串图",
            "相册信息按需读元数据，左右滑不整图进内存；参数口径统一",
            "批量导出主线程隔离；原片直通放宽不无谓重编码",
            "液态玻璃：顶/底/浮层按钮组 iOS 26 玻璃容器分组",
        ]),
        ("续批十九", [
            "视频懒加载守卫：管线就绪前占位，不绑未就绪会话",
            "退出视频不再跑探针搜索，切档预览更快稳定",
            "播放器与预览层销毁顺序收紧，临时文件用完即清",
        ]),
        ("续批十八", [
            "稳定性：Live 音频与管线状态加锁/快照，跨线程不再竞态",
            "编辑临时文件用完即清，反复编辑不占空间",
            "异步保存不丢深度数据；导出与删除互斥不踩文件",
            "照片参数补全更完整：光圈/快门缺失也能补回",
        ]),
        ("续批十七", [
            "视频打开闪退修复：卸下的预览输出不再硬设 HDR 像素格式",
            "格式不支持给安全预览画面，录制明示拦截不冒充",
            "大变焦切视频自动钳制，录制设置只下发支持的键",
        ]),
        ("续批十六", [
            "无深度/抠图时成片 Vision 主体兜底：静物宠物也能有限虚化",
            "估计遮罩不冒充真实深度，强度半径封顶，失败保留原图",
        ]),
        ("续批十五", [
            "语义抠图补发丝/皮肤/眼镜边缘保护，设备不支持自动降级",
            "深度与抠图方向对齐照片，竖拍不再错位拉伸",
            "预览主体识别失败自动降级，不卡不崩",
        ]),
        ("续批十四", [
            "专业景深引擎：连续深度场光学弥散圆，4 层散景不同距离虚化不同",
            "边缘引导精修贴合发丝，前景散景不漫过主体",
            "非破坏保存原图+深度+参数，编辑重调不损原片",
        ]),
        ("续批十三", [
            "光圈 ƒ/1.4...ƒ/8 实时预览虚化，点按焦平面前后景渐虚",
            "深度随照片保存，编辑页可重调光圈；无深度明示不可调",
            "对焦后曝光小太阳恢复，双击归零",
        ]),
        ("续批十二", [
            "曝光按钮改回光圈：ƒ 钮呼出光圈滑杆 ƒ/1.4...关，双击关闭，曝光三杆面板删除",
            "光圈景深虚化恢复：系统深度/抠图成片掩膜虚化，预览保持原生",
        ]),
        ("续批十一", [
            "Live 后 1.5 秒画面完整：按下不关环形采集，快照冻结后才合成",
            "Live 静图时刻改标准定时轨道，配对更可靠",
            "4K120 帧率硬筛选，不支持明示不静默降级；HDR 分 SDR/HLG/杜比严格判定",
            "Live 震动双路触发：按下即震",
        ]),
    ]

    /// 1.0.1：本批 18 项（+ 光圈按钮图标居中）及续批至续批十
    private let sections101: [(String, [String])] = [
        ("续批十", [
            "视频 HDR 杜比视界：Main10+HLG 全套录制设置，格式评分帧率优先",
            "4K120 正常速度录制，不再慢动作",
            "拍摄信息对齐原生：机型名、主相机、等效焦距",
            "Live 合成防偶发闪退；震动改按下即震、结束双震",
        ]),
        ("续批九", [
            "视频编码修复：只选 420 format 并显式下发 HEVC，不再 ProRes",
            "4K60 不闪退：纯视频只留原生 movie 管线",
            "Live 合成音频参数对齐源格式，防偶发闪退",
            "Live 长按震动加强：开始一下、结束两下",
        ]),
        ("续批八", [
            "视频纯原生：格式菜单保留，只删防抖与滤镜，预览层直连会话、系统默认编码",
            "视频录制去拦截：编码读回只记录不拦录制，全档位全镜头可录，4K 不闪退",
            "Live 合成降内存防偶发闪退，震动主线程触发：开始一下结束两下",
            "曝光面板缩小，竖竖横布局不变",
            "视频套用原生管线：预览层直连会话+系统默认编码，不套帧处理，帧率与档位一致",
        ]),
        ("续批七", [
            "视频编码真生效：HEVC 设置改到会话提交后下发并读回校验，不再落 ProRes，4K 30/60/120 不闪退，达不到档位降档明示",
            "曝光面板整体上提，快门横杆不再与倍数胶囊重叠",
            "Live 长按震动修复：开始轻震一下、松手弹跳两下，合成成功与否都有反馈",
            "流畅度继续优化：视频预览帧封顶 30fps 处理、视频管线释放拍照连接，参数立即生效",
        ]),
        ("续批六", [
            "视频无法录制与切视频闪退修复：格式逐档降档兜底，4K 120 恒 HEVC 杜比视界",
            "照片档去掉 Live 图标，闪光灯移到原 Live 位置；Live 只在 Live 档拍",
            "曝光按钮只要图标；曝光面板左 EV、右 ISO、下快门（短杆），双击恢复自动",
            "Live 防抖移到设置与帧率之间，默认关闭手动开启",
            "Live 长按开始轻震一下、结束弹跳两下（系统级轻震）",
        ]),
        ("修复", [
            "光圈砍掉，位置换曝光补偿：竖滑杆调明暗、双击归零",
            "4K 120 闪退修复，视频恒 HEVC 杜比视界不再 ProRes，拍摄信息补全",
            "原生 HDR 预览与相册大图点亮对齐视频，胶片轻抬不洗色",
            "胶片面板相机与滤镜双向滚动同步；相册删图后主界面缩略图刷新",
            "相册 Live 播完不卡、下滑可返回；删除确认完整显示不被遮挡",
            "Live 保存系统相册配对与静图信息补全，照片/Live/视频信息统一",
            "流畅度再优化：编辑同帧渲染、相册滚动与页面切换更跟手，参数立即生效",
        ]),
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
                            .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 18)

                ScrollView {
                    VStack(spacing: 16) {
                        versionGroup(title: "1.0.2 · 2026-12-28 光圈景深与视频修复批",
                                     sections: sections102, expanded: $expanded102)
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
