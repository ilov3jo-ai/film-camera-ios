import Foundation
import AVFoundation
import CoreImage
import CoreLocation
import UIKit

// 相机档位类型/成片载体/定位（续批三十自 CameraManager 纯结构拆分，逻辑不变）

/// 像素档位：默认 24MP（清晰与速度平衡），可切 12MP（快）/ 48MP（满血）
enum PhotoResolution: Int, CaseIterable, Identifiable {
    case mp12 = 12, mp24 = 24, mp48 = 48
    var id: Int { rawValue }
    var label: String { "\(rawValue)MP" }
    /// 目标像素数（用于在 format 的 supportedMaxPhotoDimensions 里匹配最接近的尺寸）
    var targetPixels: Double { Double(rawValue) * 1_000_000 }
}

/// Live 防抖等级：关闭 / 一级 / 二级 / 三级，默认关闭。
/// 仅 Live 相机使用；纯视频模式走原生管线、不设防抖
/// （Fu 定版：视频不要防抖，连接恒 off）。
/// Live 连接映射整体减弱一档：off / standard / cinematic /
/// cinematicExtended，相邻档物理差距拉开；不支持的镜头/格式
/// 系统自动降级并 toast。
enum LiveStabilizationLevel: Int, CaseIterable, Identifiable {
    case off = 0, level1 = 1, level2 = 2, level3 = 3
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .off: return "关闭"
        case .level1: return "一级"
        case .level2: return "二级"
        case .level3: return "三级"
        }
    }
    /// 照片 Live 连接映射（强档）
    var mode: AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .level1: return .cinematic
        case .level2: return .cinematicExtended
        case .level3:
            if #available(iOS 18.0, *) { return .cinematicExtendedEnhanced }
            return .cinematicExtended
        }
    }
    /// Live 连接映射（整体减弱一档，三级差距拉开）
    var videoMode: AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .level1: return .standard
        case .level2: return .cinematic
        case .level3: return .cinematicExtended
        }
    }
    init(mode: AVCaptureVideoStabilizationMode) {
        if #available(iOS 18.0, *), mode == .cinematicExtendedEnhanced {
            self = .level3
            return
        }
        switch mode {
        case .standard, .cinematic: self = .level1
        case .cinematicExtended: self = .level2
        default: self = .off
        }
    }
    /// 防抖模式物理强度排序（比较 active 是否达到所选档用；
    /// .auto 是系统自选、不算任何一档，排 0 不冒充生效）
    static func rank(of mode: AVCaptureVideoStabilizationMode) -> Int {
        if #available(iOS 18.0, *), mode == .cinematicExtendedEnhanced {
            return 4
        }
        switch mode {
        case .standard: return 1
        case .cinematic: return 2
        case .cinematicExtended: return 3
        default: return 0
        }
    }
    /// Live 实际档位反查（与 videoMode 对应）
    init(videoMode mode: AVCaptureVideoStabilizationMode) {
        if #available(iOS 18.0, *), mode == .cinematicExtendedEnhanced {
            self = .level3
            return
        }
        switch mode {
        case .standard: self = .level1
        case .cinematic: self = .level2
        case .cinematicExtended: self = .level3
        default: self = .off
        }
    }
}

/// 视频格式档位（仅视频模式顶栏显示/可调，拍照界面不出现）
enum VideoFormatOption: String, CaseIterable, Identifiable {
    case hd30 = "1080P 30", hd60 = "1080P 60", uhd30 = "4K 30", uhd60 = "4K 60", uhd120 = "4K 120"
    var id: String { rawValue }
    var label: String { rawValue }
    var width: Int32 { self == .hd30 || self == .hd60 ? 1920 : 3840 }
    var height: Int32 { self == .hd30 || self == .hd60 ? 1080 : 2160 }
    var fps: Double { self == .uhd120 ? 120 : (self == .hd60 || self == .uhd60 ? 60 : 30) }
}

/// 一次拍摄的完整结果：方向校正后的原图 + 可选 RAW 原片 + Live 视频，
/// 交给拍后编辑页重新选影调/调参数后再保存。
struct CapturedPhoto: Identifiable {
    let id = UUID()
    var orientedImage: CIImage
    var rawData: Data?
    var liveURL: URL?
    var size: CGSize
    var isRAW: Bool
    /// 拍摄画幅（宽/高，竖屏如 3/4、1、9/16）；nil = 不裁切。
    /// 编辑页按此中心裁切成片，RAW 原片数据本身不裁。
    var cropAspect: CGFloat? = nil
    /// 拍摄瞬间的位置（定位开关开且有新鲜定位时），保存时写入相册资产
    var location: CLLocation? = nil
    /// 拍摄元数据（AVCapturePhoto.metadata 原样）：相机/镜头/ISO/
    /// 焦距/EV/光圈/快门等，成片重编码会剥 EXIF，保存时靠它写回，
    /// 否则系统相册显示「无相机信息/无镜头信息」。相册图进编辑时
    /// 由 PhotoSaver.imageProperties 读回填充。
    var metadata: [String: Any] = [:]
    /// HDR gain map（Smart HDR HEIF 辅助图，已与 orientedImage 同方向/镜像）：
    /// 默认解码只得 SDR 基底，高亮靠它重建；保存时随 HEIF 写回，
    /// 否则屏幕不高亮。HDR 关/无 gain map 时 nil。
    var hdrGainMapImage: CIImage? = nil
    /// 原始 content headroom（expandToHDR 解码读得，>1 可达 8；
    /// 0 = 未知/无 HDR）。诊断与注册表用，编码时 headroom
    /// 由 gain map 原始 properties 携带。
    var hdrHeadroom: Float = 0
    /// 系统原文件数据（fileDataRepresentation 原样）：原生无修改
    /// 时直通保存，不解码重编码，P3/HDR gain map/EXIF/Live
    /// 配对标识全部原样保留。相册图进编辑时为原文件数据。
    var originalData: Data? = nil
    /// 原文件是否可直接当成片用：手动镜像/方向兜底旋转过的
    /// 成片与原文件像素不一致，此时不可直通。
    var originalDataIsDisplayReady: Bool = false
    /// 点按对焦点（成片归一化坐标，x 右 y 下，0...1）：
    /// 焦点框据此显示，不再默认画面中心。
    var focusPoint: CGPoint? = nil
    /// Live 配对标识：系统 Live 为静图 MakerApple 17，
    /// 合成 Live 为合成时生成的 UUID（已写进配对视频
    /// content.identifier）。保存时必须传给
    /// AppAlbum.save(liveContentIdentifier:) 写进静图，
    /// 否则静图/视频标识不一致，系统相册不认 Live。
    var liveContentIdentifier: String? = nil
    /// 光圈景深：系统深度（视差）/抠图（人像或语义），已与
    /// orientedImage 同方向/镜像；光圈关或设备不支持时 nil。
    var depthImage: CIImage? = nil
    var matteImage: CIImage? = nil
    /// Live 相机静图（点按无配对片段也算）：静图来自视频帧、
    /// 无 HDR gain map，保存层据此走 HEIF 编码对齐原生
    /// Live 静图格式，不再落 JPEG（真机对比：原生 HEIF、
    /// 本 app JPEG）。照片档恒 false，编码路径不变。
    var isLiveCameraCapture: Bool = false
    /// 拍摄光圈 ƒ 值（sidecar 读回，编辑页重调初始值）
    var apertureValue: Double = 16
    /// 非破坏编辑原图数据（sidecar 存的拍摄原文件，
    /// 编辑保存时原样带回 sidecar，不被成片覆盖）
    var sidecarOriginalData: Data? = nil
}

/// 定位跟踪：开关读 UserDefaults "setLocation"（默认开，设置页写该 key）。
/// 相机启动/拍照/录制/保存时 refresh()：未授权则请求 WhenInUse，
/// 已授权则持续更新，latestLocation 只给 5 分钟内的新鲜位置。
/// CLLocationManager 只在主线程创建/操作（回调需要 runloop），
/// latestLocation 加锁供会话/保存后台线程读。
final class LocationTracker: NSObject, CLLocationManagerDelegate {
    static let shared = LocationTracker()
    private var manager: CLLocationManager?
    private let lock = NSLock()
    private var last: CLLocation?
    /// 设置页请求权限后的回调（主线程），用于同步开关/弹提示
    private var pendingAuthorizationCompletion: ((CLAuthorizationStatus) -> Void)?

    /// 当前系统定位授权状态（设置页开关与系统同步用）
    var authorizationStatus: CLAuthorizationStatus {
        ensureManager().authorizationStatus
    }

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "setLocation") as? Bool ?? true
    }

    var latestLocation: CLLocation? {
        guard Self.isEnabled else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let last, last.horizontalAccuracy >= 0,
              abs(last.timestamp.timeIntervalSinceNow) < 300 else { return nil }
        return last
    }

    /// 主线程确保 manager 存在（delegate 回调走主 runloop）
    private func ensureManager() -> CLLocationManager {
        if let manager { return manager }
        let m = CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        m.distanceFilter = 10
        manager = m
        return m
    }

    func refresh() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let m = self.ensureManager()
            guard Self.isEnabled else {
                m.stopUpdatingLocation()
                return
            }
            switch m.authorizationStatus {
            case .notDetermined:
                m.requestWhenInUseAuthorization()
            case .authorizedWhenInUse, .authorizedAlways:
                m.startUpdatingLocation()
            default:
                m.stopUpdatingLocation()   // 拒绝/受限：拍摄时静默无定位，设置页会提示去系统设置
            }
        }
    }

    /// 设置页开关打开时显式请求权限：未决定弹系统弹窗，
    /// 已决定直接回当前状态（拒绝时由设置页提示去系统设置）。
    func requestAuthorization(completion: @escaping (CLAuthorizationStatus) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let m = self.ensureManager()
            guard m.authorizationStatus == .notDetermined else {
                completion(m.authorizationStatus)
                return
            }
            self.pendingAuthorizationCompletion = completion
            m.requestWhenInUseAuthorization()
        }
    }

    /// 设置页开关关闭：立即停定位并清掉缓存位置
    func stop() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.manager?.stopUpdatingLocation()
            self.lock.lock(); self.last = nil; self.lock.unlock()
        }
    }

    func locationManager(_ manager: CLLocationManager,
                         didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        lock.lock(); last = loc; lock.unlock()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if Self.isEnabled,
           manager.authorizationStatus == .authorizedWhenInUse
            || manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
        }
        if let completion = pendingAuthorizationCompletion {
            pendingAuthorizationCompletion = nil
            completion(manager.authorizationStatus)
        }
    }
}

extension CLLocation {
    /// ISO 6709 字符串（视频 location metadata 用），如 +31.2304+121.4737/
    var iso6709String: String {
        String(format: "%+.6f%+.6f/", coordinate.latitude, coordinate.longitude)
    }
}


// MARK: - 胶片预设类型（拆包：自 FilmStock.swift 纯结构迁移，逻辑不变）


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
    /// 选中该风格时的默认模拟强度（UI 刻度 0...1，显示 0-100%）。
    /// 管线内部封顶映射：实际与原图混合比例 = UI 强度 × 0.65，
    /// 满格 100% 实际也只有 0.65，拉到顶点也不过艳发红。
    /// 默认 UI 按各款性格 0.85-0.92（实际约 0.55-0.60）：2026-12-27
    /// 重烘色相方向拉开后默认再抬，差异一眼可辨；满格封顶 0.65
    /// 不变，拉到顶点也不过艳。对比图按 App 真实管线（LUT->黑位
    /// 锚定->强度混合）出图，与预览/成片同 LUT 同强度。
    var defaultStrength: Double = 0.66

    static func == (lhs: FilmStock, rhs: FilmStock) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension FilmStock {
    /// 模拟相机清单（底部相机条）：理光正/负片是同一相机两风格，
    /// 富士含三款经典，其余每台两种风格。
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
        CameraSimulation(id: "huaweip9", name: "华为 P9"),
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
            cameraTags: ["大底", "浓郁", "墨绿"], cubeName: "Nokia808Vivid", defaultStrength: 0.65),
        FilmStock(
            id: "nokia808-natural", name: "自然纯净", note: "诺基亚 808 · 自然纯净 · 低噪",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.03, halation: 0.025, cameraID: "nokia808", cameraName: "诺基亚 808",
            cameraIntro: "大底 PureView 的浓郁直出：墨绿深沉、天空深蔚、红正而深，灰的真灰彩的真彩。",
            cameraTags: ["大底", "浓郁", "墨绿"], cubeName: "Nokia808Natural", defaultStrength: 0.67),
        // 哈苏 X2D「净」：HNCS 中性干净、肤色克制（refs/hasselblad-x2d）
        FilmStock(
            id: "x2d-hncs", name: "HNCS 自然", note: "哈苏 X2D · 中性干净 · 肤色准",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.025, halation: 0.02, cameraID: "hasselbladx2d", cameraName: "哈苏 X2D",
            cameraIntro: "中画幅自然色彩：中性极干净、肤色不黄不红、高光滚降柔和、暗部有层次。",
            cameraTags: ["中画幅", "自然", "人像"], cubeName: "HasselbladX2DHNCS", defaultStrength: 0.68),
        FilmStock(
            id: "x2d-portrait", name: "人像柔和", note: "哈苏 X2D · 人像柔和 · 肤色优先",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.03, halation: 0.04, cameraID: "hasselbladx2d", cameraName: "哈苏 X2D",
            cameraIntro: "中画幅自然色彩：中性极干净、肤色不黄不红、高光滚降柔和、暗部有层次。",
            cameraTags: ["中画幅", "自然", "人像"], softness: 0.12,
            cubeName: "HasselbladX2DPortrait", defaultStrength: 0.67),
        // iPhone 5s「暖旧」：暖黄绿、橙红、青蓝、黑位抬起（refs/iphone5s）
        FilmStock(
            id: "iphone5s-vintage", name: "古早微暖", note: "iPhone 5s · 微暖泛旧 · 光晕噪点",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.35, halation: 0.55, cameraID: "iphone5s", cameraName: "iPhone 5s",
            cameraIntro: "早期手机的暖、旧、柔：黄绿发灰、红偏橙、天空青蓝，高光带暖晕、暗部发灰带噪。",
            cameraTags: ["古早", "暖黄", "快照"], softness: 0.3,
            cubeName: "IPhone5sVintage", defaultStrength: 0.65),
        FilmStock(
            id: "iphone5s-clear", name: "清透日常", note: "iPhone 5s · 清透日常 · 微暖",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.2, halation: 0.3, cameraID: "iphone5s", cameraName: "iPhone 5s",
            cameraIntro: "早期手机的暖、旧、柔：黄绿发灰、红偏橙、天空青蓝，高光带暖晕、暗部发灰带噪。",
            cameraTags: ["古早", "暖黄", "快照"], softness: 0.15,
            cubeName: "IPhone5sClear", defaultStrength: 0.68),
        // 理光 GR：同一相机，正片浓 / 负片淡（真 .cube LUT）
        FilmStock(
            id: "ricoh-positive", name: "正片", note: "理光 GR · 正片浓郁",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.08, halation: 0.04, cameraID: "ricohgr", cameraName: "理光 GR",
            cameraIntro: "街头正片浓、负片淡：正片沉稳浓郁，负片褪色安静。",
            cameraTags: ["街头", "正片", "负片"], cubeName: "RicohGRPositive", defaultStrength: 0.68),
        FilmStock(
            id: "ricoh-negative", name: "负片", note: "理光 GR · 负片褪色 · 安静日常",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.12, halation: 0.05, cameraID: "ricohgr", cameraName: "理光 GR",
            cameraIntro: "街头正片浓、负片淡：正片沉稳浓郁，负片褪色安静。",
            cameraTags: ["街头", "正片", "负片"], cubeName: "RicohGRNegative", defaultStrength: 0.67),
        // 富士三经典：CC / CN / NN，照原厂四宫格借鉴（refs/fujifilm）
        FilmStock(
            id: "fuji-cc", name: "CC 经典正片", note: "富士 · CC 沉稳 · 选择性去饱和",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.05, halation: 0.03, cameraID: "fujifilm", cameraName: "富士",
            cameraIntro: "富士经典三款：CC 沉稳去饱和、CN 青绿负片、NN 暖旧柔。",
            cameraTags: ["胶片模拟", "经典", "三款"], cubeName: "FujifilmCC", defaultStrength: 0.67),
        FilmStock(
            id: "fuji-cn", name: "CN 经典负片", note: "富士 · CN 青绿 · 暖高光",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.06, halation: 0.04, cameraID: "fujifilm", cameraName: "富士",
            cameraIntro: "富士经典三款：CC 沉稳去饱和、CN 青绿负片、NN 暖旧柔。",
            cameraTags: ["胶片模拟", "经典", "三款"], cubeName: "FujifilmCN", defaultStrength: 0.64),
        FilmStock(
            id: "fuji-nn", name: "NN 怀旧负片", note: "富士 · NN 暖旧柔 · 橄榄绿",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.06, halation: 0.05, cameraID: "fujifilm", cameraName: "富士",
            cameraIntro: "富士经典三款：CC 沉稳去饱和、CN 青绿负片、NN 暖旧柔。",
            cameraTags: ["胶片模拟", "经典", "三款"], cubeName: "FujifilmNN", defaultStrength: 0.68),
        // 华为 P9 徕卡：中性微冷、红扎实、绿深沉、蓝青冷（refs/huawei-p9）
        FilmStock(
            id: "p9-leica-standard", name: "徕卡标准", note: "华为 P9 · 徕卡标准 · 中性德味",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.03, halation: 0.02, cameraID: "huaweip9", cameraName: "华为 P9",
            cameraIntro: "徕卡双摄的德味：中性偏冷、红扎实深沉、绿沉下去、蓝青冷静，暗部深、高光有滚降。",
            cameraTags: ["徕卡", "德味", "街头"], cubeName: "HuaweiP9LeicaStandard", defaultStrength: 0.67),
        FilmStock(
            id: "p9-leica-vivid", name: "徕卡鲜艳", note: "华为 P9 · 徕卡鲜艳 · 浓郁对比",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.04, halation: 0.03, cameraID: "huaweip9", cameraName: "华为 P9",
            cameraIntro: "徕卡双摄的德味：中性偏冷、红扎实深沉、绿沉下去、蓝青冷静，暗部深、高光有滚降。",
            cameraTags: ["徕卡", "德味", "街头"], cubeName: "HuaweiP9LeicaVivid", defaultStrength: 0.65),
    ]

    /// 用户导入的 .cube LUT 包装成一个风格（存 Documents/LUTs）
    static func importedLUT(name: String) -> FilmStock {
        FilmStock(
            id: "imported-\(name)", name: name, note: "导入 LUT · \(name)",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0.04, halation: 0.03, cameraID: "custom", cameraName: "导入 LUT",
            cameraIntro: "你导入的 .cube LUT，强度可调。",
            cameraTags: ["导入", "LUT"], cubeName: name, defaultStrength: 0.66)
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

/// 水印 / 时间戳显示方式（成片与预览共用 FilmProcessor.drawMarks 绘制）。
enum MarkStyle: String, CaseIterable, Identifiable, Equatable {
    case off        // 都不显示
    case watermark  // 仅「Lumen Film」小水印（白字）
    case date       // 仅日期戳（橙色，如 ’26 12 27）
    case both       // 水印 + 日期戳上下两行
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "关闭"
        case .watermark: return "水印"
        case .date: return "日期"
        case .both: return "水印+日期"
        }
    }
    var showsWatermark: Bool { self == .watermark || self == .both }
    var showsDate: Bool { self == .date || self == .both }
}

/// 水印 / 时间戳位置（both 时两行作为一个块贴同一角）。
enum MarkPosition: String, CaseIterable, Identifiable, Equatable {
    case bottomRight, bottomLeft, topRight, topLeft
    var id: String { rawValue }
    var label: String {
        switch self {
        case .bottomRight: return "右下"
        case .bottomLeft: return "左下"
        case .topRight: return "右上"
        case .topLeft: return "左上"
        }
    }
    var isRight: Bool { self == .bottomRight || self == .topRight }
    var isTop: Bool { self == .topRight || self == .topLeft }
}

/// 用户可调的后期参数。拍摄预览与拍后编辑共用同一套，数值在 UI 上实时显示。
struct FilmAdjustments: Equatable {
    var grain: Double = 0.35       // 颗粒强度 0...1（默认回收，防白噪发雾）
    var grainSize: Double = 0.5    // 颗粒大小 0...1（与强度分开调）
    var halation: Double = 0.12     // 高光红晕 0...1
    var vignette: Double = 0.04    // 暗角 0...1
    var lightLeak: Double = 0.0    // 漏光 0...1
    // 水印 / 时间戳：默认关闭，只在设置里开启
    var markStyle: MarkStyle = .off
    var markPosition: MarkPosition = .bottomRight
    var customDateText: String = ""   // 自定义日期文字；空 = 自动日期（’yy MM dd）

    /// 旧版兼容（迁移逻辑）：dateStamp / watermark 不再是存储属性，
    /// 读写都映射到 markStyle，旧 UI 的 Toggle 绑定与 AppStorage 偏好
    /// （preferDate / preferWatermark 依次赋值）无需改动即可迁移：
    /// 两者都关 = .off，仅日期 = .date，仅水印 = .watermark，都开 = .both。
    /// 注意：只关 dateStamp 时若原为 .both 会剩 .watermark（语义正确，
    /// 缩略图等要全关请直接设 markStyle = .off）。
    var dateStamp: Bool {
        get { markStyle.showsDate }
        set {
            switch (newValue, markStyle.showsWatermark) {
            case (true, true): markStyle = .both
            case (true, false): markStyle = .date
            case (false, true): markStyle = .watermark
            case (false, false): markStyle = .off
            }
        }
    }
    var watermark: Bool {
        get { markStyle.showsWatermark }
        set {
            switch (markStyle.showsDate, newValue) {
            case (true, true): markStyle = .both
            case (true, false): markStyle = .date
            case (false, true): markStyle = .watermark
            case (false, false): markStyle = .off
            }
        }
    }
    var strength: Double = 0.66     // 模拟强度 UI 0...1，默认约 2/3 处=旧 90 多效果，右侧留加力（映射见 FilmProcessor）
    var exposure: Double = 0       // 后期曝光 EV -2...2
    var contrast: Double = 1.0     // 对比倍率 0.7...1.3
    var saturation: Double = 1.0   // 饱和倍率 0...2
    var texture: TextureStyle = .standard  // 质感四档（原生摄影风格）
    var textureIntensity: Double = 0.35    // 质感强度 0...0.65（65% 封顶，UI 按 0...100 显示）
    var grainEnabled: Bool = false         // 颗粒开关：选质感「颗粒」档时开启，滑杆调 grain
    var originalMode: Bool = false         // 原片：关模拟/质感/颗粒直拍（六点菜单单独开关）
    var sharpeningEnabled: Bool = false    // 锐化开关（默认关=无锐化，原片页可开）
    var clarity: Double = 0                // 清晰度 -1 柔和 ... 0 原生 ... 1 清晰（三级菜单）
    var aperture: Double = 16.0            // 光圈 ƒ 值 1.4...16，16=关（全清晰）；<16 拍后景深虚化
    // 「自定义」二维调色板（原生摄影风格）：方形点阵板拖动圆点
    var paletteTone: Double = 0            // 色调 -100...100（纵轴：冷暖/曲线偏移）
    var paletteColor: Double = 0           // 颜色 -100...100（横轴：饱和/色偏）
    var paletteIntensity: Double = 100     // 调色板强度 0...100（底部刻度）
}
