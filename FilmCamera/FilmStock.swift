import Foundation
import CoreImage

/// 相机模拟预设。优先使用可合法再分发的开源 .cube LUT；目前未找到
/// 各模拟相机的官方或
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
    /// 选中该风格时的默认模拟强度 0...1（烘焙 LUT 已校准，默认高强度差异可辨）
    var defaultStrength: Double = 0.9

    static func == (lhs: FilmStock, rhs: FilmStock) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension FilmStock {
    /// 模拟相机清单（底部相机条）：理光正/负片是同一相机两风格，
    /// 富士含四款经典，其余每台两种风格。
    struct CameraSimulation: Identifiable {
        let id: String
        let name: String
    }
    static let cameras: [CameraSimulation] = [
        CameraSimulation(id: "nokia808", name: "诺基亚 808"),
        CameraSimulation(id: "hasselbladx2d", name: "哈苏 X2D"),
        CameraSimulation(id: "iphone5s", name: "iPhone 5s"),
        CameraSimulation(id: "ricohgr", name: "理光 GR"),
        CameraSimulation(id: "fujifilm", name: "富士"),
    ]
    static func stocks(forCamera id: String) -> [FilmStock] {
        all.filter { $0.cameraID == id }
    }

    static let all: [FilmStock] = [
        // 诺基亚 808「浓」：加强版回调 15% 烘焙 LUT（refs/nokia808）
        FilmStock(
            id: "nokia808-vivid", name: "浓郁直出", note: "诺基亚 808 · 墨绿深蔚 · 浓郁",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.05, halation: 0.04, cameraID: "nokia808", cameraName: "诺基亚 808",
            cameraIntro: "大底 PureView 的浓郁直出：墨绿深沉、天空深蔚、红正而深，灰的真灰彩的真彩。",
            cameraTags: ["大底", "浓郁", "墨绿"], cubeName: "Nokia808Vivid", defaultStrength: 0.9),
        FilmStock(
            id: "nokia808-natural", name: "自然纯净", note: "诺基亚 808 · 自然纯净 · 低噪",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.03, halation: 0.025, cameraID: "nokia808", cameraName: "诺基亚 808",
            cameraIntro: "大底 PureView 的浓郁直出：墨绿深沉、天空深蔚、红正而深，灰的真灰彩的真彩。",
            cameraTags: ["大底", "浓郁", "墨绿"], cubeName: "Nokia808Natural", defaultStrength: 0.9),
        // 哈苏 X2D「净」：HNCS 中性干净、肤色克制（refs/hasselblad-x2d）
        FilmStock(
            id: "x2d-hncs", name: "HNCS 自然", note: "哈苏 X2D · 中性干净 · 肤色准",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.025, halation: 0.02, cameraID: "hasselbladx2d", cameraName: "哈苏 X2D",
            cameraIntro: "中画幅自然色彩：中性极干净、肤色不黄不红、高光滚降柔和、暗部有层次。",
            cameraTags: ["中画幅", "自然", "人像"], cubeName: "HasselbladX2DHNCS", defaultStrength: 0.9),
        FilmStock(
            id: "x2d-portrait", name: "人像柔和", note: "哈苏 X2D · 人像柔和 · 肤色优先",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.03, halation: 0.04, cameraID: "hasselbladx2d", cameraName: "哈苏 X2D",
            cameraIntro: "中画幅自然色彩：中性极干净、肤色不黄不红、高光滚降柔和、暗部有层次。",
            cameraTags: ["中画幅", "自然", "人像"], softness: 0.12,
            cubeName: "HasselbladX2DPortrait", defaultStrength: 0.9),
        // iPhone 5s「暖旧」：暖黄绿、橙红、青蓝、黑位抬起（refs/iphone5s）
        FilmStock(
            id: "iphone5s-vintage", name: "古早暖黄", note: "iPhone 5s · 暖黄泛旧 · 光晕噪点",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.35, halation: 0.55, cameraID: "iphone5s", cameraName: "iPhone 5s",
            cameraIntro: "早期手机的暖、旧、柔：黄绿发灰、红偏橙、天空青蓝，高光带暖晕、暗部发灰带噪。",
            cameraTags: ["古早", "暖黄", "快照"], softness: 0.3,
            cubeName: "IPhone5sVintage", defaultStrength: 0.9),
        FilmStock(
            id: "iphone5s-clear", name: "清透日常", note: "iPhone 5s · 清透日常 · 微暖",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.2, halation: 0.3, cameraID: "iphone5s", cameraName: "iPhone 5s",
            cameraIntro: "早期手机的暖、旧、柔：黄绿发灰、红偏橙、天空青蓝，高光带暖晕、暗部发灰带噪。",
            cameraTags: ["古早", "暖黄", "快照"], softness: 0.15,
            cubeName: "IPhone5sClear", defaultStrength: 0.9),
        // 理光 GR：同一相机，正片浓 / 负片淡（真 .cube LUT）
        FilmStock(
            id: "ricoh-positive", name: "正片", note: "理光 GR · 正片浓郁",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.08, halation: 0.04, cameraID: "ricohgr", cameraName: "理光 GR",
            cameraIntro: "街头正片浓、负片淡：正片沉稳浓郁，负片褪色安静。",
            cameraTags: ["街头", "正片", "负片"], cubeName: "RicohGRPositive", defaultStrength: 0.9),
        FilmStock(
            id: "ricoh-negative", name: "负片", note: "理光 GR · 负片褪色 · 安静日常",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.12, halation: 0.05, cameraID: "ricohgr", cameraName: "理光 GR",
            cameraIntro: "街头正片浓、负片淡：正片沉稳浓郁，负片褪色安静。",
            cameraTags: ["街头", "正片", "负片"], cubeName: "RicohGRNegative", defaultStrength: 0.9),
        // 富士四经典：Provia / CC / CN / NN，照原厂四宫格借鉴（refs/fujifilm）
        FilmStock(
            id: "fuji-provia", name: "Provia", note: "富士 · Provia 标准 · 饱和足绿翠",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.04, halation: 0.03, cameraID: "fujifilm", cameraName: "富士",
            cameraIntro: "富士经典四款：Provia 标准、CC 沉稳去饱和、CN 青绿负片、NN 暖旧柔。",
            cameraTags: ["胶片模拟", "经典", "四款"], cubeName: "FujifilmProviaLook", defaultStrength: 0.9),
        FilmStock(
            id: "fuji-cc", name: "CC 经典正片", note: "富士 · CC 沉稳 · 选择性去饱和",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.05, halation: 0.03, cameraID: "fujifilm", cameraName: "富士",
            cameraIntro: "富士经典四款：Provia 标准、CC 沉稳去饱和、CN 青绿负片、NN 暖旧柔。",
            cameraTags: ["胶片模拟", "经典", "四款"], cubeName: "FujifilmCC", defaultStrength: 0.9),
        FilmStock(
            id: "fuji-cn", name: "CN 经典负片", note: "富士 · CN 青绿 · 暖高光",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.06, halation: 0.04, cameraID: "fujifilm", cameraName: "富士",
            cameraIntro: "富士经典四款：Provia 标准、CC 沉稳去饱和、CN 青绿负片、NN 暖旧柔。",
            cameraTags: ["胶片模拟", "经典", "四款"], cubeName: "FujifilmCN", defaultStrength: 0.9),
        FilmStock(
            id: "fuji-nn", name: "NN 怀旧负片", note: "富士 · NN 暖旧柔 · 橄榄绿",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.06, halation: 0.05, cameraID: "fujifilm", cameraName: "富士",
            cameraIntro: "富士经典四款：Provia 标准、CC 沉稳去饱和、CN 青绿负片、NN 暖旧柔。",
            cameraTags: ["胶片模拟", "经典", "四款"], cubeName: "FujifilmNN", defaultStrength: 0.9),
    ]

    /// 用户导入的 .cube LUT 包装成一个风格（存 Documents/LUTs）
    static func importedLUT(name: String) -> FilmStock {
        FilmStock(
            id: "imported-\(name)", name: name, note: "导入 LUT · \(name)",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.04, halation: 0.03, cameraID: "custom", cameraName: "导入 LUT",
            cameraIntro: "你导入的 .cube LUT，强度可调。",
            cameraTags: ["导入", "LUT"], cubeName: name, defaultStrength: 0.9)
    }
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
    var strength: Double = 0.9      // 模拟强度 0...1（选中风格时按 defaultStrength，UI 按 0...100 显示）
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
