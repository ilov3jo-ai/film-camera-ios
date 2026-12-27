import SwiftUI
import CoreImage
import CoreLocation
import ImageIO
import UIKit
import PhotosUI
import AVKit

extension Notification.Name {
    /// APP 相册内容变化（删除/导入/编辑保存）：拍摄页监听后
    /// 立即刷新左下相册圆钮缩略图，不等相册关闭
    static let albumContentsChanged =
        Notification.Name("LumenFilm.albumContentsChanged")
}

/// 拍后编辑页：RAW/JPEG/APP 相册选图统一入口，保存回 APP 内相册。
/// 布局固定（整体收缩协调）：图片下移、取消/保存/风格标题下移不压
/// 状态栏，滤镜框与底部导航缩小，省出的高度全给图片（图片仍大）；
/// 下半为固定高度面板、内容在面板内滚动，面板不会拉大盖图。
/// 可重新选择相机/风格（阵容来自 FilmStock.all，不硬编码），调节
/// 曝光、对比、饱和、halation、暗角、
/// 漏光，实时预览后保存到 APP 相册。（水印/日期、原片/锐化不在
/// 调整页出现，adj 字段与拍摄侧绘制逻辑原样保留。）
struct EditView: View {
    let capture: CapturedPhoto
    let cubeCache: [String: CubeLUT]
    /// 编辑底图只解码一次（RAW 用 CIRAWFilter 保留宽容度，失败回退处理后图）
    private let baseImage: CIImage
    @State var stock: FilmStock
    @State var adj: FilmAdjustments
    @Environment(\.dismiss) private var dismiss

    @State private var previewImage: UIImage?
    @State private var isSaving = false
    @State private var toast: String?
    /// 渲染流水线：单飞 + 待渲染合并（见 scheduleRender）
    @State private var renderInFlight = false
    @State private var renderPending = false
    @State private var renderGeneration = 0
    /// 上次已启动渲染的参数快照：同参数不重复渲染
    /// （松手冲刷/onAppear 与 onChange 重复触发时直接跳过）
    @State private var lastRenderStockID: String?
    @State private var lastRenderAdj: FilmAdjustments?
    @State private var lastRenderLUTID: String?
    @State private var lastRenderZoomed = false
    /// 底部图标栏当前面板：风格/质感/调整（原生相册编辑式）
    @State private var panelTab: EditPanelTab = .style
    /// 风格面板内是否显示「自定义」二维调色板
    @State private var showsPalette = false
    /// 玻璃形变命名空间（面板切换液态形变）
    @Namespace private var glassNamespace
    /// 编辑图是否放大（缩放状态在 EditZoomableImage 内部隔离，
    /// 捏合/平移每帧不重算整个编辑页；这里只记放大与否，
    /// 供渲染升采样判断）
    @State private var editZoomed = false
    /// 首帧渲染失败重试次数（上限 2，防无限重试耗电）
    @State private var renderFailureRetries = 0

    init(capture: CapturedPhoto, cubeCache: [String: CubeLUT],
         stock: FilmStock, adj: FilmAdjustments) {
        self.capture = capture
        self.cubeCache = cubeCache
        _stock = State(initialValue: stock)
        // 拍后光圈重调：有深度 sidecar 才可调，初始值取
        // 拍摄 ƒ；无深度恒 16 并在参数面板明示
        var adj = adj
        adj.aperture = (capture.depthImage != nil
                        || capture.matteImage != nil)
            ? capture.apertureValue : 16
        _adj = State(initialValue: adj)
        let decoded: CIImage
        if let rawData = capture.rawData,
           let rawFilter = CIRAWFilter(imageData: rawData),
           let output = rawFilter.outputImage {
            // RAW 必须按 EXIF 方向旋转（之前写死 1，照片横着需左旋）
            var orientation: Int32 = 6
            if let source = CGImageSourceCreateWithData(rawData as CFData, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                    as? [CFString: Any],
               let value = props[kCGImagePropertyOrientation] as? Int {
                orientation = Int32(value)
            }
            // CIRAWFilter 输出方向与 DNG EXIF 不总一致：竖拍
            // 成片是竖图、RAW 解码却是横图时以成片宽高比为准
            // 补转 90°（Fu 截图：编辑页 RAW 横着）。方向已对
            // 时不转，防双转。
            var orientedRaw = output.oriented(forExifOrientation: orientation)
            let ref = capture.orientedImage.extent
            let rawExtent = orientedRaw.extent
            if ref.width > 0, ref.height > 0,
               (rawExtent.width > rawExtent.height) != (ref.width > ref.height) {
                orientedRaw = orientedRaw.oriented(
                    forExifOrientation: orientation == 8 ? 8 : 6)
            }
            // RAW 解码偏暗，补曝光接近原相机亮度
            decoded = orientedRaw
                .applyingFilter("CIExposureAdjust",
                                parameters: [kCIInputEVKey: 0.35])
        } else {
            decoded = capture.orientedImage
        }
        // 按拍摄画幅中心裁切成片（原生画幅行为）；RAW 原片数据本身不裁，
        // 保存时仍原样写入，可后期重新构图
        baseImage = Self.cropped(decoded, aspect: capture.cropAspect)
    }

    private var cubeLUT: CubeLUT? {
        guard let name = stock.cubeName else { return nil }
        return cubeCache[name]
    }

    /// 中心裁切到目标画幅（宽/高）；aspect 为 nil 或已匹配时原样返回，绝不崩
    private static func cropped(_ image: CIImage, aspect: CGFloat?) -> CIImage {
        guard let aspect, aspect > 0 else { return image }
        let extent = image.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite else { return image }
        let current = extent.width / extent.height
        if abs(current - aspect) < 0.01 { return image }
        let size: CGSize
        if current > aspect {
            size = CGSize(width: extent.height * aspect, height: extent.height)
        } else {
            size = CGSize(width: extent.width, height: extent.width / aspect)
        }
        let rect = CGRect(x: extent.midX - size.width / 2,
                          y: extent.midY - size.height / 2,
                          width: size.width, height: size.height)
        return image.cropped(to: rect)
    }

    var body: some View {
        // GeometryReader 主动忽略安全区，geo.safeAreaInsets 才是刘海/
        // Home 条的真实高度，再手动把内容贴回安全区边缘：顶栏紧贴
        // 刘海下方（不再叠加一层安全区内边距把取消/保存推太低），
        // 图片区随之上移到安全区顶部、占满面板上方全部高度。
        GeometryReader { geo in
            // 整体收缩协调：间距/底栏/面板都收小，图片下移留呼吸感，
            // 省出的高度回给图片，图片仍占大头
            let spacing: CGFloat = 6
            let tabHeight: CGFloat = 48
            let bottomGap: CGFloat = 10
            // 图片再下移约 2mm（+6pt），图框上下各收 6pt：
            // 顶部下移、底部上收，省出高度给底部间距，导航不被挤
            let imageTopOffset: CGFloat = 18
            // GeometryReader 已 ignoresSafeArea，safeAreaInsets
            // 可能为 0，取消/保存会压到状态栏时间/电量上
            // （Fu 真机截图）；顶部至少留灵动岛高度。
            let topInset = max(geo.safeAreaInsets.top, 59)
            let contentHeight = max(0, geo.size.height
                                        - topInset
                                        - geo.safeAreaInsets.bottom)
            // 面板固定高度（风格/质感/调整/调色盘共用，内部滚动），
            // 滤镜框收缩后图片区吃掉其余全部高度，不留空档
            let panelHeight = max(112, min(176, contentHeight * 0.218))
            // 顶栏独立一行（46），图片在剩余区内按实际宽高比
            // 拟合居中并整体下移 imageTopOffset：旧版图框占满
            // 剩余高度、4:3 图在高框里上下留黑，下移量被黑边
            // 吃掉看不见（Fu：没下移不居中）。
            let previewHeight = max(160, contentHeight - panelHeight
                                        - tabHeight - spacing * 3 - bottomGap
                                        - 46 - imageTopOffset)
            ZStack {
                LinearGradient(colors: [Color.appBackground,
                                        Color.appPanel],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                VStack(spacing: spacing) {
                    // 取消/保存独立行，与图片错开不压图
                    topBar
                        .zIndex(20)
                        .frame(height: 46)
                        .padding(.horizontal, 4)
                        .padding(.top, imageTopOffset)
                    preview(height: previewHeight)
                        .zIndex(10)
                    panel(height: panelHeight)
                    NativeEditTabBar(selection: $panelTab).equatable()
                        .frame(height: tabHeight)
                }
                .padding(.top, topInset)
                .padding(.leading, max(14, geo.safeAreaInsets.leading))
                .padding(.trailing, max(14, geo.safeAreaInsets.trailing))
                .padding(.bottom, geo.safeAreaInsets.bottom + bottomGap)
            }
        }
        .ignoresSafeArea()
        .appAppearance()
        .buttonStyle(TapPressButtonStyle())
        .onAppear { scheduleRender() }
        // 首帧兜底：onAppear 时机/首渲染被丢弃时，task 再确保
        // 一次——先垫一张底图预览（非空白），胶片渲染随后覆盖；
        // 旧版首进编辑页空白、点一下才出图（3b）
        .task {
            scheduleRender()
            seedPreviewIfNeeded()
        }
        .onDisappear {
            // 取消/退出清理 live-edit- 临时配对视频（P0）；
            // 保存进行中不删（后台保存还在复制它），
            // 保存成功路径会自行清理
            if !isSaving { cleanupLiveEditTemp() }
        }
        .onChange(of: stock) { _, _ in
            // 原片照片进编辑选滤镜即套用：关原片模式让模拟生效
            if adj.originalMode { adj.originalMode = false }
            scheduleRender()
        }
        .onChange(of: adj) { _, _ in scheduleRender() }
        .onChange(of: panelTab) { _, tab in
            if tab != .style { showsPalette = false }
        }
        .onChange(of: adj.grain) { _, newValue in
            let linked = 0.3 + 0.5 * min(max(newValue, 0), 1)
            if abs(adj.grainSize - linked) > 0.001 { adj.grainSize = linked }
        }
    }

    // MARK: 顶栏（取消玻璃胶囊 / 面板名 / 完成黄色胶囊，原生式）

    /// 取消/保存固定位置：左右按钮 68×38 胶囊贴边、46pt 栏高内居中，
    /// 标题居中叠放（文字变化不推挤按钮，只平滑淡入淡出），保存中
    /// 转圈与「保存」同尺寸不跳动；位置恒定、不被遮挡。
    private var topBar: some View {
        ZStack {
            Text(showsPalette && panelTab == .style ? "自定义" : panelTab.label)
                .font(.footnote.bold()).foregroundStyle(Color.appPrimaryText.opacity(0.85))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: 140)
                .id(showsPalette && panelTab == .style ? "自定义" : panelTab.label)
                .transition(.opacity)
                .allowsHitTesting(false)
            HStack {
                Button {
                    if showsPalette && panelTab == .style {
                        withAnimation(.tapSelect) { showsPalette = false }
                    } else {
                        dismiss()
                    }
                } label: {
                    Text(showsPalette && panelTab == .style ? "返回" : "取消")
                        .font(.footnote.bold()).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                        .frame(width: 68, height: 38)
                        .contentShape(Capsule())
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(isSaving)
                Spacer(minLength: 8)
                Button { save() } label: {
                    Group {
                        if isSaving {
                            ProgressView().tint(.black)
                        } else {
                            Text("保存").font(.footnote.bold()).foregroundStyle(.black)
                                .lineLimit(1)
                        }
                    }
                    .frame(width: 68, height: 38)
                    .contentShape(Capsule())
                    .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                }
                .disabled(isSaving)
            }
        }
        .frame(height: 46)
        .padding(.horizontal, 10)
        // 标题/保存态平滑过渡，按钮位置不动
        .animation(.tapSelect, value: showsPalette)
        .animation(.tapSelect, value: panelTab)
        .animation(.tapSelect, value: isSaving)
    }

    // MARK: 面板切换（风格/质感/调整）
    //
    // 面板高度由 body 固定传入（下半分区），三页共用同一高度：
    // 内容超出时只在面板内部 ScrollView 滚动，永不拉大盖图，
    // 也不挤压顶栏/保存按钮。玻璃底铺满整个固定高度。

    private func panel(height: CGFloat) -> some View {
        Group {
            if panelTab == .style && showsPalette {
                PalettePadView(adj: $adj, compact: true).equatable()
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .overlay(alignment: .topTrailing) {
                        Button {
                            withAnimation(.tapSelect) { showsPalette = false }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color.appPrimaryText)
                                .frame(width: 32, height: 32)
                                .liquidGlass(cornerRadius: 999, interactive: true)
                                // 热区扩到 44：图标字形外透明圈也可点
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .padding(8)
                        .accessibilityLabel("返回风格列表")
                    }
                    // simultaneous：父级下滑手势不抢子按钮单点
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 30).onEnded { value in
                        if value.translation.height > 50,
                           value.translation.height > abs(value.translation.width) {
                            withAnimation(.tapSelect) { showsPalette = false }
                        }
                    })
                    .transition(.opacity.combined(
                        with: .move(edge: .bottom)))
            } else {
                ScrollView(showsIndicators: true) {
                    panelContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .id(panelTab)
                        .transition(.opacity.combined(
                            with: .move(edge: .bottom)))
                }
                .frame(height: height)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .liquidGlassSurface(cornerRadius: 22)
        .glassMorphID("editPanel", in: glassNamespace)
        // 面板导航切换平滑过渡（风格/质感/调整/调色盘）
        .animation(.tapSelect, value: panelTab)
        .animation(.tapSelect, value: showsPalette)
    }

    @ViewBuilder
    private var panelContent: some View {
        switch panelTab {
        case .style:
            VStack(spacing: 6) {
                // 滤镜框收缩（compact）+ 大标题写模拟机型名
                // （风格类型名在方框下已有，不重复）
                StyleThumbnailStrip(
                    stock: $stock, adj: adj, cubeCache: cubeCache,
                    baseImage: baseImage,
                    onCustomize: {
                        withAnimation(.tapSelect) { showsPalette = true }
                    },
                    compact: true,
                    bigTitleUsesCameraName: true).equatable()
                // 模拟强度只留这一处入口（调整页的重复行已删）
                EditStrengthRow(adj: $adj,
                                onEditingEnded: { scheduleRender() })
                    .equatable()
            }
        case .texture:
            texturePanel
        case .adjust:
            VStack(spacing: 10) {
                parameterPanel
                if capture.rawData != nil {
                    // RAW 模式固定保存两张：胶片成片 + 原始 RAW（无效果）
                    Label("将保存两张：胶片成片 + RAW 原片（无效果，可后期重调）",
                          systemImage: "doc.on.doc")
                        .font(.footnote)
                        .foregroundStyle(Color.appPrimaryText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .liquidGlass(cornerRadius: 18)
                }
            }
        }
    }

    // MARK: 预览（降采样渲染，保证滑动参数不卡）

    /// 图片区占满安全区顶部到面板之间的全部高度（由 body 传入），完整 scaledToFit
    /// 显示、不被面板遮挡；提示语以浮层叠在图上，不占布局高度、不挤压任何控件
    private func preview(height: CGFloat) -> some View {
        // 图框按底图宽高比拟合可用宽高并居中，不再满高黑边
        GeometryReader { geo in
            let aspect = baseImage.extent.height > 0
                ? baseImage.extent.width / baseImage.extent.height : 0.75
            let fittedW = min(geo.size.width, height * aspect)
            let fittedH = fittedW / max(aspect, 0.01)
            previewFrame
                .frame(width: fittedW, height: fittedH)
                .position(x: geo.size.width / 2, y: height / 2)
        }
        .frame(height: height)
    }

    private var previewFrame: some View {
        ZStack {
            Color.black.opacity(0.5)
            if let previewImage {
                EditZoomableImage(image: previewImage) { zoomed in
                    editZoomed = zoomed
                    if zoomed { scheduleRender() }
                }
            } else {
                ProgressView().tint(Color.appPrimaryText)
            }
        }
        .overlay {
            // 水印/日期预览叠层贴合图片实际显示矩形，位置与导出一致
            if let previewImage {
                GeometryReader { geo in
                    let imageSize = previewImage.size
                    let fit = min(geo.size.width / max(imageSize.width, 1),
                                  geo.size.height / max(imageSize.height, 1))
                    let fitted = CGSize(width: imageSize.width * fit,
                                        height: imageSize.height * fit)
                    MarkPreviewOverlay(adj: adj).equatable()
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.appPrimaryText.opacity(0.18), lineWidth: 1))
        .overlay(alignment: .bottomLeading) {
            Text(adj.originalMode
                 ? (adj.sharpeningEnabled ? "原生 · 无模拟" : "油润 · 无模拟")
                 : "\(stock.cameraName) · \(stock.name)")
                .font(.caption2.bold()).foregroundStyle(Color.appPrimaryText)
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .liquidGlass(cornerRadius: 999)
                .padding(8)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if let toast {
                Text(toast)
                    .font(.caption).foregroundStyle(Color.appPrimaryText)
                    .lineLimit(2).multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .liquidGlass(cornerRadius: 999)
                    // 提示语在固定顶栏下方，不遮挡取消/保存
                .padding(.horizontal, 16).padding(.top, 12)
                .allowsHitTesting(false)
            }
        }
    }

    // MARK: 质感+颗粒（与拍摄页同一原生形式）

    private var texturePanel: some View {
        // 玻璃底与内边距由固定高度面板容器统一提供，这里只排内容
        VStack(alignment: .leading, spacing: 8) {
            Label("质感", systemImage: "sparkles")
                .font(.footnote.bold()).foregroundStyle(Color.appPrimaryText)
                .lineLimit(1)
            TextureControlsView(adj: $adj).equatable()
        }
    }

    // MARK: 参数面板（数值实时显示，紧凑行高；玻璃底由面板容器提供）
    //
    // 精简后只保留：曝光/对比/饱和、
    // Halation/暗角/漏光、重置。水印/时间（日期戳）、原片、
    // 无锐化相关行已按 Fu 1.01 反馈从调整页去掉——只删这里的
    // 入口行，adj 对应字段与拍摄侧水印绘制逻辑原样保留，
    // 拍摄时已选的水印/原片状态进编辑页仍按 adj 生效。
    // 模拟强度只在风格页调，不在此重复。

    private var parameterPanel: some View {
        VStack(spacing: 2) {
            if capture.depthImage != nil || capture.matteImage != nil {
                paramRow("光圈", value: $adj.aperture, range: 1.4...8,
                         format: { String(format: "ƒ/%.1f", $0) })
            } else {
                Text("无深度数据，光圈不可调")
                    .font(.caption2)
                    .foregroundStyle(Color.appPrimaryText.opacity(0.6))
                    .frame(height: 24)
            }
            paramRow("曝光", value: $adj.exposure, range: -2...2,
                     format: { String(format: "%+.1f EV", $0) })
            paramRow("对比", value: $adj.contrast, range: 0.7...1.3,
                     format: { String(format: "%.2f", $0) })
            paramRow("饱和", value: $adj.saturation, range: 0...2,
                     format: { String(format: "%.2f", $0) })
            Divider().overlay(Color.appFill.opacity(0.15)).padding(.vertical, 3)
            paramRow("Halation", value: $adj.halation, range: 0...1, format: percent)
            paramRow("暗角", value: $adj.vignette, range: 0...1, format: percent)
            paramRow("漏光", value: $adj.lightLeak, range: 0...1, format: percent)
            Divider().overlay(Color.appFill.opacity(0.15)).padding(.vertical, 3)
            Button {
                let keepAperture = adj.aperture
                adj = FilmAdjustments()
                adj.aperture = keepAperture
                Haptics.impact(.medium)
            } label: {
                Label("重置参数", systemImage: "arrow.counterclockwise")
                    .font(.footnote.bold())
                    .lineLimit(1)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                    .contentShape(Capsule())
            }
            .foregroundStyle(Color.sunset)
            .frame(height: 36)
            .padding(.top, 2)
        }
        .foregroundStyle(Color.appPrimaryText)
    }

    private func percent(_ v: Double) -> String {
        "\(Int((min(max(v, 0), 1) * 100).rounded()))"
    }

    /// 紧凑滑杆行（Equatable 子视图：拖一根滑杆只重绘该行，
    /// 其余行/面板不跟着重算；松手冲刷最后一帧渲染）
    private func paramRow(_ title: String, value: Binding<Double>,
                          range: ClosedRange<Double>,
                          format: @escaping (Double) -> String,
                          resetValue: Double? = nil) -> some View {
        EditParamRow(title: title, value: value, range: range,
                     format: format, resetValue: resetValue,
                     onEditingEnded: { scheduleRender() })
            .equatable()
    }

    // MARK: 渲染与保存

    /// 预览渲染（即时 + 合并，不防抖延迟）：
    /// - 参数一变立即启动渲染（无旧版 60ms 睡眠，点风格/
    ///   拖滑杆同帧开始出图）；
    /// - 渲染进行中再来的变化只记 pending，不并行抢 GPU，
    ///   当前帧一完成立刻用最新参数补渲染一帧——中间值合并、
    ///   最终值永不丢、松手后最多等一帧渲染时长；
    /// - generation 校验：旧帧结果绝不覆盖新参数的画面；
    /// - 同参数重复触发（松手冲刷等）直接跳过不重算。
    private func scheduleRender() {
        let currentAdj = adj
        let lutID = cubeLUT?.id
        if !renderInFlight,
           lastRenderStockID == stock.id,
           lastRenderAdj == currentAdj,
           lastRenderLUTID == lutID,
           lastRenderZoomed == editZoomed,
           previewImage != nil {
            return
        }
        renderGeneration += 1
        if renderInFlight {
            renderPending = true
            return
        }
        startRender(adj: currentAdj, lutID: lutID)
    }

    private func startRender(adj currentAdj: FilmAdjustments,
                             lutID: String?) {
        renderInFlight = true
        let generation = renderGeneration
        lastRenderStockID = stock.id
        lastRenderAdj = currentAdj
        lastRenderLUTID = lutID
        lastRenderZoomed = editZoomed
        let base = baseImage
        let currentStock = stock, lut = cubeLUT
        let zoomed = editZoomed
        let focusPoint = capture.focusPoint
        Task.detached(priority: .userInitiated) {
            var image = base
            // 放大看颗粒时升采样渲染，细节真实不糊
            let maxWidth: CGFloat = zoomed ? 2600 : 1400
            if image.extent.width > maxWidth {
                let scale = maxWidth / image.extent.width
                image = image.transformed(
                    by: CGAffineTransform(scaleX: scale, y: scale))
            }
            let processed = FilmProcessor.shared.process(
                image, stock: currentStock, adj: currentAdj, cubeLUT: lut,
                seed: 42, focusPoint: focusPoint,
                depthImage: capture.depthImage,
                matteImage: capture.matteImage,
                focalLengthMM: DepthSidecar.focalLengthMM(
                    fromMetadata: capture.metadata),
                visionDepthFallback: true)
            let ui = FilmProcessor.shared.context.createCGImage(
                processed, from: processed.extent)
                .map { UIImage(cgImage: $0) }
            await MainActor.run {
                renderInFlight = false
                // 只认最新一代：拖动中途的旧帧不覆盖新画面
                if generation == renderGeneration, let ui {
                    previewImage = ui
                    renderFailureRetries = 0
                }
                if renderPending {
                    renderPending = false
                    scheduleRender()
                } else if previewImage == nil {
                    // 首帧被旧代丢弃/渲染出空图且无人补排：
                    // 立即补渲染，绝不留空白等用户点按（3b）；
                    // 空图失败最多重试 2 次防死循环
                    if ui == nil {
                        renderFailureRetries += 1
                        guard renderFailureRetries <= 2 else { return }
                        lastRenderAdj = nil
                    }
                    scheduleRender()
                }
            }
        }
    }

    /// 首帧垫图：底图降采样直出（无胶片效果），只在预览
    /// 仍为空时写入，胶片首渲染一到即覆盖——进编辑页
    /// 第一眼有图，不等整条处理管线（3b）
    private func seedPreviewIfNeeded() {
        guard previewImage == nil else { return }
        let base = baseImage
        Task.detached(priority: .userInitiated) {
            var image = base
            if image.extent.width > 900 {
                let scale = 900 / image.extent.width
                image = image.transformed(
                    by: CGAffineTransform(scaleX: scale, y: scale))
            }
            let ui = FilmProcessor.shared.context.createCGImage(
                image, from: image.extent)
                .map { UIImage(cgImage: $0) }
            await MainActor.run {
                if previewImage == nil, let ui {
                    previewImage = ui
                }
            }
        }
    }

    /// 清理相册进编辑时复制的 live-edit- 临时配对视频
    /// （P0 泄漏修复）：只删临时目录的 live-edit- 前缀
    /// 文件，拍摄直达编辑的 liveURL（live- 合成临时/
    /// 系统 Live）不在此删——其生命周期归拍摄管线。
    /// 重复调用无害（try?）。
    private func cleanupLiveEditTemp() {
        guard let url = capture.liveURL,
              url.lastPathComponent.hasPrefix("live-edit-")
        else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 编辑保存与拍摄一致：先存 APP 内相册（RAW/Live 一并），
    /// 不自动进系统相册；导出在相册查看页点「保存到系统相册」。
    /// 导出 JPEG 像素 = 编辑底图（裁切后原图）尺寸，水印绘制
    /// scale=1 修 439MP（见 MarkExportRenderer）。
    private func save() {
        guard !isSaving else { return }
        isSaving = true
        toast = "冲洗保存中…"
        let base = baseImage
        let currentStock = stock, lut = cubeLUT
        let currentAdj = adj
        let liveURL = capture.liveURL
        // RAW 模式必存原片：编辑只生成新成片，RAW 数据原样保存、永不被覆盖
        let rawData = capture.rawData
        Task.detached(priority: .userInitiated) {
            // 编辑页原生无修改（未选滤镜/水印、未裁切、
            // 无 RAW 底图差异）直通原文件，不重编码掉画质；
            // 锐化开关不作直通条件（续批二十：关过锐化再
            // 切回原片不触发无谓重编码）
            if currentAdj.originalMode,
               currentAdj.aperture >= 15.9,
               currentAdj.markStyle == .off,
               capture.rawData == nil,
               capture.originalDataIsDisplayReady,
               let originalData = capture.originalData,
               base.extent.size == capture.orientedImage.extent.size {
                do {
                    let needsGPS = PhotoSaver.gpsLocation(
                        from: originalData) == nil
                    _ = try PhotoSaver.AppAlbum.save(
                        jpeg: originalData, rawData: nil,
                        liveMovieURL: liveURL,
                        location: needsGPS ? capture.location : nil,
                        filterName: nil, metadata: nil,
                        liveContentIdentifier: capture.liveContentIdentifier)
                    await MainActor.run {
                        isSaving = false
                        cleanupLiveEditTemp()
                        Haptics.success()
                        NotificationCenter.default.post(
                            name: .albumContentsChanged, object: nil)
                        toast = "已保存到 APP 内相册，可在相册页导出"
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.9) { dismiss() }
                    }
                } catch {
                    await MainActor.run {
                        isSaving = false
                        toast = "保存失败：\(error.localizedDescription)"
                    }
                }
                return
            }
            let processed = FilmProcessor.shared.process(
                base, stock: currentStock, adj: currentAdj, cubeLUT: lut,
                seed: CGFloat.random(in: 0...100),
                focusPoint: capture.focusPoint,
                depthImage: capture.depthImage,
                matteImage: capture.matteImage,
                focalLengthMM: DepthSidecar.focalLengthMM(
                    fromMetadata: capture.metadata),
                visionDepthFallback: true)
            guard let jpeg = MarkExportRenderer.jpeg(processed: processed,
                                                     adj: currentAdj) else {
                await MainActor.run {
                    isSaving = false
                    toast = "渲染失败，请重试"
                }
                return
            }
            do {
                // 地点沿用原拍摄位置（相册图进编辑时已从 EXIF 读回），
                // 编辑保存不丢 GPS、也不盖当前位置
                _ = try PhotoSaver.AppAlbum.save(
                    jpeg: jpeg, rawData: rawData,
                    liveMovieURL: liveURL,
                    location: capture.location,
                    filterName: currentAdj.originalMode
                        ? "原片"
                        : "\(currentStock.cameraName) · \(currentStock.name)"
                            + " · 强度 \(Int((currentAdj.strength * 100).rounded()))%",
                    // 相机/镜头/ISO/焦距/EV/快门写回成片 EXIF
                    metadata: capture.metadata,
                    liveContentIdentifier: capture.liveContentIdentifier,
                    depthSidecar: DepthSidecar.make(
                        aperture: currentAdj.aperture,
                        focus: capture.focusPoint,
                        depth: capture.depthImage,
                        matte: capture.matteImage,
                        focalLengthMM: DepthSidecar.focalLengthMM(
                            fromMetadata: capture.metadata),
                        originalData: capture.sidecarOriginalData
                            ?? capture.originalData))
                await MainActor.run {
                    isSaving = false
                    cleanupLiveEditTemp()
                    Haptics.success()
                    NotificationCenter.default.post(
                        name: .albumContentsChanged, object: nil)
                    toast = "已保存到 APP 内相册，可在相册页导出系统相册"
                    // 让用户看清保存成功再返回
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                        dismiss()
                    }
                }
            } catch {
                await MainActor.run {
                    isSaving = false
                    toast = "保存失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

/// 编辑预览图（缩放/平移状态内部隔离）：捏合/平移每帧只
/// 重绘本视图，不重算整个编辑页（面板/滑杆/玻璃底全跳过）。
/// 放大结束回调父级升采样渲染；双击复位/放大 2.5 倍。
private struct EditZoomableImage: View {
    let image: UIImage
    var onZoomEnded: (Bool) -> Void
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        Image(uiImage: image)
            .resizable().scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scaleEffect(scale)
            .offset(offset)
            .gesture(MagnificationGesture()
                .onChanged { value in
                    scale = min(max(baseScale * value, 1), 6)
                    offset = clamped(offset)
                }
                .onEnded { _ in
                    baseScale = scale
                    if scale <= 1.01 {
                        reset()
                    } else {
                        onZoomEnded(true)
                    }
                })
            .simultaneousGesture(DragGesture(minimumDistance: 8)
                .onChanged { value in
                    guard scale > 1.01 else { return }
                    offset = clamped(CGSize(
                        width: baseOffset.width + value.translation.width,
                        height: baseOffset.height + value.translation.height))
                }
                .onEnded { _ in baseOffset = offset })
            .onTapGesture(count: 2) { toggleZoom() }
    }

    private func clamped(_ proposed: CGSize) -> CGSize {
        let maxX = 220 * max(scale - 1, 0)
        let maxY = 300 * max(scale - 1, 0)
        return CGSize(width: min(max(proposed.width, -maxX), maxX),
                      height: min(max(proposed.height, -maxY), maxY))
    }

    private func toggleZoom() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            if scale > 1.01 {
                scale = 1; offset = .zero
            } else {
                scale = 2.5
            }
        }
        baseScale = scale
        baseOffset = offset
        onZoomEnded(scale > 1.01)
    }

    private func reset() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            scale = 1; offset = .zero
        }
        baseScale = 1; baseOffset = .zero
        onZoomEnded(false)
    }
}

/// 模拟强度行（Equatable：其它参数变化时整行跳过）
private struct EditStrengthRow: View, Equatable {
    @Binding var adj: FilmAdjustments
    var onEditingEnded: () -> Void

    static func == (lhs: EditStrengthRow, rhs: EditStrengthRow) -> Bool {
        lhs.adj.strength == rhs.adj.strength
            && lhs.adj.originalMode == rhs.adj.originalMode
    }

    var body: some View {
        HStack(spacing: 8) {
            Text("模拟强度").font(.footnote)
                .foregroundStyle(Color.appPrimaryText)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 68, alignment: .leading)
            GuardedSlider(value: Binding(
                get: { adj.strength },
                set: { adj.strength = $0
                       if adj.originalMode { adj.originalMode = false } }),
                range: 0...1,
                onEditingChanged: { editing in
                    if !editing { onEditingEnded() }
                })
                .frame(height: 28)
            Text("\(Int((min(max(adj.strength, 0), 1) * 100).rounded()))")
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
                .foregroundStyle(Color.appPrimaryText.opacity(0.75))
                .frame(width: 32, alignment: .trailing)
        }
        .frame(height: 28)
    }
}

/// 紧凑滑杆行：行高 28、标签 footnote、数值 caption2，
/// 标签/数值固定宽度且单行缩放，文字不重叠
private struct EditParamRow: View, Equatable {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String
    var resetValue: Double? = nil
    var onEditingEnded: () -> Void

    static func == (lhs: EditParamRow, rhs: EditParamRow) -> Bool {
        lhs.title == rhs.title
            && lhs.value == rhs.value
            && lhs.range == rhs.range
            && lhs.resetValue == rhs.resetValue
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.footnote)
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: 68, alignment: .leading)
            GuardedSlider(value: $value, range: range,
                          onEditingChanged: { editing in
                              if !editing { onEditingEnded() }
                          })
                .frame(height: 28)
            Text(format(value))
                .font(.caption2.monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(Color.appPrimaryText.opacity(0.75))
                .frame(width: 46, alignment: .trailing)
            if let resetValue {
                Button {
                    value = resetValue
                    Haptics.impact(.light)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(abs(value - resetValue) < 0.01
                                         ? Color.appPrimaryText.opacity(0.35)
                                         : Color.sunset)
                        .frame(width: 28, height: 28)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(abs(value - resetValue) < 0.01)
                .accessibilityLabel("\(title)恢复默认")
            }
        }
        .frame(height: 28)
    }
}

/// 相册图片内存缓存（缩略图 420 / 大图 2600 分开）：网格滚动
/// 单元格回收后回来不再重复解码，大图左右滑回也不再等，
/// 丝滑跟手（Fu 2026-12-27）。key 带修改时间，文件变了不串图；
/// NSCache 内存压力时系统自动回收，不爆内存。
enum AlbumImageCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 220 * 1024 * 1024
        return c
    }()
    /// 进行中的解码（同图同尺寸只解一次）：快速滚动/预取与
    /// 可见格子撞上同一张时共享同一任务，不重复解码抢 CPU
    private static let inflightLock = NSLock()
    private static var inflight: [String: Task<UIImage?, Never>] = [:]

    private static func key(url: URL, maxPixelSize: CGFloat) -> NSString {
        let mtime = (try? url.resourceValues(
            forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(Int(maxPixelSize))|\(Int(mtime))" as NSString
    }

    static func image(url: URL, maxPixelSize: CGFloat) -> UIImage? {
        cache.object(forKey: key(url: url, maxPixelSize: maxPixelSize))
    }

    static func store(_ image: UIImage, url: URL, maxPixelSize: CGFloat) {
        let cost = Int(image.size.width * image.size.height
                       * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key(url: url, maxPixelSize: maxPixelSize),
                        cost: max(cost, 1))
    }

    /// 共享解码入口：缓存命中直返；进行中共享；否则后台解码
    /// 并回填缓存。key 计算（含文件 mtime 查询）也在后台，
    /// 主线程滚动时零文件系统调用。
    static func load(url: URL, maxPixelSize: CGFloat,
                     priority: TaskPriority = .userInitiated) async -> UIImage? {
        await shared(key: "\(url.path)|\(Int(maxPixelSize))",
                     priority: priority) {
            if let cached = image(url: url, maxPixelSize: maxPixelSize) {
                return cached
            }
            let loaded = ExportImageNormalizer.downsampledImage(
                url: url, maxPixelSize: maxPixelSize)
            if let loaded {
                store(loaded, url: url, maxPixelSize: maxPixelSize)
            }
            return loaded
        }
    }

    /// 大图 HDR 解码（与看图页同一路径，预取不把 SDR 版
    /// 写进大图缓存冲掉 gain map）：UIImageReader 保 HDR，
    /// 失败回退 ImageIO 降采样。
    static func loadLarge(url: URL,
                          priority: TaskPriority = .userInitiated) async -> UIImage? {
        await shared(key: "\(url.path)|2600", priority: priority) {
            if let cached = image(url: url, maxPixelSize: 2600) {
                return cached
            }
            var config = UIImageReader.Configuration()
            config.prefersHighDynamicRange = true
            config.preferredThumbnailSize = CGSize(width: 2600, height: 2600)
            config.preparesImagesForDisplay = true
            let reader = UIImageReader(configuration: config)
            var loaded = await reader.image(contentsOf: url)
            if loaded == nil {
                loaded = ExportImageNormalizer.downsampledImage(
                    url: url, maxPixelSize: 2600)
            }
            if let loaded {
                store(loaded, url: url, maxPixelSize: 2600)
            }
            return loaded
        }
    }

    private static func shared(
        key: String, priority: TaskPriority,
        work: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
        inflightLock.lock()
        if let existing = inflight[key] {
            inflightLock.unlock()
            return await existing.value
        }
        let task = Task.detached(priority: priority) { await work() }
        inflight[key] = task
        inflightLock.unlock()
        let result = await task.value
        inflightLock.lock()
        if inflight[key] == task { inflight[key] = nil }
        inflightLock.unlock()
        return result
    }

    /// 后台预取缩略图（utility 串行，不抢可见格子的解码）：
    /// 打开相册先把前几屏备好，滚动时直接命中缓存不闪占位
    static func prefetchThumbnails(urls: [URL]) {
        Task.detached(priority: .utility) {
            for url in urls {
                _ = await load(url: url, maxPixelSize: 360,
                               priority: .utility)
            }
        }
    }

    /// 后台预取大图邻页（utility）：左右滑到时已解好不转圈
    static func prefetchLarge(urls: [URL]) {
        for url in urls {
            Task.detached(priority: .utility) {
                _ = await loadLarge(url: url, priority: .utility)
            }
        }
    }
}

// MARK: - APP 内置相册（拍摄先存这里，查看页才导出系统相册）

/// 点拍摄页相册按钮进入：只显示 APP 内相册（AppAlbum）照片，
/// 不读系统相册。点图先看大图（放大拖动平移、下滑返回），
/// 查看页点「保存到系统相册」才导出；点「编辑」进编辑页，
/// 编辑保存生成新照片回 APP 相册。点「选择」进多选模式，
/// 可全选/取消全选，批量导出到系统相册（逐张复用单张
/// exportToSystem，同名 Live/RAW 配对文件一并导出）。
struct AlbumView: View {
    let cubeCache: [String: CubeLUT]
    let stock: FilmStock
    let adj: FilmAdjustments
    @Environment(\.dismiss) private var dismiss

    @State private var items: [URL] = []
    @State private var isLoading = true
    @State private var editingCapture: CapturedPhoto?
    @State private var viewing: ViewingItem?
    @State private var openingURL: URL?
    @State private var toast: String?
    /// 多选模式（批量导出）：选中集存主图 path，与 items 顺序无关，
    /// 导出时按 items 顺序逐张进行
    @State private var isSelecting = false
    @State private var selectedPaths: Set<String> = []
    @State private var isExportingBatch = false
    /// 批量导出进度（已处理/总数），导出中显示在导出按钮与 toast
    @State private var showDeleteConfirm = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isImporting = false
    @State private var exportDone = 0
    @State private var exportTotal = 0
    /// 网格滚动偏移（顶端约 0，下滑内容时为负）与下拉返回跟随量：
    /// 只在网格位于顶部时下拉才触发返回，网格内正常滚动不误触
    /// 滚动偏移存引用盒子：@State 每帧变化会让整个相册页
    /// 每帧重绘 = 滚动卡顿不跟手；盒子赋值不触发 SwiftUI 刷新，
    /// 下拉手势起手时读当前值即可。
    @State private var scrollBox = AlbumScrollBox()
    /// 长按滑动拖选：格子 frame 表 + 锚点/模式/拖选前选中集
    /// 格子 frame 表存引用盒子：滚动每帧 preference 更新，
    /// @State 赋值会让整个相册页每帧重算 = 滚动卡顿；
    /// 盒子赋值不触发刷新，拖选时读当前值即可
    @State private var cellFrameBox = AlbumCellFrameBox()
    @State private var dragSelecting = false
    @State private var dragAnchorIndex: Int?
    @State private var dragSelectMode = true
    @State private var dragBaseSelection: Set<String> = []
    @State private var albumPullStartOffsetY: CGFloat?
    @State private var albumPullOffset: CGFloat = 0
    @State private var dragTouchStartTime: Date?
    @State private var dragTouchStartLocation: CGPoint?
    @State private var dragTouchCancelled = false
    @State private var suppressTapUntil = Date.distantPast

    private let columns = [GridItem(.flexible(), spacing: 3),
                           GridItem(.flexible(), spacing: 3),
                           GridItem(.flexible(), spacing: 3)]
    private static let imageExtensions: Set<String> =
        ["jpg", "jpeg", "heic", "heif", "png"]

    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()
            VStack(spacing: 12) {
                header
                content
                if isSelecting {
                    selectionBar
                }
                if let toast {
                    Text(toast).font(.footnote).foregroundStyle(Color.appPrimaryText.opacity(0.85))
                        .lineLimit(2).multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }
            }
            .padding(.top, 10).padding(.bottom, 12)
            .offset(y: albumPullOffset * 0.4)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(albumPullDownGesture)
        .appAppearance()
        .buttonStyle(TapPressButtonStyle())
        // 多选模式/选中数切换平滑过渡，不生硬跳变
        .animation(.tapSelect, value: isSelecting)
        .animation(.tapSelect, value: selectedPaths.count)
        .task { await load() }
        .fullScreenCover(item: $editingCapture) { capture in
            EditView(capture: capture, cubeCache: cubeCache, stock: stock, adj: adj)
        }
        .fullScreenCover(item: $viewing) { item in
            // 大图可左右滑切换全部照片，从点开的那张开始；
            // 编辑作用于当前滑到的那张
            PhotoViewerView(urls: items,
                            initialIndex: items.firstIndex(of: item.url) ?? 0) { url in
                // 先关看图页，再进编辑页，避免两个全屏呈现冲突
                viewing = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    open(url)
                }
            }
        }
        .onChange(of: pickerItems) { _, items in
            if !items.isEmpty { importPicked(items) }
        }
        // 删除确认挂根视图（非底栏/网格内）：系统 action sheet
        // 从安全区底部完整升起，不被多选底栏/网格裁切或压住
        .confirmationDialog(
            "删除所选 \(selectedPaths.count) 张照片？",
            isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除（含 Live/RAW 配对）", role: .destructive) {
                deleteSelected()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删 APP 相册里的副本，系统相册不受影响")
        }
        .onChange(of: viewing?.id) { _, newID in
            if newID == nil { Task { await load() } }
        }
        .onChange(of: editingCapture?.id) { _, newID in
            // 编辑保存返回后刷新网格，新照片出现在最前面
            if newID == nil { Task { await load() } }
        }
    }

    /// 顶栏固定 38 高：普通模式关闭+标题+「选择」；多选模式
    /// 取消+已选数+「全选/取消全选」，切换模式顶栏不跳动。
    /// 批量导出进行中所有顶栏按钮禁用，避免中途改选/退出。
    private var header: some View {
        HStack(spacing: 12) {
            if isSelecting {
                Button {
                    exitSelection()
                } label: {
                    Text("取消").font(.footnote.bold()).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                        .frame(width: 64, height: 38)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(isExportingBatch)
                .accessibilityLabel("取消多选")
                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedPaths.isEmpty
                         ? "选择照片" : "已选 \(selectedPaths.count) 张")
                        .font(.headline).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                    Text("含 Live/RAW 配对文件一并导出")
                        .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer()
                Button {
                    toggleSelectAll()
                } label: {
                    Text(allSelected ? "取消全选" : "全选")
                        .font(.footnote.bold()).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                        .frame(width: 76, height: 38)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(isExportingBatch || items.isEmpty)
                .accessibilityLabel(allSelected ? "取消全选" : "全选")
            } else {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(Color.appPrimaryText)
                        .frame(width: 38, height: 38)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .accessibilityLabel("关闭相册")
                VStack(alignment: .leading, spacing: 2) {
                    Text("APP 相册").font(.headline).foregroundStyle(Color.appPrimaryText)
                    Text("照片先存这里，点大图可保存到系统相册或编辑")
                        .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer()
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 20,
                             matching: .images) {
                    Group {
                        if isImporting {
                            ProgressView().tint(Color.appPrimaryText)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Color.appPrimaryText)
                        }
                    }
                    .frame(width: 38, height: 38)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(isImporting)
                .accessibilityLabel("导入系统照片到 APP 相册加滤镜")
                Button {
                    isSelecting = true
                    toast = nil
                } label: {
                    Text("选择").font(.footnote.bold()).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                        .frame(width: 64, height: 38)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(isLoading || items.isEmpty)
                .opacity(isLoading || items.isEmpty ? 0.4 : 1)
                .accessibilityLabel("选择多张照片批量导出或删除")
            }
        }
        .frame(height: 38)
        .padding(.horizontal, 16)
    }

    /// 多选底栏：导出到系统相册（黄色胶囊，导出中显示进度），
    /// 未选任何照片时禁用置灰
    private var selectionBar: some View {
        HStack(spacing: 10) {
        Button(role: .destructive) {
            showDeleteConfirm = true
        } label: {
            Label("删除", systemImage: "trash")
                .font(.headline).foregroundStyle(.red)
                .frame(width: 104, height: 50)
                .liquidGlass(cornerRadius: 999, interactive: true)
        }
        .disabled(isExportingBatch || selectedPaths.isEmpty)
        .opacity(selectedPaths.isEmpty ? 0.4 : 1)
        .accessibilityLabel("删除所选照片")
        Button {
            exportSelectedToSystem()
        } label: {
            Group {
                if isExportingBatch {
                    HStack(spacing: 8) {
                        ProgressView().tint(.black)
                        Text("正在导出 \(exportDone)/\(exportTotal)…")
                            .font(.headline).foregroundStyle(.black)
                            .lineLimit(1)
                    }
                } else {
                    Label(selectedPaths.isEmpty
                          ? "导出到系统相册"
                          : "导出到系统相册（\(selectedPaths.count) 张）",
                          systemImage: "square.and.arrow.down")
                        .font(.headline).foregroundStyle(.black)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
        }
        .disabled(isExportingBatch || selectedPaths.isEmpty)
        .opacity(selectedPaths.isEmpty && !isExportingBatch ? 0.4 : 1)
        .accessibilityLabel("导出所选照片到系统相册")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .padding(.horizontal, 10)
    }

    private var allSelected: Bool {
        !items.isEmpty && selectedPaths.count >= items.count
    }

    private func toggleSelectAll() {
        if allSelected {
            selectedPaths.removeAll()
        } else {
            selectedPaths = Set(items.map(\.path))
        }
        Haptics.impact(.light)
    }

    private func exitSelection() {
        isSelecting = false
        selectedPaths.removeAll()
    }

    private func toggleSelection(_ url: URL) {
        if selectedPaths.contains(url.path) {
            selectedPaths.remove(url.path)
        } else {
            selectedPaths.insert(url.path)
        }
        Haptics.impact(.light)
    }

    /// 批量导出：按相册顺序逐张复用单张 exportToSystem（同名
    /// .MOV 作为 Live 配对、.DNG 作为 RAW 独立资产已由它一并
    /// 导出），逐张更新进度；全部成功退出多选，部分失败只保留
    /// 失败项选中留在多选模式可重试，toast 报清成功/失败数。
    /// @MainActor：toast/exportDone/selectedPaths 全在主线程
    /// 更新；Task 继承主 actor，await 导出挂起不阻塞 UI，
    /// 每张完成回主线程更新进度（续批二十）。
    @MainActor
    private func exportSelectedToSystem() {
        guard !isExportingBatch else { return }
        let targets = items.filter { selectedPaths.contains($0.path) }
        guard !targets.isEmpty else { return }
        isExportingBatch = true
        exportDone = 0
        exportTotal = targets.count
        toast = "正在导出 0/\(targets.count)…"
        Task {
            var failedPaths: Set<String> = []
            var lastError: String?
            for url in targets {
                do {
                    try await PhotoSaver.AppAlbum.exportToSystem(url: url)
                } catch {
                    failedPaths.insert(url.path)
                    lastError = error.localizedDescription
                }
                exportDone += 1
                toast = "正在导出 \(exportDone)/\(exportTotal)…"
            }
            isExportingBatch = false
            let succeeded = targets.count - failedPaths.count
            if failedPaths.isEmpty {
                Haptics.success()
                toast = "已导出 \(succeeded) 张到系统相册"
                exitSelection()
            } else {
                selectedPaths = failedPaths
                toast = succeeded > 0
                    ? "已导出 \(succeeded) 张，\(failedPaths.count) 张失败，可重试"
                    : "导出失败：\(lastError ?? "请重试")"
            }
        }
    }

    @ViewBuilder private var content: some View {
        if isLoading {
            Spacer()
            ProgressView().tint(Color.appPrimaryText)
            Spacer()
        } else if items.isEmpty {
            Spacer()
            VStack(spacing: 14) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(Color.appPrimaryText.opacity(0.8))
                Text("APP 相册还没有照片，拍一张会先存到这里")
                    .font(.subheadline).foregroundStyle(Color.appPrimaryText.opacity(0.85))
                    .multilineTextAlignment(.center)
            }
            .padding(28)
            Spacer()
        } else {
            ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(items, id: \.path) { url in
                        AlbumThumbnailView(
                            url: url,
                            isOpening: openingURL == url,
                            isSelecting: isSelecting,
                            isSelected: selectedPaths.contains(url.path))
                            .equatable()
                            .onTapGesture {
                                guard Date() >= suppressTapUntil else { return }
                                if isSelecting {
                                    // 导出中不改选，避免进度与选中集对不上
                                    guard !isExportingBatch else { return }
                                    toggleSelection(url)
                                } else {
                                    viewing = ViewingItem(url: url)
                                }
                            }
                            .accessibilityLabel(isSelecting
                                ? (selectedPaths.contains(url.path)
                                   ? "已选照片，点按取消选择" : "照片，点按选择")
                                : "照片，点按查看大图")
                            .accessibilityAddTraits(
                                isSelecting && selectedPaths.contains(url.path)
                                ? [.isButton, .isSelected] : .isButton)
                            .id(url.path)
                            .background(GeometryReader { geo in
                                Color.clear.preference(
                                    key: AlbumCellFrameKey.self,
                                    value: [url.path: geo.frame(
                                        in: .named("albumGrid"))])
                            })
                    }
                }
                .padding(.horizontal, 3)
                .coordinateSpace(name: "albumGrid")
                .simultaneousGesture(dragSelectGesture(proxy: proxy))
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: AlbumScrollOffsetKey.self,
                            value: geo.frame(in: .named("albumScroll")).minY)
                    })
            }
            .coordinateSpace(name: "albumScroll")
            .onPreferenceChange(AlbumScrollOffsetKey.self) { value in
                scrollBox.offsetY = value
            }
            .onPreferenceChange(AlbumCellFrameKey.self) { cellFrameBox.frames = $0 }
            .scrollDisabled(dragSelecting)
            }
            // 网格下方空白区也属 ScrollView 区域，下拉手势可达
            .background(Color.black)
            .contentShape(Rectangle())
        }
    }
    /// 滑动拖选（系统相册式，续批三十八重写）：普通模式
    /// 长按 0.35s 定锚点再滑动整段选/取消；已在多选模式
    /// 直接滑动连选（移动超 12pt 即开始）。旧版
    /// LongPress sequenced Drag 挂 ScrollView .gesture，
    /// 被滚动手势吞掉从不生效；现 simultaneous 挂网格、
    /// 手工状态机判定长按/滚动/拖选，拖选中锁滚动，
    /// 近边缘自动滚动，松手抑制同触摸 tap。
    private func dragSelectGesture(proxy: ScrollViewProxy) -> some Gesture {
        DragGesture(minimumDistance: 0,
                    coordinateSpace: .named("albumGrid"))
            .onChanged { value in
                guard !isExportingBatch else { return }
                if dragTouchStartTime == nil {
                    dragTouchStartTime = Date()
                    dragTouchStartLocation = value.startLocation
                    dragTouchCancelled = false
                }
                let start = dragTouchStartLocation ?? value.startLocation
                let moved = hypot(value.location.x - start.x,
                                  value.location.y - start.y)
                if !dragSelecting {
                    guard !dragTouchCancelled else { return }
                    if isSelecting {
                        // 多选模式：滑动即拖选，不必再长按
                        if moved > 12 {
                            beginDragSelection(at: start)
                        }
                    } else if moved > 24 {
                        // 还没长按够就大动 = 滚动，本次触摸放弃
                        dragTouchCancelled = true
                        return
                    } else if let t = dragTouchStartTime,
                              Date().timeIntervalSince(t) >= 0.35 {
                        beginDragSelection(at: start)
                    } else {
                        return
                    }
                    guard dragSelecting else { return }
                }
                if let index = indexAt(value.location) {
                    applyDragSelection(to: index)
                }
                autoScrollIfNeeded(location: value.location, proxy: proxy)
            }
            .onEnded { _ in
                if dragSelecting {
                    suppressTapUntil = Date().addingTimeInterval(0.35)
                }
                dragSelecting = false
                dragAnchorIndex = nil
                dragTouchStartTime = nil
                dragTouchStartLocation = nil
                dragTouchCancelled = false
            }
    }

    private func beginDragSelection(at point: CGPoint) {
        guard let index = indexAt(point) else {
            dragTouchCancelled = true
            return
        }
        dragSelecting = true
        isSelecting = true
        dragAnchorIndex = index
        dragSelectMode = !selectedPaths.contains(items[index].path)
        dragBaseSelection = selectedPaths
        applyDragSelection(to: index)
        Haptics.impact(.medium)
    }

    private func indexAt(_ point: CGPoint) -> Int? {
        // frame 表在网格坐标系；找不到精确格子时取最近中心
        if let hit = cellFrameBox.frames.first(where: { $0.value.contains(point) }),
           let index = items.firstIndex(where: { $0.path == hit.key }) {
            return index
        }
        var best: (Int, CGFloat)?
        for (path, frame) in cellFrameBox.frames {
            guard let index = items.firstIndex(where: { $0.path == path })
            else { continue }
            let dx = frame.midX - point.x, dy = frame.midY - point.y
            let dist = dx * dx + dy * dy
            if best == nil || dist < best!.1 { best = (index, dist) }
        }
        return best?.0
    }

    private func applyDragSelection(to index: Int) {
        guard let anchor = dragAnchorIndex else { return }
        let range = min(anchor, index)...max(anchor, index)
        var next = dragBaseSelection
        for i in range where items.indices.contains(i) {
            if dragSelectMode { next.insert(items[i].path) }
            else { next.remove(items[i].path) }
        }
        if next != selectedPaths {
            selectedPaths = next
            Haptics.impact(.light)
        }
    }

    private func autoScrollIfNeeded(location: CGPoint,
                                    proxy: ScrollViewProxy) {
        // 近上下边缘滚到当前拖选端点行，拖选可跨屏
        guard let index = indexAt(location),
              items.indices.contains(index) else { return }
        let frames = cellFrameBox.frames.values
        guard let minY = frames.map(\.minY).min(),
              let maxY = frames.map(\.maxY).max() else { return }
        if location.y < minY + 70 {
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(items[index].path, anchor: .top)
            }
        } else if location.y > maxY - 70 {
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(items[index].path, anchor: .bottom)
            }
        }
    }

    /// 空白处/网格顶部下拉返回拍摄：与网格滚动同时识别
    /// （simultaneousGesture），但只认「起手时网格已在顶部」
    /// 的竖直下拉——网格中段往回滚起手偏移为负，不触发；
    /// 多选/批量导出中禁用，避免误退出丢选中。下拉时内容
    /// 跟随下移（albumPullOffset），松手过阈值返回、否则弹回。
    private var albumPullDownGesture: some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { value in
                guard !isSelecting, !isExportingBatch, !dragSelecting else { return }
                if albumPullStartOffsetY == nil {
                    albumPullStartOffsetY = scrollBox.offsetY
                }
                guard let start = albumPullStartOffsetY, start >= -6,
                      value.translation.height > 0,
                      abs(value.translation.height)
                        > abs(value.translation.width) else {
                    albumPullOffset = 0
                    return
                }
                albumPullOffset = min(value.translation.height, 160)
            }
            .onEnded { value in
                let start = albumPullStartOffsetY
                albumPullStartOffsetY = nil
                withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
                    albumPullOffset = 0
                }
                guard !isSelecting, !isExportingBatch, !dragSelecting,
                      let start, start >= -6,
                      abs(value.translation.height)
                        > abs(value.translation.width),
                      value.translation.height > 100
                        || value.predictedEndTranslation.height > 180
                else { return }
                dismiss()
            }
    }

    private func deleteSelected() {
        let targets = items.filter { selectedPaths.contains($0.path) }
        guard !targets.isEmpty else { return }
        let deleted = PhotoSaver.AppAlbum.delete(urls: targets)
        NotificationCenter.default.post(
            name: .albumContentsChanged, object: nil)
        exitSelection()
        toast = "已删除 \(deleted) 张"
        Haptics.success()
        Task { await load() }
    }

    /// 导入系统照片：原数据落盘保 EXIF/HDR，导入后点图编辑加滤镜
    private func importPicked(_ picked: [PhotosPickerItem]) {
        isImporting = true
        toast = "正在导入…"
        Task {
            var ok = 0
            for item in picked {
                if let data = try? await item.loadTransferable(type: Data.self),
                   (try? PhotoSaver.AppAlbum.importData(data)) != nil {
                    ok += 1
                }
            }
            pickerItems = []
            isImporting = false
            toast = ok > 0 ? "已导入 \(ok) 张，点图可编辑加滤镜" : "导入失败，请重试"
            if ok > 0 {
                Haptics.success()
                NotificationCenter.default.post(
                    name: .albumContentsChanged, object: nil)
            }
            await load()
        }
    }

    private func load() async {
        let fetched: [URL] = await Task.detached(priority: .userInitiated) {
            // 修改时间每文件只查一次（旧版排序比较器里反复查，
            // n 张图 O(n log n) 次文件系统调用）
            PhotoSaver.AppAlbum.listItems()
                .filter { Self.imageExtensions.contains($0.pathExtension.lowercased()) }
                .map { url in
                    (url: url,
                     date: (try? url.resourceValues(
                        forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate ?? .distantPast)
                }
                .sorted { $0.date > $1.date }
                .map(\.url)
        }.value
        // 列表没变不赋值：从看图/编辑返回时免整页重算
        if fetched != items { items = fetched }
        if isLoading { isLoading = false }
        // 刷新后清掉已不存在的选中项；相册空了自动退出多选
        let fetchedPaths = Set(fetched.map(\.path))
        if !selectedPaths.isSubset(of: fetchedPaths) {
            selectedPaths.formIntersection(fetchedPaths)
        }
        if fetched.isEmpty { exitSelection() }
        // 预取前几屏缩略图，滚动直接命中缓存
        AlbumImageCache.prefetchThumbnails(urls: Array(fetched.prefix(36)))
    }

    /// 点「编辑」：读 APP 相册原图（同名 RAW/Live 伴随文件一并带上）
    /// 进编辑页。Live 先复制到临时文件，避免编辑保存时原伴随文件被移走。
    private func open(_ url: URL) {
        guard openingURL == nil else { return }
        openingURL = url
        toast = nil
        Task.detached(priority: .userInitiated) {
            let data = try? Data(contentsOf: url)
            let base = url.deletingPathExtension()
            let rawURL = base.appendingPathExtension("DNG")
            let rawData = try? Data(contentsOf: rawURL)
            var liveCopy: URL?
            let liveURL = base.appendingPathExtension("MOV")
            if FileManager.default.fileExists(atPath: liveURL.path) {
                let copy = FileManager.default.temporaryDirectory
                    .appendingPathComponent("live-edit-\(UUID().uuidString).MOV")
                if (try? FileManager.default.copyItem(at: liveURL, to: copy)) != nil {
                    liveCopy = copy
                }
            }
            await MainActor.run {
                openingURL = nil
                guard let data,
                      let ci = CIImage(data: data,
                                       options: [.applyOrientationProperty: true]) else {
                    // 读图失败：live-edit- 临时副本即刻清理，
                    // 不等 clearCache（P0 临时文件泄漏）
                    if let liveCopy {
                        try? FileManager.default.removeItem(at: liveCopy)
                    }
                    toast = "这张照片无法读取，请重试"
                    return
                }
                let isRaw = rawData != nil
                    || (data.count > 4 && (data[0] == 0x49 && data[1] == 0x49
                                           || data[0] == 0x4D && data[1] == 0x4D))
                let albumMetadata =
                    PhotoSaver.imageProperties(from: data) ?? [:]
                editingCapture = CapturedPhoto(
                    orientedImage: ci,
                    rawData: rawData,
                    liveURL: liveCopy,
                    size: ci.extent.size,
                    isRAW: isRaw,
                    // 原图 EXIF GPS 读回，编辑保存时写回新成片
                    location: PhotoSaver.gpsLocation(from: data),
                    // 原图相机/镜头参数读回，编辑保存不丢
                    metadata: albumMetadata,
                    originalData: data,
                    originalDataIsDisplayReady: true,
                    // Live 配对标识从原图 MakerApple 17 读回，
                    // 编辑保存写回静图与配对视频保持一致
                    focusPoint: DepthSidecar.load(forAlbumURL: url)?
                        .focusPoint,
                    liveContentIdentifier: PhotoSaver.liveIdentifier(
                        fromMetadata: albumMetadata),
                    depthImage: DepthSidecar.load(forAlbumURL: url)?
                        .depthImage,
                    matteImage: DepthSidecar.load(forAlbumURL: url)?
                        .matteImage,
                    apertureValue: DepthSidecar.load(forAlbumURL: url)?
                        .aperture ?? 16,
                    sidecarOriginalData: DepthSidecar.load(
                        forAlbumURL: url)?.originalData)
            }
        }
    }
}

/// 相册网格缩略图：ImageIO 降采样异步加载；RAW/Live 伴随文件角标；
/// 多选模式右上角选择圈（选中落日橙黄填充对勾+描边，未选玻璃空圈）
private struct AlbumThumbnailView: View, Equatable {
    let url: URL
    var isOpening: Bool = false
    var isSelecting: Bool = false
    var isSelected: Bool = false

    /// 输入没变的格子整棵跳过：下拉跟随/选中数变化时
    /// 不再重建全部可见格子（内部图片状态照常更新）
    static func == (lhs: AlbumThumbnailView,
                    rhs: AlbumThumbnailView) -> Bool {
        lhs.url == rhs.url
            && lhs.isOpening == rhs.isOpening
            && lhs.isSelecting == rhs.isSelecting
            && lhs.isSelected == rhs.isSelected
    }
    @State private var image: UIImage?
    /// RAW/Live 角标只查一次文件系统（body 每帧查 = 滚动卡顿）
    @State private var hasRaw = false
    @State private var hasLive = false

    var body: some View {
        Rectangle().fill(Color.appFill.opacity(0.08))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable().scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(Color.appPrimaryText.opacity(0.35))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if hasRaw || hasLive {
                    Text(hasRaw && hasLive ? "RAW · LIVE" : hasRaw ? "RAW" : "LIVE")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        // 角标用实色底不用玻璃：每格一块 backdrop
                        // 模糊是网格滚动掉帧大户，实色视觉几乎无差
                        .background(.black.opacity(0.45), in: Capsule())
                        .padding(5)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isSelecting {
                    ZStack {
                        if isSelected {
                            Circle().fill(Color.sunset)
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.black)
                        } else {
                            Circle().strokeBorder(Color.appPrimaryText.opacity(0.9),
                                                  lineWidth: 1.5)
                                .background(Circle().fill(.black.opacity(0.25)))
                        }
                    }
                    .frame(width: 24, height: 24)
                    .padding(6)
                }
            }
            .overlay {
                if isSelecting && isSelected {
                    Rectangle()
                        .strokeBorder(Color.sunset, lineWidth: 3)
                }
            }
            .overlay {
                if isOpening {
                    ZStack {
                        Color.black.opacity(0.45)
                        ProgressView().tint(Color.appPrimaryText)
                    }
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: url.path) {
                let target = url
                // 解码走共享缓存（去重+后台 key 查询），角标
                // 文件检查也放后台：主线程滚动零文件系统调用；
                // 取消（格子回收换图）后旧结果不写回防串图
                async let loaded = AlbumImageCache.load(
                    url: target, maxPixelSize: 360)
                let badges = await Task.detached(priority: .utility) {
                    let base = target.deletingPathExtension()
                    return (raw: FileManager.default.fileExists(
                                atPath: base.appendingPathExtension("DNG").path),
                            live: FileManager.default.fileExists(
                                atPath: base.appendingPathExtension("MOV").path))
                }.value
                let img = await loaded
                guard !Task.isCancelled else { return }
                if image !== img { image = img }
                if hasRaw != badges.raw { hasRaw = badges.raw }
                if hasLive != badges.live { hasLive = badges.live }
            }
    }
}

/// 相册看图项（URL 包一层供 fullScreenCover）
private struct ViewingItem: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// 滚动偏移引用盒子（赋值不触发 SwiftUI 刷新，见 AlbumView）
private final class AlbumScrollBox {
    var offsetY: CGFloat = 0
}

/// 格子 frame 表引用盒子（赋值不触发 SwiftUI 刷新，见 AlbumView）
private final class AlbumCellFrameBox {
    var frames: [String: CGRect] = [:]
}

/// 相册网格滚动偏移上报（下拉返回判断是否位于顶部）
private struct AlbumScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct AlbumCellFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect],
                       nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 相册大图预览：左右滑切换全部照片（TabView 分页，从点开的那张
/// 开始，顶部显示张数）；捏合/双击放大，放大后拖动平移看其他
/// 区域且锁定分页不误切页，缩回 1 倍恢复左右滑；未放大时下滑
/// 关闭返回；「保存到系统相册」/「编辑」作用于当前滑到的那张。
private struct PhotoViewerView: View {
    let urls: [URL]
    var onEdit: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int
    @State private var currentID: String?
    /// 当前正放大（>1 倍）的页下标：非 nil 时锁定 TabView 分页，
    /// 放大平移绝不误切到下一张
    @State private var zoomedIndex: Int?
    /// 未放大下滑关闭的跟随位移（当前页上报，驱动背景变淡/控件淡出）
    @State private var dismissOffset: CGFloat = 0
    @State private var isExporting = false
    @State private var showDeleteConfirm = false
    @State private var toast: String?
    /// 上滑信息卡（仿系统相册）：滤镜名 + 拍摄参数，快速对比
    @State private var showInfo = false
    @State private var info: PhotoInfo?

    init(urls: [URL], initialIndex: Int, onEdit: @escaping (URL) -> Void) {
        self.urls = urls
        self.onEdit = onEdit
        let start = urls.isEmpty ? 0
            : min(max(initialIndex, 0), urls.count - 1)
        _currentIndex = State(initialValue: start)
        _currentID = State(initialValue: urls.indices.contains(start)
                           ? urls[start].path : nil)
    }

    private var currentURL: URL? {
        urls.indices.contains(currentIndex) ? urls[currentIndex] : urls.first
    }

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(dismissOffset / 420, 0.45))
                .ignoresSafeArea()
            // 原生横向分页 ScrollView：旧 TabView 分页被单页
            // DragGesture/全屏 chrome 抢手势，真机左右滑不动。
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(urls.enumerated()), id: \.element.path) { index, url in
                        PhotoViewerPage(
                            url: url,
                            isCurrent: index == currentIndex,
                            onZoomChanged: { zoomed in
                                // 只在真变化时赋值，避免捏合每帧
                                // 让整个看图页重算
                                if zoomed, zoomedIndex != index {
                                    zoomedIndex = index
                                } else if !zoomed, zoomedIndex == index {
                                    zoomedIndex = nil
                                }
                            },
                            onDismissOffsetChanged: { offset in
                                // 父级只驱动背景/控件淡出，2pt
                                // 量化发布足够（图片跟随在页内）
                                if index == currentIndex,
                                   abs(offset - dismissOffset) >= 2
                                    || offset == 0 {
                                    dismissOffset = offset
                                }
                            },
                            onDismiss: { dismiss() },
                            onSwipeUp: {
                                if index == currentIndex { openInfo() }
                            })
                            .equatable()
                            .containerRelativeFrame(.horizontal)
                            .id(url.path)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $currentID)
            .scrollDisabled(zoomedIndex != nil)
            .onChange(of: currentID) { _, id in
                if let id, let index = urls.firstIndex(where: { $0.path == id }) {
                    currentIndex = index
                }
            }
            // 层级审计：分页图 0、chrome（顶/底钮）2、信息卡 3；
            // 删除确认挂下方根视图走系统呈现，恒在最上完整可见
            chrome.zIndex(2)
            if showInfo {
                infoOverlay.zIndex(3)
            }
        }
        .confirmationDialog("删除这张照片？",
                            isPresented: $showDeleteConfirm,
                            titleVisibility: .visible) {
            Button("删除（含 Live/RAW 配对）", role: .destructive) {
                if let currentURL {
                    PhotoSaver.AppAlbum.delete(urls: [currentURL])
                    NotificationCenter.default.post(
                        name: .albumContentsChanged, object: nil)
                }
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删 APP 相册里的副本，系统相册不受影响")
        }
        .task(id: currentIndex) {
            // 预取左右各两张大图（HDR 同路径），滑到不转圈
            let neighbors = [currentIndex - 2, currentIndex - 1,
                             currentIndex + 1, currentIndex + 2]
                .filter { urls.indices.contains($0) }
                .map { urls[$0] }
            AlbumImageCache.prefetchLarge(urls: neighbors)
        }
        .onChange(of: currentIndex) { _, _ in
            toast = nil
            dismissOffset = 0
            // 信息卡开着左右滑：跟随当前张刷新，快速对比滤镜
            if showInfo { loadInfo() }
        }
        .animation(.tapSelect, value: showInfo)
        .appAppearance()
        .buttonStyle(TapPressButtonStyle())
    }

    private func openInfo() {
        loadInfo()
        showInfo = true
        Haptics.impact(.light)
    }

    private func loadInfo() {
        guard let url = currentURL else { return }
        info = nil
        Task { @MainActor in
            let loaded = await PhotoInfo.load(url: url)
            // 滑太快时只认当前张的结果
            if currentURL == url { info = loaded }
        }
    }

    private var infoFilterLabel: String {
        guard let info else { return "读取信息…" }
        return info.filterName
            ?? (info.isVideo ? "视频（原始录制）"
                             : "滤镜未记录（旧照片）")
    }

    /// 信息卡（统一版式，照片/Live/视频同一套行序，左右滑
    /// 对比时不跳版）：滤镜名置顶 + 类型徽标行（LIVE/RAW/
    /// HDR/视频），下方固定行 类型/文件/尺寸/时间/参数/设备/
    /// 位置/动态，缺项写「未记录」占位；下滑或点关闭收起。
    private var infoOverlay: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    // 加载中不误报「滤镜未记录」；原生照片的
                    // 「原生」判定在 PhotoInfo.fillPhoto（9/10）
                    Label(infoFilterLabel,
                          systemImage: "camera.filters")
                        .font(.headline).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        showInfo = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color.appPrimaryText)
                            .frame(width: 32, height: 32)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                            // 热区扩到 44 全圆：旧版只有 × 字形
                            // 可点，点圆圈边缘无反应（item 2）
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("关闭信息")
                }
                if let info {
                    // 类型徽标行：Live 必有 LIVE 徽标（与大图左上
                    // 角标一致），RAW/HDR/视频同理
                    HStack(spacing: 6) {
                        if info.hasLive {
                            infoBadge("LIVE", icon: "livephoto")
                        }
                        if info.isVideo {
                            infoBadge("视频", icon: "video.fill")
                        }
                        if info.hasRaw {
                            infoBadge("RAW", icon: "doc.on.doc")
                        }
                        if info.hasHDR {
                            infoBadge("HDR", icon: "sun.max.fill")
                        }
                        if !info.hasLive && !info.isVideo
                            && !info.hasRaw && !info.hasHDR {
                            infoBadge("照片", icon: "photo")
                        }
                        Spacer(minLength: 0)
                    }
                    infoRow("类型", info.kindText)
                    infoRow("文件", info.fileName)
                    infoRow("尺寸", info.sizeText)
                    infoRow("时间", info.dateText ?? "未记录")
                    infoRow("参数", info.paramsText ?? "未记录")
                    infoRow("设备", info.deviceText ?? "未记录")
                    infoRow("位置", info.gpsText ?? "未记录")
                    infoRow("动态", info.movieText ?? "无（静态照片）")
                } else {
                    ProgressView().tint(Color.appPrimaryText)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(18)
            .liquidGlass(cornerRadius: 28)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .contentShape(RoundedRectangle(cornerRadius: 28,
                                           style: .continuous))
            // simultaneous：卡片下滑关闭手势不抢 X 单点
            // （旧版 .gesture 挂整卡，X 点按被拖动手势吞）
            .simultaneousGesture(
                DragGesture(minimumDistance: 24).onEnded { value in
                if value.translation.height > 50 { showInfo = false }
            })
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func infoBadge(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption2.bold())
            .foregroundStyle(Color.appPrimaryText)
            .padding(.horizontal, 9).padding(.vertical, 5)
            // 信息卡本身已是玻璃，徽标用实色底免嵌套 backdrop 模糊
            .liquidGlass(cornerRadius: 999)
            .accessibilityLabel(title)
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.footnote).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                .frame(width: 36, alignment: .leading)
            Text(value)
                .font(.footnote).foregroundStyle(Color.appPrimaryText.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var chrome: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color.appPrimaryText)
                        .frame(width: 40, height: 40)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                        // 热区 44 全圆（旧版仅字形可点，单点
                        // 圆圈边缘落到图片手势上无反应）
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .accessibilityLabel("返回相册")
                Spacer()
                Button {
                    if showInfo { showInfo = false } else { openInfo() }
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                        .frame(width: 40, height: 40)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                        // 热区 44 全圆（旧版仅字形可点，单点
                        // 圆圈边缘落到图片手势上无反应）
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .accessibilityLabel("照片信息（也可上滑打开）")
                Button(role: .destructive) {
                    // 先收信息卡再弹确认，弹窗不与面板叠压
                    showInfo = false
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.red)
                        .frame(width: 40, height: 40)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                        // 热区 44 全圆（旧版仅字形可点，单点
                        // 圆圈边缘落到图片手势上无反应）
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .disabled(currentURL == nil)
                .accessibilityLabel("删除这张照片")
                if urls.count > 1 {
                    Text("\(currentIndex + 1) / \(urls.count)")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .liquidGlass(cornerRadius: 999)
                        .allowsHitTesting(false)
                        .accessibilityLabel("第 \(currentIndex + 1) 张，共 \(urls.count) 张")
                }
            }
            Spacer()
            if let toast {
                Text(toast)
                    .font(.footnote).foregroundStyle(Color.appPrimaryText)
                    .lineLimit(2).multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .liquidGlass(cornerRadius: 999)
                    .allowsHitTesting(false)
                    .padding(.bottom, 10)
            }
            HStack {
                Button {
                    exportToSystem()
                } label: {
                    Group {
                        if isExporting {
                            ProgressView().tint(Color.appPrimaryText)
                        } else {
                            Label("保存", systemImage: "square.and.arrow.down")
                                .font(.headline).foregroundStyle(Color.appPrimaryText)
                                .lineLimit(1).minimumScaleFactor(0.8).fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.horizontal, 22).padding(.vertical, 13)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                    .contentShape(Capsule())
                }
                .disabled(isExporting || currentURL == nil)
                .accessibilityLabel("保存")
                Spacer()
                Button {
                    if let currentURL { onEdit(currentURL) }
                } label: {
                    Label("编辑", systemImage: "slider.horizontal.3")
                        .font(.headline).foregroundStyle(.black)
                        .padding(.horizontal, 30).padding(.vertical, 13)
                        .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                        .contentShape(Capsule())
                }
                .disabled(currentURL == nil)
                .accessibilityLabel("编辑这张照片")
            }
            .opacity(dismissOffset > 8 ? 0.25 : 1)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    /// 导出当前滑到的那张（同名 Live/RAW 配对由 exportToSystem 一并处理）
    private func exportToSystem() {
        guard !isExporting, let target = currentURL else { return }
        isExporting = true
        toast = nil
        Task {
            do {
                try await PhotoSaver.AppAlbum.exportToSystem(url: target)
                isExporting = false
                Haptics.success()
                toast = "已保存到系统相册"
            } catch {
                isExporting = false
                toast = "导出失败：\(error.localizedDescription)"
            }
        }
    }
}

/// 大图单页：捏合/双击放大、放大平移（带边界）、未放大下滑关闭。
/// 拖动手势与 TabView 分页同时识别（simultaneousGesture）：横滑
/// 交给分页切图，本页只处理竖直下滑与放大后的平移；放大状态经
/// onZoomChanged 上报父级锁定分页。滑走后自动复位缩放。
private struct PhotoViewerPage: View, Equatable {
    let url: URL
    var isCurrent: Bool

    /// 只比 url/当前页：父级 dismissOffset/信息卡等状态变化
    /// 不再重建全部邻页（页内缩放/图片状态照常更新）
    static func == (lhs: PhotoViewerPage, rhs: PhotoViewerPage) -> Bool {
        lhs.url == rhs.url && lhs.isCurrent == rhs.isCurrent
    }
    var onZoomChanged: (Bool) -> Void
    var onDismissOffsetChanged: (CGFloat) -> Void
    var onDismiss: () -> Void
    /// 未放大上滑 = 打开信息卡（仿系统相册）
    var onSwipeUp: () -> Void = {}
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    /// 未放大下滑关闭的跟随位移
    @State private var dismissOffset: CGFloat = 0
    @State private var loadFailed = false
    /// 本次拖动已触发上滑信息卡，防重复触发
    @State private var swipeUpTriggered = false
    /// Live 长按播放：配对 .MOV 播放器，按住播松开停回静图
    @State private var livePlayer: AVPlayer?
    @State private var livePlaying = false
    /// Live 配对路径只查一次（旧版 computed 每帧 body 都查
    /// 文件系统，捏合/平移时每帧一次 syscall）
    @State private var liveURL: URL?
    /// 已上报的放大态：只在跨过 1 倍阈值时回调父级
    @State private var reportedZoomed = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear
                // 静图恒在层级里（Live 播放时只被 player 盖住）：
                // 旧版播放时把 Image 换成 VideoPlayer，长按手势
                // 挂在 Image 上随之下树被取消、onEnded 不触发，
                // 松手/播完都停在视频帧，下滑/分页手势一并丢失。
                if let image {
                    // HDR EDR 显示（Fu：大图要像视频一样亮）：
                    // loadImage 用 UIImageReader 保 gain map 解码，
                    // 这里 allowedDynamicRange(.high) 放行 EDR
                    // headroom；SDR 图无 gain map 时无副作用。
                    // 旧版 ImageIO 缩略图降采样把 gain map 剥掉，
                    // 大图恒 SDR 暗于视频/Live。
                    Image(uiImage: image)
                        .resizable().scaledToFit()
                        .allowedDynamicRange(.high)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(scale)
                        .offset(x: offset.width,
                                y: offset.height + dismissOffset)
                        // 整框（含黑边）都是手势区，上滑/下滑
                        // 从黑边起手也认；chrome 按钮在上层
                        // 且热区完整，单点优先于本页手势
                        .contentShape(Rectangle())
                        .simultaneousGesture(dragGesture(
                            container: geo.size, image: image))
                        .simultaneousGesture(magnificationGesture(
                            container: geo.size, image: image))
                        .onTapGesture(count: 2) { toggleZoom() }
                        // simultaneous：长按 Live 不再以独占
                        // .gesture 压住分页/下滑/按钮单点
                        .simultaneousGesture(livePressGesture)
                    // Live 播放层盖在静图上但不吃手势：下滑关闭/
                    // 横滑分页/松手停止全部穿透到静图手势
                    if livePlaying, let livePlayer {
                        VideoPlayer(player: livePlayer)
                            .frame(width: geo.size.width,
                                   height: geo.size.height)
                            .allowsHitTesting(false)
                    }
                } else if loadFailed {
                    Text("这张照片无法读取")
                        .font(.footnote).foregroundStyle(Color.appPrimaryText.opacity(0.85))
                } else {
                    ProgressView().tint(Color.appPrimaryText)
                }
                if liveURL != nil {
                    VStack {
                        HStack {
                            Label("LIVE", systemImage: "livephoto")
                                .font(.caption2.bold())
                                .foregroundStyle(Color.appPrimaryText)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .liquidGlass(cornerRadius: 999)
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 18).padding(.top, 64)
                    .allowsHitTesting(false)
                }
                if scale > 1.01 {
                    VStack {
                        HStack {
                            Spacer()
                            Text(String(format: "%.1f×", scale))
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(Color.appPrimaryText)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .liquidGlass(cornerRadius: 999)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 18).padding(.top, 64)
                    .allowsHitTesting(false)
                }
            }
        }
        .task(id: url.path) {
            if liveURL == nil {
                let candidate = url.deletingPathExtension()
                    .appendingPathExtension("MOV")
                let exists = await Task.detached(priority: .utility) {
                    FileManager.default.fileExists(atPath: candidate.path)
                }.value
                if exists, !Task.isCancelled { liveURL = candidate }
            }
            await loadImage()
        }
        .onChange(of: isCurrent) { _, current in
            // 滑走即复位：回来是 1 倍全图，分页锁也随之释放
            if !current { resetZoom(); stopLive() }
        }
        .onDisappear { stopLive() }
        // 播到结尾自动停并移除 player 回静图（按住不松也恢复，
        // 不停在最后一帧）；只认本页 player 的 item
        .onReceive(NotificationCenter.default.publisher(
            for: .AVPlayerItemDidPlayToEndTime)) { note in
            if let item = note.object as? AVPlayerItem,
               item === livePlayer?.currentItem {
                stopLive()
            }
        }
    }

    private var livePressGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.3)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                if case .second(true, _) = value { startLive() }
            }
            .onEnded { _ in stopLive() }
    }

    private func startLive() {
        guard scale <= 1.01, let liveURL, !livePlaying else { return }
        if livePlayer == nil {
            livePlayer = AVPlayer(url: liveURL)
        }
        livePlayer?.seek(to: .zero)
        livePlayer?.play()
        livePlaying = true
        Haptics.impact(.light)
    }

    /// 停止并移除 player（不只 pause 留层）：静图手势/分页/
    /// 下滑立即恢复，下次长按新建 player 从头播
    private func stopLive() {
        // 销毁顺序：先 pause、解绑 item，再置空 player，
        // 最后撤播放层——不留残留句柄/观察目标二次崩溃
        livePlayer?.pause()
        livePlayer?.replaceCurrentItem(with: nil)
        livePlaying = false
        livePlayer = nil
    }

    private func resetZoom() {
        scale = 1
        baseScale = 1
        offset = .zero
        baseOffset = .zero
        dismissOffset = 0
        reportZoom(false)
        onDismissOffsetChanged(0)
    }

    // MARK: 手势（放大平移 / 下滑关闭 / 横滑切页互不冲突）

    private func magnificationGesture(container: CGSize,
                                      image: UIImage) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(max(baseScale * value, 1), 5)
                offset = clamped(offset, scale: scale,
                                 container: container, image: image)
                reportZoom(scale > 1.01)
            }
            .onEnded { _ in
                baseScale = scale
                if scale <= 1.01 {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        scale = 1
                        offset = .zero
                    }
                    baseScale = 1
                    baseOffset = .zero
                    reportZoom(false)
                } else {
                    baseOffset = offset
                    reportZoom(true)
                }
            }
    }

    private func dragGesture(container: CGSize, image: UIImage) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                // Live 播放中滑动（下滑关闭/横滑切页）先停播回
                // 静图，手势不被播放层吞掉
                if livePlaying,
                   abs(value.translation.width) > 40
                    || abs(value.translation.height) > 40 {
                    stopLive()
                }
                if scale > 1.01 {
                    // 放大时拖动 = 平移看其他区域，夹在边界内；
                    // 父级已锁分页，横拖到边缘也不切页
                    offset = clamped(
                        CGSize(width: baseOffset.width + value.translation.width,
                               height: baseOffset.height + value.translation.height),
                        scale: scale, container: container, image: image)
                } else if value.translation.height > 0
                            && abs(value.translation.height)
                                > abs(value.translation.width) {
                    // 未放大竖直下滑 = 跟随关闭；横滑不处理，交给分页
                    dismissOffset = value.translation.height
                    onDismissOffsetChanged(dismissOffset)
                } else if value.translation.height < -60
                            && abs(value.translation.height)
                                > abs(value.translation.width)
                            && !swipeUpTriggered {
                    // 未放大上滑 = 信息卡（滤镜名/参数快速对比）
                    swipeUpTriggered = true
                    onSwipeUp()
                }
            }
            .onEnded { value in
                swipeUpTriggered = false
                if scale > 1.01 {
                    baseOffset = offset
                } else if dismissOffset > 110
                            || (value.predictedEndTranslation.height > 220
                                && abs(value.translation.height)
                                    > abs(value.translation.width)) {
                    onDismiss()
                } else {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
                        dismissOffset = 0
                    }
                    onDismissOffsetChanged(0)
                }
            }
    }

    private func toggleZoom() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            if scale > 1.01 {
                scale = 1
                offset = .zero
            } else {
                scale = 2.5
            }
        }
        baseScale = scale
        baseOffset = offset
        reportZoom(scale > 1.01)
    }

    private func reportZoom(_ zoomed: Bool) {
        guard zoomed != reportedZoomed else { return }
        reportedZoomed = zoomed
        onZoomChanged(zoomed)
    }

    /// 平移边界：放大后图片超出容器的部分才可平移，边缘不露黑边外
    private func clamped(_ proposed: CGSize, scale: CGFloat,
                         container: CGSize, image: UIImage) -> CGSize {
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let fit = min(container.width / imageSize.width,
                      container.height / imageSize.height)
        let displayed = CGSize(width: imageSize.width * fit * scale,
                               height: imageSize.height * fit * scale)
        let maxX = max(0, (displayed.width - container.width) / 2)
        let maxY = max(0, (displayed.height - container.height) / 2)
        return CGSize(width: min(max(proposed.width, -maxX), maxX),
                      height: min(max(proposed.height, -maxY), maxY))
    }

    private func loadImage() async {
        guard image == nil else { return }
        // HDR 大图走共享缓存（去重：预取/邻页同图只解一次，
        // gain map 保留逻辑在 AlbumImageCache.loadLarge）
        let loaded = await AlbumImageCache.loadLarge(url: url)
        guard !Task.isCancelled else { return }
        image = loaded
        loadFailed = loaded == nil
    }
}

/// 相册上滑信息卡数据（统一拍摄信息）：照片/Live/视频同一
/// 字段集——滤镜名（EXIF UserComment）+ 类型/尺寸/时间/参数/
/// 设备/位置 + 动态影像（Live 配对或视频本体：时长·分辨率·
/// 帧率）。async load（AVAsset 元数据异步读），主线程展示。
struct PhotoInfo {
    var fileName: String
    var filterName: String?
    /// 照片 / Live 照片 / 视频（+ RAW/HDR 后缀）
    var kindText: String
    var sizeText: String
    var dateText: String?
    var paramsText: String?
    var deviceText: String?
    var gpsText: String?
    /// Live 配对/视频本体信息；静态照片为 nil
    var movieText: String?
    var hasLive: Bool
    var hasRaw: Bool
    var hasHDR: Bool
    var isVideo: Bool

    private static let videoExtensions: Set<String> =
        ["mov", "mp4", "m4v"]

    static func load(url: URL) async -> PhotoInfo? {
        let base = url.deletingPathExtension()
        let isVideo = videoExtensions.contains(
            url.pathExtension.lowercased())
        let liveURL = base.appendingPathExtension("MOV")
        let hasLive = !isVideo && FileManager.default.fileExists(
            atPath: liveURL.path)
        let hasRaw = FileManager.default.fileExists(
            atPath: base.appendingPathExtension("DNG").path)
        let fileSize = (try? url.resourceValues(
            forKeys: [.fileSizeKey]))?.fileSize ?? 0
        var info = PhotoInfo(
            fileName: url.lastPathComponent,
            filterName: nil, kindText: "", sizeText: "",
            dateText: nil, paramsText: nil, deviceText: nil,
            gpsText: nil, movieText: nil,
            hasLive: hasLive, hasRaw: hasRaw,
            hasHDR: false, isVideo: isVideo)

        if isVideo {
            await fillVideo(&info, url: url, fileSize: fileSize)
        } else {
            // 按需读元数据（续批二十）：CGImageSourceCreateWithURL
            // 只读 EXIF/gain map 存在性，不把 24/48MP 原图
            // 整张读入内存，左右滑信息卡内存不抖。
            guard let source = CGImageSourceCreateWithURL(
                    url as CFURL, nil) else { return nil }
            fillPhoto(&info, source: source, fileSize: fileSize)
            if hasLive {
                info.movieText = await movieSummary(url: liveURL)
            }
        }
        var kind = isVideo ? "视频" : hasLive ? "Live 照片" : "照片"
        if hasRaw { kind += " · RAW" }
        if info.hasHDR { kind += " · HDR" }
        info.kindText = kind
        return info
    }

    // MARK: 照片（EXIF）

    /// 参数/设备/时间/位置/滤镜统一走 PhotoSaver.ShootingInfo
    /// 解析（续批二十），信息卡不再自 parse EXIF 字典，
    /// 与编辑页/水印/导出同一口径不漂移。
    private static func fillPhoto(_ info: inout PhotoInfo,
                                  source: CGImageSource,
                                  fileSize: Int) {
        info.hasHDR = PhotoSaver.hasGainMap(source)
        let shot = PhotoSaver.shootingInfo(from: source)
        // 原生判定（9/10）：写了「原片」或无滤镜名但有
        // 拍摄元数据（设备/镜头/参数/时间任一）= 原生无
        // 模拟，不再误报「滤镜未记录（旧照片）」；两者皆
        // 无才是真旧照片。导入的系统原图同理显示原生。
        let recorded = shot.filterName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasMetadata = shot.make != nil || shot.model != nil
            || shot.lensModel != nil
            || !shot.summaryLine.isEmpty
            || shot.dateTimeOriginal != nil
        if recorded == "原片" || recorded == "原生" {
            info.filterName = "原生"
        } else if let recorded, !recorded.isEmpty {
            info.filterName = recorded
        } else {
            info.filterName = hasMetadata ? "原生" : nil
        }
        var sizeParts: [String] = []
        if let w = shot.pixelWidth, let h = shot.pixelHeight,
           w > 0, h > 0 {
            sizeParts.append("\(w) × \(h)")
            sizeParts.append(String(format: "%.0f MP",
                                    Double(w * h) / 1_000_000))
        }
        sizeParts.append(String(format: "%.1f MB",
                                Double(fileSize) / 1_000_000))
        info.sizeText = sizeParts.joined(separator: " · ")
        if let date = shot.dateTimeOriginal {
            info.dateText = formatDate(date)
        }
        info.paramsText = shot.summaryLine.isEmpty
            ? nil : shot.summaryLine
        info.deviceText = shot.cameraLine.isEmpty
            ? nil : Self.localizedDevice(shot.cameraLine)
        if let lat = shot.latitude, let lon = shot.longitude {
            info.gpsText = String(format: "%.5f, %.5f", lat, lon)
        }
    }

    // MARK: 视频本体 / Live 配对（AVAsset）

    private static func fillVideo(_ info: inout PhotoInfo,
                                  url: URL, fileSize: Int) async {
        let asset = AVURLAsset(url: url)
        var sizeParts: [String] = []
        if let track = try? await asset.loadTracks(
            withMediaType: .video).first {
            let natural = (try? await track.load(.naturalSize)) ?? .zero
            let transform = (try? await track.load(
                .preferredTransform)) ?? .identity
            let display = natural.applying(transform)
            let w = Int(abs(display.width).rounded())
            let h = Int(abs(display.height).rounded())
            if w > 0, h > 0 { sizeParts.append("\(w) × \(h)") }
            if let fps = try? await track.load(.nominalFrameRate),
               fps > 0 {
                info.paramsText = String(format: "%.0f fps", fps)
            }
        }
        sizeParts.append(String(format: "%.1f MB",
                                Double(fileSize) / 1_000_000))
        info.sizeText = sizeParts.joined(separator: " · ")
        info.movieText = await movieSummary(url: url)
        if let item = try? await asset.load(.creationDate),
           let date = try? await item.load(.dateValue) {
            info.dateText = formatDate(date)
        }
        if let metadata = try? await asset.load(.metadata) {
            var deviceParts: [String] = []
            for item in metadata {
                guard let id = item.identifier else { continue }
                if id == .commonIdentifierMake
                    || id == .commonIdentifierModel,
                   let value = try? await item.load(.stringValue),
                   !value.isEmpty {
                    deviceParts.append(value)
                }
                if id == .quickTimeMetadataLocationISO6709,
                   let value = try? await item.load(.stringValue),
                   !value.isEmpty {
                    info.gpsText = value
                }
            }
            if !deviceParts.isEmpty {
                info.deviceText = Self.localizedDevice(
                    deviceParts.joined(separator: " "))
            }
        }
    }

    /// 动态影像一行：时长 · 分辨率 · 帧率（Live 配对/视频共用）
    private static func movieSummary(url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        var parts: [String] = []
        if let duration = try? await asset.load(.duration),
           duration.seconds.isFinite, duration.seconds > 0 {
            parts.append(String(format: "%.1f 秒", duration.seconds))
        }
        if let track = try? await asset.loadTracks(
            withMediaType: .video).first {
            let natural = (try? await track.load(.naturalSize)) ?? .zero
            let transform = (try? await track.load(
                .preferredTransform)) ?? .identity
            let display = natural.applying(transform)
            let w = Int(abs(display.width).rounded())
            let h = Int(abs(display.height).rounded())
            if w > 0, h > 0 { parts.append("\(w) × \(h)") }
            if let fps = try? await track.load(.nominalFrameRate),
               fps > 0 {
                parts.append(String(format: "%.0f fps", fps))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 设备/镜头行中文化（10）：EXIF LensModel 英文镜头名
    /// （如 iPhone 16 Pro back triple camera 6.765mm f/1.78）
    /// 显示为中文镜头名，长词组优先替换、大小写不敏感，
    /// 机型/焦距/光圈原样保留
    private static func localizedDevice(_ text: String) -> String {
        var result = text
        let pairs: [(String, String)] = [
            ("back triple camera", "主摄像头"),
            ("back dual camera", "主摄像头"),
            ("back ultra wide camera", "超广角摄像头"),
            ("back telephoto camera", "长焦摄像头"),
            ("back wide camera", "主摄像头"),
            ("back camera", "主摄像头"),
            ("front camera", "前置摄像头"),
            ("ultra wide camera", "超广角摄像头"),
            ("telephoto camera", "长焦摄像头"),
        ]
        for (english, chinese) in pairs {
            result = result.replacingOccurrences(
                of: english, with: chinese,
                options: .caseInsensitive)
        }
        return result
    }

    private static func formatDate(_ date: Date) -> String {
        let out = DateFormatter()
        out.locale = Locale(identifier: "zh_CN")
        out.dateFormat = "yyyy年M月d日 HH:mm"
        return out.string(from: date)
    }
}
