import CoreImage
import UIKit

/// 胶片模拟管线：取景预览、拍照成片、相册导入、Live Photo 视频共用同一条管线，
/// 保证所见即所得。思路借鉴开源物理模拟项目 spektrafilm / Lumière：
/// 特性曲线式色调 + 与亮度相关的颗粒 + 高光红色 halation（见 README 致谢）。
final class FilmProcessor {
    static let shared = FilmProcessor()
    /// 全 App 唯一 Metal device：MTKView 与 CIContext 必须共用同一个，
    /// 跨 device 渲染 drawable 纹理在真机上会触发 Metal 校验崩溃
    /// （模拟器无相机走不到这条路径，冒烟测不出来）。
    static let metalDevice: MTLDevice? = MTLCreateSystemDefaultDevice()
    let context: CIContext

    private init() {
        let srgb = CGColorSpaceCreateDeviceRGB()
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

    // MARK: - 主管线

    func process(_ input: CIImage, stock: FilmStock, adj: FilmAdjustments,
                 cubeLUT: CubeLUT? = nil, seed: CGFloat = 0,
                 zebra: Bool = false) -> CIImage {
        var img = input
        let extent = img.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite else { return input }

        // 原片：一键关闭全部模拟/质感/颗粒/暗角/光圈直拍；
        // 默认无锐化，只有用户在原片页主动开锐化才轻微锐化。
        if adj.originalMode {
            var out = input
            if adj.sharpeningEnabled {
                out = out.applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: max(1.5, extent.width / 900.0),
                    kCIInputIntensityKey: 0.65])
            }
            if zebra { out = applyZebra(out, extent: extent) }
            return out.cropped(to: extent)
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

        // 5) Halation：提取高光 → 大半径模糊 → 染红 → 滤色叠加
        let halationAmount = stock.halation * adj.halation * 0.6
        if halationAmount > 0.01 {
            var glow = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1.35, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0.6, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.35, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: -0.9, y: -0.9, z: -0.9, w: 0)])
            let radius = max(extent.width, extent.height) * 0.012
            glow = glow.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: extent)
            glow = glow.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: -0.68 + halationAmount * 0.3])
            img = glow.applyingFilter("CIScreenBlendMode",
                                     parameters: [kCIInputBackgroundImageKey: img])
                .cropped(to: extent)
        }

        // 6) 漏光：右上角暖色径向渐变，滤色叠加
        if adj.lightLeak > 0.01 {
            guard let leak = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: extent.maxX, y: extent.maxY),
                "inputRadius0": 0,
                "inputRadius1": max(extent.width, extent.height) * 0.9,
                "inputColor0": CIColor(red: 1.0, green: 0.45, blue: 0.15, alpha: adj.lightLeak * 0.85),
                "inputColor1": CIColor(red: 1.0, green: 0.2, blue: 0.05, alpha: 0)])?.outputImage else {
                return img.cropped(to: extent)
            }
            img = leak.applyingFilter("CIScreenBlendMode",
                                      parameters: [kCIInputBackgroundImageKey: img])
                .cropped(to: extent)
        }

        // 8) 暗角（CIVignette 无 inputCenter，真机 setValue 抛 NSUnknownKeyException 闪退；
        // CIVignetteEffect 才有 inputCenter/inputRadius/inputIntensity/inputFalloff）
        if adj.vignette > 0.01 {
            img = img.applyingFilter("CIVignetteEffect", parameters: [
                kCIInputCenterKey: CIVector(x: extent.midX, y: extent.midY),
                kCIInputIntensityKey: adj.vignette * 0.7,
                kCIInputRadiusKey: max(extent.width, extent.height) * 0.75,
                "inputFalloff": 0.5])
        }

        // 9) 总强度混合（封顶 0.65，默认 0.45，克制自然防失真）
        // RGB 与 alpha 同比例缩放才是真混合；只缩 alpha 会过曝偏暖
        let effectiveStrength = min(max(adj.strength, 0), 0.65)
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
        img = applyTexture(img, adj: adj, extent: extent)
        img = applySoftnessClarity(img, stock: stock, adj: adj, extent: extent)

        // 9.6) 模拟光圈（ƒ 按钮，仿原生景深控制）：f 值越小边缘虚化越强，
        // 中心保持清晰；f/8 及以上不处理（最自然全清晰）
        img = applyAperture(img, adj: adj, extent: extent)

        // 10) 颗粒（独立开关，可叠加任意质感；强度沿用参数面板数值）：随机噪声 → 单色 → 按亮度加权（中间调最明显，模拟卤化银统计）
        let grainAmount = adj.grainEnabled
            ? (adj.texture == .grain ? adj.grain * 1.1 : stock.grain * adj.grain * 2) : 0
        if grainAmount > 0.01 {
            guard var noise = CIFilter(name: "CIRandomGenerator")?.outputImage else {
                return img.cropped(to: extent)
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
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: grainAmount * 0.16)])
            img = noise.applyingFilter("CIOverlayBlendMode",
                                       parameters: [kCIInputBackgroundImageKey: img])
                .cropped(to: extent)
        }

        if zebra { img = applyZebra(img, extent: extent) }
        return img.cropped(to: extent)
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
            return blend(blurred, over: img, alpha: t * 0.45, extent: extent)
        case .glow:
            // 高光柔光扩散：提取高光大半径模糊，滤色叠加
            var highlights = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1.5, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1.5, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1.5, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: -0.62, y: -0.62, z: -0.62, w: 0)])
            highlights = highlights.clampedToExtent()
                .applyingFilter("CIGaussianBlur",
                                parameters: [kCIInputRadiusKey: maxSide * 0.02 * (0.4 + t)])
                .cropped(to: extent)
            highlights = highlights.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: t * 0.85)])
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
        let soft = min(max(stock.softness - min(adj.clarity, 0), 0), 1)
        var out = img
        if soft > 0.01 {
            let maxSide = max(extent.width, extent.height)
            let blurred = out.clampedToExtent()
                .applyingFilter("CIGaussianBlur",
                                parameters: [kCIInputRadiusKey: maxSide * 0.0016 * (0.4 + soft)])
                .cropped(to: extent)
            out = blend(blurred, over: out, alpha: CGFloat(soft * 0.55), extent: extent)
        }
        if adj.clarity > 0.01 || adj.sharpeningEnabled {
            let amount = adj.sharpeningEnabled ? 0.65 : adj.clarity * 0.45
            out = out.applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: max(1.5, extent.width / 900.0),
                kCIInputIntensityKey: amount]).cropped(to: extent)
        }
        return out
    }

    /// 模拟光圈景深：径向遮罩混合模糊层（中心清晰、边缘虚化）。
    /// 真镜头光圈固定，这是仿原生 ƒ 景深滑杆的近似效果。
    private func applyAperture(_ img: CIImage, adj: FilmAdjustments,
                               extent: CGRect) -> CIImage {
        let f = min(max(adj.aperture, 1.4), 16)
        guard f < 7.9 else { return img }
        // f/1.4 -> 1（最虚），f/8 -> 0
        let amount = CGFloat((log2(8.0) - log2(f)) / (log2(8.0) - log2(1.4)))
        let maxSide = max(extent.width, extent.height)
        let blurred = img.clampedToExtent()
            .applyingFilter("CIGaussianBlur",
                            parameters: [kCIInputRadiusKey: maxSide * 0.012 * amount])
            .cropped(to: extent)
        // 径向遮罩：中心 alpha 0（清晰），边缘 alpha=amount*0.9（虚化）
        guard let mask = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: extent.midX, y: extent.midY),
            "inputRadius0": min(extent.width, extent.height) * 0.28,
            "inputRadius1": maxSide * 0.72,
            "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
            "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: amount * 0.9)])?.outputImage
        else { return img }
        let keyed = blurred.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: img,
            "inputMaskImage": mask.cropped(to: extent)])
        return keyed.cropped(to: extent)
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

    /// 渲染为 JPEG Data（可带日期戳）
    func renderJPEG(_ image: CIImage, quality: CGFloat = 0.92,
                    dateStamp: Bool = false, watermark: Bool = false) -> Data? {
        guard image.extent.width > 0, image.extent.height > 0,
              image.extent.width.isFinite, image.extent.height.isFinite else { return nil }
        // 无日期戳/水印时直接 CIContext 写 JPEG，避免 48MP 全图转 UIImage 爆内存
        if !dateStamp && !watermark {
            return try? context.jpegRepresentation(
                of: image, colorSpace: CGColorSpaceCreateDeviceRGB(),
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality])
        }
        guard let cg = context.createCGImage(image, from: image.extent) else { return nil }
        var ui = UIImage(cgImage: cg)
        if dateStamp { ui = Self.drawDateStamp(on: ui) }
        if watermark { ui = Self.drawWatermark(on: ui) }
        return ui.jpegData(compressionQuality: quality)
    }

    static func drawWatermark(on image: UIImage) -> UIImage {
        let size = image.size
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(at: .zero)
            let fontSize = max(22, size.width * 0.024)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.75)]
            let text = "Lumen Film" as NSString
            let textSize = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: size.width * 0.04,
                                  y: size.height - textSize.height - size.height * 0.03),
                      withAttributes: attrs)
        }
    }

    static func drawDateStamp(on image: UIImage) -> UIImage {
        let size = image.size
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            image.draw(at: .zero)
            let formatter = DateFormatter()
            // 引号必须成对闭合：'\u{2019}' 是字面量 ’，yy MM dd 才是格式字段。
            // 之前写成 "'\u{2019}yy MM dd" 引号未闭合，整串被当字面量输出。
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "'\u{2019}'yy MM dd"
            let text = formatter.string(from: Date())
            let fontSize = max(28, size.width * 0.032)
            let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor(red: 1.0, green: 0.55, blue: 0.1, alpha: 0.92),
                .shadow: {
                    let s = NSShadow()
                    s.shadowColor = UIColor(red: 1, green: 0.3, blue: 0, alpha: 0.8)
                    s.shadowBlurRadius = fontSize * 0.25
                    s.shadowOffset = .zero
                    return s
                }()]
            let textSize = (text as NSString).size(withAttributes: attrs)
            let origin = CGPoint(x: size.width - textSize.width - size.width * 0.045,
                                 y: size.height - textSize.height - size.height * 0.035)
            (text as NSString).draw(at: origin, withAttributes: attrs)
        }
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
            "inputColorSpace": CGColorSpaceCreateDeviceRGB()])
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
