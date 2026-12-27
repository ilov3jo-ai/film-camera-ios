import CoreImage
import CoreVideo
import ImageIO
import UIKit
import Vision

/// 胶片模拟管线：取景预览、拍照成片、相册导入、Live Photo 视频共用同一条管线，
/// 保证所见即所得。思路借鉴开源物理模拟项目 spektrafilm / Lumière：
/// 特性曲线式色调 + 与亮度相关的颗粒 + 高光红色 halation（见 README 致谢）。
final class FilmProcessor {
    static let shared = FilmProcessor()
    /// 全 App 唯一 Metal device：MTKView 与 CIContext 必须共用同一个，
    /// 跨 device 渲染 drawable 纹理在真机上会触发 Metal 校验崩溃
    /// （模拟器无相机走不到这条路径，冒烟测不出来）。
    static let metalDevice: MTLDevice? = MTLCreateSystemDefaultDevice()
    /// 全管线唯一色彩空间声明：显式 sRGB。
    /// 旧版各处 CGColorSpaceCreateDeviceRGB() 是设备相关空间，
    /// 在广色域机型上不等于 sRGB：.cube 按 sRGB 烘焙却按
    /// DeviceRGB 采样、预览/成片/导出各声明一份，差异被洗掉
    /// 且对比图（离线 sRGB 三线性）与相机里对不上。
    /// 现在烘焙、CubeLUT inputColorSpace、CIContext 工作/输出、
    /// 预览 drawable、成片 JPEG/HEIF 导出全部声明这一个 sRGB；
    /// 输入端（成片解码）不覆盖内嵌 ICC，由系统把 Display P3
    /// 正确转换进 sRGB 工作空间，而不是把 P3 数值当 sRGB 重读。
    /// 画质批评估结论：胶片管线不切 P3 工作/输出——.cube 按
    /// sRGB 烘焙，P3 采样会整体移色洗掉相机性格；原生无修改
    /// 走原文件直通（不经本管线），P3/HDR 原样保留。胶片成片
    /// 靠 0.98 编码 + 最高质量采集补画质，不动色彩空间。
    static let sRGBSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let context: CIContext

    private init() {
        let srgb = Self.sRGBSpace
        if let device = Self.metalDevice {
            context = CIContext(mtlDevice: device, options: [
                .cacheIntermediates: false,
                .workingColorSpace: srgb, .outputColorSpace: srgb])
        } else {
            context = CIContext(options: [
                .useSoftwareRenderer: false,
                .workingColorSpace: srgb, .outputColorSpace: srgb])
        }
    }

    // MARK: - HDR gain map 注册表 / 处理前后配对

    /// 最近一次拍摄/打开相册图的 gain map（编辑保存链路靠它把
    /// HDR 带回成片：EditView 保存只调 renderJPEG，不传 gain map，
    /// 故拍摄回调与相册打开时先登记，renderJPEG 按 extent 匹配
    /// 取用；无 gain map 时登记 nil 清除，防上一张串到下一张）。
    private struct HDRGainRegistration {
        let gainMap: CIImage
        /// gain map 对应的 SDR 基底 extent（未裁切）
        let baseExtent: CGRect
        /// 原始 content headroom（0 = 未知），仅日志/诊断用
        let headroom: Float
    }
    /// 小容量 LRU（续批二十）：旧单槽位缓存在并发渲染/后台
    /// 保存时后一次覆盖前一次，gain map/成片配对/主体掩膜
    /// 都可能串图。容量封顶 4，命中提升为最近使用，超出
    /// 淘汰最久未用；调用方各自持锁/串行队列保护。
    fileprivate struct SmallLRU<Key: Hashable, Value> {
        let capacity: Int
        private var order: [Key] = []
        private var values: [Key: Value] = [:]
        init(capacity: Int) { self.capacity = max(1, capacity) }
        mutating func get(_ key: Key) -> Value? {
            guard let value = values[key] else { return nil }
            order.removeAll { $0 == key }
            order.append(key)
            return value
        }
        mutating func set(_ value: Value, for key: Key) {
            values[key] = value
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > capacity {
                values.removeValue(forKey: order.removeFirst())
            }
        }
        mutating func remove(_ key: Key) {
            values.removeValue(forKey: key)
            order.removeAll { $0 == key }
        }
    }
    private let hdrLock = NSLock()
    /// gain map 登记按基底尺寸分键（无对象身份可绑）：
    /// 不同尺寸并发不互覆盖；同尺寸新登记替换旧登记，
    /// 登记 nil 只清同尺寸，防无 HDR 图串用上一张。
    private var hdrRegistrations =
        SmallLRU<String, HDRGainRegistration>(capacity: 4)
    /// 成片 process 输入/输出配对按输出对象身份分键：
    /// renderHEIF 靠身份确认原基底逐像素补偿 gain map
    /// （见 compensatedGainMap），并发成片互不覆盖。
    private var processPairs = SmallLRU<
        ObjectIdentifier, (input: CIImage, output: CIImage)>(
            capacity: 4)
    private static func hdrKey(_ extent: CGRect) -> String {
        "\(Int(extent.width.rounded()))x\(Int(extent.height.rounded()))"
    }

    /// 登记/清除当前照片的 gain map。拍摄回调（CameraManager）
    /// 与相册图打开（PhotoSaver.imageProperties）调用；gainMap
    /// 为 nil 表示当前照片无 HDR，必须清除旧登记防串图。
    func registerHDRGainMap(_ gainMap: CIImage?, baseExtent: CGRect,
                            headroom: Float) {
        hdrLock.lock(); defer { hdrLock.unlock() }
        if let gainMap, gainMap.extent.width > 0,
           gainMap.extent.height > 0, baseExtent.width > 0,
           baseExtent.height > 0 {
            hdrRegistrations.set(HDRGainRegistration(
                gainMap: gainMap, baseExtent: baseExtent,
                headroom: headroom), for: Self.hdrKey(baseExtent))
        } else if baseExtent.width > 0, baseExtent.height > 0 {
            hdrRegistrations.remove(Self.hdrKey(baseExtent))
        }
    }

    /// 从图片数据读原始 content headroom（Apple WWDC24：
    /// expandToHDR 解码后读 CIImage.contentHeadroom，iPhone
    /// HDR 照片 >1 可达 8，未知为 0）。iOS 17 无此属性返回 0。
    static func hdrHeadroom(from data: Data) -> Float {
        guard #available(iOS 18.0, *),
              let hdr = CIImage(data: data, options: [
                .applyOrientationProperty: true,
                .expandToHDR: true]) else { return 0 }
        let headroom = hdr.contentHeadroom
        return headroom.isFinite ? headroom : 0
    }

    // MARK: - HDR gain map -> EDR 显示（相册查看）

    /// EDR 渲染目标色彩空间：相册查看页把 edrImage 渲染到
    /// rgba16Float drawable + wantsExtendedDynamicRangeContent
    /// 的 layer 时用它，高亮值 >1 才能冲出 SDR 白；渲染到
    /// sRGB drawable 会把高亮钳回 SDR（与旧相册发灰同因）。
    static let edrColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        ?? sRGBSpace

    /// gain map 乘法核：out = base * 2^(gain * stops)，
    /// stops = log2(headroom)，gain 0...1 时乘数 1...headroom，
    /// 与 ISO/Apple gain map 的 stops 语义一致。CIColorKernel
    /// 一次完成，避免多级 blend 的 alpha 预乘污染 EDR 值。
    private static let edrKernel = CIColorKernel(source: """
        kernel vec4 lumenEDRMultiply(__sample base, __sample gain,
                                     float stops) {
            float g = clamp(gain.r, 0.0, 1.0);
            float m = pow(2.0, g * stops);
            return vec4(base.rgb * m, base.a);
        }
        """)

    /// SDR 基底 + gain map 合成 EDR CIImage（相册查看用）：
    /// gain 先对齐到基底 extent（gain map 通常为基底的
    /// 1/2 或 1/4 分辨率），再按 headroom（比值，>1 可达 8）
    /// 做 2^(gain*log2(headroom)) 乘法。headroom<=1 或 gain
    /// 无效时原样返回基底。返回图高亮值 >1，调用方必须渲染
    /// 到 EDR drawable（见 edrColorSpace），否则仍是 SDR。
    /// 胶片/油润成片的 gain map 已在 renderHEIFData 里做过
    /// 亮度比补偿，这里直接乘即可，补偿不重复做。
    static func edrImage(base: CIImage, gainMap: CIImage,
                         headroom: Float) -> CIImage {
        let extent = base.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite,
              gainMap.extent.width > 0, gainMap.extent.height > 0,
              headroom.isFinite, headroom > 1.01 else { return base }
        let stops = log2(min(max(headroom, 1), 16))
        var gain = gainMap
        if gain.extent != extent {
            gain = gain.transformed(by: CGAffineTransform(
                scaleX: extent.width / gain.extent.width,
                y: extent.height / gain.extent.height))
            gain = gain.transformed(by: CGAffineTransform(
                translationX: extent.minX - gain.extent.minX,
                y: extent.minY - gain.extent.minY))
                .cropped(to: extent)
        }
        if let kernel = edrKernel,
           let out = kernel.apply(
               extent: extent,
               roiCallback: { _, rect in rect },
               arguments: [base, gain,
                           NSNumber(value: stops)]) {
            return out.cropped(to: extent)
        }
        // 核不可用回退：线性乘数 1+gain*(headroom-1) 近似
        // （高光峰值一致、中间增益略高），宁可近似不丢 HDR
        let k = CGFloat(min(max(headroom, 1), 16) - 1)
        let multiplier = gain.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 1)])
            .cropped(to: extent)
        return multiplier.applyingFilter("CIMultiplyBlendMode",
            parameters: [kCIInputBackgroundImageKey: base])
            .cropped(to: extent)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            .cropped(to: extent)
    }

    /// 从图片数据（HEIF/JPEG）直接解 EDR 图：iOS 18+ 用系统
    /// expandToHDR（headroom/gain 语义全由系统处理，最准）；
    /// iOS 17 手工基底+gain 合成，headroom 先查 gain map
    /// properties、查不到按 iPhone HDR 典型值 4 估（峰值可能
    /// 略偏，优于整张 SDR）。无 gain map 返回 SDR 基底，
    /// 解码失败返回 nil。相册大图查看走这里，不要再用
    /// UIImage(data:) 的 SDR 解码显示 HDR 照片。
    static func edrImage(from data: Data) -> CIImage? {
        if #available(iOS 18.0, *),
           let hdr = CIImage(data: data, options: [
               .applyOrientationProperty: true,
               .expandToHDR: true]),
           hdr.extent.width > 0, hdr.extent.height > 0 {
            return hdr
        }
        guard let base = CIImage(data: data, options: [
                .applyOrientationProperty: true]),
              base.extent.width > 0, base.extent.height > 0
        else { return nil }
        guard let gain = CIImage(data: data, options: [
                .applyOrientationProperty: true,
                .auxiliaryHDRGainMap: true]),
              gain.extent.width > 0, gain.extent.height > 0
        else { return base }
        let headroom = gainMapHeadroom(in: gain.properties) ?? 4
        return edrImage(base: base, gainMap: gain, headroom: headroom)
    }

    /// 在 gain map properties 里递归找 headroom 数值
    /// （键名含 headroom、值在 1...16）；找不到返回 nil。
    private static func gainMapHeadroom(in value: Any) -> Float? {
        if let dict = value as? [String: Any] {
            for (key, item) in dict {
                if key.lowercased().contains("headroom"),
                   let number = item as? NSNumber {
                    let v = number.floatValue
                    if v.isFinite, v > 1, v <= 16 { return v }
                }
                if let found = gainMapHeadroom(in: item) {
                    return found
                }
            }
        } else if let array = value as? [Any] {
            for item in array {
                if let found = gainMapHeadroom(in: item) {
                    return found
                }
            }
        }
        return nil
    }

    /// 取与成片 extent 匹配的登记 gain map：尺寸相同直接用；
    /// 成片是基底的中心裁切（一边等长、另一边更短）时按比例
    /// 同步中心裁 gain map，保持对齐；其余情况返回 nil，
    /// 宁可不带 HDR 也不错位贴别人的 gain map。
    /// 另要求成片正是最近一次 process 的输出（对象身份），
    /// 防样本对比/缩略图等无关渲染误带 gain map。
    private func registeredGainMap(forProcessed image: CIImage) -> CIImage? {
        hdrLock.lock(); defer { hdrLock.unlock() }
        guard let pair = processPairs.get(ObjectIdentifier(image)),
              pair.output === image,
              let registration = hdrRegistrations.get(
                Self.hdrKey(pair.input.extent))
        else { return nil }
        let extent = image.extent
        let base = registration.baseExtent
        let gain = registration.gainMap
        if abs(extent.width - base.width) <= 2,
           abs(extent.height - base.height) <= 2 {
            return gain
        }
        let centerCrop = (abs(extent.width - base.width) <= 2
                            && extent.height < base.height)
            || (abs(extent.height - base.height) <= 2
                && extent.width < base.width)
        guard centerCrop, base.width > 0, base.height > 0 else {
            return nil
        }
        let sx = gain.extent.width / base.width
        let sy = gain.extent.height / base.height
        let size = CGSize(width: extent.width * sx,
                          height: extent.height * sy)
        return gain.cropped(to: CGRect(
            x: gain.extent.midX - size.width / 2,
            y: gain.extent.midY - size.height / 2,
            width: size.width, height: size.height))
            .settingStringProperties(gain.properties)
    }



    // MARK: - 光圈实时预览掩膜（Vision 前景分割，低频缓存）

    /// 预览掩膜缓存：Vision 前景实例分割（人物/静物/宠物
    /// 主体都覆盖）约 8fps 在后台队列跑 512 宽小图，预览
    /// 管线只读缓存掩膜做低分辨率虚化，不碰采集管线、
    /// 不加 DepthDataOutput（避免与 4K120/Live/RAW 抢
    /// format）；成片仍用系统真实深度/抠图，预览是近似。
    private let previewMaskLock = NSLock()
    private var previewMask: CIImage?
    private var previewMaskAt: TimeInterval = 0
    private var previewMaskBusy = false
    /// 预览分割错误只记一次（成功后重置），防 8fps 刷日志；
    /// 只在 previewMaskQueue 串行访问，无需额外锁。
    private var previewMaskErrorLogged = false
    private let previewMaskQueue = DispatchQueue(
        label: "film.aperture.preview", qos: .userInitiated)

    /// 预览帧提交（Coordinator draw 调用，内部节流+单飞）：
    /// 光圈开时才提交；掩膜过期（>1.5s）预览自动不虚，
    /// 宁可清晰也不拿旧掩膜错位虚化。
    func submitPreviewDepthFrame(_ image: CIImage) {
        let now = Date().timeIntervalSince1970
        previewMaskLock.lock()
        if previewMaskBusy || now - previewMaskAt < 0.12 {
            previewMaskLock.unlock(); return
        }
        previewMaskBusy = true; previewMaskAt = now
        previewMaskLock.unlock()
        previewMaskQueue.async { [weak self] in
            defer {
                // defer 内不许 return，只做状态恢复；嵌套
                // defer 保证 unlock 必执行、不重复解锁，
                // 所有退出路径（guard 失败/无掩膜/成功）
                // 都清 busy，previewMaskBusy 只在锁内改。
                if let self {
                    self.previewMaskLock.lock()
                    defer { self.previewMaskLock.unlock() }
                    self.previewMaskBusy = false
                }
            }
            guard let self else { return }
            var small = image
            if small.extent.width > 512 {
                let s = 512 / small.extent.width
                small = small.transformed(
                    by: CGAffineTransform(scaleX: s, y: s))
            }
            guard small.extent.width > 0, small.extent.height > 0,
                  let cg = self.context.createCGImage(
                    small, from: small.extent) else { return }
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            var maskBuffer: CVPixelBuffer?
            // 静物/通用主体：前景实例分割（iOS 17+，部署
            // 目标 17.0）。错误与无实例分开处理：抛错记
            // 日志（只记一次防刷屏）后降级人物分割；无
            // 实例是正常无主体，同样降级、不记错误。
            if #available(iOS 17.0, *) {
                let request = VNGenerateForegroundInstanceMaskRequest()
                do {
                    try handler.perform([request])
                    if let obs = request.results?.first,
                       !obs.allInstances.isEmpty {
                        maskBuffer =
                            try obs.generateScaledMaskForImage(
                                forInstances: obs.allInstances,
                                from: handler)
                    }
                } catch {
                    if !self.previewMaskErrorLogged {
                        self.previewMaskErrorLogged = true
                        BootLog.write("preview foreground mask failed: \(error)")
                    }
                }
            }
            if maskBuffer == nil {
                // 人物分割兜底（与前景实例分割是两套 API，
                // 不混用）：前景无结果/失败时保人像预览。
                let request = VNGeneratePersonSegmentationRequest()
                request.qualityLevel = .balanced
                request.outputPixelFormat =
                    kCVPixelFormatType_OneComponent8
                do {
                    try handler.perform([request])
                    maskBuffer = request.results?.first?.pixelBuffer
                } catch {
                    if !self.previewMaskErrorLogged {
                        self.previewMaskErrorLogged = true
                        BootLog.write("preview person mask failed: \(error)")
                    }
                }
            }
            guard let maskBuffer else { return }
            self.previewMaskErrorLogged = false
            let mask = CIImage(cvPixelBuffer: maskBuffer)
            self.previewMaskLock.lock()
            self.previewMask = mask
            self.previewMaskAt = Date().timeIntervalSince1970
            self.previewMaskLock.unlock()
        }
    }

    private func cachedPreviewMask() -> CIImage? {
        previewMaskLock.lock(); defer { previewMaskLock.unlock() }
        guard Date().timeIntervalSince1970 - previewMaskAt < 1.5
        else { return nil }
        return previewMask
    }

    // MARK: - 成片 Vision 主体兜底（续批十六，阶段二/三）
    //
    // 无真实深度且无 Portrait Matte 时（静物/宠物/设备不
    // 交付深度），成片此前直接返回原图、预览有虚化成片没
    // 有。现对成片原图跑一次 Vision 主体分割作兜底：
    // 前景实例分割优先（人物/静物/宠物通用），失败/无实例
    // 降级人物分割（两套 API 不混用）。这是主体遮罩、不是
    // 真实深度图：不伪造距离，虚化强度与半径封顶（见
    // applyApertureBlur matteIsEstimated），只做有限背景虚。
    // 分割失败/覆盖率异常一律返回 nil，成片原图照常保存。
    // 只经 process(visionDepthFallback: true) 显式开启
    // （拍摄成片/编辑），Live 合成与视频逐帧管线默认关，
    // 不逐帧跑 Vision、不阻塞采集线程（调用方均在后台）。
    private let finalMaskQueue = DispatchQueue(
        label: "film.aperture.final", qos: .userInitiated)
    /// 小 LRU 缓存（指纹 -> 掩膜，nil=已试过失败，容量 4）：
    /// 编辑页反复渲染/多图交替不重复分割，单槽位旧版会被
    /// 下一张覆盖。只在 finalMaskQueue 访问。
    private struct FinalMaskEntry { let mask: CIImage? }
    private var finalMaskCache =
        SmallLRU<UInt64, FinalMaskEntry>(capacity: 4)

    /// 内容指纹：32x32 量化亮度 FNV-1a，同一照片不同
    /// 缩放/裁切前版本大概率同指纹；碰撞只会复用上一张
    /// 掩膜一帧，覆盖率门控与边缘引导兜底，风险可接受。
    private func contentFingerprint(_ image: CIImage) -> UInt64 {
        let e = image.extent
        guard e.width > 0, e.height > 0 else { return 0 }
        let small = image.transformed(by: CGAffineTransform(
            translationX: -e.origin.x, y: -e.origin.y))
            .transformed(by: CGAffineTransform(
                scaleX: 32 / e.width, y: 32 / e.height))
        var px = [UInt8](repeating: 0, count: 32 * 32 * 4)
        context.render(small, toBitmap: &px, rowBytes: 32 * 4,
                       bounds: CGRect(x: 0, y: 0, width: 32, height: 32),
                       format: .RGBA8, colorSpace: Self.sRGBSpace)
        var hash: UInt64 = 0xcbf29ce484222325
        for i in stride(from: 0, to: px.count, by: 4) {
            let lum = (UInt64(px[i]) + UInt64(px[i + 1]) * 2
                       + UInt64(px[i + 2])) >> 6
            hash ^= lum
            hash &*= 0x100000001b3
        }
        hash ^= UInt64((e.width / e.height * 100).rounded())
        return hash
    }

    /// 成片主体掩膜（同步，串行队列单飞+缓存）：长边
    /// 1280 小图分割，掩膜坐标与原图同宽高比，成片侧
    /// alignedToExtent 对齐。覆盖率 <2%（无主体）或
    /// >92%（整图误检）拒绝，宁可不虚不乱虚。
    private func finalSubjectMask(for image: CIImage) -> CIImage? {
        finalMaskQueue.sync {
            let fingerprint = contentFingerprint(image)
            if let cache = finalMaskCache.get(fingerprint) {
                return cache.mask
            }
            let mask = computeFinalSubjectMask(image)
            finalMaskCache.set(FinalMaskEntry(mask: mask),
                               for: fingerprint)
            return mask
        }
    }

    private func computeFinalSubjectMask(_ image: CIImage) -> CIImage? {
        let e = image.extent
        guard e.width >= 64, e.height >= 64,
              e.width.isFinite, e.height.isFinite else { return nil }
        var small = image.transformed(by: CGAffineTransform(
            translationX: -e.origin.x, y: -e.origin.y))
        let longSide = max(e.width, e.height)
        if longSide > 1280 {
            let scale = 1280 / longSide
            small = small.transformed(
                by: CGAffineTransform(scaleX: scale, y: scale))
        }
        guard let cg = context.createCGImage(small, from: small.extent)
        else { return nil }
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        var maskBuffer: CVPixelBuffer?
        var source = "none"
        if #available(iOS 17.0, *) {
            let request = VNGenerateForegroundInstanceMaskRequest()
            do {
                try handler.perform([request])
                if let obs = request.results?.first,
                   !obs.allInstances.isEmpty {
                    maskBuffer = try obs.generateScaledMaskForImage(
                        forInstances: obs.allInstances, from: handler)
                    source = "foreground"
                }
            } catch {
                BootLog.write("final foreground mask failed: \(error)")
            }
        }
        if maskBuffer == nil {
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .accurate
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            do {
                try handler.perform([request])
                maskBuffer = request.results?.first?.pixelBuffer
                if maskBuffer != nil { source = "person" }
            } catch {
                BootLog.write("final person mask failed: \(error)")
            }
        }
        guard let maskBuffer else {
            BootLog.write("final subject mask none, keep original")
            return nil
        }
        let mask = CIImage(cvPixelBuffer: maskBuffer)
        // 覆盖率门控：96 宽采样主体占比
        let me = mask.extent
        guard me.width > 0, me.height > 0 else { return nil }
        let w = 96
        let h = max(1, Int(96 * me.height / me.width))
        let mSmall = mask.transformed(by: CGAffineTransform(
            translationX: -me.origin.x, y: -me.origin.y))
            .transformed(by: CGAffineTransform(
                scaleX: CGFloat(w) / me.width,
                y: CGFloat(h) / me.height))
        var mpx = [Float](repeating: 0, count: w * h)
        context.render(mSmall, toBitmap: &mpx, rowBytes: w * 4,
                       bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       format: .Rf, colorSpace: nil)
        let covered = mpx.filter { $0 > 0.5 }.count
        let coverage = Double(covered) / Double(max(1, w * h))
        BootLog.write("final subject mask source=\(source) coverage=\(String(format: "%.2f", coverage))")
        guard coverage >= 0.02, coverage <= 0.92 else { return nil }
        return mask
    }

    // MARK: - 专业景深引擎（续批十四）
    //
    // 连续视差场 -> 光学弥散圆（CoC）场 -> 4 层分带散景合成，
    // 不是主体/背景二值掩膜整图模糊：
    //  * 光学模型：CoC ∝ f²/N · |d - df|（d=视差≈1/距离，
    //    df=焦平面视差，f=等效焦距，N=模拟 ƒ 值），焦平面
    //    两侧景深容差随 N 增大；不同距离虚化程度连续变化。
    //  * 边缘引导：CoC 场先经 CIGuidedFilter 以原图为引导
    //    精修（贴合发丝/肩部等真实边缘），再叠 matte 主体
    //    保护（matte 内 CoC 压低），防虚化穿透与光晕。
    //  * 前景遮挡：CoC 核同时输出前景标记（d>df），合成
    //    先背景层、后前景层，前景掩膜腐蚀收缩，前景散景
    //    不漫过主体边缘。
    //  * 预览一致：预览无真实深度时 Vision matte 生成伪
    //    CoC 场，走同一套分层合成与半径缩放，ƒ 变化的
    //    相对强弱与成片一致（绝对量近似，如实标注）。

    /// CoC 核：输入视差 d 与 matte m（无 matte 传黑图），
    /// 输出 R=CoC(0...1) G=前景标记 B=matte。
    /// gain = f² 归一化 / N，tol = 景深容差（视差域）。
    private static let cocKernel = CIColorKernel(source: """
        kernel vec4 lumenCoC(__sample d, __sample m, float focal,
                             float gain, float tol) {
            float diff = d.r - focal;
            float coc = clamp((abs(diff) - tol) * gain, 0.0, 1.0);
            coc = coc * coc * (3.0 - 2.0 * coc);
            float fg = smoothstep(tol, tol * 3.0 + 0.001, diff);
            return vec4(coc, fg, clamp(m.r, 0.0, 1.0), 1.0);
        }
        """)

    /// 分带权重核：第 band 层（0...3）权重，CoC 进入该带
    /// 渐满；fgMode 0=背景层 1=前景层，另一侧权重归零。
    private static let cocBandKernel = CIColorKernel(source: """
        kernel vec4 lumenCoCBand(__sample c, float band,
                                 float fgMode) {
            float w = clamp(c.r * 4.0 - band, 0.0, 1.0);
            w = w * w * (3.0 - 2.0 * w);
            float side = fgMode > 0.5 ? c.g : 1.0 - c.g;
            float v = w * side;
            return vec4(v, v, v, 1.0);
        }
        """)

    /// matte-only 伪 CoC 核（预览/无深度）：主体外 CoC =
    /// strength，前景标记 0（全按背景处理）。
    private static let matteCoCKernel = CIColorKernel(source: """
        kernel vec4 lumenMatteCoC(__sample m, float strength) {
            float coc = clamp((1.0 - m.r) * strength, 0.0, 1.0);
            return vec4(coc, 0.0, clamp(m.r, 0.0, 1.0), 1.0);
        }
        """)

    /// 采样焦平面视差：焦点 16x16 邻域 Float 均值；
    /// 焦点坐标成片归一化（x 右 y 下），CIImage y 向上翻转。
    private func focalDisparity(depth: CIImage,
                                focus: CGPoint) -> Float? {
        let e = depth.extent
        guard e.width > 0, e.height > 0 else { return nil }
        let cx = e.origin.x + min(max(focus.x, 0), 1) * e.width
        let cy = e.origin.y + (1 - min(max(focus.y, 0), 1)) * e.height
        let rect = CGRect(x: cx - 8, y: cy - 8, width: 16, height: 16)
            .intersection(e)
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        let w = Int(rect.width), h = Int(rect.height)
        var pixels = [Float](repeating: 0, count: w * h)
        context.render(depth, toBitmap: &pixels, rowBytes: w * 4,
                       bounds: rect, format: .Rf,
                       colorSpace: nil)
        let valid = pixels.filter { $0.isFinite && $0 > 0 }
        guard !valid.isEmpty else { return nil }
        return valid.reduce(0, +) / Float(valid.count)
    }

    /// 无点按焦点时估计焦平面：matte 主体区视差均值优先
    /// （人物/静物主体即焦点），无 matte 取视差 70 分位
    /// （近景主体）。96 宽小图采样，不碰全图。
    private func estimateFocusDisparity(depth: CIImage,
                                        matte: CIImage?) -> Float? {
        let e = depth.extent
        guard e.width > 0, e.height > 0 else { return nil }
        let w = 96
        let h = max(1, Int(96 * e.height / e.width))
        let small = depth.transformed(by: CGAffineTransform(
            scaleX: CGFloat(w) / e.width,
            y: CGFloat(h) / e.height))
        var dpx = [Float](repeating: 0, count: w * h)
        context.render(small, toBitmap: &dpx, rowBytes: w * 4,
                       bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       format: .Rf, colorSpace: nil)
        if let matte, matte.extent.width > 0 {
            let me = matte.extent
            let mSmall = matte.transformed(by: CGAffineTransform(
                scaleX: CGFloat(w) / me.width,
                y: CGFloat(h) / me.height))
            var mpx = [Float](repeating: 0, count: w * h)
            context.render(mSmall, toBitmap: &mpx, rowBytes: w * 4,
                           bounds: CGRect(x: 0, y: 0,
                                          width: w, height: h),
                           format: .Rf, colorSpace: nil)
            var sum: Float = 0, count = 0
            for i in 0..<(w * h) where mpx[i] > 0.5
                && dpx[i].isFinite && dpx[i] > 0 {
                sum += dpx[i]; count += 1
            }
            if count >= 8 { return sum / Float(count) }
        }
        let valid = dpx.filter { $0.isFinite && $0 > 0 }.sorted()
        guard !valid.isEmpty else { return nil }
        return valid[min(valid.count - 1,
                         Int(Double(valid.count) * 0.7))]
    }

    /// 掩膜/深度对齐成片 extent（原点归零 -> 缩放 -> 平移）。
    /// 宽高比与成片不一致时先居中裁到成片宽高比再缩放，
    /// 不非等比拉伸（拉伸会让主体保护/深度层整体错位）；
    /// 正常同宽高比（深度/matte 与照片同画幅）不裁。
    private func alignedToExtent(_ img: CIImage,
                                 _ extent: CGRect) -> CIImage? {
        var img = img
        var e = img.extent
        guard e.width > 0, e.height > 0,
              extent.width > 0, extent.height > 0 else { return nil }
        let imgAspect = e.width / e.height
        let targetAspect = extent.width / extent.height
        if abs(imgAspect - targetAspect) / targetAspect > 0.02 {
            let cropSize = imgAspect > targetAspect
                ? CGSize(width: e.height * targetAspect,
                         height: e.height)
                : CGSize(width: e.width,
                         height: e.width / targetAspect)
            img = img.cropped(to: CGRect(
                x: e.midX - cropSize.width / 2,
                y: e.midY - cropSize.height / 2,
                width: cropSize.width, height: cropSize.height))
            e = img.extent
            guard e.width > 0, e.height > 0 else { return nil }
        }
        return img.transformed(by: CGAffineTransform(
            translationX: -e.origin.x, y: -e.origin.y))
            .transformed(by: CGAffineTransform(
                scaleX: extent.width / e.width,
                y: extent.height / e.height))
            .transformed(by: CGAffineTransform(
                translationX: extent.origin.x,
                y: extent.origin.y))
            .cropped(to: extent)
    }

    /// 光圈景深虚化：连续 CoC 场 4 层分带散景。
    /// focalLengthMM 为等效焦距（EXIF 读回，缺省 24）：
    /// 长焦同 ƒ 虚化更强，符合光学模型 f² 关系（归一化
    /// 到 24mm 基准并钳制，防极端值爆半径）。
    private func applyApertureBlur(_ image: CIImage,
                                   adj: FilmAdjustments,
                                   extent: CGRect,
                                   depthImage: CIImage?,
                                   matteImage: CIImage?,
                                   focusPoint: CGPoint? = nil,
                                   focalLengthMM: Double = 24,
                                   matteIsEstimated: Bool = false)
        -> CIImage {
        guard adj.aperture < 15.9,
              depthImage != nil || matteImage != nil,
              extent.width > 0, extent.height > 0 else { return image }
        let fNumber = min(max(adj.aperture, 1.4), 8)
        let maxSide = max(extent.width, extent.height)
        // 最大散景半径：ƒ/1.4 全 CoC 时约长边 1.6%；
        // Vision 估计遮罩无真实距离，半径封顶 65% 有限虚
        let maxRadius = maxSide * (matteIsEstimated ? 0.0104 : 0.016)
        guard maxRadius > 0.5 else { return image }

        // 1) CoC 场（对齐成片尺寸）
        var coc: CIImage?
        if let depthImage,
           let focal = focusPoint.flatMap({
               focalDisparity(depth: depthImage, focus: $0)
           }) ?? estimateFocusDisparity(depth: depthImage,
                                        matte: matteImage),
           let kernel = Self.cocKernel,
           let depthAligned = alignedToExtent(depthImage, extent) {
            let matteAligned = matteImage.flatMap {
                alignedToExtent($0, extent)
            } ?? CIImage(color: .black).cropped(to: extent)
            // 光学增益：CoC = (f/24)² · 1.4/N · (|d-df|-tol)
            // 主体 1m(df=1)、背景无穷(d=0)、24mm、ƒ/1.4 时
            // CoC≈1 全虚；ƒ/8 时 ≈0.18 轻虚；主体 3m 时
            // 背景 CoC≈0.33——距离越远虚化越弱，合光学。
            let focalNorm = min(max(focalLengthMM, 13), 120) / 24
            let gain = Float(focalNorm * focalNorm * 1.4 / fNumber)
            // 景深容差（视差域）：N 越大容差越宽
            let tol = Float(0.006 * fNumber) * max(focal, 0.15)
            coc = kernel.apply(
                extent: extent,
                roiCallback: { _, rect in rect },
                arguments: [depthAligned, matteAligned,
                            NSNumber(value: focal),
                            NSNumber(value: gain),
                            NSNumber(value: tol)])
        } else if let matteImage,
                  let matteAligned = alignedToExtent(matteImage,
                                                     extent),
                  let kernel = Self.matteCoCKernel {
            // 无深度（预览 Vision matte）：伪 CoC，ƒ 强弱
            // 映射与深度路径同量级，预览/成片相对一致
            // 估计遮罩强度封顶 0.62：遮罩不是深度，
            // 不冒充 ƒ/1.4 全虚，背景有限虚化保层次
            let strength = matteIsEstimated
                ? min(Float(0.22 + 0.78 * 1.4 / fNumber), 0.62)
                : Float(0.22 + 0.78 * 1.4 / fNumber)
            coc = kernel.apply(
                extent: extent,
                roiCallback: { _, rect in rect },
                arguments: [matteAligned,
                            NSNumber(value: strength)])
        }
        guard var cocField = coc else { return image }

        // 2) 边缘引导精修：以原图为 guide 的 guided filter
        // 让 CoC 贴合真实边缘（发丝/肩部），防光晕穿透；
        // 滤镜不可用时退化为轻模糊羽化，不硬崩。
        if let guided = CIFilter(name: "CIGuidedFilter") {
            guided.setValue(cocField, forKey: kCIInputImageKey)
            guided.setValue(image, forKey: "inputGuideImage")
            guided.setValue(max(2, maxSide * 0.004),
                            forKey: kCIInputRadiusKey)
            guided.setValue(0.02, forKey: "inputEpsilon")
            if let refined = guided.outputImage {
                cocField = refined.cropped(to: extent)
            }
        } else {
            cocField = cocField.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [
                    kCIInputRadiusKey: max(1, maxSide * 0.002)])
                .cropped(to: extent)
        }
        // matte 主体保护：主体内 CoC 压到 10%（引导精修后
        // 再保险，头发边缘 matte 不全时靠 guided 贴边）
        if let matteImage,
           var matteAligned = alignedToExtent(matteImage, extent) {
            if matteIsEstimated {
                // 估计遮罩边缘不如系统抠图准：保护区微膨胀
                // 约长边 0.08%，防虚化吃进头发/物体轮廓，
                // 代价是边缘一圈略锐，好过光晕穿透
                matteAligned = matteAligned.clampedToExtent()
                    .applyingFilter("CIMorphologyMaximum", parameters: [
                        kCIInputRadiusKey:
                            max(1, maxSide * 0.0008)])
                    .cropped(to: extent)
            }
            let protect = matteAligned.applyingFilter(
                "CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: -0.9, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                    // G/B 恒 1：只压 R(CoC)，前景标记不丢
                    "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0)])
            cocField = cocField.applyingFilter(
                "CIMultiplyCompositing",
                parameters: [kCIInputBackgroundImageKey: protect])
                .cropped(to: extent)
        }

        // 3) 4 层分带合成：半径按带中心 CoC 比例，最大层
        // 用圆盘散景（CIDiscBlur，高光成圆斑），其余高斯。
        // 先背景层（远景不漫主体），后前景层（掩膜腐蚀
        // 收缩，前景散景不盖主体边缘）。
        guard let bandKernel = Self.cocBandKernel else { return image }
        var out = image
        for fgMode in [0, 1] {
            for band in 0..<4 {
                let center = (Double(band) + 0.5) / 4
                let radius = maxRadius * CGFloat(center)
                guard radius > 0.4,
                      var weight = bandKernel.apply(
                        extent: extent,
                        roiCallback: { _, rect in rect },
                        arguments: [cocField,
                                    NSNumber(value: Float(band)),
                                    NSNumber(value: Float(fgMode))])
                else { continue }
                if fgMode == 1 {
                    // 前景权重腐蚀：散景向内收，保主体边缘
                    weight = weight.applyingFilter(
                        "CIMorphologyMinimum", parameters: [
                            kCIInputRadiusKey:
                                max(1, maxSide * 0.0025)])
                        .cropped(to: extent)
                }
                let blurred: CIImage
                if band == 3 {
                    blurred = image.clampedToExtent()
                        .applyingFilter("CIDiscBlur", parameters: [
                            kCIInputRadiusKey: radius])
                        .cropped(to: extent)
                } else {
                    blurred = image.clampedToExtent()
                        .applyingFilter("CIGaussianBlur", parameters: [
                            kCIInputRadiusKey: radius])
                        .cropped(to: extent)
                }
                out = blurred.applyingFilter("CIBlendWithMask",
                    parameters: [kCIInputBackgroundImageKey: out,
                                 kCIInputMaskImageKey: weight])
                    .cropped(to: extent)
            }
        }
        return checkedSize(out, extent: extent, stage: "aperture")
    }

    /// 查成片对应的原基底（process 输入），身份不符返回 nil；
    /// clear=true 时无论是否匹配都清掉配对（渲染成功后释放
    /// 对整张配方的强引用）。
    private func processInput(matching image: CIImage,
                              clear: Bool) -> CIImage? {
        hdrLock.lock(); defer { hdrLock.unlock() }
        let key = ObjectIdentifier(image)
        guard let pair = processPairs.get(key),
              pair.output === image else { return nil }
        if clear { processPairs.remove(key) }
        return pair.input
    }

    // MARK: - 主管线

    /// 主管线入口：成片渲染（非预览、大图）时登记输入/输出
    /// 配对，供 renderHEIF 做 gain map 亮度补偿；其余行为
    /// 与 processImpl 完全一致。
    func process(_ input: CIImage, stock: FilmStock, adj: FilmAdjustments,
                 cubeLUT: CubeLUT? = nil, seed: CGFloat = 0,
                 zebra: Bool = false, preview: Bool = false,
                 focusPoint: CGPoint? = nil,
                 depthImage: CIImage? = nil,
                 matteImage: CIImage? = nil,
                 focalLengthMM: Double = 24,
                 visionDepthFallback: Bool = false) -> CIImage {
        let output = processImpl(input, stock: stock, adj: adj,
                                 cubeLUT: cubeLUT, seed: seed,
                                 zebra: zebra, preview: preview,
                                 focusPoint: focusPoint,
                                 depthImage: depthImage,
                                 matteImage: matteImage,
                                 focalLengthMM: focalLengthMM,
                                 visionDepthFallback: visionDepthFallback)
        if !preview, input.extent.width >= 1000,
           input.extent.width.isFinite {
            hdrLock.lock()
            processPairs.set((input: input, output: output),
                             for: ObjectIdentifier(output))
            hdrLock.unlock()
        }
        return output
    }

    /// preview=true（取景）：只做曝光 + LUT/矩阵/曲线/饱和等色彩步 +
    /// 强度混合 + 斑马纹；跳过颗粒/halation/暗角/漏光/
    /// 质感光晕柔肤/机身柔化/锐化等重活与发雾项，取景更透、更省电。
    /// preview=false（成片/Live/编辑保存）：全套不变（各发雾项已收敛）。
    /// 光圈景深（Fu 恢复）：adj.aperture<16 且有深度/抠图时
    /// 成片掩膜虚化（预览不虚，保取景流畅与原生）。
    private func processImpl(_ input: CIImage, stock: FilmStock,
                             adj: FilmAdjustments,
                 cubeLUT: CubeLUT? = nil, seed: CGFloat = 0,
                 zebra: Bool = false, preview: Bool = false,
                 focusPoint: CGPoint? = nil,
                 depthImage: CIImage? = nil,
                 matteImage: CIImage? = nil,
                 focalLengthMM: Double = 24,
                 visionDepthFallback: Bool = false) -> CIImage {
        // 成片 Vision 兜底：无真实深度且无系统抠图时才跑
        // （真实深度优先，不重复分割）；失败返回 nil 走
        // 原图。预览走缓存掩膜，不在此同步分割。
        let visionMatte = (!preview && visionDepthFallback
            && adj.aperture < 15.9
            && depthImage == nil && matteImage == nil)
            ? finalSubjectMask(for: input) : nil
        let effectiveMatte = matteImage ?? visionMatte
            ?? (preview ? cachedPreviewMask() : nil)
        var img = input
        let extent = img.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite else { return input }

        // 原片：一键关闭全部模拟/质感/颗粒/暗角直拍；
        // 默认无锐化，只有用户在原片页主动开锐化才轻微锐化。
        if adj.originalMode {
            var out = input
            // 采集恒 .quality 后系统已做 Deep Fusion 锐化：
            // 原生不再叠 unsharp（叠了出光晕假锐、画质更差）；
            // 油润走「数毛不锐化」干净向（续批三十五）：不靠
            // 糊出油感——无光晕、无抬黑、饱和微收、黑位扎实、
            // 高光肩部平缓滚降，再以大半径低量微反差立住
            // 纹理（局部中高频对比，非边缘锐化、无白边），
            // 最后极轻去锐化混合只压系统锐化峰。预览同步
            // 影调/色彩步（所见接近成片），重活只在成片。
            if !adj.sharpeningEnabled {
                out = applyOilyClean(out, extent: extent,
                                     preview: preview)
            }
            out = applyApertureBlur(
                out, adj: adj, extent: extent,
                depthImage: depthImage,
                matteImage: effectiveMatte,
                focusPoint: focusPoint,
                focalLengthMM: focalLengthMM,
                matteIsEstimated: visionMatte != nil)
            if zebra { out = applyZebra(out, extent: extent) }
            return checkedSize(out, extent: extent, stage: "original")
        }

        // 0) 后期曝光（EV），预览/编辑实时生效
        if abs(adj.exposure) > 0.001 {
            img = img.applyingFilter("CIExposureAdjust",
                                     parameters: [kCIInputEVKey: adj.exposure])
        }

        if let cubeLUT {
            // 有真实 .cube LUT 时优先用 LUT 定色（RawTherapee / t3mujinpack 等开源库）
            img = cubeLUT.apply(to: img) ?? img
        } else {
            // 1) 白平衡倾向
            if stock.temperatureShift != 0 || stock.tintShift != 0 {
                let neutral = CIVector(x: 6500, y: 0)
                let target = CIVector(x: 6500 - stock.temperatureShift, y: stock.tintShift)
                img = img.applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": neutral, "inputTargetNeutral": target])
            }
            // 2) 色彩矩阵
            if let m = stock.matrix, m.count == 12 {
                img = img.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: m[0], y: m[1], z: m[2], w: 0),
                    "inputGVector": CIVector(x: m[4], y: m[5], z: m[6], w: 0),
                    "inputBVector": CIVector(x: m[8], y: m[9], z: m[10], w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                    "inputBiasVector": CIVector(x: m[3], y: m[7], z: m[11], w: 0)])
            }
            // 3) 特性曲线（趾部抬黑、肩部压高光）
            let pts = stock.toneCurve
            if pts.count == 5 {
                img = img.applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: pts[0].0, y: pts[0].1),
                    "inputPoint1": CIVector(x: pts[1].0, y: pts[1].1),
                    "inputPoint2": CIVector(x: pts[2].0, y: pts[2].1),
                    "inputPoint3": CIVector(x: pts[3].0, y: pts[3].1),
                    "inputPoint4": CIVector(x: pts[4].0, y: pts[4].1)])
            }
            // 4) 饱和 / 对比 / 亮度
            img = img.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: stock.isMonochrome ? 0 : stock.saturation,
                kCIInputContrastKey: stock.contrast,
                kCIInputBrightnessKey: stock.brightness])
        }

        // 4.5) 用户对比 / 饱和微调（倍率，1 = 不变）
        if abs(adj.contrast - 1) > 0.001 || abs(adj.saturation - 1) > 0.001 {
            img = img.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: adj.saturation,
                kCIInputContrastKey: adj.contrast,
                kCIInputBrightnessKey: 0])
        }

        // 4.6) 「自定义」二维调色板（原生摄影风格）：
        // 色调 = 冷暖 + 对比曲线偏移，颜色 = 饱和/色偏，调色板 = 整体强度
        img = applyPalette(img, adj: adj)

        // 4.7) 黑位锚定（去雾）：烘焙 LUT 的抬黑在强度混合前先压实一档，
        // 中间调锚定 0.5 不动、高光微提，负片/怀旧的褪色感仍保留大半。
        // 预览与成片共用此色彩步，所见黑位一致，不再雾蒙蒙发白。
        img = img.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0),
            "inputPoint1": CIVector(x: 0.15, y: 0.135),
            "inputPoint2": CIVector(x: 0.5, y: 0.5),
            "inputPoint3": CIVector(x: 0.85, y: 0.865),
            "inputPoint4": CIVector(x: 1, y: 1)])

        // 4.8) 色彩细节（Fu：差不多，优化细节）：轻 vibrance
        // 只补低饱和区、保护已饱和色与肤色不溢出，不改性格/强度
        img = img.applyingFilter("CIVibrance",
                                 parameters: ["inputAmount": 0.10])
        // 5) Halation（仅成片）：只提取真高光（阈值抬高，中间调不进）、
        // 小半径暖红晕、按量缩放 alpha 后滤色。旧版 brightness -0.72
        // 把 glow 压到近黑近乎失效且不可控，改成显式缩放，量可预测。
        let halationAmount = stock.halation * (0.25 + adj.halation * 1.1)
        if !preview, halationAmount > 0.01 {
            var glow = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1.45, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1.1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.5, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: -1.0, y: -1.05, z: -1.05, w: 0)])
            let radius = max(extent.width, extent.height) * 0.008
            glow = glow.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: extent)
            let glowScale = CGFloat(min(0.35, halationAmount * 0.55))
            glow = glow.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: glowScale, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: glowScale, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: glowScale, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: glowScale)])
            img = glow.applyingFilter("CIScreenBlendMode",
                                     parameters: [kCIInputBackgroundImageKey: img])
                .cropped(to: extent)
        }

        // 6) 漏光：右上角暖色径向渐变，滤色叠加
        if !preview, adj.lightLeak > 0.01 {
            guard let leak = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: extent.maxX, y: extent.maxY),
                "inputRadius0": 0,
                "inputRadius1": max(extent.width, extent.height) * 0.9,
                "inputColor0": CIColor(red: 1.0, green: 0.45, blue: 0.15, alpha: adj.lightLeak * 0.85),
                "inputColor1": CIColor(red: 1.0, green: 0.2, blue: 0.05, alpha: 0)])?.outputImage else {
                return checkedSize(img, extent: extent, stage: "lightLeak")
            }
            img = leak.applyingFilter("CIScreenBlendMode",
                                      parameters: [kCIInputBackgroundImageKey: img])
                .cropped(to: extent)
        }

        // 8) 暗角（CIVignette 无 inputCenter，真机 setValue 抛 NSUnknownKeyException 闪退；
        // CIVignetteEffect 才有 inputCenter/inputRadius/inputIntensity/inputFalloff）
        if !preview, adj.vignette > 0.01 {
            img = img.applyingFilter("CIVignetteEffect", parameters: [
                kCIInputCenterKey: CIVector(x: extent.midX, y: extent.midY),
                kCIInputIntensityKey: adj.vignette * 0.7,
                kCIInputRadiusKey: max(extent.width, extent.height) * 0.75,
                "inputFalloff": 0.5])
        }

        // 9) 总强度混合重映射（Fu 2026-12-27）：默认滑条在
        // 约 2/3 处（66%）就有旧版 90 多的效果，右侧留加力。
        // 分段线性：UI 0.66 -> 实际 0.6045（=旧 0.93×0.65，
        // 默认效果不抬），UI 1.0 -> 实际 0.75 封顶（比旧满格
        // 0.65 更强但仍不过艳）。各风格默认 0.64-0.68 实际
        // 0.586-0.617，与旧默认 0.585-0.624 基本一致。
        let uiStrength = min(max(adj.strength, 0), 1.0)
        let effectiveStrength = uiStrength <= 0.66
            ? uiStrength * 0.916
            : 0.6045 + (uiStrength - 0.66) * 0.428
        if effectiveStrength < 0.999 {
            let k = effectiveStrength
            let faded = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: k)])
            img = faded.applyingFilter("CISourceOverCompositing",
                                       parameters: [kCIInputBackgroundImageKey: input])
                .cropped(to: extent)
        }
        // 9.2) 色彩守护（与 LUT 解耦，续批三十六）：强度混合
        // 之后独立一层——高光肩部滚降（默认强度 1→0.988，
        // 压霓虹/逆光炸色死白）+ 肤色/美食暖色过饱和钳制
        // （防偏绿发灰、红黄串色发腻）+ 暗部轻去饱和（防
        // 暗部彩噪发脏）。量随实际强度缩放，强度 0 恒等；
        // 预览与成片共用此步，所见与成片一致，不改性格。
        img = applyFilterGuard(img, amount: effectiveStrength,
                               extent: extent)

        // 9.3) 中间调微反差：大半径（长边 0.6%）低量局部
        // 对比，纹理立得住、无边缘白边（非锐化）；半径按
        // extent 比例，预览降采样与成片观感对齐。量随强度
        // 缩放，默认约 0.05，克制不抢性格。
        if effectiveStrength > 0.01 {
            let maxSide = max(extent.width, extent.height)
            img = img.clampedToExtent()
                .applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: max(3, maxSide * 0.006),
                    kCIInputIntensityKey: 0.08 * effectiveStrength])
                .cropped(to: extent)
        }

        // 9.4) 最自然状态：不锐化、也不刻意柔和，默认不做任何清晰度处理。
        // 只有用户主动选质感「柔肤/胶片」档时才降锐（见 applyTexture）。

        // 9.5) 质感（原生摄影风格）：在影调强度混合之后独立叠加，
        // 与胶片影调/参数面板共存不冲突
        if !preview {
            img = applyTexture(img, adj: adj, extent: extent)
            img = applySoftnessClarity(img, stock: stock, adj: adj, extent: extent)
        }

        // 9.6) 光圈景深虚化（预览用 Vision 缓存掩膜低清虚，
        // 成片用真实深度/抠图；颗粒之前虚、颗粒后叠保胶片感）
        img = applyApertureBlur(
            img, adj: adj, extent: extent,
            depthImage: depthImage,
            matteImage: effectiveMatte,
            focusPoint: focusPoint,
            focalLengthMM: focalLengthMM,
            matteIsEstimated: visionMatte != nil)

        // 10) 颗粒（独立开关，可叠加任意质感；强度沿用参数面板数值）：随机噪声 → 单色 → 按亮度加权（中间调最明显，模拟卤化银统计）
        let grainAmount = (!preview && adj.grainEnabled && adj.texture == .grain)
            ? (adj.texture == .grain ? adj.grain * 0.9 : stock.grain * adj.grain * 1.4) : 0
        if grainAmount > 0.01 {
            guard var noise = CIFilter(name: "CIRandomGenerator")?.outputImage else {
                return checkedSize(img, extent: extent, stage: "grain")
            }
            // 颗粒大小独立可调：grainSize 0=细腻 1=粗颗粒
            let baseScale = max(1.0, extent.width / 1400.0)
            let scale = baseScale * CGFloat(0.35 + adj.grainSize * 1.9)
            noise = noise.transformed(by: CGAffineTransform(scaleX: scale, y: scale)
                .translatedBy(x: seed.truncatingRemainder(dividingBy: 997) * 137.0,
                              y: seed.truncatingRemainder(dividingBy: 991) * 89.0))
                .cropped(to: extent)
            // 亮度加权颗粒（续批三十六）：中间调最明显，暗部
            // 克制防糊成团、高光更细防脏；旧版恒定 alpha
            // overlay 全图一刀切，注释写了加权实际没做。
            if let kernel = Self.grainKernel,
               let grained = kernel.apply(
                   extent: extent,
                   roiCallback: { _, rect in rect },
                   arguments: [img, noise,
                               NSNumber(value: grainAmount * 0.22)]) {
                img = grained.cropped(to: extent)
            } else {
                noise = noise.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0),
                    "inputGVector": CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0),
                    "inputBVector": CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: grainAmount * 0.10)])
                img = noise.applyingFilter("CIOverlayBlendMode",
                                           parameters: [kCIInputBackgroundImageKey: img])
                    .cropped(to: extent)
            }
        }

        if zebra { img = applyZebra(img, extent: extent) }
        return checkedSize(img, extent: extent, stage: "process")
    }

    /// 尺寸不变式：管线输出像素尺寸必须恒等于输入 extent，任何滤镜
    /// （模糊扩边、噪声缩放、渐变无限 extent）都不得放大像素。
    /// 439MP bug（18144×24192 = 48MP 原图 3 倍）根源不在这里，而在
    /// drawMarks 旧实现：UIGraphicsImageRenderer(size:) 默认 scale =
    /// 屏幕 scale（3x），size 又是像素数，于是位图被放大 3 倍；
    /// 已在 drawMarks 固定 format.scale = 1 并按像素尺寸建画布。
    /// 这里再加断言+日志兜底，尺寸一变立刻能在日志里定位阶段。
    private func checkedSize(_ img: CIImage, extent: CGRect, stage: String) -> CIImage {
        let out = img.cropped(to: extent)
        if out.extent.size != extent.size {
            NSLog("[LumenFilm] size mismatch stage=%@ in=%@ out=%@",
                  stage, NSCoder.string(for: extent.size),
                  NSCoder.string(for: out.extent.size))
            assertionFailure("FilmProcessor size mismatch at \(stage): "
                + "\(extent.size) -> \(out.extent.size)")
        }
        return out
    }

    /// 过曝斑马纹：亮度 >0.95 区域叠红白斜纹（仅预览，不进成片）
    private func applyZebra(_ img: CIImage, extent: CGRect) -> CIImage {
        var mask = img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: -0.95, y: -0.95, z: -0.95, w: 0)])
        mask = mask.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 20, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 20, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 20, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        guard let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
            "inputCenter": CIVector(x: extent.midX, y: extent.midY),
            "inputColor0": CIColor(red: 1, green: 0.1, blue: 0.1, alpha: 0.85),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0.85),
            "inputWidth": max(6, extent.width * 0.012),
            "inputSharpness": 1])?.outputImage else { return img }
        let rotated = stripes.transformed(by: CGAffineTransform(rotationAngle: .pi / 4))
        let zebraLayer = rotated.applyingFilter("CIMultiplyBlendMode",
            parameters: [kCIInputBackgroundImageKey: mask]).cropped(to: extent)
        // mask 黑处 multiply 后为黑，用 screen 前先按 mask 抠 alpha
        let keyed = zebraLayer.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0)])
        return keyed.applyingFilter("CISourceOverCompositing",
            parameters: [kCIInputBackgroundImageKey: img]).cropped(to: extent)
    }

    // MARK: - 自定义二维调色板（色调/颜色/调色板强度）

    private func applyPalette(_ img: CIImage, adj: FilmAdjustments) -> CIImage {
        let k = min(max(adj.paletteIntensity, 0), 100) / 100
        let tone = min(max(adj.paletteTone, -100), 100) / 100 * k   // -1...1
        let color = min(max(adj.paletteColor, -100), 100) / 100 * k // -1...1
        guard k > 0.001, abs(tone) > 0.001 || abs(color) > 0.001 else { return img }
        var out = img
        // 色调：冷暖（正=暖）+ 轻微洋红/绿偏移
        if abs(tone) > 0.001 {
            out = out.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 - tone * 1100, y: tone * 7)])
            // 色调曲线偏移：正=抬阴影压高光（柔和），负=压暗部提反差
            out = out.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: max(0, tone * 0.05)),
                "inputPoint1": CIVector(x: 0.25, y: 0.25 + tone * 0.035),
                "inputPoint2": CIVector(x: 0.5, y: 0.5 + tone * 0.02),
                "inputPoint3": CIVector(x: 0.75, y: 0.75 - tone * 0.02),
                "inputPoint4": CIVector(x: 1, y: 1 - max(0, tone * 0.03))])
        }
        // 颜色：饱和增减 + 色相轻移（正=偏暖红，负=偏青蓝）
        if abs(color) > 0.001 {
            out = out.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: max(0, 1 + color * 0.65),
                kCIInputContrastKey: 1 + color * 0.04,
                kCIInputBrightnessKey: 0])
            out = out.applyingFilter("CIHueAdjust", parameters: [
                kCIInputAngleKey: color * 0.12])
        }
        return out
    }

    // MARK: - 质感（标准/柔肤/光晕/胶片）

    private func applyTexture(_ img: CIImage, adj: FilmAdjustments,
                              extent: CGRect) -> CIImage {
        let t = CGFloat(min(max(adj.textureIntensity, 0), 0.65))   // 65% 封顶（Fu：原 65% 即最高）
        guard adj.texture != .standard, t > 0.01 else { return img }
        let maxSide = max(extent.width, extent.height)
        switch adj.texture {
        case .standard:
            return img
        case .softSkin:
            // 轻微降锐/皮肤柔化近似：小半径高斯混合，低强度
            let blurred = img.clampedToExtent()
                .applyingFilter("CIGaussianBlur",
                                parameters: [kCIInputRadiusKey: maxSide * 0.0035 * (0.4 + t)])
                .cropped(to: extent)
            return blend(blurred, over: img, alpha: t * 0.35, extent: extent)
        case .glow:
            // 高光柔光扩散：提取高光大半径模糊，滤色叠加
            var highlights = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1.6, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1.6, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1.6, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: -0.95, y: -0.95, z: -0.95, w: 0)])
            highlights = highlights.clampedToExtent()
                .applyingFilter("CIGaussianBlur",
                                parameters: [kCIInputRadiusKey: maxSide * 0.02 * (0.4 + t)])
                .cropped(to: extent)
            highlights = highlights.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: t * 0.55)])
            return highlights.applyingFilter("CIScreenBlendMode",
                parameters: [kCIInputBackgroundImageKey: img]).cropped(to: extent)
        case .grain:
            // 颗粒档本身不做模糊/红晕，颗粒在主管线第 10 步按 grain 强度叠加
            return img
        }
    }

    /// 机身柔化（iPhone 5 古早）+ 三级菜单清晰度：负=柔和、正=轻微清晰，
    /// 0 且机身无柔化时完全不处理，保持最自然无锐化。
    private func applySoftnessClarity(_ img: CIImage, stock: FilmStock,
                                      adj: FilmAdjustments, extent: CGRect) -> CIImage {
        let soft = min(max(stock.softness, 0), 1)
        var out = img
        if soft > 0.01 {
            let maxSide = max(extent.width, extent.height)
            let blurred = out.clampedToExtent()
                .applyingFilter("CIGaussianBlur",
                                parameters: [kCIInputRadiusKey: maxSide * 0.0016 * (0.4 + soft)])
                .cropped(to: extent)
            out = blend(blurred, over: out, alpha: CGFloat(soft * 0.4), extent: extent)
        }
        if adj.sharpeningEnabled {
            // 采集已是 .quality 多帧锐化，后处理只轻补，
            // 0.65 叠加出边缘光晕（画质差来源之一）
            let amount = 0.32
            out = out.applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: max(1.5, extent.width / 900.0),
                kCIInputIntensityKey: amount]).cropped(to: extent)
        }
        return out
    }

    /// 色彩守护核（续批三十六）：高光肩部 + 暖色过饱和
    /// 钳制 + 暗部去饱和，一次完成。amount=实际强度
    /// （默认约 0.60），0 时恒等。工作空间 sRGB，阈值按
    /// 显示值标定；只收极端，不移色相、不改各款性格。
    private static let filterGuardKernel = CIColorKernel(source: """
        kernel vec4 lumenFilterGuard(__sample s, float amount) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float lum = dot(c, vec3(0.2126, 0.7152, 0.0722));
            float mx = max(c.r, max(c.g, c.b));
            float mn = min(c.r, min(c.g, c.b));
            float chroma = mx - mn;
            float sat = chroma / max(mx, 0.001);
            // 暗部去饱和：越暗收得越多，防暗部彩噪/串色发脏
            float shadowW = 1.0 - smoothstep(0.04, 0.30, lum);
            c = mix(c, vec3(lum), 0.16 * amount * shadowW);
            // 肤色/美食暖色守护：r>g>b 的暖区且过饱和时
            // 轻收饱和，防肤色偏绿发灰、红黄串色发腻；
            // 中高亮度才生效，高光与暗部不碰
            float warm = smoothstep(0.01, 0.07, c.r - c.g)
                * smoothstep(0.0, 0.04, c.g - c.b)
                * (1.0 - smoothstep(0.50, 0.75, chroma));
            float lumW = smoothstep(0.10, 0.24, lum)
                * (1.0 - smoothstep(0.78, 0.95, lum));
            float over = smoothstep(0.42, 0.72, sat);
            c = mix(c, vec3(lum),
                    0.14 * amount * warm * lumW * over);
            // 高光肩部：0.80 以上平缓压缩，默认强度
            // 1->0.988，霓虹/逆光不炸色死白
            vec3 hi = max(c - 0.80, vec3(0.0));
            c = c - hi * (0.10 * amount);
            return vec4(c, s.a);
        }
        """)

    /// 亮度加权颗粒核：权重中间调峰值、暗部/高光收至
    /// 约 1/4，模拟卤化银统计；单色噪声只动亮度不动色相。
    private static let grainKernel = CIColorKernel(source: """
        kernel vec4 lumenGrain(__sample img, __sample noise,
                               float amount) {
            float lum = dot(img.rgb,
                            vec3(0.2126, 0.7152, 0.0722));
            float bell = smoothstep(0.03, 0.35, lum)
                * (1.0 - smoothstep(0.65, 0.97, lum));
            float weight = 0.25 + 0.75 * bell;
            float delta = (noise.r - 0.5) * amount * weight;
            return vec4(img.rgb + vec3(delta), img.a);
        }
        """)

    /// 色彩守护入口：核不可用时回退纯肩部曲线（只保
    /// 高光滚降，宁可少两项守护也不整步失效）。
    private func applyFilterGuard(_ img: CIImage, amount: Double,
                                  extent: CGRect) -> CIImage {
        guard amount > 0.01 else { return img }
        if let kernel = Self.filterGuardKernel,
           let out = kernel.apply(
               extent: extent,
               roiCallback: { _, rect in rect },
               arguments: [img, NSNumber(value: amount)]) {
            return out.cropped(to: extent)
        }
        let shoulder = 1.0 - 0.02 * amount
        return img.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0),
            "inputPoint1": CIVector(x: 0.25, y: 0.25),
            "inputPoint2": CIVector(x: 0.5, y: 0.5),
            "inputPoint3": CIVector(x: 0.8, y: 0.8),
            "inputPoint4": CIVector(x: 1, y: shoulder)])
            .cropped(to: extent)
    }

    /// 油润干净向（中画幅式「数毛不锐化」）：先影调/色彩，
    /// 再克制微反差。参数刻意保守——油润仍是无滤镜直出，
    /// 只卸油感来源，不引入风格色偏；锐化恒关。
    private func applyOilyClean(_ img: CIImage, extent: CGRect,
                                preview: Bool) -> CIImage {
        var out = img
        // 影调：黑位锚定 0 不抬灰，暗部微压实，中间调不动，
        // 高光肩部平缓压缩（0.75→0.73、1→0.97）滚降不过曝死白
        out = out.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0),
            "inputPoint1": CIVector(x: 0.25, y: 0.245),
            "inputPoint2": CIVector(x: 0.5, y: 0.5),
            "inputPoint3": CIVector(x: 0.75, y: 0.73),
            "inputPoint4": CIVector(x: 1, y: 0.97)])
        // 色彩：饱和微收去蜡感，对比极轻提；不移色相
        out = out.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 0.96,
            kCIInputContrastKey: 1.02,
            kCIInputBrightnessKey: 0])
        guard !preview else { return out.cropped(to: extent) }
        let maxSide = max(extent.width, extent.height)
        // 微反差：大半径（约长边 0.8%）低量 unsharp = 局部
        // 对比，纹理/毛发立得住；半径大故无边缘白边，
        // 量 0.10 封顶，暗部噪点不被放大成结块
        out = out.clampedToExtent()
            .applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: max(6, maxSide * 0.008),
                kCIInputIntensityKey: 0.10])
            .cropped(to: extent)
        // 极轻去锐化：小半径模糊 0.14 混合（旧 0.24），
        // 只压 Deep Fusion 边缘峰，不糊细节、不出油
        let blurred = out.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [
                kCIInputRadiusKey: max(0.8, maxSide * 0.0007)])
            .cropped(to: extent)
        return blend(blurred, over: out, alpha: 0.14, extent: extent)
    }

    private func blend(_ top: CIImage, over base: CIImage,
                       alpha: CGFloat, extent: CGRect) -> CIImage {
        let faded = top.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: alpha, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: alpha, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: alpha, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
        return faded.applyingFilter("CISourceOverCompositing",
            parameters: [kCIInputBackgroundImageKey: base]).cropped(to: extent)
    }

    // MARK: - 渲染导出

    /// 渲染为 JPEG Data（新模型：按 adj.markStyle/markPosition/
    /// customDateText 绘制水印/时间戳；原片模式不画，与旧调用方一致）。
    /// 输出像素尺寸恒等于输入 extent（见 checkedSize / drawMarks）。
    /// 例外：当前照片登记有 gain map 且成片正是刚 process 的
    /// 输出时（编辑保存链路只走这里、不传 gain map），改渲染
    /// 带 gain map 的 HEIF 数据返回——调用方按数据魔数识别
    /// HEIC 存 .HEIC，像素尺寸不变，HDR 不再在编辑保存时丢失。
    func renderJPEG(_ image: CIImage, quality: CGFloat = 0.98,
                    adj: FilmAdjustments) -> Data? {
        renderEncodedData(image, quality: quality, adj: adj)
    }

    /// 显式编码契约：登记有 gain map 时返回 HEIF（带 HDR），
    /// 否则 JPEG。落盘层必须按魔数分流扩展名（PhotoSaver
    /// isHEIF -> .HEIC，AppAlbum.save 已做）；新调用方用本名，
    /// 不要再假设 renderJPEG(adj:) 恒为 JPEG。
    func renderEncodedData(_ image: CIImage, quality: CGFloat = 0.98,
                           adj: FilmAdjustments) -> Data? {
        if let gainMap = registeredGainMap(forProcessed: image),
           let data = renderHEIFData(image: image, gainMap: gainMap,
                                     quality: quality, adj: adj) {
            return data
        }
        if adj.originalMode || adj.markStyle == .off {
            return renderJPEG(image, quality: quality, draw: nil)
        }
        return renderJPEG(image, quality: quality) { ui in
            Self.drawMarks(on: ui, adj: adj)
        }
    }

    /// 渲染 Adaptive HDR HEIF：SDR 基底（胶片处理后）+ gain map
    /// 写回同一 HEIF，系统相册按 gain map 重建高亮（屏幕高亮）。
    /// gain map 缺失/编码失败时返回 nil，调用方回退 renderJPEG。
    /// 水印开启也走这里：先把水印画进 SDR 基底再带 gain map
    /// 编码，不再因水印整张丢 HDR。
    func renderHEIF(_ image: CIImage, gainMap: CIImage?,
                    quality: CGFloat = 0.98,
                    adj: FilmAdjustments) -> Data? {
        guard let gainMap else { return nil }
        return renderHEIFData(image: image, gainMap: gainMap,
                              quality: quality, adj: adj)
    }

    /// SDR HEIF 静图（无 gain map）：Live 相机静图来自
    /// 视频帧、恒无 gain map，旧链路 renderHEIF 返回 nil
    /// 后回退 JPEG，与原生 Live 静图 HEIF 格式不一致
    /// （真机对比 JPEG 6MP vs 原生 HEIF）。本方法同
    /// renderHEIFData 的基底处理（原点归零、水印画进
    /// 基底、像素尺寸不变）但不带 gain map 编码 HEIF；
    /// 编码失败返回 nil，调用方回退 JPEG 不丢照片。
    /// 像素数仍是视频帧尺寸（4K 帧裁 3:4 约 6MP），
    /// 不放大冒充原生 24MP 照片静图。
    func renderHEIFStill(_ image: CIImage,
                         quality: CGFloat = 0.98,
                         adj: FilmAdjustments) -> Data? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite
        else { return nil }
        var base = image.cropped(to: extent).transformed(
            by: CGAffineTransform(translationX: -extent.origin.x,
                                  y: -extent.origin.y))
        if !adj.originalMode, adj.markStyle != .off {
            guard let marked = imageWithMarks(base, adj: adj) else {
                return nil
            }
            base = marked
        }
        let options: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(
                rawValue: kCGImageDestinationLossyCompressionQuality
                    as String): quality]
        guard let data = try? context.heifRepresentation(
                of: base, format: .RGBA8,
                colorSpace: Self.sRGBSpace, options: options),
              !data.isEmpty else { return nil }
        return data
    }

    /// HEIF+gain map 编码核（拍摄保存/编辑保存/归一化共用）。
    /// adj 为 nil 时不做胶片补偿、不画水印（纯转码保 HDR）。
    ///
    /// 胶片模式 HDR 减弱的根源与补偿：HDR 重建 = SDR 基底 ×
    /// (1+(headroom-1)×gain)，胶片特性曲线/LUT 的肩部把高光
    /// 基底压暗后，原样贴回原 gain map，重建峰值按基底压暗
    /// 比例同步降低（原片基底未压暗故不减弱）。Apple WWDC24
    /// 的 SDR+Gain 策略只适合裁切/旋转等几何编辑，强改亮度
    /// 需同步调整 gain map——这里按处理前后逐像素亮度比
    /// r=原基底/胶片基底 把 gain 放大 r 倍（封顶 1）：
    /// 重建 = 胶片基底 + 原基底×(headroom-1)×gain，
    /// 高光峰值基本恢复到原 HDR，gain≈0 的中间调/暗部
    /// 不受影响、胶片影调保留，且 gain≤1 保证不超原 headroom。
    func renderHEIFData(image: CIImage, gainMap: CIImage,
                        quality: CGFloat,
                        adj: FilmAdjustments?) -> Data? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite,
              gainMap.extent.width > 0, gainMap.extent.height > 0
        else { return nil }
        // gain map 几何对齐：宽高比与基底不一致（裁切/旋转
        // 后 gain 未同步裁）时居中裁 gain 到基底宽高比，
        // 不非等比拉伸（拉伸会让高光增益横向错位）；宽高比
        // 一致时原样保留 gain 原分辨率，编码器自行缩放。
        var gain = Self.alignedGainMap(gainMap, to: extent)
        // 胶片补偿（原片不补偿：基底未改，原 gain 即满强度）
        var compensated = false
        if let adj, !adj.originalMode,
           let originalBase = processInput(matching: image,
                                           clear: false),
           originalBase.extent.size == extent.size {
            gain = compensatedGainMap(gain, processed: image,
                                      originalBase: originalBase,
                                      adj: adj)
            compensated = true
        }
        // 基底与 gain map 原点必须一起归零：旧版只归零 gain、
        // 基底保留裁切 origin，编码器按 origin 对齐时 gain
        // 相对基底错位（画幅裁切后高光增益落到邻近像素，
        // 峰值被摊薄）。两者同归零后几何严格对齐。
        var base = image.cropped(to: extent).transformed(
            by: CGAffineTransform(translationX: -extent.origin.x,
                                  y: -extent.origin.y))
        gain = gain.transformed(by: CGAffineTransform(
            translationX: -gain.extent.origin.x,
            y: -gain.extent.origin.y))
        // 水印画进 SDR 基底（像素尺寸不变），gain map 不动
        if let adj, !adj.originalMode, adj.markStyle != .off {
            guard let marked = imageWithMarks(base, adj: adj) else {
                return nil
            }
            base = marked
        }
        // gain map 的原始 properties 含 headroom/增益元数据，
        // Apple 明确：带原始 properties 保存时编码器才沿用
        // 原 headroom；裁切/补偿等变换后显式回填，防元数据
        // 在变换链中丢失导致 headroom 被重置而减弱。
        gain = gain.settingStringProperties(gainMap.properties)
        let options: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(
                rawValue: kCGImageDestinationLossyCompressionQuality
                    as String): quality,
            // hdrGainMapImage 自 iOS 14.1 可用（部署目标 17，
            // 无需版本门控；旧版误门控 iOS 18）
            .hdrGainMapImage: gain]
        let data = try? context.heifRepresentation(
            of: base, format: .RGBA8,
            colorSpace: Self.sRGBSpace, options: options)
        guard let data, !data.isEmpty else { return nil }
        _ = processInput(matching: image, clear: true)
        NSLog("[LumenFilm] renderHEIF base=%dx%d gain=%dx%d "
              + "compensated=%@ bytes=%d",
              Int(extent.width), Int(extent.height),
              Int(gain.extent.width), Int(gain.extent.height),
              compensated ? "yes" : "no", data.count)
        return data
    }

    /// gain map 宽高比对齐基底：不一致时居中裁切（保留
    /// 原分辨率与 properties），一致/无效时原样返回。
    private static func alignedGainMap(_ gainMap: CIImage,
                                       to extent: CGRect) -> CIImage {
        let ge = gainMap.extent
        guard ge.width > 0, ge.height > 0,
              extent.width > 0, extent.height > 0,
              ge.width.isFinite, ge.height.isFinite else {
            return gainMap
        }
        let gainAspect = ge.width / ge.height
        let baseAspect = extent.width / extent.height
        guard abs(gainAspect - baseAspect) / baseAspect > 0.005 else {
            return gainMap
        }
        let size = gainAspect > baseAspect
            ? CGSize(width: ge.height * baseAspect, height: ge.height)
            : CGSize(width: ge.width, height: ge.width / baseAspect)
        NSLog("[LumenFilm] gainMap aspect align gain=%dx%d base=%dx%d",
              Int(ge.width), Int(ge.height),
              Int(extent.width), Int(extent.height))
        return gainMap.cropped(to: CGRect(
            x: ge.midX - size.width / 2,
            y: ge.midY - size.height / 2,
            width: size.width, height: size.height))
            .settingStringProperties(gainMap.properties)
    }

    /// 逐像素亮度比补偿 gain map：g' = min(1, r×g)，
    /// r = clamp(原基底亮度/胶片基底亮度, 1, 1.5)。
    /// 只放大不缩小（胶片提亮高光时保持原 gain，不减弱）；
    /// 用户曝光 EV 是主动调整，先从比值里扣除，补偿只针对
    /// 胶片影调本身的压暗，不与用户曝光对着干。
    /// 亮度在 gain map 分辨率上算并模糊，颗粒/质感噪声不
    /// 进比值；gamma 2 近似线性化（工作空间 sRGB 编码值
    /// 直接相比会低估线性压暗比例约一半）。
    private func compensatedGainMap(_ gainMap: CIImage,
                                    processed: CIImage,
                                    originalBase: CIImage,
                                    adj: FilmAdjustments) -> CIImage {
        let gainExtent = gainMap.extent
        func luminance(_ image: CIImage) -> CIImage {
            var lum = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            lum = lum.applyingFilter("CIGammaAdjust", parameters: [
                "inputPower": 2.0])
            // +epsilon 防暗部除零/NaN 污染 gain map 黑位
            lum = lum.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: 0.02, y: 0.02, z: 0.02, w: 0)])
            let e = lum.extent
            guard e.width > 0, e.height > 0 else { return lum }
            lum = lum.transformed(by: CGAffineTransform(
                scaleX: gainExtent.width / e.width,
                y: gainExtent.height / e.height))
            lum = lum.transformed(by: CGAffineTransform(
                translationX: gainExtent.minX - lum.extent.minX,
                y: gainExtent.minY - lum.extent.minY))
            let radius = max(1.5, gainExtent.width * 0.004)
            return lum.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [
                    kCIInputRadiusKey: radius])
                .cropped(to: gainExtent)
        }
        // CIDivideBlendMode = background / input
        var ratio = luminance(processed).applyingFilter(
            "CIDivideBlendMode", parameters: [
                kCIInputBackgroundImageKey: luminance(originalBase)])
            .cropped(to: gainExtent)
        let evScale = min(max(pow(2.0, adj.exposure), 0.25), 4.0)
        if abs(evScale - 1) > 0.01 {
            ratio = ratio.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: evScale, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: evScale, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: evScale, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        }
        ratio = ratio.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
            "inputMaxComponents": CIVector(x: 1.5, y: 1.5, z: 1.5, w: 1)])
            .cropped(to: gainExtent)
        let boosted = ratio.applyingFilter("CIMultiplyBlendMode",
            parameters: [kCIInputBackgroundImageKey: gainMap])
            .cropped(to: gainExtent)
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
            .cropped(to: gainExtent)
        return boosted.settingStringProperties(gainMap.properties)
    }

    /// 把水印/时间戳画进基底图并转回 CIImage（extent 原点
    /// 归零、像素尺寸不变）；失败返回 nil 让调用方回退。
    private func imageWithMarks(_ image: CIImage,
                                adj: FilmAdjustments) -> CIImage? {
        let extent = image.extent
        guard let cg = context.createCGImage(image, from: extent)
        else { return nil }
        let marked = Self.drawMarks(on: UIImage(cgImage: cg), adj: adj)
        guard let markedCG = marked.cgImage,
              markedCG.width == cg.width,
              markedCG.height == cg.height else { return nil }
        return CIImage(cgImage: markedCG)
    }

    /// 渲染为 JPEG Data（旧签名兼容：日期右下、水印左下，位置与旧版
    /// 一致；新 UI 请改用 renderJPEG(_:quality:adj:)）。
    func renderJPEG(_ image: CIImage, quality: CGFloat = 0.98,
                    dateStamp: Bool = false, watermark: Bool = false) -> Data? {
        guard dateStamp || watermark else {
            return renderJPEG(image, quality: quality, draw: nil)
        }
        return renderJPEG(image, quality: quality) { ui in
            var out = ui
            if dateStamp {
                out = Self.drawMarks(on: out, style: .date, position: .bottomRight,
                                     customDateText: "")
            }
            if watermark {
                out = Self.drawMarks(on: out, style: .watermark, position: .bottomLeft,
                                     customDateText: "")
            }
            return out
        }
    }

    private func renderJPEG(_ image: CIImage, quality: CGFloat,
                            draw: ((UIImage) -> UIImage)?) -> Data? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite else { return nil }
        let cropped = image.cropped(to: extent)
        // 无水印/时间戳时直接 CIContext 写 JPEG，避免 48MP 全图转 UIImage 爆内存
        guard let draw else {
            return try? context.jpegRepresentation(
                of: cropped, colorSpace: Self.sRGBSpace,
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality])
        }
        guard let cg = context.createCGImage(cropped, from: extent) else { return nil }
        // 容忍 extent 小数取整的 1px 误差，只抓倍数级放大
        if abs(CGFloat(cg.width) - extent.width) > 1
            || abs(CGFloat(cg.height) - extent.height) > 1 {
            NSLog("[LumenFilm] renderJPEG size mismatch extent=%@ cg=%dx%d",
                  NSCoder.string(for: extent.size), cg.width, cg.height)
            assertionFailure("renderJPEG size mismatch: \(extent.size) -> \(cg.width)x\(cg.height)")
        }
        let ui = draw(UIImage(cgImage: cg))
        return ui.jpegData(compressionQuality: quality)
    }

    // MARK: - 水印 / 时间戳（预览与成片同一函数）

    private static let dateStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "'\u{2019}'yy MM dd"
        return formatter
    }()

    /// 唯一绘制入口：预览（把预览帧转 UIImage 后调用）与成片
    /// （renderJPEG）都走这里，字号/边距全部相对图宽计算，所见即所得。
    static func drawMarks(on image: UIImage, adj: FilmAdjustments,
                          date: Date = Date()) -> UIImage {
        drawMarks(on: image, style: adj.markStyle, position: adj.markPosition,
                  customDateText: adj.customDateText, date: date)
    }

    /// 正常小字：字号 = 图宽 2.2%（无最小字号下限，预览缩略图上也
    /// 按比例缩小，不再出现旧版 max(28,…) 在小图上占满屏的问题）；
    /// 水印白字、日期橙色等宽数字，轻阴影保证亮背景可读；
    /// 边距 = 图宽 3.5%（纵向按短边，避免横图边距过大）。
    /// both 时水印在上、日期在下，两行右/左对齐成块贴所选角。
    /// 画布按像素尺寸建且 format.scale 固定 1：输出像素数恒等于
    /// 输入像素数（旧版默认 scale=屏幕 3x 把 48MP 放大成 439MP）。
    static func drawMarks(on image: UIImage, style: MarkStyle,
                          position: MarkPosition, customDateText: String,
                          date: Date = Date()) -> UIImage {
        guard style != .off else { return image }
        // 像素尺寸（size 是点，乘 scale 才是像素；方向已含在 size 里）
        let pixelSize = CGSize(width: (image.size.width * image.scale).rounded(),
                               height: (image.size.height * image.scale).rounded())
        guard pixelSize.width > 0, pixelSize.height > 0 else { return image }

        let fontSize = pixelSize.width * 0.022
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = fontSize * 0.12
        shadow.shadowOffset = CGSize(width: 0, height: fontSize * 0.04)

        var lines: [(text: NSString, attrs: [NSAttributedString.Key: Any])] = []
        if style.showsWatermark {
            lines.append(("Lumen Film", [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.88),
                .shadow: shadow]))
        }
        if style.showsDate {
            let custom = customDateText.trimmingCharacters(in: .whitespacesAndNewlines)
            let text: String
            if custom.isEmpty {
                // formatter 静态缓存：预览水印每帧新建
                // DateFormatter 是已知热点；格式恒定不随
                // 参数变，缓存不失效问题。引号必须成对闭合：
                // '\u{2019}' 是字面量 ’，yy MM dd 才是格式字段。
                text = Self.dateStampFormatter.string(from: date)
            } else {
                text = custom
            }
            lines.append((text as NSString, [
                .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: UIColor(red: 1.0, green: 0.55, blue: 0.1, alpha: 0.95),
                .shadow: shadow]))
        }
        guard !lines.isEmpty else { return image }

        let lineSizes = lines.map { $0.text.size(withAttributes: $0.attrs) }
        let lineSpacing = fontSize * 0.28
        let blockWidth = lineSizes.map(\.width).max() ?? 0
        let blockHeight = lineSizes.reduce(0) { $0 + $1.height }
            + lineSpacing * CGFloat(lines.count - 1)
        let marginX = pixelSize.width * 0.035
        let marginY = min(pixelSize.width, pixelSize.height) * 0.035
        let blockX = position.isRight
            ? pixelSize.width - marginX - blockWidth : marginX
        let blockY = position.isTop
            ? marginY : pixelSize.height - marginY - blockHeight

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1          // 关键：禁止乘屏幕 scale 放大像素
        format.opaque = true
        let result = UIGraphicsImageRenderer(size: pixelSize, format: format)
            .image { _ in
                image.draw(in: CGRect(origin: .zero, size: pixelSize))
                var y = blockY
                for (line, lineSize) in zip(lines, lineSizes) {
                    let x = position.isRight
                        ? blockX + blockWidth - lineSize.width : blockX
                    line.text.draw(at: CGPoint(x: x, y: y),
                                   withAttributes: line.attrs)
                    y += lineSize.height + lineSpacing
                }
            }
        if let cg = result.cgImage,
           CGFloat(cg.width) != pixelSize.width
            || CGFloat(cg.height) != pixelSize.height {
            NSLog("[LumenFilm] drawMarks size mismatch in=%@ out=%dx%d",
                  NSCoder.string(for: pixelSize), cg.width, cg.height)
            assertionFailure("drawMarks size mismatch: \(pixelSize) -> \(cg.width)x\(cg.height)")
        }
        return result
    }

    /// 旧入口兼容（左下水印），内部转 drawMarks。
    static func drawWatermark(on image: UIImage) -> UIImage {
        drawMarks(on: image, style: .watermark, position: .bottomLeft,
                  customDateText: "")
    }

    /// 旧入口兼容（右下日期戳），内部转 drawMarks。
    static func drawDateStamp(on image: UIImage) -> UIImage {
        drawMarks(on: image, style: .date, position: .bottomRight,
                  customDateText: "")
    }
}

// MARK: - .cube LUT 加载器

/// Adobe .cube 3D LUT。优先开源 LUT：把可合法再分发的 .cube 命名为
/// Nokia808Vivid.cube / RicohGRPositive.cube 等（见 LUTs/README.txt）放进
/// 工程 LUTs 文件夹，或通过「文件」App 放进 App 的 Documents/LUTs，即可自动生效。
/// 许可证：RawTherapee 胶片集 CC BY-SA 4.0（需署名、相同方式共享）；
/// t3mujinpack MIT。详见 README。
struct CubeLUT {
    var id: String = ""
    let dimension: Int
    let data: Data
    /// 内容稳定指纹（FNV-1a 64，全数据，解析时算一次）：
    /// 不用 hashValue（跨进程随机种子不稳定），同名 .cube
    /// 被替换时指纹必变，缓存不会串旧色彩。
    let fingerprint: UInt64

    static func fingerprint(of data: Data) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        data.withUnsafeBytes { raw in
            for byte in raw {
                hash ^= UInt64(byte)
                hash &*= 0x100000001b3
            }
        }
        return hash
    }

    /// CIColorCube 滤镜模板缓存：每帧新建 CIFilter+传
    /// 575KB cube 数据是预览热点。模板只存 cube 参数，
    /// 每次 copy 后设输入图，线程互不干扰。缓存键含内容
    /// 指纹（解析时全数据 FNV-1a，见 fingerprint）：换滤镜、
    /// 同名 .cube 文件被替换，下一帧立即用新模板，
    /// 绝不缓存旧色彩；有界 LRU 容量 16，导入再多 .cube
    /// 也不无限占内存（内置 13 款全常驻不淘汰）。
    private static var filterCache =
        FilmProcessor.SmallLRU<String, CIFilter>(capacity: 16)
    private static let filterCacheLock = NSLock()

    func apply(to image: CIImage) -> CIImage? {
        let key = "\(id)|\(dimension)|\(data.count)|\(fingerprint)"
        Self.filterCacheLock.lock()
        var template = Self.filterCache.get(key)
        if template == nil {
            template = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": dimension,
                "inputCubeData": data,
                "inputColorSpace": FilmProcessor.sRGBSpace])
            if let template { Self.filterCache.set(template, for: key) }
        }
        Self.filterCacheLock.unlock()
        guard let filter = template?.copy() as? CIFilter else { return nil }
        filter.setValue(image, forKey: kCIInputImageKey)
        return filter.outputImage
    }

    static func load(named name: String) -> CubeLUT? {
        // 1) App 包内 LUTs/
        if let url = Bundle.main.url(forResource: name, withExtension: "cube", subdirectory: "LUTs")
            ?? Bundle.main.url(forResource: name, withExtension: "cube"),
           let lut = parse(url: url) { return lut }
        // 2) Documents/LUTs/（用户经「文件」App 放入）
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let url = docs.appendingPathComponent("LUTs/\(name).cube")
            if let lut = parse(url: url) { return lut }
        }
        return nil
    }

    static func parse(url: URL) -> CubeLUT? {
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int,
           size > 64 * 1024 * 1024 { return nil }   // 防异常大文件爆内存
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var size = 0
        var values: [Float] = []
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("LUT_3D_SIZE") {
                size = Int(line.split(whereSeparator: { $0 == " " || $0 == "\t" }).last ?? "") ?? 0
                continue
            }
            if line.hasPrefix("TITLE") || line.hasPrefix("DOMAIN") || line.hasPrefix("LUT_1D") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).compactMap { Float($0) }
            if parts.count == 3, parts.allSatisfy({ $0.isFinite }) { values.append(contentsOf: parts) }
        }
        guard size > 1, size <= 64, values.count == size * size * size * 3 else { return nil }
        var rgba: [Float] = []
        rgba.reserveCapacity(size * size * size * 4)
        for i in stride(from: 0, to: values.count, by: 3) {
            rgba.append(values[i]); rgba.append(values[i + 1]); rgba.append(values[i + 2]); rgba.append(1)
        }
        let data = Data(bytes: rgba, count: rgba.count * 4)
        return CubeLUT(id: url.deletingPathExtension().lastPathComponent,
                       dimension: size, data: data,
                       fingerprint: fingerprint(of: data))
    }
}

extension CIImage {
    /// settingProperties 的 [String: Any] 便捷版：gain map
    /// 原始 properties（headroom 元数据）回填用，显式转换
    /// 键类型避免字典类型转换歧义。
    func settingStringProperties(_ properties: [String: Any]) -> CIImage {
        settingProperties(Dictionary(uniqueKeysWithValues:
            properties.map { (AnyHashable($0.key), $0.value) }))
    }
}
