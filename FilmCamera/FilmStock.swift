import Foundation
import CoreImage

/// 相机模拟预设。优先使用可合法再分发的开源 .cube LUT；目前未找到
/// 诺基亚 808 / 哈苏 X2D / iPhone 5 / 理光正负片 / 佳能经典风格的官方或
/// 口碑可靠且允许再分发的 LUT（厂商 LUT 多为个人本地使用），因此内置为
/// 精细曲线/矩阵近似，强度刻意克制防失真。把开源 .cube 按 cubeName 放进
/// LUTs 文件夹后会自动优先替代近似定色（见 LUTs/README.txt 署名要求）。
/// 名称仅作风格指代，不隶属于各厂商。
struct FilmStock: Identifiable, Hashable {
    let id: String
    let name: String
    let note: String
    /// 色温偏移（K，正=偏暖）
    var temperatureShift: Double
    /// 色调偏移（正=偏洋红，负=偏绿）
    var tintShift: Double
    var saturation: Double
    var contrast: Double
    var brightness: Double
    /// 4x4 色彩矩阵（行优先，最后一列为偏移），nil 表示单位矩阵
    var matrix: [Double]?
    /// 色调曲线 5 个控制点 (x,y)，模拟胶片特性曲线（趾部/肩部）
    var toneCurve: [(Double, Double)]
    /// 默认颗粒强度 0...1
    var grain: Double
    /// 默认 halation 强度 0...1（高光红晕）
    var halation: Double
    var isMonochrome: Bool = false
    /// 所属模拟相机与三级菜单介绍
    var cameraID: String = ""
    var cameraName: String = ""
    var cameraIntro: String = ""
    var cameraTags: [String] = []
    /// 古早机身轻微柔化 0...1（不是锐化；0=原生清晰）
    var softness: Double = 0
    /// 对应可替换的 .cube 文件名（不含扩展名），放进 LUTs 后自动生效
    var cubeName: String? = nil

    static func == (lhs: FilmStock, rhs: FilmStock) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension FilmStock {
    /// 模拟相机清单（底部相机条）：理光正/负片是同一相机两风格，
    /// 佳能含三个经典风格，其余每台两种风格。
    struct CameraSimulation: Identifiable {
        let id: String
        let name: String
    }
    static let cameras: [CameraSimulation] = [
        CameraSimulation(id: "nokia808", name: "诺基亚 808"),
        CameraSimulation(id: "hasselbladx2d", name: "哈苏 X2D"),
        CameraSimulation(id: "iphone5", name: "iPhone 5"),
        CameraSimulation(id: "ricohgr", name: "理光 GR"),
        CameraSimulation(id: "canon", name: "佳能"),
    ]
    static func stocks(forCamera id: String) -> [FilmStock] {
        all.filter { $0.cameraID == id }
    }

    static let all: [FilmStock] = [
        // 诺基亚 808：大底浓郁直出，但饱和/对比克制，默认强度 0.6 防失真
        FilmStock(
            id: "nokia808-vivid", name: "浓郁直出", note: "诺基亚 808 · 浓郁饱满 · 油润",
            temperatureShift: 42, tintShift: 0, saturation: 1.067, contrast: 1.024, brightness: 0.03,
            matrix: [1.018, 0.0045, -0.0045, 0, 0, 1.009, 0, 0, -0.0045, 0.0045, 1.0135, 0],
            toneCurve: [(0, 0.043), (0.25, 0.270), (0.5, 0.523), (0.75, 0.772), (1, 0.995)],
            grain: 0.048, halation: 0.04, cameraID: "nokia808", cameraName: "诺基亚 808",
            cameraIntro: "大底 PureView 的浓郁直出：色彩饱满、油润厚实，暗部仍保留层次。",
            cameraTags: ["大底", "浓郁", "直出"], cubeName: "Nokia808Vivid"),
        FilmStock(
            id: "nokia808-natural", name: "自然纯净", note: "诺基亚 808 · 自然纯净 · 低噪",
            temperatureShift: 21, tintShift: 0, saturation: 1.027, contrast: 1.008, brightness: 0.035,
            matrix: [1.009, 0, 0, 0, 0, 1.0045, 0, 0, 0, 0, 1.0045, 0],
            toneCurve: [(0, 0.045), (0.25, 0.275), (0.5, 0.523), (0.75, 0.768), (1, 0.995)],
            grain: 0.03, halation: 0.025, cameraID: "nokia808", cameraName: "诺基亚 808",
            cameraIntro: "大底 PureView 的浓郁直出：色彩饱满、油润厚实，暗部仍保留层次。",
            cameraTags: ["大底", "浓郁", "直出"], cubeName: "Nokia808Natural"),
        // 哈苏 X2D：HNCS 自然色彩、肤色优先、低饱和克制
        FilmStock(
            id: "x2d-hncs", name: "HNCS 自然", note: "哈苏 X2D · 自然色彩 · 肤色准",
            temperatureShift: 18, tintShift: 0, saturation: 1.014, contrast: 1.004, brightness: 0.035,
            matrix: [1.0068, 0.0023, -0.0023, 0, 0, 1.0022, 0, 0, -0.0023, 0.0023, 0.9978, 0.0023],
            toneCurve: [(0, 0.048), (0.25, 0.277), (0.5, 0.526), (0.75, 0.770), (1, 0.995)],
            grain: 0.024, halation: 0.02, cameraID: "hasselbladx2d", cameraName: "哈苏 X2D",
            cameraIntro: "中画幅自然色彩：肤色准确、过渡细腻，不靠高饱和讨好眼睛。",
            cameraTags: ["中画幅", "自然", "人像"], cubeName: "HasselbladX2DHNCS"),
        FilmStock(
            id: "x2d-portrait", name: "人像柔和", note: "哈苏 X2D · 人像柔和 · 低对比",
            temperatureShift: 49, tintShift: 1, saturation: 0.991, contrast: 0.984, brightness: 0.05,
            matrix: [1.009, 0.0045, -0.0045, 0.0023, 0, 1, 0.0023, 0, -0.0045, 0.0045, 0.9865, 0.0045],
            toneCurve: [(0, 0.055), (0.25, 0.285), (0.5, 0.533), (0.75, 0.775), (1, 0.992)],
            grain: 0.03, halation: 0.04, cameraID: "hasselbladx2d", cameraName: "哈苏 X2D",
            cameraIntro: "中画幅自然色彩：肤色准确、过渡细腻，不靠高饱和讨好眼睛。",
            cameraTags: ["中画幅", "自然", "人像"], softness: 0.12, cubeName: "HasselbladX2DPortrait"),
        // iPhone 5 古早：暖黄、低动态、轻微柔化（不锐化）
        FilmStock(
            id: "iphone5-vintage", name: "古早暖黄", note: "iPhone 5 · 暖黄泛旧 · 轻微柔化",
            temperatureShift: 147, tintShift: 1, saturation: 0.973, contrast: 0.984, brightness: 0.045,
            matrix: [1.0225, 0.009, -0.0045, 0.0067, 0.0045, 1, 0, 0.0023, -0.009, 0, 0.964, 0],
            toneCurve: [(0, 0.058), (0.25, 0.285), (0.5, 0.528), (0.75, 0.768), (1, 0.988)],
            grain: 0.108, halation: 0.06, cameraID: "iphone5", cameraName: "iPhone 5",
            cameraIntro: "早期手机的暖黄与低动态：不锐化、轻微柔化，日常快照的年代感。",
            cameraTags: ["古早", "暖黄", "快照"], softness: 0.35, cubeName: "IPhone5Vintage"),
        FilmStock(
            id: "iphone5-clear", name: "清透日常", note: "iPhone 5 · 清透日常 · 微暖",
            temperatureShift: 63, tintShift: 0, saturation: 1, contrast: 1, brightness: 0.04,
            matrix: [1.0112, 0.0045, 0, 0.0023, 0, 1, 0, 0, -0.0045, 0, 0.9865, 0],
            toneCurve: [(0, 0.050), (0.25, 0.277), (0.5, 0.526), (0.75, 0.770), (1, 0.992)],
            grain: 0.072, halation: 0.04, cameraID: "iphone5", cameraName: "iPhone 5",
            cameraIntro: "早期手机的暖黄与低动态：不锐化、轻微柔化，日常快照的年代感。",
            cameraTags: ["古早", "暖黄", "快照"], softness: 0.18, cubeName: "IPhone5Clear"),
        // 理光 GR：同一相机，正片浓 / 负片淡
        FilmStock(
            id: "ricoh-positive", name: "正片", note: "理光 GR · 正片浓郁 · 青蓝黄绿",
            temperatureShift: 14, tintShift: -1, saturation: 1.077, contrast: 1.036, brightness: 0.025,
            matrix: [1.018, -0.0045, 0, 0, -0.0045, 1.018, -0.0045, 0, 0, 0.0045, 1.027, 0],
            toneCurve: [(0, 0.040), (0.25, 0.265), (0.5, 0.518), (0.75, 0.775), (1, 0.995)],
            grain: 0.084, halation: 0.04, cameraID: "ricohgr", cameraName: "理光 GR",
            cameraIntro: "街头正片浓、负片淡：正片青蓝与黄绿分离，负片褪色安静。",
            cameraTags: ["街头", "正片", "负片"], cubeName: "RicohGRPositive"),
        FilmStock(
            id: "ricoh-negative", name: "负片", note: "理光 GR · 负片褪色 · 安静日常",
            temperatureShift: 56, tintShift: 0, saturation: 0.946, contrast: 0.992, brightness: 0.04,
            matrix: [1.0045, 0.0045, 0, 0.0045, 0, 1, 0.0045, 0.0023, -0.0045, 0.009, 0.9955, 0.0045],
            toneCurve: [(0, 0.062), (0.25, 0.289), (0.5, 0.528), (0.75, 0.768), (1, 0.988)],
            grain: 0.12, halation: 0.05, cameraID: "ricohgr", cameraName: "理光 GR",
            cameraIntro: "街头正片浓、负片淡：正片青蓝与黄绿分离，负片褪色安静。",
            cameraTags: ["街头", "正片", "负片"], cubeName: "RicohGRNegative"),
        // 佳能三个经典风格：标准 / 人像 / 风光
        FilmStock(
            id: "canon-standard", name: "标准清透", note: "佳能 · 标准清透 · 通透",
            temperatureShift: 35, tintShift: 0, saturation: 1.036, contrast: 1.012, brightness: 0.035,
            matrix: [1.0135, 0.0045, -0.0045, 0, 0, 1.0045, 0, 0, -0.0045, 0, 1, 0],
            toneCurve: [(0, 0.045), (0.25, 0.275), (0.5, 0.523), (0.75, 0.770), (1, 0.995)],
            grain: 0.036, halation: 0.03, cameraID: "canon", cameraName: "佳能",
            cameraIntro: "经典清透直出：标准通透、人像肤色柔、风光蓝绿干净。",
            cameraTags: ["清透", "人像", "风光"], cubeName: "CanonStandard"),
        FilmStock(
            id: "canon-portrait", name: "人像", note: "佳能 · 人像肤色 · 柔和",
            temperatureShift: 63, tintShift: 1, saturation: 1.009, contrast: 0.988, brightness: 0.045,
            matrix: [1.0135, 0.0067, -0.0045, 0.0023, 0, 1, 0.0023, 0, -0.0045, 0.0045, 0.982, 0.0045],
            toneCurve: [(0, 0.053), (0.25, 0.282), (0.5, 0.530), (0.75, 0.772), (1, 0.992)],
            grain: 0.036, halation: 0.04, cameraID: "canon", cameraName: "佳能",
            cameraIntro: "经典清透直出：标准通透、人像肤色柔、风光蓝绿干净。",
            cameraTags: ["清透", "人像", "风光"], softness: 0.10, cubeName: "CanonPortrait"),
        FilmStock(
            id: "canon-landscape", name: "风光", note: "佳能 · 风光蓝绿 · 干净",
            temperatureShift: 0, tintShift: -1, saturation: 1.063, contrast: 1.024, brightness: 0.025,
            matrix: [1.009, -0.0045, 0, 0, -0.0045, 1.018, -0.0045, 0, 0, 0.0045, 1.0225, 0],
            toneCurve: [(0, 0.041), (0.25, 0.267), (0.5, 0.520), (0.75, 0.775), (1, 0.995)],
            grain: 0.036, halation: 0.025, cameraID: "canon", cameraName: "佳能",
            cameraIntro: "经典清透直出：标准通透、人像肤色柔、风光蓝绿干净。",
            cameraTags: ["清透", "人像", "风光"], cubeName: "CanonLandscape"),
    ]
}

/// 质感四档：标准/柔肤/光晕/颗粒（Fu 要求：原「胶片」档换成颗粒，
/// 选颗粒档后下方滑杆直接调颗粒强度，不再有独立颗粒按钮与六点菜单重合）。
enum TextureStyle: String, CaseIterable, Identifiable, Equatable {
    case standard, softSkin, glow, grain
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: return "标准"
        case .softSkin: return "柔肤"
        case .glow: return "光晕"
        case .grain: return "颗粒"
        }
    }
    var icon: String {
        switch self {
        case .standard: return "circle"
        case .softSkin: return "face.smiling"
        case .glow: return "sun.max.fill"
        case .grain: return "circle.grid.3x3.fill"
        }
    }
    /// 原生刻度滑杆标题（标准档无滑杆）
    var intensityTitle: String {
        switch self {
        case .standard: return "标准"
        case .softSkin: return "柔肤强度"
        case .glow: return "光晕强度"
        case .grain: return "颗粒强度"
        }
    }
}

/// 用户可调的后期参数。拍摄预览与拍后编辑共用同一套，数值在 UI 上实时显示。
struct FilmAdjustments: Equatable {
    var grain: Double = 0.5        // 颗粒强度 0...1
    var grainSize: Double = 0.5    // 颗粒大小 0...1（与强度分开调）
    var halation: Double = 0.12     // 高光红晕 0...1
    var vignette: Double = 0.06    // 暗角 0...1
    var lightLeak: Double = 0.0    // 漏光 0...1
    var dateStamp: Bool = true
    var watermark: Bool = false    // 右下角小水印（设置页开关）
    var strength: Double = 0.45     // 模拟强度 0...0.65（默认克制自然，UI 按 0...100 显示）
    var exposure: Double = 0       // 后期曝光 EV -2...2
    var contrast: Double = 1.0     // 对比倍率 0.7...1.3
    var saturation: Double = 1.0   // 饱和倍率 0...2
    var texture: TextureStyle = .standard  // 质感四档（原生摄影风格）
    var textureIntensity: Double = 0.35    // 质感强度 0...0.65（65% 封顶，UI 按 0...100 显示）
    var grainEnabled: Bool = false         // 颗粒开关：选质感「颗粒」档时开启，滑杆调 grain
    var originalMode: Bool = false         // 原片：关模拟/质感/颗粒直拍（六点菜单单独开关）
    var sharpeningEnabled: Bool = false    // 锐化开关（默认关=无锐化，原片页可开）
    var clarity: Double = 0                // 清晰度 -1 柔和 ... 0 原生 ... 1 清晰（三级菜单）
    var aperture: Double = 8.0             // 模拟光圈 f 值 1.4...16（ƒ 按钮调，8=全清晰，越小边缘虚化越强）
    // 「自定义」二维调色板（原生摄影风格）：方形点阵板拖动圆点
    var paletteTone: Double = 0            // 色调 -100...100（纵轴：冷暖/曲线偏移）
    var paletteColor: Double = 0           // 颜色 -100...100（横轴：饱和/色偏）
    var paletteIntensity: Double = 100     // 调色板强度 0...100（底部刻度）
}
