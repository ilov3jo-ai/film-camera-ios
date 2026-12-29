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
        // 续批七十三：柔肤/光晕独立强度叠加保留，颗粒在
        // 主管线另叠；标准档已在 UI 侧把三项重置为 0，
        // 这里只认强度、不认当前编辑档。旧状态只有
        // texture+textureIntensity 时回退认当前档。
        var soft = min(max(adj.softSkinIntensity, 0), 0.65)
        var glow = min(max(adj.glowIntensity, 0), 0.65)
        if soft <= 0.01, adj.texture == .softSkin {
            soft = min(max(adj.textureIntensity, 0), 0.65)
        }
        if glow <= 0.01, adj.texture == .glow {
            glow = min(max(adj.textureIntensity, 0), 0.65)
        }
        guard soft > 0.01 || glow > 0.01 else { return img }
        let maxSide = max(extent.width, extent.height)
        var out = img
        if soft > 0.01 {
            let t = CGFloat(soft)
            // 轻微降锐/皮肤柔化近似：小半径高斯混合，低强度
            let blurred = out.clampedToExtent()
                .applyingFilter("CIGaussianBlur",
                                parameters: [kCIInputRadiusKey: maxSide * 0.0035 * (0.4 + t)])
                .cropped(to: extent)
            out = blend(blurred, over: out, alpha: t * 0.35, extent: extent)
        }
        if glow > 0.01 {
            let t = CGFloat(glow)
            // 高光柔光扩散：提取高光大半径模糊，滤色叠加
            var highlights = out.applyingFilter("CIColorMatrix", parameters: [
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
            out = highlights.applyingFilter("CIScreenBlendMode",
                parameters: [kCIInputBackgroundImageKey: out]).cropped(to: extent)
        }
        return out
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
            // 高光肩部（续批四十九高光保护优先）：0.78
            // 以上平缓压缩，默认强度 1->约 0.98，逆光/
            // 夜景亮部留层次不死白，暗部不靠提亮硬拉
            vec3 hi = max(c - 0.78, vec3(0.0));
            c = c - hi * (0.16 * amount);
            return vec4(c, s.a);
        }
        """)

    /// 亮度加权颗粒核：权重中间调峰值、极黑/纯白收至
    /// 约 1/8（续批五十六，旧 1/4 暗部仍显彩噪感），模拟卤化银统计；单色噪声只动亮度不动色相。
    static let grainKernel = CIColorKernel(source: """
        kernel vec4 lumenGrain(__sample img, __sample noise,
                               float amount) {
            float lum = dot(img.rgb,
                            vec3(0.2126, 0.7152, 0.0722));
            float bell = smoothstep(0.05, 0.38, lum)
                * (1.0 - smoothstep(0.62, 0.95, lum));
            float weight = 0.08 + 0.92 * bell;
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
        let shoulder = 1.0 - 0.03 * amount
        return img.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0),
            "inputPoint1": CIVector(x: 0.25, y: 0.25),
            "inputPoint2": CIVector(x: 0.5, y: 0.5),
            "inputPoint3": CIVector(x: 0.8, y: 0.8),
            "inputPoint4": CIVector(x: 1, y: shoulder)])
            .cropped(to: extent)
    }

    /// 类 Log 软肩（续批五十六）：进 3D LUT 前先极克制
    /// 压高光肩——iPhone 成片亮部冲顶直喂 LUT 查表易
    /// 算成发灰/偏紫/塑料死白；拐点前置（0.75 起缓降、
    /// 1→0.955），中灰以下恒等不碰通透与肤色。只在
    /// cubeLUT 路径调用，预览/成片同曲线同参；非 LUT
    /// 路径已有 stock.toneCurve 肩部，不叠加。强度混合
    /// 后另有色彩守护肩部收尾，两层量都小不叠爆。
    /// amount=机型倍率（续批五十七）：哈苏 1.7/iPhone 5s
    /// 1.4-1.5 强压肩（哈苏 LUT 高光裁切 17%、5s 硬切），
    /// 理光正片 0.9（LUT 自带强 S 线不叠压）。曲线点按
    /// y=x-(x-y0)*amount 线性缩放，amount=1 与旧版一致。
    func applyPreLUTShoulder(_ img: CIImage,
                             amount: Double = 1) -> CIImage {
        let a = min(max(amount, 0.5), 2.0)
        func y(_ x: Double, _ y0: Double) -> Double {
            min(max(x - (x - y0) * a, 0), 1)
        }
        return img.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0),
            "inputPoint1": CIVector(x: 0.25, y: 0.25),
            "inputPoint2": CIVector(x: 0.5, y: y(0.5, 0.498)),
            "inputPoint3": CIVector(x: 0.75, y: y(0.75, 0.735)),
            "inputPoint4": CIVector(x: 1, y: y(1, 0.955))])
    }

    /// LUT 前色彩核（续批六十，六机型真实色彩逻辑）：
    /// 与高光软肩同在进 .cube 前——肤色保护（肤色区先
    /// 收过量色度，哈苏 HNCS 低侵略性量最大，防脸颊
    /// 死白/发绿）+ 诺基亚暗部去色度（自 LUT 后前移，
    /// 阴影杂色不进查表放大）+ 富士 NN 中灰清雾 +
    /// 理光中间调拆反差（陡 S 线一部分受控，保灰阶
    /// 连续）+ 华为 P9/诺基亚色彩分离（中等色度
    /// vibrance 式，不靠全局饱和）+ iPhone 5s 暖偏只
    /// 给中高亮（阴影不染黄）+ 富士 CN 红黄饱和上限
    /// （近景人像收溢出，青绿阴影不动）。各量为机型
    /// 表值，0 恒等；预览/成片同参，核不可用原样返回
    /// 并记单行降级日志。
    static let preLUTColorKernel = CIColorKernel(source: """
        kernel vec4 lumenPreLUTColor(__sample s,
                                      float skinProtect,
                                      float shadowChroma,
                                      float warmMidHigh,
                                      float redYellowCap,
                                      float separation,
                                      float midContrast,
                                      float fogClear) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            vec3 w = vec3(0.2126, 0.7152, 0.0722);
            float lum = dot(c, w);
            // 诺基亚暗部去色度：低亮度收色度，防浓灰偏
            float shadowW = 1.0 - smoothstep(0.03, 0.35, lum);
            c = mix(c, vec3(lum),
                    0.35 * shadowChroma * shadowW);
            lum = dot(c, w);
            // 富士 NN 中灰清雾：中灰区绕 0.42 轻展开，
            // 先清雾面再分色，黑白两端不动
            float fogW = smoothstep(0.10, 0.30, lum)
                * (1.0 - smoothstep(0.55, 0.80, lum));
            c = c + (c - vec3(0.42))
                * (0.10 * fogClear * fogW);
            lum = dot(c, w);
            // 理光拆反差：中间调亮度绕 0.5 轻推，高光/
            // 阴影两端不参与，灰阶过渡不被陡 S 线撕开
            float midW = smoothstep(0.18, 0.42, lum)
                * (1.0 - smoothstep(0.58, 0.85, lum));
            c = c + vec3((lum - 0.5)
                * 0.12 * midContrast * midW);
            lum = dot(c, w);
            // 色彩分离：只推中等色度区，已饱和色不溢出
            float mx = max(c.r, max(c.g, c.b));
            float mn = min(c.r, min(c.g, c.b));
            float chroma = mx - mn;
            float sepW = smoothstep(0.03, 0.18, chroma)
                * (1.0 - smoothstep(0.45, 0.75, chroma));
            c = mix(vec3(lum), c,
                    1.0 + 0.10 * separation * sepW);
            lum = dot(c, w);
            // 暖偏只给中高亮：5s 暖旧/NN 琥珀高光，
            // 阴影保留克制灰底不染黄
            float warmW = smoothstep(0.35, 0.65, lum)
                * (1.0 - 0.5 * smoothstep(0.92, 1.0, lum));
            c.r += 0.018 * warmMidHigh * warmW;
            c.g += 0.006 * warmMidHigh * warmW;
            c.b -= 0.018 * warmMidHigh * warmW;
            lum = dot(c, w);
            mx = max(c.r, max(c.g, c.b));
            mn = min(c.r, min(c.g, c.b));
            chroma = mx - mn;
            // 肤色保护：r>g>b 中等色度中高亮区，进 LUT
            // 前先收色度，强性格预设不先崩脸
            float skinW = smoothstep(0.02, 0.08, c.r - c.g)
                * smoothstep(0.01, 0.06, c.g - c.b)
                * (1.0 - smoothstep(0.45, 0.70, chroma))
                * smoothstep(0.12, 0.30, lum)
                * (1.0 - smoothstep(0.85, 0.98, lum));
            c = mix(c, vec3(lum),
                    0.16 * skinProtect * skinW);
            // 红黄上限：高饱和暖色收色度（CN 人像防红
            // 黄溢出），肤色区已保护只取半量防叠收
            float sat = chroma / max(mx, 0.001);
            float ryW = smoothstep(0.05, 0.15, c.r - c.b)
                * smoothstep(0.35, 0.65, sat)
                * (1.0 - 0.5 * skinW);
            c = mix(c, vec3(lum),
                    0.18 * redYellowCap * ryW);
            return vec4(clamp(c, 0.0, 1.0), s.a);
        }
        """)

    func applyPreLUTColor(_ img: CIImage, stock: FilmStock,
                          extent: CGRect,
                          previewShadowChroma: Double = 0) -> CIImage {
        // 预览暗部去色度下限（续批六十一）：取景全机型
        // 至少 previewShadowChroma，成片传 0 只认表值
        let shadowChroma = max(stock.shadowChroma,
                               previewShadowChroma)
        guard stock.skinProtect > 0.01
                || shadowChroma > 0.01
                || stock.warmMidHigh > 0.01
                || stock.redYellowCap > 0.01
                || stock.separation > 0.01
                || stock.midContrast > 0.01
                || stock.fogClear > 0.01 else { return img }
        guard let kernel = Self.preLUTColorKernel,
              let out = kernel.apply(
                  extent: extent,
                  roiCallback: { _, rect in rect },
                  arguments: [img,
                              NSNumber(value: stock.skinProtect),
                              NSNumber(value: shadowChroma),
                              NSNumber(value: stock.warmMidHigh),
                              NSNumber(value: stock.redYellowCap),
                              NSNumber(value: stock.separation),
                              NSNumber(value: stock.midContrast),
                              NSNumber(value: stock.fogClear)])
        else {
            BootLog.write("fallback: preLUTColor kernel nil stock=\(stock.id)")
            return img
        }
        return out.cropped(to: extent)
    }

    /// 机型外层锚点核（续批五十七）：黑位锚定（富士
    /// NN 灰偏：趾部轻压实去雾，不死黑）。暗部去色度
    /// 续批六十已前移 LUT 前色彩核，本核只收尾黑位，
    /// 不双叠。核不可用原样返回并记单行降级日志。
    static let stockAnchorsKernel = CIColorKernel(source: """
        kernel vec4 lumenStockAnchors(__sample s,
                                      float shadowChroma,
                                      float blackAnchor) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float lum = dot(c, vec3(0.2126, 0.7152, 0.0722));
            float shadowW = 1.0 - smoothstep(0.03, 0.35, lum);
            c = mix(c, vec3(lum),
                    0.35 * shadowChroma * shadowW);
            float toeW = 1.0 - smoothstep(0.0, 0.30, lum);
            c = c * (1.0 - 0.10 * blackAnchor * toeW);
            return vec4(clamp(c, 0.0, 1.0), s.a);
        }
        """)

    func applyStockAnchors(_ img: CIImage, stock: FilmStock,
                           extent: CGRect) -> CIImage {
        // 暗部去色度已在 LUT 前色彩核做（续批六十），
        // 此处只传黑位锚定，shadowChroma 传 0 防双叠
        guard stock.blackAnchor > 0.01 else { return img }
        guard let kernel = Self.stockAnchorsKernel,
              let out = kernel.apply(
                  extent: extent,
                  roiCallback: { _, rect in rect },
                  arguments: [img,
                              NSNumber(value: 0),
                              NSNumber(value: stock.blackAnchor)])
        else {
            BootLog.write("fallback: stockAnchors kernel nil stock=\(stock.id)")
            return img
        }
        return out.cropped(to: extent)
    }

    /// 影调分区核（续批五十六）：不做全亮度统一调色，
    /// 拆三段——暗部轻冷/中性底（黑位仍锚 0 不抬灰）、
    /// 中灰极轻补饱和保肤色与微反差、亮部向中性微暖
    /// 收口抑高光色偏。amount=实际强度，0 时恒等；
    /// 黑白风格由调用处跳过（不给单色染色）。
    static let tonalZonesKernel = CIColorKernel(source: """
        kernel vec4 lumenTonalZones(__sample s, float amount) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float lum = dot(c, vec3(0.2126, 0.7152, 0.0722));
            float shadowW = 1.0 - smoothstep(0.03, 0.32, lum);
            c = mix(c, vec3(lum) * vec3(0.97, 1.0, 1.04),
                    0.10 * amount * shadowW);
            float midW = smoothstep(0.15, 0.40, lum)
                * (1.0 - smoothstep(0.55, 0.80, lum));
            c = mix(vec3(lum), c, 1.0 + 0.04 * amount * midW);
            float highW = smoothstep(0.72, 0.97, lum);
            c = mix(c, vec3(lum) * vec3(1.02, 1.0, 0.97),
                    0.12 * amount * highW);
            return vec4(clamp(c, 0.0, 1.0), s.a);
        }
        """)

    /// 影调分区入口：核不可用时原样返回（宁可少一层
    /// 分区也不整步失效）；预览/成片共用同参。
    func applyTonalZones(_ img: CIImage, amount: Double,
                         extent: CGRect) -> CIImage {
        guard amount > 0.01,
              let kernel = Self.tonalZonesKernel,
              let out = kernel.apply(
                  extent: extent,
                  roiCallback: { _, rect in rect },
                  arguments: [img, NSNumber(value: amount)])
        else { return img }
        return out.cropped(to: extent)
    }

    /// 油润色噪核（续批五十一）：亮度恒取原图（毛发/底噪
    /// 颗粒全保留）；色度在原图与小半径模糊图间按亮度
    /// 混合——暗部多用模糊色度压紫绿彩噪斑，中高亮多用
    /// 原色度保色彩分离/肤色，不整体降饱和、不出蜡像感。
    static let oilyChromaKernel = CIColorKernel(source: """
        kernel vec4 lumenOilyChroma(__sample s, __sample b) {
            vec3 w = vec3(0.2126, 0.7152, 0.0722);
            float lum = dot(s.rgb, w);
            float blum = dot(b.rgb, w);
            float keep = mix(0.25, 0.85,
                             smoothstep(0.05, 0.45, lum));
            vec3 chroma = mix(b.rgb - vec3(blum),
                              s.rgb - vec3(lum), keep);
            return vec4(vec3(lum) + chroma, s.a);
        }
        """)

    /// 频率分离核（续批七十三）：低频=小半径高斯（光影
    /// 色彩结构），高频=原图-低频（锐化白边/黑边过冲与
    /// 细纹理）；只衰减高频保留比例 keep，低频原样，
    /// 边缘润感肉眼可感知而文字/发丝结构不糊。替代旧
    /// 整图 0.10 模糊混合 + 0.07 微反差互相抵消。
    static let oilyFreqKernel = CIColorKernel(source: """
        kernel vec4 lumenOilyFreq(__sample s, __sample low,
                                  float keep) {
            vec3 high = s.rgb - low.rgb;
            return vec4(low.rgb + high * keep, s.a);
        }
        """)

    /// 油润干净向（中画幅式「数毛不锐化」，续批五十一
    /// 五刀小步调）：主管线原片分支只进本函数，恒旁路
    /// applyTexture/applySoftnessClarity 锐化与质感精修
    /// （FilmFilterEngine 原片分支提前 return，复核确认）。
    /// 参数刻意保守——油润仍是无滤镜直出，只卸油感来源，
    /// 不引入风格色偏；锐化恒关。每次只动一档量级，
    /// 真机对照（原生/油润48/油润24）后再决定下一刀。
    func applyOilyFrequencySeparation(_ img: CIImage,
                                      extent: CGRect,
                                      maxSide: CGFloat) -> CIImage {
        guard let kernel = Self.oilyFreqKernel else { return img }
        let low = img.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [
                kCIInputRadiusKey: max(1.0, maxSide * 0.0011)])
            .cropped(to: extent)
        // 高频保留 0.75（续批七十四）：0.62 真机偏糊，
        // 抬回保文字/纹理，半径同步收小只卸锐化过冲
        guard let out = kernel.apply(
            extent: extent,
            roiCallback: { _, rect in rect },
            arguments: [img, low, Float(0.75)]) else { return img }
        return out.cropped(to: extent)
    }

    func applyOilyClean(_ img: CIImage, extent: CGRect,
                                preview: Bool) -> CIImage {
        var out = img
        // 影调（续批七十三亮度补偿）：黑位锚定 0 不抬灰，
        // 中间调微抬补回接近原生（0.25→0.26、0.5→0.515），
        // 高光仍慢收口（0.75→0.74、1→0.97）不硬切白；
        // 旧曲线全程压暗叠 -0.3EV 致暗约三成
        out = out.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0),
            "inputPoint1": CIVector(x: 0.25, y: 0.26),
            "inputPoint2": CIVector(x: 0.5, y: 0.515),
            "inputPoint3": CIVector(x: 0.75, y: 0.72),
            "inputPoint4": CIVector(x: 1, y: 0.94)])
        // 色彩分离：饱和只微收 0.98（旧 0.96，少压肤色/
        // 衣物色分离）、对比 1.015（旧 1.02，少手机 HDR
        // 大反差）；不移色相，肤色保持中性自然
        out = out.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 0.98,
            kCIInputContrastKey: 1.015,
            kCIInputBrightnessKey: 0])
        // 肤色守护：复用色彩守护低量 0.30，只收过饱和暖色
        // 与暗部串色（其高光肩部与上曲线同向、量小不叠爆）
        out = applyFilterGuard(out, amount: 0.18, extent: extent) // 降量防与影调曲线双重压高光
        let maxSide = max(extent.width, extent.height)
        // 频率分离预览/成片同走（续批七十三）：取景所见
        // 即成片边缘润感，不再预览锐、成片才润
        out = applyOilyFrequencySeparation(out, extent: extent,
                                           maxSide: maxSide)
        guard !preview else { return out.cropped(to: extent) }
        // 色噪分离（成片档）：色度小半径模糊+衰减，亮度
        // 原样——暗光紫绿斑收敛，发丝/织物高频不涂抹。
        // 核不可用时跳过（宁可留色噪不整步失效）
        if let kernel = Self.oilyChromaKernel {
            let chromaBlur = out.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [
                    kCIInputRadiusKey: max(1.2, maxSide * 0.0012)])
                .cropped(to: extent)
            if let denoised = kernel.apply(
                extent: extent,
                roiCallback: { _, rect in rect },
                arguments: [out, chromaBlur]) {
                out = denoised.cropped(to: extent)
            }
        }
        return out.cropped(to: extent)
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
