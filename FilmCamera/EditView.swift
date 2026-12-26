import SwiftUI
import CoreImage
import UIKit

/// 拍后编辑页：RAW/JPEG/相册导入统一入口。
/// 可重新选择胶片影调，调节颗粒大小/强度、曝光、对比、饱和、
/// halation、暗角、漏光、日期戳，实时预览后保存到相册。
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
            decoded = output.oriented(forExifOrientation: 1)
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
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.05, blue: 0.09),
                                    Color(red: 0.02, green: 0.02, blue: 0.04)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            Circle().fill(Color.orange.opacity(0.16)).frame(width: 300, height: 300)
                .blur(radius: 90).offset(x: -140, y: -330)
            Circle().fill(Color(red: 0.25, green: 0.45, blue: 0.95).opacity(0.14))
                .frame(width: 280, height: 280).blur(radius: 90).offset(x: 150, y: 360)

            VStack(spacing: 14) {
                topBar
                preview
                panel
                if let toast {
                    Text(toast).font(.footnote).foregroundStyle(.white.opacity(0.85))
                }
                NativeEditTabBar(selection: $panelTab)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        }
        .onAppear { scheduleRender() }
        .onChange(of: stock) { _, _ in scheduleRender() }
        .onChange(of: adj) { _, _ in scheduleRender() }
    }

    // MARK: 顶栏（取消玻璃胶囊 / 面板名 / 完成黄色胶囊，原生式）

    private var topBar: some View {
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
                Text("取消").font(.subheadline.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            .disabled(isSaving)
            Spacer()
            Text(showsPalette && panelTab == .style ? "自定义" : panelTab.label)
                .font(.headline).foregroundStyle(.white.opacity(0.85))
            Spacer()
            Button { save() } label: {
                if isSaving {
                    ProgressView().tint(.black)
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .background(Color.yellow, in: Capsule())
                } else {
                    Text("完成").font(.subheadline.bold()).foregroundStyle(.black)
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .background(Color.yellow, in: Capsule())
                }
            }
            .disabled(isSaving)
        }
    }

    // MARK: 面板切换（风格/质感/调整）

    @ViewBuilder
    private var panel: some View {
        switch panelTab {
        case .style:
            if showsPalette {
                PalettePadView(adj: $adj)
                    .padding(16)
                    .liquidGlass(cornerRadius: 30)
                    .glassMorphID("editPanel", in: glassNamespace)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                VStack(spacing: 12) {
                    StyleThumbnailStrip(
                        stock: $stock, adj: adj, cubeCache: cubeCache,
                        baseImage: baseImage,
                        onCustomize: {
                            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                showsPalette = true
                            }
                        })
                    HStack(spacing: 12) {
                        Text("影调强度").font(.subheadline).foregroundStyle(.white)
                            .frame(width: 76, alignment: .leading)
                        Slider(value: $adj.strength, in: 0...1).tint(.orange)
                        Text("\(Int((adj.strength * 100).rounded()))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 36, alignment: .trailing)
                    }
                }
                .padding(16)
                .liquidGlass(cornerRadius: 30)
                .glassMorphID("editPanel", in: glassNamespace)
            }
        case .texture:
            texturePanel
        case .adjust:
            ScrollView {
                VStack(spacing: 14) {
                    parameterPanel
                    if capture.rawData != nil {
                        // RAW 模式固定保存两张：胶片成片 + 原始 RAW（无效果）
                        Label("将保存两张：胶片成片 + RAW 原片（无效果，可后期重调）",
                              systemImage: "doc.on.doc")
                            .font(.subheadline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .liquidGlass(cornerRadius: 22)
                    }
                }
            }
        }
    }

    // MARK: 预览（降采样渲染，保证滑动参数不卡）

    private var preview: some View {
        ZStack {
            Color.black.opacity(0.5)
            if let previewImage {
                Image(uiImage: previewImage)
                    .resizable().scaledToFit()
            } else {
                ProgressView().tint(.white).padding(60)
            }
        }
        .frame(maxHeight: 430)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .overlay(alignment: .bottomLeading) {
            Text("\(stock.name) · \(adj.texture.label)质感\(adj.grainEnabled ? " · 颗粒" : "")")
                .font(.caption.bold()).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .liquidGlass(cornerRadius: 999)
                .padding(12)
        }
    }

    // MARK: 质感+颗粒（与拍摄页同一原生形式）

    private var texturePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("质感", systemImage: "camera.aperture")
                .font(.subheadline.bold()).foregroundStyle(.white)
            TextureControlsView(adj: $adj)
        }
        .padding(16)
        .liquidGlass(cornerRadius: 26)
        .glassMorphID("editPanel", in: glassNamespace)
    }

    // MARK: 参数面板（数值实时显示）

    private var parameterPanel: some View {
        VStack(spacing: 4) {
            paramRow("影调强度", value: $adj.strength, range: 0...1, format: percent)
            paramRow("曝光", value: $adj.exposure, range: -2...2,
                     format: { String(format: "%+.1f EV", $0) })
            paramRow("对比", value: $adj.contrast, range: 0.7...1.3,
                     format: { String(format: "%.2f", $0) })
            paramRow("饱和", value: $adj.saturation, range: 0...2,
                     format: { String(format: "%.2f", $0) })
            Divider().overlay(.white.opacity(0.15)).padding(.vertical, 6)
            paramRow("颗粒强度", value: $adj.grain, range: 0...1, format: percent)
            paramRow("颗粒大小", value: $adj.grainSize, range: 0...1, format: percent)
            paramRow("Halation", value: $adj.halation, range: 0...1, format: percent)
            paramRow("暗角", value: $adj.vignette, range: 0...1, format: percent)
            paramRow("漏光", value: $adj.lightLeak, range: 0...1, format: percent)
            Toggle(isOn: $adj.dateStamp) {
                Text("日期戳").font(.subheadline)
            }
            .tint(.orange)
            .padding(.top, 6)
            Toggle(isOn: $adj.watermark) {
                Text("水印").font(.subheadline)
            }
            .tint(.orange)
            Button {
                adj = FilmAdjustments()
                Haptics.impact(.medium)
            } label: {
                Label("重置参数", systemImage: "arrow.counterclockwise")
                    .font(.subheadline)
            }
            .foregroundStyle(.orange)
            .padding(.top, 8)
        }
        .foregroundStyle(.white)
        .padding(16)
        .liquidGlass(cornerRadius: 26)
        .glassMorphID("editPanel", in: glassNamespace)
    }

    private func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))" }

    private func paramRow(_ title: String, value: Binding<Double>,
                          range: ClosedRange<Double>,
                          format: @escaping (Double) -> String) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.subheadline).frame(width: 76, alignment: .leading)
            Slider(value: value, in: range).tint(.orange)
            Text(format(value.wrappedValue))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.vertical, 3)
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
            guard await PhotoSaver.requestAuthorization() else {
                await MainActor.run {
                    isSaving = false
                    toast = "相册权限未开启，请在系统设置里允许访问照片"
                }
                return
            }
            let processed = FilmProcessor.shared.process(
                base, stock: currentStock, adj: currentAdj, cubeLUT: lut,
                seed: CGFloat.random(in: 0...100))
            guard let jpeg = FilmProcessor.shared.renderJPEG(
                processed, dateStamp: currentAdj.dateStamp,
                watermark: currentAdj.watermark) else {
                await MainActor.run {
                    isSaving = false
                    toast = "渲染失败，请重试"
                }
                return
            }
            do {
                try await PhotoSaver.save(stillJPEG: jpeg, liveMovieURL: liveURL,
                                          stock: currentStock, adj: currentAdj,
                                          cubeLUT: lut, rawData: rawData)
                await MainActor.run {
                    isSaving = false
                    Haptics.success()
                    dismiss()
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
