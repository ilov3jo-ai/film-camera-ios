import SwiftUI
import CoreImage
import CoreLocation
import ImageIO
import UIKit
import PhotosUI
import AVKit

// 后期编辑页（拆包：相册部分迁 AlbumManager.swift，逻辑不变）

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
    /// 拖动中小图底图（续批七十二）：宽封顶 720 的降采样
    /// 副本，滑杆拖动时全管线只算这张小图（约旧 1400 宽
    /// 1/4 像素），后台渲染实时回显不卡滑杆；松手再用
    /// baseImage 补一帧 1400 宽清晰图。保存恒走 baseImage
    /// 全分辨率，不受小图影响
    private let interactiveBaseImage: CIImage
    @State var stock: FilmStock
    @State var adj: FilmAdjustments
    /// 每款滤镜各自记住本次编辑调过的强度：换滤镜恢复该款
    /// 上次值、没调过用该款默认，不把上一款强度串过去
    @State private var strengthByStockID: [String: Double] = [:]
    @Environment(\.dismiss) private var dismiss

    @State private var previewImage: UIImage?
    @State private var isSaving = false
    @State private var toast: String?
    /// 渲染流水线：单飞 + 待渲染合并（见 scheduleRender）
    @State private var renderInFlight = false
    @State private var renderPending = false
    /// 待渲染是否强制（续批七十五根因修复）：渲染中选
    /// 滤镜记 pending，旧帧完成被 generation 丢弃后，
    /// 若 pending 冲刷不带 force，会被同参数跳过吞掉
    /// （快照在渲染启动时已记为新参数），预览永不变
    @State private var renderPendingForce = false
    @State private var renderGeneration = 0
    /// 上次已启动渲染的参数快照：同参数不重复渲染
    /// （松手冲刷/onAppear 与 onChange 重复触发时直接跳过）
    @State private var lastRenderStockID: String?
    @State private var lastRenderAdj: FilmAdjustments?
    @State private var lastRenderLUTID: String?
    @State private var lastRenderZoomed = false
    /// 滑杆/调色板拖动中（续批七十二）：true 时渲染走
    /// 720 宽小图实时回显，松手置 false 并补清晰帧
    @State private var isInteractiveEditing = false
    /// 上次渲染是否小图档：同参数小图->清晰也要重渲染，
    /// 防松手后停在小图糊帧
    @State private var lastRenderInteractive = false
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
    /// 进编辑时的光圈值：滑杆小恢复图标回到这一档
    private let initialAperture: Double
    /// 快帧后待补清晰帧（续批七十三选滤镜先小图后清晰）
    @State private var pendingClearRender = false

    init(capture: CapturedPhoto, cubeCache: [String: CubeLUT],
         stock: FilmStock, adj: FilmAdjustments) {
        self.capture = capture
        self.cubeCache = cubeCache
        // 相册重编辑默认滤镜：传入 stock 是相机当前选中款
        // （常是上次用的最后一款），与这张照片无关——默认
        // 曾显示成最后一个。相册图改从 EXIF 描述
        // 「机型 · 滤镜」找回拍摄风格，找不到用第一款；
        // 拍后直达编辑（无 sidecar 原图/无描述）才用传入
        // 的拍摄风格。有 sidecar 原图时以拍摄风格+其默认
        // 强度在原图上重算；无原图的旧成片底图已带滤镜，
        // 进页先原片态防一进来就叠第二层。
        let comment = (capture.metadata[
            kCGImagePropertyExifDictionary as String]
            as? [String: Any])?[
            kCGImagePropertyExifUserComment as String] as? String
        let shootingStock = comment.flatMap { text in
            FilmStock.all.first {
                text.contains($0.cameraName) && text.contains($0.name)
            }
        }
        let isAlbumReedit = capture.sidecarOriginalData != nil
            || shootingStock != nil
        let initialStock = isAlbumReedit
            ? (shootingStock ?? FilmStock.all[0]) : stock
        _stock = State(initialValue: initialStock)
        // 拍后光圈重调：有深度 sidecar 才可调，初始值取
        // 拍摄 ƒ；无深度恒 16 并在参数面板明示
        var adj = adj
        if isAlbumReedit {
            if capture.sidecarOriginalData != nil {
                adj.originalMode = false
                adj.strength = initialStock.defaultStrength
                adj.applyStockDefaults(initialStock)
            } else {
                adj.originalMode = true
                adj.strength = 0
            }
        }
        adj.aperture = (capture.depthImage != nil
                        || capture.matteImage != nil)
            ? capture.apertureValue : 16
        _adj = State(initialValue: adj)
        initialAperture = adj.aperture
        let decoded: CIImage
        if let rawData = capture.rawData,
           let rawFilter = CIRAWFilter(imageData: rawData),
           let output = rawFilter.outputImage {
            // RAW 按 EXIF 方向旋转；EXIF 缺失/非法时默认不转
            // （续批五十五：旧版默认 6，横拍 RAW 无 EXIF 时
            // 先转竖、再被下方宽高比兜底转一次成倒置横图）。
            // 缺失时靠下方与成片宽高比对齐补转，不猜方向
            var orientation: Int32 = 1
            if let source = CGImageSourceCreateWithData(rawData as CFData, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                    as? [CFString: Any],
               let value = props[kCGImagePropertyOrientation] as? Int,
               (1...8).contains(value) {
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
        } else if let original = capture.sidecarOriginalData,
                  let sidecarImage = CIImage(
                    data: original,
                    options: [.applyOrientationProperty: true]) {
            // 相册重编辑底图用 sidecar 拍摄原图，不用已带
            // 滤镜的成片 orientedImage——旧版在此叠第二层
            // 滤镜，换款越换越浓。预览/保存恒对 baseImage
            // 单次 process，换滤镜是替换不是叠加。
            decoded = sidecarImage
        } else {
            decoded = capture.orientedImage
        }
        // 按拍摄画幅中心裁切成片（原生画幅行为）；RAW 原片数据本身不裁，
        // 保存时仍原样写入，可后期重新构图
        let croppedBase = Self.cropped(decoded, aspect: capture.cropAspect)
        baseImage = croppedBase
        let baseExtent = croppedBase.extent
        if baseExtent.width > 720, baseExtent.width.isFinite {
            let scale = 720 / baseExtent.width
            interactiveBaseImage = croppedBase.transformed(
                by: CGAffineTransform(scaleX: scale, y: scale))
        } else {
            interactiveBaseImage = croppedBase
        }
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
                        .frame(height: ButtonSize.regular)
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
            // 顶栏/面板/页签同一玻璃容器（续批四十八）
            .liquidGlassContainer(spacing: 4) // 融合距小于段间距，底栏三段不连块（续批六十八）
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
        .onChange(of: stock) { oldStock, newStock in
            // 强度每款独立：记下旧款当前强度，新款恢复它
            // 自己调过的值，没调过用该款默认——旧版 adj.strength
            // 全局一份，调一款换另一款强度跟着串过去
            if !adj.originalMode {
                strengthByStockID[oldStock.id] = adj.strength
            }
            adj.strength = strengthByStockID[newStock.id]
                ?? newStock.defaultStrength
            activateSelectedFilter()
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

    /// 选滤镜即生效（续批七十三修预览不生效）：原片/油润
    /// 状态进编辑时 strength 被清 0、originalMode 开着，
    /// 只切 stock 不恢复强度，预览看起来毫无变化；点选
    /// 已选中的同一款时 onChange 不触发，由风格条 onSelect
    /// 回调走同一入口。只在原片态/强度近零时恢复机型
    /// 默认强度与颗粒暗角，用户已调的数值不覆盖。
    private func activateSelectedFilter() {
        let wasOriginal = adj.originalMode || adj.strength < 0.05
        if adj.originalMode { adj.originalMode = false }
        if adj.strength < 0.05 { adj.strength = stock.defaultStrength }
        if wasOriginal { adj.applyStockDefaults(stock) }
        // 点选强制重绘（含已选同款，续批七十四）
        scheduleRender(force: true)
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
                        .frame(width: ButtonSize.capsuleWidth, height: ButtonSize.capsuleHeight)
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
                            Text("保存").font(.footnote.bold()).foregroundStyle(AppTheme.onAccent)
                                .lineLimit(1)
                        }
                    }
                    .frame(width: ButtonSize.capsuleWidth, height: ButtonSize.capsuleHeight)
                    .contentShape(Capsule())
                    .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                }
                .disabled(isSaving)
            }
        }
        .frame(height: ButtonSize.regular)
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
                PalettePadView(adj: $adj,
                               onEditingChanged: { setInteractiveEditing($0) },
                               compact: true)
                    .equatable()
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .overlay(alignment: .topTrailing) {
                        Button {
                            withAnimation(.tapSelect) { showsPalette = false }
                        } label: {
                            Image(systemName: "xmark")
                                .appIcon(size: 12)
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
        .clipShape(RoundedRectangle(cornerRadius: GlassRadius.small, style: .continuous))
        .liquidGlassSurface(cornerRadius: GlassRadius.small, forceDark: false)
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
                    baseImage: interactiveBaseImage,
                    fallbackImage: previewImage,
                    onCustomize: {
                        withAnimation(.tapSelect) { showsPalette = true }
                    },
                    onSelect: { activateSelectedFilter() },
                    compact: true,
                    bigTitleUsesCameraName: true).equatable()
                // 模拟强度只留这一处入口（调整页的重复行已删）
                EditStrengthRow(adj: $adj,
                                defaultStrength: stock.defaultStrength,
                                onEditingChanged: { setInteractiveEditing($0) })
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
                        .liquidGlass(cornerRadius: GlassRadius.small, clearGlass: true)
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
                    if zoomed { scheduleRender(clearOnly: true) }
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
        .clipShape(RoundedRectangle(cornerRadius: GlassRadius.small, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: GlassRadius.small, style: .continuous)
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
            TextureControlsView(adj: $adj,
                                onEditingChanged: { setInteractiveEditing($0) })
                .equatable()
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
                         format: { String(format: "ƒ/%.1f", $0) },
                         resetValue: initialAperture)
            } else {
                Text("无深度数据，光圈不可调")
                    .font(.caption2)
                    .foregroundStyle(Color.appPrimaryText.opacity(0.6))
                    .frame(height: 24)
            }
            paramRow("曝光", value: $adj.exposure, range: -2...2,
                     format: { String(format: "%+.1f EV", $0) },
                     resetValue: 0)
            paramRow("对比", value: $adj.contrast, range: 0.7...1.3,
                     format: { String(format: "%.2f", $0) },
                     resetValue: 1)
            paramRow("饱和", value: $adj.saturation, range: 0...2,
                     format: { String(format: "%.2f", $0) },
                     resetValue: 1)
            paramRow("光晕", value: $adj.halation, range: 0...1, format: percent, resetValue: 0.12)
            paramRow("暗角", value: $adj.vignette, range: 0...1, format: percent, resetValue: stock.vignette)
            paramRow("漏光", value: $adj.lightLeak, range: 0...1, format: percent, resetValue: 0)
            Button {
                let keepAperture = adj.aperture
                adj = FilmAdjustments()
                adj.aperture = keepAperture
                // 重置回当前机型颗粒/暗角默认（非全关）
                adj.applyStockDefaults(stock)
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
    /// 其余行/面板不跟着重算；拖动小图实时/松手补清晰帧）
    private func paramRow(_ title: String, value: Binding<Double>,
                          range: ClosedRange<Double>,
                          format: @escaping (Double) -> String,
                          resetValue: Double? = nil) -> some View {
        EditParamRow(title: title, value: value, range: range,
                     format: format, resetValue: resetValue,
                     onEditingChanged: { setInteractiveEditing($0) })
            .equatable()
    }

    // MARK: 渲染与保存

    /// 滑杆/调色板拖动状态（续批七十二）：拖动中切小图
    /// 实时渲染；松手切回清晰档并立即排一帧（同参数也
    /// 重渲染，见 lastRenderInteractive 判定）
    private func setInteractiveEditing(_ editing: Bool) {
        if editing {
            isInteractiveEditing = true
        } else if isInteractiveEditing {
            isInteractiveEditing = false
            scheduleRender(clearOnly: true)
        }
    }

    /// 预览渲染（即时 + 合并，不防抖延迟）：
    /// - 参数一变立即启动后台渲染（无旧版 60ms 睡眠，
    ///   点风格/拖滑杆同帧开始出图，滑杆本身不被渲染堵）；
    /// - 拖动中走 720 宽小图全管线（颗粒/暗角/halation
    ///   等效果照常实时可见，只降像素量），松手补 1400
    ///   宽清晰帧；放大看细节时拖动也走清晰档保颗粒真实；
    /// - 渲染进行中再来的变化只记 pending，不并行抢 GPU，
    ///   当前帧一完成立刻用最新参数补渲染一帧——中间值合并、
    ///   最终值永不丢、松手后最多等一帧渲染时长；
    /// - generation 校验：旧帧结果绝不覆盖新参数的画面；
    /// - 同参数同档位重复触发直接跳过不重算。
    /// 两段渲染（续批七十三修选滤镜卡）：非放大态先用
    /// 720 小图出快帧让点选立刻有反应，快帧落地后再自动
    /// 补 1400 清晰帧；放大看细节/滑杆松手直接清晰档。
    private func scheduleRender(clearOnly: Bool = false,
                                force: Bool = false) {
        let currentAdj = adj
        let lutID = cubeLUT?.id
        let fast = !clearOnly && !editZoomed
        // 括号修正（续批七十四修选滤镜预览不生效）：
        // 旧条件 &&/|| 优先级使「清晰帧已渲染+请求快帧」
        // 无条件跳过，换 stock 也被吞，预览纹丝不动
        if !force, !renderInFlight,
           lastRenderStockID == stock.id,
           lastRenderAdj == currentAdj,
           lastRenderLUTID == lutID,
           lastRenderZoomed == editZoomed,
           (lastRenderInteractive == fast
               || (!lastRenderInteractive && fast)),
           previewImage != nil {
            return
        }
        renderGeneration += 1
        if renderInFlight {
            renderPending = true
            if force { renderPendingForce = true }
            return
        }
        startRender(adj: currentAdj, lutID: lutID, fast: fast)
    }

    private func startRender(adj currentAdj: FilmAdjustments,
                             lutID: String?, fast: Bool) {
        renderInFlight = true
        let generation = renderGeneration
        lastRenderStockID = stock.id
        lastRenderAdj = currentAdj
        lastRenderLUTID = lutID
        lastRenderZoomed = editZoomed
        let interactive = fast
        lastRenderInteractive = interactive
        // 拖动中小图底图（已降采样，不再二次缩放）；
        // 其余走全底图，渲染前按档位封顶宽度
        let base = interactive ? interactiveBaseImage : baseImage
        let currentStock = stock, lut = cubeLUT
        let zoomed = editZoomed
        let focusPoint = capture.focusPoint
        Task.detached(priority: .userInitiated) {
            var image = base
            // 放大看颗粒时升采样渲染，细节真实不糊；
            // 拖动中小图已封顶 720，不进此分支
            let maxWidth: CGFloat = zoomed ? 2600 : 1400
            if !interactive, image.extent.width > maxWidth {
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
                visionDepthFallback: true,
                // 拖动中轻量光圈（跳 guided/形态学），
                // 松手清晰帧与保存走完整管线不降质
                lightweightAperture: interactive)
            let ui = FilmProcessor.shared.context.createCGImage(
                processed, from: processed.extent)
                .map { UIImage(cgImage: $0) }
            await MainActor.run {
                renderInFlight = false
                // 只认最新一代：拖动中途的旧帧不覆盖新画面
                if generation == renderGeneration, let ui {
                    previewImage = ui
                    renderFailureRetries = 0
                    // 快帧落地且不在拖动中：排清晰帧补上
                    if interactive, !isInteractiveEditing, !editZoomed {
                        pendingClearRender = true
                    }
                }
                if renderPending {
                    renderPending = false
                    pendingClearRender = false
                    let pendingForce = renderPendingForce
                    renderPendingForce = false
                    // 旧帧已被丢弃，快照不能算已渲染：
                    // 清快照 + 带 force 冲刷，选滤镜必出图
                    lastRenderStockID = nil
                    lastRenderAdj = nil
                    scheduleRender(force: pendingForce)
                } else if pendingClearRender {
                    pendingClearRender = false
                    scheduleRender(clearOnly: true)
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
        // 垫图直接用 720 小图底图，不再从全图降采样
        let image = interactiveBaseImage
        Task.detached(priority: .userInitiated) {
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
                        : "\(currentStock.cameraName) · \(currentStock.name)",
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
        // 手势绑未缩放的图框容器并裁切（续批七十三）：
        // 旧版手势绑缩放后的图片，放大后图片热区溢出
        // 图框盖住外面按钮，哪里拖都是拖图、按钮失效。
        ZStack {
            Image(uiImage: image)
                .resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scaleEffect(scale)
                .offset(offset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .contentShape(Rectangle())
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
    var defaultStrength: Double
    var onEditingChanged: (Bool) -> Void

    static func == (lhs: EditStrengthRow, rhs: EditStrengthRow) -> Bool {
        lhs.adj.strength == rhs.adj.strength
            && lhs.adj.originalMode == rhs.adj.originalMode
            && lhs.defaultStrength == rhs.defaultStrength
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
                onEditingChanged: onEditingChanged)
                .frame(height: 28)
            Text("\(Int((min(max(adj.strength, 0), 1) * 100).rounded()))")
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
                .foregroundStyle(Color.appPrimaryText.opacity(0.75))
                .frame(width: 32, alignment: .trailing)
            // 数值旁小恢复图标（续批七十三）：回机型默认强度
            Button {
                adj.strength = defaultStrength
                if adj.originalMode { adj.originalMode = false }
                Haptics.impact(.light)
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(abs(adj.strength - defaultStrength) < 0.01
                                     ? Color.appPrimaryText.opacity(0.3)
                                     : Color.appPrimaryText.opacity(0.75))
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .disabled(abs(adj.strength - defaultStrength) < 0.01)
            .accessibilityLabel("模拟强度恢复默认")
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
    var onEditingChanged: (Bool) -> Void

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
                          onEditingChanged: onEditingChanged)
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
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(abs(value - resetValue) < 0.01
                                         ? Color.appPrimaryText.opacity(0.3)
                                         : Color.appPrimaryText.opacity(0.75))
                        .frame(width: 24, height: 28)
                        .contentShape(Rectangle())
                }
                .disabled(abs(value - resetValue) < 0.01)
                .accessibilityLabel("\(title)恢复默认")
            }
        }
        .frame(height: 28)
    }
}

