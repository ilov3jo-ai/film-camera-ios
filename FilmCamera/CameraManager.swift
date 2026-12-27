import AVFoundation
import CoreImage
import ImageIO
import CoreLocation
import Photos
import UIKit
import AudioToolbox
import VideoToolbox

/// 像素档位：默认 24MP（清晰与速度平衡），可切 12MP（快）/ 48MP（满血）
enum PhotoResolution: Int, CaseIterable, Identifiable {
    case mp12 = 12, mp24 = 24, mp48 = 48
    var id: Int { rawValue }
    var label: String { "\(rawValue)MP" }
    /// 目标像素数（用于在 format 的 supportedMaxPhotoDimensions 里匹配最接近的尺寸）
    var targetPixels: Double { Double(rawValue) * 1_000_000 }
}

/// 防抖等级：关闭 / 一级 / 二级 / 三级，默认二级。
/// 照片 Live 映射：off / cinematic / cinematicExtended /
/// cinematicExtendedEnhanced（Live 片段短，强防抖才看得出）。
/// 视频映射整体减弱一档（Fu 2026-12-27：视频三级区别不明显、
/// 整体太强）：off / standard / cinematic / cinematicExtended，
/// 相邻档物理差距拉开；不支持的镜头/格式系统自动降级并 toast。
/// 三条连接（预览/照片 Live/视频 movie）统一应用所选等级。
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
    /// 视频连接映射（整体减弱一档，三级差距拉开）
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
    /// 视频实际档位反查（与 videoMode 对应）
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
    case hd30 = "1080P 30", hd60 = "1080P 60", uhd30 = "4K 30", uhd60 = "4K 60"
    var id: String { rawValue }
    var label: String { rawValue }
    var width: Int32 { self == .uhd30 || self == .uhd60 ? 3840 : 1920 }
    var height: Int32 { self == .uhd30 || self == .uhd60 ? 2160 : 1080 }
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
    /// 系统深度图（光圈 <7.9 且深度交付成功时）：已转 disparity
    /// （1/米，近大远小）并与 orientedImage 同方向（EXIF/镜像已应用），
    /// 尺寸为系统深度分辨率（远小于成片），FilmProcessor 按 extent
    /// 对齐缩放。保存/编辑路径需把它传给
    /// FilmProcessor.process(..., depth: capture.depthImage)，
    /// 否则成片光圈虚化仍走人像分割/径向回退。
    var depthImage: CIImage? = nil
    /// 系统人像抠图（与 orientedImage 同方向）：深度虚化后把主体
    /// 原样贴回，避免主体边缘一坨。
    var portraitMatteImage: CIImage? = nil
    /// 头发/眼镜语义抠图（深度模式交付时）：喂 CIDepthBlurEffect
    /// 做发丝/镜框边缘分离，缺失为 nil 不影响深度虚化。
    var hairMatteImage: CIImage? = nil
    var glassesMatteImage: CIImage? = nil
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
    /// 光圈虚化焦点平面/焦点框据此，不再默认画面中心。
    var focusPoint: CGPoint? = nil
    /// 成片标注（如「油润 2.0 · 多帧合成」），相册信息/EXIF 用
    var captureLabel: String? = nil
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

/// 相机核心：AVCaptureSession + 实时帧回调（胶片预览）+ 像素可切换/HDR/Live/RAW 拍照。
final class CameraManager: NSObject, ObservableObject {
    @Published var isRunning = false
    @Published var position: AVCaptureDevice.Position = .back
    @Published var flashMode: AVCaptureDevice.FlashMode = .off
    /// 显示变焦倍率（.5 = 超广角，1/2/5 = 主摄变焦），UI 胶囊选中态据此
    @Published var zoom: CGFloat = 1.0
    @Published var exposureBias: Float = 0
    @Published var livePhotoEnabled = true
    /// Live 在最终配置（format+maxPhotoDimensions+防抖+输出集合）下
    /// 实测是否真支持；UI 提示以此为准，不假装支持
    @Published var livePhotoSupported = false
    /// 系统深度在最终配置下实测是否真支持（光圈 <7.9 时才尝试开启）
    @Published var depthSupported = false
    /// 当前模拟光圈 f 值（ContentView 需把 adj.aperture 同步进来，
    /// 见 setAperture）：<7.9 时优先选支持深度的 device/format
    @Published var aperture: Double = 8.0
    /// 防抖等级（默认一级），切换不中断预览；预览/照片/视频三条连接都生效
    @Published var stabilization: LiveStabilizationLevel = .level2
    /// 实际生效防抖（封顶/连接不支持时低于偏好档）：顶栏图标
    /// 显示这个，不拿偏好档冒充实际档。
    @Published var actualStabilization: LiveStabilizationLevel = .off
    /// 预览帧宽高比（竖屏 <1）：点按对焦把取景框坐标换算到
    /// 成片坐标时扣除 aspect-fill 裁切，点哪对哪。
    @Published var previewAspect: CGFloat = 0.75
    /// 当前像素档位（默认 24MP，不默认满血 48MP 以免卡顿/占空间）
    @Published var resolution: PhotoResolution = .mp24
    @Published var isSwitchingResolution = false
    /// 当前摄像头最高可达像素（前置通常 12MP，UI 据此置灰不可用档位）
    @Published var availableMaxMP: Double = 48
    @Published var rawEnabled = false
    @Published var rawSupported = false
    /// HDR（质量优先/Smart HDR）开关，默认开，顶栏月亮图标切换
    @Published var hdrEnabled = true
    /// 后置是否有超广角镜头（变焦胶囊据此显示 .5）
    @Published var hasUltraWide = false
    /// 当前是否在用超广角镜头（.5）
    @Published var isUltraWideActive = false
    /// 当前拍摄画幅（宽/高），UI 顶栏画幅图标设置，拍后编辑页据此裁切
    var captureAspect: CGFloat? = 3.0 / 4.0
    /// 前置横图模拟（iPhone 17 前置方形传感器式）：开启且前置时，
    /// 竖握取景/成片中心裁 4:3 横构图（内容保持正向，靠裁切不用旋转造假）；
    /// 关闭恢复 captureAspect 画幅。UI 只需调 setFrontLandscapeSim。
    @Published var frontLandscapeSim = false
    /// 前置视野：true=扩大（广角全幅，约 12MP），false=收窄
    /// （中心裁切放大，约 7MP，仿原生双箭头）。默认扩大。
    @Published var frontWide = true
    /// 镜像前置（设置页）：开=预览与成片都镜像（自拍所见即所得），关=真实方向
    var mirrorFront = true
    /// 快门声音（设置页）
    var shutterSound = true
    @Published var isCapturing = false
    /// 油润 2.0 多帧合成（ContentView 互斥管理后同步进来）
    @Published var oily2Enabled = false
    @Published var multiFrameProgress: String?
    @Published var maxPhotoSizeText = "—"
    @Published var lastCaptureInfo = ""
    @Published var errorMessage: String?
    /// 视频模式（原始相机录制，不套胶片/颗粒）；录制状态与时长
    @Published var isVideoMode = false
    @Published var isRecording = false
    @Published var recordingSeconds = 0
    @Published var videoFormat: VideoFormatOption = .hd30
    /// 当前视频格式是否真正以 HDR（HLG/Dolby Vision）录制，降级 SDR 时为 false
    @Published var videoHDRActive = false
    /// 原片模式/锐化开关（ContentView 需把 adj.originalMode / adj.sharpeningEnabled
    /// 同步进来，见 setOriginalMode）：决定拍照 qualityPrioritization，
    /// 原片预览也应据此直通原帧（预览管线在 ContentView）。
    var originalMode = false
    var sharpeningEnabled = false
    @Published var torchOn = false
    /// 启动状态机：首帧只渲染 UI，start() 后才碰相机硬件
    enum State: Equatable { case idle, requestingPermission, configuring, running, denied, failed(String) }
    @Published var state: State = .idle

    /// 实时帧回调（已做方向校正的 CIImage），由预览视图消费
    var onFrame: ((CIImage) -> Void)?
    /// 拍完回调：原图/RAW/Live 一并交给编辑页
    var onCapture: ((CapturedPhoto) -> Void)?
    /// 像素切换结果提示（成功/回退），UI 显示 toast
    var onResolutionMessage: ((String) -> Void)?
    /// 防抖切换/降级提示，UI 显示 toast
    var onStabilizationMessage: ((String) -> Void)?
    /// 视频录制/保存提示，UI 显示 toast
    var onVideoMessage: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "film.camera.session")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var audioInput: AVCaptureDeviceInput?
    private var recordTimer: Timer?
    private var device: AVCaptureDevice?
    private var pendingStill: (data: Data, size: CGSize, image: CIImage, metadata: [String: Any])?
    private var pendingDepthImage: CIImage?
    private var pendingGainMapImage: CIImage?
    private var pendingHDRHeadroom: Float = 0
    private var pendingCaptureHDR = true
    private var pendingPortraitMatteImage: CIImage?
    private var pendingHairMatteImage: CIImage?
    private var pendingGlassesMatteImage: CIImage?
    private var pendingRawData: Data?
    private var pendingLiveURL: URL?
    private var expectingLive = false
    private var expectingRaw = false
    private var captureTimeout: DispatchWorkItem?
    /// 当前拍摄的 uniqueID：超时/失败后迟到的回调凭此丢弃，防串到下一张
    private var currentCaptureID: Int64?
    /// 会话队列副本：避免帧/会话线程跨线程读 @Published（数据竞态）
    private var queueResolution: PhotoResolution = .mp24
    private var queueRawEnabled = false
    private var queueStabilization: LiveStabilizationLevel = .level2
    private var queueMirrorFront = true
    private var queueLiveEnabled = true
    private var queueAperture: Double = 8.0
    /// 实际生效像素档（Live/深度约束下可能低于用户偏好 queueResolution）
    private var actualPhotoTier: PhotoResolution = .mp24
    /// 为启用 Live 而对照片连接防抖的封顶（nil=不封顶）；预览连接不受影响
    private var photoStabilizationCap: LiveStabilizationLevel?
    /// 当前是否在用虚拟深度 device（LiDAR/三摄/双摄/TrueDepth）
    private var usingDepthDevice = false
    private var isReconciling = false
    private var queueVideoMode = false
    private var queueVideoFormat: VideoFormatOption = .hd30
    private var queueOriginalMode = false
    private var queueSharpeningEnabled = false
    private var queueVideoHDRActive = false
    private var queueFrontLandscapeSim = false
    /// 成片连接旋转角（会话队列副本）：随设备物理方向变，竖拍 90/横拍 0 或 180。
    /// 预览连接恒 90（UI 竖屏锁定），只有照片/视频连接跟随设备方向。
    private var queueCaptureRotationAngle: CGFloat = 90
    /// 连接层是否已做前置镜像（支持时为 true，帧/成片不再手动翻转，防双重镜像）
    private var previewMirroredByConnection = false
    private var photoMirroredByConnection = false
    private var pendingLocation: CLLocation?
    private var pendingCropAspect: CGFloat?
    /// 拍摄瞬间新鲜读到的设备方向角（平放/未知为 nil）：方向兜底只认它，
    /// 不认 queueCaptureRotationAngle 的旧值，防平放/换握后误转 90°。
    private var pendingFreshCaptureAngle: CGFloat?
    private var pendingOriginalDisplayReady = false
    private var queueOily2 = false
    private var multiFrames: [(data: Data, image: CIImage, metadata: [String: Any])] = []
    private var multiTargetCount = 0
    private var pendingCaptureLabel: String?
    private var multiInterrupted = false
    /// 最近点按对焦点（成片归一化坐标）与恢复连续对焦的计时令牌
    private var lastFocusPoint: CGPoint?
    private var focusRestoreToken = 0
    private var lastZoomApplied: CGFloat = 0
    /// 显示倍率会话队列副本（深度虚拟 device 切换时修正变焦用）
    private var queueDisplayZoom: CGFloat = 1.0
    private var lastExposureApplied: Float = .nan

    private var isConfigured = false
    /// 镜头（超广角/主摄/前后置）切换进行中，防捏合手势反复触发重配
    private var isSwitchingLens = false
    /// 当前摄像头位置的会话队列副本（帧回调里读取，避免跨线程读 @Published）
    private var currentPosition: AVCaptureDevice.Position = .back
    /// 超广角激活状态的会话队列副本（帧/变焦回调里读取，避免跨线程读 @Published）
    private var currentUltraWide = false
    /// 最近一帧（供风格抽屉生成实时缩略图），帧回调线程写、主线程读，加锁
    private let frameLock = NSLock()
    private var lastFrame: CIImage?
    private var lastPreviewAspect: CGFloat = 0
    private var loggedFirstFrameAttachments = false

    /// 取景帧快照：渲染成小图拷贝，避免长期占着像素缓冲池。
    /// 相机未运行时返回 nil，UI 走渐变占位，不崩。
    func snapshotFrame() -> CIImage? {
        frameLock.lock()
        let frame = lastFrame
        frameLock.unlock()
        guard let frame, frame.extent.width > 0, frame.extent.height > 0 else { return nil }
        var image = frame
        let maxWidth: CGFloat = 480
        if image.extent.width > maxWidth {
            let scale = maxWidth / image.extent.width
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        guard let cg = FilmProcessor.shared.context.createCGImage(
            image, from: image.extent) else { return nil }
        return CIImage(cgImage: cg)
    }

    override init() {
        super.init()
        // 关掉系统自动宽色域配置：否则 session 会按输出自动改 device 的
        // activeColorSpace，手动设的 .HLG_BT2020（视频 HDR）/ .sRGB（拍照）
        // 会被覆盖不生效。色彩空间全由 applyFormat/applyVideoFormat 显式管理。
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        BootLog.write("CameraManager init (light, no hardware access)")
        NotificationCenter.default.addObserver(
            self, selector: #selector(sessionRuntimeError(_:)),
            name: AVCaptureSession.runtimeErrorNotification, object: session)
        NotificationCenter.default.addObserver(
            self, selector: #selector(sessionInterrupted(_:)),
            name: AVCaptureSession.wasInterruptedNotification, object: session)
        // 场景大变（主体距离/构图变了）系统通知：恢复连续对焦/
        // 测光回中心，不让一次点按把对焦锁死在旧主体上没反应
        NotificationCenter.default.addObserver(
            self, selector: #selector(subjectAreaDidChange(_:)),
            name: AVCaptureDevice.subjectAreaDidChangeNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(sessionInterruptionEnded(_:)),
            name: AVCaptureSession.interruptionEndedNotification, object: session)
        // 设备物理方向感知：UI 竖屏锁定也要知道横拍，成片方向才对
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(
            self, selector: #selector(deviceOrientationChanged),
            name: UIDevice.orientationDidChangeNotification, object: nil)
        if let angle = Self.rotationAngle(for: UIDevice.current.orientation) {
            queueCaptureRotationAngle = angle
        }
    }

    /// 设备方向 -> 成片连接 rotationAngle（与旧 videoOrientation 映射等价）：
    /// 竖拍 90、倒置 270、横拍 0/180；平放/未知返回 nil 保持上次。
    /// 注意入参是 UIDeviceOrientation，其 landscapeLeft/Right 与界面方向
    /// （及 AVCaptureVideoOrientation）正好相反：设备 landscapeLeft（home
    /// 在右）= 界面 landscapeRight = 传感器原生横向 = 角度 0，映射无误。
    static func rotationAngle(for orientation: UIDeviceOrientation) -> CGFloat? {
        switch orientation {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return 0
        case .landscapeRight: return 180
        default: return nil
        }
    }

    @objc private func deviceOrientationChanged() {
        guard let angle = Self.rotationAngle(for: UIDevice.current.orientation) else { return }
        sessionQueue.async {
            guard angle != self.queueCaptureRotationAngle else { return }
            self.queueCaptureRotationAngle = angle
            BootLog.write("device orientation -> capture rotationAngle \(angle)")
            // 录制中不改方向（会毁掉正在录的视频），下次录制/拍照时生效
            guard self.isConfigured, !self.movieOutput.isRecording else { return }
            self.session.beginConfiguration()
            self.applyConnectionSettings()
            self.session.commitConfiguration()
        }
    }

    /// 统一设置三条连接的方向与镜像（会话队列调用，调用方负责 begin/commit，
    /// startRecording/capturePhoto 里单独调用时系统允许直接改连接属性）：
    /// - 预览（videoOutput）恒竖屏 90，UI 竖屏锁定不跟随横拍；视频数据
    ///   连接会物理旋转帧，预览帧拿到即正向；
    /// - 照片连接的角度只写进 EXIF orientation、像素仍是传感器横向，
    ///   成片回调里由解码器一次性应用到像素（见 didFinishProcessingPhoto），
    ///   之后保存像素已转正且无方向元数据，不会二次旋转；
    /// - 视频连接的角度写进 QuickTime track matrix，播放器按矩阵转正；
    /// - 照片/视频连接跟随设备物理方向，横拍成片就是横图；
    /// - 前置镜像只在连接层做一次（isVideoMirrored），预览帧/成片/Live/视频
    ///   全部一致；连接不支持镜像时才回退帧/成片手动翻转（见回调处标志）。
    private func applyConnectionSettings() {
        let mirror = currentPosition == .front && queueMirrorFront
        if let conn = videoOutput.connection(with: .video) {
            if conn.isVideoRotationAngleSupported(90) { conn.videoRotationAngle = 90 }
            conn.automaticallyAdjustsVideoMirroring = false
            previewMirroredByConnection = conn.isVideoMirroringSupported
            if conn.isVideoMirroringSupported { conn.isVideoMirrored = mirror }
        }
        if let conn = photoOutput.connection(with: .video) {
            if conn.isVideoRotationAngleSupported(queueCaptureRotationAngle) {
                conn.videoRotationAngle = queueCaptureRotationAngle
            }
            conn.automaticallyAdjustsVideoMirroring = false
            photoMirroredByConnection = conn.isVideoMirroringSupported
            if conn.isVideoMirroringSupported { conn.isVideoMirrored = mirror }
        }
        if let conn = movieOutput.connection(with: .video) {
            if conn.isVideoRotationAngleSupported(queueCaptureRotationAngle) {
                conn.videoRotationAngle = queueCaptureRotationAngle
            }
            conn.automaticallyAdjustsVideoMirroring = false
            if conn.isVideoMirroringSupported { conn.isVideoMirrored = mirror }
        }
    }

    /// 原片/锐化同步入口（ContentView 在 adj 变化时调用）：
    /// 拍照恒最高质量采集，油润靠后处理去锐化（见 capturePhoto）。
    func setOriginalMode(_ original: Bool, sharpeningEnabled sharpen: Bool) {
        originalMode = original
        sharpeningEnabled = sharpen
        let frontSim = frontLandscapeSim
        let oily2 = oily2Enabled
        sessionQueue.async {
            self.queueOriginalMode = original
            self.queueSharpeningEnabled = sharpen
            self.queueFrontLandscapeSim = frontSim
            self.queueOily2 = oily2
        }
    }

    /// 前置横图模拟开关：只改裁切逻辑（预览帧中心裁 4:3、成片 cropAspect=4/3），
    /// 不重配会话、不动 device format，前置画幅切换不被格式锁死；
    /// 关闭即恢复 captureAspect 当前画幅（期间 UI 改的画幅不丢失）。
    func setFrontLandscapeSim(_ enabled: Bool) {
        guard enabled != frontLandscapeSim else { return }
        frontLandscapeSim = enabled
        BootLog.write("setFrontLandscapeSim \(enabled)")
        sessionQueue.async { self.queueFrontLandscapeSim = enabled }
    }

    /// 前置扩/收视野：扩大=1× 全幅；收窄=1.31× 中心裁切
    /// （像素约 12MP -> 7MP，与原生收窄档一致）。后置不调用。
    func setFrontWide(_ wide: Bool) {
        guard wide != frontWide else { return }
        frontWide = wide
        BootLog.write("setFrontWide \(wide)")
        if position == .front { setZoom(wide ? 1.0 : 1.31) }
    }

    /// 中心裁到目标宽高比（w/h），extent 原点归一化到裁切矩形
    private static func centerCropped(_ image: CIImage, aspect: CGFloat) -> CIImage {
        let e = image.extent
        guard e.width > 0, e.height > 0, aspect > 0 else { return image }
        let current = e.width / e.height
        guard abs(current - aspect) >= 0.01 else { return image }
        let size = current > aspect
            ? CGSize(width: e.height * aspect, height: e.height)
            : CGSize(width: e.width, height: e.width / aspect)
        return image.cropped(to: CGRect(x: e.midX - size.width / 2,
                                        y: e.midY - size.height / 2,
                                        width: size.width, height: size.height))
    }

    @objc private func sessionRuntimeError(_ note: Notification) {
        let err = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
        BootLog.write("session runtime error: \(String(describing: err))")
        // 媒体服务重置类错误可自愈：先尝试重启会话，失败才报错误界面
        sessionQueue.async {
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async {
                if self.session.isRunning {
                    self.state = .running
                    self.isRunning = true
                } else {
                    self.state = .failed("相机运行时错误")
                    self.errorMessage = "相机运行时错误，请重开 App 再试"
                }
            }
        }
    }

    @objc private func sessionInterrupted(_ note: Notification) {
        BootLog.write("session interrupted: \(note.userInfo ?? [:])")
    }

    /// 来电/切后台等中断结束后自动恢复预览，不让用户手动重开
    @objc private func sessionInterruptionEnded(_ note: Notification) {
        BootLog.write("session interruption ended, restarting")
        sessionQueue.async {
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async {
                self.isRunning = self.session.isRunning
                if self.session.isRunning { self.state = .running }
            }
        }
    }

    /// 由 UI 在首帧渲染后（onAppear 延迟）调用，幂等
    func start() {
        if case .failed = state { isConfigured = false }
        guard state == .idle || state == .denied || { if case .failed = state { return true }; return false }() else {
            BootLog.write("camera.start ignored, state=\(state)"); return
        }
        LocationTracker.shared.refresh()   // 定位开关开时请求/启动定位
        // Live 默认开时也要麦克风输入（Apple: Live 含声音需音频输入）；
        // 旧逻辑只在开关 off->on 时请求，默认开从未请求、ensureAudio
        // 因未授权挂不上。授权后重配一次把音频输入挂进会话。
        if livePhotoEnabled,
           AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                BootLog.write("launch live microphone permission granted=\(granted)")
                guard granted, let self else { return }
                self.sessionQueue.async {
                    guard self.isConfigured, self.queueLiveEnabled,
                          !self.queueVideoMode else { return }
                    self.reconcilePhotoFeatures(reason: "launchLiveMicGranted",
                                                 notify: false, forceSearch: true)
                }
            }
        }
        BootLog.write("camera.start, auth=\(AVCaptureDevice.authorizationStatus(for: .video).rawValue)")
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            state = .configuring
            syncQueueCopies()
            sessionQueue.async { self.configure() }
        case .notDetermined:
            state = .requestingPermission
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                BootLog.write("camera permission granted=\(granted)")
                DispatchQueue.main.async {
                    if granted {
                        self.state = .configuring
                        self.syncQueueCopies()
                        self.sessionQueue.async { self.configure() }
                    } else {
                        self.state = .denied
                        self.errorMessage = "需要相机权限才能拍摄，请在系统设置里允许「Lumen Film」使用相机"
                    }
                }
            }
        default:
            state = .denied
            errorMessage = "相机权限未开启，请在系统设置里允许「Lumen Film」使用相机"
        }
    }

    /// 主线程把设置同步到会话队列副本（调用方在主线程）
    private func syncQueueCopies() {
        let res = resolution, raw = rawEnabled, stab = stabilization
        let mirror = mirrorFront, live = livePhotoEnabled
        let apertureValue = aperture
        let original = originalMode, sharpen = sharpeningEnabled
        let frontSim = frontLandscapeSim
        sessionQueue.async {
            self.queueResolution = res
            self.queueRawEnabled = raw
            self.queueStabilization = stab
            self.queueMirrorFront = mirror
            self.queueLiveEnabled = live
            self.queueAperture = apertureValue
            self.queueOriginalMode = original
            self.queueSharpeningEnabled = sharpen
            self.queueFrontLandscapeSim = frontSim
        }
    }

    /// 实际生效防抖（会话队列读，Fu 定版联动）：
    /// - 照片模式：Live 开防抖才生效，Live 关防抖关闭；
    /// - 视频模式：防抖恒生效（与 Live 无关），4K60 封顶二级
    ///   （视频映射减弱后二级=cinematic，与旧封顶物理档一致）。
    private var effectiveStabilization: LiveStabilizationLevel {
        if queueVideoMode {
            if queueVideoFormat == .uhd60,
               queueStabilization.rawValue > LiveStabilizationLevel.level2.rawValue {
                return .level2
            }
            return queueStabilization
        }
        return queueLiveEnabled ? queueStabilization : .off
    }

    /// Live 开关统一入口：不只翻开关。开启时在最终配置下重新探针，
    /// 不支持则自动搜真支持的 format+maxPhotoDimensions（必要时
    /// 降像素档/封顶照片防抖/降质量优先，见 reconcilePhotoFeatures），
    /// 并明确 toast 实际结果；关闭时恢复用户像素档。
    /// Live 含声音需麦克风输入（Apple 文档）：首次开启且未决定时
    /// 请求权限，拒绝则 Live 无声但仍可拍，日志明示。
    func setLivePhotoEnabled(_ enabled: Bool) {
        guard enabled != livePhotoEnabled else { return }
        livePhotoEnabled = enabled
        BootLog.write("setLivePhotoEnabled \(enabled)")
        if enabled,
           AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                BootLog.write("live microphone permission granted=\(granted)")
                guard granted, let self else { return }
                self.sessionQueue.async {
                    guard self.isConfigured, self.queueLiveEnabled else { return }
                    self.reconcilePhotoFeatures(reason: "liveMicGranted",
                                                 notify: false, forceSearch: true)
                }
            }
        }
        sessionQueue.async {
            self.queueLiveEnabled = enabled
            guard self.isConfigured else { return }
            self.reconcilePhotoFeatures(reason: "setLivePhotoEnabled",
                                         notify: true, forceSearch: true)
        }
    }

    /// 光圈同步入口（ContentView 在 adj.aperture 变化时调用，
    /// 并在相机启动同步处补一次初值）：跨过 7.9 阈值才重配——
    /// <7.9 优先切支持深度的 device/format 并开启深度交付，
    /// >=7.9 切回普通镜头恢复像素档/Live。阈值内滑动只更新数值，
    /// 不反复重配会话。
    func setOily2Enabled(_ enabled: Bool) {
        oily2Enabled = enabled
        BootLog.write("setOily2Enabled \(enabled)")
        sessionQueue.async { self.queueOily2 = enabled }
    }

    func setAperture(_ value: Double) {
        let clamped = min(max(value, 1.4), 16)
        let crossed = (clamped < 7.9) != (aperture < 7.9)
        aperture = clamped
        if crossed { BootLog.write("setAperture \(clamped) crossedDepthThreshold") }
        sessionQueue.async {
            self.queueAperture = clamped
            guard crossed, self.isConfigured else { return }
            self.reconcilePhotoFeatures(reason: "setAperture",
                                         notify: true, forceSearch: true)
        }
    }

    // MARK: 配置

    private func configure() {
        guard !isConfigured else { return }
        isConfigured = true
        BootLog.write("configure begin")
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.sessionQueue.async {
                if self.multiTargetCount > 0 {
                    self.multiInterrupted = true
                    if !self.multiFrames.isEmpty, self.pendingStill == nil {
                        self.finishMultiFrame(reason: "background")
                        self.finishIfReady()
                    }
                }
            }
        }
        session.beginConfiguration()
        // Apple AVCam 官方路径：拍照 .photo、视频 .high。旧版恒
        // .inputPriority 再手动挑大视频流 format，Live/深度在
        // 三档像素下都可能被管线判不支持。
        session.sessionPreset = queueVideoMode ? .high : .photo
        guard let device = Self.bestDevice(position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            BootLog.write("configure: no camera/input")
            isConfigured = false
            DispatchQueue.main.async {
                self.state = .failed("找不到摄像头")
                self.errorMessage = "找不到摄像头"
            }
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        self.device = device
        BootLog.write("configure: input added \(device.localizedName)")
        let ultraWide = Self.device(type: .builtInUltraWideCamera, position: .back) != nil
        DispatchQueue.main.async { self.hasUltraWide = ultraWide }

        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:
                                     kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        // 预览只需小帧；让系统给 preview-sized buffer，避免
        // 全尺寸视频流与 Live/深度抢管线资源。
        // Apple 头文件硬约束：手动设 deliversPreviewSizedOutputBuffers 前
        // 必须先关 automaticallyConfiguresOutputBufferDimensions，否则真机
        // 抛 NSInvalidArgumentException 打开即闪退（模拟器无相机输入、
        // configure 提前返回，冒烟测不出来）。顺序不可换。
        videoOutput.automaticallyConfiguresOutputBufferDimensions = false
        videoOutput.deliversPreviewSizedOutputBuffers = true
        videoOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "film.camera.frames"))
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        BootLog.write("configure: outputs added")
        // 输出已挂上会话后再设 format / maxPhotoDimensions，避免未连接时设置抛异常。
        // 这里只是初始 format；Live/深度真支持与否不在此处下结论——
        // 旧逻辑在此探针、之后才设 maxPhotoQualityPrioritization/防抖，
        // 24/48MP 档探针结果会被最终配置推翻（三档都报不支持的根源之一）。
        // 最终探针与降级搜索统一在 commit 后、startRunning 前的
        // reconcilePhotoFeatures 里做（Apple 建议 Live/高分辨率在
        // startRunning 前开启，避免运行中重配打断管线）。
        Self.applyFormat(to: device, photoOutput: photoOutput, resolution: queueResolution, preferLive: queueLiveEnabled && !queueRawEnabled)
        actualPhotoTier = queueResolution
        refreshCapabilities(device: device)
        BootLog.write("configure: format applied maxPhoto=\(photoOutput.maxPhotoDimensions.width)x\(photoOutput.maxPhotoDimensions.height)")
        // HDR：iOS 17 上照片 HDR 由系统 Smart HDR + 质量优先共同决定，
        // 拍照时 photoQualityPrioritization = .quality 即开启最强 HDR/Deep Fusion。
        photoOutput.maxPhotoQualityPrioritization = .quality

        applyConnectionSettings()
        // 默认连续对焦/测光 + 场景变化监控：点按对焦后靠它
        // 恢复灵敏，旧版从未开启，点一次就锁死
        configureContinuousFocus(device)
        // 若进入视频模式时相机还没就绪，configure 时一并挂 movie 输出
        if queueVideoMode {
            if session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
            let result = applyVideoFormat(queueVideoFormat)
            applyConnectionSettings()
            if !result.hdr {
                DispatchQueue.main.async {
                    self.onVideoMessage?("当前镜头/格式不支持 HDR 视频，已用 SDR 录制")
                }
            }
        }
        // 防抖：三条连接统一应用所选等级（4K60 封顶二级）
        applyStabilization(effectiveStabilization, notify: false)
        session.commitConfiguration()
        // 最终配置（format/maxPhotoDimensions/防抖/质量优先/输出集合
        // 全部定版）下探针 Live/深度，不支持则自动降档搜索真支持配置；
        // 视频模式下 movie 输出在会话内，Live 本就 false（Apple 文档），
        // 退出视频模式时再 reconcile。
        if !queueVideoMode {
            reconcilePhotoFeatures(reason: "configure", notify: true,
                                   forceSearch: true)
        }
        updateMaxPhotoText()
        BootLog.write("configure: commit done, startRunning")
        session.startRunning()
        BootLog.write("configure: running=\(session.isRunning)")
        DispatchQueue.main.async {
            self.isRunning = self.session.isRunning
            self.state = self.session.isRunning ? .running : .failed("相机启动失败")
        }
    }

    /// 一个 (format, maxPhotoDimensions) 候选。Live/深度支持没有
    /// per-format 属性可查（isLivePhotoCaptureSupported /
    /// isDepthDataDeliverySupported 只在 AVCapturePhotoOutput 上，
    /// 反映当前会话最终配置），只能逐个激活实测。
    private struct FormatCandidate {
        var format: AVCaptureDevice.Format
        var dim: CMVideoDimensions
        var score: Double
        /// 该 format 是否带深度格式（supportedDepthDataFormats 非空；
        /// Apple 无 isDepthDataSupported 这种 per-format 布尔属性）
        var depthCapable: Bool { !format.supportedDepthDataFormats.isEmpty }
    }

    /// 按像素档位生成候选：在带可用视频流（预览/Live 需要 ≥1280×720）
    /// 的 format 里，找 supportedMaxPhotoDimensions 与目标像素最接近
    /// 的组合，按评分升序。48MP 档对应 8064×6048，24MP 对应
    /// 5712×4284 一类，12MP 对应 4032×3024。
    /// preferDepth 时深度 format 排最前（不为深度牺牲像素档：
    /// 同档内优先，跨档由 reconcile 的降档搜索决定）。
    private static func formatCandidates(
        device: AVCaptureDevice, resolution: PhotoResolution,
        preferDepth: Bool = false) -> [FormatCandidate] {
        let candidates = device.formats.filter { format in
            let video = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return !format.videoSupportedFrameRateRanges.isEmpty
                && video.width >= 1280 && video.height >= 720
                && !format.supportedMaxPhotoDimensions.isEmpty
        }
        let pool = candidates.isEmpty ? device.formats : candidates
        var scored: [FormatCandidate] = []
        for format in pool {
            let video = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let maxFPS = format.videoSupportedFrameRateRanges
                .map(\.maxFrameRate).max() ?? 30
            for dim in format.supportedMaxPhotoDimensions {
                let pixels = Double(dim.width) * Double(dim.height)
                guard pixels > 0 else { continue }
                let deviation = abs(pixels - resolution.targetPixels) / resolution.targetPixels
                // 偏差 >45% 视为达不到该档位（例如前置切 48MP），不硬凑
                guard deviation <= 0.45 else { continue }
                // Live/深度只在原生拍照型 format 上可靠：4:3 视频流、
                // 最高 30fps、视频尺寸贴近 4032×3024。旧评分奖励
                // 大视频流，优先挑中 4K/高帧率 format，三档全灭。
                let aspectPenalty = video.height > 0
                    ? abs(Double(video.width) / Double(video.height) - 4.0 / 3.0) : 1
                let fpsPenalty = maxFPS <= 30.5 ? 0.0
                    : maxFPS <= 60.5 ? 0.35 : 1.2
                let videoTarget = 4032.0 * 3024.0
                let videoPixels = Double(video.width) * Double(video.height)
                let videoPenalty = min(abs(log(max(videoPixels, 1) / videoTarget)) * 0.18, 0.6)
                let score = deviation + aspectPenalty * 0.8
                    + fpsPenalty + videoPenalty
                scored.append(FormatCandidate(format: format, dim: dim, score: score))
            }
        }
        scored.sort {
            if preferDepth, $0.depthCapable != $1.depthCapable {
                return $0.depthCapable
            }
            // Live/ProRAW 只在 photo format 上可靠（WWDC21:
            // isHighestPhotoQualitySupported==true 即 photo format，
            // isHighPhotoQualitySupported 是 video format 的高画质档）。
            // 旧评分只看尺寸/fps，可能把 video format 排前面逐个白试。
            let aPhoto = $0.format.isHighestPhotoQualitySupported
            let bPhoto = $1.format.isHighestPhotoQualitySupported
            if aPhoto != bPhoto { return aPhoto }
            let aHigh = $0.format.isHighPhotoQualitySupported
            let bHigh = $1.format.isHighPhotoQualitySupported
            if aHigh != bHigh { return aHigh }
            return $0.score < $1.score
        }
        return scored
    }

    /// 激活一个候选：activeFormat + 深度 format + SDR/sRGB +
    /// maxPhotoDimensions 全部设完才返回，调用方在此之后探针
    /// isLivePhotoCaptureSupported / isDepthDataDeliverySupported
    /// 才是最终配置结论（旧逻辑探针在 maxPhotoDimensions 之前，
    /// 24/48MP 档结论会被推翻）。会话队列调用，调用方负责
    /// begin/commitConfiguration。返回是否成功。
    @discardableResult
    private static func applyCandidate(_ candidate: FormatCandidate,
                                       to device: AVCaptureDevice,
                                       photoOutput: AVCapturePhotoOutput,
                                       preferDepth: Bool) -> Bool {
        do {
            try device.lockForConfiguration()
            if device.activeFormat != candidate.format {
                device.activeFormat = candidate.format
            }
            // 深度 format：选分辨率最高的 disparity 格式（与双摄/
            // TrueDepth 默认一致，FilmProcessor 按 disparity 解读）；
            // 无 disparity 时退而选任意深度格式，采集时再转 disparity。
            // 不需要深度时清掉，避免管线为深度预留资源影响 Live。
            if preferDepth {
                let depthFormats = candidate.format.supportedDepthDataFormats
                let disparity = depthFormats.filter {
                    let type = CMFormatDescriptionGetMediaSubType($0.formatDescription)
                    return type == kCVPixelFormatType_DisparityFloat16
                        || type == kCVPixelFormatType_DisparityFloat32
                }
                let chosen = (disparity.isEmpty ? depthFormats : disparity).max {
                    let a = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                    let b = CMVideoFormatDescriptionGetDimensions($1.formatDescription)
                    return Int(a.width) * Int(a.height) < Int(b.width) * Int(b.height)
                }
                device.activeDepthDataFormat = chosen
            } else if device.activeDepthDataFormat != nil {
                device.activeDepthDataFormat = nil
            }
            // 预览与成片一致：强制 SDR + sRGB 视频帧。
            // 默认 automaticallyAdjustsVideoHDREnabled=true，夜间系统会自动开
            // 视频 HDR，帧是 HLG/线性编码；CIImage 按 sRGB gamma 解码会二次
            // 解码 → 暗部压死、高光溢出、红色过饱和（真机预览严重过曝发红，
            // 而照片走 Smart HDR 成片正常）。关掉视频 HDR 并锁定 sRGB 后，
            // 预览帧与成片（renderJPEG 输出 DeviceRGB）同一色彩编码。
            // 照片 HDR 不受影响：仍由 photoQualityPrioritization=.quality 决定。
            // 深度变焦范围可能是离散的（如 [2...2, 4...4]），
            // 范围外设 zoom 抛异常（Apple 文档）：开启深度前
            // 把当前 zoom 吸附到最近的深度支持范围
            // supportedVideoZoomRangesForDepthDataDelivery iOS 17.2+
            // （Apple 文档），部署目标 17.0 必须可用性判断；
            // 17.0/17.1 无此查询，跳过吸附（深度 zoom 范围外
            // 风险由系统默认 zoom 承担，不猜接口）
            if preferDepth, #available(iOS 17.2, *) {
                let ranges = candidate.format
                    .supportedVideoZoomRangesForDepthDataDelivery
                if !ranges.isEmpty,
                   !ranges.contains(where: { $0.contains(device.videoZoomFactor) }) {
                    let bounds = ranges.flatMap { [$0.lowerBound, $0.upperBound] }
                    if let nearest = bounds.min(by: {
                        abs($0 - device.videoZoomFactor)
                            < abs($1 - device.videoZoomFactor)
                    }) {
                        BootLog.write("applyCandidate depth zoom snap \(device.videoZoomFactor) -> \(nearest) ranges=\(ranges)")
                        device.videoZoomFactor = nearest
                    }
                }
            }
            device.automaticallyAdjustsVideoHDREnabled = false
            if candidate.format.isVideoHDRSupported {
                device.isVideoHDREnabled = false
            }
            if candidate.format.supportedColorSpaces.contains(.sRGB) {
                device.activeColorSpace = .sRGB
            }
            device.unlockForConfiguration()
        } catch {
            BootLog.write("applyCandidate lock failed: \(error)")
            return false
        }
        // 必须在探针之前设：maxPhotoDimensions 本身就可能翻转
        // isLivePhotoCaptureSupported（24/48MP 档尤其）
        photoOutput.maxPhotoDimensions = candidate.dim
        return true
    }

    /// 按像素档位选 format 并激活（不做 Live/深度降档搜索，
    /// 那是 reconcilePhotoFeatures 的职责；这里只保证探针在
    /// maxPhotoDimensions 之后）。返回实际生效尺寸，nil 表示
    /// 该设备达不到（调用方负责回退）。
    @discardableResult
    private static func applyFormat(to device: AVCaptureDevice,
                                    photoOutput: AVCapturePhotoOutput,
                                    resolution: PhotoResolution,
                                    preferLive: Bool = true,
                                    preferDepth: Bool = false) -> CMVideoDimensions? {
        let scored = formatCandidates(device: device, resolution: resolution,
                                      preferDepth: preferDepth)
        guard let fallback = scored.first else { return nil }
        var best = fallback
        if preferLive || preferDepth {
            var tried = 0
            for candidate in scored {
                guard tried < 12 else { break }
                tried += 1
                guard applyCandidate(candidate, to: device,
                                     photoOutput: photoOutput,
                                     preferDepth: preferDepth) else { continue }
                let liveOK = !preferLive || photoOutput.isLivePhotoCaptureSupported
                let depthOK = !preferDepth || photoOutput.isDepthDataDeliverySupported
                BootLog.write("applyFormat probe dim=\(candidate.dim.width)x\(candidate.dim.height) liveSupported=\(photoOutput.isLivePhotoCaptureSupported) depthSupported=\(photoOutput.isDepthDataDeliverySupported)")
                if liveOK && depthOK { best = candidate; break }
            }
            BootLog.write("applyFormat probe tried=\(tried) liveSupported=\(photoOutput.isLivePhotoCaptureSupported) depthSupported=\(photoOutput.isDepthDataDeliverySupported)")
        }
        guard applyCandidate(best, to: device, photoOutput: photoOutput,
                             preferDepth: preferDepth) else { return nil }
        BootLog.write("applyFormat colorSpace=\(device.activeColorSpace.rawValue) videoHDR=\(device.isVideoHDREnabled) maxPhoto=\(best.dim.width)x\(best.dim.height)")
        return best.dim
    }

    // MARK: Live / 深度最终配置重配

    /// 支持深度的虚拟 device（Apple 文档：深度必须选虚拟 device，
    /// 选普通广角不开启深度）。后置优先 LiDAR（广角视野不变、
    /// 变焦语义不变、绝对深度），其次双摄（1×=广角），再三摄/
    /// 双广角（1×=超广角，切换时按 switchOver 修正变焦）；
    /// 前置 TrueDepth。iOS 17 部署目标下这些类型均可用
    /// （LiDAR 类型 iOS 15.4+）。
    private static func depthDevice(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInLiDARDepthCamera, .builtInDualCamera,
               .builtInTripleCamera, .builtInDualWideCamera]
            : [.builtInTrueDepthCamera]
        for type in types {
            if let device = device(type: type, position: position),
               device.formats.contains(where: { !$0.supportedDepthDataFormats.isEmpty }) {
                return device
            }
        }
        return nil
    }

    private static func deviceHasDepthFormats(_ device: AVCaptureDevice) -> Bool {
        device.formats.contains { !$0.supportedDepthDataFormats.isEmpty }
    }

    /// 虚拟 device 里广角（1× 显示倍率）对应的 videoZoomFactor：
    /// 双广角/三摄的 1 是超广角，广角在首个 switchOver 处；
    /// LiDAR/双摄/TrueDepth 的 1 即广角。
    private static func wideZoomFactor(of device: AVCaptureDevice) -> CGFloat {
        switch device.deviceType {
        case .builtInDualWideCamera, .builtInTripleCamera:
            return device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 2
        default:
            return 1
        }
    }

    /// 在已 beginConfiguration 的事务内替换视频输入（保留音频输入，
    /// Live 声音不中断），并按显示倍率修正虚拟 device 变焦。
    private func swapVideoInput(to newDevice: AVCaptureDevice,
                                position newPosition: AVCaptureDevice.Position) -> Bool {
        guard let newInput = try? AVCaptureDeviceInput(device: newDevice) else {
            return false
        }
        let oldVideoInputs = session.inputs.filter {
            $0.ports.contains { $0.mediaType == .video }
        }
        for input in oldVideoInputs { session.removeInput(input) }
        guard session.canAddInput(newInput) else {
            for input in oldVideoInputs where session.canAddInput(input) {
                session.addInput(input)
            }
            BootLog.write("swapVideoInput failed, restored old input")
            return false
        }
        session.addInput(newInput)
        device = newDevice
        currentPosition = newPosition
        currentUltraWide = newDevice.deviceType == .builtInUltraWideCamera
        usingDepthDevice = false
        queueDisplayZoom = currentUltraWide ? 0.5 : 1.0
        let wideFactor = Self.wideZoomFactor(of: newDevice)
        let factor = min(max(queueDisplayZoom * wideFactor, 1),
                         min(newDevice.activeFormat.videoMaxZoomFactor, 10 * wideFactor))
        do {
            try newDevice.lockForConfiguration()
            newDevice.videoZoomFactor = factor
            newDevice.unlockForConfiguration()
        } catch {}
        lastZoomApplied = factor
        BootLog.write("swapVideoInput -> \(newDevice.deviceType.rawValue) wideFactor=\(wideFactor) zoomFactor=\(factor) displayZoom=\(queueDisplayZoom)")
        return true
    }

    /// Live 含声音需音频输入（Apple 文档）；已授权才挂，未授权
    /// 不在此弹窗（setLivePhotoEnabled 负责请求），Live 无声拍摄。
    private func ensureAudioInputForLive() {
        guard audioInput == nil else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let mic = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: mic),
              session.canAddInput(input) else {
            BootLog.write("live audio input unavailable (auth=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)), live will be silent")
            return
        }
        session.addInput(input)
        audioInput = input
        BootLog.write("live audio input added")
    }

    /// 最终配置探针：连接方向/镜像、防抖（含照片连接封顶）、
    /// 深度/Live 开关全部定版后再读 supported，并复核开启后
    /// 是否被对方翻转。两者都要时两种开启顺序都试。
    /// 会话队列、已 beginConfiguration 时调用。
    private func probeFinalConfiguration(wantLive: Bool, wantDepth: Bool,
                                         context: String) -> Bool {
        applyConnectionSettings()
        applyStabilization(effectiveStabilization, notify: false)
        // 关键：supported 反映已提交的管线。旧版在 begin/commit
        // 事务未提交时逐个探针，format/maxPhotoDimensions 还没
        // 真正生效，读到的恒是旧/未定配置。先 commit 再探针，
        // 探完重新 begin，reconcile 末尾统一 commit 配平。
        session.commitConfiguration()
        func enableAndVerify(depthFirst: Bool) -> Bool {
            // 人像抠图只在深度模式尝试开启；不支持不影响深度判定
            photoOutput.isPortraitEffectsMatteDeliveryEnabled =
                wantDepth && photoOutput.isPortraitEffectsMatteDeliverySupported
            // 语义抠图超集先在 output 层 opt-in（AVCam 同款），
            // settings 层再按次选子集；只在深度模式请求，
            // 不支持的类型不请求（请求不支持会抛异常）。
            photoOutput.enabledSemanticSegmentationMatteTypes = wantDepth
                ? photoOutput.availableSemanticSegmentationMatteTypes
                    .filter { $0 == .hair || $0 == .glasses }
                : []
            if depthFirst {
                photoOutput.isDepthDataDeliveryEnabled =
                    wantDepth && photoOutput.isDepthDataDeliverySupported
                photoOutput.isLivePhotoCaptureEnabled =
                    wantLive && photoOutput.isLivePhotoCaptureSupported
            } else {
                photoOutput.isLivePhotoCaptureEnabled =
                    wantLive && photoOutput.isLivePhotoCaptureSupported
                photoOutput.isDepthDataDeliveryEnabled =
                    wantDepth && photoOutput.isDepthDataDeliverySupported
            }
            let liveOK = !wantLive
                || (photoOutput.isLivePhotoCaptureSupported
                    && photoOutput.isLivePhotoCaptureEnabled)
            let depthOK = !wantDepth
                || (photoOutput.isDepthDataDeliverySupported
                    && photoOutput.isDepthDataDeliveryEnabled)
            BootLog.write("probe \(context) depthFirst=\(depthFirst) maxPhoto=\(photoOutput.maxPhotoDimensions.width)x\(photoOutput.maxPhotoDimensions.height) liveSupported=\(photoOutput.isLivePhotoCaptureSupported) liveEnabled=\(photoOutput.isLivePhotoCaptureEnabled) depthSupported=\(photoOutput.isDepthDataDeliverySupported) depthEnabled=\(photoOutput.isDepthDataDeliveryEnabled) quality=\(photoOutput.maxPhotoQualityPrioritization.rawValue) photoStabCap=\(String(describing: photoStabilizationCap?.label)) movieInSession=\(session.outputs.contains(movieOutput)) proRAWEnabled=\(photoOutput.isAppleProRAWEnabled)")
            return liveOK && depthOK
        }
        let ok = enableAndVerify(depthFirst: true)
            || (wantLive && wantDepth && {
                photoOutput.isLivePhotoCaptureEnabled = false
                photoOutput.isDepthDataDeliveryEnabled = false
                return enableAndVerify(depthFirst: false)
            }())
        session.beginConfiguration()
        return ok
    }

    /// Live/深度统一重配（会话队列调用，自带 begin/commit，
    /// 调用方不要再包事务）：在最终配置下探针，不支持则按
    /// 像素档从高到低搜真支持的 format+maxPhotoDimensions，
    /// 每档依次尝试原防抖/原质量、照片防抖封顶关闭、质量优先
    /// 降 balanced、降 speed。深度与 Live 不能同开时保留深度
    /// （光圈是用户刚拨的显式意图）并 toast 明示 Live 暂停；
    /// 深度无解时保留 Live、虚化回退人像分割并 toast。
    /// 绝不假装支持：结果发布到 livePhotoSupported/depthSupported。
    @discardableResult
    private func reconcilePhotoFeatures(reason: String, notify: Bool,
                                        forceSearch: Bool) -> (live: Bool, depth: Bool) {
        guard isConfigured, !queueVideoMode, !isReconciling,
              let currentDevice = device else {
            return (photoOutput.isLivePhotoCaptureSupported
                        && photoOutput.isLivePhotoCaptureEnabled,
                    photoOutput.isDepthDataDeliverySupported
                        && photoOutput.isDepthDataDeliveryEnabled)
        }
        isReconciling = true
        defer { isReconciling = false }
        let wantLive = queueLiveEnabled && !queueRawEnabled
        let wantDepth = queueAperture < 7.9 && !queueRawEnabled && !currentUltraWide
        BootLog.write("reconcile begin reason=\(reason) wantLive=\(wantLive) wantDepth=\(wantDepth) aperture=\(queueAperture) resolution=\(queueResolution.label) actualTier=\(actualPhotoTier.label) raw=\(queueRawEnabled) ultraWide=\(currentUltraWide) device=\(currentDevice.deviceType.rawValue)")

        session.beginConfiguration()
        if session.sessionPreset != .photo {
            session.sessionPreset = .photo
        }
        var swappedDevice = false
        // Apple 文档硬约束：会话含 AVCaptureMovieFileOutput 时
        // isLivePhotoCaptureSupported 恒 false。拍照模式下摘掉它
        // （旧逻辑进过视频模式/配置时序都可能残留，是三档全灭
        // 的可能根源之一）；videoDataOutput 与 Live 可共存，不动。
        if wantLive, session.outputs.contains(movieOutput),
           !movieOutput.isRecording {
            session.removeOutput(movieOutput)
            BootLog.write("reconcile removed movieOutput for live")
        }
        if wantLive {
            ensureAudioInputForLive()
        } else if let audioInput, !queueVideoMode {
            // Live 关且非视频模式：摘麦克风，不亮橙点
            session.removeInput(audioInput)
            self.audioInput = nil
        }
        // ProRAW 与 Live/深度互斥（Apple 支持文档：ProRAW 不能
        // 与 Live/人像同用）：RAW 关时确保 ProRAW 输出开关关，
        // 免得残留开启翻转 supported；RAW 开时 Live/深度已让位。
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = queueRawEnabled
        }
        // 深度 device 切换：光圈 <7.9 且当前 device 无深度格式
        // 时切虚拟深度 device；光圈回到 >=7.9 切回普通镜头。
        if wantDepth, !Self.deviceHasDepthFormats(currentDevice) {
            if let depthDevice = Self.depthDevice(position: currentPosition),
               swapVideoInput(to: depthDevice, position: currentPosition) {
                usingDepthDevice = true
                swappedDevice = true
            } else {
                BootLog.write("reconcile no depth device for position=\(currentPosition.rawValue)")
            }
        } else if !wantDepth, usingDepthDevice,
                  let normal = currentUltraWide
                    ? Self.device(type: .builtInUltraWideCamera, position: .back)
                    : Self.bestDevice(position: currentPosition),
                  swapVideoInput(to: normal, position: currentPosition) {
            usingDepthDevice = false
            swappedDevice = true
        }

        // 快速路径：当前最终配置已满足且档位已是偏好档（或非强制
        // 搜索时已降档满足），只探针不重搜——拍照前兜底走这里，
        // 不给快门加延迟。
        let satisfiedNow = probeFinalConfiguration(
            wantLive: wantLive, wantDepth: wantDepth,
            context: "\(reason)/current")
        if satisfiedNow, !swappedDevice,
           !forceSearch || actualPhotoTier == queueResolution {
            session.commitConfiguration()
            // 重配/换 format 后连接档位会被系统重置，必须在
            // commit 后重申防抖——旧版只在探针事务内设，commit
            // 后实际档回落，Live 开了防抖不生效（Fu 反馈根源）
            applyStabilization(effectiveStabilization, notify: false)
            publishPhotoFeatureState()
            BootLog.write("reconcile fast-path satisfied tier=\(actualPhotoTier.label)")
            return (wantLive, wantDepth)
        }

        // 降档搜索：档位从偏好往下，每档内逐级放宽防抖/质量。
        func search(wantLive: Bool, wantDepth: Bool) -> PhotoResolution? {
            guard let searchDevice = device else { return nil }
            let tiers = PhotoResolution.allCases
                .filter { $0.rawValue <= queueResolution.rawValue }
                .sorted { $0.rawValue > $1.rawValue }
            for tier in tiers {
                let candidates = Self.formatCandidates(
                    device: searchDevice, resolution: tier,
                    preferDepth: wantDepth)
                guard !candidates.isEmpty else {
                    BootLog.write("reconcile search tier=\(tier.label) no candidates")
                    continue
                }
                for stage in 0...3 {
                    // 逐级放宽：1=防抖封顶一级(cinematic,原生Live档)
                    // 2=防抖关+balanced 3=防抖关+speed
                    photoStabilizationCap = stage == 1 ? .level1
                        : stage >= 2 ? .off : nil
                    photoOutput.maxPhotoQualityPrioritization =
                        stage >= 3 ? .speed : stage >= 2 ? .balanced : .quality
                    // 预算封顶：每候选探针都要 commit 重配管线，
                    // 无上限搜索(旧48×4阶段×多档)在启动路径会把
                    // 首帧拖到 watchdog。photo format 已排最前，
                    // 每档每阶段最多试 12 个足够命中。
                    for candidate in candidates.prefix(12) {
                        guard Self.applyCandidate(
                            candidate, to: searchDevice,
                            photoOutput: photoOutput,
                            preferDepth: wantDepth) else { continue }
                        if probeFinalConfiguration(
                            wantLive: wantLive, wantDepth: wantDepth,
                            context: "\(reason)/tier\(tier.label)/stage\(stage)") {
                            BootLog.write("reconcile search success tier=\(tier.label) stage=\(stage) dim=\(candidate.dim.width)x\(candidate.dim.height)")
                            return tier
                        }
                    }
                }
            }
            return nil
        }

        var resultLive = false
        var resultDepth = false
        var message: String?
        if let tier = search(wantLive: wantLive, wantDepth: wantDepth) {
            actualPhotoTier = tier
            resultLive = wantLive
            resultDepth = wantDepth
            if tier != queueResolution {
                message = wantDepth
                    ? "光圈深度已开启，像素自动降至 \(tier.label)（偏好 \(queueResolution.label)，光圈回 ƒ/8 恢复）"
                    : "Live 已开启，像素自动降至 \(tier.label)（偏好 \(queueResolution.label)，关 Live 恢复）"
            } else if notify, wantLive || wantDepth {
                message = wantLive && wantDepth ? "Live + 系统深度已开启"
                    : wantLive ? "Live 已开启" : "系统深度已开启"
            }
            if let cap = photoStabilizationCap, wantLive {
                message = (message ?? "Live 已开启")
                    + "；防抖已降级至\(cap.label)以启用 Live"
            }
        } else if wantLive && wantDepth {
            // 两者不能同开：保留深度，Live 暂停并明示
            if let tier = search(wantLive: false, wantDepth: true) {
                actualPhotoTier = tier
                resultDepth = true
                photoOutput.isLivePhotoCaptureEnabled = false
                message = "光圈深度与 Live 不能同开，已保留深度，Live 暂停（光圈回 ƒ/8 恢复）"
            } else if let tier = search(wantLive: true, wantDepth: false) {
                actualPhotoTier = tier
                resultLive = true
                photoOutput.isDepthDataDeliveryEnabled = false
                message = "当前镜头不支持系统深度，已保留 Live，虚化用人像分割"
            }
        }
        if !resultLive && !resultDepth && !wantLive && !wantDepth {
            // 无 Live/深度需求但搜索无候选（极端）：恢复偏好档
            if let searchDevice = device {
                Self.applyFormat(to: searchDevice, photoOutput: photoOutput,
                                 resolution: queueResolution,
                                 preferLive: false, preferDepth: false)
            }
            actualPhotoTier = queueResolution
            photoStabilizationCap = nil
            photoOutput.maxPhotoQualityPrioritization = .quality
            photoOutput.isLivePhotoCaptureEnabled = false
            photoOutput.isDepthDataDeliveryEnabled = false
            applyConnectionSettings()
            applyStabilization(effectiveStabilization, notify: false)
        }
        if !resultLive && !resultDepth && (wantLive || wantDepth) {
            // 全无解：停在偏好档最佳 format 静态拍摄，诚实提示
            if let searchDevice = device {
                Self.applyFormat(to: searchDevice, photoOutput: photoOutput,
                                 resolution: queueResolution,
                                 preferLive: false, preferDepth: false)
            }
            actualPhotoTier = queueResolution
            photoStabilizationCap = nil
            photoOutput.maxPhotoQualityPrioritization = .quality
            photoOutput.isLivePhotoCaptureEnabled = false
            photoOutput.isDepthDataDeliveryEnabled = false
            applyConnectionSettings()
            applyStabilization(effectiveStabilization, notify: false)
            message = wantDepth && !wantLive
                ? "当前镜头不支持系统深度，虚化用人像分割"
                : "当前配置不支持 Live（已尝试降至 12MP），将拍静态图"
        }
        if queueAperture < 7.9, currentUltraWide, notify {
            message = "超广角不支持系统深度，虚化用人像分割"
        }
        session.commitConfiguration()
        applyStabilization(effectiveStabilization, notify: false)
        if let device, !usingDepthDevice {
            refreshCapabilities(device: device)
        }
        updateMaxPhotoText()
        publishPhotoFeatureState()
        BootLog.write("reconcile end reason=\(reason) live=\(resultLive) depth=\(resultDepth) tier=\(actualPhotoTier.label) liveSupported=\(photoOutput.isLivePhotoCaptureSupported) depthSupported=\(photoOutput.isDepthDataDeliverySupported)")
        if notify, let message {
            DispatchQueue.main.async { self.onVideoMessage?(message) }
        }
        return (resultLive, resultDepth)
    }

    private func publishPhotoFeatureState() {
        let live = photoOutput.isLivePhotoCaptureSupported
        let depth = photoOutput.isDepthDataDeliverySupported
        DispatchQueue.main.async {
            self.livePhotoSupported = live
            self.depthSupported = depth
        }
    }

    /// 设备最高可达像素 + RAW/ProRAW 支持情况（会话队列调用，结果发布到主线程）
    private func refreshCapabilities(device: AVCaptureDevice) {
        let maxPixels = device.formats
            .flatMap { $0.supportedMaxPhotoDimensions }
            .map { Double($0.width) * Double($0.height) }
            .max() ?? 0
        let rawOK = photoOutput.isAppleProRAWSupported
            || !photoOutput.availableRawPhotoPixelFormatTypes.isEmpty
        BootLog.write("capabilities maxMP=\(maxPixels / 1_000_000) rawSupported=\(rawOK) proRAW=\(photoOutput.isAppleProRAWSupported)")
        DispatchQueue.main.async {
            self.availableMaxMP = maxPixels / 1_000_000
            self.rawSupported = rawOK
            if !rawOK { self.rawEnabled = false }
        }
    }

    /// 切换像素档位：会话队列里平滑 reconfig，预览流不中断；
    /// 失败自动回退到原档位并提示，绝不让会话停在半配置状态。
    func setResolution(_ target: PhotoResolution) {
        guard target != resolution, !isSwitchingResolution, state == .running,
              !isVideoMode else { return }
        isSwitchingResolution = true
        let previous = resolution
        BootLog.write("setResolution \(previous.label) -> \(target.label)")
        sessionQueue.async {
            guard self.device != nil else {
                DispatchQueue.main.async { self.isSwitchingResolution = false }
                return
            }
            // 偏好档先更新，reconcile 在最终配置下探针 Live/深度，
            // 该档不支持时自动降档搜索并以 actualPhotoTier 明示，
            // 不再出现「切了 24/48MP 但 Live 假支持」。
            self.queueResolution = target
            let result = self.reconcilePhotoFeatures(
                reason: "setResolution", notify: false, forceSearch: true)
            let dim = self.photoOutput.maxPhotoDimensions
            let actualTier = self.actualPhotoTier
            let capped = self.photoStabilizationCap != nil
            DispatchQueue.main.async {
                self.isSwitchingResolution = false
                self.resolution = target
                let mp = Double(dim.width) * Double(dim.height) / 1_000_000
                var text = actualTier == target
                    ? String(format: "已切换 \(target.label)（%d×%d · %.0fMP）",
                             dim.width, dim.height, mp)
                    : "偏好 \(target.label)，当前实际 \(actualTier.label)（Live/深度约束，关 Live/光圈回 ƒ/8 恢复）"
                if result.live { text += " · Live 开" }
                if result.depth { text += " · 系统深度开" }
                if capped { text += " · 照片防抖已降级保 Live" }
                self.onResolutionMessage?(text)
            }
        }
    }

    /// RAW/ProRAW 开关：设备支持才生效；开启时 Live Photo 自动让位（系统不支持同开）
    func setRawEnabled(_ enabled: Bool) {
        guard enabled != rawEnabled else { return }
        if enabled && !rawSupported {
            errorMessage = "当前摄像头/档位不支持 RAW"
            return
        }
        rawEnabled = enabled
        BootLog.write("setRawEnabled \(enabled)")
        sessionQueue.async {
            self.queueRawEnabled = enabled
            guard self.isConfigured, !self.queueVideoMode else {
                if self.photoOutput.isAppleProRAWSupported {
                    self.session.beginConfiguration()
                    self.photoOutput.isAppleProRAWEnabled = enabled
                    self.session.commitConfiguration()
                }
                return
            }
            // RAW 开：Live/深度让位并切回普通镜头恢复像素档；
            // RAW 关：按 Live/光圈意图重新探针恢复（reconcile 内
            // 同步 ProRAW 开关，不残留翻转 supported）
            self.reconcilePhotoFeatures(reason: "setRawEnabled",
                                         notify: true, forceSearch: true)
        }
    }

    /// 切换防抖等级：只改三条连接的 preferredVideoStabilizationMode，
    /// 不重配会话、不中断预览。相机未就绪时也必须写会话队列副本
    /// （旧逻辑未就绪直接 return 不写副本，configure 用旧档位=切换无效）。
    func setStabilization(_ level: LiveStabilizationLevel) {
        // 同档点选也重新应用：实际档可能被封顶/换镜头冲掉，
        // 图标要如实刷新，不能因偏好没变就跳过
        stabilization = level
        BootLog.write("setStabilization \(level.label)")
        if state != .running {
            onStabilizationMessage?("防抖\(level.label)（相机就绪后生效）")
        }
        sessionQueue.async {
            self.queueStabilization = level
            if self.isConfigured {
                self.applyStabilization(self.effectiveStabilization,
                                        notify: true, confirm: true)
                // 强防抖可能翻转 Live 支持：最终配置下复核，
                // 必要时封顶照片连接防抖保 Live（reconcile 内 toast）
                if self.queueLiveEnabled, !self.queueRawEnabled,
                   !self.queueVideoMode {
                    self.reconcilePhotoFeatures(reason: "setStabilization",
                                                 notify: true, forceSearch: true)
                }
            }
        }
    }

    /// 把防抖应用到全部三条连接：预览（videoOutput）、照片/Live
    /// （photoOutput）、视频（movieOutput，未挂会话时无连接自动跳过）。
    /// 会话队列调用。支持则用所选等级，不支持/系统实际档位更低则降级：
    /// - notify=true 时 toast 实际档位（confirm=true 时无降级也确认提示）；
    /// - 不改用户偏好档位，换镜头/格式后重新应用可能恢复；
    /// - BootLog 逐条记录每条连接的 supported/preferred/active。
    private func applyStabilization(_ level: LiveStabilizationLevel,
                                    notify: Bool, confirm: Bool = false) {
        let named: [(name: String, conn: AVCaptureConnection?)] = [
            ("preview", videoOutput.connection(with: .video)),
            ("photoLive", photoOutput.connection(with: .video)),
            ("movie", movieOutput.connection(with: .video)),
        ]
        let existing = named.compactMap { item in
            item.conn.map { (name: item.name, conn: $0) }
        }
        guard !existing.isEmpty else {
            BootLog.write("stabilization: no connections yet, level=\(level.label) deferred")
            return
        }
        for item in existing where item.conn.isVideoStabilizationSupported {
            // 照片/Live 连接可能被 reconcile 封顶（强防抖翻转
            // Live 支持时降级关闭），预览/视频连接不受影响；
            // 拍照前重申防抖也不会把封顶冲掉、Live 再次失效。
            var connLevel = level
            // 封顶同时作用预览连接：cinematicExtended 预览防抖与
            // Live 同抢管线，只封照片连接时 Live 仍可能恒不支持。
            if item.name != "movie", let cap = photoStabilizationCap,
               cap.rawValue < connLevel.rawValue {
                connLevel = cap
            }
            // 只有照片 Live 连接用强映射；预览/movie 用减弱映射。
            // 预览连接也上 cinematicExtended 会与 Live 同抢管线，
            // 探针被迫把照片防抖封顶到一级/关闭，用户感知
            // 「Live 防抖未生效」；预览减弱后照片连接可保所选档，
            // 预览裁切更少也更跟手。
            let useVideoMapping = item.name != "photoLive"
            item.conn.preferredVideoStabilizationMode =
                useVideoMapping ? connLevel.videoMode : connLevel.mode
        }
        // 实际档发布给顶栏图标：照片模式看 photoLive 连接
        // 封顶后档位，视频看 movie/预览；连接不支持=关闭
        let actualLevel: LiveStabilizationLevel = {
            let relevant = existing.filter {
                queueVideoMode ? $0.name != "photoLive"
                               : $0.name == "photoLive"
            }
            var best = LiveStabilizationLevel.off
            for item in relevant where item.conn.isVideoStabilizationSupported {
                var connLevel = level
                if item.name != "movie", let cap = photoStabilizationCap,
                   cap.rawValue < connLevel.rawValue {
                    connLevel = cap
                }
                if connLevel.rawValue > best.rawValue { best = connLevel }
            }
            return best
        }()
        DispatchQueue.main.async { self.actualStabilization = actualLevel }
        for item in existing {
            BootLog.write("stabilization conn=\(item.name) supported=\(item.conn.isVideoStabilizationSupported) preferred=\(item.conn.preferredVideoStabilizationMode.rawValue) active=\(item.conn.activeVideoStabilizationMode.rawValue) selected=\(queueStabilization.label) effective=\(level.label) videoMode=\(queueVideoMode)")
        }
        guard notify else { return }
        // 等系统把 active 档位定下来再核对，避免读到切换前的旧值误报降级
        sessionQueue.asyncAfter(deadline: .now() + 0.5) {
            // 期间又切档/换模式则以最新 effective 为准，不提示旧结果
            guard self.effectiveStabilization == level else { return }
            let supported = existing.filter { $0.conn.isVideoStabilizationSupported }
            for item in existing {
                BootLog.write("stabilization settled conn=\(item.name) supported=\(item.conn.isVideoStabilizationSupported) active=\(item.conn.activeVideoStabilizationMode.rawValue)")
            }
            // 实际档位只看成片连接：照片模式看 photoLive（预览
            // 故意减弱不算降级），视频模式看 movie/预览（减弱
            // 映射反查）；相关连接全不支持则实际关闭
            let relevant = supported.filter {
                self.queueVideoMode ? $0.name != "photoLive"
                                    : $0.name == "photoLive"
            }
            let actual = relevant
                .map { self.queueVideoMode
                    ? LiveStabilizationLevel(videoMode: $0.conn.activeVideoStabilizationMode)
                    : LiveStabilizationLevel(mode: $0.conn.activeVideoStabilizationMode) }
                .min(by: { $0.rawValue < $1.rawValue }) ?? .off
            let selected = self.queueStabilization
            let capped4K60 = self.queueVideoMode && self.queueVideoFormat == .uhd60
                && selected.rawValue > LiveStabilizationLevel.level2.rawValue
            DispatchQueue.main.async {
                if actual.rawValue < selected.rawValue {
                    BootLog.write("stabilization degraded selected=\(selected.label) actual=\(actual.label) capped4K60=\(capped4K60)")
                    self.onStabilizationMessage?(capped4K60
                        ? "4K60 防抖最高二级，已按\(actual.label)生效"
                        : "当前镜头/格式防抖最高\(actual.label)，已按\(actual.label)生效")
                } else if confirm {
                    self.onStabilizationMessage?(
                        level == .off ? "防抖已关闭" : "防抖\(level.label)")
                }
            }
        }
    }

    private static func device(type: AVCaptureDevice.DeviceType,
                               position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [type], mediaType: .video,
                                         position: position).devices.first
    }

    private static func bestDevice(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera]
            : [.builtInWideAngleCamera]
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: types, mediaType: .video, position: position)
        return discovery.devices.first { $0.deviceType == .builtInWideAngleCamera }
            ?? discovery.devices.first
    }

    private func updateMaxPhotoText() {
        let d = photoOutput.maxPhotoDimensions
        let mp = Double(d.width) * Double(d.height) / 1_000_000
        DispatchQueue.main.async {
            self.maxPhotoSizeText = String(format: "%d×%d · %.0fMP", d.width, d.height, mp)
        }
    }

    // MARK: 控制

    /// 替换会话输入镜头（前后置/超广角/主摄共用），会话队列调用。
    /// 像素档位是用户偏好：新镜头达不到时自动用可达最高档拍摄，
    /// 但不改偏好，切回主摄自动恢复（如 48MP -> 超广角 12MP -> 48MP）。
    /// 失败恢复原输入，避免会话无输入源。返回是否成功。
    @discardableResult
    private func replaceInput(with newDevice: AVCaptureDevice,
                              position newPosition: AVCaptureDevice.Position) -> Bool {
        guard let newInput = try? AVCaptureDeviceInput(device: newDevice) else { return false }
        // 只换视频输入，保留音频输入（Live 声音/视频录音不中断）
        let oldInputs = session.inputs.filter {
            $0.ports.contains { $0.mediaType == .video }
        }
        session.beginConfiguration()
        for input in oldInputs { session.removeInput(input) }
        guard session.canAddInput(newInput) else {
            for input in oldInputs where session.canAddInput(input) {
                session.addInput(input)
            }
            session.commitConfiguration()
            BootLog.write("replaceInput failed, restored old input")
            return false
        }
        session.addInput(newInput)
        device = newDevice
        currentPosition = newPosition
        if Self.applyFormat(to: newDevice, photoOutput: photoOutput,
                            resolution: queueResolution,
                            preferLive: queueLiveEnabled && !queueRawEnabled) == nil {
            for fallback in [PhotoResolution.mp24, .mp12]
            where Self.applyFormat(to: newDevice, photoOutput: photoOutput,
                                   resolution: fallback) != nil {
                let actual = fallback
                DispatchQueue.main.async {
                    self.onResolutionMessage?("当前镜头最高 \(actual.label)，切回主摄恢复 \(self.queueResolution.label)")
                }
                break
            }
        }
        refreshCapabilities(device: newDevice)
        applyConnectionSettings()
        // 视频模式换镜头后恢复视频 format（applyFormat 刚按拍照档位设过）
        if queueVideoMode {
            let result = applyVideoFormat(queueVideoFormat)
            applyConnectionSettings()
            if !result.hdr {
                DispatchQueue.main.async {
                    self.onVideoMessage?("当前镜头/格式不支持 HDR 视频，已用 SDR 录制")
                }
            }
        }
        // 新镜头重新应用防抖等级（不支持时降级提示实际档位）
        applyStabilization(effectiveStabilization, notify: true)
        session.commitConfiguration()
        // 拍照模式：新镜头最终配置下复核 Live/深度（光圈 <7.9
        // 时可能再切深度 device，超广角则深度让位并提示）
        if !queueVideoMode {
            reconcilePhotoFeatures(reason: "replaceInput",
                                     notify: true, forceSearch: true)
        }
        updateMaxPhotoText()
        return true
    }

    func setMirrorFront(_ enabled: Bool) {
        mirrorFront = enabled
        sessionQueue.async {
            self.queueMirrorFront = enabled
            guard self.isConfigured else { return }
            self.session.beginConfiguration()
            self.applyConnectionSettings()
            self.session.commitConfiguration()
        }
    }

    func switchCamera() {
        guard !isSwitchingLens, !isRecording else { return }
        isSwitchingLens = true
        sessionQueue.async {
            defer { self.isSwitchingLens = false }
            let newPosition: AVCaptureDevice.Position = self.currentPosition == .back ? .front : .back
            guard let newDevice = Self.bestDevice(position: newPosition) else { return }
            if self.replaceInput(with: newDevice, position: newPosition) {
                self.currentUltraWide = false
                self.lastZoomApplied = 0
                DispatchQueue.main.async {
                    self.position = newPosition
                    self.isUltraWideActive = false
                    self.zoom = 1.0
                }
                if newPosition == .front {
                    self.setZoom(self.frontWide ? 1.0 : 1.31)
                }
            }
        }
    }

    /// 设置当前镜头的变焦系数（1 起），zoom 发布的是显示倍率（超广角时 ×0.5）
    func setZoom(_ value: CGFloat) {
        sessionQueue.async {
            guard let device = self.device else { return }
            // 深度虚拟 device（三摄/双广角）1× 显示倍率对应
            // switchOver 变焦系数，入参按显示倍率换算
            let wideFactor = self.usingDepthDevice
                ? Self.wideZoomFactor(of: device) : 1
            let clamped = min(max(value * wideFactor, wideFactor),
                              min(device.activeFormat.videoMaxZoomFactor,
                                  10 * wideFactor))
            // 深度开启时 zoom 只能落在深度支持范围内（离散范围
            // 外设值抛异常），吸附到最近范围界
            var target = clamped
            if self.photoOutput.isDepthDataDeliveryEnabled,
               #available(iOS 17.2, *) {
                let ranges = device.activeFormat
                    .supportedVideoZoomRangesForDepthDataDelivery
                if !ranges.isEmpty,
                   !ranges.contains(where: { $0.contains(target) }) {
                    let bounds = ranges.flatMap { [$0.lowerBound, $0.upperBound] }
                    if let nearest = bounds.min(by: {
                        abs($0 - target) < abs($1 - target)
                    }) { target = nearest }
                }
            }
            if abs(target - self.lastZoomApplied) < 0.01 { return }  // 捏合高频回调合并
            self.lastZoomApplied = target
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = target
                device.unlockForConfiguration()
            } catch {}
            let display = self.currentUltraWide
                ? target * 0.5 : target / wideFactor
            self.queueDisplayZoom = display
            DispatchQueue.main.async { self.zoom = display }
        }
    }

    /// 按显示倍率变焦（变焦胶囊 .5/1×/2/5 与捏合共用，原生手感）：
    /// <.8 切超广角镜头，>=.8 切回主摄再变焦；无超广角时最低 1×。
    /// 镜头切换中丢弃重复请求，防捏合反复重配卡顿/闪退。
    func setDisplayZoom(_ target: CGFloat) {
        guard state == .running else { return }
        let clampedTarget = min(max(target, hasUltraWide && position == .back ? 0.5 : 1.0), 10)
        let wantUltraWide = clampedTarget < 0.8 && position == .back && hasUltraWide
        if wantUltraWide == isUltraWideActive {
            setZoom(isUltraWideActive ? clampedTarget / 0.5 : clampedTarget)
            return
        }
        guard !isSwitchingLens else { return }
        isSwitchingLens = true
        BootLog.write("setDisplayZoom \(clampedTarget) ultraWide=\(wantUltraWide)")
        sessionQueue.async {
            defer { self.isSwitchingLens = false }
            let newDevice = wantUltraWide
                ? Self.device(type: .builtInUltraWideCamera, position: .back)
                : Self.bestDevice(position: .back)
            guard let newDevice,
                  self.replaceInput(with: newDevice, position: .back) else { return }
            self.currentUltraWide = wantUltraWide
            self.lastZoomApplied = 0
            DispatchQueue.main.async { self.isUltraWideActive = wantUltraWide }
            // replaceInput 内 reconcile 可能已切到深度虚拟 device，
            // 变焦必须设在当前 device 上并按 wideFactor 换算，
            // 不能再写旧 newDevice（会把三摄打回超广角视野）
            guard let activeDevice = self.device else { return }
            let wideFactor = self.usingDepthDevice
                ? Self.wideZoomFactor(of: activeDevice) : 1
            let factor = wantUltraWide
                ? clampedTarget / 0.5 : clampedTarget * wideFactor
            let clamped = min(max(factor, 1.0),
                              min(activeDevice.activeFormat.videoMaxZoomFactor,
                                  10 * wideFactor))
            do {
                try activeDevice.lockForConfiguration()
                activeDevice.videoZoomFactor = clamped
                activeDevice.unlockForConfiguration()
            } catch {}
            self.lastZoomApplied = clamped
            let display = wantUltraWide
                ? clamped * 0.5 : clamped / wideFactor
            self.queueDisplayZoom = display
            DispatchQueue.main.async { self.zoom = display }
        }
    }

    func setExposureBias(_ value: Float) {
        sessionQueue.async {
            guard let device = self.device else { return }
            let clamped = min(max(value, device.minExposureTargetBias), device.maxExposureTargetBias)
            if abs(clamped - self.lastExposureApplied) < 0.01 { return }
            self.lastExposureApplied = clamped
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {}
            DispatchQueue.main.async { self.exposureBias = clamped }
        }
    }

    /// 设备默认连续对焦/测光（会话队列调用）：支持才设，
    /// 不支持的模式硬设会抛 ObjC 异常（Swift do/catch 抓不住）。
    private func configureContinuousFocus(_ device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
            device.unlockForConfiguration()
        } catch {}
    }

    /// 场景大变：恢复中心连续对焦/测光（Apple AVCam 同款），
    /// 否则点按锁定的旧焦点在新构图上一直没反应。
    @objc private func subjectAreaDidChange(_ note: Notification) {
        sessionQueue.async {
            guard let device = self.device,
                  (note.object as? AVCaptureDevice) == nil
                    || (note.object as? AVCaptureDevice) === device
            else { return }
            self.focusRestoreToken += 1
            self.lastFocusPoint = nil
            do {
                try device.lockForConfiguration()
                let center = CGPoint(x: 0.5, y: 0.5)
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = center
                }
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = center
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                device.unlockForConfiguration()
            } catch {}
            BootLog.write("subjectAreaDidChange -> continuous AF/AE center")
        }
    }

    /// 点击对焦/测光（point 为成片归一化坐标，x 右 y 下，
    /// 调用方已扣除取景 aspect-fill 裁切）。
    /// 立即单次对焦/测光到点按处，4 秒后在同一点恢复连续
    /// 对焦/测光跟随主体——旧版只设一次 .autoFocus 就锁死，
    /// 主体一动就「没反应、不灵敏」。模式/点位都先查支持再设，
    /// 前置固定焦距机型硬设会抛异常。
    func focus(at point: CGPoint) {
        let clamped = CGPoint(x: min(max(point.x, 0), 1),
                              y: min(max(point.y, 0), 1))
        // 设备坐标为横屏传感器方向（原点左上）：竖屏预览
        // (x 右, y 下) -> 设备 (y, 1-x)；前置镜像预览先翻 x，
        // 否则点左边对焦到右边。
        var px = clamped.x
        if position == .front && mirrorFront { px = 1 - px }
        let devicePoint = CGPoint(x: clamped.y, y: 1 - px)
        sessionQueue.async {
            guard let device = self.device else { return }
            self.lastFocusPoint = clamped
            self.focusRestoreToken += 1
            let token = self.focusRestoreToken
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                }
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                }
                if device.isExposureModeSupported(.autoExpose) {
                    device.exposureMode = .autoExpose
                }
                device.isSubjectAreaChangeMonitoringEnabled = true
                device.unlockForConfiguration()
            } catch {}
            BootLog.write("focus tap=\(clamped) device=\(devicePoint) front=\(self.currentPosition == .front)")
            // 4 秒后同点恢复连续：主体微动/距离变了能跟上，
            // 期间再点按则令牌失效不抢新焦点
            self.sessionQueue.asyncAfter(deadline: .now() + 4) {
                guard self.focusRestoreToken == token,
                      let device = self.device else { return }
                do {
                    try device.lockForConfiguration()
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                    device.unlockForConfiguration()
                } catch {}
            }
        }
    }

    // MARK: 拍照

    func capturePhoto() {
        guard !isCapturing, !isSwitchingResolution, !isVideoMode else { return }
        isCapturing = true
        let wantRaw = rawEnabled && rawSupported
        let wantLive = livePhotoEnabled && !wantRaw
        // Live 录音会把自播咔嚓声录进去（Fu 真机反馈）：Live
        // 开时不播快门声，环境声照常录；非 Live 照常咔嚓。
        if shutterSound && !wantLive { AudioServicesPlaySystemSound(1108) }
        let wantMulti = oily2Enabled && position == .back && !wantRaw
        let wantDepth = aperture < 7.9 && !wantRaw && !wantMulti
        let hdr = hdrEnabled, flash = flashMode
        let original = originalMode, sharpen = sharpeningEnabled
        // 拍摄瞬间方向/位置/画幅在主线程定格：横拍时画幅宽高互换
        // （3:4 横拍裁 4:3，不把横图裁成竖图），位置取最新新鲜定位
        let captureAngle = Self.rotationAngle(for: UIDevice.current.orientation)
        LocationTracker.shared.refresh()
        let captureLocation = LocationTracker.shared.latestLocation
        let isLandscape = captureAngle == 0 || captureAngle == 180
        // 前置横图模拟：竖握也裁 4:3 横构图（正向裁切），优先于画幅设置；
        // 关闭/后置恢复 captureAspect（横拍宽高互换逻辑不变）
        let aspect: CGFloat? = (frontLandscapeSim && position == .front)
            ? 4.0 / 3.0
            : captureAspect.map { isLandscape && $0 > 0 ? 1 / $0 : $0 }
        BootLog.write("capturePhoto resolution=\(resolution.label) raw=\(wantRaw) live=\(wantLive) depth=\(wantDepth) aperture=\(aperture) hdr=\(hdrEnabled) original=\(original) sharpen=\(sharpen) angle=\(String(describing: captureAngle)) zoom=\(zoom)")
        sessionQueue.async {
            guard self.session.isRunning,
                  self.photoOutput.connection(with: .video)?.isActive == true else {
                DispatchQueue.main.async {
                    self.isCapturing = false
                    self.errorMessage = "相机尚未就绪，请稍后再试"
                }
                return
            }
            if let captureAngle { self.queueCaptureRotationAngle = captureAngle }
            // 油润 2.0：帧数按光线/温度/焦段自适应，锁定
            // AE/AF/WB 连拍，合成失败退回单帧不丢照片
            self.multiFrames = []
            self.multiInterrupted = false
            self.pendingCaptureLabel = nil
            if wantMulti {
                let iso = self.device?.iso ?? 200
                var count = iso < 200 ? 8 : iso < 800 ? 12 : 16
                if self.zoom > 2.5 { count = min(count, 8) }
                switch ProcessInfo.processInfo.thermalState {
                case .serious: count = min(count, 6)
                case .critical: count = 4
                default: break
                }
                self.multiTargetCount = count
                self.lockExposureFocusWhiteBalance()
                DispatchQueue.main.async {
                    self.multiFrameProgress = "油润 2.0 合成中 0/\(count)，请保持稳定"
                }
                BootLog.write("oily2 begin frames=\(count) iso=\(iso) zoom=\(self.zoom) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
            } else {
                self.multiTargetCount = 0
            }
            self.pendingFreshCaptureAngle = captureAngle
            // 拍照前兜底重配一次：最终配置探针 Live/深度，已满足
            // 走快速路径不加延迟；被其他路径（换镜头/视频模式/
            // 防抖）冲掉时在此搜回真支持配置，不假装支持。
            let features = self.reconcilePhotoFeatures(
                reason: "capturePhoto", notify: false, forceSearch: false)
            self.applyConnectionSettings()   // 照片/Live 连接方向=拍摄瞬间设备方向
            // 拍摄前重申防抖到三条连接（照片连接尊重 Live 封顶）
            self.applyStabilization(self.effectiveStabilization, notify: false)
            self.pendingLocation = captureLocation
            self.pendingCropAspect = aspect
            // RAW/ProRAW：raw 像素格式 + 处理后 HEVC 双路输出，编辑页用 RAW 重新影调。
            // ProRAW 在 16 Pro 主摄可达 48MP；普通 Bayer RAW 系统会自行限尺寸，
            // maxPhotoDimensions 仍按当前档位传，系统取可达值，不会因此报错。
            let settings: AVCapturePhotoSettings
            var rawFormat: OSType?
            if wantRaw {
                rawFormat = self.photoOutput.availableRawPhotoPixelFormatTypes.first
            }
            if let rawFormat {
                let processed: [String: Any] = self.photoOutput.availablePhotoCodecTypes.contains(.hevc)
                    ? [AVVideoCodecKey: AVVideoCodecType.hevc] : [:]
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat,
                                                  processedFormat: processed.isEmpty ? nil : processed)
            } else if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            } else {
                settings = AVCapturePhotoSettings()
            }
            settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
            // 画质优先（Fu 2026-12-27：画质真的不行）：采集恒
            // .quality 最高多帧融合（Smart HDR/Deep Fusion），
            // 不再因无锐化/HDR 关降 balanced/speed 绕开融合——
            // 那正是油润/胶片画质差一截的根源。油润靠后处理
            // 轻去锐化（FilmProcessor），不降采集质量。HDR 开关
            // 只决定是否保留 gain map 写回，不降融合档位。
            // settings 质量不得超过 output 上限（reconcile 为保
            // Live/深度降档搜索时可能已降上限），按上限钳制。
            settings.photoQualityPrioritization =
                self.photoOutput.maxPhotoQualityPrioritization
            BootLog.write("photoQualityPrioritization=\(settings.photoQualityPrioritization.rawValue) (always max)")
            if let device = self.device, device.hasFlash,
               self.photoOutput.supportedFlashModes.contains(flash) {
                settings.flashMode = flash
            }
            self.currentCaptureID = settings.uniqueID
            self.pendingStill = nil
            self.pendingGainMapImage = nil
            self.pendingHDRHeadroom = 0
            self.pendingCaptureHDR = hdr
            self.pendingDepthImage = nil
            self.pendingPortraitMatteImage = nil
            self.pendingHairMatteImage = nil
            self.pendingGlassesMatteImage = nil
            self.pendingRawData = nil
            self.pendingLiveURL = nil
            self.expectingRaw = rawFormat != nil
            // 闪光灯与 Live 互斥（系统行为）：开闪时不期待 Live
            // 配对视频，避免等满 10 秒超时
            let flashBlocksLive = flash != .off
            self.expectingLive = !wantMulti && wantLive && features.live && !flashBlocksLive
                && self.photoOutput.isLivePhotoCaptureSupported
                && self.photoOutput.isLivePhotoCaptureEnabled
            BootLog.write("capture live want=\(wantLive) supported=\(self.photoOutput.isLivePhotoCaptureSupported) enabled=\(self.photoOutput.isLivePhotoCaptureEnabled) expecting=\(self.expectingLive) flashBlocksLive=\(flashBlocksLive)")
            if wantLive && !self.expectingLive {
                DispatchQueue.main.async {
                    self.onVideoMessage?(flashBlocksLive
                        ? "闪光灯开启，Live 暂停，已拍静态图"
                        : "当前配置不支持 Live，已拍静态图")
                }
            }
            // 系统深度：output 与 settings 两级开关都要开
            // （Apple 文档），filtered 填补空洞，深度随文件嵌入
            let depthReady = wantDepth && features.depth
                && self.photoOutput.isDepthDataDeliverySupported
                && self.photoOutput.isDepthDataDeliveryEnabled
            settings.isDepthDataDeliveryEnabled = depthReady
            settings.isDepthDataFiltered = true
            settings.embedsDepthDataInPhoto = depthReady
            settings.isPortraitEffectsMatteDeliveryEnabled = depthReady
                && self.photoOutput.isPortraitEffectsMatteDeliverySupported
                && self.photoOutput.isPortraitEffectsMatteDeliveryEnabled
            settings.enabledSemanticSegmentationMatteTypes = depthReady
                ? self.photoOutput.enabledSemanticSegmentationMatteTypes : []
            BootLog.write("capture depth want=\(wantDepth) supported=\(self.photoOutput.isDepthDataDeliverySupported) enabled=\(self.photoOutput.isDepthDataDeliveryEnabled) settingsEnabled=\(depthReady)")
            if wantDepth && !depthReady {
                DispatchQueue.main.async {
                    self.onVideoMessage?("系统深度不可用，虚化用人像分割")
                }
            }
            if self.expectingLive {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("live-\(UUID().uuidString).mov")
                settings.livePhotoMovieFileURL = url
            }
            // 兜底超时：任一路回调丢失时，用已拿到的部分完成，不让快门永久锁死
            self.captureTimeout?.cancel()
            let timeout = DispatchWorkItem { [weak self] in
                guard let self else { return }
                BootLog.write("capture timeout, finishing with partial result")
                self.expectingLive = false
                self.expectingRaw = false
                if self.multiTargetCount > 0, !self.multiFrames.isEmpty,
                   self.pendingStill == nil {
                    self.finishMultiFrame(reason: "timeout")
                }
                let hadStill = self.pendingStill != nil
                self.finishIfReady()
                if !hadStill {
                    // 无成片超时：作废本次拍摄，迟到回调凭 uniqueID 丢弃，
                    // 不让它在用户以为失败后突然弹出编辑页/串到下一张
                    self.currentCaptureID = nil
                    self.pendingDepthImage = nil
                    self.pendingPortraitMatteImage = nil
                    self.pendingHairMatteImage = nil
                    self.pendingGlassesMatteImage = nil
                    self.pendingRawData = nil
                    self.pendingLiveURL = nil
                    self.pendingLocation = nil
                    self.pendingCropAspect = nil
                    self.pendingFreshCaptureAngle = nil
                    DispatchQueue.main.async {
                        self.isCapturing = false
                        self.errorMessage = "拍照超时，请重试"
                    }
                }
            }
            self.captureTimeout = timeout
            self.sessionQueue.asyncAfter(
                deadline: .now() + (wantMulti ? 25 : 10), execute: timeout)
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    private func lockExposureFocusWhiteBalance() {
        guard let device else { return }
        do {
            try device.lockForConfiguration()
            if device.isExposureModeSupported(.locked) {
                device.exposureMode = .locked
            }
            if device.isFocusModeSupported(.locked) {
                device.focusMode = .locked
            }
            if device.isWhiteBalanceModeSupported(.locked) {
                device.whiteBalanceMode = .locked
            }
            device.unlockForConfiguration()
        } catch {}
    }

    private func unlockExposureFocusWhiteBalance() {
        guard let device else { return }
        do {
            try device.lockForConfiguration()
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            device.unlockForConfiguration()
        } catch {}
    }

    /// 多帧收尾：对齐融合，失败/运动过大退回第一帧单帧
    private func finishMultiFrame(reason: String) {
        let frames = multiFrames
        multiTargetCount = 0
        unlockExposureFocusWhiteBalance()
        guard let first = frames.first else { return }
        let merged = frames.count >= 3
            ? FilmProcessor.shared.mergeMultiFrame(frames.map(\.image))
            : nil
        if let merged {
            pendingStill = (first.data, merged.extent.size, merged,
                            first.metadata)
            pendingCaptureLabel = "油润 2.0 · 多帧合成（\(frames.count) 帧）"
            pendingOriginalDisplayReady = false
            pendingGainMapImage = nil; pendingHDRHeadroom = 0
            FilmProcessor.shared.registerHDRGainMap(
                nil, baseExtent: merged.extent, headroom: 0)
            BootLog.write("oily2 merged frames=\(frames.count) reason=\(reason)")
        } else {
            pendingStill = (first.data, first.image.extent.size,
                            first.image, first.metadata)
            pendingCaptureLabel = "油润 2.0 · 单帧退回"
            pendingGainMapImage = nil; pendingHDRHeadroom = 0
            BootLog.write("oily2 fallback single frames=\(frames.count) reason=\(reason)")
            DispatchQueue.main.async {
                self.onVideoMessage?("油润 2.0 合成未成，已存单帧")
            }
        }
        multiFrames = []
    }

    private func finishIfReady() {
        guard let still = pendingStill else { return }
        if expectingLive && pendingLiveURL == nil { return }
        if expectingRaw && pendingRawData == nil { return }
        captureTimeout?.cancel()
        currentCaptureID = nil
        let capture = CapturedPhoto(orientedImage: still.image,
                                    rawData: pendingRawData,
                                    liveURL: pendingLiveURL,
                                    size: still.size,
                                    isRAW: pendingRawData != nil,
                                    cropAspect: pendingCropAspect ?? captureAspect,
                                    location: pendingLocation,
                                    depthImage: pendingDepthImage,
                                    portraitMatteImage: pendingPortraitMatteImage,
                                    hairMatteImage: pendingHairMatteImage,
                                    glassesMatteImage: pendingGlassesMatteImage,
                                    metadata: still.metadata,
                                    hdrGainMapImage: pendingGainMapImage,
                                    hdrHeadroom: pendingHDRHeadroom,
                                    originalData: still.data,
                                    originalDataIsDisplayReady: pendingOriginalDisplayReady,
                                    focusPoint: lastFocusPoint,
                                    captureLabel: pendingCaptureLabel)
        pendingStill = nil; pendingDepthImage = nil; pendingPortraitMatteImage = nil
        pendingHairMatteImage = nil; pendingGlassesMatteImage = nil
        pendingGainMapImage = nil; pendingHDRHeadroom = 0
        pendingRawData = nil; pendingLiveURL = nil
        pendingLocation = nil; pendingCropAspect = nil
        pendingCaptureLabel = nil; multiTargetCount = 0; multiFrames = []
        pendingFreshCaptureAngle = nil
        expectingLive = false; expectingRaw = false
        DispatchQueue.main.async {
            self.isCapturing = false
            self.multiFrameProgress = nil
            self.lastCaptureInfo = String(format: "成片 %d×%d\(capture.isRAW ? " · RAW" : "")",
                                          Int(still.size.width), Int(still.size.height))
            self.onCapture?(capture)
        }
    }
}

// MARK: - 实时帧

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // 输入色彩空间按帧附件判定：拍照/视频 SDR 时 applyFormat/applyVideoFormat
        // 锁定 sRGB；视频 HDR 时帧为 HLG 编码，必须按 HLG 解码再由 CI 转 sRGB 显示，
        // 否则预览过曝发红。附件缺失时回退 sRGB（拍照路径恒 sRGB）。
        let attachments = CVBufferCopyAttachments(pixelBuffer, .shouldPropagate)
            as? [String: Any]
        let isHLG = (attachments?[kCVImageBufferTransferFunctionKey as String] as? String)
            == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        let frameColorSpace = isHLG
            ? (CGColorSpace(name: CGColorSpace.itur_2100_HLG)
               ?? FilmProcessor.sRGBSpace)
            : FilmProcessor.sRGBSpace
        var image = CIImage(cvPixelBuffer: pixelBuffer, options: [
            .colorSpace: frameColorSpace])
        if !loggedFirstFrameAttachments {
            loggedFirstFrameAttachments = true
            BootLog.write("first frame pixelFormat=\(CVPixelBufferGetPixelFormatType(pixelBuffer)) hlg=\(isHLG) attachments=\(String(describing: attachments))")
        }
        // 前置镜像已在连接层做时帧已镜像，不再手动翻（防双重镜像）；不支持时才手动
        if currentPosition == .front && queueMirrorFront && !previewMirroredByConnection {
            image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1)
                .translatedBy(x: -image.extent.width, y: 0))
        }
        // 前置横图模拟取景：中心裁 4:3 横构图，竖握所见即横图成片构图。
        // 仅拍照模式（视频 movie 不裁，避免取景与录制不一致）。
        if queueFrontLandscapeSim && currentPosition == .front && !queueVideoMode {
            image = Self.centerCropped(image, aspect: 4.0 / 3.0)
        }
        frameLock.lock()
        lastFrame = image
        frameLock.unlock()
        if image.extent.height > 0 {
            let aspect = image.extent.width / image.extent.height
            if abs(aspect - lastPreviewAspect) > 0.01 {
                lastPreviewAspect = aspect
                DispatchQueue.main.async { self.previewAspect = aspect }
            }
        }
        onFrame?(image)
    }
}

// MARK: - 拍照回调

extension CameraManager: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard photo.resolvedSettings.uniqueID == currentCaptureID else {
            BootLog.write("stale photo callback ignored")
            return
        }
        if let error {
            BootLog.write("photo error raw=\(photo.isRawPhoto): \(error)")
            if photo.isRawPhoto {
                expectingRaw = false   // RAW 失败不拖垮整张，处理后图照常进编辑页
            } else {
                expectingLive = false
                expectingRaw = false
                captureTimeout?.cancel()
                currentCaptureID = nil
                pendingStill = nil; pendingDepthImage = nil; pendingRawData = nil; pendingLiveURL = nil
                DispatchQueue.main.async {
                    self.isCapturing = false
                    self.errorMessage = "拍照失败：\(error.localizedDescription)"
                }
                return
            }
            finishIfReady()
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            if photo.isRawPhoto {
                expectingRaw = false; finishIfReady()
            } else {
                // 处理后图无数据：立即失败解锁快门，不等 10 秒超时
                expectingLive = false; expectingRaw = false
                captureTimeout?.cancel(); currentCaptureID = nil
                pendingRawData = nil; pendingLiveURL = nil
                DispatchQueue.main.async {
                    self.isCapturing = false
                    self.errorMessage = "拍照失败，请重试"
                }
            }
            return
        }
        if photo.isRawPhoto {
            pendingRawData = data
            BootLog.write("raw photo received \(data.count) bytes")
            finishIfReady()
            return
        }
        // 方向只应用一次：解码时 applyOrientationProperty 按文件自身 EXIF
        // 把像素转正（横拍/倒置/前置镜像翻转都在 EXIF 里）。旧版先普通
        // 解码再 oriented(forExifOrientation: photo.metadata) 手动转一次：
        // HEIC 的方向变换可能已在解码时生效，再手动转就是双转 90°
        // （竖拍保存后需左旋才正常）。现在像素转正后全程无方向元数据：
        // process/renderJPEG 输出不带 orientation，保存层归一化亦然。
        guard let ci = CIImage(data: data, options: [
                .applyOrientationProperty: true]) else {
            expectingLive = false; expectingRaw = false
            captureTimeout?.cancel(); currentCaptureID = nil
            pendingRawData = nil; pendingLiveURL = nil
            DispatchQueue.main.async {
                self.isCapturing = false
                self.errorMessage = "照片解码失败，请重试"
            }
            return
        }
        var oriented = ci
        let exifOrientation = (photo.metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
        // 兜底（仅 EXIF 缺失/=1 且新鲜方向为竖拍、像素却仍横向时）：
        // 说明连接角度没写进 EXIF，解码器无从转正，按拍摄瞬间方向补转
        // 一次。EXIF 有值时绝不补转（解码已应用），平放无新鲜方向时
        // 也不猜，防把本来正确的图转错。
        if (exifOrientation == nil || exifOrientation == 1),
           oriented.extent.width > oriented.extent.height,
           let fresh = pendingFreshCaptureAngle, fresh == 90 || fresh == 270 {
            oriented = oriented.oriented(forExifOrientation: fresh == 90 ? 6 : 8)
            BootLog.write("orientation fallback rotate freshAngle=\(fresh) exif=\(String(describing: exifOrientation))")
        }
        BootLog.write("photo oriented exif=\(String(describing: exifOrientation)) size=\(Int(oriented.extent.width))x\(Int(oriented.extent.height)) freshAngle=\(String(describing: pendingFreshCaptureAngle)) front=\(currentPosition == .front) mirroredByConnection=\(photoMirroredByConnection)")
        let manualMirror = currentPosition == .front && queueMirrorFront
            && !photoMirroredByConnection
        // 原文件可否直通：手动镜像/方向兜底改过像素时不可
        pendingOriginalDisplayReady = !manualMirror
            && !((exifOrientation == nil || exifOrientation == 1)
                 && ci.extent.width > ci.extent.height
                 && (pendingFreshCaptureAngle == 90
                     || pendingFreshCaptureAngle == 270))
        if manualMirror {
            // 连接不支持镜像时的回退：手动翻成与预览一致的镜像自拍
            oriented = oriented.transformed(by: CGAffineTransform(scaleX: -1, y: 1)
                .translatedBy(x: -oriented.extent.width, y: 0))
        }
        // 系统深度：photo.depthData 与成片同为传感器方向，
        // 按成片实际应用的 EXIF 方向变换深度图，保证与
        // orientedImage 对齐；统一转 disparity（1/米）供
        // FilmProcessor 解读（LiDAR 绝对深度在此转换）。
        // converting 只能转 availableDepthDataTypes 内的类型
        // （Swift 中为 [OSType]，直接 contains OSType，勿包 NSNumber），
        // 否则抛异常，先查再转；不可转则丢弃深度走回退。
        pendingDepthImage = nil
        if let depthData = photo.depthData {
            var effectiveExif = exifOrientation ?? 1
            if (exifOrientation == nil || exifOrientation == 1),
               ci.extent.width > ci.extent.height,
               let fresh = pendingFreshCaptureAngle, fresh == 90 || fresh == 270 {
                effectiveExif = fresh == 90 ? 6 : 8
            }
            let disparityType = kCVPixelFormatType_DisparityFloat16
            if depthData.depthDataType == disparityType
                || depthData.availableDepthDataTypes.contains(disparityType) {
                let converted = depthData.depthDataType == disparityType
                    ? depthData
                    : depthData.converting(toDepthDataType: disparityType)
                let orientation = CGImagePropertyOrientation(
                    rawValue: UInt32(effectiveExif)) ?? .up
                let orientedDepth = converted
                    .applyingExifOrientation(orientation)
                var depthImage = CIImage(cvPixelBuffer: orientedDepth.depthDataMap)
                if manualMirror {
                    depthImage = depthImage.transformed(
                        by: CGAffineTransform(scaleX: -1, y: 1)
                            .translatedBy(x: -depthImage.extent.width, y: 0))
                }
                pendingDepthImage = depthImage
                BootLog.write("depth received type=\(depthData.depthDataType) accuracy=\(depthData.depthDataAccuracy.rawValue) size=\(Int(depthImage.extent.width))x\(Int(depthImage.extent.height)) exif=\(effectiveExif)")
            } else {
                BootLog.write("depth dropped: cannot convert type=\(depthData.depthDataType) to disparity, available=\(depthData.availableDepthDataTypes)")
            }
        } else if queueAperture < 7.9 {
            BootLog.write("depth missing in photo (aperture=\(queueAperture)), fallback to person segmentation")
        }
        pendingPortraitMatteImage = nil
        if let matte = photo.portraitEffectsMatte {
            var effectiveExif = exifOrientation ?? 1
            if (exifOrientation == nil || exifOrientation == 1),
               ci.extent.width > ci.extent.height,
               let fresh = pendingFreshCaptureAngle, fresh == 90 || fresh == 270 {
                effectiveExif = fresh == 90 ? 6 : 8
            }
            let orientation = CGImagePropertyOrientation(
                rawValue: UInt32(effectiveExif)) ?? .up
            var matteImage = CIImage(
                cvPixelBuffer: matte.applyingExifOrientation(orientation).mattingImage)
            if manualMirror {
                matteImage = matteImage.transformed(
                    by: CGAffineTransform(scaleX: -1, y: 1)
                        .translatedBy(x: -matteImage.extent.width, y: 0))
            }
            pendingPortraitMatteImage = matteImage
            BootLog.write("portrait matte received size=\(Int(matteImage.extent.width))x\(Int(matteImage.extent.height))")
        }
        // 头发/眼镜语义抠图：与 portrait matte 同方向变换，
        // 供 CIDepthBlurEffect 边缘分离；无人物时系统不交付。
        pendingHairMatteImage = nil
        pendingGlassesMatteImage = nil
        for (type, isHair) in [(AVSemanticSegmentationMatte.MatteType.hair, true),
                               (AVSemanticSegmentationMatte.MatteType.glasses, false)] {
            guard let semantic = photo.semanticSegmentationMatte(for: type)
            else { continue }
            var effectiveExif = exifOrientation ?? 1
            if (exifOrientation == nil || exifOrientation == 1),
               ci.extent.width > ci.extent.height,
               let fresh = pendingFreshCaptureAngle, fresh == 90 || fresh == 270 {
                effectiveExif = fresh == 90 ? 6 : 8
            }
            let orientation = CGImagePropertyOrientation(
                rawValue: UInt32(effectiveExif)) ?? .up
            var matteImage = CIImage(
                cvPixelBuffer: semantic.applyingExifOrientation(orientation).mattingImage)
            if manualMirror {
                matteImage = matteImage.transformed(
                    by: CGAffineTransform(scaleX: -1, y: 1)
                        .translatedBy(x: -matteImage.extent.width, y: 0))
            }
            if isHair { pendingHairMatteImage = matteImage }
            else { pendingGlassesMatteImage = matteImage }
            BootLog.write("semantic matte \(type.rawValue) size=\(Int(matteImage.extent.width))x\(Int(matteImage.extent.height))")
        }
        BootLog.write("matte depth=\(pendingDepthImage.map { "\(Int($0.extent.width))x\(Int($0.extent.height))" } ?? "nil") portrait=\(pendingPortraitMatteImage.map { "\(Int($0.extent.width))x\(Int($0.extent.height))" } ?? "nil") hair=\(pendingHairMatteImage != nil) glasses=\(pendingGlassesMatteImage != nil) aperture=\(queueAperture)")
        // HDR gain map 提取：HEIF 默认解码只给 SDR 基底（ci），
        // 高亮信息在辅助 gain map 里，旧管线 renderJPEG 直接丢掉，
        // 故 HDR 开了屏幕也不高亮。提取后做与成片相同的方向兜底/
        // 镜像变换，保存时随 HEIF 写回（FilmProcessor.renderHEIF）。
        // Apple WWDC24 SDR+Gain 策略：几何编辑同步作用于 gain
        // map，且保存时 gain map 须带原始 properties（headroom
        // 元数据在其中）编码器才沿用原 headroom——变换后显式
        // 回填 properties，不赌变换链自动保留。
        pendingGainMapImage = nil
        pendingHDRHeadroom = 0
        if pendingCaptureHDR,
           var gain = CIImage(data: data, options: [
               .applyOrientationProperty: true,
               .auxiliaryHDRGainMap: true]),
           gain.extent.width > 0, gain.extent.height > 0 {
            let gainProperties = gain.properties
            if (exifOrientation == nil || exifOrientation == 1),
               ci.extent.width > ci.extent.height,
               let fresh = pendingFreshCaptureAngle, fresh == 90 || fresh == 270 {
                gain = gain.oriented(forExifOrientation: fresh == 90 ? 6 : 8)
            }
            if manualMirror {
                gain = gain.transformed(
                    by: CGAffineTransform(scaleX: -1, y: 1)
                        .translatedBy(x: -gain.extent.width, y: 0))
            }
            gain = gain.settingStringProperties(gainProperties)
            pendingGainMapImage = gain
            pendingHDRHeadroom = FilmProcessor.hdrHeadroom(from: data)
            BootLog.write("hdr gain map \(Int(gain.extent.width))x\(Int(gain.extent.height)) base=\(Int(oriented.extent.width))x\(Int(oriented.extent.height)) headroom=\(pendingHDRHeadroom) props=\(gainProperties.count)")
        } else {
            BootLog.write("hdr gain map absent hdrOn=\(pendingCaptureHDR)")
        }
        // 登记到 FilmProcessor：编辑保存链路不传 gain map，
        // 靠注册表把 HDR 带回；无 gain 时登记 nil 清除旧登记，
        // 防上一张的 gain map 串到这一张。
        FilmProcessor.shared.registerHDRGainMap(
            pendingGainMapImage, baseExtent: oriented.extent,
            headroom: pendingHDRHeadroom)
        if multiTargetCount > 0 {
            multiFrames.append((data, oriented, photo.metadata))
            let done = multiFrames.count
            DispatchQueue.main.async {
                self.multiFrameProgress =
                    "油润 2.0 合成中 \(done)/\(self.multiTargetCount)，请保持稳定"
            }
            if done < multiTargetCount, !multiInterrupted {
                let next = photoOutput.availablePhotoCodecTypes.contains(.hevc)
                    ? AVCapturePhotoSettings(
                        format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                    : AVCapturePhotoSettings()
                next.maxPhotoDimensions = photoOutput.maxPhotoDimensions
                next.photoQualityPrioritization =
                    photoOutput.maxPhotoQualityPrioritization
                currentCaptureID = next.uniqueID
                photoOutput.capturePhoto(with: next, delegate: self)
                return
            }
            finishMultiFrame(reason: multiInterrupted ? "interrupted" : "complete")
            finishIfReady()
            return
        }
        pendingStill = (data, oriented.extent.size, oriented, photo.metadata)
        finishIfReady()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
                     duration: CMTime, photoDisplayTime: CMTime,
                     resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        guard resolvedSettings.uniqueID == currentCaptureID else { return }
        if error == nil {
            pendingLiveURL = outputFileURL
        } else {
            expectingLive = false
        }
        finishIfReady()
    }
}

// MARK: - 视频模式（原始相机录制，不套胶片/颗粒）

extension CameraManager {
    /// 进入/退出视频模式：进时挂 movie 输出并按视频格式选 format，
    /// 退时摘掉 movie 输出并恢复拍照 format/像素。预览帧仍走 videoOutput，
    /// UI 在视频模式直通原帧（不套滤镜颗粒）。
    func setVideoMode(_ enabled: Bool) {
        guard enabled != isVideoMode, !isRecording else { return }
        isVideoMode = enabled
        if !enabled && torchOn { setTorch(false) }
        BootLog.write("setVideoMode \(enabled)")
        let format = videoFormat
        sessionQueue.async {
            self.queueVideoMode = enabled
            self.queueVideoFormat = format
            guard self.isConfigured else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = enabled ? .high : .photo
            if enabled {
                if self.session.canAddOutput(self.movieOutput) {
                    self.session.addOutput(self.movieOutput)
                }
                let result = self.applyVideoFormat(format)
                self.applyConnectionSettings()
                DispatchQueue.main.async {
                    self.onVideoMessage?(result.hdr
                        ? "视频模式 · HDR（Dolby Vision）"
                        : "当前镜头/格式不支持 HDR 视频，已用 SDR 录制")
                }
            } else {
                self.queueVideoHDRActive = false
                DispatchQueue.main.async { self.videoHDRActive = false }
                if self.session.outputs.contains(self.movieOutput) {
                    self.session.removeOutput(self.movieOutput)
                }
                // 退出视频摘掉麦克风输入，避免拍照时仍占麦克风亮橙点
                if let audioInput = self.audioInput {
                    self.session.removeInput(audioInput)
                    self.audioInput = nil
                }
                if let device = self.device {
                    Self.applyFormat(to: device, photoOutput: self.photoOutput,
                                     resolution: self.queueResolution,
                                     preferLive: self.queueLiveEnabled && !self.queueRawEnabled)
                    self.refreshCapabilities(device: device)
                }
                self.applyConnectionSettings()
            }
            // 进 4K60 封顶/不支持时 toast 实际档位
            self.applyStabilization(self.effectiveStabilization, notify: true)
            self.session.commitConfiguration()
            if enabled {
                // movie 输出在会话内，Live supported 恒 false，如实发布
                self.publishPhotoFeatureState()
                BootLog.write("video mode liveSupported=\(self.photoOutput.isLivePhotoCaptureSupported) (movieOutput in session)")
            } else {
                // 退出视频 movie 已摘，最终配置下恢复 Live/深度
                self.reconcilePhotoFeatures(reason: "exitVideoMode",
                                             notify: true, forceSearch: true)
            }
            self.updateMaxPhotoText()
        }
    }

    func setVideoFormat(_ option: VideoFormatOption) {
        guard option != videoFormat else { return }
        videoFormat = option
        BootLog.write("setVideoFormat \(option.label)")
        guard isVideoMode, !isRecording else {
            onVideoMessage?("视频格式 \(option.label)")
            return
        }
        sessionQueue.async {
            self.queueVideoFormat = option
            self.session.beginConfiguration()
            let result = self.applyVideoFormat(option)
            self.applyConnectionSettings()
            // 切 4K60 封顶/不支持时 toast 实际档位
            self.applyStabilization(self.effectiveStabilization, notify: true)
            self.session.commitConfiguration()
            DispatchQueue.main.async {
                let hdrText = result.hdr ? " · HDR" : " · SDR（当前镜头不支持 HDR）"
                self.onVideoMessage?(result.exact
                    ? "视频格式 \(option.label)\(hdrText)"
                    : "当前镜头不支持 \(option.label)，已用最接近的格式\(hdrText)")
            }
        }
    }

    /// 视频格式应用结果：尺寸是否精确匹配 + 是否真正 HDR 录制
    struct VideoFormatResult { var exact: Bool; var hdr: Bool }

    /// 按视频格式选 device format（会话队列调用，调用方已 beginConfiguration）：
    /// 尺寸/fps 逻辑不回退（精确匹配优先，其次不小于目标的最小者，4K60 照旧），
    /// 同等尺寸下优先支持 HLG 的 format 以录 Dolby Vision HDR：
    /// activeColorSpace=.HLG_BT2020 + isVideoHDREnabled，movie 输出 HEVC Main10，
    /// 系统自动写 Dolby Vision 元数据。不支持 HLG 时降级 SDR sRGB 并由调用方 toast。
    /// Apple Log 不当 HDR 用（是后期调色格式，直出灰片），只认 HLG。
    /// iOS 17 deployment target：.HLG_BT2020/isVideoHDRSupported 均 iOS 14+，无需 guard；
    /// .appleLog 为 iOS 17+ 亦可用，但本管线不选它。
    @discardableResult
    private func applyVideoFormat(_ option: VideoFormatOption) -> VideoFormatResult {
        guard let device else { return VideoFormatResult(exact: false, hdr: false) }
        var best: (format: AVCaptureDevice.Format, score: Double, hdr: Bool)?
        for format in device.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard dims.width >= option.width, dims.height >= option.height else { continue }
            let fpsOK = format.videoSupportedFrameRateRanges.contains {
                $0.maxFrameRate >= option.fps - 0.5
            }
            guard fpsOK else { continue }
            let hdrCapable = format.supportedColorSpaces.contains(.HLG_BT2020)
                && format.isVideoHDRSupported
            let excess = Double(dims.width - option.width) + Double(dims.height - option.height)
            // HDR 只作同尺寸 tiebreak（-0.5），绝不为 HDR 牺牲尺寸/fps 档位
            // 同尺寸优先支持强防抖 format；4K60 封顶二级提示逻辑不变
            let stabCapable = format.isVideoStabilizationModeSupported(.cinematicExtended)
            let score = excess
                + (dims.width == option.width && dims.height == option.height ? 0 : 10000)
                - (hdrCapable ? 0.5 : 0) - (stabCapable ? 0.25 : 0)
            if best == nil || score < best!.score { best = (format, score, hdrCapable) }
        }
        guard let best else { return VideoFormatResult(exact: false, hdr: false) }
        do {
            try device.lockForConfiguration()
            device.activeFormat = best.format
            let duration = CMTime(value: 1, timescale: Int32(option.fps))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.automaticallyAdjustsVideoHDREnabled = false
            if best.hdr {
                // 先切 HLG 色彩空间再开 HDR，避免 sRGB 下开 HDR 抛 ObjC 异常
                device.activeColorSpace = .HLG_BT2020
                device.isVideoHDREnabled = true
            } else {
                if best.format.isVideoHDRSupported { device.isVideoHDREnabled = false }
                if best.format.supportedColorSpaces.contains(.sRGB) {
                    device.activeColorSpace = .sRGB
                }
            }
            device.unlockForConfiguration()
        } catch {
            BootLog.write("applyVideoFormat lock failed: \(error)")
            return VideoFormatResult(exact: false, hdr: false)
        }
        queueVideoHDRActive = best.hdr
        DispatchQueue.main.async { self.videoHDRActive = best.hdr }
        applyMovieOutputSettings(hdr: best.hdr)
        let dims = CMVideoFormatDescriptionGetDimensions(best.format.formatDescription)
        let exact = dims.width == option.width && dims.height == option.height
        BootLog.write("videoFormat \(option.label) actual \(dims.width)x\(dims.height) fps=\(option.fps) exact=\(exact) hdr=\(best.hdr) colorSpace=\(device.activeColorSpace.rawValue)")
        return VideoFormatResult(exact: exact, hdr: best.hdr)
    }

    /// movie 输出编码设置（会话队列调用）：HEVC 优先，HDR 时 Main10 profile，
    /// Dolby Vision/HLG 元数据由系统在 HLG 色彩空间下自动写入，不手动伪造。
    /// 不支持 HEVC 时清掉设置走系统默认（H.264），不让录制失败。
    private func applyMovieOutputSettings(hdr: Bool) {
        guard let conn = movieOutput.connection(with: .video) else { return }
        guard movieOutput.availableVideoCodecTypes.contains(.hevc) else {
            movieOutput.setOutputSettings(nil, for: conn)
            BootLog.write("movie output: HEVC unavailable, system default codec")
            return
        }
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc]
        if hdr {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel]
        }
        movieOutput.setOutputSettings(settings, for: conn)
        BootLog.write("movie output HEVC hdr=\(hdr)")
    }

    /// 视频闪光灯（常亮 torch）
    func setTorch(_ on: Bool) {
        sessionQueue.async {
            guard let device = self.device, device.hasTorch else {
                DispatchQueue.main.async { self.onVideoMessage?("当前摄像头没有闪光灯") }
                return
            }
            do {
                try device.lockForConfiguration()
                device.torchMode = on ? .on : .off
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.torchOn = on }
            } catch {}
        }
    }

    /// 开始/停止录制。首次录制请求麦克风权限；拒绝则无声录制不崩。
    func toggleRecording() {
        if isRecording {
            movieOutput.stopRecording()
            return
        }
        guard isVideoMode, state == .running else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            startRecording(withAudio: true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async { self?.startRecording(withAudio: granted) }
            }
        default:
            startRecording(withAudio: false)
        }
    }

    private func startRecording(withAudio: Bool) {
        let recordAngle = Self.rotationAngle(for: UIDevice.current.orientation)
        LocationTracker.shared.refresh()
        let recordLocation = LocationTracker.shared.latestLocation
        sessionQueue.async {
            guard self.queueVideoMode, !self.movieOutput.isRecording else { return }
            if withAudio, self.audioInput == nil,
               let mic = AVCaptureDevice.default(for: .audio),
               let input = try? AVCaptureDeviceInput(device: mic) {
                self.session.beginConfiguration()
                if self.session.canAddInput(input) {
                    self.session.addInput(input)
                    self.audioInput = input
                }
                self.session.commitConfiguration()
            }
            // 录制方向=按下录制时设备方向（横拍录横视频），镜像与预览一致
            if let recordAngle { self.queueCaptureRotationAngle = recordAngle }
            self.applyConnectionSettings()
            self.applyMovieOutputSettings(hdr: self.queueVideoHDRActive)
            // 录制前重申防抖到三条连接并逐条记 BootLog（movie 为准）
            self.applyStabilization(self.effectiveStabilization, notify: false)
            // 位置写入视频 metadata（ISO 6709），保存时相册资产也带 location
            if let recordLocation {
                let item = AVMutableMetadataItem()
                item.identifier = .commonIdentifierLocation
                item.keySpace = .common
                item.value = recordLocation.iso6709String as NSString
                self.movieOutput.metadata = [item]
            } else {
                self.movieOutput.metadata = []
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("video-\(UUID().uuidString).mov")
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
            DispatchQueue.main.async {
                self.isRecording = true
                self.recordingSeconds = 0
                self.recordTimer?.invalidate()
                self.recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    self?.recordingSeconds += 1
                }
                self.onVideoMessage?(withAudio ? "录制中" : "录制中（无麦克风权限，无声）")
            }
        }
    }
}

extension CameraManager: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput,
                    didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async {
            self.isRecording = false
            self.recordTimer?.invalidate()
            self.recordTimer = nil
            self.recordingSeconds = 0
        }
        if let error {
            BootLog.write("movie record error: \(error)")
            // 部分文件仍可保存时系统也会带 error，先尝试保存，失败再提示
            Task {
                do {
                    try await PhotoSaver.saveVideo(url: outputFileURL)
                    await MainActor.run { self.onVideoMessage?("视频已保存到相册") }
                } catch {
                    try? FileManager.default.removeItem(at: outputFileURL)
                    await MainActor.run { self.onVideoMessage?("录制失败，请重试") }
                }
            }
            return
        }
        Task {
            do {
                guard await PhotoSaver.requestAuthorization() else {
                    await MainActor.run { self.onVideoMessage?("相册权限未开启，视频未保存") }
                    try? FileManager.default.removeItem(at: outputFileURL)
                    return
                }
                try await PhotoSaver.saveVideo(url: outputFileURL)
                await MainActor.run { self.onVideoMessage?("视频已保存到相册") }
            } catch {
                try? FileManager.default.removeItem(at: outputFileURL)
                await MainActor.run { self.onVideoMessage?("视频保存失败，请重试") }
            }
        }
    }
}
