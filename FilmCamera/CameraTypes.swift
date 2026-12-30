import Foundation
import AVFoundation
import CoreImage
import CoreLocation
import UIKit

// 相机档位类型/成片载体/定位（续批三十自 CameraManager 纯结构拆分，逻辑不变）

/// 全 App 规则常量单一来源（续批五十四审计）：跨文件阈值只
/// 在这里定，调用处引用不写散值，改一处全 App 生效。
/// 玻璃圆角/图标令牌在 GlassComponents（GlassRadius/AppIcon），
/// 照片说明清洗在 PhotoSaver.cleanPhotoDescription 单源。
enum LumenConstants {
    /// 油润暗光保底提示 ISO 阈值：48MP / 24MP
    static let oilyDarkISO48: Float = 1600
    static let oilyDarkISO24: Float = 3200
    /// 预览降级（降采样保帧率）ISO 阈值
    static let previewDegradeISO: Float = 1600
    /// 保存失败恢复队列上限（条），超限删最旧防无限堆积
    static let saveRecoveryMaxEntries = 20
    /// 热降级连拍最小间隔（秒，续批五十五）：发热时放慢
    /// 连拍节奏防系统杀后台保存/预览掉帧；单张拍摄不拦，
    /// 只节流高频连按。低电量同理轻节流
    static let thermalSeriousCaptureInterval: TimeInterval = 0.7
    static let thermalCriticalCaptureInterval: TimeInterval = 1.5
    static let lowPowerCaptureInterval: TimeInterval = 0.4
    /// 预览管线入口降采样上限（续批五十七）：process(preview:)
    /// 在进色彩映射前先收到屏幕匹配量级，取景层已降到
    /// 640/854 时不重复缩；成片恒全分辨率不受此限
    static let previewMaxWidth: CGFloat = 960
    /// 预览克制档（续批六十一）：实时帧不吃成片满血
    /// 强度——预览 strength 乘 0.95 与成片只差一线，
    /// 高侵略性预设（理光正片/诺基亚浓郁）乘 0.9，
    /// 取景框里即可分辨机型；成片仍满档（续批六十七，
    /// 旧 0.8/0.75 叠低默认把差异压到肉眼难辨）
    static let previewStrengthFactor: Double = 1.0
    static let previewAggressiveStrengthFactor: Double = 0.9
    /// 预览暗部去色度下限（续批六十一）：所有机型预览
    /// 进 LUT 前至少此量，暗光彩噪/阴影脏色先掐掉；
    /// 成片只认机型表值（诺基亚 0.5/0.3）不叠加
    static let previewShadowChromaFloor: Double = 0.35
    /// 成片渲染背压（续批五十七）：后台成片并发上限，
    /// 发热/低电量收紧，宁可排队不冲破内存/热阈值
    static let renderSlotsNormal = 3
    static let renderSlotsSerious = 2
    static let renderSlotsCritical = 1
}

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
/// 4K120 已砍（续批四十一，Fu 确认）：最高 4K60 HDR。
enum VideoFormatOption: String, CaseIterable, Identifiable {
    case hd30 = "1080P 30", hd60 = "1080P 60", uhd30 = "4K 30", uhd60 = "4K 60"
    var id: String { rawValue }
    var label: String { rawValue }
    var width: Int32 { self == .hd30 || self == .hd60 ? 1920 : 3840 }
    var height: Int32 { self == .hd30 || self == .hd60 ? 1080 : 2160 }
    var fps: Double { self == .hd60 || self == .uhd60 ? 60 : 30 }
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
        // 省电：静止时系统自动暂停 GPS 更新，移动恢复；
        // 拍照取 5 分钟内缓存，精度口径不变
        m.pausesLocationUpdatesAutomatically = true
        m.activityType = .other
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

    /// 进后台停定位省电（不清缓存：回前台 refresh 恢复，
    /// 5 分钟内缓存仍可给首拍打标）
    func suspend() {
        DispatchQueue.main.async { [weak self] in
            self?.manager?.stopUpdatingLocation()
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
    /// 机型默认颗粒量 0...1（续批五十八按机身物理底子，
    /// 续批七十一抬量）：干净数码机（诺基亚 808/哈苏
    /// X2D/华为 P9）=0 默认不启用；富士/理光/5s 默认
    /// 0.20-0.48（旧 0.06-0.24 经核振幅仅 ±2-6/255
    /// 肉眼不见，现中间调约 ±5-12/255 可见不脏，理光
    /// 负片最重、5s 清透/富士 NN 最轻）。切风格时写入
    /// adj.grain（见 applyStockDefaults），之后只认用户
    /// 滑杆：adj.grain=0 即关，不再叠机型权重。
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
    /// 管线分段映射（FilmFilterEngine 步骤 9）：UI<=0.66 时
    /// 实际混合=UI×0.916，UI 1.0 封顶实际 0.75。
    /// 默认 UI 按机格分档 0.78-0.92（实际约 0.66-0.72，续批
    /// 六十七）：哈苏/富士 NN 低一档保肤色高光，理光正片/
    /// 诺基亚浓郁高一档；旧默认 0.46-0.64 实际仅 0.42-0.59，
    /// 暗光中性场景十三款挤在 ±7/255 肉眼难辨，故抬回。
    /// 缩略图同用 defaultStrength，抽屉里同样可辨。
    var defaultStrength: Double = 0.85
    /// 机型默认暗角量 0...1（续批五十八）：切风格时写入
    /// adj.vignette，成片只认 adj 值（不再加机型基准×
    /// 0.30 叠双份）；adj.vignette=0 即关，关暗角不动
    /// 外层锚点与 LUT。干净机诺基亚/哈苏默认 0。
    var vignette: Double = 0
    /// LUT 前软肩倍率（续批五十七）：哈苏高光裁切 17%/
    /// iPhone 5s 硬切档加大，理光正片 LUT 自带强 S 线减小
    var highlightShoulder: Double = 1
    /// 暗部去色度量 0...1（诺基亚浓灰偏收口）：低亮度
    /// 区色度衰减，防阴影灰雾/彩噪，不动中高亮色彩
    var shadowChroma: Double = 0
    /// 黑位锚定量 0...1（富士 NN 灰偏收口）：趾部轻压
    /// 实去雾面抬高，不死黑、保留暖高光/冷阴影分色
    var blackAnchor: Double = 0
    /// LUT 前肤色保护量 0...1（续批六十）：肤色区进
    /// LUT 前先收过量色度，防强性格预设把脸拍脏/死白；
    /// 哈苏 HNCS 低侵略性给高值，其余机型中等兜底
    var skinProtect: Double = 0.35
    /// 暖偏只给中高亮量 0...1（iPhone 5s 暖旧/富士
    /// NN 琥珀高光）：阴影不染黄，防整张尿黄感
    var warmMidHigh: Double = 0
    /// 红黄饱和上限量 0...1（富士 CN 近景人像收红黄
    /// 溢出）：只压高饱和暖色，不动青绿阴影分色
    var redYellowCap: Double = 0
    /// 色彩分离量 0...1（华为 P9 德味/诺基亚墨绿深蔚）：
    /// 中等色度区 vibrance 式分离，不靠全局饱和硬拉
    var separation: Double = 0
    /// 中间调反差量 0...1（理光正片拆反差）：陡 S 线
    /// 一部分拆到受控中间调，保天空/灰阶连续防色带
    var midContrast: Double = 0
    /// 中灰清雾量 0...1（富士 NN 灰偏）：中灰区轻去雾
    /// 再分色，黑位锚定（blackAnchor）仍在 LUT 后收尾
    var fogClear: Double = 0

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
            temperatureShift: 0, tintShift: 0, saturation: 0.99, contrast: 1.04, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.248), (0.5, 0.5), (0.75, 0.74), (1, 0.97)],
            grain: 0, halation: 0.04, cameraID: "nokia808", cameraName: "诺基亚 808",
            cameraIntro: "大底 PureView 的浓郁直出：墨绿深沉、天空深蔚、红正而深，灰的真灰彩的真彩。",
            cameraTags: ["大底", "浓郁", "墨绿"], cubeName: "Nokia808Vivid", defaultStrength: 0.92, vignette: 0, highlightShoulder: 1.2, shadowChroma: 0.5, skinProtect: 0.35, separation: 0.45),
        FilmStock(
            id: "nokia808-natural", name: "自然纯净", note: "诺基亚 808 · 自然纯净 · 低噪",
            temperatureShift: 0, tintShift: 0, saturation: 1.0, contrast: 1.03, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.249), (0.5, 0.5), (0.75, 0.745), (1, 0.975)],
            grain: 0, halation: 0.025, cameraID: "nokia808", cameraName: "诺基亚 808",
            cameraIntro: "大底 PureView 的浓郁直出：墨绿深沉、天空深蔚、红正而深，灰的真灰彩的真彩。",
            cameraTags: ["大底", "浓郁", "墨绿"], cubeName: "Nokia808Natural", defaultStrength: 0.88, vignette: 0, highlightShoulder: 1.1, shadowChroma: 0.3, skinProtect: 0.4, separation: 0.38),
        // 哈苏 X2D「净」：HNCS 中性干净、肤色克制（refs/hasselblad-x2d）
        FilmStock(
            id: "x2d-hncs", name: "HNCS 自然", note: "哈苏 X2D · 中性干净 · 肤色准",
            temperatureShift: 0, tintShift: 0, saturation: 0.99, contrast: 0.99, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.498), (0.75, 0.73), (1, 0.95)],
            grain: 0, halation: 0.02, cameraID: "hasselbladx2d", cameraName: "哈苏 X2D",
            cameraIntro: "中画幅自然色彩：中性极干净、肤色不黄不红、高光滚降柔和、暗部有层次。",
            cameraTags: ["中画幅", "自然", "人像"], cubeName: "HasselbladX2DHNCS", defaultStrength: 0.78, vignette: 0, highlightShoulder: 1.7, skinProtect: 0.85),
        FilmStock(
            id: "x2d-portrait", name: "人像柔和", note: "哈苏 X2D · 人像柔和 · 肤色优先",
            temperatureShift: 0, tintShift: 0, saturation: 0.99, contrast: 0.98, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.498), (0.75, 0.725), (1, 0.945)],
            grain: 0, halation: 0.04, cameraID: "hasselbladx2d", cameraName: "哈苏 X2D",
            cameraIntro: "中画幅自然色彩：中性极干净、肤色不黄不红、高光滚降柔和、暗部有层次。",
            cameraTags: ["中画幅", "自然", "人像"], softness: 0.12,
            cubeName: "HasselbladX2DPortrait", defaultStrength: 0.80, vignette: 0, highlightShoulder: 1.6, skinProtect: 0.95),
        // iPhone 5s「暖旧」：暖黄绿、橙红、青蓝、黑位抬起（refs/iphone5s）
        FilmStock(
            id: "iphone5s-vintage", name: "古早微暖", note: "iPhone 5s · 微暖泛旧 · 光晕噪点",
            temperatureShift: 0, tintShift: 0, saturation: 0.96, contrast: 1.03, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.255), (0.5, 0.5), (0.75, 0.73), (1, 0.95)],
            grain: 0.30, halation: 0.55, cameraID: "iphone5s", cameraName: "iPhone 5s",
            cameraIntro: "早期手机的暖、旧、柔：黄绿发灰、红偏橙、天空青蓝，高光带暖晕、暗部发灰带噪。",
            cameraTags: ["古早", "暖黄", "快照"], softness: 0.3,
            cubeName: "IPhone5sVintage", defaultStrength: 0.88, vignette: 0.12, highlightShoulder: 1.5, skinProtect: 0.45, warmMidHigh: 0.7, redYellowCap: 0.3),
        FilmStock(
            id: "iphone5s-clear", name: "清透日常", note: "iPhone 5s · 清透日常 · 微暖",
            temperatureShift: 0, tintShift: 0, saturation: 0.97, contrast: 1.02, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.252), (0.5, 0.5), (0.75, 0.735), (1, 0.955)],
            grain: 0.20, halation: 0.3, cameraID: "iphone5s", cameraName: "iPhone 5s",
            cameraIntro: "早期手机的暖、旧、柔：黄绿发灰、红偏橙、天空青蓝，高光带暖晕、暗部发灰带噪。",
            cameraTags: ["古早", "暖黄", "快照"], softness: 0.15,
            cubeName: "IPhone5sClear", defaultStrength: 0.84, vignette: 0, highlightShoulder: 1.4, skinProtect: 0.4, warmMidHigh: 0.45),
        // 理光 GR：同一相机，正片浓 / 负片淡（真 .cube LUT）
        FilmStock(
            id: "ricoh-positive", name: "正片", note: "理光 GR · 正片浓郁",
            temperatureShift: 0, tintShift: 0, saturation: 1.03, contrast: 1.03, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.245), (0.5, 0.5), (0.75, 0.745), (1, 0.975)],
            grain: 0.38, halation: 0.04, cameraID: "ricohgr", cameraName: "理光 GR",
            cameraIntro: "街头正片浓、负片淡：正片沉稳浓郁，负片褪色安静。",
            cameraTags: ["街头", "正片", "负片"], cubeName: "RicohGRPositive", defaultStrength: 0.92, vignette: 0.14, highlightShoulder: 0.9, skinProtect: 0.35, separation: 0.25, midContrast: 0.55),
        FilmStock(
            id: "ricoh-negative", name: "负片", note: "理光 GR · 负片褪色 · 安静日常",
            temperatureShift: 0, tintShift: 0, saturation: 1.01, contrast: 1.04, brightness: 0,
            matrix: nil, toneCurve: [(0, 0.01), (0.25, 0.27), (0.5, 0.505), (0.75, 0.745), (1, 0.97)],
            grain: 0.48, halation: 0.05, cameraID: "ricohgr", cameraName: "理光 GR",
            cameraIntro: "街头正片浓、负片淡：正片沉稳浓郁，负片褪色安静。",
            cameraTags: ["街头", "正片", "负片"], cubeName: "RicohGRNegative", defaultStrength: 0.86, vignette: 0.12, highlightShoulder: 1.0, blackAnchor: 0.2, skinProtect: 0.5, midContrast: 0.25),
        // 富士三经典：CC / CN / NN，照原厂四宫格借鉴（refs/fujifilm）
        FilmStock(
            id: "fuji-cc", name: "CC 经典正片", note: "富士 · CC 沉稳 · 选择性去饱和",
            temperatureShift: 0, tintShift: 0, saturation: 0.94, contrast: 1.04, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.245), (0.5, 0.5), (0.75, 0.74), (1, 0.965)],
            grain: 0.34, halation: 0.03, cameraID: "fujifilm", cameraName: "富士",
            cameraIntro: "富士经典三款：CC 沉稳去饱和、CN 青绿负片、NN 暖旧柔。",
            cameraTags: ["胶片模拟", "经典", "三款"], cubeName: "FujifilmCC", defaultStrength: 0.88, vignette: 0, highlightShoulder: 1.1, skinProtect: 0.45, fogClear: 0.2),
        FilmStock(
            id: "fuji-cn", name: "CN 经典负片", note: "富士 · CN 青绿 · 暖高光",
            temperatureShift: 0, tintShift: 0, saturation: 1.0, contrast: 1.04, brightness: 0,
            matrix: nil, toneCurve: [(0, 0.008), (0.25, 0.265), (0.5, 0.505), (0.75, 0.745), (1, 0.97)],
            grain: 0.42, halation: 0.04, cameraID: "fujifilm", cameraName: "富士",
            cameraIntro: "富士经典三款：CC 沉稳去饱和、CN 青绿负片、NN 暖旧柔。",
            cameraTags: ["胶片模拟", "经典", "三款"], cubeName: "FujifilmCN", defaultStrength: 0.86, vignette: 0, highlightShoulder: 1.0, skinProtect: 0.6, warmMidHigh: 0.25, redYellowCap: 0.7, midContrast: 0.2),
        FilmStock(
            id: "fuji-nn", name: "NN 怀旧负片", note: "富士 · NN 暖旧柔 · 橄榄绿",
            temperatureShift: 0, tintShift: 0, saturation: 1.01, contrast: 0.99, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.24), (0.5, 0.498), (0.75, 0.735), (1, 0.96)],
            grain: 0.30, halation: 0.05, cameraID: "fujifilm", cameraName: "富士",
            cameraIntro: "富士经典三款：CC 沉稳去饱和、CN 青绿负片、NN 暖旧柔。",
            cameraTags: ["胶片模拟", "经典", "三款"], cubeName: "FujifilmNN", defaultStrength: 0.80, vignette: 0, highlightShoulder: 1.1, shadowChroma: 0.2, blackAnchor: 0.6, skinProtect: 0.6, warmMidHigh: 0.35, redYellowCap: 0.35, fogClear: 0.6),
        // 华为 P9 徕卡：中性微冷、红扎实、绿深沉、蓝青冷（refs/huawei-p9）
        FilmStock(
            id: "p9-leica-standard", name: "徕卡标准", note: "华为 P9 · 徕卡标准 · 中性德味",
            temperatureShift: 0, tintShift: 0, saturation: 0.99, contrast: 1.04, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.245), (0.5, 0.5), (0.75, 0.74), (1, 0.965)],
            grain: 0, halation: 0.02, cameraID: "huaweip9", cameraName: "华为 P9",
            cameraIntro: "徕卡双摄的德味：中性偏冷、红扎实深沉、绿沉下去、蓝青冷静，暗部深、高光有滚降。",
            cameraTags: ["徕卡", "德味", "街头"], cubeName: "HuaweiP9LeicaStandard", defaultStrength: 0.84, vignette: 0, highlightShoulder: 1.1, skinProtect: 0.55, separation: 0.45),
        FilmStock(
            id: "p9-leica-vivid", name: "徕卡鲜艳", note: "华为 P9 · 徕卡鲜艳 · 浓郁对比",
            temperatureShift: 0, tintShift: 0, saturation: 1.03, contrast: 1.04, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.245), (0.5, 0.5), (0.75, 0.745), (1, 0.97)],
            grain: 0, halation: 0.03, cameraID: "huaweip9", cameraName: "华为 P9",
            cameraIntro: "徕卡双摄的德味：中性偏冷、红扎实深沉、绿沉下去、蓝青冷静，暗部深、高光有滚降。",
            cameraTags: ["徕卡", "德味", "街头"], cubeName: "HuaweiP9LeicaVivid", defaultStrength: 0.90, vignette: 0, highlightShoulder: 1.0, skinProtect: 0.5, separation: 0.78, midContrast: 0.2),
    ]

    /// 用户导入的 .cube LUT 包装成一个风格（存 Documents/LUTs）
    static func importedLUT(name: String) -> FilmStock {
        FilmStock(
            id: "imported-\(name)", name: name, note: "导入 LUT · \(name)",
            temperatureShift: 0, tintShift: 0, saturation: 1, contrast: 1, brightness: 0,
            matrix: nil, toneCurve: [(0, 0), (0.25, 0.25), (0.5, 0.5), (0.75, 0.75), (1, 1)],
            grain: 0, halation: 0.03, cameraID: "custom", cameraName: "导入 LUT",
            cameraIntro: "你导入的 .cube LUT，强度可调。",
            cameraTags: ["导入", "LUT"], cubeName: name, defaultStrength: 0.85)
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
    var grain: Double = 0          // 颗粒量 0...1：0=关；切风格写入机型默认，滑杆可改可关
    var grainSize: Double = 0.5    // 颗粒大小 0...1（与强度分开调）
    var halation: Double = 0.12     // 高光红晕 0...1
    var vignette: Double = 0       // 暗角 0...1：0=关；切风格写入机型默认，滑杆可改可关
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
    var strength: Double = 0.85     // 模拟强度 UI 0...1，初始中档；切风格写入各款 defaultStrength 0.78-0.92（续批六十七）
    var exposure: Double = 0       // 后期曝光 EV -2...2
    var contrast: Double = 1.0     // 对比倍率 0.7...1.3
    var saturation: Double = 1.0   // 饱和倍率 0...2
    var texture: TextureStyle = .standard  // 质感当前编辑档（标准=刚拍原图；其余三项可叠加，续批七十三）
    var textureIntensity: Double = 0.35    // 当前柔肤/光晕档强度镜像 0...0.65（UI 按 0...100 显示）
    var softSkinIntensity: Double = 0      // 柔肤独立强度：与光晕/颗粒叠加保留，选标准才重置
    var glowIntensity: Double = 0          // 光晕独立强度：与柔肤/颗粒叠加保留，选标准才重置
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

extension FilmAdjustments {
    /// 质感三项是否任一生效（续批七十三叠加语义）：
    /// 柔肤/光晕看独立强度，颗粒看开关与量；旧状态只有
    /// texture+textureIntensity 时也认当前档，避免升级丢效果。
    var hasTextureEffect: Bool {
        softSkinIntensity > 0.01 || glowIntensity > 0.01
            || (grainEnabled && grain > 0.01)
            || (texture != .standard && texture != .grain
                && textureIntensity > 0.01)
    }
    /// 硬旁路归一（续批五十七）：原片/油润进管线前清掉
    /// 胶片残留（强度/颗粒/质感/调色板/对比饱和/暗角/
    /// 漏光/halation），只留锐化开关、光圈、水印与曝光
    /// 字段本身（油润 -0.3EV 在采集侧叠加，不在此动）。
    /// 旁路靠分流不靠参数归零假装，本归一是第二道保险。
    func normalizedForOriginal() -> FilmAdjustments {
        var a = self
        a.originalMode = true
        a.strength = 0; a.grain = 0; a.grainEnabled = false
        a.texture = .standard; a.textureIntensity = 0
        a.softSkinIntensity = 0; a.glowIntensity = 0
        a.contrast = 1; a.saturation = 1
        a.paletteTone = 0; a.paletteColor = 0
        a.vignette = 0; a.lightLeak = 0; a.halation = 0
        a.clarity = 0
        return a
    }
    /// 切回原生/油润时清 UI 侧胶片残留（续批五十七）：
    /// 与 normalizedForOriginal 同口径但保留 originalMode
    /// 由调用方随后写入，避免切档把旧 adj 带进新模式。
    mutating func clearFilmResidue() {
        strength = 0; grain = 0; grainEnabled = false
        texture = .standard; textureIntensity = 0.35
        softSkinIntensity = 0; glowIntensity = 0
        contrast = 1; saturation = 1; exposure = 0
        paletteTone = 0; paletteColor = 0; paletteIntensity = 100
        vignette = 0; lightLeak = 0; halation = 0.12
        clarity = 0
    }
    /// 切风格写入机型颗粒/暗角默认（续批五十八）：字段
    /// 语义是「默认是否启用+量」，干净数码机 grain=0
    /// 不启用、胶片/街拍机按表开亮度门控颗粒；暗角
    /// 独立写入 adj.vignette。写入后只认用户滑杆，
    /// adj.grain/adj.vignette 拉到 0 即关（引擎不再叠
    /// 机型权重/基准），手动开则滑杆拉起或选颗粒档。
    mutating func applyStockDefaults(_ stock: FilmStock) {
        grain = stock.grain
        grainEnabled = stock.grain > 0.001
        grainSize = 0.3 + 0.5 * stock.grain
        vignette = stock.vignette
    }
    /// 入口数值收敛（续批五十七 A/B 放大器排查）：非有限
    /// 值/越界滑杆在进管线前钳回合法域，防 NaN 污染整图
    /// 或强度混合公式被极端值放大出断层。
    func sanitized() -> FilmAdjustments {
        var a = self
        func clamp(_ v: Double, _ lo: Double, _ hi: Double,
                   _ fallback: Double) -> Double {
            v.isFinite ? min(max(v, lo), hi) : fallback
        }
        a.strength = clamp(a.strength, 0, 1, 0.85)
        a.grain = clamp(a.grain, 0, 1, 0)
        a.grainSize = clamp(a.grainSize, 0, 1, 0.5)
        a.halation = clamp(a.halation, 0, 1, 0.12)
        a.vignette = clamp(a.vignette, 0, 1, 0)
        a.lightLeak = clamp(a.lightLeak, 0, 1, 0)
        a.exposure = clamp(a.exposure, -2, 2, 0)
        a.contrast = clamp(a.contrast, 0.7, 1.3, 1)
        a.saturation = clamp(a.saturation, 0, 2, 1)
        a.textureIntensity = clamp(a.textureIntensity, 0, 0.65, 0.35)
        a.softSkinIntensity = clamp(a.softSkinIntensity, 0, 0.65, 0)
        a.glowIntensity = clamp(a.glowIntensity, 0, 0.65, 0)
        a.clarity = clamp(a.clarity, -1, 1, 0)
        a.aperture = clamp(a.aperture, 1.4, 16, 16)
        a.paletteTone = clamp(a.paletteTone, -100, 100, 0)
        a.paletteColor = clamp(a.paletteColor, -100, 100, 0)
        a.paletteIntensity = clamp(a.paletteIntensity, 0, 100, 100)
        return a
    }
}
