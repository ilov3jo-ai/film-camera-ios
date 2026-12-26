import AVFoundation
import CoreImage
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

/// 防抖等级：关闭 / 一级 / 二级 / 三级，默认二级（更稳）。
/// 映射整体上移一档：off / cinematic / cinematicExtended / cinematicExtendedEnhanced，
/// 档位区别明显；不支持的镜头/格式系统自动降级并 toast 实际档位。
/// 三条连接（预览/照片 Live/视频 movie）统一应用所选等级，不再随 Live 开关关闭。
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
    /// 防抖等级（默认一级），切换不中断预览；预览/照片/视频三条连接都生效
    @Published var stabilization: LiveStabilizationLevel = .level2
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
    private var pendingStill: (data: Data, size: CGSize, image: CIImage)?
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
    private var lastZoomApplied: CGFloat = 0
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
    /// 决定拍照 qualityPrioritization（原片无锐化=.speed 绕开 Deep Fusion）。
    func setOriginalMode(_ original: Bool, sharpeningEnabled sharpen: Bool) {
        originalMode = original
        sharpeningEnabled = sharpen
        let frontSim = frontLandscapeSim
        sessionQueue.async {
            self.queueOriginalMode = original
            self.queueSharpeningEnabled = sharpen
            self.queueFrontLandscapeSim = frontSim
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
        let original = originalMode, sharpen = sharpeningEnabled
        let frontSim = frontLandscapeSim
        sessionQueue.async {
            self.queueResolution = res
            self.queueRawEnabled = raw
            self.queueStabilization = stab
            self.queueMirrorFront = mirror
            self.queueLiveEnabled = live
            self.queueOriginalMode = original
            self.queueSharpeningEnabled = sharpen
            self.queueFrontLandscapeSim = frontSim
        }
    }

    /// 实际生效防抖（会话队列读，Fu 定版联动）：
    /// - 照片模式：Live 开防抖才生效，Live 关防抖关闭；
    /// - 视频模式：防抖恒生效（与 Live 无关），4K60 封顶一级。
    private var effectiveStabilization: LiveStabilizationLevel {
        if queueVideoMode {
            if queueVideoFormat == .uhd60,
               queueStabilization.rawValue > LiveStabilizationLevel.level1.rawValue {
                return .level1
            }
            return queueStabilization
        }
        return queueLiveEnabled ? queueStabilization : .off
    }

    /// Live 开关统一入口：同步 photoOutput 的 Live 捕获开关，
    /// 并按联动规则重申防抖（照片 Live 开才生效/关则关闭）。
    func setLivePhotoEnabled(_ enabled: Bool) {
        guard enabled != livePhotoEnabled else { return }
        livePhotoEnabled = enabled
        BootLog.write("setLivePhotoEnabled \(enabled)")
        sessionQueue.async {
            self.queueLiveEnabled = enabled
            guard self.isConfigured else { return }
            self.session.beginConfiguration()
            if self.photoOutput.isLivePhotoCaptureSupported {
                self.photoOutput.isLivePhotoCaptureEnabled = enabled
            }
            self.applyStabilization(self.effectiveStabilization, notify: false)
            self.session.commitConfiguration()
            BootLog.write("live output supported=\(self.photoOutput.isLivePhotoCaptureSupported) enabled=\(self.photoOutput.isLivePhotoCaptureEnabled)")
        }
    }

    // MARK: 配置

    private func configure() {
        guard !isConfigured else { return }
        isConfigured = true
        BootLog.write("configure begin")
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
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
        videoOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "film.camera.frames"))
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        BootLog.write("configure: outputs added")
        // 输出已挂上会话后再设 format / maxPhotoDimensions，避免未连接时设置抛异常
        Self.applyFormat(to: device, photoOutput: photoOutput, resolution: queueResolution, preferLive: queueLiveEnabled && !queueRawEnabled)
        refreshCapabilities(device: device)
        BootLog.write("configure: format applied maxPhoto=\(photoOutput.maxPhotoDimensions.width)x\(photoOutput.maxPhotoDimensions.height)")

        // Live Photo 真支持（设备支持时）
        if photoOutput.isLivePhotoCaptureSupported {
            photoOutput.isLivePhotoCaptureEnabled = queueLiveEnabled
        }
        BootLog.write("live supported=\(photoOutput.isLivePhotoCaptureSupported) enabled=\(photoOutput.isLivePhotoCaptureEnabled)")
        // HDR：iOS 17 上照片 HDR 由系统 Smart HDR + 质量优先共同决定，
        // 拍照时 photoQualityPrioritization = .quality 即开启最强 HDR/Deep Fusion。
        photoOutput.maxPhotoQualityPrioritization = .quality

        applyConnectionSettings()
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
        // 防抖：三条连接统一应用所选等级（4K60 封顶一级）
        applyStabilization(effectiveStabilization, notify: false)
        session.commitConfiguration()
        updateMaxPhotoText()
        BootLog.write("configure: commit done, startRunning")
        session.startRunning()
        BootLog.write("configure: running=\(session.isRunning)")
        DispatchQueue.main.async {
            self.isRunning = self.session.isRunning
            self.state = self.session.isRunning ? .running : .failed("相机启动失败")
        }
    }

    /// 按像素档位选 format：在带可用视频流（预览/Live 需要 ≥1280×720）的 format 里，
    /// 找 supportedMaxPhotoDimensions 与目标像素最接近的组合。
    /// 48MP 档对应 8064×6048，24MP 对应 5712×4284 一类，12MP 对应 4032×3024。
    /// 返回实际生效的尺寸，nil 表示该设备达不到（调用方负责回退）。
    @discardableResult
    private static func applyFormat(to device: AVCaptureDevice,
                                    photoOutput: AVCapturePhotoOutput,
                                    resolution: PhotoResolution,
                                    preferLive: Bool = true) -> CMVideoDimensions? {
        let candidates = device.formats.filter { format in
            let video = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return !format.videoSupportedFrameRateRanges.isEmpty
                && video.width >= 1280 && video.height >= 720
                && !format.supportedMaxPhotoDimensions.isEmpty
        }
        let pool = candidates.isEmpty ? device.formats : candidates
        // 每个 (format, 尺寸) 打分：与目标像素的相对偏差越小越好；
        // 同等偏差时偏好视频流分辨率更高的 format（预览更清晰）
        var scored: [(format: AVCaptureDevice.Format, dim: CMVideoDimensions, score: Double)] = []
        for format in pool {
            let video = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let videoPixels = Double(video.width) * Double(video.height)
            for dim in format.supportedMaxPhotoDimensions {
                let pixels = Double(dim.width) * Double(dim.height)
                guard pixels > 0 else { continue }
                let deviation = abs(pixels - resolution.targetPixels) / resolution.targetPixels
                // 偏差 >45% 视为达不到该档位（例如前置切 48MP），不硬凑
                guard deviation <= 0.45 else { continue }
                // 同像素档优先支持强防抖的 format（更稳），不为防抖牺牲像素档
                let stabBonus = format.isVideoStabilizationModeSupported(.cinematicExtended) ? 0.02 : 0
                let score = deviation - min(videoPixels / 100_000_000, 0.05) - stabBonus
                scored.append((format, dim, score))
            }
        }
        scored.sort { $0.score < $1.score }
        guard let fallback = scored.first else { return nil }
        var best = fallback
        do {
            try device.lockForConfiguration()
            // Live 支持没有 per-format 属性可查：isLivePhotoCaptureSupported
            // 只在 AVCapturePhotoOutput 上，反映当前会话配置（activeFormat、
            // 是否挂了 movie 输出等）。Live 开时按评分顺序逐个激活候选
            // format 实测，首个支持 Live 的胜出；试满上限或无一支持则
            // 回退评分最佳，拍照不中断。调用方均已把 device 输入与
            // photoOutput 挂上会话、且处于 beginConfiguration 事务内。
            if preferLive {
                var tried = Set<ObjectIdentifier>()
                for candidate in scored {
                    guard tried.count < 10 else { break }
                    guard tried.insert(ObjectIdentifier(candidate.format)).inserted else { continue }
                    if device.activeFormat != candidate.format {
                        device.activeFormat = candidate.format
                    }
                    if photoOutput.isLivePhotoCaptureSupported {
                        best = candidate
                        break
                    }
                }
                if device.activeFormat != best.format {
                    device.activeFormat = best.format
                }
                BootLog.write("applyFormat live probe tried=\(tried.count) supported=\(photoOutput.isLivePhotoCaptureSupported)")
            } else if device.activeFormat != best.format {
                device.activeFormat = best.format
            }
            // 预览与成片一致：强制 SDR + sRGB 视频帧。
            // 默认 automaticallyAdjustsVideoHDREnabled=true，夜间系统会自动开
            // 视频 HDR，帧是 HLG/线性编码；CIImage 按 sRGB gamma 解码会二次
            // 解码 → 暗部压死、高光溢出、红色过饱和（真机预览严重过曝发红，
            // 而照片走 Smart HDR 成片正常）。关掉视频 HDR 并锁定 sRGB 后，
            // 预览帧与成片（renderJPEG 输出 DeviceRGB）同一色彩编码。
            // 照片 HDR 不受影响：仍由 photoQualityPrioritization=.quality 决定。
            device.automaticallyAdjustsVideoHDREnabled = false
            if best.format.isVideoHDRSupported {
                device.isVideoHDREnabled = false
            }
            if best.format.supportedColorSpaces.contains(.sRGB) {
                device.activeColorSpace = .sRGB
            }
            device.unlockForConfiguration()
            BootLog.write("applyFormat colorSpace=\(device.activeColorSpace.rawValue) videoHDR=\(device.isVideoHDREnabled)")
        } catch {
            BootLog.write("applyFormat lock failed: \(error)")
            return nil
        }
        photoOutput.maxPhotoDimensions = best.dim
        return best.dim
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
            guard let device = self.device else {
                DispatchQueue.main.async { self.isSwitchingResolution = false }
                return
            }
            let oldFormat = device.activeFormat
            let oldDim = self.photoOutput.maxPhotoDimensions
            self.session.beginConfiguration()
            let applied = Self.applyFormat(to: device, photoOutput: self.photoOutput,
                                           resolution: target,
                                           preferLive: self.queueLiveEnabled && !self.queueRawEnabled)
            if applied == nil {
                // 回退：恢复原 format 与尺寸
                do {
                    try device.lockForConfiguration()
                    device.activeFormat = oldFormat
                    device.unlockForConfiguration()
                } catch {}
                self.photoOutput.maxPhotoDimensions = oldDim
            }
            // format 变化后 RAW 可用性可能变，重新探测；ProRAW 开关保持一致
            if self.photoOutput.isAppleProRAWSupported {
                self.photoOutput.isAppleProRAWEnabled = self.queueRawEnabled
            }
            if self.photoOutput.isLivePhotoCaptureSupported {
                self.photoOutput.isLivePhotoCaptureEnabled = self.queueLiveEnabled
            }
            // format 变化后防抖支持可能变，重新应用实际等级（不支持时降级提示）
            self.applyStabilization(self.effectiveStabilization, notify: true)
            if applied != nil { self.queueResolution = target }
            self.session.commitConfiguration()
            self.refreshCapabilities(device: device)
            self.updateMaxPhotoText()
            DispatchQueue.main.async {
                self.isSwitchingResolution = false
                if let applied {
                    self.resolution = target
                    let mp = Double(applied.width) * Double(applied.height) / 1_000_000
                    self.onResolutionMessage?(String(format: "已切换 \(target.label)（%d×%d · %.0fMP）",
                                                     applied.width, applied.height, mp))
                } else {
                    self.onResolutionMessage?("当前摄像头不支持 \(target.label)，已保持 \(previous.label)")
                }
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
            if self.photoOutput.isAppleProRAWSupported {
                self.session.beginConfiguration()
                self.photoOutput.isAppleProRAWEnabled = enabled
                self.session.commitConfiguration()
            }
        }
    }

    /// 切换防抖等级：只改三条连接的 preferredVideoStabilizationMode，
    /// 不重配会话、不中断预览。相机未就绪时也必须写会话队列副本
    /// （旧逻辑未就绪直接 return 不写副本，configure 用旧档位=切换无效）。
    func setStabilization(_ level: LiveStabilizationLevel) {
        guard level != stabilization else { return }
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
            item.conn.preferredVideoStabilizationMode = level.mode
        }
        for item in existing {
            BootLog.write("stabilization conn=\(item.name) supported=\(item.conn.isVideoStabilizationSupported) preferred=\(LiveStabilizationLevel(mode: item.conn.preferredVideoStabilizationMode).label) active=\(LiveStabilizationLevel(mode: item.conn.activeVideoStabilizationMode).label) selected=\(queueStabilization.label) effective=\(level.label)")
        }
        guard notify else { return }
        // 等系统把 active 档位定下来再核对，避免读到切换前的旧值误报降级
        sessionQueue.asyncAfter(deadline: .now() + 0.5) {
            // 期间又切档/换模式则以最新 effective 为准，不提示旧结果
            guard self.effectiveStabilization == level else { return }
            let supported = existing.filter { $0.conn.isVideoStabilizationSupported }
            for item in existing {
                BootLog.write("stabilization settled conn=\(item.name) supported=\(item.conn.isVideoStabilizationSupported) active=\(LiveStabilizationLevel(mode: item.conn.activeVideoStabilizationMode).label)")
            }
            // 实际档位取支持连接中最低者；全不支持则实际关闭
            let actual = supported
                .map { LiveStabilizationLevel(mode: $0.conn.activeVideoStabilizationMode) }
                .min(by: { $0.rawValue < $1.rawValue }) ?? .off
            let selected = self.queueStabilization
            let capped4K60 = self.queueVideoMode && self.queueVideoFormat == .uhd60
                && selected.rawValue > LiveStabilizationLevel.level1.rawValue
            DispatchQueue.main.async {
                if actual.rawValue < selected.rawValue {
                    BootLog.write("stabilization degraded selected=\(selected.label) actual=\(actual.label) capped4K60=\(capped4K60)")
                    self.onStabilizationMessage?(capped4K60
                        ? "4K60 防抖最高一级，已按\(actual.label)生效"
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
        let oldInputs = session.inputs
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
        if photoOutput.isLivePhotoCaptureSupported {
            photoOutput.isLivePhotoCaptureEnabled = queueLiveEnabled
        }
        BootLog.write("live supported=\(photoOutput.isLivePhotoCaptureSupported) enabled=\(photoOutput.isLivePhotoCaptureEnabled)")
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = queueRawEnabled
        }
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
            let clamped = min(max(value, 1.0), min(device.activeFormat.videoMaxZoomFactor, 10))
            if abs(clamped - self.lastZoomApplied) < 0.01 { return }  // 捏合高频回调合并
            self.lastZoomApplied = clamped
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clamped
                device.unlockForConfiguration()
            } catch {}
            let display = self.currentUltraWide ? clamped * 0.5 : clamped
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
            // replaceInput 后新镜头变焦系数为 1，再设目标系数
            let factor = wantUltraWide ? clampedTarget / 0.5 : clampedTarget
            let clamped = min(max(factor, 1.0),
                              min(newDevice.activeFormat.videoMaxZoomFactor, 10))
            do {
                try newDevice.lockForConfiguration()
                newDevice.videoZoomFactor = clamped
                newDevice.unlockForConfiguration()
            } catch {}
            let display = wantUltraWide ? clamped * 0.5 : clamped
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

    /// 点击对焦/测光（point 为预览视图内 0...1 归一化坐标，竖屏）
    func focus(at point: CGPoint) {
        // 设备坐标系为横屏传感器方向，竖屏需旋转映射
        let devicePoint = CGPoint(x: point.y, y: 1 - point.x)
        sessionQueue.async {
            guard let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    device.exposureMode = .autoExpose
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    // MARK: 拍照

    func capturePhoto() {
        guard !isCapturing, !isSwitchingResolution, !isVideoMode else { return }
        isCapturing = true
        if shutterSound { AudioServicesPlaySystemSound(1108) }
        let wantRaw = rawEnabled && rawSupported
        let wantLive = livePhotoEnabled && !wantRaw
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
        BootLog.write("capturePhoto resolution=\(resolution.label) raw=\(wantRaw) live=\(wantLive) hdr=\(hdrEnabled) original=\(original) sharpen=\(sharpen) angle=\(String(describing: captureAngle)) zoom=\(zoom)")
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
            self.pendingFreshCaptureAngle = captureAngle
            self.applyConnectionSettings()   // 照片/Live 连接方向=拍摄瞬间设备方向
            // 拍摄前重申防抖到三条连接，确保 Live 配对视频用所选等级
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
            // HDR/锐化协调（Fu 定版，默认 HDR 开）：
            // - 锐化开+HDR开 = .quality（原生亮堂：Smart HDR 多帧层次+锐利）；
            // - 无锐化+HDR开 = .balanced（保留 HDR 亮暗层次，但降低多帧融合
            //   锐化权重，油润不抢戏，不过头）；
            // - 锐化开+HDR关 = .balanced（成片后处理锐化，HDR 层次弱）；
            // - 无锐化+HDR关 = .speed（单帧油润，绕开 Deep Fusion）。
            // 原片/模拟同一矩阵。注意 .speed 在部分档位可能限制实际像素/
            // 无 Live 高质量融合，真机验证。
            settings.photoQualityPrioritization = (sharpen && hdr) ? .quality
                : (!sharpen && !hdr) ? .speed : .balanced
            BootLog.write("photoQualityPrioritization=\(settings.photoQualityPrioritization.rawValue)")
            if let device = self.device, device.hasFlash,
               self.photoOutput.supportedFlashModes.contains(flash) {
                settings.flashMode = flash
            }
            self.currentCaptureID = settings.uniqueID
            self.pendingStill = nil
            self.pendingRawData = nil
            self.pendingLiveURL = nil
            self.expectingRaw = rawFormat != nil
            if wantLive, self.photoOutput.isLivePhotoCaptureSupported,
               !self.photoOutput.isLivePhotoCaptureEnabled {
                self.photoOutput.isLivePhotoCaptureEnabled = true
            }
            self.expectingLive = wantLive && self.photoOutput.isLivePhotoCaptureSupported
                && self.photoOutput.isLivePhotoCaptureEnabled
            BootLog.write("capture live want=\(wantLive) supported=\(self.photoOutput.isLivePhotoCaptureSupported) enabled=\(self.photoOutput.isLivePhotoCaptureEnabled) expecting=\(self.expectingLive)")
            if wantLive && !self.expectingLive {
                DispatchQueue.main.async {
                    self.onVideoMessage?("当前像素档不支持 Live，已拍静态图")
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
                let hadStill = self.pendingStill != nil
                self.finishIfReady()
                if !hadStill {
                    // 无成片超时：作废本次拍摄，迟到回调凭 uniqueID 丢弃，
                    // 不让它在用户以为失败后突然弹出编辑页/串到下一张
                    self.currentCaptureID = nil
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
            self.sessionQueue.asyncAfter(deadline: .now() + 10, execute: timeout)
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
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
                                    location: pendingLocation)
        pendingStill = nil; pendingRawData = nil; pendingLiveURL = nil
        pendingLocation = nil; pendingCropAspect = nil
        pendingFreshCaptureAngle = nil
        expectingLive = false; expectingRaw = false
        DispatchQueue.main.async {
            self.isCapturing = false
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
               ?? CGColorSpaceCreateDeviceRGB())
            : CGColorSpaceCreateDeviceRGB()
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
                pendingStill = nil; pendingRawData = nil; pendingLiveURL = nil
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
                .applyOrientationProperty: true,
                .colorSpace: CGColorSpaceCreateDeviceRGB()]) else {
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
        if currentPosition == .front && queueMirrorFront && !photoMirroredByConnection {
            // 连接不支持镜像时的回退：手动翻成与预览一致的镜像自拍
            oriented = oriented.transformed(by: CGAffineTransform(scaleX: -1, y: 1)
                .translatedBy(x: -oriented.extent.width, y: 0))
        }
        pendingStill = (data, oriented.extent.size, oriented)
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
            // 同尺寸优先支持强防抖 format；4K60 封顶一级提示逻辑不变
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
