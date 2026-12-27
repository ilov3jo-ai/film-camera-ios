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

