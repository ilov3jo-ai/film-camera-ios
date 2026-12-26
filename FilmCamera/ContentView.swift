import SwiftUI
import AVFoundation
import CoreMotion
import CoreImage
import MetalKit
import PhotosUI
import UIKit

// MARK: - 液态玻璃（全 App 统一：菜单/抽屉/面板/胶囊/弹窗）
//
// iOS 26 走原生 glassEffect（可交互玻璃带触摸形变），组合处用
// GlassEffectContainer 让相邻玻璃融合/形变；呼出用 glassEffectID
// 做按钮 -> 面板的液态形变动画。旧系统统一降级 ultraThinMaterial
// + 高光描边 + 阴影，不混用普通毛玻璃/实色块。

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
                            LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.08),
                                                    .white.opacity(0.25)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        }
    }
}

/// 玻璃组合容器：相邻玻璃元素融合、形变动画连贯（iOS 26 GlassEffectContainer）
struct LiquidGlassContainer<Content: View>: View {
    var spacing: CGFloat = 24
    @ViewBuilder var content: Content
    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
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

// MARK: - 水平仪（取景水平线，CoreMotion 重力方向）

/// 设备倾斜角（度，竖屏正握为 0）。模拟器无传感器时恒为 0，不崩。
final class LevelMonitor: ObservableObject {
    @Published var rollDegrees: Double = 0
    private let motion = CMMotionManager()

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 0.1
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let gravity = data?.gravity else { return }
            self?.rollDegrees = atan2(gravity.x, -gravity.y) * 180 / Double.pi
        }
    }

    func stop() {
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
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
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        adj.texture = style
                    }
                    Haptics.impact(.light)
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: style.icon)
                            .font(.system(size: 20, weight: .medium))
                            .frame(width: 52, height: 52)
                            .foregroundStyle(adj.texture == style ? .black : .white)
                            .background(adj.texture == style ? Color.white : Color.clear,
                                        in: Circle())
                            .liquidGlassIf(adj.texture != style)
                        Text(style.label)
                            .font(.caption)
                            .foregroundStyle(adj.texture == style
                                             ? .white : .white.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity)
                }
                .accessibilityLabel(style.label)
            }
        }
    }

    private var textureIntensityRow: some View {
        HStack(spacing: 14) {
            VStack(spacing: 6) {
                HStack {
                    Text(adj.texture.intensityTitle)
                        .font(.caption).foregroundStyle(.white.opacity(0.75))
                    Spacer()
                    if adj.texture != .standard {
                        Text("\(Int((adj.textureIntensity * 100).rounded()))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                // 刻度式滑杆：刻度线在轨道下方，原生摄影风格样式
                VStack(spacing: 2) {
                    Slider(value: $adj.textureIntensity, in: 0...1)
                        .tint(.white)
                    HStack(spacing: 0) {
                        ForEach(0..<21, id: \.self) { i in
                            Capsule()
                                .fill(.white.opacity(i % 5 == 0 ? 0.55 : 0.28))
                                .frame(width: 1.5, height: i % 5 == 0 ? 9 : 5)
                            if i < 20 { Spacer() }
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .opacity(adj.texture == .standard ? 0.3 : 1)
                .disabled(adj.texture == .standard)
            }

            Rectangle().fill(.white.opacity(0.18))
                .frame(width: 1, height: 64)

            // 颗粒独立开关：圆形按钮，开启高亮，可叠加任意质感
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    adj.grainEnabled.toggle()
                }
                Haptics.impact(.medium)
            } label: {
                VStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(adj.grainEnabled ? Color.white : Color.clear)
                            .frame(width: 52, height: 52)
                            .liquidGlassIf(!adj.grainEnabled)
                        // 六点颗粒纹理
                        VStack(spacing: 4) {
                            ForEach(0..<3, id: \.self) { _ in
                                HStack(spacing: 4) {
                                    Circle().frame(width: 4, height: 4)
                                    Circle().frame(width: 4, height: 4)
                                }
                            }
                        }
                        .foregroundStyle(adj.grainEnabled ? .black : .white.opacity(0.7))
                    }
                    Text("颗粒")
                        .font(.caption)
                        .foregroundStyle(adj.grainEnabled ? .white : .white.opacity(0.6))
                }
            }
            .accessibilityLabel("颗粒")
            .accessibilityValue(adj.grainEnabled ? "开" : "关")
        }
    }
}

// MARK: - 风格缩略图条（原生相册「风格」式：实时缩略图、居中选中、圆点指示）

/// 每个胶片/风格用当前照片（编辑页）或取景帧（拍摄页）实时生成小缩略图，
/// 名称在上方、底部圆点指示，滑动居中选择，液态玻璃底。
struct StyleThumbnailStrip: View {
    @Binding var stock: FilmStock
    var adj: FilmAdjustments
    var cubeCache: [String: CubeLUT]
    /// 缩略图底图（编辑页=当前照片，拍摄页=取景帧快照）；nil 时渐变占位
    var baseImage: CIImage?
    /// 底图刷新令牌（拍摄页每次打开抽屉 +1，重新生成缩略图）
    var refreshToken: Int = 0
    /// 「自定义」按钮回调（打开二维调色板）；nil 时不显示
    var onCustomize: (() -> Void)? = nil

    @State private var thumbnails: [String: UIImage] = [:]
    @State private var scrolledID: String?

    private var generationKey: String {
        "\(refreshToken)-\(Int(adj.paletteTone))-\(Int(adj.paletteColor))-\(Int(adj.paletteIntensity))"
    }

    var body: some View {
        VStack(spacing: 10) {
            // 名称在上方（原生式）
            VStack(spacing: 2) {
                Text(stock.name)
                    .font(.headline).foregroundStyle(.white)
                Text(stock.note)
                    .font(.caption2).foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }

            GeometryReader { geo in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(FilmStock.all) { item in
                            thumbnail(for: item)
                                .id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 6)
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $scrolledID, anchor: .center)
                .contentMargins(.horizontal, max(0, (geo.size.width - 64) / 2),
                                for: .scrollContent)
            }
            .frame(height: 84)

            // 底部圆点指示
            HStack(spacing: 6) {
                ForEach(FilmStock.all) { item in
                    Circle()
                        .fill(stock.id == item.id ? Color.white : Color.white.opacity(0.3))
                        .frame(width: stock.id == item.id ? 7 : 5,
                               height: stock.id == item.id ? 7 : 5)
                }
            }

            if let onCustomize {
                Button {
                    Haptics.impact(.light)
                    onCustomize()
                } label: {
                    Text("自定义")
                        .font(.subheadline.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 22).padding(.vertical, 8)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
            }
        }
        .onAppear { scrolledID = stock.id }
        .onChange(of: scrolledID) { _, newID in
            // 滑动居中即选中（原生手感）
            guard let newID, newID != stock.id,
                  let item = FilmStock.all.first(where: { $0.id == newID }) else { return }
            stock = item
            Haptics.impact(.light)
        }
        .onChange(of: stock.id) { _, newID in
            if scrolledID != newID {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    scrolledID = newID
                }
            }
        }
        .task(id: generationKey) { await generateThumbnails() }
    }

    private func thumbnail(for item: FilmStock) -> some View {
        let selected = stock.id == item.id
        return Button {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                scrolledID = item.id
            }
            stock = item
            Haptics.impact(.light)
        } label: {
            Group {
                if let image = thumbnails[item.id] {
                    Image(uiImage: image)
                        .resizable().scaledToFill()
                } else {
                    LinearGradient(
                        colors: item.isMonochrome
                            ? [.white, .gray]
                            : [.orange, Color(red: 0.85, green: 0.25, blue: 0.15)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Color.yellow : .white.opacity(0.25),
                                  lineWidth: selected ? 2.5 : 1))
            .scaleEffect(selected ? 1.08 : 0.94)
            .opacity(selected ? 1 : 0.75)
            .shadow(color: .black.opacity(0.4), radius: 5, y: 3)
        }
        .accessibilityLabel(item.name)
    }

    /// 后台用底图逐个胶片渲染缩略图（降采样、去颗粒/暗角，干净可辨）
    private func generateThumbnails() async {
        guard let baseImage else { return }
        let token = refreshToken
        let currentAdj = adj
        let cache = cubeCache
        let rendered: [String: UIImage] = await Task.detached(priority: .userInitiated) {
            var image = baseImage
            let extent = image.extent
            guard extent.width > 0, extent.height > 0,
                  extent.width.isFinite, extent.height.isFinite else { return [:] }
            // 中心裁方 + 降采样到 192px，生成快、不卡 UI
            let side = min(extent.width, extent.height)
            image = image.cropped(to: CGRect(
                x: extent.midX - side / 2, y: extent.midY - side / 2,
                width: side, height: side))
            if side > 192 {
                let scale = 192 / side
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            var thumbAdj = currentAdj
            thumbAdj.grainEnabled = false
            thumbAdj.vignette = 0
            thumbAdj.lightLeak = 0
            thumbAdj.strength = 1
            thumbAdj.texture = .standard
            thumbAdj.dateStamp = false
            var result: [String: UIImage] = [:]
            for item in FilmStock.all {
                let lut = item.cubeName.flatMap { cache[$0] }
                let processed = FilmProcessor.shared.process(
                    image, stock: item, adj: thumbAdj, cubeLUT: lut, seed: 7)
                if let cg = FilmProcessor.shared.context.createCGImage(
                    processed, from: processed.extent) {
                    result[item.id] = UIImage(cgImage: cg)
                }
            }
            return result
        }.value
        // 底图已刷新则丢弃旧结果，避免串图
        guard token == refreshToken, !rendered.isEmpty else { return }
        thumbnails = rendered
    }
}

// MARK: - 「自定义」二维调色板（原生摄影风格）

/// 方形点阵渐变板拖动圆点调色调（纵轴）/颜色（横轴），
/// 顶部胶囊显示 色调/颜色/调色板 数值，底部 - 刻度 + 调强度。
struct PalettePadView: View {
    @Binding var adj: FilmAdjustments

    var body: some View {
        VStack(spacing: 16) {
            // 顶部数值胶囊
            HStack(spacing: 18) {
                valueLabel("色调", adj.paletteTone)
                valueLabel("颜色", adj.paletteColor)
                valueLabel("调色板", adj.paletteIntensity)
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        adj.paletteTone = 0
                        adj.paletteColor = 0
                        adj.paletteIntensity = 100
                    }
                    Haptics.impact(.medium)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .foregroundStyle(.white.opacity(0.7))
                }
                .accessibilityLabel("重置调色板")
            }
            .font(.subheadline)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .liquidGlass(cornerRadius: 999, interactive: true)

            pad

            // 底部 - 刻度 + 调强度（黄色刻度，原生式）
            HStack(spacing: 14) {
                Button {
                    adj.paletteIntensity = max(0, adj.paletteIntensity - 5)
                } label: {
                    Image(systemName: "minus").font(.headline).foregroundStyle(.white)
                }
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(0..<21, id: \.self) { i in
                            Capsule()
                                .fill(Double(i) * 5 <= adj.paletteIntensity
                                      ? Color.yellow : Color.white.opacity(0.3))
                                .frame(width: 2.5, height: i % 5 == 0 ? 16 : 11)
                            if i < 20 { Spacer() }
                        }
                    }
                    .frame(height: 24)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        let ratio = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                        adj.paletteIntensity = (ratio * 100).rounded()
                    })
                }
                .frame(height: 24)
                Button {
                    adj.paletteIntensity = min(100, adj.paletteIntensity + 5)
                } label: {
                    Image(systemName: "plus").font(.headline).foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private func valueLabel(_ title: String, _ value: Double) -> some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(.white.opacity(0.65))
            Text("\(Int(value.rounded()))")
                .fontWeight(.bold).monospacedDigit().foregroundStyle(.white)
        }
    }

    /// 方形点阵渐变板：左上浅灰、右上暖橙、底部压黑（参考原生截图）
    private var pad: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, 280)
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(white: 0.78),
                                 Color(red: 0.98, green: 0.55, blue: 0.12)],
                        startPoint: .leading, endPoint: .trailing))
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(LinearGradient(
                        colors: [.white.opacity(0.25), .clear, .black.opacity(0.88)],
                        startPoint: .top, endPoint: .bottom))
                // 点阵
                Canvas { context, canvasSize in
                    let inset: CGFloat = 26
                    let step = (canvasSize.width - inset * 2) / 10
                    for row in 0...10 {
                        for col in 0...10 {
                            let center = CGPoint(x: inset + CGFloat(col) * step,
                                                 y: inset + CGFloat(row) * step)
                            let rect = CGRect(x: center.x - 2, y: center.y - 2,
                                              width: 4, height: 4)
                            context.fill(Path(ellipseIn: rect),
                                         with: .color(.white.opacity(0.75)))
                        }
                    }
                }
                // 拖动圆点：横轴=颜色，纵轴=色调（上正下负）
                Circle()
                    .fill(.white)
                    .frame(width: 26, height: 26)
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                    .position(x: (adj.paletteColor + 100) / 200 * size,
                              y: (100 - adj.paletteTone) / 200 * size)
            }
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(.white.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                // 位置换算回板内坐标（板居中）
                let originX = (geo.size.width - size) / 2
                let x = min(max(value.location.x - originX, 0), size)
                let y = min(max(value.location.y, 0), size)
                adj.paletteColor = (x / size * 200 - 100).rounded()
                adj.paletteTone = (100 - y / size * 200).rounded()
            })
        }
        .frame(height: 280)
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

/// 液态玻璃胶囊底栏，选中项上方黄色小三角 + 高亮（参考原生截图）
struct NativeEditTabBar: View {
    @Binding var selection: EditPanelTab

    var body: some View {
        HStack(spacing: 0) {
            ForEach(EditPanelTab.allCases) { tab in
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                        selection = tab
                    }
                    Haptics.impact(.light)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 7))
                            .foregroundStyle(.yellow)
                            .opacity(selection == tab ? 1 : 0)
                        Image(systemName: tab.icon)
                            .font(.system(size: 21, weight: .medium))
                        Text(tab.label).font(.caption2)
                    }
                    .foregroundStyle(selection == tab ? .white : .white.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .accessibilityLabel(tab.label)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .liquidGlass(cornerRadius: 999, interactive: true)
    }
}

/// 拍摄画幅（顶栏画幅图标点按循环，原生式）：4:3 / 1:1 / 16:9
enum CaptureAspect: CaseIterable, Equatable {
    case ratio43, square, ratio169
    var label: String {
        switch self {
        case .ratio43: return "4:3"
        case .square: return "1:1"
        case .ratio169: return "16:9"
        }
    }
    /// 宽/高（竖屏）
    var value: CGFloat {
        switch self {
        case .ratio43: return 3.0 / 4.0
        case .square: return 1
        case .ratio169: return 9.0 / 16.0
        }
    }
    var next: CaptureAspect {
        switch self {
        case .ratio43: return .square
        case .square: return .ratio169
        case .ratio169: return .ratio43
        }
    }
}

/// 六点面板页签：质感 / 防抖 / 调整
enum ControlPanelTab: CaseIterable {
    case texture, stabilization, adjust
    var label: String {
        switch self {
        case .texture: return "质感"
        case .stabilization: return "防抖"
        case .adjust: return "调整"
        }
    }
}

/// 拍摄页：按原生相机排布——顶栏小图标、全屏取景（网格/水平仪/变焦胶囊）、
/// ƒ 风格 / 大快门 / 六点面板、相册缩略图 / 模式胶囊 / 翻转。
/// 像素/格式收进顶栏格式胶囊弹窗，防抖收进六点面板，无常驻设置行。
/// 所有面板/胶囊/弹窗统一液态玻璃，呼出走玻璃形变动画。
struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var levelMonitor = LevelMonitor()
    @State private var stock: FilmStock = FilmStock.all[0]
    @State private var adj = FilmAdjustments()
    @State private var showAdjust = false
    @State private var toast: String?
    @State private var pickerItem: PhotosPickerItem?
    @State private var cubeCache: [String: CubeLUT] = [:]
    @State private var focusPoint: CGPoint?
    @State private var appeared = false
    /// 胶片风格抽屉（ƒ 按钮/取景上滑呼出，默认隐藏）
    @State private var showFilmDrawer = false
    /// 六点面板：质感/防抖/调整
    @State private var showControlPanel = false
    @State private var controlTab: ControlPanelTab = .texture
    /// 顶栏格式胶囊弹窗：普通/RAW + 12/24/48MP
    @State private var showFormatPanel = false
    /// 画幅 / 网格 / 水平仪 / 曝光滑杆（点按对焦后短暂出现，原生式）
    @State private var aspect: CaptureAspect = .ratio43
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
    @AppStorage("setStab") private var preferStab = 1
    @AppStorage("setHDR") private var preferHDR = true
    @AppStorage("setDate") private var preferDate = true
    @AppStorage("setWatermark") private var preferWatermark = false
    @AppStorage("setSound") private var shutterSound = true
    @AppStorage("hasSeenGuide") private var hasSeenGuide = false
    @State private var showSettings = false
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
    /// 玻璃形变命名空间（按钮 <-> 面板液态形变）
    @Namespace private var glassNamespace

    private var cubeLUT: CubeLUT? {
        guard let name = stock.cubeName else { return nil }
        return cubeCache[name]
    }

    /// 面板呼出统一液态弹簧（玻璃形变/融合感）
    private var glassSpring: Animation {
        .spring(response: 0.45, dampingFraction: 0.82)
    }

    var body: some View {
        observedView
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
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                Task { await importPhoto(item) }
            }
            .task(id: showHistogram) { await histogramLoop() }
            .onDisappear { levelMonitor.stop() }
    }

    /// 段 2：拍摄偏好 -> 相机（镜像/声音/Live/HDR/RAW/像素）
    private var capturePrefsSyncView: some View {
        lifecycleView
            .onChange(of: mirrorFront) { _, v in camera.setMirrorFront(v) }
            .onChange(of: shutterSound) { _, v in camera.shutterSound = v }
            .onChange(of: preferLive) { _, v in camera.livePhotoEnabled = v }
            .onChange(of: preferHDR) { _, v in camera.hdrEnabled = v }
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
            .onChange(of: adj.dateStamp) { _, v in preferDate = v }
            .onChange(of: adj.watermark) { _, v in preferWatermark = v }
            .onChange(of: preferDate) { _, v in adj.dateStamp = v }
            .onChange(of: preferWatermark) { _, v in adj.watermark = v }
            .onChange(of: showLevel) { _, v in
                if v { levelMonitor.start() } else { levelMonitor.stop() }
            }
    }

    /// 段 4：相机实际状态 -> 偏好回写（顶栏/设置页保持一致）
    private var cameraStateSyncView: some View {
        outputPrefsSyncView
            .onChange(of: camera.rawEnabled) { _, v in if preferRaw != v { preferRaw = v } }
            .onChange(of: camera.resolution) { _, v in preferResolution = v.rawValue }
            .onChange(of: camera.livePhotoEnabled) { _, v in preferLive = v }
            .onChange(of: camera.hdrEnabled) { _, v in preferHDR = v }
            .onChange(of: camera.stabilization) { _, v in preferStab = v.rawValue }
    }

    /// 修饰符链拆分：呈现层（sheet / 全屏编辑）
    private var presentedView: some View {
        mainScene
        .sheet(isPresented: $showAdjust) { adjustSheet }
        .sheet(isPresented: $showSettings) {
            SettingsView(onRewatchGuide: {
                showSettings = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    guidePage = 0
                    withAnimation(glassSpring) { showGuide = true }
                }
            }, onClearCache: { lastThumbnail = nil })
        }
        .fullScreenCover(item: $editingCapture) { capture in
            EditView(capture: capture, cubeCache: cubeCache, stock: stock, adj: adj)
        }
    }

    /// 主场景（取景 + 面板 + 提示），独立子视图便于类型检查
    private var mainScene: some View {
        LiquidGlassContainer(spacing: 24) {
            ZStack {
                Color.black.ignoresSafeArea()
                // 极淡光晕给底部玻璃一点折射底色，不抢取景
                Circle().fill(Color.orange.opacity(0.10)).frame(width: 320, height: 320)
                    .blur(radius: 100).offset(x: -150, y: 380)
                    .allowsHitTesting(false)

                GeometryReader { geo in
                    VStack(spacing: 0) {
                        topBar
                        preview(width: geo.size.width,
                                height: max(240, geo.size.height - 58 - 176))
                        Spacer(minLength: 8)
                        bottomControls
                    }
                }

                panelOverlays
                toastOverlay
                errorBanner
            }
        }
    }

    @ViewBuilder private var panelOverlays: some View {
        if showFormatPanel {
            formatPanel
                .transition(.scale(scale: 0.85, anchor: .topTrailing)
                    .combined(with: .opacity))
                .zIndex(7)
        }

        if showFilmDrawer {
            filmDrawer
                .transition(.scale(scale: 0.92, anchor: .bottom)
                    .combined(with: .opacity))
                .zIndex(5)
        }

        if showControlPanel {
            controlPanel
                .transition(.scale(scale: 0.92, anchor: .bottom)
                    .combined(with: .opacity))
                .zIndex(6)
        }

        if showGuide {
            guideOverlay.zIndex(10)
        }
    }

    @ViewBuilder private var toastOverlay: some View {
        if let toast {
            VStack {
                Spacer()
                Text(toast)
                    .font(.footnote).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 999)
                    .padding(.bottom, 205)
            }
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var errorBanner: some View {
        if let message = camera.errorMessage {
            VStack {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(message).font(.footnote).foregroundStyle(.white)
                    Button {
                        camera.errorMessage = nil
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
        applyPersistedSettings()
        camera.captureAspect = aspect.value
        camera.onCapture = { capture in
            Haptics.impact(.medium)
            updateThumbnail(from: capture.orientedImage)
            editingCapture = capture   // 拍后进编辑页，可重选影调再保存
        }
        camera.onResolutionMessage = { message in showToast(message) }
        camera.onStabilizationMessage = { message in showToast(message) }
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
        DispatchQueue.global(qos: .utility).async {
            var loaded: [String: CubeLUT] = [:]
            for item in FilmStock.all {
                if let name = item.cubeName, let lut = CubeLUT.load(named: name) {
                    loaded[name] = lut
                }
            }
            BootLog.write("LUT load done: \(loaded.count)")
            DispatchQueue.main.async { cubeCache = loaded }
        }
    }

    /// 保留设置开：恢复上次格式/像素/Live/防抖/HDR/镜像/声音/日期戳/水印；
    /// 关：每次启动回到默认（原生「保留设置」行为）
    private func applyPersistedSettings() {
        if !retainSettings {
            preferRaw = false; preferResolution = 24; preferLive = true
            preferStab = 1; preferHDR = true; preferDate = true
            preferWatermark = false; showGrid = true; showLevel = true
            showHistogram = false; showZebra = false
        }
        camera.rawEnabled = preferRaw
        camera.resolution = PhotoResolution(rawValue: preferResolution) ?? .mp24
        camera.livePhotoEnabled = preferLive
        camera.stabilization = LiveStabilizationLevel(rawValue: preferStab) ?? .level1
        camera.hdrEnabled = preferHDR
        camera.mirrorFront = mirrorFront
        camera.shutterSound = shutterSound
        adj.dateStamp = preferDate
        adj.watermark = preferWatermark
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
                if !bins.isEmpty { histogramBins = bins }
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
                context.fill(Path(rect), with: .color(.white.opacity(0.85)))
            }
        }
        .frame(width: 118, height: 44)
        .padding(8)
        .liquidGlass(cornerRadius: 14)
    }

    /// 新手引导：首次打开出现，可跳过，只出现一次（设置页可重看）
    private var guideOverlay: some View {
        let pages: [(String, String, String)] = [
            ("ƒ", "上滑选风格", "取景上滑或点 ƒ，横滑缩略图换胶片影调，点「自定义」拖调色板"),
            ("camera.aperture", "六点调质感", "点右下六点：质感四档、颗粒开关、Live 防抖一二三级、全部参数"),
            ("doc.on.doc", "RAW 双存", "顶栏 HEIF 胶囊切普通/RAW 与 12/24/48MP；RAW 存胶片成片 + 原片两张"),
            ("gearshape", "设置", "顶栏齿轮里有网格、水平仪、直方图、斑马纹、镜像前置等，都会记住"),
        ]
        return ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 18) {
                HStack {
                    Spacer()
                    Button("跳过") { finishGuide() }
                        .font(.subheadline.bold()).foregroundStyle(.white.opacity(0.8))
                }
                Text(pages[guidePage].0 == "ƒ" ? "ƒ" : "")
                    .font(.system(size: 44, weight: .medium, design: .serif)).italic()
                    .foregroundStyle(.yellow)
                    .frame(height: pages[guidePage].0 == "ƒ" ? 54 : 0)
                if pages[guidePage].0 != "ƒ" {
                    Image(systemName: pages[guidePage].0)
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.yellow)
                        .frame(height: 54)
                }
                Text(pages[guidePage].1).font(.title3.bold()).foregroundStyle(.white)
                Text(pages[guidePage].2)
                    .font(.subheadline).foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 66)
                HStack(spacing: 6) {
                    ForEach(0..<pages.count, id: \.self) { i in
                        Circle().fill(i == guidePage ? Color.yellow : .white.opacity(0.3))
                            .frame(width: 7, height: 7)
                    }
                }
                Button {
                    if guidePage < pages.count - 1 {
                        withAnimation(glassSpring) { guidePage += 1 }
                    } else { finishGuide() }
                } label: {
                    Text(guidePage < pages.count - 1 ? "下一步" : "开始拍摄")
                        .font(.headline).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(Color.yellow, in: Capsule())
                }
            }
            .padding(24)
            .liquidGlass(cornerRadius: 32)
            .padding(.horizontal, 28)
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

    // MARK: 顶栏（原生小图标一排：闪光 / Live / 画幅 / 格式像素 / HDR）

    private var topBar: some View {
        HStack(spacing: 0) {
            settingsTopButton
            // 闪光：关 -> 开 -> 自动 循环，自动带 A 角标（原生式）
            flashTopButton

            // Live Photo 开关
            liveTopButton

            // 画幅：点按循环 4:3 / 1:1 / 16:9，成片按画幅裁切
            aspectTopButton

            // 格式+像素胶囊（HEIF 24 样式）：点按展开玻璃弹窗选普通/RAW 与像素
            formatTopButton

            // 夜景/HDR：月亮图标，黄色 = HDR 开（质量优先）
            hdrTopButton
        }
        .font(.system(size: 20, weight: .medium))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
    }


    private var settingsTopButton: some View {
        Button {
            showSettings = true
            Haptics.impact(.light)
        } label: {
            Image(systemName: "gearshape.fill")
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 42, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("设置")
    }

    private var flashTopButton: some View {
        Button {
            camera.flashMode = camera.flashMode == .off ? .on
                : (camera.flashMode == .on ? .auto : .off)
            Haptics.impact(.light)
            showToast(camera.flashMode == .off ? "闪光灯关"
                      : camera.flashMode == .on ? "闪光灯开" : "闪光灯自动")
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: camera.flashMode == .off ? "bolt.slash.fill" : "bolt.fill")
                    .foregroundStyle(camera.flashMode == .off ? .gray : .yellow)
                if camera.flashMode == .auto {
                    Text("A").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 14, height: 14)
                        .background(Color.white, in: Circle())
                        .offset(x: 6, y: 4)
                }
            }
            .frame(width: 44, height: 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("闪光灯")
    }

    private var liveTopButton: some View {
        Button {
            camera.livePhotoEnabled.toggle()
            Haptics.impact(.light)
            showToast(camera.livePhotoEnabled ? "Live Photo 开" : "Live Photo 关")
        } label: {
            Image(systemName: camera.livePhotoEnabled ? "livephoto" : "livephoto.slash")
                .foregroundStyle(camera.livePhotoEnabled ? .yellow : .gray)
                .frame(width: 44, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Live Photo")
    }

    private var aspectTopButton: some View {
        Button {
            withAnimation(glassSpring) { aspect = aspect.next }
            camera.captureAspect = aspect.value
            Haptics.impact(.light)
            showToast("画幅 \(aspect.label)")
        } label: {
            VStack(spacing: 1) {
                Image(systemName: "rectangle.dashed")
                    .font(.system(size: 17, weight: .medium))
                Text(aspect.label).font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(width: 44, height: 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("画幅 \(aspect.label)")
    }

    private var formatTopButton: some View {
        Button {
            withAnimation(glassSpring) {
                showFilmDrawer = false
                showControlPanel = false
                showFormatPanel.toggle()
            }
            Haptics.impact(.light)
        } label: {
            VStack(spacing: 0) {
                Text(camera.rawEnabled ? "RAW" : "HEIF")
                    .font(.system(size: 13, weight: .bold))
                Text("\(camera.resolution.rawValue)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .foregroundStyle(camera.rawEnabled ? .orange : .white)
            .frame(width: 56, height: 44)
            .liquidGlass(cornerRadius: 999, interactive: true)
            .glassMorphID(showFormatPanel ? nil : "formatPanel", in: glassNamespace)
        }
        .accessibilityLabel("格式与像素")
    }

    private var hdrTopButton: some View {
        Button {
            camera.hdrEnabled.toggle()
            Haptics.impact(.light)
            showToast(camera.hdrEnabled ? "HDR 开（夜景质量优先）" : "HDR 关（速度优先）")
        } label: {
            Image(systemName: camera.hdrEnabled ? "moon.fill" : "moon.slash.fill")
                .foregroundStyle(camera.hdrEnabled ? .yellow : .gray)
                .frame(width: 44, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("HDR")
    }

    // MARK: 格式像素弹窗（液态玻璃，顶栏胶囊形变展开）

    private var formatPanel: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18).ignoresSafeArea()
                .onTapGesture {
                    withAnimation(glassSpring) { showFormatPanel = false }
                }
            formatPanelCard
                .padding(.top, 66)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 16)
        }
    }

    /// 格式弹窗卡片本体（与定位修饰符拆开，避免长链类型检查超时）
    private var formatPanelCard: some View {
        VStack(alignment: .leading, spacing: 14) {
        Text("格式").font(.caption.bold()).foregroundStyle(.white.opacity(0.65))
        // 普通 / RAW：每拍可自由切换，RAW 存胶片成片 + 原始 RAW 两张
        HStack(spacing: 4) {
            segmentButton("普通", selected: !camera.rawEnabled) {
                camera.setRawEnabled(false)
                showToast("普通格式（只存胶片成片）")
            }
            segmentButton("RAW", selected: camera.rawEnabled, tint: .orange) {
                camera.setRawEnabled(true)
                showToast(camera.rawEnabled
                          ? "RAW（存胶片成片 + RAW 原片两张）" : "当前不支持 RAW")
            }
            .disabled(!camera.rawSupported)
            .opacity(camera.rawSupported ? 1 : 0.35)
        }
        .padding(4)
        .liquidGlass(cornerRadius: 999, interactive: true)

        Text("像素").font(.caption.bold()).foregroundStyle(.white.opacity(0.65))
        HStack(spacing: 4) {
            ForEach(PhotoResolution.allCases) { option in
                segmentButton(option.label, selected: camera.resolution == option) {
                    camera.setResolution(option)
                }
                .disabled(camera.isSwitchingResolution || camera.state != .running
                          || Double(option.rawValue) > camera.availableMaxMP + 6)
                .opacity(Double(option.rawValue) > camera.availableMaxMP + 6 ? 0.35 : 1)
            }
            if camera.isSwitchingResolution {
                ProgressView().tint(.white).scaleEffect(0.8)
                    .padding(.horizontal, 4)
            }
        }
        .padding(4)
        .liquidGlass(cornerRadius: 999, interactive: true)

        Text("\(stock.name) · 当前 \(camera.maxPhotoSizeText)"
             + (camera.lastCaptureInfo.isEmpty ? "" : " · \(camera.lastCaptureInfo)"))
            .font(.caption2).foregroundStyle(.white.opacity(0.55))
        }
        .padding(18)
        .frame(width: 292)
        .liquidGlass(cornerRadius: 28)
        .glassMorphID("formatPanel", in: glassNamespace)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .onTapGesture {}
    }

    /// 玻璃胶囊内的分段选项：选中黄色实色（原生选择态），未选中透明
    private func segmentButton(_ title: String, selected: Bool,
                               tint: Color = .yellow,
                               action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact(.light)
            action()
        } label: {
            Text(title)
                .font(.subheadline.bold())
                .foregroundStyle(selected ? .black : .white.opacity(0.85))
                .padding(.horizontal, 16).padding(.vertical, 7)
                .background(selected ? tint : Color.clear, in: Capsule())
        }
        .accessibilityLabel(title)
    }

    // MARK: 取景（全屏宽 + 九宫格 + 水平仪 + 变焦胶囊；未就绪玻璃占位）

    private func preview(width: CGFloat, height: CGFloat) -> some View {
        // 画幅决定取景高：4:3 全宽，16:9 更高但不挤掉底部控件
        let aspectHeight = width / aspect.value
        let previewHeight = min(aspectHeight, height)
        return ZStack {
            if camera.state == .running {
                FilmPreviewView(camera: camera, stock: stock, adj: adj, cubeLUT: cubeLUT, zebra: showZebra)
            } else {
                placeholder
            }

            if camera.state == .running && showGrid {
                gridOverlay.allowsHitTesting(false)
            }
            if camera.state == .running && showLevel {
                levelOverlay.allowsHitTesting(false)
            }
            if camera.state == .running && showHistogram {
                VStack {
                    HStack { histogramOverlay; Spacer() }
                    Spacer()
                }
                .padding(12)
                .allowsHitTesting(false)
            }
            if let focusPoint {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.yellow, lineWidth: 1.5)
                    .frame(width: 72, height: 72)
                    .position(focusPoint)
                    .allowsHitTesting(false)
            }
            if showExposure && camera.state == .running {
                exposureOverlay
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: previewHeight)
        .clipped()
        .overlay(alignment: .bottom) {
            zoomCapsule.padding(.bottom, 14)
        }
        .contentShape(Rectangle())
        .onTapGesture { location in
            guard camera.state == .running else { return }
            focusPoint = location
            camera.focus(at: CGPoint(x: location.x / max(width, 1),
                                     y: location.y / max(previewHeight, 1)))
            // 点按对焦后短暂出现曝光滑杆（原生式），3.5 秒自动收起
            withAnimation(glassSpring) { showExposure = true }
            exposureHideToken += 1
            let token = exposureHideToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                if exposureHideToken == token {
                    withAnimation(glassSpring) { showExposure = false }
                    focusPoint = nil
                }
            }
        }
        .gesture(MagnificationGesture()
            .onChanged { value in
                guard camera.state == .running else { return }
                if pinchBaseZoom == nil { pinchBaseZoom = camera.zoom }
                camera.setDisplayZoom((pinchBaseZoom ?? 1) * value)
            }
            .onEnded { _ in pinchBaseZoom = nil })
        .simultaneousGesture(DragGesture(minimumDistance: 40)
            .onEnded { value in
                if value.translation.height < -60 && !showFilmDrawer {
                    openFilmDrawer()
                    Haptics.impact(.light)
                }
            })
        .animation(glassSpring, value: aspect)
    }

    /// 九宫格线（原生三分线）
    private var gridOverlay: some View {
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
            .stroke(.white.opacity(0.35), lineWidth: 0.7)
        }
    }

    /// 水平仪线：中央长线 + 两侧短线，水平时变黄（原生式）
    private var levelOverlay: some View {
        let isLevel = abs(levelMonitor.rollDegrees) < 1
        return HStack(spacing: 14) {
            Capsule().frame(width: 34, height: 1.5)
            Capsule().frame(width: 150, height: 1.5)
            Capsule().frame(width: 34, height: 1.5)
        }
        .foregroundStyle(isLevel ? .yellow : .white.opacity(0.85))
        .rotationEffect(.degrees(-levelMonitor.rollDegrees))
        .animation(.easeOut(duration: 0.12), value: levelMonitor.rollDegrees)
    }

    /// 曝光竖滑杆（玻璃胶囊，点按对焦后出现）
    private var exposureOverlay: some View {
        HStack {
            Spacer()
            VStack(spacing: 10) {
                Image(systemName: "sun.max.fill")
                    .font(.caption).foregroundStyle(.yellow)
                Slider(value: Binding(
                    get: { Double(camera.exposureBias) },
                    set: { camera.setExposureBias(Float($0)) }), in: -2...2)
                    .tint(.yellow)
                    .frame(width: 150)
                    .rotationEffect(.degrees(-90))
                    .frame(width: 44, height: 150)
                Text(String(format: "%+.1f", camera.exposureBias))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.white)
            }
            .padding(.vertical, 14).padding(.horizontal, 6)
            .liquidGlass(cornerRadius: 999, interactive: true)
            .padding(.trailing, 14)
        }
    }

    /// 变焦胶囊 .5 / 1× / 2 / 5（按设备镜头：无超广角不显示 .5，前置只有 1×）
    private var zoomCapsule: some View {
        let stops: [CGFloat] = camera.position == .front
            ? [1]
            : (camera.hasUltraWide ? [0.5, 1, 2, 5] : [1, 2, 5])
        return HStack(spacing: 2) {
            ForEach(stops, id: \.self) { stop in
                let selected = abs(camera.zoom - stop) < 0.26
                Button {
                    Haptics.impact(.light)
                    camera.setDisplayZoom(stop)
                } label: {
                    Text(stop == 0.5 ? ".5" : stop == 1 ? "1×" : "\(Int(stop))")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(selected ? .yellow : .white)
                        .frame(width: 42, height: 42)
                        .background(selected ? Color.white.opacity(0.18) : Color.clear,
                                    in: Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel("变焦 \(stop) 倍")
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .liquidGlass(cornerRadius: 999, interactive: true)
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
            // ƒ 风格按钮：开胶片抽屉（玻璃形变呼出）
            Button {
                openFilmDrawer()
                Haptics.impact(.light)
            } label: {
                Text("ƒ")
                    .font(.system(size: 30, weight: .medium, design: .serif))
                    .italic()
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                    .glassMorphID(showFilmDrawer ? nil : "filmDrawer",
                                  in: glassNamespace)
            }
            .accessibilityLabel("胶片风格 \(stock.name)")

            Spacer()
            // 大快门（原生白圆 + 玻璃外圈）
            Button { camera.capturePhoto() } label: {
                ZStack {
                    Color.clear.frame(width: 82, height: 82)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                    Circle().fill(
                        LinearGradient(colors: [.white, Color(white: 0.82)],
                                       startPoint: .top, endPoint: .bottom))
                        .frame(width: 66, height: 66)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                }
            }
            .disabled(camera.state != .running || camera.isCapturing
                      || camera.isSwitchingResolution)
            .opacity(camera.state == .running && !camera.isCapturing ? 1 : 0.45)
            .accessibilityLabel("快门")

            Spacer()
            // 六点按钮：开质感/防抖/调整面板（玻璃形变呼出）
            Button {
                withAnimation(glassSpring) {
                    showFilmDrawer = false
                    showFormatPanel = false
                    showControlPanel.toggle()
                }
                Haptics.impact(.light)
            } label: {
                VStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 5) {
                            Circle().frame(width: 6, height: 6)
                            Circle().frame(width: 6, height: 6)
                        }
                    }
                }
                .foregroundStyle(showControlPanel || adj.texture != .standard
                                 ? .yellow : .white)
                .frame(width: 64, height: 64)
                .liquidGlass(cornerRadius: 999, interactive: true)
                .glassMorphID(showControlPanel ? nil : "controlPanel",
                              in: glassNamespace)
            }
            .accessibilityLabel("质感防抖与调整")
        }
        .padding(.horizontal, 34)
    }

    private var modeRow: some View {
        HStack(spacing: 14) {
            // 相册缩略图圆钮：点按导入照片进编辑页
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Group {
                    if let lastThumbnail {
                        Image(uiImage: lastThumbnail)
                            .resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                    }
                }
                .frame(width: 52, height: 52)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
            }
            .accessibilityLabel("相册导入")

            // 模式胶囊：照片选中黄色，视频/人像占位（原生样式）
            HStack(spacing: 2) {
                ForEach(["视频", "照片", "人像"], id: \.self) { mode in
                    Button {
                        if mode != "照片" {
                            Haptics.impact(.light)
                            showToast("\(mode)模式即将推出，先用照片拍胶片")
                        }
                    } label: {
                        Text(mode)
                            .font(.subheadline.bold())
                            .foregroundStyle(mode == "照片" ? .yellow : .white.opacity(0.85))
                            .padding(.horizontal, 20).padding(.vertical, 10)
                            .background(mode == "照片"
                                        ? Color.white.opacity(0.16) : Color.clear,
                                        in: Capsule())
                    }
                }
            }
            .padding(4)
            .liquidGlass(cornerRadius: 999, interactive: true)

            // 翻转摄像头圆钮
            Button {
                camera.switchCamera()
                Haptics.impact(.light)
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            .accessibilityLabel("翻转摄像头")
        }
        .padding(.horizontal, 22)
    }

    private var placeholder: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(spacing: 14) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(.white.opacity(0.85))
                Text(statusText)
                    .font(.subheadline).foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center).padding(.horizontal, 30)
                if camera.state == .denied {
                    Button("去系统设置开启相机") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .font(.subheadline.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                } else if case .failed = camera.state {
                    Button("重试") {
                        camera.errorMessage = nil
                        camera.start()
                    }
                    .font(.subheadline.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 24).padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                } else {
                    ProgressView().tint(.white)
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
            showFormatPanel = false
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
                Capsule().fill(.white.opacity(0.35)).frame(width: 44, height: 5)
                filmDrawerHeader
                filmDrawerContent
                filmDrawerTabBar
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 18)
            .liquidGlass(cornerRadius: 34)
            .glassMorphID("filmDrawer", in: glassNamespace)
            .padding(.horizontal, 10).padding(.bottom, 8)
            .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                if value.translation.height > 60 { closeFilmDrawer() }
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
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                        drawerShowsPalette = false
                    }
                } else {
                    closeFilmDrawer()
                }
            } label: {
                Text("取消").font(.subheadline.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            Spacer()
            Text(drawerShowsPalette ? "自定义" : "风格")
                .font(.headline).foregroundStyle(.white.opacity(0.85))
            Spacer()
            Button {
                closeFilmDrawer()
                showToast("\(stock.name) · \(stock.note)")
            } label: {
                Text("完成").font(.subheadline.bold()).foregroundStyle(.black)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(Color.yellow, in: Capsule())
            }
        }
    }

    @ViewBuilder private var filmDrawerContent: some View {
        if drawerShowsPalette {
            // 自定义二维调色板，取景实时预览
            PalettePadView(adj: $adj)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        } else {
            StyleThumbnailStrip(
                stock: $stock, adj: adj, cubeCache: cubeCache,
                baseImage: drawerSnapshot, refreshToken: drawerSnapshotToken,
                onCustomize: {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                        drawerShowsPalette = true
                    }
                })
            // 影调强度：拖动时取景预览实时变化
            HStack(spacing: 12) {
                Text("影调强度").font(.subheadline).foregroundStyle(.white)
                    .frame(width: 76, alignment: .leading)
                Slider(value: $adj.strength, in: 0...1).tint(.orange)
                Text("\(Int((adj.strength * 100).rounded()))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                    .frame(width: 36, alignment: .trailing)
            }
        }
    }

    private var filmDrawerTabBar: some View {
        // 底部玻璃图标栏：风格/质感/调整
        NativeEditTabBar(selection: Binding(
            get: { .style },
            set: { tab in
                switch tab {
                case .style: break
                case .texture:
                    withAnimation(glassSpring) {
                        controlTab = .texture
                        showFilmDrawer = false
                        showControlPanel = true
                    }
                case .adjust:
                    withAnimation(glassSpring) {
                        controlTab = .adjust
                        showFilmDrawer = false
                        showControlPanel = true
                    }
                }
            }))
    }

    // MARK: 六点面板（质感 / 防抖 / 调整，液态玻璃形变呼出）

    private func closeControlPanel() {
        withAnimation(glassSpring) { showControlPanel = false }
    }

    private var controlPanel: some View {
        VStack {
            Spacer()
            VStack(spacing: 16) {
                Capsule().fill(.white.opacity(0.35)).frame(width: 44, height: 5)

                // 页签胶囊：质感 / 防抖 / 调整 + 关闭
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        ForEach(ControlPanelTab.allCases, id: \.label) { tab in
                            segmentButton(tab.label, selected: controlTab == tab) {
                                withAnimation(glassSpring) { controlTab = tab }
                            }
                        }
                    }
                    .padding(4)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                    Spacer()
                    Button { closeControlPanel() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                    }
                    .accessibilityLabel("关闭面板")
                }

                switch controlTab {
                case .texture:
                    TextureControlsView(adj: $adj)
                    Text(adj.texture == .standard
                         ? "标准质感无强度调节，颗粒可独立开启"
                         : "拖动刻度调节强度，取景实时预览")
                        .font(.caption2).foregroundStyle(.white.opacity(0.5))
                case .stabilization:
                    stabilizationControls
                case .adjust:
                    adjustControls
                }
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 22)
            .liquidGlass(cornerRadius: 34)
            .glassMorphID("controlPanel", in: glassNamespace)
            .padding(.horizontal, 10).padding(.bottom, 8)
            .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                if value.translation.height > 50 { closeControlPanel() }
            })
        }
        .background(Color.black.opacity(0.25).ignoresSafeArea()
            .onTapGesture { closeControlPanel() })
    }

    /// Live 防抖：关闭/一级/二级/三级，默认一级，切换不中断预览
    private var stabilizationControls: some View {
        VStack(spacing: 14) {
            HStack(spacing: 4) {
                ForEach(LiveStabilizationLevel.allCases) { level in
                    segmentButton(level.label, selected: camera.stabilization == level) {
                        camera.setStabilization(level)
                    }
                    .accessibilityLabel("Live 防抖\(level.label)")
                }
            }
            .padding(4)
            .liquidGlass(cornerRadius: 999, interactive: true)

            Text(camera.livePhotoEnabled
                 ? "Live 防抖\(camera.stabilization.label)：二级/三级为电影级防抖，当前镜头不支持时自动降级提示"
                 : "Live Photo 已关，防抖将在开启 Live 后生效")
                .font(.caption2).foregroundStyle(.white.opacity(0.5))
                .multilineTextAlignment(.center)
        }
    }

    /// 调整：曝光 / 网格 / 水平仪 / 全部参数入口
    private var adjustControls: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "sun.min").foregroundStyle(.white.opacity(0.6))
                Slider(value: Binding(
                    get: { Double(camera.exposureBias) },
                    set: { camera.setExposureBias(Float($0)) }), in: -2...2)
                    .tint(.yellow)
                Image(systemName: "sun.max").foregroundStyle(.white.opacity(0.6))
                Text(String(format: "%+.1f", camera.exposureBias))
                    .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                    .frame(width: 36, alignment: .trailing)
            }

            HStack(spacing: 10) {
                toggleCapsule("网格", icon: "grid", isOn: showGrid) {
                    withAnimation(glassSpring) { showGrid.toggle() }
                }
                toggleCapsule("水平仪", icon: "level", isOn: showLevel) {
                    withAnimation(glassSpring) { showLevel.toggle() }
                }
                toggleCapsule("直方图", icon: "chart.bar.fill", isOn: showHistogram) {
                    withAnimation(glassSpring) { showHistogram.toggle() }
                }
                toggleCapsule("斑马纹", icon: "exclamationmark.triangle", isOn: showZebra) {
                    withAnimation(glassSpring) { showZebra.toggle() }
                }
            }
            HStack(spacing: 10) {
                Button {
                    closeControlPanel()
                    showAdjust = true
                } label: {
                    Label("全部参数", systemImage: "slider.horizontal.3")
                        .font(.subheadline.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
            }
        }
    }

    /// 玻璃开关胶囊：开 = 黄色图标+白字，关 = 灰
    private func toggleCapsule(_ title: String, icon: String, isOn: Bool,
                               action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact(.light)
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.bold())
                .foregroundStyle(isOn ? .yellow : .white.opacity(0.55))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .liquidGlass(cornerRadius: 999, interactive: true)
        }
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "开" : "关")
    }

    // MARK: 调节面板（液态玻璃卡片，与全 App 玻璃统一）

    private var adjustSheet: some View {
        LiquidGlassContainer(spacing: 20) {
            ZStack {
                LinearGradient(colors: [Color(red: 0.05, green: 0.05, blue: 0.09),
                                        Color.black],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                Circle().fill(Color.orange.opacity(0.14)).frame(width: 300, height: 300)
                    .blur(radius: 90).offset(x: -140, y: -320)
                    .allowsHitTesting(false)

                VStack(spacing: 14) {
                    HStack {
                        Text(stock.name).font(.headline).foregroundStyle(.white)
                        Spacer()
                        Button {
                            showAdjust = false
                        } label: {
                            Text("完成").font(.subheadline.bold()).foregroundStyle(.black)
                                .padding(.horizontal, 18).padding(.vertical, 8)
                                .background(Color.yellow, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 20).padding(.top, 18)

                    ScrollView {
                        VStack(spacing: 16) {
                            toneAdjustCard
                            paletteAdjustCard
                            textureAdjustCard
                            Text("预设为按胶片特性做的曲线/矩阵近似，非官方 LUT。把开源 .cube 放进 LUTs 文件夹即可替换，见 README。")
                                .font(.footnote).foregroundStyle(.white.opacity(0.55))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                        }
                        .padding(.horizontal, 16).padding(.bottom, 24)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.black)
    }

    private var toneAdjustCard: some View {
        adjustCard("影调") {
            sliderRow("影调强度", value: $adj.strength)
            sliderRow("曝光", value: $adj.exposure, range: -2...2,
                      format: { String(format: "%+.1f EV", $0) })
            sliderRow("对比", value: $adj.contrast, range: 0.7...1.3,
                      format: { String(format: "%.2f", $0) })
            sliderRow("饱和", value: $adj.saturation, range: 0...2,
                      format: { String(format: "%.2f", $0) })
        }
    }

    private var paletteAdjustCard: some View {
        adjustCard("自定义调色板") {
            PalettePadView(adj: $adj)
        }
    }

    private var textureAdjustCard: some View {
        adjustCard("质感与颗粒") {
            TextureControlsView(adj: $adj)
            sliderRow("颗粒强度", value: $adj.grain)
            sliderRow("颗粒大小", value: $adj.grainSize)
            sliderRow("Halation 高光红晕", value: $adj.halation)
            sliderRow("暗角", value: $adj.vignette)
            sliderRow("漏光", value: $adj.lightLeak)
            Toggle(isOn: $adj.dateStamp) {
                Text("日期戳").foregroundStyle(.white)
            }
            .tint(.orange)
            Toggle(isOn: $adj.watermark) {
                Text("水印").foregroundStyle(.white)
            }
            .tint(.orange)
        }
    }

    private func adjustCard<Content: View>(_ title: String,
                                           @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.subheadline.bold()).foregroundStyle(.white.opacity(0.85))
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 28)
    }

    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double> = 0...1,
                           format: @escaping (Double) -> String = { "\(Int(($0 * 100).rounded()))" })
        -> some View {
        HStack(spacing: 12) {
            Text(title).foregroundStyle(.white)
                .frame(width: 130, alignment: .leading)
            Slider(value: value, in: range).tint(.orange)
            Text(format(value.wrappedValue))
                .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                .frame(width: 58, alignment: .trailing)
        }
    }

    // MARK: 业务

    private func importPhoto(_ item: PhotosPickerItem) async {
        defer { pickerItem = nil }   // 失败也清掉，否则同一张照片无法重选
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            showToast("导入失败，请重试")
            return
        }
        // applyOrientationProperty：尊重 EXIF 方向，竖拍导入不横躺
        guard let ci = CIImage(data: data,
                               options: [.applyOrientationProperty: true]) else {
            showToast("这张照片无法读取")
            return
        }
        let isRaw = data.count > 4 && (data[0] == 0x49 && data[1] == 0x49
                                       || data[0] == 0x4D && data[1] == 0x4D)
        updateThumbnail(from: ci)
        editingCapture = CapturedPhoto(orientedImage: ci,
                                       rawData: isRaw ? data : nil,
                                       liveURL: nil,
                                       size: ci.extent.size,
                                       isRAW: isRaw)
    }

    private func showToast(_ text: String) {
        toastToken += 1
        let token = toastToken
        withAnimation { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if toastToken == token { withAnimation { toast = nil } }
        }
    }
}



// MARK: - Metal 实时预览（与成片同一管线）

struct FilmPreviewView: UIViewRepresentable {
    let camera: CameraManager
    let stock: FilmStock
    let adj: FilmAdjustments
    let cubeLUT: CubeLUT?
    var zebra: Bool = false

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
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .invalid
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 30
        context.coordinator.stock = stock
        context.coordinator.adj = adj
        context.coordinator.cubeLUT = cubeLUT
        context.coordinator.zebra = zebra
        camera.onFrame = { [weak coordinator = context.coordinator] image in
            if coordinator?.latestImage == nil { BootLog.write("first camera frame") }
            coordinator?.latestImage = image
        }
        BootLog.write("MTKView created")
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.stock = stock
        context.coordinator.adj = adj
        context.coordinator.cubeLUT = cubeLUT
        context.coordinator.zebra = zebra
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.latestImage = nil   // 释放最后一帧，不占像素缓冲
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        private let lock = NSLock()
        private var _latestImage: CIImage?
        private var _stock: FilmStock = FilmStock.all[0]
        private var _adj = FilmAdjustments()
        private var _cubeLUT: CubeLUT?
        private var _zebra = false
        private var frameSeed: CGFloat = 0
        private var commandQueue: MTLCommandQueue?

        var latestImage: CIImage? {
            get { lock.lock(); defer { lock.unlock() }; return _latestImage }
            set { lock.lock(); _latestImage = newValue; lock.unlock() }
        }
        var stock: FilmStock {
            get { lock.lock(); defer { lock.unlock() }; return _stock }
            set { lock.lock(); _stock = newValue; lock.unlock() }
        }
        var adj: FilmAdjustments {
            get { lock.lock(); defer { lock.unlock() }; return _adj }
            set { lock.lock(); _adj = newValue; lock.unlock() }
        }
        var cubeLUT: CubeLUT? {
            get { lock.lock(); defer { lock.unlock() }; return _cubeLUT }
            set { lock.lock(); _cubeLUT = newValue; lock.unlock() }
        }
        var zebra: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _zebra }
            set { lock.lock(); _zebra = newValue; lock.unlock() }
        }

        private var drawCount = 0

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            if drawCount == 0 {
                BootLog.write("drawableSizeWillChange \(Int(size.width))x\(Int(size.height))")
            }
        }

        func draw(in view: MTKView) {
          autoreleasepool {
            guard var image = latestImage,
                  image.extent.width > 0, image.extent.height > 0,
                  image.extent.width.isFinite, image.extent.height.isFinite,
                  view.drawableSize.width > 0, view.drawableSize.height > 0,
                  view.drawableSize.width <= 4096, view.drawableSize.height <= 4096,
                  let drawable = view.currentDrawable
            else { return }
            if commandQueue == nil { commandQueue = view.device?.makeCommandQueue() }
            guard let commandBuffer = commandQueue?.makeCommandBuffer() else { return }
            drawCount += 1
            let n = drawCount
            if n <= 3 {
                BootLog.write("draw #\(n) begin img=\(Int(image.extent.width))x\(Int(image.extent.height)) drawable=\(Int(view.drawableSize.width))x\(Int(view.drawableSize.height)) tex=\(drawable.texture.width)x\(drawable.texture.height)")
            }
            // 预览降采样：全分辨率逐帧跑胶片管线会爆内存被系统杀掉，
            // 预览只需约 1280px 宽，成片仍走原图全分辨率
            let maxPreviewWidth: CGFloat = 1280
            if image.extent.width > maxPreviewWidth {
                let scale = maxPreviewWidth / image.extent.width
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            frameSeed += 1
            // 首帧先直通渲染验证 drawable 通路，第二帧起才跑完整胶片管线；
            // 若仍崩，日志能区分是渲染通路还是管线滤镜的问题
            let processed = n == 1 ? image : FilmProcessor.shared.process(
                image, stock: stock, adj: adj, cubeLUT: cubeLUT, seed: frameSeed,
                zebra: zebra)
            guard processed.extent.width > 0, processed.extent.height > 0,
                  processed.extent.width.isFinite, processed.extent.height.isFinite
            else { return }
            if n <= 3 { BootLog.write("draw #\(n) processed ok") }
            // aspect-fill 到 drawable
            let target = CGRect(origin: .zero, size: view.drawableSize)
            let scale = max(target.width / processed.extent.width,
                            target.height / processed.extent.height)
            let scaled = processed.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let dx = (target.width - scaled.extent.width) / 2 - scaled.extent.origin.x
            let dy = (target.height - scaled.extent.height) / 2 - scaled.extent.origin.y
            let placed = scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))
            guard scale.isFinite, scale > 0 else { return }
            FilmProcessor.shared.context.render(
                placed, to: drawable.texture, commandBuffer: commandBuffer,
                bounds: target, colorSpace: CGColorSpaceCreateDeviceRGB())
            if n <= 3 {
                commandBuffer.addCompletedHandler { buffer in
                    BootLog.write("draw #\(n) GPU completed status=\(buffer.status.rawValue) error=\(String(describing: buffer.error))")
                }
                BootLog.write("draw #\(n) render encoded, presenting")
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            if n == 3 { BootLog.write("preview stable: 3 frames drawn") }
          }
        }
    }
}

// MARK: - 设置页（参考原生相机设置，液态玻璃列表，全部持久化即时生效）

struct SettingsView: View {
    var onRewatchGuide: () -> Void
    var onClearCache: () -> Void
    @Environment(\.dismiss) private var dismiss

    @AppStorage("setGrid") private var grid = true
    @AppStorage("setLevel") private var level = true
    @AppStorage("setHistogram") private var histogram = false
    @AppStorage("setZebra") private var zebra = false
    @AppStorage("setMirror") private var mirror = true
    @AppStorage("setRetain") private var retain = true
    @AppStorage("setRaw") private var raw = false
    @AppStorage("setResolution") private var resolution = 24
    @AppStorage("setLive") private var live = true
    @AppStorage("setStab") private var stab = 1
    @AppStorage("setHDR") private var hdr = true
    @AppStorage("setDate") private var dateStamp = true
    @AppStorage("setWatermark") private var watermark = false
    @AppStorage("setSound") private var sound = true
    @AppStorage("setHaptics") private var haptics = true
    @State private var cacheMessage: String?

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "版本 \(version)（\(build)）"
    }

    var body: some View {
        LiquidGlassContainer(spacing: 18) {
            ZStack {
                LinearGradient(colors: [Color(red: 0.05, green: 0.05, blue: 0.09), .black],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                Circle().fill(Color.orange.opacity(0.13)).frame(width: 300, height: 300)
                    .blur(radius: 90).offset(x: -140, y: -340)
                    .allowsHitTesting(false)

                VStack(spacing: 14) {
                    HStack {
                        Text("设置").font(.title3.bold()).foregroundStyle(.white)
                        Spacer()
                        Button { dismiss() } label: {
                            Text("完成").font(.subheadline.bold()).foregroundStyle(.black)
                                .padding(.horizontal, 18).padding(.vertical, 8)
                                .background(Color.yellow, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 20).padding(.top, 18)

                    ScrollView {
                        VStack(spacing: 16) {
                            viewfinderSettingsCard
                            shootingSettingsCard
                            outputSettingsCard
                            soundSettingsCard
                            generalSettingsCard
                            aboutSettingsCard
                        }
                        .padding(.horizontal, 16).padding(.bottom, 28)
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationBackground(.black)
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
            pickerRow("格式", "doc", selection: $raw,
                      options: [(false, "普通"), (true, "RAW")])
            pickerRow("像素", "square.grid.3x3.fill", selection: $resolution,
                      options: [(12, "12MP"), (24, "24MP"), (48, "48MP")])
            toggleRow("Live Photo", "livephoto", $live)
            pickerRow("Live 防抖", "hand.raised.fill", selection: $stab,
                      options: [(0, "关闭"), (1, "一级"), (2, "二级"), (3, "三级")])
            toggleRow("HDR", "moon.fill", $hdr)
            toggleRow("保留设置", "pin.fill", $retain)
            Text("保留设置关：每次打开回到默认格式/像素/影调开关")
                .font(.caption2).foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var outputSettingsCard: some View {
        card("成片") {
            toggleRow("日期戳", "calendar", $dateStamp)
            toggleRow("水印", "signature", $watermark)
            Text("照片文件名保持原生格式 IMG_0001.JPG，RAW 为同名 .DNG")
                .font(.caption2).foregroundStyle(.white.opacity(0.5))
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
                    .font(.caption2).foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var aboutSettingsCard: some View {
        card("关于") {
            HStack {
                Label("胶片相机", systemImage: "camera.aperture")
                    .foregroundStyle(.white)
                Spacer()
                Text(versionText)
                    .font(.subheadline).foregroundStyle(.white.opacity(0.6))
            }
            Text("自然不锐化 · 胶片影调 · RAW 双存。胶片预设为曲线/矩阵近似，非官方 LUT；开源 LUT 致谢见 README。")
                .font(.caption2).foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func card<Content: View>(_ title: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title).font(.subheadline.bold()).foregroundStyle(.white.opacity(0.85))
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 28)
    }

    private func toggleRow(_ title: String, _ icon: String,
                           _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            Label(title, systemImage: icon).foregroundStyle(.white)
        }
        .tint(.orange)
    }

    private func pickerRow<T: Hashable>(_ title: String, _ icon: String,
                                        selection: Binding<T>,
                                        options: [(T, String)]) -> some View {
        HStack {
            Label(title, systemImage: icon).foregroundStyle(.white)
            Spacer()
            HStack(spacing: 3) {
                ForEach(options, id: \.1) { value, label in
                    Button {
                        selection.wrappedValue = value
                        Haptics.impact(.light)
                    } label: {
                        Text(label)
                            .font(.caption.bold())
                            .foregroundStyle(selection.wrappedValue == value
                                             ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 11).padding(.vertical, 6)
                            .background(selection.wrappedValue == value
                                        ? Color.yellow : Color.clear, in: Capsule())
                    }
                }
            }
            .padding(3)
            .liquidGlass(cornerRadius: 999, interactive: true)
        }
    }

    private func buttonRow(_ title: String, _ icon: String,
                           action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact(.light)
            action()
        } label: {
            HStack {
                Label(title, systemImage: icon).foregroundStyle(.white)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.bold()).foregroundStyle(.white.opacity(0.45))
            }
            .contentShape(Rectangle())
        }
    }
}
