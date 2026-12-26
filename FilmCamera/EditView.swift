import SwiftUI
import CoreImage
import Photos
import UIKit

/// 拍后编辑页：RAW/JPEG/相册导入统一入口。
/// 布局固定：图片占页面 2/3 高度，完整可见），下半为固定高度
/// 面板、内容在面板内滚动，面板不会拉大盖图；顶栏与保存按钮固定。
/// 可重新选择相机/风格（阵容来自 FilmStock.all，不硬编码），调节
/// 颗粒（大小随强度联动）、曝光、对比、饱和、halation、暗角、
/// 漏光、日期戳，实时预览后保存到相册。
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
    @State private var showsSaveOptions = false
    enum SaveDestination { case system, app, both }
    @State private var toast: String?
    @State private var renderTask: Task<Void, Never>?
    /// 底部图标栏当前面板：风格/质感/调整（原生相册编辑式）
    @State private var panelTab: EditPanelTab = .style
    /// 风格面板内是否显示「自定义」二维调色板
    @State private var showsPalette = false
    /// 玻璃形变命名空间（面板切换液态形变）
    @Namespace private var glassNamespace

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
            // RAW 解码偏暗，补曝光接近原相机亮度
            decoded = output.oriented(forExifOrientation: orientation)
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
        LiquidGlassContainer(spacing: 20) {
        GeometryReader { geo in
            // 图片至少占页面 2/3 高度，调整效果一眼可见；顶栏浮在图上
            // 并留安全区内边距不被刘海遮挡；下边统一高度面板
            // （风格/质感/调整/调色盘共用，内部滚动）+ 底栏。
            let spacing: CGFloat = 8
            let tabHeight: CGFloat = 56
            let previewHeight = geo.size.height * 2 / 3
            let panelHeight = max(120, geo.size.height - previewHeight
                                      - tabHeight - spacing * 2 - 12)
            ZStack {
                LinearGradient(colors: [Color(red: 0.05, green: 0.05, blue: 0.09),
                                        Color(red: 0.02, green: 0.02, blue: 0.04)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                VStack(spacing: spacing) {
                    preview(height: previewHeight)
                        .overlay(alignment: .top) {
                            // 顶栏固定：锚在预览顶部安全区内，固定高度，
                            // 切换面板/调色盘/滚动都不参与布局、永不移动
                            topBar
                                .frame(height: 36)
                                .padding(.horizontal, 12)
                                .padding(.top, max(geo.safeAreaInsets.top, 8))
                        }
                        .zIndex(10)
                    panel(height: panelHeight)
                    NativeEditTabBar(selection: $panelTab)
                        .frame(height: tabHeight)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
            }
        }
        }
        .confirmationDialog("保存到哪里", isPresented: $showsSaveOptions,
                            titleVisibility: .visible) {
            Button("系统相册") { save(to: .system) }
            Button("APP 内相册") { save(to: .app) }
            Button("两者都保存") { save(to: .both) }
            Button("取消", role: .cancel) {}
        }
        .onAppear { scheduleRender() }
        .onChange(of: stock) { _, _ in scheduleRender() }
        .onChange(of: adj) { _, _ in scheduleRender() }
        .onChange(of: adj.grain) { _, newValue in
            let linked = 0.3 + 0.5 * min(max(newValue, 0), 1)
            if abs(adj.grainSize - linked) > 0.001 { adj.grainSize = linked }
        }
    }

    // MARK: 顶栏（取消玻璃胶囊 / 面板名 / 完成黄色胶囊，原生式）

    /// 取消/保存固定位置：左右按钮固定 64×32 尺寸贴边，标题居中叠放
    /// （标题文字变化不推挤按钮），保存中转圈与「保存」同尺寸不跳动；
    /// 顶栏不参与面板切换动画，位置恒定、不被遮挡。
    private var topBar: some View {
        ZStack {
            Text(showsPalette && panelTab == .style ? "自定义" : panelTab.label)
                .font(.subheadline.bold()).foregroundStyle(.white.opacity(0.85))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: 140)
            HStack {
                Button {
                    if showsPalette && panelTab == .style {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            showsPalette = false
                        }
                    } else {
                        dismiss()
                    }
                } label: {
                    Text("取消").font(.footnote.bold()).foregroundStyle(.white)
                        .lineLimit(1)
                        .frame(width: 64, height: 32)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(isSaving)
                Spacer(minLength: 8)
                Button { showsSaveOptions = true } label: {
                    Group {
                        if isSaving {
                            ProgressView().tint(.black)
                        } else {
                            Text("保存").font(.footnote.bold()).foregroundStyle(.black)
                                .lineLimit(1)
                        }
                    }
                    .frame(width: 64, height: 32)
                    .background(Color.sunset, in: Capsule())
                }
                .disabled(isSaving)
            }
        }
        .frame(height: 36)
        .animation(nil, value: showsPalette)
        .animation(nil, value: panelTab)
        .animation(nil, value: isSaving)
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
                    .transition(.opacity)
            } else {
                ScrollView(showsIndicators: true) {
                    panelContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .frame(height: height)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .liquidGlass(cornerRadius: 26)
        .glassMorphID("editPanel", in: glassNamespace)
    }

    @ViewBuilder
    private var panelContent: some View {
        switch panelTab {
        case .style:
            VStack(spacing: 8) {
                StyleThumbnailStrip(
                    stock: $stock, adj: adj, cubeCache: cubeCache,
                    baseImage: baseImage,
                    onCustomize: {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            showsPalette = true
                        }
                    })
                // 模拟强度只留这一处入口（调整页的重复行已删）
                HStack(spacing: 8) {
                    Text("模拟强度").font(.footnote).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(width: 68, alignment: .leading)
                    GuardedSlider(value: $adj.strength, range: 0...1)
                        .frame(height: 28)
                    Text("\(Int((min(max(adj.strength, 0), 1) * 100).rounded()))")
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1)
                        .foregroundStyle(.white.opacity(0.75))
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
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .liquidGlass(cornerRadius: 18)
                }
            }
        }
    }

    // MARK: 预览（降采样渲染，保证滑动参数不卡）

    /// 图片固定占页面 2/3 高度（由 body 传入），完整 scaledToFit
    /// 显示、不被面板遮挡；提示语以浮层叠在图上，不占布局高度、不挤压任何控件
    private func preview(height: CGFloat) -> some View {
        ZStack {
            Color.black.opacity(0.5)
            if let previewImage {
                Image(uiImage: previewImage)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .overlay(alignment: .bottomLeading) {
            Text(adj.originalMode ? "原片 · 无模拟" : "\(stock.cameraName) \(stock.name) · \(adj.texture.label)质感\(adj.grainEnabled && adj.texture != .grain ? " · 颗粒" : "")")
                .font(.caption2.bold()).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .liquidGlass(cornerRadius: 999)
                .padding(10)
        }
        .overlay(alignment: .top) {
            if let toast {
                Text(toast)
                    .font(.caption).foregroundStyle(.white)
                    .lineLimit(2).multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .liquidGlass(cornerRadius: 999)
                    // 提示语在固定顶栏下方，不遮挡取消/保存
                .padding(.horizontal, 16).padding(.top, 56)
            }
        }
    }

    // MARK: 质感+颗粒（与拍摄页同一原生形式）

    private var texturePanel: some View {
        // 玻璃底与内边距由固定高度面板容器统一提供，这里只排内容
        VStack(alignment: .leading, spacing: 8) {
            Label("质感", systemImage: "camera.aperture")
                .font(.footnote.bold()).foregroundStyle(.white)
                .lineLimit(1)
            TextureControlsView(adj: $adj)
        }
    }

    // MARK: 参数面板（数值实时显示，紧凑行高；玻璃底由面板容器提供）
    //
    // 精简后只保留：曝光/对比/饱和/光圈、颗粒（一根滑杆）、
    // Halation/暗角/漏光、原片/锐化/日期戳/水印开关、重置。
    // 模拟强度只在风格页调，不在此重复。

    /// 颗粒合并为一根滑杆：0 = 关颗粒，>0 开颗粒；
    /// 大小随强度联动写回（grainSize = 0.3 + 0.5 * grain），
    /// 质感页颗粒档改强度时由 body 的 onChange 同步同一公式。
    private var grainBinding: Binding<Double> {
        Binding(
            get: { adj.grainEnabled ? min(max(adj.grain, 0), 1) : 0 },
            set: { newValue in
                let v = min(max(newValue, 0), 1)
                adj.grain = v
                adj.grainSize = 0.3 + 0.5 * v
                adj.grainEnabled = v > 0.01
            })
    }

    /// 清晰/锐化合并为一个锐化开关：开 = sharpeningEnabled 且清掉
    /// clarity（避免柔和/清晰与锐化互相打架）；关 = 两者都关，
    /// 但保留负 clarity 的柔和效果。拍摄页带来的正 clarity 也显示为开。
    private var sharpeningBinding: Binding<Bool> {
        Binding(
            get: { adj.sharpeningEnabled || adj.clarity > 0.2 },
            set: { on in
                adj.sharpeningEnabled = on
                adj.clarity = on ? 0 : min(adj.clarity, 0)
            })
    }

    private var parameterPanel: some View {
        VStack(spacing: 2) {
            paramRow("曝光", value: $adj.exposure, range: -2...2,
                     format: { String(format: "%+.1f EV", $0) })
            paramRow("对比", value: $adj.contrast, range: 0.7...1.3,
                     format: { String(format: "%.2f", $0) })
            paramRow("饱和", value: $adj.saturation, range: 0...2,
                     format: { String(format: "%.2f", $0) })
            paramRow("光圈", value: $adj.aperture, range: 1.4...16,
                     format: { String(format: "ƒ/%.1f", $0) })
            Divider().overlay(.white.opacity(0.15)).padding(.vertical, 3)
            paramRow("颗粒", value: grainBinding, range: 0...1, format: percent)
            paramRow("Halation", value: $adj.halation, range: 0...1, format: percent)
            paramRow("暗角", value: $adj.vignette, range: 0...1, format: percent)
            paramRow("漏光", value: $adj.lightLeak, range: 0...1, format: percent)
            Divider().overlay(.white.opacity(0.15)).padding(.vertical, 3)
            toggleRow("原片（关模拟直拍）", isOn: $adj.originalMode)
            toggleRow("锐化", isOn: sharpeningBinding)
            toggleRow("日期戳", isOn: $adj.dateStamp)
            toggleRow("水印", isOn: $adj.watermark)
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
        .foregroundStyle(.white)
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title).font(.footnote).lineLimit(1).minimumScaleFactor(0.8)
        }
        .tint(Color.sunset)
        .frame(height: 30)
    }

    private func percent(_ v: Double) -> String {
        "\(Int((min(max(v, 0), 1) * 100).rounded()))"
    }

    /// 紧凑滑杆行：行高 28、标签 footnote、数值 caption2，
    /// 标签/数值固定宽度且单行缩放，文字不重叠；防误触沿用 GuardedSlider
    private func paramRow(_ title: String, value: Binding<Double>,
                          range: ClosedRange<Double>,
                          format: @escaping (Double) -> String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.footnote)
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: 68, alignment: .leading)
            GuardedSlider(value: value, range: range)
                .frame(height: 28)
            Text(format(value.wrappedValue))
                .font(.caption2.monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 46, alignment: .trailing)
        }
        .frame(height: 28)
    }

    // MARK: 渲染与保存

    /// 防抖渲染：参数滑动时取消上一帧，预览降采样到 1400px 宽
    private func scheduleRender() {
        renderTask?.cancel()
        let base = baseImage
        let currentStock = stock, currentAdj = adj, lut = cubeLUT
        renderTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            var image = base
            let maxWidth: CGFloat = 1400
            if image.extent.width > maxWidth {
                let scale = maxWidth / image.extent.width
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            let processed = FilmProcessor.shared.process(
                image, stock: currentStock, adj: currentAdj, cubeLUT: lut, seed: 42)
            guard !Task.isCancelled,
                  let cg = FilmProcessor.shared.context.createCGImage(
                    processed, from: processed.extent) else { return }
            let ui = UIImage(cgImage: cg)
            await MainActor.run { previewImage = ui }
        }
    }

    private func save(to destination: SaveDestination) {
        guard !isSaving else { return }
        isSaving = true
        toast = "冲洗保存中…"
        let base = baseImage
        let currentStock = stock, currentAdj = adj, lut = cubeLUT
        let liveURL = capture.liveURL
        // RAW 模式必存原片：编辑只生成新成片，RAW 数据原样保存、永不被覆盖
        let rawData = capture.rawData
        Task.detached(priority: .userInitiated) {
            if destination != .app {
                guard await PhotoSaver.requestAuthorization() else {
                    await MainActor.run {
                        isSaving = false
                        toast = "相册权限未开启，请在系统设置里允许访问照片"
                    }
                    return
                }
            }
            let processed = FilmProcessor.shared.process(
                base, stock: currentStock, adj: currentAdj, cubeLUT: lut,
                seed: CGFloat.random(in: 0...100))
            guard let jpeg = FilmProcessor.shared.renderJPEG(
                processed,
                dateStamp: currentAdj.originalMode ? false : currentAdj.dateStamp,
                watermark: currentAdj.originalMode ? false : currentAdj.watermark) else {
                await MainActor.run {
                    isSaving = false
                    toast = "渲染失败，请重试"
                }
                return
            }
            do {
                if destination != .app {
                    try await PhotoSaver.save(stillJPEG: jpeg, liveMovieURL: liveURL,
                                              stock: currentStock, adj: currentAdj,
                                              cubeLUT: lut, rawData: rawData)
                }
                if destination != .system {
                    try Self.saveToAppAlbum(jpeg: jpeg, rawData: rawData)
                }
                await MainActor.run {
                    isSaving = false
                    Haptics.success()
                    toast = destination == .app ? "已保存到 APP 内相册"
                        : destination == .both ? "已保存到系统相册和 APP 内相册"
                        : "已保存到系统相册"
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
    /// APP 内相册：存 Documents/AppAlbum
    private static func saveToAppAlbum(jpeg: Data, rawData: Data?) throws {
        let dir = FileManager.default.urls(for: .documentDirectory,
                                           in: .userDomainMask)[0]
            .appendingPathComponent("AppAlbum", isDirectory: true)
        try FileManager.default.createDirectory(at: dir,
                                                withIntermediateDirectories: true)
        let base = PhotoSaver.nextBaseFilename()
        try jpeg.write(to: dir.appendingPathComponent("\(base).JPG"),
                       options: .atomic)
        if let rawData {
            try rawData.write(to: dir.appendingPathComponent("\(base).DNG"),
                              options: .atomic)
        }
    }
}

// MARK: - App 自带相册（网格选图 -> 编辑页，不跳系统相册）

/// 点拍摄页相册按钮进入：读取系统相册最近照片网格展示，
/// 点任意一张进编辑页（胶片/质感/颗粒/调整），保存为新照片回系统相册。
struct AlbumView: View {
    let cubeCache: [String: CubeLUT]
    let stock: FilmStock
    let adj: FilmAdjustments
    @Environment(\.dismiss) private var dismiss

    @State private var assets: [PHAsset] = []
    @State private var authStatus: PHAuthorizationStatus = .notDetermined
    @State private var isLoading = true
    @State private var editingCapture: CapturedPhoto?
    @State private var viewing: ViewingAsset?
    @State private var openingID: String?
    @State private var toast: String?

    private let columns = [GridItem(.flexible(), spacing: 3),
                           GridItem(.flexible(), spacing: 3),
                           GridItem(.flexible(), spacing: 3)]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                header
                content
                if let toast {
                    Text(toast).font(.footnote).foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2).multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }
            }
            .padding(.top, 10).padding(.bottom, 12)
        }
        .task { await load() }
        .fullScreenCover(item: $editingCapture) { capture in
            EditView(capture: capture, cubeCache: cubeCache, stock: stock, adj: adj)
        }
        .fullScreenCover(item: $viewing) { item in
            PhotoViewerView(asset: item.asset) {
                // 先关看图页，再进编辑页，避免两个全屏呈现冲突
                viewing = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    open(item.asset)
                }
            }
        }
        .onChange(of: editingCapture?.id) { _, newID in
            // 编辑保存返回后刷新网格，新照片出现在最前面
            if newID == nil { Task { await load(requestAuth: false) } }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            .accessibilityLabel("关闭相册")
            VStack(alignment: .leading, spacing: 2) {
                Text("相册").font(.headline).foregroundStyle(.white)
                Text("点照片先看大图，点「编辑」再调胶片、颗粒和参数")
                    .font(.caption2).foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var content: some View {
        if isLoading {
            Spacer()
            ProgressView().tint(.white)
            Spacer()
        } else if authStatus == .denied || authStatus == .restricted {
            Spacer()
            VStack(spacing: 14) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.white.opacity(0.8))
                Text("相册权限未开启，无法显示照片")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.85))
                Button("去系统设置开启") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.subheadline.bold()).foregroundStyle(.black)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(Color.sunset, in: Capsule())
            }
            .padding(28)
            Spacer()
        } else if assets.isEmpty {
            Spacer()
            Text("相册里还没有照片，先拍一张吧")
                .font(.subheadline).foregroundStyle(.white.opacity(0.7))
            Spacer()
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(assets, id: \.localIdentifier) { asset in
                        AlbumThumbnailView(asset: asset,
                                           isOpening: openingID == asset.localIdentifier)
                            .onTapGesture { viewing = ViewingAsset(asset: asset) }
                    }
                }
                .padding(.horizontal, 3)
            }
        }
    }

    private func load(requestAuth: Bool = true) async {
        if requestAuth {
            authStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        } else {
            authStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        }
        guard authStatus == .authorized || authStatus == .limited else {
            isLoading = false
            return
        }
        let fetched: [PHAsset] = await Task.detached(priority: .userInitiated) {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate",
                                                        ascending: false)]
            options.fetchLimit = 300
            let result = PHAsset.fetchAssets(with: .image, options: options)
            var list: [PHAsset] = []
            list.reserveCapacity(result.count)
            result.enumerateObjects { asset, _, _ in list.append(asset) }
            return list
        }.value
        assets = fetched
        isLoading = false
    }

    /// 点图：取原图数据（iCloud 照片允许联网下载）进编辑页
    private func open(_ asset: PHAsset) {
        guard openingID == nil else { return }
        openingID = asset.localIdentifier
        toast = nil
        Task {
            let data = await Self.imageData(for: asset)
            openingID = nil
            guard let data,
                  let ci = CIImage(data: data,
                                   options: [.applyOrientationProperty: true,
                                             .colorSpace: CGColorSpaceCreateDeviceRGB()]) else {
                toast = "这张照片无法读取，请重试"
                return
            }
            let isRaw = data.count > 4 && (data[0] == 0x49 && data[1] == 0x49
                                           || data[0] == 0x4D && data[1] == 0x4D)
            editingCapture = CapturedPhoto(orientedImage: ci,
                                           rawData: isRaw ? data : nil,
                                           liveURL: nil,
                                           size: ci.extent.size,
                                           isRAW: isRaw)
        }
    }

    private static func imageData(for asset: PHAsset) async -> Data? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        return await withCheckedContinuation { continuation in
            var resumed = false
            let lock = NSLock()
            PHImageManager.default().requestImageDataAndOrientation(
                for: asset, options: options) { data, _, _, _ in
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume { continuation.resume(returning: data) }
            }
        }
    }
}

/// 相册网格缩略图：异步加载，滑走取消，避免串图/卡顿
private struct AlbumThumbnailView: View {
    let asset: PHAsset
    var isOpening: Bool = false
    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID?

    var body: some View {
        // 固定方形单元格，图片填充裁切，网格不重合不跳动
        Color.white.opacity(0.08)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable().scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.white.opacity(0.35))
                }
            }
            .overlay {
                if isOpening {
                    ZStack {
                        Color.black.opacity(0.45)
                        ProgressView().tint(.white)
                    }
                }
            }
            .clipped()
            .contentShape(Rectangle())
        .onAppear { loadThumbnail() }
        .onDisappear {
            if let requestID {
                PHImageManager.default().cancelImageRequest(requestID)
            }
        }
    }

    private func loadThumbnail() {
        guard image == nil else { return }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        requestID = PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: 360, height: 360),
            contentMode: .aspectFill,
            options: options) { result, _ in
            guard let result else { return }
            DispatchQueue.main.async { image = result }
        }
    }
}

/// 相册看图项（PHAsset 非 Identifiable，包一层供 fullScreenCover）
private struct ViewingAsset: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}

/// 相册大图预览：先看图（可捏合放大），点「编辑」才进编辑页（Fu 要求）
private struct PhotoViewerView: View {
    let asset: PHAsset
    var onEdit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable().scaledToFit()
                    .scaleEffect(scale)
                    .gesture(MagnificationGesture()
                        .onChanged { scale = min(max(baseScale * $0, 1), 4) }
                        .onEnded { _ in baseScale = scale })
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            scale = scale > 1 ? 1 : 2
                            baseScale = scale
                        }
                    }
            } else {
                ProgressView().tint(.white)
            }
            VStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                    }
                    .accessibilityLabel("返回相册")
                    Spacer()
                }
                Spacer()
                Button { onEdit() } label: {
                    Label("编辑", systemImage: "slider.horizontal.3")
                        .font(.headline).foregroundStyle(.black)
                        .padding(.horizontal, 34).padding(.vertical, 13)
                        .background(Color.sunset, in: Capsule())
                }
                .accessibilityLabel("编辑这张照片")
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
        }
        .task { await loadImage() }
    }

    private func loadImage() async {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        let result: UIImage? = await withCheckedContinuation { continuation in
            var resumed = false
            let lock = NSLock()
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 1800, height: 1800),
                contentMode: .aspectFit,
                options: options) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if degraded { return }
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume { continuation.resume(returning: image) }
            }
        }
        image = result
    }
}
