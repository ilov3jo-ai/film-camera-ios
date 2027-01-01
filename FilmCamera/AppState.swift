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
import CoreHaptics

// 全局状态/枚举/设置页（拆包：自 ContentView.swift 纯结构迁移，逻辑不变）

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

    /// 文件缩略图/看图降采样（ImageIO，不全图进内存）。
    /// 先试文件内嵌缩略图（HEIC/JPEG 自带，免全图解码，
    /// 相册网格加载快一个量级）；内嵌图尺寸够目标九成才
    /// 用，不够再走 FromImageAlways 现解，画质不降。
    /// ShouldCacheImmediately 让解码在本后台线程完成，
    /// 不把首次渲染解码留给主线程滚动掉帧。
    static func downsampledImage(url: URL, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let embeddedOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true]
        if let cg = CGImageSourceCreateThumbnailAtIndex(
            source, 0, embeddedOptions as CFDictionary),
           CGFloat(max(cg.width, cg.height)) >= maxPixelSize * 0.9 {
            return UIImage(cgImage: cg)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true]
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
    static let lightGenerator =
        UIImpactFeedbackGenerator(style: .light)
    static let mediumGenerator =
        UIImpactFeedbackGenerator(style: .medium)
    static let heavyGenerator =
        UIImpactFeedbackGenerator(style: .heavy)
    static let notificationGenerator =
        UINotificationFeedbackGenerator()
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
    /// Live 快门按下震：与拍照完全一致，单次 medium
    /// impact（Fu 2026-12-31：旧版引擎+heavy+通知三路
    /// 叠加震动太多、按钮不干脆，要求力度次数同拍照）。
    /// 进 Live 已 prime 预热（见 CameraView）。
    // Core Haptics 引擎（爸爸转发排查第 2 类）：UIFeedback
    // 在录音会话下会被系统抑制（已在 VideoRecorder 显式
    // setAllowHaptics...true），引擎路再兜一层。supports
    // 检查、stopped/reset 自动重启、前台 prime 时启动。
    private static var hapticEngine: CHHapticEngine?
    private static var lastLivePressAt: TimeInterval = 0
    static func startEngineIfNeeded() {
        guard CHHapticEngine.capabilitiesForHardware()
            .supportsHaptics else { return }
        if hapticEngine == nil {
            guard let engine = try? CHHapticEngine() else { return }
            engine.playsHapticsOnly = true
            engine.stoppedHandler = { _ in
                DispatchQueue.main.async { hapticEngine = nil }
            }
            engine.resetHandler = { [weak engine] in
                try? engine?.start()
            }
            hapticEngine = engine
        }
        try? hapticEngine?.start()
    }
    private static func engineTransient(intensity: Float,
                                        sharpness: Float) {
        startEngineIfNeeded()
        guard let engine = hapticEngine else { return }
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(
                    parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(
                    parameterID: .hapticSharpness, value: sharpness)
            ], relativeTime: 0)
        guard let pattern = try? CHHapticPattern(
            events: [event], parameters: []),
              let player = try? engine.makePlayer(with: pattern)
        else { return }
        try? player.start(atTime: CHHapticTimeImmediate)
    }
    static func livePress() {
        guard enabled else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { livePress() }
            return
        }
        // 防抖：按下手势与 captureLivePhoto 入口各发一次，
        // 0.3 秒内只认第一次，防连续触发被系统丢弃
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastLivePressAt > 0.3 else { return }
        lastLivePressAt = now
        // 按下时重申允许触感：会话若被相册/录制重配，
        // allowHaptics 可能被重置回默认 false 把震动吞掉
        try? AVAudioSession.sharedInstance()
            .setAllowHapticsAndSystemSoundsDuringRecording(true)
        // 单次 medium，与拍照快门 Haptics.impact(.medium)
        // 同 generator、同 intensity，不再叠加引擎/heavy/
        // 通知三路（Fu：震动太多不干脆，同拍照即可）
        mediumGenerator.prepare()
        mediumGenerator.impactOccurred(intensity: 1.0)
        mediumGenerator.prepare()
    }
    /// 相册 Live 播放震（爸爸转发排查第 2 类）：与相机
    /// livePress 分离防抖——相机 0.3 秒共享防抖会把相册
    /// 首击/重播吞掉；相册只防同一次长按重复进 startLive
    /// 的 0.15 秒窗，连续点按重播每下都震。
    private static var lastLivePlayAt: TimeInterval = 0
    static func livePlay() {
        guard enabled else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { livePlay() }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastLivePlayAt > 0.15 else { return }
        lastLivePlayAt = now
        // 单次 medium（Fu 2026-12-31：相册长按感觉震
        // 三次——旧版引擎瞬态+medium 两路叠加，松手
        // stopLive 再补一记 light）。只留这一记，与
        // 拍照快门同 generator、同 intensity
        mediumGenerator.prepare()
        mediumGenerator.impactOccurred(intensity: 1.0)
        mediumGenerator.prepare()
    }
    static func primeLive() {
        guard enabled else { return }
        if Thread.isMainThread {
            startEngineIfNeeded()
            heavyGenerator.prepare()
            mediumGenerator.prepare()
            notificationGenerator.prepare()
        } else {
            DispatchQueue.main.async { primeLive() }
        }
    }
    /// Live 合成完成双震（续批四十一）：重震+成功通知，
    /// 间隔拉开到 0.18 秒，两下分得清
    static func doubleLight() {
        guard enabled else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { doubleLight() }
            return
        }
        heavyGenerator.impactOccurred(intensity: 1.0)
        notificationGenerator.notificationOccurred(.success)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            mediumGenerator.impactOccurred(intensity: 1.0)
            notificationGenerator.notificationOccurred(.success)
            heavyGenerator.prepare()
            mediumGenerator.prepare()
            notificationGenerator.prepare()
        }
    }
    static func success() {
        guard enabled else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { success() }
            return
        }
        notificationGenerator.notificationOccurred(.success)
        notificationGenerator.prepare()
    }
}

/// 曝光条隐藏计时节流盒子（见 scheduleApertureHide）
final class ApertureHideBox {
    var lastScheduledAt: TimeInterval = 0
}

/// 设备倾斜角（度，竖屏正握为 0）。模拟器无传感器时恒为 0，不崩。
final class LevelMonitor: ObservableObject {
    @Published var rollDegrees: Double = 0
    let motion = CMMotionManager()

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

/// RGB 直方图数据：三通道共用同一峰值归一化，
/// 保留红、绿、蓝之间的相对强弱，不把弱通道单独拉满。
struct HistogramData: Equatable {
    var red: [Double] = []
    var green: [Double] = []
    var blue: [Double] = []

    var isEmpty: Bool {
        red.isEmpty || green.isEmpty || blue.isEmpty
    }

    /// 任一通道变化超过阈值才值得重绘小窗。
    func differs(from other: HistogramData, threshold: Double = 0.02) -> Bool {
        guard red.count == other.red.count,
              green.count == other.green.count,
              blue.count == other.blue.count else { return true }
        return zip(red, other.red).contains { abs($0 - $1) > threshold }
            || zip(green, other.green).contains { abs($0 - $1) > threshold }
            || zip(blue, other.blue).contains { abs($0 - $1) > threshold }
    }
}

/// 直方图数据仓：发布只被 HistogramOverlayHost 观察，
/// ContentView 不订阅，数据更新不再重算整个拍摄页
final class HistogramStore: ObservableObject {
    @Published var data = HistogramData()
}

/// 录制计时仓：每秒发布只被 RecordingClockHost 观察，
/// 不再经 CameraManager 的 @Published 触发整个拍摄页
/// 每秒重算（流畅专项状态隔离，显示口径不变）
final class RecordingClock: ObservableObject {
    @Published var seconds = 0
}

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
    let lock = NSLock()
    var images: [String: UIImage] = [:]
    /// 生成时已加载的 LUT 数；LUT 后到（数量变多）时清缓存重生成，
    /// 避免把「无 LUT 版」缩略图永久缓存。
    var cubeCount = -1
    init() {}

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
    /// 缩略图渲染串行锁（续批四十一）：预热与缩略图条
    /// 并发渲染同一 CIContext 偶发出空图=灰格，串行化
    static let renderLock = NSLock()
    static func render(baseImage: CIImage, stocks: [FilmStock],
                       adj: FilmAdjustments,
                       cubeCache: [String: CubeLUT]) -> [String: UIImage] {
        renderLock.lock(); defer { renderLock.unlock() }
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
        // 归一到原点（续批四十）：中心裁切后 extent origin
        // 非零，后续滤镜链个别步（颗粒/混合）会把 extent
        // 扩成无限或偏移，createCGImage(from:) 拿到空图，
        // 首开一片空白。先平移回 (0,0) 再逐款渲染。
        image = image.transformed(by: CGAffineTransform(
            translationX: -image.extent.origin.x,
            y: -image.extent.origin.y))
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
        thumbAdj.softSkinIntensity = 0
        thumbAdj.glowIntensity = 0
        thumbAdj.paletteIntensity = 100
        var result: [String: UIImage] = [:]
        for item in stocks {
            var itemAdj = thumbAdj
            itemAdj.strength = item.defaultStrength
            let lut = item.cubeName.flatMap { cubeCache[$0] }
            let processed = FilmProcessor.shared.process(
                image, stock: item, adj: itemAdj, cubeLUT: lut, seed: 7)
            let rect = CGRect(origin: .zero, size: image.extent.size)
            // 处理后 extent 可能偏移/扩张（续批六十八）：
            // 先归一原点再按底图 rect 取图，旧版直接取
            // 偶发空图=灰格；再失败退底图原图占位
            let placed = processed.extent.origin == .zero
                || !processed.extent.origin.x.isFinite
                || !processed.extent.origin.y.isFinite
                ? processed
                : processed.transformed(by: CGAffineTransform(
                    translationX: -processed.extent.origin.x,
                    y: -processed.extent.origin.y))
            if let cg = FilmProcessor.shared.context.createCGImage(
                placed, from: rect)
                ?? FilmProcessor.shared.context.createCGImage(
                    placed, from: placed.extent) {
                result[item.id] = UIImage(cgImage: cg)
            } else if let cg = FilmProcessor.shared.context
                .createCGImage(image, from: rect)
                ?? FilmProcessor.shared.context.createCGImage(
                    image, from: image.extent) {
                // 单款渲染出空图也给底图占位，绝不留空格
                result[item.id] = UIImage(cgImage: cg)
            }
        }
        if result.isEmpty {
            BootLog.write("style thumbnails render empty stocks=\(stocks.count)")
        }
        return result
    }

    /// 无滤镜底图小图（首开垫图）：风格渲染回来前先有图，
    /// 不再一片灰格等后台（续批四十）
    private static var plainCache: (id: ObjectIdentifier, image: UIImage)?
    private static let plainCacheLock = NSLock()
    /// 已缓存垫图（不渲染）：抽屉打开动画期间主线程零渲染
    static func cachedPlainThumbnail(baseImage: CIImage) -> UIImage? {
        plainCacheLock.lock(); defer { plainCacheLock.unlock() }
        guard let plainCache,
              plainCache.id == ObjectIdentifier(baseImage) else { return nil }
        return plainCache.image
    }
    static func plainThumbnail(baseImage: CIImage) -> UIImage? {
        if let cached = cachedPlainThumbnail(baseImage: baseImage) {
            return cached
        }
        let extent = baseImage.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite
        else { return nil }
        let side = min(extent.width, extent.height)
        var image = baseImage.cropped(to: CGRect(
            x: extent.midX - side / 2, y: extent.midY - side / 2,
            width: side, height: side))
        if side > 192 {
            let scale = 192 / side
            image = image.transformed(
                by: CGAffineTransform(scaleX: scale, y: scale))
        }
        image = image.transformed(by: CGAffineTransform(
            translationX: -image.extent.origin.x,
            y: -image.extent.origin.y))
        guard let cg = FilmProcessor.shared.context.createCGImage(
                image, from: CGRect(origin: .zero,
                                    size: image.extent.size))
            ?? FilmProcessor.shared.context.createCGImage(
                image, from: image.extent)
        else { return nil }
        let result = UIImage(cgImage: cg)
        plainCacheLock.lock()
        plainCache = (ObjectIdentifier(baseImage), result)
        plainCacheLock.unlock()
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

    init() {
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
    case stabilization, flash, macro, aspect, format, hdr, torch, videoFormat
    /// 玻璃形变 id：顶栏按钮（菜单关时）与菜单卡（开时）
    /// 同 id 互斥出现，呼出/收起液态形变
    var morphID: String { "topMenu-\(self)" }
    /// 选择卡横向锚点：靠左的按钮卡片靠左，靠右的靠右，中间的居中，
    /// 卡片始终在顶栏下方，不压顶栏、不与底部控件重叠
    var alignment: Alignment {
        switch self {
        // HDR 紧跟闪光灯后（顶栏靠左），选择卡同样靠左展开
        case .stabilization, .flash, .macro, .torch, .hdr: return .leading
        case .aspect: return .center
        case .format, .videoFormat: return .trailing
        }
    }
    var cardWidth: CGFloat {
        switch self {
        case .videoFormat: return 292
        case .stabilization, .aspect: return 320
        case .format: return 292
        case .flash, .macro, .hdr, .torch: return 264
        }
    }
}

struct SettingsView: View {
    /// 水印/时间戳只在设置里调，直接绑拍摄 adj，所见即所得
    @Binding var adj: FilmAdjustments
    var onRewatchGuide: () -> Void
    var onClearCache: () -> Void
    @Environment(\.dismiss) var dismiss

    @AppStorage("setGrid") var grid = true
    @AppStorage("setLevel") var level = true
    @AppStorage("setHistogram") var histogram = false
    @AppStorage("setZebra") var zebra = false
    @AppStorage("setMirror") var mirror = true
    @AppStorage("setRetain") var retain = true
    @AppStorage("setSound") var sound = true
    @AppStorage("setLocation") var location = true
    @AppStorage("setHaptics") var haptics = true
    /// 外观：0 跟随系统 / 1 浅色 / 2 深色（App 根视图同 key 生效）
    @AppStorage(AppAppearance.storageKey) var appearanceRaw = 0
    @Environment(\.colorScheme) var colorScheme
    @State var cacheMessage: String?
    @State var showVersionNotes = false
    /// 设置卡片展开状态：默认只展开外观，其余折叠（Fu 2026-12-29）
    @State var expandedCards: Set<String> = ["外观"]
    // 权限开关与系统授权状态同步（进设置页/从系统设置回来时刷新）
    @State var photoStatus: PHAuthorizationStatus = PhotoSaver.authorizationStatus
    @State var locationStatus: CLAuthorizationStatus = .notDetermined
    @State var permissionAlert: PermissionAlert?
    @Environment(\.scenePhase) var scenePhase

    struct PermissionAlert: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    var photoAuthorized: Bool {
        photoStatus == .authorized || photoStatus == .limited
    }
    var locationAuthorized: Bool {
        locationStatus == .authorizedWhenInUse || locationStatus == .authorizedAlways
    }

    /// 相册开关直接反映系统权限：打开未授权→弹系统弹窗/提示去设置；
    /// 已授权想关→iOS 不允许 App 内撤销，提示去系统设置（开关保持真实状态）。
    var photoBinding: Binding<Bool> {
        Binding(get: { photoAuthorized },
                set: { on in handlePhotoToggle(on) })
    }

    /// 位置开关 = 用户意愿（setLocation）且系统已授权，两者都真才亮。
    var locationBinding: Binding<Bool> {
        Binding(get: { location && locationAuthorized },
                set: { on in handleLocationToggle(on) })
    }

    /// 浅色模式文字转深色，深色保持原白字（取景/编辑照片面仍深色）
    var primaryText: Color { colorScheme == .dark ? .white : .black }
    var pageGradient: [Color] {
        colorScheme == .dark
            ? [Color(red: 0.05, green: 0.05, blue: 0.09), .black]
            : [Color(red: 0.97, green: 0.96, blue: 0.95),
               Color(red: 0.92, green: 0.91, blue: 0.90)]
    }

    var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.3"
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
                            Text("完成").font(.subheadline.bold()).foregroundStyle(AppTheme.onAccent)
                                .padding(.horizontal, 18).padding(.vertical, 8)
                                .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                        }
                    }
                    .padding(.horizontal, 20).padding(.top, 18)

                    ScrollView {
                        VStack(spacing: 16) {
                            brandHeader
                                .padding(18)
                                .frame(maxWidth: .infinity)
                                .liquidGlass(cornerRadius: GlassRadius.large, clearGlass: true)
                            appearanceSettingsCard
                            viewfinderSettingsCard
                            markSettingsCard
                            permissionSettingsCard
                            shootingSettingsCard
                            aboutSettingsCard
                        }
                        .padding(.horizontal, 16).padding(.bottom, 28)
                    }
                }
            }
        .presentationDetents([.large])
        .presentationCornerRadius(GlassRadius.large)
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

    func syncPermissionStatus() {
        photoStatus = PhotoSaver.authorizationStatus
        locationStatus = LocationTracker.shared.authorizationStatus
    }

    func handlePhotoToggle(_ on: Bool) {
        Haptics.impact(.light)
        if on {
            Task { @MainActor in
                photoStatus = await PhotoSaver.requestAuthorizationStatus()
                if photoStatus == .denied || photoStatus == .restricted {
                    permissionAlert = PermissionAlert(
                        title: "相册权限未开启",
                        message: "没有相册权限，照片没法保存到系统相册。请在系统设置里允许 Lueur 访问照片。")
                }
            }
        } else if photoAuthorized {
            permissionAlert = PermissionAlert(
                title: "在系统设置里关闭",
                message: "相册权限只能在系统设置里关闭。关闭后照片将无法保存到系统相册。")
        }
    }

    func handleLocationToggle(_ on: Bool) {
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
                        message: "没有位置权限，照片没法记录拍摄地点。请在系统设置里允许 Lueur 使用位置。")
                default:
                    break
                }
            }
        } else {
            location = false
            LocationTracker.shared.stop()
        }
    }

    var photoStatusText: String {
        switch photoStatus {
        case .authorized: return "已授权：可保存到系统相册"
        case .limited: return "仅所选照片：建议在系统设置改成全部照片"
        case .denied, .restricted: return "未授权：打开开关去系统设置开启"
        case .notDetermined: return "未询问：打开开关弹出授权"
        @unknown default: return "状态未知"
        }
    }

    var locationStatusText: String {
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
    var appearanceSettingsCard: some View {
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
                                .font(.system(size: 16, weight: .semibold))
                            Text(mode.label).font(.subheadline.bold())
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(selected ? AppTheme.onAccent : primaryText)
                        .frame(maxWidth: .infinity).padding(.vertical, 4)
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
    var markSettingsCard: some View {
        card("水印 / 时间戳") {
            MarkControlsView(adj: $adj).equatable()
            Text("默认关闭。开启后拍摄预览与成片同位置显示。")
                .font(.caption2).foregroundStyle(primaryText.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var permissionSettingsCard: some View {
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

    var viewfinderSettingsCard: some View {
        card("取景") {
            toggleRow("网格", "grid", $grid)
            toggleRow("水平仪", "level", $level)
            toggleRow("直方图", "chart.bar.fill", $histogram)
            toggleRow("过曝斑马纹", "exclamationmark.triangle", $zebra)
            toggleRow("镜像前置", "arrow.left.and.right.righttriangle.left.righttriangle.right", $mirror)
        }
    }

    var shootingSettingsCard: some View {
        card("拍摄") {
            // 格式/像素/Live/防抖/HDR 在拍摄菜单里调，设置页不重复；
            // 地理位置在上方「权限」卡（与系统授权同步）
            toggleRow("保留设置", "pin.fill", $retain)
            Text("保留设置关：每次打开回到默认格式/像素/影调开关")
                .font(.caption2).foregroundStyle(primaryText.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
            toggleRow("快门声音", "speaker.wave.2.fill", $sound)
            toggleRow("触感反馈", "iphone.radiowaves.left.and.right", $haptics)
        }
    }


    /// 品牌卡（关于页头图）：落日标志 + Lueur + 口号 + 定位胶囊，
    /// 按品牌卡比例系统排版，浅色/深色自适应（AppState.swift）。
    var brandHeader: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(primaryText.opacity(0.06))
                VStack(spacing: 4) {
                    SunsetMark()
                        .fill(RadialGradient(colors: [Color(red: 1, green: 0.66, blue: 0.22),
                                                      Color.sunset,
                                                      Color(red: 0.93, green: 0.38, blue: 0.10)],
                                             center: UnitPoint(x: 0.5, y: 1.0),
                                             startRadius: 2, endRadius: 30))
                        .overlay(
                            // 玻璃高光：沿半圆上缘的暖金描边光，不做中心光斑（防发灰）
                            SunsetMark()
                                .stroke(LinearGradient(colors: [Color(red: 1, green: 0.86, blue: 0.58).opacity(0.85),
                                                                Color.sunset.opacity(0.15)],
                                                       startPoint: .top, endPoint: .bottom),
                                        lineWidth: 1.4)
                        )
                        .shadow(color: Color.sunset.opacity(0.38), radius: 6, x: 0, y: 1)
                        .frame(width: 42, height: 22)
                    VStack(spacing: 3) {
                        ForEach(0..<4, id: \.self) { _ in
                            Capsule().fill(LinearGradient(colors: [Color(red: 1, green: 0.72, blue: 0.34), Color.sunset],
                                                          startPoint: .top, endPoint: .bottom))
                                .frame(width: 42, height: 2)
                        }
                    }
                }
            }
            .frame(width: 68, height: 68)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(primaryText.opacity(0.10), lineWidth: 1))
            Text("Lueur")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(primaryText)
                .padding(.top, 10)
            Capsule().fill(Color.sunset).frame(width: 22, height: 3)
                .padding(.top, 8)
            Text("Capture the light.")
                .font(.subheadline).foregroundStyle(primaryText.opacity(0.62))
                .padding(.top, 10)
            Text("让每一道光，都有自己的表达。")
                .font(.subheadline).foregroundStyle(primaryText.opacity(0.62))
                .padding(.top, 5)
            Text("一款更懂光的相机应用")
                .font(.caption.bold()).foregroundStyle(Color.black.opacity(0.85))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Capsule().fill(Color.sunset))
                .padding(.top, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    var aboutSettingsCard: some View {
        card("关于") {
            HStack {
                Label("Lueur", systemImage: "camera.aperture")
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
            Text("Lueur 是一款更懂光的胶片模拟相机：诺基亚 808、哈苏 X2D、iPhone 5s、理光 GR、富士经典、华为 P9 徕卡，自然不锐化、油润直出，支持 RAW 双存与导入 LUT。\n\n内置风格为独立创作的色彩模拟，与各相机、镜头及胶片品牌无关。\n© 2026 Fu · Lueur，保留所有权利。")
                .font(.caption2).foregroundStyle(primaryText.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func card<Content: View>(_ title: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        let expanded = expandedCards.contains(title)
        return VStack(alignment: .leading, spacing: 13) {
            Button {
                withAnimation(.pageSpring) {
                    if expanded { expandedCards.remove(title) }
                    else { expandedCards.insert(title) }
                }
                Haptics.impact(.light)
            } label: {
                HStack {
                    Text(title).font(.subheadline.bold())
                        .foregroundStyle(primaryText.opacity(0.85))
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.caption.bold())
                        .foregroundStyle(primaryText.opacity(0.45))
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(title)设置")
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                content()
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: GlassRadius.large, clearGlass: true)
    }

    func toggleRow(_ title: String, _ icon: String,
                           _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            Label(title, systemImage: icon).foregroundStyle(primaryText)
        }
        .tint(Color.sunset)
    }

    func buttonRow(_ title: String, _ icon: String,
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
            .liquidGlass(cornerRadius: GlassRadius.control, interactive: true)
            .contentShape(Rectangle())
        }
    }
}

/// 版本更新：每版一个可折叠 DisclosureGroup，最新版默认展开（与 VERSION.md 一致）
struct VersionNotesView: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var colorScheme
    var primaryText: Color { colorScheme == .dark ? .white : .black }
    @State var expanded103 = true
    @State var expanded102 = false
    @State var expanded101 = false
    @State var expanded100 = false

    /// 用户向更新说明：只写亮点，详细账见仓库 CHANGELOG-detail.md
    let sections103: [(String, [String])] = [
        ("亮点", [
            "液态玻璃气泡拖动放大折射，模式与变焦更跟手",
            "相册滑图、风格缩略图、六点菜单更稳",
            "油润高光更柔，胶片肤色更准，整体更流畅",
        ]),
    ]

    let sections102: [(String, [String])] = [
        ("亮点", [
            "光圈景深 ƒ/1.4–ƒ/8，拍后可重调",
            "油润 48MP 直出，干净通透、无锐化",
            "视频 4K60 HDR，Live 震动反馈",
        ]),
    ]

    let sections101: [(String, [String])] = [
        ("亮点", [
            "视频 / 照片 / Live 三模式",
            "13 种风格差异更明显，不过艳",
            "相册拖选、导入与批量导出",
        ]),
    ]

    let sections100: [(String, [String])] = [
        ("亮点", [
            "六款模拟相机，13 种风格",
            "原生 / 油润 / 胶片，HDR 与 RAW",
            "液态玻璃界面与内置相册",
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
                        Text("完成").font(.subheadline.bold()).foregroundStyle(AppTheme.onAccent)
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 18)

                ScrollView {
                    VStack(spacing: 16) {
                        versionGroup(title: "1.0.3 · 液态气泡 · 流畅直出",
                                     sections: sections103, expanded: $expanded103)
                        versionGroup(title: "1.0.2 · 光圈景深 · 油润直出",
                                     sections: sections102, expanded: $expanded102)
                        versionGroup(title: "1.0.1 · 三模式 · 画质色彩",
                                     sections: sections101, expanded: $expanded101)
                        versionGroup(title: "1.0.0 · 初版",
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

    func versionGroup(title: String, sections: [(String, [String])],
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
        .liquidGlass(cornerRadius: GlassRadius.large, clearGlass: true)
    }
}


/// 落日半圆标志（品牌卡/关于页）：上半圆，落日橙渐变。
struct SunsetMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.maxY),
                    radius: rect.width / 2,
                    startAngle: .degrees(180), endAngle: .degrees(0),
                    clockwise: false)
        path.closeSubpath()
        return path
    }
}
