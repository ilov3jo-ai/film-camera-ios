import CoreImage
import CoreVideo
import ImageIO
import UIKit
import Vision

// 油润/质感：纹理、柔肤清晰、滤镜守护、高光滚降（拆包：自 FilmProcessor 纯结构迁移，逻辑不变）

extension FilmProcessor {
    // MARK: - 质感（标准/柔肤/光晕/胶片）

    func applyTexture(_ img: CIImage, adj: FilmAdjustments,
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
    func applySoftnessClarity(_ img: CIImage, stock: FilmStock,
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
    static let filterGuardKernel = CIColorKernel(source: """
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
    static let grainKernel = CIColorKernel(source: """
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
    func applyFilterGuard(_ img: CIImage, amount: Double,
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
    func applyOilyClean(_ img: CIImage, extent: CGRect,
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

    func blend(_ top: CIImage, over base: CIImage,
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
}
