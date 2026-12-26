import AVFoundation
import CoreImage
import Photos
import UIKit
import AudioToolbox

/// 像素档位：默认 24MP（清晰与速度平衡），可切 12MP（快）/ 48MP（满血）
enum PhotoResolution: Int, CaseIterable, Identifiable {
    case mp12 = 12, mp24 = 24, mp48 = 48
    var id: Int { rawValue }
    var label: String { "\(rawValue)MP" }
    /// 目标像素数（用于在 format 的 supportedMaxPhotoDimensions 里匹配最接近的尺寸）
    var targetPixels: Double { Double(rawValue) * 1_000_000 }
}

/// Live Photo 防抖等级：关闭 / 一级 / 二级 / 三级，默认一级。
/// 映射 AVFoundation 视频防抖：off / standard / cinematic / cinematicExtended。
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
        case .level1: return .standard
        case .level2: return .cinematic
        case .level3: return .cinematicExtended
        }
    }
    init(mode: AVCaptureVideoStabilizationMode) {
        switch mode {
        case .standard: self = .level1
        case .cinematic: self = .level2
        case .cinematicExtended: self = .level3
        default: self = .off
        }
    }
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
    /// Live 防抖等级（默认一级），切换不中断预览
    @Published var stabilization: LiveStabilizationLevel = .level1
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
    /// 镜像前置（设置页）：开=预览与成片都镜像（自拍所见即所得），关=真实方向
    var mirrorFront = true
    /// 快门声音（设置页）
    var shutterSound = true
    @Published var isCapturing = false
    @Published var maxPhotoSizeText = "—"
    @Published var lastCaptureInfo = ""
    @Published var errorMessage: String?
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

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "film.camera.session")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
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
    private var queueStabilization: LiveStabilizationLevel = .level1
    private var queueMirrorFront = true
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
        let res = resolution, raw = rawEnabled, stab = stabilization, mirror = mirrorFront
        sessionQueue.async {
            self.queueResolution = res
            self.queueRawEnabled = raw
            self.queueStabilization = stab
            self.queueMirrorFront = mirror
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
        Self.applyFormat(to: device, photoOutput: photoOutput, resolution: queueResolution)
        refreshCapabilities(device: device)
        BootLog.write("configure: format applied maxPhoto=\(photoOutput.maxPhotoDimensions.width)x\(photoOutput.maxPhotoDimensions.height)")

        // Live Photo 真支持（设备支持时）
        if photoOutput.isLivePhotoCaptureSupported {
            photoOutput.isLivePhotoCaptureEnabled = true
        }
        // HDR：iOS 17 上照片 HDR 由系统 Smart HDR + 质量优先共同决定，
        // 拍照时 photoQualityPrioritization = .quality 即开启最强 HDR/Deep Fusion。
        photoOutput.maxPhotoQualityPrioritization = .quality

        for output in [videoOutput, photoOutput] as [AVCaptureOutput] {
            if let conn = output.connection(with: .video),
               conn.isVideoRotationAngleSupported(90) {
                conn.videoRotationAngle = 90   // 竖屏
            }
        }
        // Live 防抖（默认一级）：应用到视频数据输出 + Live 配对视频路径
        applyStabilization(queueStabilization, notify: false)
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
                                    resolution: PhotoResolution) -> CMVideoDimensions? {
        let candidates = device.formats.filter { format in
            let video = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return !format.videoSupportedFrameRateRanges.isEmpty
                && video.width >= 1280 && video.height >= 720
                && !format.supportedMaxPhotoDimensions.isEmpty
        }
        let pool = candidates.isEmpty ? device.formats : candidates
        // 每个 (format, 尺寸) 打分：与目标像素的相对偏差越小越好；
        // 同等偏差时偏好视频流分辨率更高的 format（预览更清晰）
        var best: (format: AVCaptureDevice.Format, dim: CMVideoDimensions, score: Double)?
        for format in pool {
            let video = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let videoPixels = Double(video.width) * Double(video.height)
            for dim in format.supportedMaxPhotoDimensions {
                let pixels = Double(dim.width) * Double(dim.height)
                guard pixels > 0 else { continue }
                let deviation = abs(pixels - resolution.targetPixels) / resolution.targetPixels
                // 偏差 >45% 视为达不到该档位（例如前置切 48MP），不硬凑
                guard deviation <= 0.45 else { continue }
                let score = deviation - min(videoPixels / 100_000_000, 0.05)
                if best == nil || score < best!.score {
                    best = (format, dim, score)
                }
            }
        }
        guard let best else { return nil }
        do {
            try device.lockForConfiguration()
            if device.activeFormat != best.format { device.activeFormat = best.format }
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
        guard target != resolution, !isSwitchingResolution, state == .running else { return }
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
                                           resolution: target)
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
            // format 变化后防抖支持可能变，重新应用当前等级（不支持时降级提示）
            self.applyStabilization(self.queueStabilization, notify: false)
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

    /// 切换 Live 防抖等级：只改连接的 preferredVideoStabilizationMode，
    /// 不重配会话、不中断预览。相机未就绪时先记下，configure 时生效。
    func setStabilization(_ level: LiveStabilizationLevel) {
        guard level != stabilization else { return }
        stabilization = level
        BootLog.write("setStabilization \(level.label)")
        guard state == .running else {
            onStabilizationMessage?("Live 防抖\(level.label)（相机就绪后生效）")
            return
        }
        sessionQueue.async {
            self.queueStabilization = level
            self.applyStabilization(level, notify: true)
        }
    }

    /// 把防抖应用到视频数据输出（预览帧）与照片输出（Live 配对视频）两条连接。
    /// 会话队列调用。设备/格式不支持时降级并提示，绝不抛错中断预览：
    /// - 两条连接都不支持防抖且选了非关闭档 → 降为关闭，UI 同步回关闭；
    /// - 系统实际生效档位低于所选（activeVideoStabilizationMode）→ 提示实际档位，
    ///   保留用户选择，换格式/摄像头后可能恢复。
    private func applyStabilization(_ level: LiveStabilizationLevel, notify: Bool) {
        let connections = [videoOutput, photoOutput]
            .compactMap { $0.connection(with: .video) }
        guard !connections.isEmpty else { return }
        let supported = connections.filter { $0.isVideoStabilizationSupported }
        if level != .off && supported.isEmpty {
            BootLog.write("stabilization unsupported, degrade to off")
            DispatchQueue.main.async {
                self.stabilization = .off
                self.onStabilizationMessage?("当前摄像头不支持防抖，已关闭")
            }
            return
        }
        for conn in supported {
            conn.preferredVideoStabilizationMode = level.mode
        }
        BootLog.write("stabilization preferred=\(level.label) connections=\(supported.count)")
        guard notify else { return }
        // 等系统把 active 档位定下来再核对，避免读到切换前的旧值误报降级
        sessionQueue.asyncAfter(deadline: .now() + 0.5) {
            // 期间用户又切了档位则以最新为准，不再提示旧结果
            guard self.queueStabilization == level else { return }
            let liveConn = self.photoOutput.connection(with: .video)
            let active = liveConn?.activeVideoStabilizationMode ?? level.mode
            let actual = LiveStabilizationLevel(mode: active)
            DispatchQueue.main.async {
                if actual == level {
                    self.onStabilizationMessage?(
                        level == .off ? "Live 防抖已关闭" : "Live 防抖\(level.label)")
                } else {
                    BootLog.write("stabilization degraded \(level.label) -> \(actual.label)")
                    self.onStabilizationMessage?(
                        "当前格式防抖最高\(actual.label)，已按\(actual.label)生效")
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
                            resolution: queueResolution) == nil {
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
            photoOutput.isLivePhotoCaptureEnabled = true
        }
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = queueRawEnabled
        }
        for output in [videoOutput, photoOutput] as [AVCaptureOutput] {
            if let conn = output.connection(with: .video),
               conn.isVideoRotationAngleSupported(90) {
                conn.videoRotationAngle = 90
            }
        }
        // 新镜头重新应用防抖等级（不支持时降级提示）
        applyStabilization(queueStabilization, notify: false)
        session.commitConfiguration()
        updateMaxPhotoText()
        return true
    }

    func setMirrorFront(_ enabled: Bool) {
        mirrorFront = enabled
        sessionQueue.async { self.queueMirrorFront = enabled }
    }

    func switchCamera() {
        guard !isSwitchingLens else { return }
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
        guard !isCapturing, !isSwitchingResolution else { return }
        isCapturing = true
        if shutterSound { AudioServicesPlaySystemSound(1108) }
        let wantRaw = rawEnabled && rawSupported
        let wantLive = livePhotoEnabled && !wantRaw
        let hdr = hdrEnabled, flash = flashMode
        BootLog.write("capturePhoto resolution=\(resolution.label) raw=\(wantRaw) live=\(wantLive) hdr=\(hdrEnabled) zoom=\(zoom)")
        sessionQueue.async {
            guard self.session.isRunning,
                  self.photoOutput.connection(with: .video)?.isActive == true else {
                DispatchQueue.main.async {
                    self.isCapturing = false
                    self.errorMessage = "相机尚未就绪，请稍后再试"
                }
                return
            }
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
            settings.photoQualityPrioritization = hdr ? .quality : .balanced  // HDR 开=质量优先
            if let device = self.device, device.hasFlash,
               self.photoOutput.supportedFlashModes.contains(flash) {
                settings.flashMode = flash
            }
            self.currentCaptureID = settings.uniqueID
            self.pendingStill = nil
            self.pendingRawData = nil
            self.pendingLiveURL = nil
            self.expectingRaw = rawFormat != nil
            self.expectingLive = wantLive && self.photoOutput.isLivePhotoCaptureSupported
                && self.photoOutput.isLivePhotoCaptureEnabled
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
                                    cropAspect: captureAspect)
        pendingStill = nil; pendingRawData = nil; pendingLiveURL = nil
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
        // 明确指定输入色彩空间 sRGB（与 applyFormat 锁定的 activeColorSpace 一致），
        // 不依赖像素缓冲附件猜测，避免附件缺失/为 HLG 时被错误解码导致过曝发红。
        var image = CIImage(cvPixelBuffer: pixelBuffer, options: [
            .colorSpace: CGColorSpaceCreateDeviceRGB()])
        if !loggedFirstFrameAttachments {
            loggedFirstFrameAttachments = true
            let attachments = CVBufferCopyAttachments(pixelBuffer, .shouldPropagate)
            BootLog.write("first frame pixelFormat=\(CVPixelBufferGetPixelFormatType(pixelBuffer)) attachments=\(String(describing: attachments))")
        }
        if currentPosition == .front && queueMirrorFront {
            image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1)
                .translatedBy(x: -image.extent.width, y: 0))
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
        guard let ci = CIImage(data: data) else {
            expectingLive = false; expectingRaw = false
            captureTimeout?.cancel(); currentCaptureID = nil
            pendingRawData = nil; pendingLiveURL = nil
            DispatchQueue.main.async {
                self.isCapturing = false
                self.errorMessage = "照片解码失败，请重试"
            }
            return
        }
        var oriented = ci.oriented(forExifOrientation: Int32(photo.metadata[kCGImagePropertyOrientation as String] as? Int ?? 1))
        if currentPosition == .front && queueMirrorFront {
            // 镜像前置：成片与预览一致镜像（原生镜像前置行为）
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
