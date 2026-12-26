import Foundation
import CoreImage

/// 胶片预设参数。注意：这些是按各胶片已知特性（色温倾向、对比、饱和、肤色表现）
/// 做的高质量曲线/矩阵近似，不是官方 LUT，也不隶属于 Kodak/Fujifilm/Ilford。
/// 想要更准的色彩，可把开源 .cube LUT 放进 App 的 LUTs 文件夹（见 README），
/// App 会自动加载并替代矩阵近似。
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
    /// 对应可替换的 .cube 文件名（不含扩展名），放进 LUTs 后自动生效
    var cubeName: String? = nil

    static func == (lhs: FilmStock, rhs: FilmStock) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension FilmStock {
    static let all: [FilmStock] = [
        FilmStock(
            id: "portra400", name: "Portra 400", note: "人像首选 · 肤色柔和 · 低对比",
            temperatureShift: 350, tintShift: 4, saturation: 0.92, contrast: 0.94, brightness: 0.02,
            matrix: [1.02, 0.02, -0.01, 0.01,
                     0.00, 1.00, 0.01, 0.00,
                     -0.02, 0.01, 0.94, 0.02],
            toneCurve: [(0, 0.04), (0.25, 0.27), (0.5, 0.52), (0.75, 0.76), (1, 0.97)],
            grain: 0.35, halation: 0.25, cubeName: "Portra400"),
        FilmStock(
            id: "gold200", name: "Gold 200", note: "暖黄怀旧 · 日常快照感",
            temperatureShift: 700, tintShift: 2, saturation: 1.08, contrast: 1.02, brightness: 0.01,
            matrix: [1.06, 0.03, -0.02, 0.02,
                     0.01, 1.00, 0.00, 0.00,
                     -0.04, 0.00, 0.88, 0.01],
            toneCurve: [(0, 0.03), (0.25, 0.26), (0.5, 0.51), (0.75, 0.77), (1, 0.98)],
            grain: 0.45, halation: 0.35, cubeName: "Gold200"),
        FilmStock(
            id: "ektar100", name: "Ektar 100", note: "高饱和 · 风光利器 · 细颗粒",
            temperatureShift: 100, tintShift: 0, saturation: 1.22, contrast: 1.08, brightness: 0,
            matrix: [1.05, -0.02, 0.00, 0,
                     -0.01, 1.03, -0.01, 0,
                     0.00, -0.02, 1.06, 0],
            toneCurve: [(0, 0.01), (0.25, 0.24), (0.5, 0.50), (0.75, 0.78), (1, 1.0)],
            grain: 0.18, halation: 0.15, cubeName: "Ektar100"),
        FilmStock(
            id: "velvia", name: "Velvia", note: "反转片 · 浓烈饱和 · 深邃暗部",
            temperatureShift: -100, tintShift: -3, saturation: 1.32, contrast: 1.14, brightness: -0.01,
            matrix: [1.06, -0.03, 0.00, 0,
                     -0.02, 1.05, -0.02, 0,
                     0.01, -0.01, 1.05, 0],
            toneCurve: [(0, 0.0), (0.25, 0.22), (0.5, 0.50), (0.75, 0.80), (1, 1.0)],
            grain: 0.15, halation: 0.10, cubeName: "Velvia"),
        FilmStock(
            id: "classicchrome", name: "Classic Chrome", note: "低饱和纪实 · 沉稳影调",
            temperatureShift: 150, tintShift: -2, saturation: 0.78, contrast: 1.05, brightness: 0,
            matrix: [0.98, 0.01, 0.00, 0.01,
                     0.00, 1.00, 0.01, 0.00,
                     0.01, 0.01, 0.96, 0.01],
            toneCurve: [(0, 0.05), (0.25, 0.27), (0.5, 0.51), (0.75, 0.75), (1, 0.96)],
            grain: 0.30, halation: 0.20, cubeName: "ClassicChrome"),
        FilmStock(
            id: "trix400", name: "Tri-X 400", note: "经典黑白 · 粗颗粒 · 高反差",
            temperatureShift: 0, tintShift: 0, saturation: 0, contrast: 1.18, brightness: 0,
            matrix: nil,
            toneCurve: [(0, 0.02), (0.25, 0.23), (0.5, 0.52), (0.75, 0.80), (1, 1.0)],
            grain: 0.65, halation: 0.30, isMonochrome: true, cubeName: "TriX400"),
        FilmStock(
            id: "cinestill800t", name: "CineStill 800T", note: "钨丝灯夜景 · 红色 halation",
            temperatureShift: -900, tintShift: -4, saturation: 1.05, contrast: 1.04, brightness: 0.01,
            matrix: [0.94, 0.00, 0.03, 0.00,
                     0.00, 1.00, 0.02, 0.00,
                     0.04, 0.01, 1.08, 0.01],
            toneCurve: [(0, 0.04), (0.25, 0.26), (0.5, 0.51), (0.75, 0.77), (1, 0.98)],
            grain: 0.55, halation: 0.90, cubeName: "CineStill800T"),
    ]
}

/// iPhone 18 Pro 原生摄影风格「质感」四档：标准/柔肤/光晕/胶片。
/// 颗粒为独立开关，可叠加任意质感（与原生一致）。
enum TextureStyle: String, CaseIterable, Identifiable, Equatable {
    case standard, softSkin, glow, film
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: return "标准"
        case .softSkin: return "柔肤"
        case .glow: return "光晕"
        case .film: return "胶片"
        }
    }
    var icon: String {
        switch self {
        case .standard: return "circle"
        case .softSkin: return "face.smiling"
        case .glow: return "sun.max.fill"
        case .film: return "film.fill"
        }
    }
    /// 原生刻度滑杆标题（标准档无滑杆）
    var intensityTitle: String {
        switch self {
        case .standard: return "标准"
        case .softSkin: return "柔肤强度"
        case .glow: return "光晕强度"
        case .film: return "胶片强度"
        }
    }
}

/// 用户可调的后期参数。拍摄预览与拍后编辑共用同一套，数值在 UI 上实时显示。
struct FilmAdjustments: Equatable {
    var grain: Double = 0.5        // 颗粒强度 0...1
    var grainSize: Double = 0.5    // 颗粒大小 0...1（与强度分开调）
    var halation: Double = 0.5     // 高光红晕 0...1
    var vignette: Double = 0.35    // 暗角 0...1
    var lightLeak: Double = 0.0    // 漏光 0...1
    var dateStamp: Bool = true
    var watermark: Bool = false    // 右下角小水印（设置页开关）
    var strength: Double = 1.0     // 影调强度 0...1（与原图混合，实时预览）
    var exposure: Double = 0       // 后期曝光 EV -2...2
    var contrast: Double = 1.0     // 对比倍率 0.7...1.3
    var saturation: Double = 1.0   // 饱和倍率 0...2
    var texture: TextureStyle = .standard  // 质感四档（原生摄影风格）
    var textureIntensity: Double = 0.5     // 质感强度 0...1（刻度滑杆）
    var grainEnabled: Bool = true          // 颗粒独立开关（强度用 grain 数值）
    // 「自定义」二维调色板（原生摄影风格）：方形点阵板拖动圆点
    var paletteTone: Double = 0            // 色调 -100...100（纵轴：冷暖/曲线偏移）
    var paletteColor: Double = 0           // 颜色 -100...100（横轴：饱和/色偏）
    var paletteIntensity: Double = 100     // 调色板强度 0...100（底部刻度）
}
