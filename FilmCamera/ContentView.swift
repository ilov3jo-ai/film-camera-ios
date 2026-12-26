import SwiftUI
import AVFoundation
import CoreImage
import MetalKit
import PhotosUI
import UIKit

// MARK: - 液态玻璃（iOS 26 glassEffect，旧系统 material 降级）

struct LiquidGlassModifier: ViewModifier {
    var cornerRadius: CGFloat = 24
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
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

extension View {
    func liquidGlass(cornerRadius: CGFloat = 24) -> some View {
        modifier(LiquidGlassModifier(cornerRadius: cornerRadius))
    }
}


// MARK: - 质感+颗粒（原生摄影风格，拍摄页与编辑页共用）

/// 原生形式：四档横排选项 + 刻度强度滑杆 + 分隔线右侧颗粒圆形开关。
struct TextureControlsView: View {
    @Binding var adj: FilmAdjustments

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                ForEach(TextureStyle.allCases) { style in
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            adj.texture = style
                        }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: style.icon)
                                .font(.system(size: 20, weight: .medium))
                                .frame(width: 52, height: 52)
                                .foregroundStyle(adj.texture == style ? .black : .white)
                                .background(adj.texture == style
                                            ? Color.white : Color.white.opacity(0.12),
                                            in: Circle())
                                .overlay(Circle().strokeBorder(
                                    .white.opacity(adj.texture == style ? 0 : 0.25),
                                    lineWidth: 1))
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
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                } label: {
                    VStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(adj.grainEnabled ? Color.white
                                                       : Color.white.opacity(0.12))
                                .frame(width: 52, height: 52)
                                .overlay(Circle().strokeBorder(
                                    .white.opacity(adj.grainEnabled ? 0 : 0.25),
                                    lineWidth: 1))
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
}

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @State private var stock: FilmStock = FilmStock.all[0]
    @State private var adj = FilmAdjustments()
    @State private var showAdjust = false
    @State private var toast: String?
    @State private var pickerItem: PhotosPickerItem?
    @State private var cubeCache: [String: CubeLUT] = [:]
    @State private var focusPoint: CGPoint?
    @State private var appeared = false
    /// 胶片选项默认隐藏，点按钮/上滑呼出玻璃抽屉
    @State private var showFilmDrawer = false
    /// 质感+颗粒面板（原生 Camera Controls 入口呼出）
    @State private var showTexturePanel = false
    /// 拍后/导入后进入编辑页
    @State private var editingCapture: CapturedPhoto?

    private var cubeLUT: CubeLUT? {
        guard let name = stock.cubeName else { return nil }
        return cubeCache[name]
    }

    var body: some View {
        ZStack {
            // 深色渐变 + 彩色光晕，给玻璃提供折射底色
            LinearGradient(colors: [Color(red: 0.05, green: 0.05, blue: 0.09),
                                    Color(red: 0.02, green: 0.02, blue: 0.04)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            Circle().fill(Color.orange.opacity(0.20)).frame(width: 320, height: 320)
                .blur(radius: 90).offset(x: -140, y: -320)
            Circle().fill(Color(red: 0.25, green: 0.45, blue: 0.95).opacity(0.18))
                .frame(width: 300, height: 300).blur(radius: 90).offset(x: 150, y: 340)

            VStack(spacing: 12) {
                topBar
                preview
                controls
            }
            .padding(.horizontal, 14).padding(.vertical, 8)

            if showFilmDrawer {
                filmDrawer
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(5)
            }

            if showTexturePanel {
                texturePanel
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(6)
            }

            if let toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.footnote).foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .liquidGlass(cornerRadius: 999)
                        .padding(.bottom, 170)
                }
                .transition(.opacity)
            }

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
                    .padding(.horizontal, 20).padding(.top, 64)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onAppear {
            guard !appeared else { return }
            appeared = true
            BootLog.write("ContentView onAppear, first frame rendered")
            camera.onCapture = { capture in
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                editingCapture = capture   // 拍后进编辑页，可重选影调再保存
            }
            camera.onResolutionMessage = { message in showToast(message) }
            // 首帧只渲染 UI；相机/Metal/LUT 全部延迟异步初始化，失败走错误界面不崩
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                BootLog.write("deferred camera.start")
                camera.start()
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
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { await importPhoto(item) }
        }
        .sheet(isPresented: $showAdjust) { adjustSheet }
        .fullScreenCover(item: $editingCapture) { capture in
            EditView(capture: capture, cubeCache: cubeCache, stock: stock, adj: adj)
        }
    }

    // MARK: 顶栏（玻璃胶囊）

    private var topBar: some View {
        HStack(spacing: 20) {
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
                Text(stock.name).font(.headline).foregroundStyle(.white)
                Text("HDR · \(camera.resolution.label)\(camera.rawEnabled ? " · RAW" : "") · \(camera.maxPhotoSizeText)")
                    .font(.caption2).foregroundStyle(.white.opacity(0.6))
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
        .padding(.horizontal, 20).padding(.vertical, 12)
        .liquidGlass(cornerRadius: 999)
    }

    // MARK: 取景（未就绪时玻璃占位，绝不首帧建 Metal）

    private var preview: some View {
        GeometryReader { geo in
            ZStack {
                if camera.state == .running {
                    FilmPreviewView(camera: camera, stock: stock, adj: adj, cubeLUT: cubeLUT)
                } else {
                    placeholder
                }
                if let focusPoint {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.yellow, lineWidth: 1.5)
                        .frame(width: 72, height: 72)
                        .position(focusPoint)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard camera.state == .running else { return }
                focusPoint = location
                camera.focus(at: CGPoint(x: location.x / geo.size.width,
                                         y: location.y / geo.size.height))
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { focusPoint = nil }
            }
            .gesture(MagnificationGesture()
                .onChanged { value in
                    guard camera.state == .running else { return }
                    camera.setZoom(max(1, value))
                })
            .simultaneousGesture(DragGesture(minimumDistance: 40)
                .onEnded { value in
                    if value.translation.height < -60 && !showFilmDrawer {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            showFilmDrawer = true
                        }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                })
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.4), .white.opacity(0.05)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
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
                    .liquidGlass(cornerRadius: 999)
                } else if case .failed = camera.state {
                    Button("重试") {
                        camera.errorMessage = nil
                        camera.start()
                    }
                    .font(.subheadline.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 24).padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 999)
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

    // MARK: 胶片选择（隐藏式玻璃抽屉：默认收起，按钮/上滑呼出，选完自动收起）

    private var filmDrawer: some View {
        VStack {
            Spacer()
            VStack(spacing: 14) {
                Capsule().fill(.white.opacity(0.35)).frame(width: 44, height: 5)
                HStack {
                    Label("胶片影调", systemImage: "film")
                        .font(.headline).foregroundStyle(.white)
                    Spacer()
                    Button {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            showFilmDrawer = false
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3).foregroundStyle(.white.opacity(0.55))
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(FilmStock.all) { item in
                            Button {
                                stock = item
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                showToast("\(item.name) · \(item.note)")
                                // 选完自动收起，露出取景实时影调预览
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                        showFilmDrawer = false
                                    }
                                }
                            } label: {
                                VStack(spacing: 5) {
                                    Circle()
                                        .fill(LinearGradient(
                                            colors: item.isMonochrome
                                                ? [.white, .gray]
                                                : [.orange, Color(red: 0.85, green: 0.25, blue: 0.15)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .frame(width: 46, height: 46)
                                        .overlay(Circle().strokeBorder(
                                            stock.id == item.id ? Color.yellow : .white.opacity(0.3),
                                            lineWidth: stock.id == item.id ? 2.5 : 1))
                                        .shadow(color: .black.opacity(0.4), radius: 5, y: 3)
                                    Text(item.name)
                                        .font(.caption2)
                                        .foregroundStyle(stock.id == item.id ? .yellow : .white.opacity(0.65))
                                        .lineLimit(1)
                                }
                                .frame(width: 78)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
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
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 22)
            .liquidGlass(cornerRadius: 34)
            .padding(.horizontal, 10).padding(.bottom, 8)
            .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                if value.translation.height > 50 {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                        showFilmDrawer = false
                    }
                }
            })
        }
        .background(Color.black.opacity(0.25).ignoresSafeArea()
            .onTapGesture {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    showFilmDrawer = false
                }
            })
    }


    // MARK: 质感+颗粒面板（液态玻璃，顶部页签，形式参考原生摄影风格）

    private var texturePanel: some View {
        VStack {
            Spacer()
            VStack(spacing: 16) {
                Capsule().fill(.white.opacity(0.35)).frame(width: 44, height: 5)
                // 顶部页签：影调 / 质感（质感选中）
                HStack(spacing: 6) {
                    Button {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            showTexturePanel = false
                            showFilmDrawer = true
                        }
                    } label: {
                        Text("影调").font(.subheadline.bold())
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(.horizontal, 18).padding(.vertical, 7)
                    }
                    Text("质感").font(.subheadline.bold()).foregroundStyle(.black)
                        .padding(.horizontal, 18).padding(.vertical, 7)
                        .background(Color.white, in: Capsule())
                    Spacer()
                    Button {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            showTexturePanel = false
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3).foregroundStyle(.white.opacity(0.55))
                    }
                }
                TextureControlsView(adj: $adj)
                Text(adj.texture == .standard
                     ? "标准质感无强度调节，颗粒可独立开启"
                     : "拖动刻度调节强度，取景实时预览")
                    .font(.caption2).foregroundStyle(.white.opacity(0.5))
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 22)
            .liquidGlass(cornerRadius: 34)
            .padding(.horizontal, 10).padding(.bottom, 8)
            .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                if value.translation.height > 50 {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                        showTexturePanel = false
                    }
                }
            })
        }
        .background(Color.black.opacity(0.25).ignoresSafeArea()
            .onTapGesture {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    showTexturePanel = false
                }
            })
    }

    /// 原生 Camera Controls 六点按钮
    private var textureEntryButton: some View {
        Button {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                showFilmDrawer = false
                showTexturePanel.toggle()
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            VStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 4) {
                        Circle().frame(width: 5, height: 5)
                        Circle().frame(width: 5, height: 5)
                    }
                }
            }
            .foregroundStyle(showTexturePanel || adj.texture != .standard
                             ? .yellow : .white)
            .frame(width: 52, height: 52)
            .liquidGlass(cornerRadius: 999)
        }
        .accessibilityLabel("质感与颗粒")
    }

    // MARK: 底部控制（玻璃面板 + 玻璃快门）

    private var controls: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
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
                // 像素档位：12/24/48 平滑切换，切换中禁用并显示进度
                HStack(spacing: 4) {
                    ForEach(PhotoResolution.allCases) { option in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            camera.setResolution(option)
                        } label: {
                            Text(option.label)
                                .font(.caption.bold())
                                .foregroundStyle(camera.resolution == option ? .black : .white.opacity(0.8))
                                .padding(.horizontal, 11).padding(.vertical, 6)
                                .background(camera.resolution == option ? Color.yellow : Color.white.opacity(0.10),
                                            in: Capsule())
                        }
                        .disabled(camera.isSwitchingResolution || camera.state != .running
                                  || Double(option.rawValue) > camera.availableMaxMP + 6)
                        .opacity(Double(option.rawValue) > camera.availableMaxMP + 6 ? 0.35 : 1)
                    }
                    if camera.isSwitchingResolution {
                        ProgressView().tint(.white).scaleEffect(0.8)
                    }
                }
                Spacer()
                // RAW/ProRAW 开关（不支持时置灰）
                Button {
                    camera.setRawEnabled(!camera.rawEnabled)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showToast(camera.rawEnabled ? "RAW 开（拍后可重新影调）" : "RAW 关")
                } label: {
                    Text("RAW")
                        .font(.caption.bold())
                        .foregroundStyle(camera.rawEnabled ? .black : .white.opacity(0.8))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(camera.rawEnabled ? Color.orange : Color.white.opacity(0.10),
                                    in: Capsule())
                }
                .disabled(!camera.rawSupported)
                .opacity(camera.rawSupported ? 1 : 0.35)
                // 胶片抽屉呼出按钮
                Button {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                        showFilmDrawer = true
                    }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Label(stock.name, systemImage: "film")
                        .font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.white.opacity(0.10), in: Capsule())
                }
            }

            HStack {
                Text(camera.lastCaptureInfo)
                    .font(.caption).foregroundStyle(.white.opacity(0.65))
                    .frame(width: 86, alignment: .leading)
                Spacer()
                Button { camera.capturePhoto() } label: {
                    ZStack {
                        Circle().fill(.white.opacity(0.14)).frame(width: 80, height: 80)
                            .overlay(Circle().strokeBorder(
                                LinearGradient(colors: [.white.opacity(0.8), .white.opacity(0.2)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: 1.5))
                        Circle().fill(
                            LinearGradient(colors: [.white, Color(white: 0.82)],
                                           startPoint: .top, endPoint: .bottom))
                            .frame(width: 64, height: 64)
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    }
                }
                .disabled(camera.state != .running || camera.isCapturing
                          || camera.isSwitchingResolution)
                .opacity(camera.state == .running && !camera.isCapturing ? 1 : 0.45)
                Spacer()
                textureEntryButton
                Button { camera.switchCamera() } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                        .font(.title2).foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .liquidGlass(cornerRadius: 999)
                }
                .frame(width: 52, alignment: .trailing)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 16)
        .liquidGlass(cornerRadius: 32)
    }

    // MARK: 调节面板

    private var adjustSheet: some View {
        NavigationStack {
            Form {
                Section("影调") {
                    sliderRow("影调强度", value: $adj.strength)
                    sliderRow("曝光", value: $adj.exposure, range: -2...2,
                              format: { String(format: "%+.1f EV", $0) })
                    sliderRow("对比", value: $adj.contrast, range: 0.7...1.3,
                              format: { String(format: "%.2f", $0) })
                    sliderRow("饱和", value: $adj.saturation, range: 0...2,
                              format: { String(format: "%.2f", $0) })
                }
                Section("质感与颗粒") {
                    TextureControlsView(adj: $adj)
                        .listRowBackground(Color.clear)
                    sliderRow("颗粒强度", value: $adj.grain)
                    sliderRow("颗粒大小", value: $adj.grainSize)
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
            .scrollContentBackground(.hidden)
            .background(.ultraThinMaterial)
            .navigationTitle(stock.name)
            .toolbar { Button("完成") { showAdjust = false } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.ultraThinMaterial)
    }

    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double> = 0...1,
                           format: @escaping (Double) -> String = { "\(Int(($0 * 100).rounded()))" })
        -> some View {
        HStack {
            Text(title).frame(width: 130, alignment: .leading)
            Slider(value: value, in: range).tint(.orange)
            Text(format(value.wrappedValue))
                .font(.caption.monospacedDigit()).frame(width: 58, alignment: .trailing)
        }
    }

    // MARK: 业务

    private func importPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let ci = CIImage(data: data) else { return }
        // 导入的照片也进编辑页，可重新选影调/调参数
        let isRaw = data.count > 4 && (data[0] == 0x49 && data[1] == 0x49
                                       || data[0] == 0x4D && data[1] == 0x4D)
        editingCapture = CapturedPhoto(orientedImage: ci.oriented(forExifOrientation: 1),
                                       rawData: isRaw ? data : nil,
                                       liveURL: nil,
                                       size: ci.extent.size,
                                       isRAW: isRaw)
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

    func makeUIView(context: Context) -> UIView {
        BootLog.write("FilmPreviewView makeUIView")
        guard let device = MTLCreateSystemDefaultDevice() else {
            BootLog.write("Metal device unavailable, fallback view")
            let fallback = UIView()
            fallback.backgroundColor = .black
            return fallback
        }
        let view = MTKView(frame: .zero, device: device)
        view.delegate = context.coordinator
        view.framebufferOnly = false
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 30
        context.coordinator.stock = stock
        context.coordinator.adj = adj
        context.coordinator.cubeLUT = cubeLUT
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
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        private let lock = NSLock()
        private var _latestImage: CIImage?
        private var _stock: FilmStock = FilmStock.all[0]
        private var _adj = FilmAdjustments()
        private var _cubeLUT: CubeLUT?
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

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard var image = latestImage,
                  image.extent.width > 0, image.extent.height > 0,
                  image.extent.width.isFinite, image.extent.height.isFinite,
                  view.drawableSize.width > 0, view.drawableSize.height > 0,
                  let drawable = view.currentDrawable
            else { return }
            if commandQueue == nil { commandQueue = view.device?.makeCommandQueue() }
            guard let commandBuffer = commandQueue?.makeCommandBuffer() else { return }
            // 预览降采样：全分辨率逐帧跑胶片管线会爆内存被系统杀掉，
            // 预览只需约 1280px 宽，成片仍走原图全分辨率
            let maxPreviewWidth: CGFloat = 1280
            if image.extent.width > maxPreviewWidth {
                let scale = maxPreviewWidth / image.extent.width
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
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
