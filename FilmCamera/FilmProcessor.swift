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
    private let hdrLock = NSLock()
    private var hdrRegistration: HDRGainRegistration?
    /// 最近一次成片 process 的输入/输出配对：renderHEIF 靠对象
    /// 身份确认「这张成片的原基底是哪张」，逐像素算胶片压暗
    /// 高光的亮度比补偿 gain map（见 compensatedGainMap）。
    private var lastProcessPair: (input: CIImage, output: CIImage)?

    /// 登记/清除当前照片的 gain map。拍摄回调（CameraManager）
    /// 与相册图打开（PhotoSaver.imageProperties）调用；gainMap
    /// 为 nil 表示当前照片无 HDR，必须清除旧登记防串图。
    func registerHDRGainMap(_ gainMap: CIImage?, baseExtent: CGRect,
                            headroom: Float) {
        hdrLock.lock(); defer { hdrLock.unlock() }
        if let gainMap, gainMap.extent.width > 0,
           gainMap.extent.height > 0, baseExtent.width > 0,
           baseExtent.height > 0 {
            hdrRegistration = HDRGainRegistration(
                gainMap: gainMap, baseExtent: baseExtent,
                headroom: headroom)
        } else {
            hdrRegistration = nil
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

    /// 取与成片 extent 匹配的登记 gain map：尺寸相同直接用；
    /// 成片是基底的中心裁切（一边等长、另一边更短）时按比例
    /// 同步中心裁 gain map，保持对齐；其余情况返回 nil，
    /// 宁可不带 HDR 也不错位贴别人的 gain map。
    /// 另要求成片正是最近一次 process 的输出（对象身份），
    /// 防样本对比/缩略图等无关渲染误带 gain map。
    private func registeredGainMap(forProcessed image: CIImage) -> CIImage? {
        hdrLock.lock(); defer { hdrLock.unlock() }
        guard let registration = hdrRegistration,
              let pair = lastProcessPair, pair.output === image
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

    /// 查成片对应的原基底（process 输入），身份不符返回 nil；
    /// clear=true 时无论是否匹配都清掉配对（渲染成功后释放
    /// 对整张配方的强引用）。
    private func processInput(matching image: CIImage,
                              clear: Bool) -> CIImage? {
        hdrLock.lock(); defer { hdrLock.unlock() }
        guard let pair = lastProcessPair else { return nil }
        if clear || pair.output !== image { lastProcessPair = nil }
        return pair.output === image ? pair.input : nil
    }

    // MARK: - 主管线

    /// 主管线入口：成片渲染（非预览、大图）时登记输入/输出
    /// 配对，供 renderHEIF 做 gain map 亮度补偿；其余行为
    /// 与 processImpl 完全一致。
    func process(_ input: CIImage, stock: FilmStock, adj: FilmAdjustments,
                 cubeLUT: CubeLUT? = nil, seed: CGFloat = 0,
                 zebra: Bool = false, preview: Bool = false,
                 depth: CIImage? = nil,
                 portraitMatte: CIImage? = nil,
                 hairMatte: CIImage? = nil,
                 glassesMatte: CIImage? = nil,
                 focusPoint: CGPoint? = nil) -> CIImage {
        let output = processImpl(input, stock: stock, adj: adj,
                                 cubeLUT: cubeLUT, seed: seed,
                                 zebra: zebra, preview: preview,
                                 depth: depth,
                                 portraitMatte: portraitMatte,
                                 hairMatte: hairMatte,
                                 glassesMatte: glassesMatte,
                                 focusPoint: focusPoint)
        if !preview, input.extent.width >= 1000,
           input.extent.width.isFinite {
            hdrLock.lock()
            lastProcessPair = (input: input, output: output)
            hdrLock.unlock()
        }
        return output
    }

    /// preview=true（取景）：只做曝光 + LUT/矩阵/曲线/饱和等色彩步 +
    /// 强度混合 + 光圈虚化 + 斑马纹；跳过颗粒/halation/暗角/漏光/
    /// 质感光晕柔肤/机身柔化/锐化等重活与发雾项，取景更透、更省电。
    /// preview=false（成片/Live/编辑保存）：全套不变（各发雾项已收敛）。
    /// depth：系统深度图（disparity，1/米，近大远小，与 input
    /// 同方向，见 CapturedPhoto.depthImage）。光圈 <7.9 且有深度
    /// 时用真深度虚化；无深度回退人像分割/径向。旧调用不传
    /// depth 行为不变（预览无深度）。
    private func processImpl(_ input: CIImage, stock: FilmStock,
                             adj: FilmAdjustments,
                 cubeLUT: CubeLUT? = nil, seed: CGFloat = 0,
                 zebra: Bool = false, preview: Bool = false,
                 depth: CIImage? = nil,
                 portraitMatte: CIImage? = nil,
                 hairMatte: CIImage? = nil,
                 glassesMatte: CIImage? = nil,
                 focusPoint: CGPoint? = nil) -> CIImage {
        var img = input
        let extent = img.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite else { return input }

        // 原片：一键关闭全部模拟/质感/颗粒/暗角直拍；
        // 默认无锐化，只有用户在原片页主动开锐化才轻微锐化。
        // 光圈景深不属于胶片模拟：用户主动拨到 f/8 以下时原片也生效
        // （默认 f/8 = 全清晰，不拨不动原片）。
        if adj.originalMode {
            var out = input
            // 采集恒 .quality 后系统已做 Deep Fusion 锐化：
            // 原生不再叠 unsharp（叠了出光晕假锐、画质更差）；
            // 油润靠后处理轻去锐化——小半径模糊低比例混合，
            // 只压边缘锐化峰、不糊细节。预览原片直通不处理。
            if !adj.sharpeningEnabled && !preview {
                let maxSide = max(extent.width, extent.height)
                let blurred = out.clampedToExtent()
                    .applyingFilter("CIGaussianBlur", parameters: [
                        kCIInputRadiusKey: max(0.8, maxSide * 0.0009)])
                    .cropped(to: extent)
                out = blend(blurred, over: out, alpha: 0.38, extent: extent)
            }
            out = applyAperture(out, adj: adj, extent: extent, preview: preview, depth: depth, portraitMatte: portraitMatte, hairMatte: hairMatte, glassesMatte: glassesMatte, focusPoint: focusPoint)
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

        // 9) 总强度混合 + 封顶映射（Fu：拉到顶点也不能过）：
        // 实际混合比例 effectiveStrength = UI 强度 × 0.65。
        // UI 0-100% 不变；默认 UI 约 85-95% → 实际约 0.55-0.62 差异可辨，
        // 满格 UI 100% → 实际 0.65 浓郁上限，不过艳、不发红、不失真。
        // RGB 与 alpha 同比例缩放才是真混合；只缩 alpha 会过曝偏暖
        let effectiveStrength = min(max(adj.strength, 0), 1.0) * 0.65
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
        // 9.4) 最自然状态：不锐化、也不刻意柔和，默认不做任何清晰度处理。
        // 只有用户主动选质感「柔肤/胶片」档时才降锐（见 applyTexture）。

        // 9.5) 质感（原生摄影风格）：在影调强度混合之后独立叠加，
        // 与胶片影调/参数面板共存不冲突
        if !preview {
            img = applyTexture(img, adj: adj, extent: extent)
            img = applySoftnessClarity(img, stock: stock, adj: adj, extent: extent)
        }

        // 9.6) 模拟光圈（ƒ 按钮，仿原生景深控制）：f 值越小边缘虚化越强，
        // 中心保持清晰；f/8 及以上不处理（最自然全清晰）
        img = applyAperture(img, adj: adj, extent: extent, preview: preview, depth: depth, portraitMatte: portraitMatte, hairMatte: hairMatte, glassesMatte: glassesMatte, focusPoint: focusPoint)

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

        if zebra { img = applyZebra(img, extent: extent) }
        return checkedSize(img, extent: extent, stage: "process")
    }

    /// 油润 2.0 多帧融合：Vision 平移配准对齐（降采样估位移，
    /// 全图应用），位移过大/配准失败帧剔除（运动检测），稳健
    /// 平均降噪。可用帧 <3 返回 nil，调用方退回单帧。
    func mergeMultiFrame(_ frames: [CIImage]) -> CIImage? {
        guard let reference = frames.first, frames.count >= 3 else {
            return nil
        }
        let extent = reference.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        func smallCG(_ image: CIImage) -> CGImage? {
            let limit: CGFloat = 1024
            let maxSide = max(image.extent.width, image.extent.height)
            var small = image
            if maxSide > limit {
                let sc = limit / maxSide
                small = image.transformed(by: CGAffineTransform(
                    scaleX: sc, y: sc))
            }
            return context.createCGImage(small, from: small.extent)
        }
        guard let refCG = smallCG(reference) else { return nil }
        let refScale = CGFloat(refCG.width) / extent.width
        var accumulator: CIImage?
        var accepted = 0
        for frame in frames {
            var aligned = frame
            if accepted > 0 || frame !== reference {
                guard let cg = smallCG(frame) else { continue }
                let request = VNTranslationalImageRegistrationRequest(
                    targetedCGImage: cg, options: [:])
                let handler = VNImageRequestHandler(cgImage: refCG,
                                                    options: [:])
                guard (try? handler.perform([request])) != nil,
                      let obs = request.results?.first
                        as? VNImageTranslationAlignmentObservation
                else { continue }
                let t = obs.alignmentTransform
                let dx = t.tx / max(refScale, 0.01)
                let dy = t.ty / max(refScale, 0.01)
                // 位移超图宽 3% 视为运动过大，剔除该帧
                guard abs(dx) < extent.width * 0.03,
                      abs(dy) < extent.height * 0.03 else { continue }
                aligned = frame.transformed(by: CGAffineTransform(
                    translationX: dx, y: dy)).cropped(to: extent)
            }
            accepted += 1
            if let acc = accumulator {
                // 增量平均：acc + (frame-acc)/n，逐帧渲染防图爆炸
                let n = CGFloat(accepted)
                let scaledFrame = aligned.applyingFilter("CIColorMatrix",
                    parameters: [
                        "inputRVector": CIVector(x: 1 / n, y: 0, z: 0, w: 0),
                        "inputGVector": CIVector(x: 0, y: 1 / n, z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: 1 / n, w: 0),
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1 / n)])
                let scaledAcc = acc.applyingFilter("CIColorMatrix",
                    parameters: [
                        "inputRVector": CIVector(x: (n - 1) / n, y: 0, z: 0, w: 0),
                        "inputGVector": CIVector(x: 0, y: (n - 1) / n, z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: (n - 1) / n, w: 0),
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: (n - 1) / n)])
                let sum = scaledFrame.applyingFilter("CIAdditionCompositing",
                    parameters: [kCIInputBackgroundImageKey: scaledAcc])
                    .cropped(to: extent)
                guard let cg = context.createCGImage(sum, from: extent)
                else { continue }
                accumulator = CIImage(cgImage: cg)
            } else {
                guard let cg = context.createCGImage(aligned, from: extent)
                else { continue }
                accumulator = CIImage(cgImage: cg)
            }
        }
        BootLog.write("oily2 merge accepted=\(accepted)/\(frames.count)")
        guard accepted >= 3 else { return nil }
        return accumulator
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

    /// 模拟光圈景深：有系统深度图时用真深度虚化（近清晰远虚，
    /// CIDepthBlurEffect 优先，失败回退 disparity mask 变半径
    /// 虚化）；无深度（预览/深度采集失败）回退 Vision 人像分割，
    /// 再无人物回退径向渐变。回退路径收敛半径/峰值并加大羽化，
    /// 减抠图假感。f/8+ 全清晰零开销，f 越小虚化越强。
    private func applyAperture(_ img: CIImage, adj: FilmAdjustments,
                               extent: CGRect, preview: Bool = false,
                               depth: CIImage? = nil,
                               portraitMatte: CIImage? = nil,
                               hairMatte: CIImage? = nil,
                               glassesMatte: CIImage? = nil,
                               focusPoint: CGPoint? = nil) -> CIImage {
        let f = min(max(adj.aperture, 1.4), 16)
        guard f < 7.9 else { return img }
        let amount = CGFloat((log2(8.0) - log2(f)) / (log2(8.0) - log2(1.4))) * (preview ? 0.7 : 1)
        let maxSide = max(extent.width, extent.height)
        let minSide = min(extent.width, extent.height)
        // 真深度优先（成片路径；预览无深度自然走回退）
        if let depth, let blurred = depthBlur(img, depth: depth,
                                              aperture: f, amount: amount,
                                              extent: extent,
                                              portraitMatte: portraitMatte,
                                              hairMatte: hairMatte,
                                              glassesMatte: glassesMatte,
                                              focusPoint: focusPoint) {
            // 抠图已喂给 CIDepthBlurEffect 内部做边缘分离。
            // 旧版把 matte 大羽化（minSide*0.004，12MP 约 12px）
            // 后把主体贴回，头发丝被羽化抹平、轮廓外一圈
            // 半透明原图形成光晕——正是「一坨」的来源，不再贴回。
            return blurred
        }
        // 回退半径：档位渐进（ƒ/5.6 轻、ƒ/2.8 明显、ƒ/1.4 强），
        // 峰值半径封顶防光晕一坨（旧半径过大边缘糊成光圈）
        let radius = maxSide * (0.0012 + 0.0075 * pow(amount, 1.35))
        // 背景虚化 mask：白=虚化最强。有人像用分割反相 mask，
        // 大羽化防抠图感、峰值封顶 0.85；无人像径向渐变
        // （中心清、四角虚，清晰区放大、峰值收敛）
        let blurMask: CIImage
        if let personRaw = personMask(for: img, extent: extent, fast: preview),
           (0.03...0.75).contains(maskCoverage(personRaw, extent: extent)) {
            let person = guidedRefine(personRaw, guide: img, extent: extent)
            // mask 先微腐蚀再小羽化：虚化贴到主体轮廓，
            // 不留一圈锐利背景边；旧羽化 minSide*0.010
            // （约 30px）把边缘糊成光晕带。
            let eroded = person.clampedToExtent().applyingFilter(
                "CIMorphologyMinimum",
                parameters: [kCIInputRadiusKey: max(1, minSide * 0.0012)])
                .cropped(to: extent)
            let feather = max(1.5, minSide * 0.003)
            let soft = eroded.clampedToExtent()
                .applyingFilter("CIGaussianBlur",
                                parameters: [kCIInputRadiusKey: feather])
                .cropped(to: extent)
            let peak = 0.22 + 0.48 * amount
            blurMask = soft.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: -peak, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: -peak, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: -peak, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: peak, y: peak, z: peak, w: 1)])
                .cropped(to: extent)
        } else {
            // 无深度又无人像：宁可不虚，也不径向糊成一坨假景深
            return img
        }
        let blurred = img.clampedToExtent().applyingFilter(
            "CIMaskedVariableBlur", parameters: [
                kCIInputRadiusKey: radius,
                "inputMask": blurMask])
        return blurred.cropped(to: extent)
    }

    /// 深度图对齐到成片 extent：先按 extent 宽高比中心裁深度
    /// （成片被画幅中心裁切、深度未裁时，裁深度同区域即对齐），
    /// 再缩放平移到 extent。深度为 disparity（1/米）。
    private func alignedDepth(_ depth: CIImage, extent: CGRect) -> CIImage? {
        var d = depth
        let de = d.extent
        guard de.width > 0, de.height > 0,
              de.width.isFinite, de.height.isFinite else { return nil }
        let targetAspect = extent.width / extent.height
        let depthAspect = de.width / de.height
        if abs(depthAspect - targetAspect) >= 0.01 {
            let size = depthAspect > targetAspect
                ? CGSize(width: de.height * targetAspect, height: de.height)
                : CGSize(width: de.width, height: de.width / targetAspect)
            d = d.cropped(to: CGRect(x: de.midX - size.width / 2,
                                     y: de.midY - size.height / 2,
                                     width: size.width, height: size.height))
        }
        let ce = d.extent
        guard ce.width > 0, ce.height > 0 else { return nil }
        d = d.transformed(by: CGAffineTransform(
            scaleX: extent.width / ce.width,
            y: extent.height / ce.height))
        d = d.transformed(by: CGAffineTransform(
            translationX: extent.minX - d.extent.minX,
            y: extent.minY - d.extent.minY))
        return d.cropped(to: extent)
    }

    /// 深度图仅按 extent 宽高比中心裁（保持原生分辨率）
    private func aspectCroppedDepth(_ depth: CIImage,
                                    extent: CGRect) -> CIImage? {
        let de = depth.extent
        guard de.width > 0, de.height > 0 else { return nil }
        let targetAspect = extent.width / extent.height
        let depthAspect = de.width / de.height
        guard abs(depthAspect - targetAspect) >= 0.01 else { return depth }
        let size = depthAspect > targetAspect
            ? CGSize(width: de.height * targetAspect, height: de.height)
            : CGSize(width: de.width, height: de.width / targetAspect)
        return depth.cropped(to: CGRect(x: de.midX - size.width / 2,
                                        y: de.midY - size.height / 2,
                                        width: size.width, height: size.height))
    }

    /// 引导滤波细化 matte/mask 边缘：以原图为 guide，边缘贴
    /// 发丝/轮廓，消硬边光晕。滤镜/键不可用时原样返回。
    private func guidedRefine(_ mask: CIImage, guide: CIImage,
                              extent: CGRect) -> CIImage {
        guard let aligned = alignedDepth(mask, extent: extent),
              let filter = CIFilter(name: "CIGuidedFilter"),
              filter.inputKeys.contains("inputGuideImage") else {
            return mask
        }
        filter.setValue(aligned, forKey: kCIInputImageKey)
        filter.setValue(guide.cropped(to: extent),
                        forKey: "inputGuideImage")
        if filter.inputKeys.contains("inputRadius") {
            filter.setValue(max(2, min(extent.width, extent.height) * 0.006),
                            forKey: "inputRadius")
        }
        if filter.inputKeys.contains("inputEpsilon") {
            filter.setValue(0.02, forKey: "inputEpsilon")
        }
        return filter.outputImage?.cropped(to: extent) ?? aligned
    }

    /// matte 覆盖率（降采样读回，>0.5 占比），诊断/路径选择用
    private func maskCoverage(_ mask: CIImage, extent: CGRect) -> Double {
        guard let values = sampleValues(mask, extent: extent),
              !values.isEmpty else { return 0 }
        return Double(values.filter { $0 > 0.5 }.count)
            / Double(values.count)
    }

    private func sampleValues(_ image: CIImage,
                              extent: CGRect) -> [Float]? {
        let targetW = 96
        let scale = CGFloat(targetW) / max(extent.width, 1)
        let targetH = max(1, Int(extent.height * scale))
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        guard CVPixelBufferCreate(
                kCFAllocatorDefault, targetW, targetH,
                kCVPixelFormatType_OneComponent32Float,
                attrs as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        var scaled = image.transformed(by: CGAffineTransform(
            scaleX: scale, y: scale))
        scaled = scaled.transformed(by: CGAffineTransform(
            translationX: -scaled.extent.origin.x,
            y: -scaled.extent.origin.y))
        context.render(scaled, to: buffer,
                       bounds: CGRect(x: 0, y: 0,
                                      width: targetW, height: targetH),
                       colorSpace: nil)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            return nil
        }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var values: [Float] = []
        values.reserveCapacity(targetW * targetH)
        for y in 0..<targetH {
            let row = base.advanced(by: y * rowBytes)
                .assumingMemoryBound(to: Float.self)
            for x in 0..<targetW { values.append(row[x]) }
        }
        return values
    }

    /// 真深度虚化（Fu 样张教训：手持红包只有手清、红包同平面
    /// 被虚，拍人边缘/发丝同样不行）：以深度图 + 对焦点焦平面
    /// 为主、matte 为辅，不再让 portrait matte/CIDepthBlurEffect
    /// 黑盒决定主体。焦平面容差放宽（同平面物体全清），mask
    /// 引导滤波贴边，人物 matte 细化后压低主体区虚化保发丝；
    /// 深度不可靠（有效样本少/离散大）时减弱虚化不乱虚主体。
    private func depthBlur(_ img: CIImage, depth: CIImage,
                           aperture f: Double, amount: CGFloat,
                           extent: CGRect,
                           portraitMatte: CIImage? = nil,
                           hairMatte: CIImage? = nil,
                           glassesMatte: CIImage? = nil,
                           focusPoint: CGPoint? = nil) -> CIImage? {
        guard let aligned = alignedDepth(depth, extent: extent) else {
            return nil
        }
        let estimate = estimateFocusDisparity(
            depthImage: aligned, matte: portraitMatte,
            extent: extent, focusPoint: focusPoint)
        let focusDisparity = estimate.value
        // 可靠度低 -> 虚化减半以下，宁可弱不可错虚主体
        let reliableAmount = amount * (0.35 + 0.65 * estimate.reliability)
        let matteCoverage = portraitMatte.map {
            maskCoverage($0, extent: extent) } ?? 0
        BootLog.write("aperture f=\(f) focusDisparity=\(focusDisparity) reliability=\(estimate.reliability) matteCoverage=\(matteCoverage) hair=\(hairMatte != nil) glasses=\(glassesMatte != nil) depthSize=\(Int(depth.extent.width))x\(Int(depth.extent.height))")
        // 宽焦平面：容差 ±(38%->22%) disparity，同平面手+物体全清
        let plateau = CGFloat(0.38 - 0.16 * reliableAmount) * focusDisparity
        let peak = 0.25 + 0.60 * reliableAmount
        func sideMask(slope: CGFloat, bias: CGFloat) -> CIImage {
            aligned.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: slope, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: slope, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: slope, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 1)])
            .applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0.25, y: 0.06),
                "inputPoint2": CIVector(x: 0.5, y: 0.5),
                "inputPoint3": CIVector(x: 0.75, y: 0.94),
                "inputPoint4": CIVector(x: 1, y: 1)])
        }
        let farEdge = max(focusDisparity - plateau, 0.02)
        let farSpan = max(farEdge, 0.08)
        let farMask = sideMask(slope: -peak / farSpan,
                               bias: peak * farEdge / farSpan)
        let nearEdge = focusDisparity + plateau
        let nearSpan = max(nearEdge * 0.9, 0.15)
        let nearMask = sideMask(slope: peak / nearSpan,
                                bias: -peak * nearEdge / nearSpan)
        var mask = farMask.applyingFilter("CIMaximumCompositing",
            parameters: [kCIInputBackgroundImageKey: nearMask])
            .cropped(to: extent)
        // matte 为辅：细化后的人物/头发/眼镜区压低虚化保主体，
        // 但不决定焦平面（非人物主体靠深度容差保同平面）
        var subject = portraitMatte
        if let hairMatte, let alignedHair = alignedDepth(hairMatte, extent: extent) {
            subject = subject.flatMap { alignedDepth($0, extent: extent) }
                .map { alignedHair.applyingFilter("CIMaximumCompositing",
                    parameters: [kCIInputBackgroundImageKey: $0])
                    .cropped(to: extent) } ?? alignedHair
        }
        if let glassesMatte, let alignedGlasses = alignedDepth(glassesMatte, extent: extent) {
            subject = subject.flatMap { alignedDepth($0, extent: extent) }
                .map { alignedGlasses.applyingFilter("CIMaximumCompositing",
                    parameters: [kCIInputBackgroundImageKey: $0])
                    .cropped(to: extent) } ?? alignedGlasses
        }
        if let subject, matteCoverage > 0.01 {
            let refined = guidedRefine(subject, guide: img, extent: extent)
            // mask *= (1 - 0.92*matte)：主体近乎不虚，边缘渐变
            let keep = refined.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: -0.92, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: -0.92, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: -0.92, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 1)])
            mask = mask.applyingFilter("CIMultiplyBlendMode",
                parameters: [kCIInputBackgroundImageKey: keep])
                .cropped(to: extent)
        }
        // mask 引导细化贴深度边缘，消光晕硬边
        mask = guidedRefine(mask, guide: img, extent: extent)
        let maxSide = max(extent.width, extent.height)
        let radius = maxSide * (0.0015 + 0.0085 * pow(reliableAmount, 1.35))
        let blurred = img.clampedToExtent().applyingFilter(
            "CIMaskedVariableBlur", parameters: [
                kCIInputRadiusKey: radius,
                "inputMask": mask])
        return blurred.cropped(to: extent)
    }

    /// 焦点 disparity 估计：深度降采样读回，主体 matte 内
    /// （无 matte 时对焦点周围 30% 区域）取有效值中位数；
    /// 无有效深度回退 0.55。disparity 单位 1/米。
    private func estimateFocusDisparity(depthImage: CIImage,
                                        matte: CIImage?,
                                        extent: CGRect,
                                        focusPoint: CGPoint?)
        -> (value: CGFloat, reliability: CGFloat) {
        let targetW = 96
        let scale = CGFloat(targetW) / max(extent.width, 1)
        let targetH = max(1, Int(extent.height * scale))
        func readFloats(_ image: CIImage) -> [Float]? {
            var buffer: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true]
            guard CVPixelBufferCreate(
                    kCFAllocatorDefault, targetW, targetH,
                    kCVPixelFormatType_OneComponent32Float,
                    attrs as CFDictionary, &buffer) == kCVReturnSuccess,
                  let buffer else { return nil }
            var scaled = image.transformed(by: CGAffineTransform(
                scaleX: scale, y: scale))
            scaled = scaled.transformed(by: CGAffineTransform(
                translationX: -scaled.extent.origin.x,
                y: -scaled.extent.origin.y))
            context.render(scaled, to: buffer,
                           bounds: CGRect(x: 0, y: 0,
                                          width: targetW, height: targetH),
                           colorSpace: nil)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else {
                return nil
            }
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            var values: [Float] = []
            values.reserveCapacity(targetW * targetH)
            for y in 0..<targetH {
                let row = base.advanced(by: y * rowBytes)
                    .assumingMemoryBound(to: Float.self)
                for x in 0..<targetW { values.append(row[x]) }
            }
            return values
        }
        guard let depthValues = readFloats(depthImage) else { return (0.55, 0) }
        var matteValues: [Float]?
        if let matte, let alignedMatte = alignedDepth(matte, extent: extent) {
            matteValues = readFloats(alignedMatte)
        }
        let fx = focusPoint.map { min(max($0.x, 0), 1) } ?? 0.5
        let fy = focusPoint.map { min(max($0.y, 0), 1) } ?? 0.5
        var samples: [Float] = []
        var matteSamples: [Float] = []
        for y in 0..<targetH {
            for x in 0..<targetW {
                let i = y * targetW + x
                let d = depthValues[i]
                guard d.isFinite, d > 0.03, d < 4 else { continue }
                // 对焦点区域为主（非人物主体也准），matte 不再
                // 决定焦平面；CI 读回行序自下而上，y 翻转比较
                let nx = CGFloat(x) / CGFloat(targetW)
                let ny = 1 - CGFloat(y) / CGFloat(targetH)
                if abs(nx - fx) < 0.12, abs(ny - fy) < 0.12 {
                    samples.append(d)
                } else if let matteValues, i < matteValues.count,
                          matteValues[i] > 0.5 {
                    matteSamples.append(d)
                }
            }
        }
        if samples.count < 20 { samples = matteSamples }
        guard samples.count >= 20 else { return (0.55, 0) }
        samples.sort()
        let median = samples[samples.count / 2]
        let q1 = samples[samples.count / 4]
        let q3 = samples[samples.count * 3 / 4]
        // 离散度（IQR/中位数）越大越不可靠
        let spread = median > 0 ? CGFloat((q3 - q1) / median) : 1
        let reliability = min(max(1 - spread, 0), 1)
        return (CGFloat(median), reliability)
    }

    /// Vision 人像分割 mask（白=人物），缩放对齐 extent；
    /// 无人物或失败返回 nil（调用方回退径向）。分割在降采样图上跑，
    /// 预览/成片都不拖慢。
    private var cachedPersonMask: (mask: CIImage, extent: CGRect, at: Date)?
    private func personMask(for img: CIImage, extent: CGRect,
                            fast: Bool) -> CIImage? {
        // 预览每帧跑 Vision 分割既卡顿又抖动：250ms 内复用
        // 上一帧 mask（主体移动慢于此尺度，边缘不跳）。
        if fast, let cached = cachedPersonMask,
           cached.extent == extent,
           Date().timeIntervalSince(cached.at) < 0.25 {
            return cached.mask
        }
        let request = VNGeneratePersonSegmentationRequest()
        // 成片用 accurate（发丝边缘），预览 fast 保帧率
        request.qualityLevel = fast ? .fast : .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        // 降采样分割：预览 640 保帧率，成片 1280 保发丝
        let limit: CGFloat = fast ? 640 : 1280
        var small = img
        let maxSide = max(extent.width, extent.height)
        if maxSide > limit {
            let s = limit / maxSide
            small = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        let handler = VNImageRequestHandler(ciImage: small, orientation: .up)
        guard (try? handler.perform([request])) != nil,
              let buffer = request.results?.first?.pixelBuffer else { return nil }
        var mask = CIImage(cvPixelBuffer: buffer)
        // Vision mask 为左上原点，CI 为左下原点：先上下翻转再对齐，
        // 否则人物上下颠倒、主体反而被虚化
        let rawExtent = mask.extent
        mask = mask.transformed(by: CGAffineTransform(scaleX: 1, y: -1))
            .transformed(by: CGAffineTransform(
                translationX: 0, y: rawExtent.minY + rawExtent.maxY))
        // mask 尺寸/原点对齐 extent
        let me = mask.extent
        guard me.width > 0, me.height > 0 else { return nil }
        mask = mask.transformed(by: CGAffineTransform(
            scaleX: extent.width / me.width,
            y: extent.height / me.height))
            .transformed(by: CGAffineTransform(
                translationX: extent.minX - mask.extent.minX,
                y: extent.minY - mask.extent.minY))
        let result = mask.cropped(to: extent)
        if fast { cachedPersonMask = (result, extent, Date()) }
        return result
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
        // 胶片补偿（原片不补偿：基底未改，原 gain 即满强度）
        var gain = gainMap
        var compensated = false
        if let adj, !adj.originalMode,
           let originalBase = processInput(matching: image,
                                           clear: false),
           originalBase.extent.size == extent.size {
            gain = compensatedGainMap(gainMap, processed: image,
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
                let formatter = DateFormatter()
                // 引号必须成对闭合：'\u{2019}' 是字面量 ’，yy MM dd 才是格式字段。
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.dateFormat = "'\u{2019}'yy MM dd"
                text = formatter.string(from: date)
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
    let dimension: Int
    let data: Data

    func apply(to image: CIImage) -> CIImage? {
        let filter = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
            kCIInputImageKey: image,
            "inputCubeDimension": dimension,
            "inputCubeData": data,
            "inputColorSpace": FilmProcessor.sRGBSpace])
        return filter?.outputImage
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
        return CubeLUT(dimension: size, data: Data(bytes: rgba, count: rgba.count * 4))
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
