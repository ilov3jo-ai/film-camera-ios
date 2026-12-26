import SwiftUI
import CoreImage
import UIKit

/// 拍后编辑页：RAW/JPEG/相册导入统一入口。
/// 可重新选择胶片影调，调节颗粒大小/强度、曝光、对比、饱和、
/// halation、暗角、漏光、日期戳，实时预览后保存到相册。
struct EditView: View {
    let capture: CapturedPhoto
    let cubeCache: [String: CubeLUT]
    @State var stock: FilmStock
    @State var adj: FilmAdjustments
    @Environment(\.dismiss) private var dismiss

    @State private var previewImage: UIImage?
    @State private var saveRawOriginal = true
    @State private var isSaving = false
    @State private var toast: String?
    @State private var renderTask: Task<Void, Never>?

    /// 编辑底图：RAW 优先用 CIRAWFilter 解码（保留宽容度），失败回退处理后图
    private var baseImage: CIImage {
        if let rawData = capture.rawData,
           let rawFilter = CIRAWFilter(imageData: rawData),
           let output = rawFilter.outputImage {
            return output.oriented(forExifOrientation: 1)
        }
        return capture.orientedImage
    }

    private var cubeLUT: CubeLUT? {
        guard let name = stock.cubeName else { return nil }
        return cubeCache[name]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Color(red: 0.05, green: 0.05, blue: 0.09),
                                        Color(red: 0.02, green: 0.02, blue: 0.04)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        preview
                        filmPicker
                        texturePanel
                        parameterPanel
                        if capture.rawData != nil {
                            Toggle(isOn: $saveRawOriginal) {
                                Label("同时保存 RAW 原片", systemImage: "doc.badge.gearshape")
                                    .font(.subheadline)
                            }
                            .tint(.orange)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .liquidGlass(cornerRadius: 22)
                        }
                        if let toast {
                            Text(toast).font(.footnote).foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            .navigationTitle(capture.isRAW ? "编辑 · RAW" : "编辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("保存") { save() }.bold()
                    }
                }
            }
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        }
        .onAppear { scheduleRender() }
        .onChange(of: stock) { _, _ in scheduleRender() }
        .onChange(of: adj) { _, _ in scheduleRender() }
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

    // MARK: 胶片影调选择（横滑，点选即实时预览）

    private var filmPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("胶片影调", systemImage: "film")
                .font(.subheadline.bold()).foregroundStyle(.white)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(FilmStock.all) { item in
                        Button {
                            stock = item
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            VStack(spacing: 5) {
                                Circle()
                                    .fill(LinearGradient(
                                        colors: item.isMonochrome
                                            ? [.white, .gray]
                                            : [.orange, Color(red: 0.85, green: 0.25, blue: 0.15)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(width: 42, height: 42)
                                    .overlay(Circle().strokeBorder(
                                        stock.id == item.id ? Color.yellow : .white.opacity(0.3),
                                        lineWidth: stock.id == item.id ? 2.5 : 1))
                                Text(item.name)
                                    .font(.caption2)
                                    .foregroundStyle(stock.id == item.id ? .yellow : .white.opacity(0.65))
                                    .lineLimit(1)
                            }
                            .frame(width: 74)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            Text(stock.note).font(.caption).foregroundStyle(.white.opacity(0.55))
        }
        .padding(16)
        .liquidGlass(cornerRadius: 26)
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
            Button {
                adj = FilmAdjustments()
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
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
        let rawData = (capture.rawData != nil && saveRawOriginal) ? capture.rawData : nil
        Task.detached(priority: .userInitiated) {
            _ = await PhotoSaver.requestAuthorization()
            let processed = FilmProcessor.shared.process(
                base, stock: currentStock, adj: currentAdj, cubeLUT: lut,
                seed: CGFloat.random(in: 0...100))
            guard let jpeg = FilmProcessor.shared.renderJPEG(
                processed, dateStamp: currentAdj.dateStamp) else {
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
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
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
