import SwiftUI
import CoreImage
import CoreLocation
import ImageIO
import UIKit
import PhotosUI
import AVKit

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
    @State private var renderTask: Task<Void, Never>?
    /// 底部图标栏当前面板：风格/质感/调整（原生相册编辑式）
    @State private var panelTab: EditPanelTab = .style
    /// 风格面板内是否显示「自定义」二维调色板
    @State private var showsPalette = false
    /// 玻璃形变命名空间（面板切换液态形变）
    @Namespace private var glassNamespace
    /// 编辑图缩放/平移（看颗粒细节）：双击复位，放大时渲染升采样
    @State private var editScale: CGFloat = 1
    @State private var editBaseScale: CGFloat = 1
    @State private var editOffset: CGSize = .zero
    @State private var editBaseOffset: CGSize = .zero

    init(capture: CapturedPhoto, cubeCache: [String: CubeLUT],
         stock: FilmStock, adj: FilmAdjustments) {
        self.capture = capture
        self.cubeCache = cubeCache
        _stock = State(initialValue: stock)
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
                    NativeEditTabBar(selection: $panelTab)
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
                    .background(Color.sunset, in: Capsule())
                }
                .disabled(isSaving)
            }
        }
        .frame(height: 46)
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
                PalettePadView(adj: $adj, compact: true)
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
                        }
                        .padding(8)
                        .accessibilityLabel("返回风格列表")
                    }
                    .gesture(DragGesture(minimumDistance: 30).onEnded { value in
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
        .liquidGlass(cornerRadius: 22)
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
                    bigTitleUsesCameraName: true)
                // 模拟强度只留这一处入口（调整页的重复行已删）
                HStack(spacing: 8) {
                    Text("模拟强度").font(.footnote).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(width: 68, alignment: .leading)
                    GuardedSlider(value: Binding(
                        get: { adj.strength },
                        set: { adj.strength = $0
                               if adj.originalMode { adj.originalMode = false } }),
                        range: 0...1)
                        .frame(height: 28)
                    Text("\(Int((min(max(adj.strength, 0), 1) * 100).rounded()))")
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1)
                        .foregroundStyle(Color.appPrimaryText.opacity(0.75))
                        .frame(width: 32, alignment: .trailing)
                }
                .frame(height: 28)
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
                Image(uiImage: previewImage)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scaleEffect(editScale)
                    .offset(editOffset)
                    .gesture(editZoomGesture)
                    .simultaneousGesture(editPanGesture)
                    .onTapGesture(count: 2) { toggleEditZoom() }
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
                    MarkPreviewOverlay(adj: adj)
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
            }
        }
    }

    private var editZoomGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                editScale = min(max(editBaseScale * value, 1), 6)
                editOffset = clampedEditOffset(editOffset)
            }
            .onEnded { _ in
                editBaseScale = editScale
                if editScale <= 1.01 { resetEditZoom() }
                else { scheduleRender() }
            }
    }

    private var editPanGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard editScale > 1.01 else { return }
                editOffset = clampedEditOffset(CGSize(
                    width: editBaseOffset.width + value.translation.width,
                    height: editBaseOffset.height + value.translation.height))
            }
            .onEnded { _ in editBaseOffset = editOffset }
    }

    private func clampedEditOffset(_ proposed: CGSize) -> CGSize {
        let maxX = 220 * max(editScale - 1, 0)
        let maxY = 300 * max(editScale - 1, 0)
        return CGSize(width: min(max(proposed.width, -maxX), maxX),
                      height: min(max(proposed.height, -maxY), maxY))
    }

    private func toggleEditZoom() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            if editScale > 1.01 {
                editScale = 1; editOffset = .zero
            } else {
                editScale = 2.5
            }
        }
        editBaseScale = editScale
        editBaseOffset = editOffset
        if editScale > 1.01 { scheduleRender() }
    }

    private func resetEditZoom() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            editScale = 1; editOffset = .zero
        }
        editBaseScale = 1; editBaseOffset = .zero
    }

    // MARK: 质感+颗粒（与拍摄页同一原生形式）

    private var texturePanel: some View {
        // 玻璃底与内边距由固定高度面板容器统一提供，这里只排内容
        VStack(alignment: .leading, spacing: 8) {
            Label("质感", systemImage: "camera.aperture")
                .font(.footnote.bold()).foregroundStyle(Color.appPrimaryText)
                .lineLimit(1)
            TextureControlsView(adj: $adj)
        }
    }

    // MARK: 参数面板（数值实时显示，紧凑行高；玻璃底由面板容器提供）
    //
    // 精简后只保留：曝光/对比/饱和/光圈、
    // Halation/暗角/漏光、重置。水印/时间（日期戳）、原片、
    // 无锐化相关行已按 Fu 1.01 反馈从调整页去掉——只删这里的
    // 入口行，adj 对应字段与拍摄侧水印绘制逻辑原样保留，
    // 拍摄时已选的水印/原片状态进编辑页仍按 adj 生效。
    // 模拟强度只在风格页调，不在此重复。

    private var parameterPanel: some View {
        VStack(spacing: 2) {
            paramRow("曝光", value: $adj.exposure, range: -2...2,
                     format: { String(format: "%+.1f EV", $0) })
            paramRow("对比", value: $adj.contrast, range: 0.7...1.3,
                     format: { String(format: "%.2f", $0) })
            paramRow("饱和", value: $adj.saturation, range: 0...2,
                     format: { String(format: "%.2f", $0) })
            paramRow("光圈", value: $adj.aperture, range: 1.4...16,
                     format: { String(format: "ƒ/%.1f", $0) },
                     resetValue: FilmAdjustments().aperture)
            Divider().overlay(Color.appFill.opacity(0.15)).padding(.vertical, 3)
            paramRow("Halation", value: $adj.halation, range: 0...1, format: percent)
            paramRow("暗角", value: $adj.vignette, range: 0...1, format: percent)
            paramRow("漏光", value: $adj.lightLeak, range: 0...1, format: percent)
            Divider().overlay(Color.appFill.opacity(0.15)).padding(.vertical, 3)
            Button {
                adj = FilmAdjustments()
                Haptics.impact(.medium)
            } label: {
                Label("重置参数", systemImage: "arrow.counterclockwise")
                    .font(.footnote)
                    .lineLimit(1)
            }
            .foregroundStyle(Color.sunset)
            .frame(height: 30)
            .padding(.top, 2)
        }
        .foregroundStyle(Color.appPrimaryText)
    }

    private func percent(_ v: Double) -> String {
        "\(Int((min(max(v, 0), 1) * 100).rounded()))"
    }

    /// 紧凑滑杆行：行高 28、标签 footnote、数值 caption2，
    /// 标签/数值固定宽度且单行缩放，文字不重叠；防误触沿用 GuardedSlider
    private func paramRow(_ title: String, value: Binding<Double>,
                          range: ClosedRange<Double>,
                          format: @escaping (Double) -> String,
                          resetValue: Double? = nil) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.footnote)
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: 68, alignment: .leading)
            GuardedSlider(value: value, range: range)
                .frame(height: 28)
            Text(format(value.wrappedValue))
                .font(.caption2.monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(Color.appPrimaryText.opacity(0.75))
                .frame(width: 46, alignment: .trailing)
            if let resetValue {
                Button {
                    value.wrappedValue = resetValue
                    Haptics.impact(.light)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(abs(value.wrappedValue - resetValue) < 0.01
                                         ? Color.appPrimaryText.opacity(0.35) : Color.sunset)
                        .frame(width: 28, height: 28)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(abs(value.wrappedValue - resetValue) < 0.01)
                .accessibilityLabel("\(title)恢复默认")
            }
        }
        .frame(height: 28)
    }

    // MARK: 渲染与保存

    /// 防抖渲染：参数滑动时取消上一帧，预览降采样到 1400px 宽
    private func scheduleRender() {
        renderTask?.cancel()
        let base = baseImage
        let currentStock = stock, currentAdj = adj, lut = cubeLUT
        let zoomed = editScale > 1.01
        renderTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            var image = base
            // 放大看颗粒时升采样渲染，细节真实不糊
            let maxWidth: CGFloat = zoomed ? 2600 : 1400
            if image.extent.width > maxWidth {
                let scale = maxWidth / image.extent.width
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            let processed = FilmProcessor.shared.process(
                image, stock: currentStock, adj: currentAdj, cubeLUT: lut, seed: 42,
                depth: capture.depthImage, portraitMatte: capture.portraitMatteImage, hairMatte: capture.hairMatteImage, glassesMatte: capture.glassesMatteImage, focusPoint: capture.focusPoint)
            guard !Task.isCancelled,
                  let cg = FilmProcessor.shared.context.createCGImage(
                    processed, from: processed.extent) else { return }
            let ui = UIImage(cgImage: cg)
            await MainActor.run { previewImage = ui }
        }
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
        let currentStock = stock, currentAdj = adj, lut = cubeLUT
        let liveURL = capture.liveURL
        // RAW 模式必存原片：编辑只生成新成片，RAW 数据原样保存、永不被覆盖
        let rawData = capture.rawData
        Task.detached(priority: .userInitiated) {
            // 编辑页原生无修改（未选滤镜/水印/光圈、未裁切、
            // 无 RAW 底图差异）直通原文件，不重编码掉画质
            if currentAdj.originalMode, currentAdj.sharpeningEnabled,
               currentAdj.markStyle == .off, currentAdj.aperture >= 7.9,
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
                        filterName: nil, metadata: nil)
                    await MainActor.run {
                        isSaving = false
                        Haptics.success()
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
                seed: CGFloat.random(in: 0...100), depth: capture.depthImage, portraitMatte: capture.portraitMatteImage, hairMatte: capture.hairMatteImage, glassesMatte: capture.glassesMatteImage, focusPoint: capture.focusPoint)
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
                    // 相机/镜头/ISO/焦距/EV/光圈/快门写回成片 EXIF
                    metadata: capture.metadata)
                await MainActor.run {
                    isSaving = false
                    Haptics.success()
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
    @State private var cellFrames: [String: CGRect] = [:]
    @State private var dragSelecting = false
    @State private var dragAnchorIndex: Int?
    @State private var dragSelectMode = true
    @State private var dragBaseSelection: Set<String> = []
    @State private var albumPullStartOffsetY: CGFloat?
    @State private var albumPullOffset: CGFloat = 0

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
            .background(Color.sunset, in: Capsule())
        }
        .disabled(isExportingBatch || selectedPaths.isEmpty)
        .opacity(selectedPaths.isEmpty && !isExportingBatch ? 0.4 : 1)
        .accessibilityLabel("导出所选照片到系统相册")
        }
        .padding(.horizontal, 16)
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
                            .onTapGesture {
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
            .coordinateSpace(name: "albumGrid")
            .onPreferenceChange(AlbumCellFrameKey.self) { cellFrames = $0 }
            .scrollDisabled(dragSelecting)
            .gesture(dragSelectGesture(proxy: proxy))
            }
            // 网格下方空白区也属 ScrollView 区域，下拉手势可达
            .background(Color.black)
            .contentShape(Rectangle())
        }
    }

    /// 长按滑动拖选（系统相册式）：长按进多选并定锚点，
    /// 滑动划过范围整段选/取消，近边缘自动滚动，震动反馈。
    private func dragSelectGesture(proxy: ScrollViewProxy) -> some Gesture {
        LongPressGesture(minimumDuration: 0.35)
            .sequenced(before: DragGesture(minimumDistance: 0,
                                          coordinateSpace: .named("albumGrid")))
            .onChanged { value in
                guard !isExportingBatch else { return }
                switch value {
                case .second(true, let drag?):
                    if !dragSelecting {
                        guard let index = indexAt(drag.startLocation)
                        else { return }
                        dragSelecting = true
                        isSelecting = true
                        dragAnchorIndex = index
                        dragSelectMode = !selectedPaths.contains(items[index].path)
                        dragBaseSelection = selectedPaths
                        applyDragSelection(to: index)
                        Haptics.impact(.medium)
                    } else if let index = indexAt(drag.location) {
                        applyDragSelection(to: index)
                    }
                    autoScrollIfNeeded(location: drag.location, proxy: proxy)
                default:
                    break
                }
            }
            .onEnded { _ in
                dragSelecting = false
                dragAnchorIndex = nil
            }
    }

    private func indexAt(_ point: CGPoint) -> Int? {
        // frame 表在网格坐标系；找不到精确格子时取最近中心
        if let hit = cellFrames.first(where: { $0.value.contains(point) }),
           let index = items.firstIndex(where: { $0.path == hit.key }) {
            return index
        }
        var best: (Int, CGFloat)?
        for (path, frame) in cellFrames {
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
        let frames = cellFrames.values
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
                guard !isSelecting, !isExportingBatch else { return }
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
                guard !isSelecting, !isExportingBatch,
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
            if ok > 0 { Haptics.success() }
            await load()
        }
    }

    private func load() async {
        let fetched: [URL] = await Task.detached(priority: .userInitiated) {
            PhotoSaver.AppAlbum.listItems()
                .filter { Self.imageExtensions.contains($0.pathExtension.lowercased()) }
                .sorted { lhs, rhs in
                    let l = (try? lhs.resourceValues(
                        forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate ?? .distantPast
                    let r = (try? rhs.resourceValues(
                        forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate ?? .distantPast
                    return l > r
                }
        }.value
        items = fetched
        isLoading = false
        // 刷新后清掉已不存在的选中项；相册空了自动退出多选
        selectedPaths.formIntersection(Set(fetched.map(\.path)))
        if fetched.isEmpty { exitSelection() }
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
                    toast = "这张照片无法读取，请重试"
                    return
                }
                let isRaw = rawData != nil
                    || (data.count > 4 && (data[0] == 0x49 && data[1] == 0x49
                                           || data[0] == 0x4D && data[1] == 0x4D))
                editingCapture = CapturedPhoto(
                    orientedImage: ci,
                    rawData: rawData,
                    liveURL: liveCopy,
                    size: ci.extent.size,
                    isRAW: isRaw,
                    // 原图 EXIF GPS 读回，编辑保存时写回新成片
                    location: PhotoSaver.gpsLocation(from: data),
                    // 原图相机/镜头参数读回，编辑保存不丢
                    metadata: PhotoSaver.imageProperties(from: data) ?? [:],
                    originalData: data,
                    originalDataIsDisplayReady: true)
            }
        }
    }
}

/// 相册网格缩略图：ImageIO 降采样异步加载；RAW/Live 伴随文件角标；
/// 多选模式右上角选择圈（选中落日橙黄填充对勾+描边，未选玻璃空圈）
private struct AlbumThumbnailView: View {
    let url: URL
    var isOpening: Bool = false
    var isSelecting: Bool = false
    var isSelected: Bool = false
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
                        .liquidGlass(cornerRadius: 999)
                        .padding(5)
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
                if let cached = AlbumImageCache.image(url: target,
                                                      maxPixelSize: 360) {
                    image = cached
                } else if image == nil {
                    let loaded = await Task.detached(priority: .utility) {
                        ExportImageNormalizer.downsampledImage(
                            url: target, maxPixelSize: 360)
                    }.value
                    if let loaded {
                        AlbumImageCache.store(loaded, url: target,
                                              maxPixelSize: 360)
                    }
                    image = loaded
                }
                let base = target.deletingPathExtension()
                hasRaw = FileManager.default.fileExists(
                    atPath: base.appendingPathExtension("DNG").path)
                hasLive = FileManager.default.fileExists(
                    atPath: base.appendingPathExtension("MOV").path)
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
                                if zoomed {
                                    zoomedIndex = index
                                } else if zoomedIndex == index {
                                    zoomedIndex = nil
                                }
                            },
                            onDismissOffsetChanged: { offset in
                                if index == currentIndex { dismissOffset = offset }
                            },
                            onDismiss: { dismiss() },
                            onSwipeUp: {
                                if index == currentIndex { openInfo() }
                            })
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
            chrome
            if showInfo {
                infoOverlay
            }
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
        Task.detached(priority: .userInitiated) {
            let loaded = PhotoInfo.load(url: url)
            await MainActor.run {
                // 滑太快时只认当前张的结果
                if currentURL == url { info = loaded }
            }
        }
    }

    /// 信息卡：底部升起，滤镜名置顶大字（快速对比），
    /// 下方拍摄参数行；下滑或点关闭收起。
    private var infoOverlay: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(info?.filterName ?? "滤镜未记录（旧照片）",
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
                    }
                    .accessibilityLabel("关闭信息")
                }
                if let info {
                    infoRow("文件", info.fileName
                            + (info.hasLive ? " · Live" : "")
                            + (info.hasRaw ? " · RAW" : ""))
                    infoRow("尺寸", info.sizeText)
                    if let date = info.dateText {
                        infoRow("时间", date)
                    }
                    if let params = info.paramsText {
                        infoRow("参数", params)
                    }
                    if let device = info.deviceText {
                        infoRow("设备", device)
                    }
                    if let gps = info.gpsText {
                        infoRow("位置", gps)
                    }
                } else {
                    ProgressView().tint(Color.appPrimaryText)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(18)
            .liquidGlass(cornerRadius: 28)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .gesture(DragGesture(minimumDistance: 24).onEnded { value in
                if value.translation.height > 50 { showInfo = false }
            })
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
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
                }
                .accessibilityLabel("照片信息（也可上滑打开）")
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.red)
                        .frame(width: 40, height: 40)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(currentURL == nil)
                .accessibilityLabel("删除这张照片")
                if urls.count > 1 {
                    Text("\(currentIndex + 1) / \(urls.count)")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .liquidGlass(cornerRadius: 999)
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
                        .background(Color.sunset, in: Capsule())
                }
                .disabled(currentURL == nil)
                .accessibilityLabel("编辑这张照片")
            }
            .opacity(dismissOffset > 8 ? 0.25 : 1)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .confirmationDialog("删除这张照片？",
                            isPresented: $showDeleteConfirm,
                            titleVisibility: .visible) {
            Button("删除（含 Live/RAW 配对）", role: .destructive) {
                if let currentURL {
                    PhotoSaver.AppAlbum.delete(urls: [currentURL])
                }
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删 APP 相册里的副本，系统相册不受影响")
        }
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
private struct PhotoViewerPage: View {
    let url: URL
    var isCurrent: Bool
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
    private var liveURL: URL? {
        let candidate = url.deletingPathExtension()
            .appendingPathExtension("MOV")
        return FileManager.default.fileExists(atPath: candidate.path)
            ? candidate : nil
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear
                if livePlaying, let livePlayer {
                    VideoPlayer(player: livePlayer)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                } else if let image {
                    Image(uiImage: image)
                        .resizable().scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(scale)
                        .offset(x: offset.width,
                                y: offset.height + dismissOffset)
                        .simultaneousGesture(dragGesture(
                            container: geo.size, image: image))
                        .simultaneousGesture(magnificationGesture(
                            container: geo.size, image: image))
                        .onTapGesture(count: 2) { toggleZoom() }
                        .gesture(livePressGesture)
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
        .task(id: url.path) { await loadImage() }
        .onChange(of: isCurrent) { _, current in
            // 滑走即复位：回来是 1 倍全图，分页锁也随之释放
            if !current { resetZoom(); stopLive() }
        }
        .onDisappear { stopLive() }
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

    private func stopLive() {
        livePlayer?.pause()
        livePlaying = false
    }

    private func resetZoom() {
        scale = 1
        baseScale = 1
        offset = .zero
        baseOffset = .zero
        dismissOffset = 0
        onZoomChanged(false)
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
                onZoomChanged(scale > 1.01)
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
                    onZoomChanged(false)
                } else {
                    baseOffset = offset
                    onZoomChanged(true)
                }
            }
    }

    private func dragGesture(container: CGSize, image: UIImage) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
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
        onZoomChanged(scale > 1.01)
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
        let target = url
        if let cached = AlbumImageCache.image(url: target,
                                              maxPixelSize: 2600) {
            image = cached
            return
        }
        let loaded = await Task.detached(priority: .userInitiated) {
            // 看图降采样到 2600px：放大看细节够用，不把 48MP 全图进内存；
            // 分页只预载相邻页，左右滑不卡也不爆内存
            ExportImageNormalizer.downsampledImage(url: target, maxPixelSize: 2600)
        }.value
        if let loaded {
            AlbumImageCache.store(loaded, url: target, maxPixelSize: 2600)
        }
        image = loaded
        loadFailed = loaded == nil
    }
}

/// 相册上滑信息卡数据：滤镜名（EXIF UserComment，保存时写入）
/// + 系统相册式拍摄参数。后台线程 load，主线程展示。
struct PhotoInfo {
    var fileName: String
    var filterName: String?
    var sizeText: String
    var dateText: String?
    var paramsText: String?
    var deviceText: String?
    var gpsText: String?
    var hasLive: Bool
    var hasRaw: Bool

    static func load(url: URL) -> PhotoInfo? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let base = url.deletingPathExtension()
        var info = PhotoInfo(
            fileName: url.lastPathComponent,
            filterName: PhotoSaver.userComment(from: data),
            sizeText: "",
            dateText: nil, paramsText: nil, deviceText: nil,
            gpsText: nil,
            hasLive: FileManager.default.fileExists(
                atPath: base.appendingPathExtension("MOV").path),
            hasRaw: FileManager.default.fileExists(
                atPath: base.appendingPathExtension("DNG").path))
        let sizeMB = Double(data.count) / 1_000_000
        var sizeParts: [String] = []
        var props: [CFString: Any] = [:]
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let dict = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
               as? [CFString: Any] {
            props = dict
        }
        if let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           w > 0, h > 0 {
            sizeParts.append("\(w) × \(h)")
            sizeParts.append(String(format: "%.0f MP",
                                    Double(w * h) / 1_000_000))
        }
        sizeParts.append(String(format: "%.1f MB", sizeMB))
        info.sizeText = sizeParts.joined(separator: " · ")

        let exif = (props[kCGImagePropertyExifDictionary]
                        as? [CFString: Any]) ?? [:]
        let tiff = (props[kCGImagePropertyTIFFDictionary]
                        as? [CFString: Any]) ?? [:]
        if let dt = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            // EXIF "yyyy:MM:dd HH:mm:ss" -> 易读
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
            if let date = parser.date(from: dt) {
                let out = DateFormatter()
                out.locale = Locale(identifier: "zh_CN")
                out.dateFormat = "yyyy年M月d日 HH:mm"
                info.dateText = out.string(from: date)
            } else {
                info.dateText = dt
            }
        }
        var params: [String] = []
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings]
                        as? [NSNumber])?.first {
            params.append("ISO \(iso.intValue)")
        }
        if let focal = (exif[kCGImagePropertyExifFocalLength]
                            as? NSNumber)?.doubleValue, focal > 0 {
            params.append(String(format: "%.0f mm", focal))
        }
        if let ev = (exif[kCGImagePropertyExifExposureBiasValue]
                        as? NSNumber)?.doubleValue, ev != 0 {
            params.append(String(format: "%+.1f ev", ev))
        }
        if let f = (exif[kCGImagePropertyExifFNumber]
                        as? NSNumber)?.doubleValue, f > 0 {
            params.append(String(format: "ƒ%.2g", f))
        }
        if let t = (exif[kCGImagePropertyExifExposureTime]
                        as? NSNumber)?.doubleValue, t > 0 {
            params.append(t >= 1
                ? String(format: "%.1f s", t)
                : "1/\(Int((1 / t).rounded())) s")
        }
        info.paramsText = params.isEmpty ? nil
            : params.joined(separator: " · ")
        let make = tiff[kCGImagePropertyTIFFMake] as? String
        let model = tiff[kCGImagePropertyTIFFModel] as? String
        info.deviceText = [make, model].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " ")
        if info.deviceText?.isEmpty == true { info.deviceText = nil }
        if let loc = PhotoSaver.gpsLocation(from: data) {
            info.gpsText = String(
                format: "%.5f, %.5f",
                loc.coordinate.latitude, loc.coordinate.longitude)
        }
        return info
    }
}
