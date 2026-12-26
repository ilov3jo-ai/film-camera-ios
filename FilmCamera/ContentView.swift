import SwiftUI
import AVFoundation
import CoreImage
import MetalKit
import PhotosUI

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @State private var stock: FilmStock = FilmStock.all[0]
    @State private var adj = FilmAdjustments()
    @State private var showAdjust = false
    @State private var toast: String?
    @State private var pickerItem: PhotosPickerItem?
    @State private var cubeCache: [String: CubeLUT] = [:]
    @State private var focusPoint: CGPoint?

    private var cubeLUT: CubeLUT? {
        guard let name = stock.cubeName else { return nil }
        return cubeCache[name]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                preview
                stockBar
                controls
            }
            if let toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.footnote).padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 150)
                }
                .transition(.opacity)
            }
        }
        .onAppear {
            loadCubeLUTs()
            camera.onCapture = { _, liveURL, _ in
                handleCapture(liveURL: liveURL)
            }
            Task { _ = await PhotoSaver.requestAuthorization() }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { await importPhoto(item) }
        }
        .sheet(isPresented: $showAdjust) { adjustSheet }
        .alert("提示", isPresented: .constant(camera.errorMessage != nil)) {
            Button("好") { camera.errorMessage = nil }
        } message: { Text(camera.errorMessage ?? "") }
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 18) {
            Button {
                camera.flashMode = camera.flashMode == .off ? .on
                    : (camera.flashMode == .on ? .auto : .off)
            } label: {
                Image(systemName: camera.flashMode == .off ? "bolt.slash.fill" : "bolt.fill")
                    .foregroundStyle(camera.flashMode == .off ? .gray : .yellow)
            }
            Button {
                camera.livePhotoEnabled.toggle()
                showToast(camera.livePhotoEnabled ? "Live Photo 开" : "Live Photo 关")
            } label: {
                Image(systemName: camera.livePhotoEnabled ? "livephoto" : "livephoto.slash")
                    .foregroundStyle(camera.livePhotoEnabled ? .yellow : .gray)
            }
            Spacer()
            VStack(spacing: 1) {
                Text(stock.name).font(.headline)
                Text("HDR · \(camera.maxPhotoSizeText)")
                    .font(.caption2).foregroundStyle(.gray)
            }
            Spacer()
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Image(systemName: "photo.on.rectangle")
            }
            Button { showAdjust = true } label: {
                Image(systemName: "slider.horizontal.3")
            }
        }
        .font(.title3)
        .foregroundStyle(.white)
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    // MARK: 取景

    private var preview: some View {
        GeometryReader { geo in
            ZStack {
                FilmPreviewView(camera: camera, stock: stock, adj: adj, cubeLUT: cubeLUT)
                if let focusPoint {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.yellow, lineWidth: 1.5)
                        .frame(width: 72, height: 72)
                        .position(focusPoint)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                focusPoint = location
                camera.focus(at: CGPoint(x: location.x / geo.size.width,
                                         y: location.y / geo.size.height))
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { focusPoint = nil }
            }
            .gesture(MagnificationGesture()
                .onChanged { value in camera.setZoom(max(1, value)) })
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
    }

    // MARK: 胶片选择

    private var stockBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(FilmStock.all) { item in
                    Button {
                        stock = item
                        showToast("\(item.name) · \(item.note)")
                    } label: {
                        VStack(spacing: 3) {
                            Circle()
                                .fill(item.isMonochrome ? Color.gray : Color.orange)
                                .frame(width: 34, height: 34)
                                .overlay(Circle().stroke(
                                    stock.id == item.id ? Color.yellow : Color.clear, lineWidth: 2))
                            Text(item.name)
                                .font(.caption2)
                                .foregroundStyle(stock.id == item.id ? .yellow : .gray)
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }

    // MARK: 底部控制

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sun.min").foregroundStyle(.gray)
                Slider(value: Binding(
                    get: { Double(camera.exposureBias) },
                    set: { camera.setExposureBias(Float($0)) }), in: -2...2)
                Image(systemName: "sun.max").foregroundStyle(.gray)
            }
            .padding(.horizontal, 24)

            HStack {
                Text(camera.lastCaptureInfo)
                    .font(.caption).foregroundStyle(.gray)
                    .frame(width: 110, alignment: .leading)
                Spacer()
                Button { camera.capturePhoto() } label: {
                    ZStack {
                        Circle().stroke(Color.white, lineWidth: 4).frame(width: 76, height: 76)
                        Circle().fill(Color.white).frame(width: 62, height: 62)
                    }
                }
                Spacer()
                Button { camera.switchCamera() } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                        .font(.title2).foregroundStyle(.white)
                }
                .frame(width: 110, alignment: .trailing)
            }
            .padding(.horizontal, 28).padding(.bottom, 18)
        }
    }

    // MARK: 调节面板

    private var adjustSheet: some View {
        NavigationStack {
            Form {
                Section("胶片强度") {
                    sliderRow("总强度", value: $adj.strength)
                }
                Section("质感") {
                    sliderRow("颗粒", value: $adj.grain)
                    sliderRow("Halation 高光红晕", value: $adj.halation)
                    sliderRow("暗角", value: $adj.vignette)
                    sliderRow("漏光", value: $adj.lightLeak)
                }
                Section {
                    Toggle("日期戳", isOn: $adj.dateStamp)
                }
                Section("关于") {
                    Text("预设为按胶片特性做的曲线/矩阵近似，非官方 LUT。把开源 .cube 放进 LUTs 文件夹即可替换，见 README。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(stock.name)
            .toolbar { Button("完成") { showAdjust = false } }
        }
        .presentationDetents([.medium, .large])
    }

    private func sliderRow(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title).frame(width: 130, alignment: .leading)
            Slider(value: value, in: 0...1)
            Text("\(Int(value.wrappedValue * 100))").font(.caption).frame(width: 32)
        }
    }

    // MARK: 业务

    private func loadCubeLUTs() {
        for item in FilmStock.all {
            if let name = item.cubeName, let lut = CubeLUT.load(named: name) {
                cubeCache[name] = lut
            }
        }
    }

    private func handleCapture(liveURL: URL?) {
        guard let original = camera.pendingOrientedImage else { return }
        let currentStock = stock, currentAdj = adj, lut = cubeLUT
        showToast("冲洗中…")
        Task.detached(priority: .userInitiated) {
            let processed = FilmProcessor.shared.process(
                original, stock: currentStock, adj: currentAdj, cubeLUT: lut,
                seed: CGFloat.random(in: 0...100))
            guard let jpeg = FilmProcessor.shared.renderJPEG(
                processed, dateStamp: currentAdj.dateStamp) else { return }
            do {
                try await PhotoSaver.save(stillJPEG: jpeg, liveMovieURL: liveURL,
                                          stock: currentStock, adj: currentAdj, cubeLUT: lut)
                await MainActor.run {
                    showToast(liveURL == nil ? "已保存到相册" : "Live Photo 已保存到相册")
                }
            } catch {
                await MainActor.run { showToast("保存失败：\(error.localizedDescription)") }
            }
        }
    }

    private func importPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let ci = CIImage(data: data) else { return }
        let oriented = ci.oriented(forExifOrientation: 1)
        let processed = FilmProcessor.shared.process(
            oriented, stock: stock, adj: adj, cubeLUT: cubeLUT,
            seed: CGFloat.random(in: 0...100))
        guard let jpeg = FilmProcessor.shared.renderJPEG(processed, dateStamp: adj.dateStamp)
        else { return }
        do {
            try await PhotoSaver.saveStill(jpeg: jpeg)
            showToast("已套用 \(stock.name) 并保存到相册")
        } catch {
            showToast("保存失败：\(error.localizedDescription)")
        }
        pickerItem = nil
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation { if toast == text { toast = nil } }
        }
    }
}

// MARK: - Metal 实时预览（与成片同一管线）

struct FilmPreviewView: UIViewRepresentable {
    let camera: CameraManager
    let stock: FilmStock
    let adj: FilmAdjustments
    let cubeLUT: CubeLUT?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.delegate = context.coordinator
        view.framebufferOnly = false
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 30
        context.coordinator.stock = stock
        context.coordinator.adj = adj
        context.coordinator.cubeLUT = cubeLUT
        camera.onFrame = { [weak coordinator = context.coordinator] image in
            coordinator?.latestImage = image
        }
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.stock = stock
        context.coordinator.adj = adj
        context.coordinator.cubeLUT = cubeLUT
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        var latestImage: CIImage?
        var stock: FilmStock = FilmStock.all[0]
        var adj = FilmAdjustments()
        var cubeLUT: CubeLUT?
        private var frameSeed: CGFloat = 0

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let image = latestImage,
                  let drawable = view.currentDrawable,
                  let commandBuffer = view.device?.makeCommandQueue()?.makeCommandBuffer()
            else { return }
            frameSeed += 1
            let processed = FilmProcessor.shared.process(
                image, stock: stock, adj: adj, cubeLUT: cubeLUT, seed: frameSeed)
            // aspect-fill 到 drawable
            let target = CGRect(origin: .zero, size: view.drawableSize)
            let scale = max(target.width / processed.extent.width,
                            target.height / processed.extent.height)
            let scaled = processed.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let dx = (target.width - scaled.extent.width) / 2 - scaled.extent.origin.x
            let dy = (target.height - scaled.extent.height) / 2 - scaled.extent.origin.y
            let placed = scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))
            FilmProcessor.shared.context.render(
                placed, to: drawable.texture, commandBuffer: commandBuffer,
                bounds: target, colorSpace: CGColorSpaceCreateDeviceRGB())
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }
}
