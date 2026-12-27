import AVFoundation
import CoreImage
import ImageIO
import CoreLocation
import Photos
import UIKit
import AudioToolbox
import VideoToolbox

/// 相机核心：AVCaptureSession + 实时帧回调（胶片预览）+ 像素可切换/HDR/Live/RAW 拍照。
final class CameraManager: NSObject, ObservableObject {
    @Published var isRunning = false
    @Published var position: AVCaptureDevice.Position = .back
    @Published var flashMode: AVCaptureDevice.FlashMode = .off
    /// 显示变焦倍率（.5 = 超广角，1/2/5 = 主摄变焦），UI 胶囊选中态据此
    @Published var zoom: CGFloat = 1.0
    @Published var exposureBias: Float = 0
    /// 手动 ISO/快门（nil=自动）：曝光面板右竖杆 ISO、
    /// 下横杆快门，任一手动即 custom 曝光锁定两者
    /// （另一项取当前自动值定格），双击恢复全自动。
    @Published var manualISO: Float? = nil
    /// 光圈 ƒ 值（ContentView 主线程同步、会话队列拍照时读）：
    /// <16 时拍照采集深度/抠图。锁保护 backing，跨线程读写
    /// 不竞态（P0 共享状态同步）。
    private var apertureValueStorage: Double = 16
    var apertureValue: Double {
        get { stateLock.lock(); defer { stateLock.unlock() }
              return apertureValueStorage }
        set { stateLock.lock(); apertureValueStorage = newValue
              stateLock.unlock() }
    }
    @Published var manualShutterSeconds: Double? = nil
    @Published var isoRange: ClosedRange<Float> = 50...3200
    @Published var shutterRange: ClosedRange<Double> = (1.0/8000)...1.0
    /// 当前自动 ISO/快门（滑杆初始位置与手动定格基准）
    @Published var currentISO: Float = 100
    @Published var currentShutterSeconds: Double = 1.0/250
    /// 照片模式不再拍 Live（Fu 定版：Live 只在 Live 档），
    /// 恒 false，保留字段供旧调用点兼容
    @Published var livePhotoEnabled = false
    /// Live 在最终配置（format+maxPhotoDimensions+防抖+输出集合）下
    /// 实测是否真支持；UI 提示以此为准，不假装支持
    @Published var livePhotoSupported = false
    /// 曝光补偿可用范围（设备 min/max 与 UI ±2 取交集，
    /// 换镜头/format 后刷新发布，滑杆据此钳制不越界）
    @Published var exposureBiasLimits: ClosedRange<Float> = -2...2
    /// Live 档防抖档位：默认关闭、用户手动开启（Fu 定版）；
    /// 纯视频模式无防抖状态/逻辑。持久化由 UI 层
    /// AppStorage 首次默认 0 实现
    @Published var liveStabilization: LiveStabilizationLevel = .off
    /// Live 实际生效防抖：由 Live 连接 activeVideoStabilizationMode
    /// 反查发布，不拿偏好/preferred 档冒充实际档，顶栏图标显示这个。
    /// 纯视频/照片模式恒 off。
    @Published var actualStabilization: LiveStabilizationLevel = .off
    /// 照片 Live 强防抖不可用：Live 开且防抖非关时，已穷尽
    /// （有界）搜索支持 cinematicExtended/Enhanced 且支持 Live
    /// 的 format（降像素档/降质量优先都试过），仍无一能让
    /// photoLive 连接 active 防抖非 off。UI 据此隐藏照片模式
    /// 防抖控制/图标；纯视频模式无防抖控制。
    /// Live 关或防抖选关闭时为 false（控制需保留供用户开启）。
    @Published var liveStabilizationUnavailable = false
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
    /// 当前拍摄画幅（宽/高），UI 顶栏画幅图标设置，拍后编辑页
    /// 据此裁切。主线程写、会话/Live 队列读，锁保护（P0）。
    private var captureAspectStorage: CGFloat? = 3.0 / 4.0
    var captureAspect: CGFloat? {
        get { stateLock.lock(); defer { stateLock.unlock() }
              return captureAspectStorage }
        set { stateLock.lock(); captureAspectStorage = newValue
              stateLock.unlock() }
    }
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
    /// Live 相机模式（视频管线防抖+滤镜烘片段，Fu 定版）
    @Published var isLiveMode = false
    @Published var isLiveSynthesizing = false
    @Published var isRecording = false
    @Published var recordingSeconds = 0
    @Published var videoFormat: VideoFormatOption = .hd30
    /// 当前视频格式是否真正以 HDR（HLG/Dolby Vision）录制，降级 SDR 时为 false
    @Published var videoHDRActive = false
    /// 纯视频管线就绪标志（懒加载守卫）：点击视频先进入
    /// 占位态，会话队列完成输出挂载/format/commit 且校验
    /// 输入、movieOutput 连接齐全后才置 true，UI 此前不
    /// 绑定原生预览层、录制键明示准备中。防冷启动直点
    /// 视频时绑定未就绪/重配中的会话句柄闪退或黑屏。
    @Published var videoPipelineReady = false
    /// 管线切换代次（主线程独占）：快速连切模式/格式时
    /// 旧异步完成回调凭代次丢弃，不把已切走的就绪态
    /// 写回当前模式。
    private var pipelineGeneration = 0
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
    /// 视频模式原生预览层直连会话（Fu：套用原生管线）
    var captureSession: AVCaptureSession { session }
    private let sessionQueue = DispatchQueue(label: "film.camera.session")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    /// 4K120 实时录制专用数据输出：MovieFileOutput 会把
    /// >60fps 高帧率按慢动作重定时（真机 120 拍成 30fps
    /// 慢动作），故仅 120 档改 Video/AudioDataOutput +
    /// AVAssetWriter 按样本原始 PTS 写实时 120；其余档位
    /// 仍走原生 MovieFileOutput，不动已验管线。
    private let writerVideoOutput = AVCaptureVideoDataOutput()
    private let writerAudioOutput = AVCaptureAudioDataOutput()
    private let writerQueue = DispatchQueue(label: "film.camera.writer120")
    /// 以下 writer 状态只在 writerQueue 访问（采集回调同队列）
    private var writer120: AVAssetWriter?
    private var writer120VideoInput: AVAssetWriterInput?
    private var writer120AudioInput: AVAssetWriterInput?
    private var writer120URL: URL?
    private var writer120Pending: (url: URL, metadata: [AVMetadataItem], hdrMode: VideoHDRMode, withAudio: Bool, audioSampleRate: Double, audioChannels: Int, colorSpace: AVCaptureColorSpace)?
    private var writer120Started = false
    private var writer120Finishing = false
    private var writer120StartPTS = CMTime.invalid
    private var writer120LastPTS = CMTime.invalid
    private var writer120Frames = 0
    private var writer120Dropped = 0
    /// 首帧定版尺寸/音频末 PTS（writerQueue 独占）：后续样本
    /// 尺寸变化（录制中换镜头/旋转）或 PTS 非单调时 append
    /// 会抛 ObjC 异常闪退，逐帧比对拦截、优雅收尾保已录部分
    private var writer120Dims = CMVideoDimensions(width: 0, height: 0)
    private var writer120LastAudioPTS = CMTime.invalid
    private var writer120AudioFrames = 0
    private let liveQueue = DispatchQueue(label: "film.camera.live")
    private var audioInput: AVCaptureDeviceInput?
    private var recordTimer: Timer?
    private var device: AVCaptureDevice?
    private var pendingStill: (data: Data, size: CGSize, image: CIImage, metadata: [String: Any])?
    private var pendingDepthImage: CIImage?
    private var pendingMatteImage: CIImage?
    private var pendingGainMapImage: CIImage?
    private var pendingHDRHeadroom: Float = 0
    private var pendingCaptureHDR = true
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
    private var queueMirrorFront = true
    private var queueLiveEnabled = false
    private var queueLiveStabilization: LiveStabilizationLevel = .off
    private var queueManualISO: Float? = nil
    private var queueManualShutterSeconds: Double? = nil
    private var queueExposureBias: Float = 0
    /// 实际生效像素档（Live 约束下可能低于用户偏好
    /// queueResolution）
    private var actualPhotoTier: PhotoResolution = .mp24
    private var isReconciling = false
    private static let hlgColorSpace = CGColorSpace(
        name: CGColorSpace.itur_2100_HLG) ?? FilmProcessor.sRGBSpace
    private var queueVideoMode = false
    /// Live 模式是视频管线的子集：queueVideoMode=true 且本标记 true
    private var queueLiveMode = false
    private var queueVideoFormat: VideoFormatOption = .hd30
    private var queueOriginalMode = false
    private var queueSharpeningEnabled = false
    /// 油润预设判定（会话队列）：油润=原片+无锐化、原生=
    /// 原片+锐化、胶片=非原片（ContentView 预设口径，经
    /// setOriginalMode 同步，无需 UI 新增钩子）。油润高光
    /// 易过曝，设备曝光补偿叠加 -0.3EV（见
    /// applyExposureBiasToDevice），原生/胶片不叠加。
    private var queueOilyPreset: Bool {
        queueOriginalMode && !queueSharpeningEnabled
    }
    private static let oilyExposureOffsetEV: Float = -0.3
    private var queueVideoHDRActive = false
    /// 视频 HDR 模式（GPT 审查 P1）：SDR/HLG/Dolby Vision
    /// 8.4 分开判定，不再一个 Bool 包打天下。DV 只在
    /// HLG 色彩空间 + 10-bit format 同时满足时声明，
    /// isVideoHDRSupported 单独为真不声明 HLG/DV。
    /// 本项目自定义枚举（AVFoundation 无 VideoHDRMode
    /// 类型，勿与系统类型混淆）；声明、bestCandidate
    /// 返回值与全部调用处统一用此类型，不做强转。
    enum VideoHDRMode { case sdr, hlg, dolbyVision84 }
    private var queueVideoHDRMode: VideoHDRMode = .sdr
    /// 当前档位 format 是否真支持（帧率硬筛选结果）：
    /// 不支持时录制直接明示拦截，不拿旧 format 静默降级
    /// 冒充所选档位录制。
    private var queueVideoFormatSupported = true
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
    /// 最近点按对焦点（成片归一化坐标）与恢复连续对焦的计时令牌
    private var lastFocusPoint: CGPoint?
    private var focusRestoreToken = 0
    private var lastZoomApplied: CGFloat = 0
    /// 显示倍率会话队列副本
    private var queueDisplayZoom: CGFloat = 1.0
    private var lastExposureApplied: Float = .nan
    // Live 相机环形缓冲（liveQueue 独占）：JPEG 帧 + 音频样本，
    // 保留约 3.5 秒供长按合成前 1.5s + 后 1.5s
    private var liveRingFrames: [(time: Double, data: Data)] = []
    private var liveRingAudio: [(time: Double, buffer: CMSampleBuffer)] = []
    private var liveEncodeBusy = false
    private var liveFilterStock: FilmStock?
    private var liveFilterAdj = FilmAdjustments()
    private var liveFilterCube: CubeLUT?
    private let liveFilterLock = NSLock()
    /// 跨线程共享状态锁（P0）：帧回调队列读、会话队列写的
    /// 管线状态走不可变快照；apertureValue/captureAspect
    /// 的 backing 与 liveRingAudio 亦由此锁保护。
    private let stateLock = NSLock()
    /// 帧回调所需管线状态的不可变快照：会话队列在状态
    /// 变更处 publishFrameState() 整包替换，帧/音频回调
    /// 一次加锁取整包，永不逐字段跨线程读 queue* 副本
    /// （旧版帧队列直读会话队列写的 queueVideoHDRActive/
    /// currentPosition/queueMirrorFront 等，数据竞态）。
    private struct FrameState {
        var hdrActive = false
        var position: AVCaptureDevice.Position = .back
        var mirrorFront = true
        var previewMirrored = false
        var photoMirrored = false
        var frontLandscapeSim = false
        var videoMode = false
        var liveMode = false
        var videoFormat: VideoFormatOption = .hd30
    }
    private var frameStateStorage = FrameState()
    private var frameStateSnapshot: FrameState {
        stateLock.lock(); defer { stateLock.unlock() }
        return frameStateStorage
    }
    /// 会话队列调用：把 queue* 副本整包发布为帧回调快照
    private func publishFrameState() {
        let snap = FrameState(
            hdrActive: queueVideoHDRActive,
            position: currentPosition,
            mirrorFront: queueMirrorFront,
            previewMirrored: previewMirroredByConnection,
            photoMirrored: photoMirroredByConnection,
            frontLandscapeSim: queueFrontLandscapeSim,
            videoMode: queueVideoMode,
            liveMode: queueLiveMode,
            videoFormat: queueVideoFormat)
        stateLock.lock(); frameStateStorage = snap; stateLock.unlock()
    }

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
    /// 上次 onFrame 回调的帧时间戳（帧队列独占）：预览处理
    /// 封顶 60fps，4K120 取景不再让 UI 管线跑 120 次/秒；
    /// lastFrame/Live 环形缓冲不受节流影响，静图恒最新帧
    private var lastPreviewCallbackTime: Double = 0
    /// Live 环形编码门控锁：帧队列派发前先抢门，编码忙/
    /// 未到 30fps 间隔直接丢帧，不让 liveQueue 堆积待编码
    /// 闭包（旧版每帧派发、忙时在队列里排队等检查）
    private let liveRingGateLock = NSLock()
    private var lastLiveRingEncodeTime: Double = 0
    /// Live 合成期间暂停环形编码：合成与编码同用共享
    /// CIContext 并发渲染是偶发闪退嫌疑，合成时只合成
    private var liveSynthesizingGate = false

    /// 取景帧快照：渲染成小图拷贝，避免长期占着像素缓冲池。
    /// 相机未运行时返回 nil，UI 走渐变占位，不崩。
    /// 缩略图快照缓存（200ms）：风格抽屉一排缩略图共用
    /// 同一帧渲染结果，不逐个 createCGImage。只缓存原始
    /// 帧画面，滤镜/参数由调用方每次现套，参数变化立即
    /// 生效；200ms 后自动失效取新帧。
    private var cachedSnapshot: (image: CIImage, at: Date)?

    func snapshotFrame() -> CIImage? {
        frameLock.lock()
        if let cached = cachedSnapshot,
           Date().timeIntervalSince(cached.at) < 0.2 {
            frameLock.unlock()
            return cached.image
        }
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
        let snapshot = CIImage(cgImage: cg)
        frameLock.lock()
        cachedSnapshot = (snapshot, Date())
        frameLock.unlock()
        return snapshot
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
            guard self.isConfigured, !self.movieOutput.isRecording, !self.isWriter120Active else { return }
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
        // 续批二十三：只触碰会话内输出的连接。纯视频已卸下
        // photo/video 输出，卸下输出的连接对象可能仍存在，
        // 对其硬设旋转/镜像/防抖是打开视频闪退剩余异常面
        // （与卸下输出硬设 videoSettings 同类）；值相同不
        // 重复下发，减少重配面。回照片/Live 重新挂上时
        // 本函数自然补设。
        let mirror = currentPosition == .front && queueMirrorFront
        func apply(_ output: AVCaptureOutput, angle: CGFloat,
                   mirroredFlag: ((Bool) -> Void)? = nil) {
            guard session.outputs.contains(output),
                  let conn = output.connection(with: .video) else {
                mirroredFlag?(false)
                return
            }
            if conn.videoRotationAngle != angle,
               conn.isVideoRotationAngleSupported(angle) {
                conn.videoRotationAngle = angle
            }
            if conn.automaticallyAdjustsVideoMirroring {
                conn.automaticallyAdjustsVideoMirroring = false
            }
            mirroredFlag?(conn.isVideoMirroringSupported)
            if conn.isVideoMirroringSupported,
               conn.isVideoMirrored != mirror {
                conn.isVideoMirrored = mirror
            }
        }
        apply(videoOutput, angle: 90) {
            self.previewMirroredByConnection = $0
        }
        apply(photoOutput, angle: queueCaptureRotationAngle) {
            self.photoMirroredByConnection = $0
        }
        apply(movieOutput, angle: queueCaptureRotationAngle)
        apply(writerVideoOutput, angle: queueCaptureRotationAngle)
        publishFrameState()
    }

    /// 原片/锐化同步入口（ContentView 在 adj 变化时调用）：
    /// 拍照恒最高质量采集，油润靠后处理去锐化（见 capturePhoto）。
    func setOriginalMode(_ original: Bool, sharpeningEnabled sharpen: Bool) {
        originalMode = original
        sharpeningEnabled = sharpen
        let frontSim = frontLandscapeSim
        sessionQueue.async {
            let wasOily = self.queueOilyPreset
            self.queueOriginalMode = original
            self.queueSharpeningEnabled = sharpen
            self.queueFrontLandscapeSim = frontSim
            self.publishFrameState()
            // 预设切换即重下发曝光：进油润叠 -0.3EV 压高光，
            // 切原生/胶片撤销，不等下次动 EV 滑杆才生效
            if wasOily != self.queueOilyPreset {
                BootLog.write("preset oily=\(self.queueOilyPreset) original=\(original) sharpen=\(sharpen) exposureOffset=\(self.queueOilyPreset ? Self.oilyExposureOffsetEV : 0)")
                self.applyExposureBiasToDevice(force: true)
            }
        }
    }

    /// 前置横图模拟开关：只改裁切逻辑（预览帧中心裁 4:3、成片 cropAspect=4/3），
    /// 不重配会话、不动 device format，前置画幅切换不被格式锁死；
    /// 关闭即恢复 captureAspect 当前画幅（期间 UI 改的画幅不丢失）。
    func setFrontLandscapeSim(_ enabled: Bool) {
        guard enabled != frontLandscapeSim else { return }
        frontLandscapeSim = enabled
        BootLog.write("setFrontLandscapeSim \(enabled)")
        sessionQueue.async {
            self.queueFrontLandscapeSim = enabled
            self.publishFrameState()
        }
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
        // 120 writer 录制中被中断：立即收尾保住已录部分
        writerQueue.async { self.finishWriter120(salvage: true) }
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
        let res = resolution, raw = rawEnabled
        let mirror = mirrorFront, live = false
        let liveStab = liveStabilization
        let original = originalMode, sharpen = sharpeningEnabled
        let frontSim = frontLandscapeSim
        sessionQueue.async {
            self.queueResolution = res
            self.queueRawEnabled = raw
            self.queueMirrorFront = mirror
            self.queueLiveEnabled = live
            self.queueLiveStabilization = liveStab
            self.queueOriginalMode = original
            self.queueSharpeningEnabled = sharpen
            self.queueFrontLandscapeSim = frontSim
            self.publishFrameState()
        }
    }

    /// 应应用的防抖等级（会话队列读，Fu 定版）：
    /// 只有 Live 相机可开防抖（默认关、手动开，4K60 封顶二级）；
    /// 纯视频模式原生管线不要防抖，照片模式也不开，恒 off。
    /// 这是偏好侧等级；实际生效看 actualStabilization
    /// （由连接 active 模式反查，不拿此值冒充）。
    private var effectiveStabilization: LiveStabilizationLevel {
        guard queueLiveMode else { return .off }
        if queueVideoFormat == .uhd60,
           queueLiveStabilization.rawValue > LiveStabilizationLevel.level2.rawValue {
            return .level2
        }
        return queueLiveStabilization
    }

    /// 照片档 Live 已取消（Fu 定版，续批二十清死代码）：
    /// 入口保留防旧调用，恒关不请求麦克风、不探针重配。
    /// Live 只在独立 Live 相机档（环形缓冲合成）。
    func setLivePhotoEnabled(_ enabled: Bool) {
        if enabled {
            BootLog.write("setLivePhotoEnabled ignored: photo live removed")
        }
        livePhotoEnabled = false
    }

    // MARK: 4K120 Writer 管线

    private var queueUsesWriter120: Bool {
        queueVideoMode && !queueLiveMode && queueVideoFormat == .uhd120
    }
    /// writer 是否已武装/录制（writerQueue 状态的跨队列只读探针）
    private var isWriter120Active: Bool {
        writerQueue.sync { writer120Pending != nil || writer120 != nil }
    }
    /// 当前录制输出就绪判定（会话队列）：120 认 writer 数据
    /// 输出，其余认 movieOutput，守卫口径与实际录制一致。
    private var recordOutputReady: Bool {
        if queueUsesWriter120 {
            return session.outputs.contains(writerVideoOutput)
                && (writerVideoOutput.connection(with: .video)?.isEnabled ?? false)
        }
        return session.outputs.contains(movieOutput)
            && (movieOutput.connection(with: .video)?.isEnabled ?? false)
    }
    /// 收敛录制输出集合（调用方已 beginConfiguration）：
    /// 纯视频 120 只挂 writerVideoOutput（不与 movieOutput
    /// 双挂抢 4K120 带宽），其余纯视频只挂 movieOutput，
    /// Live/照片两者都卸。writerAudioOutput 与麦克风输入
    /// 在进视频/切档事务里由 ensureRecordingAudioInput
    /// 一并挂（续批三十七：录制瞬间分两次 commit、中间态
    /// 音频输入无音频输出，_validateAudioConfiguration
    /// 抛 NSException 闪退，崩溃日志坐实）。
    private func reconcileRecordOutputs(video: Bool, live: Bool,
                                        format: VideoFormatOption) {
        let wantWriter = video && !live && format == .uhd120
        let wantMovie = video && !live && format != .uhd120
        if wantWriter {
            if session.outputs.contains(movieOutput) {
                session.removeOutput(movieOutput)
            }
            if !session.outputs.contains(writerVideoOutput) {
                if session.canAddOutput(writerVideoOutput) {
                    session.addOutput(writerVideoOutput)
                } else {
                    BootLog.write("writer120 videoOutput canAdd=false outputs=\(session.outputs.map { String(describing: type(of: $0)) })")
                }
            }
        } else {
            if session.outputs.contains(writerVideoOutput) {
                session.removeOutput(writerVideoOutput)
            }
            if session.outputs.contains(writerAudioOutput) {
                session.removeOutput(writerAudioOutput)
            }
            if wantMovie, !session.outputs.contains(movieOutput) {
                if session.canAddOutput(movieOutput) {
                    session.addOutput(movieOutput)
                } else {
                    BootLog.write("setPipelineMode movieOutput canAdd=false outputs=\(session.outputs.map { String(describing: type(of: $0)) })")
                }
            }
            if !wantMovie, session.outputs.contains(movieOutput) {
                session.removeOutput(movieOutput)
            }
        }
    }
    /// 120 数据输出定版（applyVideoFormat 后、事务内）：
    /// 全尺寸帧（deliversPreviewSized 关）、HDR 用 x420
    /// 10-bit 并保留动态 HDR 元数据附件（Apple 文档：
    /// DataOutput+AssetWriter 录 HDR 须开此开关，writer
    /// 压缩设置同步 PreserveDynamicHDRMetadata），SDR 用
    /// 420 8-bit 原生像素不经 BGRA 转换。目标格式不在
    /// available 内不硬设（抛异常面），记日志走系统默认。
    private func configureWriter120Output() {
        guard queueUsesWriter120,
              session.outputs.contains(writerVideoOutput) else { return }
        writerVideoOutput.alwaysDiscardsLateVideoFrames = true
        writerVideoOutput.automaticallyConfiguresOutputBufferDimensions = false
        writerVideoOutput.deliversPreviewSizedOutputBuffers = false
        // preservesDynamicHDRMetadata iOS 26 起（部署目标
        // 17.0 须守卫）；旧系统无此开关，HDR 元数据附件
        // 不保留，writer 侧压缩设置仍照常下发。
        var preservesHDR = false
        if #available(iOS 26.0, *) {
            writerVideoOutput.preservesDynamicHDRMetadata =
                queueVideoHDRMode != .sdr
            preservesHDR = writerVideoOutput.preservesDynamicHDRMetadata
        }
        let target: OSType = queueVideoHDRMode != .sdr
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let current = (writerVideoOutput.videoSettings[
            kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?
            .uint32Value
        if current != target {
            if writerVideoOutput.availableVideoPixelFormatTypes.contains(target) {
                writerVideoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: target]
            } else {
                BootLog.write("writer120 pixelFormat unavailable target=\(target) available=\(writerVideoOutput.availableVideoPixelFormatTypes)")
            }
        }
        writerVideoOutput.setSampleBufferDelegate(self, queue: writerQueue)
        writerAudioOutput.setSampleBufferDelegate(self, queue: writerQueue)
        BootLog.write("writer120 configured hdrMode=\(queueVideoHDRMode) pixelFormat=\(target) preservesHDR=\(preservesHDR)")
    }

    // MARK: 配置

    private func configure() {
        guard !isConfigured else { return }
        isConfigured = true
        BootLog.write("configure begin")
        session.beginConfiguration()
        // 拍照 .photo；视频 .inputPriority 手动选 format
        // （.high 预设上限 1080p，与 4K format 冲突会抛异常
        // 闪退/选不到格式，是切视频闪退与无法录制根源之一）。旧版恒
        // .inputPriority 再手动挑大视频流 format，Live 在
        // 三档像素下都可能被管线判不支持。
        session.sessionPreset = queueVideoMode ? .inputPriority : .photo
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
        // 全尺寸视频流与 Live 抢管线资源。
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
        // 这里只是初始 format；Live 真支持与否不在此处下结论——
        // 旧逻辑在此探针、之后才设 maxPhotoQualityPrioritization/防抖，
        // 24/48MP 档探针结果会被最终配置推翻（三档都报不支持的根源之一）。
        // 最终探针与降级搜索统一在 commit 后、startRunning 前的
        // reconcilePhotoFeatures 里做（Apple 建议 Live/高分辨率在
        // startRunning 前开启，避免运行中重配打断管线）。
        applyPhotoTier(device: device, reason: "configure")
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
            reconcileRecordOutputs(video: true, live: queueLiveMode,
                                   format: queueVideoFormat)
            let result = applyVideoFormat(queueVideoFormat,
                                          hdrAllowed: !queueLiveMode)
            configureWriter120Output()
            if !queueLiveMode {
                ensureRecordingAudioInput(reason: "configure")
            }
            applyConnectionSettings()
            if !result.supported || !result.hdr {
                DispatchQueue.main.async {
                    self.onVideoMessage?(!result.supported
                        ? "当前镜头不支持 \(self.queueVideoFormat.label)，请换档位或镜头"
                        : "当前镜头/格式不支持 HDR 视频，已用 SDR 录制")
                }
            }
        }
        // 防抖只属于 Live 相机；纯视频/照片恒关所有连接，
        // 不让旧 Live 档位残留到原生视频管线。
        // 续批二十三：不再禁用 photo 连接（isEnabled=false
        // 会在输出卸下/重挂后残留，回照片连接仍禁用）；
        // 纯视频下方整组卸下输出即可
        applyStabilization(effectiveStabilization, notify: false)
        if queueVideoMode && !queueLiveMode {
            if session.outputs.contains(photoOutput) {
                session.removeOutput(photoOutput)
            }
            if session.outputs.contains(videoOutput) {
                session.removeOutput(videoOutput)
            }
        }
        session.commitConfiguration()
        applyExposureBiasToDevice(force: true)
        // 最终配置（format/maxPhotoDimensions/防抖/质量优先/输出集合
        // 全部定版）下探针 Live，不支持则自动降档搜索真支持配置；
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
        let videoReady = self.queueVideoMode && !self.queueLiveMode
            && self.session.isRunning && self.device != nil
            && !self.session.inputs.isEmpty
            && self.recordOutputReady
        BootLog.write("configure videoReady=\(videoReady) video=\(self.queueVideoMode) live=\(self.queueLiveMode) inputs=\(self.session.inputs.count) outputs=\(self.session.outputs.map { String(describing: type(of: $0)) })")
        DispatchQueue.main.async {
            self.isRunning = self.session.isRunning
            self.state = self.session.isRunning ? .running : .failed("相机启动失败")
            // 冷启动直点视频：configure 时一并完成视频管线，
            // 就绪态在此发布（仍在纯视频模式才生效）
            if self.isVideoMode, !self.isLiveMode {
                self.videoPipelineReady = videoReady
            }
        }
    }

    /// 一个 (format, maxPhotoDimensions) 候选。Live 支持没有
    /// per-format 属性可查（isLivePhotoCaptureSupported 只在
    /// AVCapturePhotoOutput 上，反映当前会话最终配置），
    /// 只能逐个激活实测。
    private struct FormatCandidate {
        var format: AVCaptureDevice.Format
        var dim: CMVideoDimensions
        var score: Double
        /// 该 format 是否支持强防抖（cinematicExtended，或 iOS 18+
        /// 的 cinematicExtendedEnhanced）：Live 防抖优先搜索的
        /// 入场条件，不支持的 format 再高像素也不试。
        var strongStabilizationCapable: Bool {
            if format.isVideoStabilizationModeSupported(.cinematicExtended) {
                return true
            }
            // Enhanced 为 iOS 18+，部署目标 iOS 17 必须可用性判断
            if #available(iOS 18.0, *) {
                return format.isVideoStabilizationModeSupported(
                    .cinematicExtendedEnhanced)
            }
            return false
        }
    }

    /// 按像素档位生成候选：在带可用视频流（预览/Live 需要 ≥1280×720）
    /// 的 format 里，找 supportedMaxPhotoDimensions 与目标像素最接近
    /// 的组合，按评分升序。48MP 档对应 8064×6048，24MP 对应
    /// 5712×4284 一类，12MP 对应 4032×3024。
    private static func formatCandidates(
        device: AVCaptureDevice, resolution: PhotoResolution)
        -> [FormatCandidate] {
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
                // Live 只在原生拍照型 format 上可靠：4:3 视频流、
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
            // 防抖优先：同等条件下支持强防抖的 format 排前，
            // 初始 format/搜索都先试能让 Live 防抖真生效的
            if $0.strongStabilizationCapable != $1.strongStabilizationCapable {
                return $0.strongStabilizationCapable
            }
            return $0.score < $1.score
        }
        return scored
    }

    /// 激活一个候选：activeFormat + SDR/sRGB +
    /// maxPhotoDimensions 全部设完才返回，调用方在此之后探针
    /// isLivePhotoCaptureSupported 才是最终配置结论（旧逻辑
    /// 探针在 maxPhotoDimensions 之前，24/48MP 档结论会被
    /// 推翻）。会话队列调用，调用方负责 begin/commit。返回成功与否。
    @discardableResult
    private static func applyCandidate(_ candidate: FormatCandidate,
                                       to device: AVCaptureDevice,
                                       photoOutput: AVCapturePhotoOutput)
        -> Bool {
        do {
            try device.lockForConfiguration()
            if device.activeFormat != candidate.format {
                device.activeFormat = candidate.format
            }
            // 光圈景深恢复：不清 activeDepthDataFormat，
            // 深度交付由 photoOutput/settings 层按光圈开关控制
            // 预览与成片一致：强制 SDR + sRGB 视频帧。
            // 默认 automaticallyAdjustsVideoHDREnabled=true，夜间系统会自动开
            // 视频 HDR，帧是 HLG/线性编码；CIImage 按 sRGB gamma 解码会二次
            // 解码 → 暗部压死、高光溢出、红色过饱和（真机预览严重过曝发红，
            // 而照片走 Smart HDR 成片正常）。关掉视频 HDR 并锁定 sRGB 后，
            // 预览帧与成片（renderJPEG 输出 DeviceRGB）同一色彩编码。
            // 照片 HDR 不受影响：仍由 photoQualityPrioritization=.quality 决定。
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

    /// 按像素档位选 format 并激活（续批二十：照片档 Live
    /// 死探针已删，不再逐个候选试 Live 支持）。返回实际
    /// 生效尺寸，nil 表示该设备达不到（调用方负责回退）。
    @discardableResult
    private static func applyFormat(to device: AVCaptureDevice,
                                    photoOutput: AVCapturePhotoOutput,
                                    resolution: PhotoResolution)
        -> CMVideoDimensions? {
        let scored = formatCandidates(device: device,
                                      resolution: resolution)
        guard let best = scored.first else { return nil }
        guard applyCandidate(best, to: device,
                             photoOutput: photoOutput) else {
            return nil
        }
        BootLog.write("applyFormat colorSpace=\(device.activeColorSpace.rawValue) videoHDR=\(device.isVideoHDREnabled) maxPhoto=\(best.dim.width)x\(best.dim.height) device=\(device.deviceType.rawValue) tier=\(resolution.label)")
        return best.dim
    }

    /// 镜头像素上限档：48MP 只给后置主摄（wideAngle）；
    /// 超广角/长焦/前置封顶 24MP 再逐档回退（达不到
    /// 24 自动 12）。偏好档不改，切回主摄恢复 48。
    private static func tierCap(for device: AVCaptureDevice)
        -> PhotoResolution {
        device.position == .back
            && device.deviceType == .builtInWideAngleCamera
            ? .mp48 : .mp24
    }

    /// 按当前镜头重申像素档（会话队列、调用方 begin/commit
    /// 内）：偏好档先按镜头上限钳制，达不到逐档回退可达
    /// 最高档，actualPhotoTier 与 maxPhotoDimensions 同步
    /// 更新并记日志。换镜头/退视频/切档/拍照兜底共用，
    /// 杜绝旧版 actualPhotoTier 残留旧镜头档位、maxPhoto
    /// 已被视频 format/回退冲成 12MP 却因「档位没变」
    /// 不重配、切回 1/2/5x 仍卡 12MP。
    @discardableResult
    private func applyPhotoTier(device: AVCaptureDevice,
                                reason: String) -> PhotoResolution {
        let cap = Self.tierCap(for: device)
        let wanted = PhotoResolution(
            rawValue: min(queueResolution.rawValue, cap.rawValue))
            ?? .mp12
        var tiers = [wanted]
        for fallback in [PhotoResolution.mp24, .mp12]
        where fallback.rawValue < wanted.rawValue {
            tiers.append(fallback)
        }
        for tier in tiers {
            if let dim = Self.applyFormat(
                to: device, photoOutput: photoOutput,
                resolution: tier) {
                actualPhotoTier = tier
                BootLog.write("photoTier reason=\(reason) device=\(device.deviceType.rawValue) pos=\(device.position.rawValue) pref=\(queueResolution.label) cap=\(cap.label) actual=\(tier.label) dim=\(dim.width)x\(dim.height)")
                return tier
            }
        }
        // 全档达不到（异常设备）：保留现 maxPhoto 不硬设
        // 不支持尺寸，actual 按现尺寸就近标注供日志定位
        let dim = photoOutput.maxPhotoDimensions
        BootLog.write("photoTier FAILED reason=\(reason) device=\(device.deviceType.rawValue) pref=\(queueResolution.label) cap=\(cap.label) keptDim=\(dim.width)x\(dim.height)")
        return actualPhotoTier
    }

    /// 现 maxPhotoDimensions 是否与 actualPhotoTier 相符
    /// （像素偏差 >20% 视为被冲掉）：拍照/变焦兜底据此
    /// 自愈重申，不再只信 actualPhotoTier 记忆值。
    private var photoTierDimMismatch: Bool {
        guard session.outputs.contains(photoOutput) else { return false }
        let dim = photoOutput.maxPhotoDimensions
        let pixels = Double(dim.width) * Double(dim.height)
        guard pixels > 0 else { return true }
        return abs(pixels - actualPhotoTier.targetPixels)
            / actualPhotoTier.targetPixels > 0.2
    }

    // MARK: 照片最终配置（深度交付）

    /// photoLive 连接当前 active 防抖（无连接/不支持恒 off，
    /// 仅日志/信息展示；照片档防抖定版关闭）。
    private var photoLiveActiveStabilizationMode: AVCaptureVideoStabilizationMode {
        guard let conn = photoOutput.connection(with: .video),
              conn.isVideoStabilizationSupported else { return .off }
        return conn.activeVideoStabilizationMode
    }

    /// 光圈深度/抠图交付配置（会话队列、begin/commit 内调用）：
    /// ƒ<16 才开，关时恒关不占资源；支持性逐项查，不支持
    /// 静默降级。语义 matte 只启用 available 的
    /// hair/skin/teeth/glasses（sky 无关不启用），回调并入
    /// portrait 保护补边缘；无 portrait 时不单独成掩膜。
    /// 续批二十从旧 Live 探针抽出保留——删探针不能删深度。
    private func configureDepthDelivery() {
        let wantDepth = apertureValue < 15.9
        photoOutput.isDepthDataDeliveryEnabled =
            wantDepth && photoOutput.isDepthDataDeliverySupported
        photoOutput.isPortraitEffectsMatteDeliveryEnabled =
            wantDepth && photoOutput.isPortraitEffectsMatteDeliverySupported
        let usefulSemantic: [AVSemanticSegmentationMatte.MatteType] =
            [.hair, .skin, .teeth, .glasses]
        photoOutput.enabledSemanticSegmentationMatteTypes = wantDepth
            ? usefulSemantic.filter {
                photoOutput.availableSemanticSegmentationMatteTypes
                    .contains($0)
            }
            : []
    }

    /// 照片配置定版（会话队列调用，自带 begin/commit）：
    /// 照片档 Live 已取消（Fu 定版），续批二十删最高 54 次
    /// Live 探针搜索/麦克风挂载/防抖重申死代码。这里只做
    /// 仍需要的定版：像素档 format（档位变化或 forceSearch
    /// 时应用，达不到逐档回退并以 actualPhotoTier 明示）、
    /// ProRAW 同步、质量优先、Live 恒关、深度交付、连接
    /// 方向、照片防抖恒关。返回值恒 false（照片不拍 Live，
    /// 调用方 expectingLive 随之恒 false）。
    @discardableResult
    private func reconcilePhotoFeatures(reason: String, notify: Bool,
                                        forceSearch: Bool) -> Bool {
        guard isConfigured, !queueVideoMode, !isReconciling,
              let currentDevice = device,
              session.outputs.contains(photoOutput) else {
            BootLog.write("reconcile skip reason=\(reason) configured=\(isConfigured) video=\(queueVideoMode) photoInSession=\(session.outputs.contains(photoOutput))")
            return false
        }
        isReconciling = true
        defer { isReconciling = false }
        BootLog.write("reconcile begin reason=\(reason) resolution=\(queueResolution.label) actualTier=\(actualPhotoTier.label) raw=\(queueRawEnabled) device=\(currentDevice.deviceType.rawValue)")
        session.beginConfiguration()
        if session.sessionPreset != .photo {
            session.sessionPreset = .photo
        }
        // 照片档不用麦克风：摘掉视频/Live 残留音频输入不亮橙点
        if let audioInput {
            session.removeInput(audioInput)
            self.audioInput = nil
        }
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = queueRawEnabled
        }
        // 像素档应用：切档/强制刷新/实际档与偏好（按镜头
        // 上限钳制后）不符/maxPhotoDimensions 已被冲掉
        // （视频 format、换镜头回退残留 12MP）任一成立即
        // 重申；全相符才走快速路径不加延迟。旧版只比
        // actualPhotoTier 记忆值，记忆与实际尺寸脱节时
        // 拍照兜底不重配，卡 12MP 自愈不了。
        let cap = Self.tierCap(for: currentDevice)
        let wantedTier = min(queueResolution.rawValue, cap.rawValue)
        if forceSearch || actualPhotoTier.rawValue != wantedTier
            || photoTierDimMismatch {
            applyPhotoTier(device: currentDevice,
                           reason: "reconcile:\(reason)")
        }
        photoOutput.maxPhotoQualityPrioritization = .quality
        photoOutput.isLivePhotoCaptureEnabled = false
        configureDepthDelivery()
        applyConnectionSettings()
        applyStabilization(.off, notify: false, quiet: true)
        session.commitConfiguration()
        DispatchQueue.main.async {
            self.liveStabilizationUnavailable = false
        }
        publishPhotoFeatureState()
        applyExposureBiasToDevice()
        BootLog.write("reconcile end reason=\(reason) tier=\(actualPhotoTier.label) depth=\(photoOutput.isDepthDataDeliveryEnabled) matte=\(photoOutput.isPortraitEffectsMatteDeliveryEnabled) semantic=\(photoOutput.enabledSemanticSegmentationMatteTypes.count)")
        return false
    }

    private func publishPhotoFeatureState() {
        // 纯视频 photoOutput 已卸下：不读卸下输出状态，
        // Live 支持恒发布 false（回照片 reconcile 重探）
        let live = session.outputs.contains(photoOutput)
            && photoOutput.isLivePhotoCaptureSupported
        DispatchQueue.main.async {
            self.livePhotoSupported = live
        }
    }

    /// 设备最高可达像素 + RAW/ProRAW 支持情况（会话队列调用，结果发布到主线程）
    private func refreshCapabilities(device: AVCaptureDevice) {
        // 48MP 只给主摄：非主摄 availableMaxMP 按 24 封顶，
        // UI 档位置灰与 applyPhotoTier 上限口径一致
        let capPixels = Self.tierCap(for: device).targetPixels * 1.2
        let maxPixels = min(device.formats
            .flatMap { $0.supportedMaxPhotoDimensions }
            .map { Double($0.width) * Double($0.height) }
            .max() ?? 0, capPixels)
        // photoOutput 卸下时（纯视频）不读其能力状态，
        // RAW 支持保留上次发布值不误报关闭
        let photoAttached = session.outputs.contains(photoOutput)
        let rawOK = photoAttached
            ? photoOutput.isAppleProRAWSupported
                || !photoOutput.availableRawPhotoPixelFormatTypes.isEmpty
            : rawSupported
        BootLog.write("capabilities maxMP=\(maxPixels / 1_000_000) rawSupported=\(rawOK) proRAW=\(photoAttached && photoOutput.isAppleProRAWSupported) photoAttached=\(photoAttached)")
        let format = device.activeFormat
        let isoLo = format.minISO, isoHi = format.maxISO
        let shLo = format.minExposureDuration.seconds
        let shHi = format.maxExposureDuration.seconds
        let curISO = device.iso
        let curShutter = device.exposureDuration.seconds
        DispatchQueue.main.async {
            self.availableMaxMP = maxPixels / 1_000_000
            self.rawSupported = rawOK
            if !rawOK { self.rawEnabled = false }
            if isoLo > 0, isoHi > isoLo { self.isoRange = isoLo...isoHi }
            if shLo > 0, shHi > shLo { self.shutterRange = shLo...shHi }
            if curISO > 0 { self.currentISO = curISO }
            if curShutter > 0 { self.currentShutterSeconds = curShutter }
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
            // 偏好档先更新，reconcile 在最终配置下探针 Live，
            // 该档不支持时自动降档搜索并以 actualPhotoTier 明示，
            // 不再出现「切了 24/48MP 但 Live 假支持」。
            self.queueResolution = target
            let liveOK = self.reconcilePhotoFeatures(
                reason: "setResolution", notify: false, forceSearch: true)
            let dim = self.photoOutput.maxPhotoDimensions
            let actualTier = self.actualPhotoTier
            // 防抖优先：实际档低于偏好可能是为保 Live 强防抖
            // 降的像素，如实明示；active 防抖档位一并报
            let stabActive = self.photoLiveActiveStabilizationMode
            let stabUnavailable = false
            DispatchQueue.main.async {
                self.isSwitchingResolution = false
                self.resolution = target
                let mp = Double(dim.width) * Double(dim.height) / 1_000_000
                var text = actualTier == target
                    ? String(format: "已切换 \(target.label)（%d×%d · %.0fMP）",
                             dim.width, dim.height, mp)
                    : "偏好 \(target.label)，当前实际 \(actualTier.label)（Live 约束，关 Live 恢复）"
                if liveOK { text += " · Live 开" }
                if stabUnavailable {
                    text += " · Live 防抖不可用"
                } else if liveOK, stabActive != .off {
                    text += " · 防抖\(LiveStabilizationLevel(mode: stabActive).label)"
                }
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
            // RAW 开：Live 让位恢复像素档；RAW 关：按 Live
            // 意图重新探针恢复（reconcile 内同步 ProRAW 开关，
            // 不残留翻转 supported）
            self.reconcilePhotoFeatures(reason: "setRawEnabled",
                                         notify: true, forceSearch: true)
        }
    }

    /// Live 档防抖开关（默认关、手动开；纯视频无此逻辑）
    func setLiveStabilization(_ level: LiveStabilizationLevel) {
        liveStabilization = level
        BootLog.write("setLiveStabilization \(level.label)")
        sessionQueue.async {
            self.queueLiveStabilization = level
            guard self.isConfigured, self.queueLiveMode else { return }
            self.applyStabilization(self.effectiveStabilization,
                                    notify: true, confirm: true)
        }
    }

    /// 由 Live 连接 active 防抖模式反查实际档并发布给顶栏图标。
    /// 纯视频/照片模式恒 off；恒认 active，绝不拿偏好/preferred
    /// 冒充。会话队列调用，返回实际档供 toast 核对。
    @discardableResult
    private func publishActualStabilization() -> LiveStabilizationLevel {
        let actual: LiveStabilizationLevel
        if queueLiveMode,
           let conn = videoOutput.connection(with: .video),
           conn.isVideoStabilizationSupported {
            actual = LiveStabilizationLevel(
                videoMode: conn.activeVideoStabilizationMode)
        } else {
            actual = .off
        }
        DispatchQueue.main.async { self.actualStabilization = actual }
        return actual
    }

    /// 把防抖应用到三条连接（会话队列调用）：
    /// 只有 Live 相机给预览连接上所选等级；纯视频模式原生
    /// 管线不要防抖、照片模式也不开，三条连接恒 off，
    /// 清掉切模式前可能残留的 preferred 档位。
    /// preferred 只在档位不同时才赋值，不打断已生效管线/
    /// Live 预录；调用方须保证开 Live 前先调本函数设定
    /// preferred（probe/reassert 已处理顺序）。
    /// actualStabilization 立即按 active 发布，0.5 秒后系统
    /// active 定版再复核发布一次（quiet=true 时跳过日志与
    /// 复核，供搜索探针高频调用；最终状态由 reconcile 末尾
    /// 非 quiet 调用发布）。notify=true 时 settled 后按
    /// active 实际档 toast（confirm=true 时无降级也确认）。
    /// 不改用户偏好档位，换镜头/格式后重新应用可能恢复。
    private func applyStabilization(_ level: LiveStabilizationLevel,
                                    notify: Bool, confirm: Bool = false,
                                    quiet: Bool = false) {
        // 续批二十三：卸下输出的连接不触碰（见
        // applyConnectionSettings 注释）
        let named: [(name: String, conn: AVCaptureConnection?)] = [
            ("preview", session.outputs.contains(videoOutput)
                ? videoOutput.connection(with: .video) : nil),
            ("photoLive", session.outputs.contains(photoOutput)
                ? photoOutput.connection(with: .video) : nil),
            ("movie", session.outputs.contains(movieOutput)
                ? movieOutput.connection(with: .video) : nil),
            ("writer120", session.outputs.contains(writerVideoOutput)
                ? writerVideoOutput.connection(with: .video) : nil),
        ]
        let existing = named.compactMap { item in
            item.conn.map { (name: item.name, conn: $0) }
        }
        guard !existing.isEmpty else {
            if !quiet {
                BootLog.write("stabilization: no connections yet, level=\(level.label) deferred")
            }
            DispatchQueue.main.async { self.actualStabilization = .off }
            return
        }
        for item in existing where item.conn.isVideoStabilizationSupported {
            let target: AVCaptureVideoStabilizationMode =
                queueLiveMode && item.name != "photoLive"
                ? level.videoMode : .off
            if item.conn.preferredVideoStabilizationMode != target {
                item.conn.preferredVideoStabilizationMode = target
            }
        }
        if !quiet {
            publishActualStabilization()
            for item in existing {
                BootLog.write("stabilization conn=\(item.name) supported=\(item.conn.isVideoStabilizationSupported) preferred=\(item.conn.preferredVideoStabilizationMode.rawValue) active=\(item.conn.activeVideoStabilizationMode.rawValue) selected=\(queueLiveStabilization.label) applied=\(level.label) videoMode=\(queueVideoMode) liveEnabled=\(queueLiveEnabled)")
            }
        }
        guard !quiet else { return }
        // 等系统把 active 档位定下来再复核发布，避免图标停在
        // 切换前的旧 active；期间切档/换模式/Live 开关变化
        // 则以最新一次应用的复核为准，不发布旧结果
        let selectedSnapshot = queueLiveStabilization
        let videoModeSnapshot = queueVideoMode
        let liveSnapshot = queueLiveEnabled
        sessionQueue.asyncAfter(deadline: .now() + 0.5) {
            guard self.queueLiveStabilization == selectedSnapshot,
                  self.queueVideoMode == videoModeSnapshot,
                  self.queueLiveEnabled == liveSnapshot else { return }
            let actual = self.publishActualStabilization()
            // active 可能在 commit 后延迟定版：settled 时同步
            // 修正不可用标志，避免探针瞬时读到 off 误报隐藏
            // 照片防抖已定版关闭，不再发布不可用标志
            BootLog.write("stabilization settled previewActive=\(self.videoOutput.connection(with: .video)?.activeVideoStabilizationMode.rawValue ?? -1) photoLiveActive=\(self.photoOutput.connection(with: .video)?.activeVideoStabilizationMode.rawValue ?? -1) movieActive=\(self.movieOutput.connection(with: .video)?.activeVideoStabilizationMode.rawValue ?? -1) actual=\(actual.label) selected=\(selectedSnapshot.label) videoMode=\(videoModeSnapshot)")
            guard notify else { return }
            let selected = selectedSnapshot
            let capped4K60 = self.queueLiveMode
                && self.queueVideoFormat == .uhd60
                && selected.rawValue > LiveStabilizationLevel.level2.rawValue
            DispatchQueue.main.async {
                if self.queueLiveMode, actual.rawValue < selected.rawValue {
                    BootLog.write("stabilization degraded selected=\(selected.label) actual=\(actual.label) capped4K60=\(capped4K60)")
                    self.onStabilizationMessage?(
                        capped4K60
                        ? "4K60 防抖最高二级，已按\(actual.label)生效"
                        : actual == .off
                            ? "当前镜头/格式防抖未生效（实际关闭）"
                            : "当前镜头/格式防抖最高\(actual.label)，已按\(actual.label)生效")
                } else if confirm, self.queueLiveMode {
                    self.onStabilizationMessage?(
                        level == .off ? "防抖已关闭" : "防抖\(actual.label)")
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
        // 纯视频 photoOutput 已卸下：不读卸下输出的
        // maxPhotoDimensions，保留上次文本（回照片刷新）
        guard session.outputs.contains(photoOutput) else {
            BootLog.write("updateMaxPhotoText skip: photoOutput detached")
            return
        }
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
        // 纯视频 photoOutput 已卸下：不跑拍照 format 探针
        // （会写卸下输出的 maxPhotoDimensions 并读 Live
        // 支持，且随后 applyVideoFormat 立刻覆盖 format，
        // 纯属隐患+浪费）；视频 format 在下方统一恢复，
        // 回照片时 reconcile 重新探针定版。
        if !session.outputs.contains(photoOutput) {
            BootLog.write("replaceInput skip photo format probe: photoOutput detached videoMode=\(queueVideoMode)")
        } else {
            // 换镜头必重申像素档并同步 actualPhotoTier
            // （旧版回退成功不更新 actual，切回主摄后
            // 记忆档与实际尺寸脱节、卡 12MP）
            let actual = applyPhotoTier(
                device: newDevice, reason: "replaceInput")
            if actual.rawValue < queueResolution.rawValue {
                DispatchQueue.main.async {
                    self.onResolutionMessage?("当前镜头最高 \(actual.label)，切回主摄恢复 \(self.queueResolution.label)")
                }
            }
        }
        refreshCapabilities(device: newDevice)
        applyConnectionSettings()
        // 视频模式换镜头后恢复视频 format（applyFormat 刚按拍照档位设过）
        if queueVideoMode {
            reconcileRecordOutputs(video: true, live: queueLiveMode,
                                   format: queueVideoFormat)
            let result = applyVideoFormat(queueVideoFormat, hdrAllowed: !queueLiveMode)
            configureWriter120Output()
            if queueLiveMode {
                ensureLiveAudioInput()
            } else {
                ensureRecordingAudioInput(reason: "replaceInput")
            }
            applyConnectionSettings()
            if !queueLiveMode, !result.supported || !result.hdr {
                DispatchQueue.main.async {
                    self.onVideoMessage?(!result.supported
                        ? "当前镜头不支持 \(self.queueVideoFormat.label)，请换档位或镜头"
                        : "当前镜头/格式不支持 HDR 视频，已用 SDR 录制")
                }
            }
        }
        // 换镜头后曝光补偿限位/实际值按新 device 重下发，
        // 手动 ISO/快门按新镜头区间钳制恢复
        lastExposureApplied = .nan
        applyExposureBiasToDevice(force: true)
        applyManualExposure()
        // 新镜头重新应用防抖：只有 Live 相机可开；纯视频/
        // 照片恒关。照片模式先关 Live 再设 preferred（顺序
        // 硬约束），随后 reconcile 搜索定版。
        if !queueVideoMode {
            photoOutput.isLivePhotoCaptureEnabled = false
        }
        applyStabilization(effectiveStabilization,
                           notify: queueLiveMode)
        session.commitConfiguration()
        // 拍照模式：新镜头最终配置下复核 Live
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
            self.publishFrameState()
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
            guard let device = self.device, value.isFinite else {
                return
            }
            // 物理镜头直选（景深虚拟 device 已砍）：入参即
            // 显示倍率，钳到 [1, min(format 上限, 10)]
            let target = min(max(value, 1),
                             min(device.activeFormat.videoMaxZoomFactor,
                                 10))
            if abs(target - self.lastZoomApplied) < 0.01 { return }  // 捏合高频回调合并
            self.lastZoomApplied = target
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = target
                device.unlockForConfiguration()
            } catch {}
            let display = self.currentUltraWide ? target * 0.5 : target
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
        // 录制中禁换物理镜头（样本尺寸突变会让 writer/
        // movie 管线异常）；同镜头 1/2/5x 变焦照常
        if isRecording, wantUltraWide != isUltraWideActive {
            BootLog.write("setDisplayZoom lens switch blocked while recording target=\(clampedTarget)")
            return
        }
        if wantUltraWide == isUltraWideActive {
            // 同镜头 1/2/5x 不换输入，但像素档可能已被
            // 视频 format/上一镜头回退冲成 12MP：先在会话
            // 队列核对尺寸、脱节即重申（FIFO 在 setZoom
            // 的异步块之前），相符零开销不重配
            sessionQueue.async {
                guard !self.queueVideoMode, self.isConfigured,
                      let device = self.device,
                      self.session.outputs.contains(self.photoOutput)
                else { return }
                let cap = Self.tierCap(for: device)
                let wanted = min(self.queueResolution.rawValue,
                                 cap.rawValue)
                if self.actualPhotoTier.rawValue != wanted
                    || self.photoTierDimMismatch {
                    self.session.beginConfiguration()
                    self.applyPhotoTier(
                        device: device, reason: "setDisplayZoom")
                    self.session.commitConfiguration()
                    self.updateMaxPhotoText()
                }
            }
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
            // 变焦设在当前 device 上（replaceInput 后 device
            // 已是新镜头），物理镜头无 wideFactor 换算
            guard let activeDevice = self.device else { return }
            let factor = wantUltraWide
                ? clampedTarget / 0.5 : clampedTarget
            let clamped = min(max(factor, 1.0),
                              min(activeDevice.activeFormat.videoMaxZoomFactor,
                                  10))
            do {
                try activeDevice.lockForConfiguration()
                activeDevice.videoZoomFactor = clamped
                activeDevice.unlockForConfiguration()
            } catch {}
            self.lastZoomApplied = clamped
            let display = wantUltraWide ? clamped * 0.5 : clamped
            self.queueDisplayZoom = display
            DispatchQueue.main.async { self.zoom = display }
        }
    }

    /// 曝光补偿入口（UI 滑杆 ±2）：先钳 UI 范围，再在会话
    /// 队列按当前 device 的 min/maxExposureTargetBias 取交集
    /// 钳制后下发，并发布实际值与可用范围。NaN/无穷直接
    /// 丢弃（硬设会抛异常）；相机未就绪时先记偏好，configure/
    /// 换镜头/format 变化后由 applyExposureBiasToDevice 补下发，
    /// 不再出现「滑杆动了但设备没吃到」。
    func setExposureBias(_ value: Float) {
        guard value.isFinite else { return }
        let uiClamped = min(max(value, -2), 2)
        sessionQueue.async {
            self.queueExposureBias = uiClamped
            self.applyExposureBiasToDevice(force: true)
        }
    }

    /// 把 queueExposureBias 下发到当前 device（会话队列调用）：
    /// 钳制到设备限位与 ±2 的交集，发布 exposureBias 与
    /// exposureBiasLimits；完成回调再按 device 实际
    /// exposureTargetBias 校正发布值（系统可能微调）。
    /// 发布曝光补偿（主线程合并）：与当前发布值差 <0.005
    /// 不重复发布，滑杆高频拖动不刷爆 SwiftUI；差值达到
    /// 显示精度（0.1）百分之一即发布，参数仍立即生效。
    private func publishExposureBias(_ value: Float) {
        DispatchQueue.main.async {
            if abs(self.exposureBias - value) >= 0.005 {
                self.exposureBias = value
            }
        }
    }

    private func applyExposureBiasToDevice(force: Bool = false) {
        guard let device else {
            publishExposureBias(queueExposureBias)
            return
        }
        let lower = max(device.minExposureTargetBias, -2)
        let upper = min(device.maxExposureTargetBias, 2)
        guard lower <= upper else { return }
        let clamped = min(max(queueExposureBias, lower), upper)
        queueExposureBias = clamped
        DispatchQueue.main.async {
            self.exposureBiasLimits = lower...upper
        }
        // 油润 -0.3EV 只叠加到设备下发值：用户滑杆值
        // queueExposureBias/发布值不变（滑杆不跳、切走
        // 预设即恢复），EXIF 读 device 实际值如实含偏移。
        // 手动 ISO/快门 custom 曝光时 setExposureTargetBias
        // 本就不参与测光，偏移自然不生效，不强改手动值。
        // 偏移只限照片模式：切视频/Live 原生管线不带
        // -0.3（setPipelineMode 切模式时重下发撤销/恢复）
        let deviceBias = min(max(clamped
            + (queueOilyPreset && !queueVideoMode
                ? Self.oilyExposureOffsetEV : 0),
            lower), upper)
        if !force, abs(deviceBias - lastExposureApplied) < 0.01 {
            publishExposureBias(clamped)
            return
        }
        lastExposureApplied = deviceBias
        do {
            try device.lockForConfiguration()
            device.setExposureTargetBias(deviceBias) { _ in }
            device.unlockForConfiguration()
            BootLog.write("exposureBias user=\(clamped) device=\(deviceBias) oily=\(queueOilyPreset) video=\(queueVideoMode)")
        } catch {
            lastExposureApplied = .nan
            BootLog.write("applyExposureBias lock failed: \(error)")
        }
        publishExposureBias(clamped)
    }

    // MARK: 手动 ISO / 快门（曝光面板）

    func setManualISO(_ value: Float?) {
        if let value, !value.isFinite { return }
        manualISO = value
        sessionQueue.async {
            self.queueManualISO = value
            self.applyManualExposure()
        }
    }

    func setManualShutter(seconds: Double?) {
        if let seconds, !seconds.isFinite || seconds <= 0 { return }
        manualShutterSeconds = seconds
        sessionQueue.async {
            self.queueManualShutterSeconds = seconds
            self.applyManualExposure()
        }
    }

    /// 双击恢复全自动：ISO/快门回连续自动测光，EV 补偿保留
    func resetManualExposure() {
        manualISO = nil
        manualShutterSeconds = nil
        sessionQueue.async {
            self.queueManualISO = nil
            self.queueManualShutterSeconds = nil
            self.applyManualExposure()
        }
    }

    /// 下发手动曝光（会话队列）：任一手动即 custom 锁定
    /// ISO+快门（另一项取当前自动值定格）；全自动恢复
    /// continuousAutoExposure 并重申 EV 补偿。数值钳进
    /// 当前 format 的 ISO/曝光时长区间，换镜头/format 后
    /// 调用本函数即按新区间钳制恢复，不越界抛异常。
    private func applyManualExposure() {
        guard let device else { return }
        let format = device.activeFormat
        let isoLo = format.minISO, isoHi = format.maxISO
        let shLo = format.minExposureDuration.seconds
        let shHi = format.maxExposureDuration.seconds
        DispatchQueue.main.async {
            if isoLo > 0, isoHi > isoLo { self.isoRange = isoLo...isoHi }
            if shLo > 0, shHi > shLo { self.shutterRange = shLo...shHi }
            if device.iso > 0 { self.currentISO = device.iso }
            let cur = device.exposureDuration.seconds
            if cur > 0 { self.currentShutterSeconds = cur }
        }
        guard queueManualISO != nil || queueManualShutterSeconds != nil else {
            // 续批二十三：已是连续自动时不重复锁设备/重置
            // 曝光（applyVideoFormat 每次切视频都走到这里，
            // 无谓的设备重配面）；EV 补偿按需下发不强制
            if device.exposureMode != .continuousAutoExposure,
               device.isExposureModeSupported(.continuousAutoExposure) {
                do {
                    try device.lockForConfiguration()
                    device.exposureMode = .continuousAutoExposure
                    device.unlockForConfiguration()
                } catch {}
                lastExposureApplied = .nan
                applyExposureBiasToDevice(force: true)
            } else {
                applyExposureBiasToDevice()
            }
            return
        }
        guard device.isExposureModeSupported(.custom) else {
            BootLog.write("manual exposure: custom unsupported")
            DispatchQueue.main.async {
                self.manualISO = nil
                self.manualShutterSeconds = nil
                self.onVideoMessage?("当前镜头不支持手动 ISO/快门")
            }
            queueManualISO = nil
            queueManualShutterSeconds = nil
            return
        }
        let iso = min(max(queueManualISO ?? device.iso, isoLo), isoHi)
        let seconds = min(max(queueManualShutterSeconds
                              ?? device.exposureDuration.seconds, shLo), shHi)
        // 定格另一项并发布钳制后实际值，滑杆与设备一致
        queueManualISO = iso
        queueManualShutterSeconds = seconds
        DispatchQueue.main.async {
            self.manualISO = iso
            self.manualShutterSeconds = seconds
            self.currentISO = iso
            self.currentShutterSeconds = seconds
        }
        do {
            try device.lockForConfiguration()
            device.setExposureModeCustom(
                duration: CMTime(seconds: seconds, preferredTimescale: 1000000),
                iso: iso, completionHandler: nil)
            device.unlockForConfiguration()
            BootLog.write("manual exposure iso=\(iso) shutter=\(seconds)")
        } catch {
            BootLog.write("manual exposure lock failed: \(error)")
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
                if self.queueManualISO == nil,
                   self.queueManualShutterSeconds == nil {
                    if device.isExposurePointOfInterestSupported {
                        device.exposurePointOfInterest = center
                    }
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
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
                if self.queueManualISO == nil,
                   self.queueManualShutterSeconds == nil {
                    if device.isExposurePointOfInterestSupported {
                        device.exposurePointOfInterest = devicePoint
                    }
                    if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    }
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
                    if self.queueManualISO == nil,
                       self.queueManualShutterSeconds == nil,
                       device.isExposureModeSupported(.continuousAutoExposure) {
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
        let wantLive = false   // 照片档不拍 Live（Fu 定版）
        // Live 录音会把自播咔嚓声录进去（Fu 真机反馈）：Live
        // 开时不播快门声，环境声照常录；非 Live 照常咔嚓。
        if shutterSound && !wantLive { AudioServicesPlaySystemSound(1108) }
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
            // 拍照前兜底重配一次：最终配置探针 Live，已满足
            // 走快速路径不加延迟；被其他路径（换镜头/视频模式/
            // 防抖）冲掉时在此搜回真支持配置，不假装支持。
            let liveReady = self.reconcilePhotoFeatures(
                reason: "capturePhoto", notify: false, forceSearch: false)
            self.applyConnectionSettings()   // 照片/Live 连接方向=拍摄瞬间设备方向
            // 拍摄前只发布 active 实际档，不再改 preferred：
            // reconcile 已在开 Live 前定版，临拍改 preferred
            // 会打断 Live 预录/翻转 Live 支持
            self.publishActualStabilization()
            BootLog.write("capture stabilization live=\(liveReady) photoLiveActive=\(self.photoLiveActiveStabilizationMode.rawValue) previewActive=\(self.videoOutput.connection(with: .video)?.activeVideoStabilizationMode.rawValue ?? -1)")
            // 原生/油润/胶片采集口径明示：三者恒 .quality
            // 最高融合不降档（降档曾致油润画质差一截）；
            // 区别只在油润设备曝光 -0.3EV（见
            // applyExposureBiasToDevice）与后处理去锐化
            // （FilmProcessor originalMode&&!sharpening）。
            BootLog.write("capture preset=\(self.queueOilyPreset ? "oily" : self.queueOriginalMode ? "native" : "film") tier=\(self.actualPhotoTier.label) pref=\(self.queueResolution.label) maxPhoto=\(self.photoOutput.maxPhotoDimensions.width)x\(self.photoOutput.maxPhotoDimensions.height) device=\(self.device?.deviceType.rawValue ?? "nil") zoom=\(self.queueDisplayZoom)")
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
            // Live 降档搜索时可能已降上限），按上限钳制。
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
            self.pendingRawData = nil
            self.pendingLiveURL = nil
            self.expectingRaw = rawFormat != nil
            // 闪光灯与 Live 互斥（系统行为）：开闪时不期待 Live
            // 配对视频，避免等满 10 秒超时
            let flashBlocksLive = flash != .off
            self.expectingLive = wantLive && liveReady && !flashBlocksLive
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
            // 光圈景深：ƒ<16 且输出层已开交付时 settings 同步开；
            // 不嵌入深度数据（只取来虚化，不进文件）
            let wantDepth = self.apertureValue < 15.9
            settings.isDepthDataDeliveryEnabled =
                wantDepth && self.photoOutput.isDepthDataDeliveryEnabled
            settings.embedsDepthDataInPhoto = false
            settings.isPortraitEffectsMatteDeliveryEnabled =
                wantDepth
                && self.photoOutput.isPortraitEffectsMatteDeliveryEnabled
            // matte 只取来虚化、不嵌入文件：embeds 恒关。
            // 尤其 portrait matte 嵌入要求深度也嵌入，深度
            // embeds 已关时若此处默认开，系统校验可能把
            // portrait 交付一并自动关掉（matte 拿不到）。
            settings.embedsPortraitEffectsMatteInPhoto = false
            settings.embedsSemanticSegmentationMattesInPhoto = false
            // settings 语义类型恒为 output 已启用 ∩ available
            // 的子集（超集会被系统校验拒绝/自动清空）；
            // 光圈关恒空。output 层已按 available 过滤，
            // 这里再交一次防 format 切换后 available 变化。
            settings.enabledSemanticSegmentationMatteTypes =
                wantDepth
                ? self.photoOutput.enabledSemanticSegmentationMatteTypes
                    .filter {
                        self.photoOutput
                            .availableSemanticSegmentationMatteTypes
                            .contains($0)
                    }
                : [AVSemanticSegmentationMatte.MatteType]()
            BootLog.write("capture aperture=\(self.apertureValue) depth=\(settings.isDepthDataDeliveryEnabled) matte=\(settings.isPortraitEffectsMatteDeliveryEnabled) semantic=\(settings.enabledSemanticSegmentationMatteTypes.count)")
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
            self.sessionQueue.asyncAfter(
                deadline: .now() + 10, execute: timeout)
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
                                    location: pendingLocation,
                                    metadata: still.metadata,
                                    hdrGainMapImage: pendingGainMapImage,
                                    hdrHeadroom: pendingHDRHeadroom,
                                    originalData: still.data,
                                    originalDataIsDisplayReady: pendingOriginalDisplayReady,
                                    focusPoint: lastFocusPoint,
                                    // 系统 Live 标识从静图 metadata
                                    // MakerApple 17 读回，保存时写回
                                    // 处理成片与配对视频对齐
                                    liveContentIdentifier: PhotoSaver
                                        .liveIdentifier(
                                            fromMetadata: still.metadata),
                                    depthImage: pendingDepthImage,
                                    matteImage: pendingMatteImage)
        pendingStill = nil
        pendingDepthImage = nil; pendingMatteImage = nil
        pendingGainMapImage = nil; pendingHDRHeadroom = 0
        pendingRawData = nil; pendingLiveURL = nil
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

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        // 4K120 writer 样本直通（writerQueue）：不建 CIImage、
        // 不改 PTS，实时 120 的关键就是原样 append
        if output === writerVideoOutput {
            appendWriter120Video(sampleBuffer)
            return
        }
        if output === writerAudioOutput {
            appendWriter120Audio(sampleBuffer)
            return
        }
        if output === audioOutput {
            guard frameStateSnapshot.liveMode else { return }
            let t = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            // liveRingAudio 锁保护（P0）：音频回调 append/
            // removeAll 与 captureLivePhoto 的 filter 快照、
            // clearLiveRing 的 removeAll 并发时数组不竞态
            stateLock.lock()
            liveRingAudio.append((t, sampleBuffer))
            liveRingAudio.removeAll { t - $0.time > 3.5 }
            stateLock.unlock()
            return
        }
        // 管线状态整包快照（P0）：帧队列只读快照，不逐
        // 字段跨线程读会话队列写的 queue* 副本
        let snap = frameStateSnapshot
        // 视频模式原生管线：预览走 AVCaptureVideoPreviewLayer
        // 直连会话，帧回调不做任何处理（不建 CIImage），
        // 帧率由 device 帧时长决定与录制档位天然一致。
        if snap.videoMode, !snap.liveMode { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // 输入色彩空间按管线状态判定，不逐帧拷贝附件字典
        // （120fps 下 CVBufferCopyAttachments 是纯浪费）：
        // applyVideoFormat 定版 HLG 时 queueVideoHDRActive
        // 同步置位，帧必为 HLG 10-bit；其余路径恒 sRGB。
        // 首帧仍读一次附件记日志核对状态与帧一致。
        let isHLG = snap.hdrActive
        let frameColorSpace = isHLG
            ? Self.hlgColorSpace : FilmProcessor.sRGBSpace
        var image = CIImage(cvPixelBuffer: pixelBuffer, options: [
            .colorSpace: frameColorSpace])
        if !loggedFirstFrameAttachments {
            loggedFirstFrameAttachments = true
            let attachments = CVBufferCopyAttachments(
                pixelBuffer, .shouldPropagate) as? [String: Any]
            BootLog.write("first frame pixelFormat=\(CVPixelBufferGetPixelFormatType(pixelBuffer)) hlg=\(isHLG) attachments=\(String(describing: attachments))")
        }
        // 前置镜像已在连接层做时帧已镜像，不再手动翻（防双重镜像）；不支持时才手动
        if snap.position == .front && snap.mirrorFront && !snap.previewMirrored {
            image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1)
                .translatedBy(x: -image.extent.width, y: 0))
        }
        // 前置横图模拟取景：中心裁 4:3 横构图，竖握所见即横图成片构图。
        // 仅拍照模式（视频 movie 不裁，避免取景与录制不一致）。
        if snap.frontLandscapeSim && snap.position == .front && !snap.videoMode {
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
        // 预览回调节流跟随档位：视频按所选 fps（30/60/120
        // 分别约 33/16/8ms，阈值留 10% 抖动余量不误杀源
        // 帧），照片/Live 60fps。device 帧时长已在
        // applyVideoFormat 按档位钳制下发，源帧率与档位
        // 一致，预览不再与录制帧率不匹配。参数变化下一帧
        // 即按新参数处理，立即生效。
        let frameTime = CMSampleBufferGetPresentationTimeStamp(
            sampleBuffer).seconds
        let previewFPS = snap.videoMode && !snap.liveMode
            ? snap.videoFormat.fps : 60
        let minInterval = 0.9 / max(previewFPS, 1)
        if frameTime - lastPreviewCallbackTime >= minInterval
            || frameTime < lastPreviewCallbackTime {
            lastPreviewCallbackTime = frameTime
            onFrame?(image)
        }
        if snap.liveMode {
            appendLiveRingFrame(image, time: frameTime)
        }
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
        let snap = frameStateSnapshot
        BootLog.write("photo oriented exif=\(String(describing: exifOrientation)) size=\(Int(oriented.extent.width))x\(Int(oriented.extent.height)) freshAngle=\(String(describing: pendingFreshCaptureAngle)) front=\(snap.position == .front) mirroredByConnection=\(snap.photoMirrored)")
        let manualMirror = snap.position == .front && snap.mirrorFront
            && !snap.photoMirrored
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
        // 光圈深度/抠图提取：辅助图与照片像素同为存储方向，
        // 照片已按 EXIF 转正（applyOrientationProperty），
        // 深度/portrait/语义 matte 必须同样 applyingExif-
        // Orientation 转正才对齐（Apple AVCam 同款做法；
        // 旧版只做方向兜底，EXIF=6/8 时 matte 横置被拉伸
        // 到竖图 extent，主体保护整体错位）。EXIF=1/缺失
        // （连接已旋转像素）时不转，再走下方兜底/镜像，
        // 与 oriented 的变换链保持一致、不双转。
        pendingDepthImage = nil; pendingMatteImage = nil
        let auxOrientation = exifOrientation.flatMap {
            (1...8).contains($0)
                ? CGImagePropertyOrientation(rawValue: UInt32($0))
                : nil
        }
        func orientAux(_ aux: CIImage) -> CIImage {
            var a = aux
            if (exifOrientation == nil || exifOrientation == 1),
               ci.extent.width > ci.extent.height,
               let fresh = pendingFreshCaptureAngle,
               fresh == 90 || fresh == 270 {
                a = a.oriented(forExifOrientation: fresh == 90 ? 6 : 8)
            }
            if manualMirror {
                a = a.transformed(
                    by: CGAffineTransform(scaleX: -1, y: 1)
                        .translatedBy(x: -a.extent.width, y: 0))
            }
            return a
        }
        if let depth = photo.depthData {
            var disparity = depth.converting(
                toDepthDataType: kCVPixelFormatType_DisparityFloat32)
            if let auxOrientation, auxOrientation != .up {
                disparity = disparity.applyingExifOrientation(
                    auxOrientation)
            }
            pendingDepthImage = orientAux(
                CIImage(cvPixelBuffer: disparity.depthDataMap))
        }
        if var matte = photo.portraitEffectsMatte {
            if let auxOrientation, auxOrientation != .up {
                matte = matte.applyingExifOrientation(auxOrientation)
            }
            pendingMatteImage = orientAux(
                CIImage(cvPixelBuffer: matte.mattingImage))
        }
        // 语义 matte（hair/skin/teeth/glasses）逐像素取
        // 最大值并入主体保护：补 portrait matte 发丝/皮肤
        // 边缘。无 portrait 时仅深度路径可用（只压 CoC
        // 保护局部，不单独生成伪 CoC 掩膜误虚身体）；
        // 无深度又无 portrait 时不用，静物走预览 Vision
        // 前景分割、成片深度路径，不混为一谈。
        var semanticMerged = 0
        if pendingMatteImage != nil || pendingDepthImage != nil {
            for type in [AVSemanticSegmentationMatte.MatteType.hair,
                         .skin, .teeth, .glasses] {
                guard var semantic =
                        photo.semanticSegmentationMatte(for: type)
                else { continue }
                if let auxOrientation, auxOrientation != .up {
                    semantic = semantic.applyingExifOrientation(
                        auxOrientation)
                }
                var semImage = orientAux(
                    CIImage(cvPixelBuffer: semantic.mattingImage))
                if let base = pendingMatteImage {
                    // 尺寸不一致时先等比对齐 base extent 再
                    // 取最大值，防合成 extent 漂移/错位
                    if semImage.extent != base.extent,
                       semImage.extent.width > 0,
                       semImage.extent.height > 0 {
                        semImage = semImage.transformed(
                            by: CGAffineTransform(
                                translationX: -semImage.extent.origin.x,
                                y: -semImage.extent.origin.y))
                            .transformed(by: CGAffineTransform(
                                scaleX: base.extent.width
                                    / semImage.extent.width,
                                y: base.extent.height
                                    / semImage.extent.height))
                            .transformed(by: CGAffineTransform(
                                translationX: base.extent.origin.x,
                                y: base.extent.origin.y))
                            .cropped(to: base.extent)
                    }
                    pendingMatteImage = semImage.applyingFilter(
                        "CIMaximumCompositing",
                        parameters: [kCIInputBackgroundImageKey: base])
                        .cropped(to: base.extent)
                } else {
                    pendingMatteImage = semImage
                }
                semanticMerged += 1
            }
        }
        BootLog.write("aperture aux depth=\(pendingDepthImage != nil) matte=\(pendingMatteImage != nil) semanticMerged=\(semanticMerged) exif=\(String(describing: exifOrientation)) depthSize=\(pendingDepthImage.map { "\(Int($0.extent.width))x\(Int($0.extent.height))" } ?? "-") matteSize=\(pendingMatteImage.map { "\(Int($0.extent.width))x\(Int($0.extent.height))" } ?? "-") photoSize=\(Int(oriented.extent.width))x\(Int(oriented.extent.height))")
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
        setPipelineMode(video: enabled, live: false)
    }

    /// Live 相机模式开关：视频管线（防抖真生效）+ 滤镜烘片段。
    /// 进入默认 4K30 SDR（滤镜按 sRGB 烘，HLG 会洗色），
    /// videoOutput 给全尺寸帧供静图/环形缓冲。
    func setLiveMode(_ enabled: Bool) {
        setPipelineMode(video: enabled, live: enabled)
    }

    private func setPipelineMode(video: Bool, live: Bool) {
        guard !isRecording, !isLiveSynthesizing else { return }
        guard video != isVideoMode || live != isLiveMode else { return }
        let wasVideoPipeline = isVideoMode
        pipelineGeneration += 1
        let generation = pipelineGeneration
        // 先占位后准备：就绪校验通过前 UI 不绑定预览层
        videoPipelineReady = false
        isVideoMode = video
        isLiveMode = live
        if !video && torchOn { setTorch(false) }
        if live { videoFormat = .uhd30 }
        BootLog.write("setPipelineMode video=\(video) live=\(live)")
        let format = live ? VideoFormatOption.uhd30 : videoFormat
        sessionQueue.async {
            self.queueVideoMode = video
            self.queueLiveMode = live
            self.queueVideoFormat = format
            self.publishFrameState()
            if !live { self.clearLiveRing() }
            guard self.isConfigured else {
                // 冷启动直点视频：相机尚未 configure，先占位
                // 并触发异步准备，configure 完成时按
                // queueVideoMode 一并挂 movie 输出并发布就绪
                BootLog.write("setPipelineMode deferred notConfigured video=\(video) live=\(live) gen=\(generation)")
                if video {
                    DispatchQueue.main.async { self.start() }
                }
                return
            }
            BootLog.write("setPipelineMode apply video=\(video) live=\(live) format=\(format.label) outputs=\(self.session.outputs.map { String(describing: type(of: $0)) }) preset=\(self.session.sessionPreset.rawValue)")
            self.session.beginConfiguration()
            // 续批二十三：先卸/挂输出再切 preset——旧顺序在
            // 48MP 拍照 format+photo/video 输出仍挂着时切
            // .inputPriority，preset 变更与手动 format/大输出
            // 组合提交是异常面；输出集合先收敛到目标管线，
            // preset 最后切（applyVideoFormat 前已生效）。
            // 纯视频原生管线（AVCam）：只留 movie+预览层，
            // 拍照/帧输出整组卸下——48MP photoOutput 与
            // 4K60 movie 同会话超管线带宽是闪退来源。
            // Live/照片档恢复两输出。
            if video && !live {
                if self.session.outputs.contains(self.photoOutput) {
                    self.session.removeOutput(self.photoOutput)
                }
                if self.session.outputs.contains(self.videoOutput) {
                    self.session.removeOutput(self.videoOutput)
                }
            } else {
                if self.session.canAddOutput(self.videoOutput) {
                    self.session.addOutput(self.videoOutput)
                }
                if self.session.canAddOutput(self.photoOutput) {
                    self.session.addOutput(self.photoOutput)
                }
                self.photoOutput.maxPhotoQualityPrioritization = .quality
            }
            // Live 全尺寸帧（静图 4K）；照片/视频预览小帧省管线。
            // 顺序硬约束：先关 automatically 再改 delivers。
            // 纯视频已卸下 videoOutput：卸下的输出不再触碰其
            // 配置（与 applyVideoFormat 写 videoSettings 同类
            // 隐患，真机打开视频即闪退嫌疑），回照片/Live
            // 重新挂上时本行自然补设。
            if self.session.outputs.contains(self.videoOutput) {
                self.videoOutput.automaticallyConfiguresOutputBufferDimensions = false
                self.videoOutput.deliversPreviewSizedOutputBuffers = !live
            }
            let targetPreset: AVCaptureSession.Preset =
                video ? .inputPriority : .photo
            if self.session.sessionPreset != targetPreset {
                self.session.sessionPreset = targetPreset
            }
            BootLog.write("setPipelineMode step=outputs+preset outputs=\(self.session.outputs.map { String(describing: type(of: $0)) }) preset=\(self.session.sessionPreset.rawValue)")
            if video {
                self.reconcileRecordOutputs(video: true, live: live,
                                            format: format)
                let result = self.applyVideoFormat(format, hdrAllowed: !live)
                self.configureWriter120Output()
                self.applyConnectionSettings()
                if live {
                    self.ensureLiveAudioInput()
                } else {
                    self.ensureRecordingAudioInput(
                        reason: "setPipelineMode")
                }
                DispatchQueue.main.async {
                    self.onVideoMessage?(live
                        ? self.liveStabilization == .off ? "Live 相机 · 点按照片长按 Live" : "Live 相机 · 防抖开 · 点按照片长按 Live"
                        : !result.supported
                        ? "当前镜头不支持 \(format.label)，请换档位或镜头"
                        : result.hdr
                        ? "视频模式 · HDR（Dolby Vision）"
                        : "当前镜头/格式不支持 HDR 视频，已用 SDR 录制")
                }
            } else {
                self.queueVideoHDRActive = false
                self.queueVideoHDRMode = .sdr
                DispatchQueue.main.async { self.videoHDRActive = false }
                // 退视频回拍照：预览帧回 32BGRA（HLG 10-bit
                // 只在视频 HDR 期间用，拍照管线按 sRGB BGRA）
                self.setPreviewPixelFormat(kCVPixelFormatType_32BGRA)
                self.reconcileRecordOutputs(video: false, live: false,
                                            format: format)
                if let audioInput = self.audioInput {
                    self.session.removeInput(audioInput)
                    self.audioInput = nil
                }
                if self.session.outputs.contains(self.audioOutput) {
                    self.session.removeOutput(self.audioOutput)
                }
                if self.session.outputs.contains(
                    self.writerAudioOutput) {
                    self.session.removeOutput(self.writerAudioOutput)
                }
                if let device = self.device {
                    // 退视频必重申像素档（视频 format 已冲掉
                    // maxPhotoDimensions）并同步 actualPhotoTier
                    self.applyPhotoTier(device: device,
                                        reason: "exitVideoMode")
                    self.refreshCapabilities(device: device)
                }
                self.applyConnectionSettings()
            }
            // 纯视频已卸下 photoOutput：卸下的输出不触碰
            // （同 videoOutput 隐患）；回照片重新挂上时
            // reconcile 探针会按最终配置重设 Live 开关。
            if self.session.outputs.contains(self.photoOutput) {
                self.photoOutput.isLivePhotoCaptureEnabled = false
            }
            self.applyStabilization(self.effectiveStabilization,
                                    notify: live)
            BootLog.write("setPipelineMode commit video=\(video) live=\(live) outputs=\(self.session.outputs.map { String(describing: type(of: $0)) }) supported=\(self.queueVideoFormatSupported)")
            self.session.commitConfiguration()
            BootLog.write("setPipelineMode committed running=\(self.session.isRunning)")
            if video, !live {
                // 守卫校验：输入、movieOutput 及其视频连接
                // 齐全才发布就绪，任一缺失保持占位并记日志
                // 定位卡在建输入/挂输出/连接哪一步
                let ready = self.device != nil
                    && !self.session.inputs.isEmpty
                    && self.recordOutputReady
                BootLog.write("videoPipeline ready=\(ready) gen=\(generation) inputs=\(self.session.inputs.count) writer120=\(self.queueUsesWriter120) recordOutputReady=\(self.recordOutputReady)")
                DispatchQueue.main.async {
                    guard generation == self.pipelineGeneration,
                          self.isVideoMode, !self.isLiveMode else { return }
                    self.videoPipelineReady = ready
                }
            }
            // 切模式重下发曝光：油润 -0.3 只在照片模式，
            // 进视频撤销、回照片恢复
            self.applyExposureBiasToDevice(force: true)
            if video {
                self.publishPhotoFeatureState()
            } else if wasVideoPipeline {
                // 点击路径收敛：不强制搜索（wantLive 恒
                // false 时 reconcile 走快速定版，见其内注释）
                self.reconcilePhotoFeatures(reason: "exitVideoMode",
                                             notify: true, forceSearch: false)
            }
            self.updateMaxPhotoText()
        }
    }

    /// Live 环形缓冲声音：已授权才挂麦克风输入，未授权静音合成不崩。
    /// 调用方已 beginConfiguration。续批三十七：先卸
    /// writerAudioOutput，绝不让两个音频数据输出同挂一支
    /// 麦克风（音频配置校验异常面）；audioOutput 挂不上时
    /// 连输入一起撤，提交的恒是合法音频配置。
    private func ensureLiveAudioInput() {
        if session.outputs.contains(writerAudioOutput) {
            session.removeOutput(writerAudioOutput)
        }
        if let audioInput, !session.inputs.contains(audioInput) {
            self.audioInput = nil
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio)
                == .authorized else {
            BootLog.write("liveAudio skip unauthorized")
            return
        }
        if audioInput == nil {
            guard let mic = AVCaptureDevice.default(for: .audio),
                  let input = try? AVCaptureDeviceInput(device: mic)
            else {
                BootLog.write("liveAudio no mic/input, silent")
                return
            }
            guard session.canAddInput(input) else {
                BootLog.write("liveAudio canAddInput=false, silent")
                return
            }
            session.addInput(input)
            audioInput = input
        }
        if !session.outputs.contains(audioOutput) {
            guard session.canAddOutput(audioOutput) else {
                BootLog.write("liveAudio canAddOutput=false, silent")
                if let audioInput {
                    session.removeInput(audioInput)
                    self.audioInput = nil
                }
                return
            }
            session.addOutput(audioOutput)
        }
        audioOutput.setSampleBufferDelegate(self, queue: liveQueue)
        BootLog.write("liveAudio ready")
    }

    /// 纯视频录音配置（调用方已 beginConfiguration，会话
    /// 队列）：麦克风输入与音频输出在同一事务内一次挂齐，
    /// 提交时音频配置恒完整合法。续批三十七根治 4K120
    /// 点录制闪退：旧版在 startRecording 里先单独 commit
    /// 麦克风输入（120 档 movieOutput 已卸、无音频输出的
    /// 中间态）、再 commit writerAudioOutput，
    /// _validateAudioConfiguration 抛未捕获 NSException
    /// SIGABRT（真机崩溃日志坐实，非内存）。未授权/
    /// canAdd 失败一律不挂、录制走无声兜底，绝不硬上。
    private func ensureRecordingAudioInput(reason: String) {
        // Live 的音频数据输出与录制音频输出互斥，同挂校验必炸
        if session.outputs.contains(audioOutput) {
            session.removeOutput(audioOutput)
        }
        if let audioInput, !session.inputs.contains(audioInput) {
            self.audioInput = nil
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio)
                == .authorized else {
            BootLog.write("recordAudio skip unauthorized reason=\(reason)")
            return
        }
        if audioInput == nil {
            guard let mic = AVCaptureDevice.default(for: .audio),
                  let input = try? AVCaptureDeviceInput(device: mic)
            else {
                BootLog.write("recordAudio no mic/input silent reason=\(reason)")
                return
            }
            guard session.canAddInput(input) else {
                BootLog.write("recordAudio canAddInput=false silent reason=\(reason)")
                return
            }
            session.addInput(input)
            audioInput = input
        }
        if queueUsesWriter120 {
            if !session.outputs.contains(writerAudioOutput) {
                guard session.canAddOutput(writerAudioOutput) else {
                    // 输入已挂、输出挂不上：撤输入保提交合法，
                    // 本档无声录制不闪退
                    BootLog.write("recordAudio canAddWriterAudio=false silent reason=\(reason)")
                    if let audioInput {
                        session.removeInput(audioInput)
                        self.audioInput = nil
                    }
                    return
                }
                session.addOutput(writerAudioOutput)
            }
            writerAudioOutput.setSampleBufferDelegate(
                self, queue: writerQueue)
        } else if session.outputs.contains(writerAudioOutput) {
            // 非 120 由 movieOutput 收音频，writer 音频输出卸下
            session.removeOutput(writerAudioOutput)
        }
        BootLog.write("recordAudio ready reason=\(reason) writer120=\(queueUsesWriter120) input=\(audioInput != nil)")
    }

    /// 首次授权后补配录音（独立事务、startRecording 之前
    /// FIFO 入队）：授权弹窗回来时管线已建好，只能在此
    /// 一次挂齐；与 startRecording 分离，录制入口永不改
    /// 会话配置。失败静默，startRecording 无声兜底。
    private func prepareRecordingAudio() {
        sessionQueue.async {
            guard self.queueVideoMode, !self.queueLiveMode,
                  !self.isRecording else { return }
            self.session.beginConfiguration()
            self.ensureRecordingAudioInput(reason: "micGranted")
            self.session.commitConfiguration()
        }
    }

    func setVideoFormat(_ option: VideoFormatOption) {
        if isLiveMode, option == .uhd120 {
            onVideoMessage?("Live 相机最高 4K 60，120 帧去视频模式")
            return
        }
        guard option != videoFormat else { return }
        videoFormat = option
        BootLog.write("setVideoFormat \(option.label)")
        guard isVideoMode, !isRecording else {
            onVideoMessage?("视频格式 \(option.label)")
            return
        }
        pipelineGeneration += 1
        let generation = pipelineGeneration
        if !isLiveMode { videoPipelineReady = false }
        sessionQueue.async {
            self.queueVideoFormat = option
            self.publishFrameState()
            self.session.beginConfiguration()
            self.reconcileRecordOutputs(video: true,
                                        live: self.queueLiveMode,
                                        format: option)
            let result = self.applyVideoFormat(option, hdrAllowed: !self.queueLiveMode)
            self.configureWriter120Output()
            if self.queueLiveMode {
                self.ensureLiveAudioInput()
            } else {
                self.ensureRecordingAudioInput(
                    reason: "setVideoFormat")
            }
            self.applyConnectionSettings()
            // Live 切 4K60 封顶时 toast 实际档位；纯视频恒关不提示
            self.applyStabilization(self.effectiveStabilization,
                                    notify: self.queueLiveMode)
            self.session.commitConfiguration()
            let ready = !self.queueLiveMode && self.device != nil
                && !self.session.inputs.isEmpty
                && self.recordOutputReady
            BootLog.write("videoFormat committed ready=\(ready) gen=\(generation) format=\(option.label) supported=\(result.supported)")
            DispatchQueue.main.async {
                if generation == self.pipelineGeneration,
                   self.isVideoMode, !self.isLiveMode {
                    self.videoPipelineReady = ready
                }
                let hdrText = self.queueLiveMode ? " · 滤镜烘入" : result.hdr ? " · HDR" : " · SDR（当前镜头不支持 HDR）"
                self.onVideoMessage?(!result.supported
                    ? "当前镜头不支持 \(option.label)，请换档位或镜头"
                    : result.exact
                    ? "视频格式 \(option.label)\(hdrText)"
                    : "当前镜头不支持 \(option.label)，已用最接近的格式\(hdrText)")
            }
        }
    }

    /// 视频格式应用结果：是否找到可用 format、尺寸是否精确
    /// 匹配、是否真正 HDR 录制。supported=false 时调用方
    /// toast 明示不支持，绝不拿旧 format 硬录。
    struct VideoFormatResult {
        var supported: Bool
        var exact: Bool
        var hdr: Bool
    }

    /// format 是否为 420 系（HEVC 管线）：capture format 的
    /// media subtype 是像素格式不是编码——旧版拿 ProRes
    /// codec fourcc 比对永不命中，422 10-bit format（ProRes
    /// 专用）靠 HLG tiebreak 胜出，movie 默认编码即 ProRes，
    /// 4K60 还与 HEVC 预期冲突闪退。只选 420 8/10-bit。
    private static func is420Format(
        _ format: AVCaptureDevice.Format) -> Bool {
        let subtype = CMFormatDescriptionGetMediaSubType(
            format.formatDescription)
        // 422 系（ProRes 专用）一律排除；420 系全收（含
        // planar 变体），HLG 10-bit format 的 subtype 在
        // 不同机型/系统上不止 biplanar 一种，白名单太窄会
        // 把 HDR format 全滤掉只剩 SDR（真机 SDR toast 根源）
        if subtype == kCVPixelFormatType_422YpCbCr8
            || subtype == kCVPixelFormatType_422YpCbCr8_yuvs
            || subtype == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
            || subtype == kCVPixelFormatType_422YpCbCr10BiPlanarFullRange {
            return false
        }
        return subtype
            == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || subtype
            == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || subtype
            == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || subtype
            == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
            || subtype == kCVPixelFormatType_420YpCbCr8Planar
            || subtype == kCVPixelFormatType_420YpCbCr8PlanarFullRange
    }

    /// format 中包含目标 fps 的帧率区间：必须 min<=fps<=max，
    /// 只查 max（旧逻辑）会选到 120-120 的慢动作 format 录
    /// 30 帧，随后硬设 1/30 帧时长越界抛异常。max 容差
    /// 0.5 兼容 119.88/59.94 类标称值，帧时长再钳进区间。
    private static func frameRateRange(
        of format: AVCaptureDevice.Format,
        fps: Double) -> AVFrameRateRange? {
        format.videoSupportedFrameRateRanges.first {
            $0.minFrameRate <= fps + 0.01
                && $0.maxFrameRate >= fps - 0.5
        }
    }

    /// 安全下发预览帧像素格式（会话队列调用）：videoOutput
    /// 不在会话内（纯视频原生管线已卸下）或目标格式不在
    /// availableVideoPixelFormatTypes 内时跳过并记日志，
    /// 绝不硬设——卸下状态/不支持的像素格式硬设
    /// videoSettings 会抛 NSInvalidArgumentException，
    /// 是真机「打开视频就闪退」头号嫌疑（HDR 选中后
    /// 10-bit 格式与卸下输出叠加才触发，SDR 时恒 BGRA
    /// 无变化不下发所以此前不崩）。纯视频预览走
    /// AVCaptureVideoPreviewLayer 不消费帧，跳过无损；
    /// 回照片/Live 重新挂上后由退出分支/applyVideoFormat
    /// 补设。只在变化时赋值，避免无谓重配打断预览。
    private func setPreviewPixelFormat(_ pixelFormat: OSType) {
        guard session.outputs.contains(videoOutput) else {
            BootLog.write("preview pixelFormat skip: videoOutput detached target=\(pixelFormat)")
            return
        }
        let current = (videoOutput.videoSettings[
            kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?
            .uint32Value
        guard current != pixelFormat else { return }
        guard videoOutput.availableVideoPixelFormatTypes
            .contains(pixelFormat) else {
            BootLog.write("preview pixelFormat skip: unavailable target=\(pixelFormat) available=\(videoOutput.availableVideoPixelFormatTypes)")
            return
        }
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
        BootLog.write("preview pixelFormat -> \(pixelFormat)")
    }

    /// 按视频格式选 device format（会话队列调用，调用方已
    /// beginConfiguration）：两遍选——先 HLG HDR 遍（hdrAllowed
    /// 时），无合格者再 SDR sRGB 遍；每遍都排除 ProRes 与
    /// 纯 Apple Log format（Log 直出灰片不当 HDR，supported
    /// ColorSpaces 不含目标空间即不合格），校验尺寸不小于
    /// 目标且帧率区间真包含目标 fps。精确尺寸优先，其次
    /// 不小于目标的最小者；Live 同尺寸优先强防抖、最高帧率贴近
    /// 目标者（不为 30 帧选 120 format 白耗管线）。
    /// HDR：activeColorSpace=.HLG_BT2020 + isVideoHDREnabled，
    /// movie 输出 HEVC Main10（Dolby Vision 兼容 profile），
    /// 系统自动写 Dolby Vision 元数据。预览帧同步切 10-bit
    /// biplanar（HLG）/32BGRA（SDR）：旧版恒 8-bit BGRA，
    /// HLG 高亮在预览端被截断，预览亮度与录制回放对不上。
    @discardableResult
    private func applyVideoFormat(_ option: VideoFormatOption,
                                  hdrAllowed: Bool = true)
        -> VideoFormatResult {
        guard let device else {
            return VideoFormatResult(supported: false, exact: false,
                                     hdr: false)
        }
        // 统一评分（旧两遍选的根源 bug：HDR 遍不看精确度，
        // 任意 HDR format 胜过精确 SDR；且尺寸精确权重压过
        // 帧率，4K120 选到 4K30 format 录出 30fps 慢动作）。
        // 优先级：帧率区间真包含 > 尺寸精确 > HDR > 色彩。
        func bestCandidate()
            -> (format: AVCaptureDevice.Format, hdr: Bool,
                mode: VideoHDRMode, score: Double)? {
            var best: (format: AVCaptureDevice.Format, hdr: Bool,
                       mode: VideoHDRMode, score: Double)?
            for format in device.formats {
                guard Self.is420Format(format) else { continue }
                let dims = CMVideoFormatDescriptionGetDimensions(
                    format.formatDescription)
                guard dims.width > 0, dims.height > 0 else { continue }
                let exactSize = dims.width == option.width
                    && dims.height == option.height
                let coversSize = dims.width >= option.width
                    && dims.height >= option.height
                let sizePenalty: Double
                if exactSize {
                    sizePenalty = 0
                } else if coversSize {
                    sizePenalty = 10000
                        + Double(dims.width - option.width)
                        + Double(dims.height - option.height)
                } else {
                    sizePenalty = 20000
                        + Double(option.width - dims.width) * 2
                        + Double(option.height - dims.height) * 2
                }
                let ranges = format.videoSupportedFrameRateRanges
                // 帧率硬筛选（GPT 审查 P1）：区间不真包含
                // 目标 fps 的 format 直接出局，不再罚分静默
                // 降级（4K120 选到 4K30 录慢动作根源）；
                // 无合格者 supported=false 明示不支持
                guard Self.frameRateRange(
                    of: format, fps: option.fps) != nil else { continue }
                let maxFPS = ranges.map(\.maxFrameRate).max() ?? 0
                guard maxFPS > 0 else { continue }
                let fpsPenalty = max(0, maxFPS - option.fps) * 0.01
                // HDR 模式严格判定：声明 HLG 前必须 format
                // 真支持 HLG_BT2020；DV 8.4 还须 10-bit。
                // isVideoHDRSupported 单独为真只说明 EDR
                // 能力，不声明 HLG/DV（采集/编码不一致根源）
                let spaces = format.supportedColorSpaces
                let hasHLG = spaces.contains(.HLG_BT2020)
                let subtype = CMFormatDescriptionGetMediaSubType(
                    format.formatDescription)
                let is10Bit = subtype
                    == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                    || subtype
                    == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                let mode: VideoHDRMode = !hdrAllowed || !hasHLG
                    ? .sdr : is10Bit ? .dolbyVision84 : .hlg
                let hdrCapable = mode != .sdr
                var colorPenalty = 0.0
                if hdrCapable {
                    colorPenalty = mode == .dolbyVision84 ? -2000 : -1500
                } else if spaces.contains(.sRGB) {
                    colorPenalty = 0
                } else if spaces.contains(.P3_D65) {
                    colorPenalty = 10
                } else {
                    colorPenalty = 100
                }
                let stabCapable = self.queueLiveMode && format
                    .isVideoStabilizationModeSupported(
                        .cinematicExtended)
                let score = fpsPenalty + sizePenalty + colorPenalty
                    - (stabCapable ? 0.25 : 0)
                if best == nil || score < best!.score {
                    best = (format, hdrCapable, mode, score)
                }
            }
            return best
        }
        var chosen = bestCandidate().map {
            (format: $0.format, hdr: $0.hdr, mode: $0.mode)
        }
        // 帧率硬筛选无合格者：supported=false 明示且录制
        // 拦截（定版不变），但绝不能把拍照 format 留在
        // 会话里与 movieOutput 一起 commit——48MP 拍照
        // format + movie 输出的组合提交即可能抛异常
        // （打开视频闪退嫌疑之二）。选一个安全预览
        // format（420、尺寸最接近、sRGB 优先）把会话
        // 置于合法状态，预览层有画面，录制仍被
        // queueVideoFormatSupported=false 拦住不冒充。
        let formatSupported = chosen != nil
        if chosen == nil {
            let fallback = device.formats
                .filter { format in
                    guard Self.is420Format(format),
                          !format.videoSupportedFrameRateRanges
                            .isEmpty else { return false }
                    let d = CMVideoFormatDescriptionGetDimensions(
                        format.formatDescription)
                    return d.width > 0 && d.height > 0
                }
                .min { a, b in
                    func penalty(_ f: AVCaptureDevice.Format)
                        -> Double {
                        let d = CMVideoFormatDescriptionGetDimensions(
                            f.formatDescription)
                        var p = abs(Double(d.width - option.width))
                            + abs(Double(d.height - option.height))
                        if !f.supportedColorSpaces.contains(.sRGB) {
                            p += 100000
                        }
                        return p
                    }
                    return penalty(a) < penalty(b)
                }
            if let fallback {
                chosen = (format: fallback, hdr: false, mode: .sdr)
                let d = CMVideoFormatDescriptionGetDimensions(
                    fallback.formatDescription)
                BootLog.write("videoFormat \(option.label) unsupported fps=\(option.fps) device=\(device.deviceType.rawValue) safePreviewFallback=\(d.width)x\(d.height) ranges=\(fallback.videoSupportedFrameRateRanges.map { "\($0.minFrameRate)-\($0.maxFrameRate)" })")
            }
        }
        guard let chosen else {
            queueVideoFormatSupported = false
            queueVideoHDRActive = false
            queueVideoHDRMode = .sdr
            DispatchQueue.main.async { self.videoHDRActive = false }
            BootLog.write("videoFormat \(option.label) unsupported fps=\(option.fps) device=\(device.deviceType.rawValue) noSafeFallback")
            publishFrameState()
            return VideoFormatResult(supported: false, exact: false,
                                     hdr: false)
        }
        // 帧时长钳制区间：含目标 fps 的区间优先，否则
        // 取 max 帧率最高者，时长钳进其区间不越界
        let range = Self.frameRateRange(of: chosen.format, fps: option.fps)
            ?? chosen.format.videoSupportedFrameRateRanges
                .max(by: { $0.maxFrameRate < $1.maxFrameRate })
        do {
            try device.lockForConfiguration()
            if device.activeFormat != chosen.format {
                device.activeFormat = chosen.format
            }
            // 帧时长钳进 format 区间：先重置为 invalid 再设，
            // 避免 min>max 的中间态越界抛异常
            // 帧时长用精确 timescale（1/120 = value 1/
            // timescale 120），不用 600 近似，避免成片轨道
            // timescale 落到 30 被相册判慢动作
            var duration = CMTime(value: 1,
                                  timescale: Int32(option.fps))
            if let range {
                if CMTimeCompare(duration, range.minFrameDuration) < 0 {
                    duration = range.minFrameDuration
                }
                if CMTimeCompare(duration, range.maxFrameDuration) > 0 {
                    duration = range.maxFrameDuration
                }
            }
            if device.activeVideoMinFrameDuration != duration
                || device.activeVideoMaxFrameDuration != duration {
                device.activeVideoMinFrameDuration = .invalid
                device.activeVideoMaxFrameDuration = .invalid
                device.activeVideoMaxFrameDuration = duration
                device.activeVideoMinFrameDuration = duration
            }
            // 变焦钳进新 format 上限：拍照档大变焦（如 10×）
            // 切到 maxZoom 更低的视频 format（4K120 等）时
            // 残留 zoom 越界可能抛异常，钳制并记日志，
            // UI 倍数同步回落不显示假倍数
            let maxZoom = chosen.format.videoMaxZoomFactor
            if maxZoom >= 1, device.videoZoomFactor > maxZoom {
                BootLog.write("videoFormat zoom clamp \(device.videoZoomFactor) -> \(maxZoom)")
                device.videoZoomFactor = maxZoom
                let display = self.currentUltraWide
                    ? maxZoom * 0.5 : maxZoom
                self.queueDisplayZoom = display
                self.lastZoomApplied = maxZoom
                DispatchQueue.main.async { self.zoom = display }
            }
            // HDR 属性只在 format 真支持 HDR 时触碰，
            // 不支持的 format 硬设自动调整开关无必要
            if chosen.format.isVideoHDRSupported,
               device.automaticallyAdjustsVideoHDREnabled {
                device.automaticallyAdjustsVideoHDREnabled = false
            }
            if chosen.hdr {
                // HLG 在 supportedColorSpaces 里才切 HLG
                // （硬切不支持的空间抛异常）；EDR 型 format
                // 保持 P3/sRGB + isVideoHDREnabled 开 HDR。
                // automaticallyAdjusts 已关，HDR 不被系统改回
                let spaces = chosen.format.supportedColorSpaces
                if spaces.contains(.HLG_BT2020) {
                    if device.activeColorSpace != .HLG_BT2020 {
                        device.activeColorSpace = .HLG_BT2020
                    }
                } else if spaces.contains(.P3_D65) {
                    if device.activeColorSpace != .P3_D65 {
                        device.activeColorSpace = .P3_D65
                    }
                } else if spaces.contains(.sRGB) {
                    if device.activeColorSpace != .sRGB {
                        device.activeColorSpace = .sRGB
                    }
                }
                if chosen.format.isVideoHDRSupported,
                   !device.isVideoHDREnabled {
                    device.isVideoHDREnabled = true
                }
            } else {
                if chosen.format.isVideoHDRSupported,
                   device.isVideoHDREnabled {
                    device.isVideoHDREnabled = false
                }
                // 只切 format 真支持的色彩空间，硬切不支持
                // 的空间抛 ObjC 异常（切视频闪退根源之一）
                let spaces = chosen.format.supportedColorSpaces
                if spaces.contains(.sRGB) {
                    if device.activeColorSpace != .sRGB {
                        device.activeColorSpace = .sRGB
                    }
                } else if spaces.contains(.P3_D65) {
                    if device.activeColorSpace != .P3_D65 {
                        device.activeColorSpace = .P3_D65
                    }
                } else if let first = spaces.first,
                          device.activeColorSpace != first {
                    device.activeColorSpace = first
                }
            }
            device.unlockForConfiguration()
        } catch {
            queueVideoFormatSupported = false
            BootLog.write("applyVideoFormat lock failed: \(error)")
            publishFrameState()
            return VideoFormatResult(supported: false, exact: false,
                                     hdr: false)
        }
        // 预览帧像素格式与录制色彩一致：HLG 用 10-bit
        // biplanar 保高亮，SDR/Live/拍照用 32BGRA。
        // 只在变化时赋值，避免无谓重配打断预览。
        let pixelFormat: OSType = chosen.hdr
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_32BGRA
        setPreviewPixelFormat(pixelFormat)
        queueVideoHDRActive = chosen.hdr
        queueVideoHDRMode = chosen.mode
        // 安全预览 fallback 时恒 false：录制拦截不冒充
        queueVideoFormatSupported = formatSupported
        DispatchQueue.main.async { self.videoHDRActive = chosen.hdr }
        // 编码设置不在此处下发：applyVideoFormat 恒在
        // begin/commit 事务内调用，事务内 setOutputSettings
        // 会被 commit 的连接重建冲掉（真机仍 ProRes 根源）。
        // 编码走系统默认（原生管线，Fu 定版），不手动下发。
        applyExposureBiasToDevice()
        applyManualExposure()
        let dims = CMVideoFormatDescriptionGetDimensions(
            chosen.format.formatDescription)
        let exact = dims.width == option.width
            && dims.height == option.height
            && Self.frameRateRange(of: chosen.format,
                                   fps: option.fps) != nil
        BootLog.write("videoFormat \(option.label) actual \(dims.width)x\(dims.height) fps=\(option.fps) supported=\(formatSupported) exact=\(exact) hdr=\(chosen.hdr) mode=\(chosen.mode) colorSpace=\(device.activeColorSpace.rawValue) subtype=\(CMFormatDescriptionGetMediaSubType(chosen.format.formatDescription)) spaces=\(chosen.format.supportedColorSpaces.map(\.rawValue)) hdrSupported=\(chosen.format.isVideoHDRSupported) ranges=\(chosen.format.videoSupportedFrameRateRanges.map { "\($0.minFrameRate)-\($0.maxFrameRate)" }) minDur=\(device.activeVideoMinFrameDuration.seconds)")
        publishFrameState()
        return VideoFormatResult(supported: formatSupported,
                                 exact: exact && formatSupported,
                                 hdr: chosen.hdr)
    }

    /// 本机营销型号名（如 iPhone 16 Pro）：系统相册按
    /// 此名映射镜头显示（主相机/等效焦距），写标识
    /// iPhone17,1 时相册只显示原始焦距。未知型号回退标识。
    private static func deviceModelName() -> String {
        let id = deviceModelIdentifier()
        let names: [String: String] = [
            "iPhone17,1": "iPhone 16 Pro",
            "iPhone17,2": "iPhone 16 Pro Max",
            "iPhone17,3": "iPhone 16",
            "iPhone17,4": "iPhone 16 Plus",
            "iPhone17,5": "iPhone 16e",
            "iPhone16,1": "iPhone 15 Pro",
            "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone15,4": "iPhone 15",
            "iPhone15,5": "iPhone 15 Plus",
            "iPhone15,2": "iPhone 14 Pro",
            "iPhone15,3": "iPhone 14 Pro Max",
            "iPhone14,7": "iPhone 14",
            "iPhone14,8": "iPhone 14 Plus",
            "iPhone14,2": "iPhone 13 Pro",
            "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone14,5": "iPhone 13",
            "iPhone14,4": "iPhone 13 mini",
        ]
        return names[id] ?? id
    }

    /// 本机型号标识（如 iPhone17,1），视频/静图 metadata 用
    private static func deviceModelIdentifier() -> String {
        var info = utsname()
        uname(&info)
        let mirror = Mirror(reflecting: info.machine)
        let chars = mirror.children.compactMap { $0.value as? Int8 }
            .filter { $0 != 0 }
            .map { Character(UnicodeScalar(UInt8(bitPattern: $0))) }
        let id = String(chars)
        return id.isEmpty ? UIDevice.current.model : id
    }

    /// 当前 device 拍摄参数（原生式镜头名/等效焦距/物理
    /// 焦距/光圈/ISO/快门），视频 metadata 与合成 Live
    /// 静图 EXIF 共用同一口径。
    ///
    /// 焦距口径（真机 65535mm 修复）：EXIF
    /// FocalLenIn35mmFilm 是 SHORT 整数、FocalLength 是
    /// 物理焦距有理数。旧版把等效焦距 Double（如 23.46）
    /// 同时写进两键：SHORT 键收到小数被 ImageIO 写成
    /// 65535（-1 哨兵），物理焦距又写成等效值，相册底栏
    /// 显示「65535 mm」、镜头行只剩 localizedName 的
    /// 「Back Camera」。现三值分开：等效焦距取整 Int、
    /// 物理焦距按镜头类型换算、镜头名写中文
    /// 「主摄像头 24mm f/1.78」（Fu 定版，相册原样显示，
    /// 不再靠英文名映射）。
    ///
    /// 基础等效焦距由 format 水平 FOV 推算
    /// （18/tan(FOV/2)÷变焦），视频 format 有裁切 FOV
    /// 偏窄、推算偏大，按镜头类型吸附到原生档位
    /// （主摄 24/超广 13/前置 23，吸附窗内才吸附，
    /// 窗外保留推算值不编造）；有效等效 = 基础×变焦。
    /// 物理焦距 = 基础等效÷该镜头裁切比（主摄 3.547→
    /// 24mm 对 6.765mm、超广 5.856→13 对 2.22、前置
    /// 8.55→23 对 2.69，与原生 EXIF 一致），变焦不改
    /// 物理焦距与镜头名（原生数码变焦同理）。
    private func shootingSummary()
        -> (lens: String, focal35: Int, physicalFocal: Double,
            fNumber: Double, iso: Double, shutter: Double) {
        guard let device else { return ("", 0, 0, 0, 0, 0) }
        let zoom = max(Double(device.videoZoomFactor), 1)
        let fov = Double(device.activeFormat.videoFieldOfView)
        let estimatedBase = fov > 1 && fov < 179
            ? 18 / tan(fov * .pi / 360) / zoom : 0
        let isFront = device.position == .front
        let isUltraWide = device.deviceType == .builtInUltraWideCamera
        let isTelephotoDevice = device.deviceType
            == .builtInTelephotoCamera
        let snapBase: Double = isFront ? 23 : isUltraWide ? 13
            : isTelephotoDevice ? 120 : 24
        let baseFocal35 = estimatedBase > 0
            && abs(estimatedBase - snapBase) <= snapBase * 0.22
            ? snapBase : estimatedBase
        let focal35 = baseFocal35 > 0
            ? min(max(Int((baseFocal35 * zoom).rounded()), 1), 400)
            : 0
        let cropRatio = isFront ? 8.55 : isUltraWide ? 5.856
            : isTelephotoDevice ? 7.66 : 3.547
        let physicalFocal = baseFocal35 > 0
            ? baseFocal35 / cropRatio : 0
        let fNumber = Double(device.lensAperture)
        // 中文镜头名（Fu 定版）：EXIF LensModel/视频
        // lens_model 直接写「主摄像头 24mm f/1.78」式，
        // 系统相册原样显示，不再写英文 back triple
        // camera 让相册显示 Back Triple Camera。等效
        // 焦距用镜头基础档（主 24/超广 13/前置 23/长焦
        // 按基础推算），2/5x 数码变焦不改镜头名（有效
        // 等效焦距另由 FocalLenIn35mmFilm 表达）；物理
        // 焦距/光圈缺失时仍按镜头类型拼中文名，不回退
        // 英文 localizedName。
        let lensName = isFront ? "前置摄像头"
            : isUltraWide ? "超广角摄像头"
            : isTelephotoDevice ? "长焦摄像头" : "主摄像头"
        let baseMM = baseFocal35 > 0
            ? Int(baseFocal35.rounded()) : 0
        var lens = lensName
        if baseMM > 0 { lens += " \(baseMM)mm" }
        if fNumber > 0 {
            let apertureText = String(format: "%.2f", fNumber)
                .replacingOccurrences(of: "0+$", with: "",
                                      options: .regularExpression)
                .replacingOccurrences(of: "\\.$", with: "",
                                      options: .regularExpression)
            lens += " f/\(apertureText)"
        }
        return (lens, focal35, physicalFocal, fNumber,
                Double(device.iso),
                device.exposureDuration.seconds)
    }

    /// 视频文件 metadata 全量：创建时间/机型/软件/镜头参数/
    /// 位置。录制与合成 Live 片段共用，导出/转码时
    /// PhotoSaver 合并保留，不再只剩位置一项。
    private func movieMetadataItems(
        location: CLLocation?) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier,
                  _ value: String) -> AVMutableMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.keySpace = .common
            item.value = value as NSString
            return item
        }
        let summary = shootingSummary()
        var items: [AVMetadataItem] = [
            item(.commonIdentifierCreationDate,
                 ISO8601DateFormatter().string(from: Date())),
            item(.commonIdentifierMake, "Apple"),
            item(.commonIdentifierModel, Self.deviceModelName()),
            item(.commonIdentifierSoftware, "Lumen Film"),
        ]
        if !summary.lens.isEmpty {
            let parts = [
                summary.lens,
                summary.focal35 > 0
                    ? "\(summary.focal35)mm" : nil,
                summary.fNumber > 0
                    ? String(format: "ƒ/%.1f", summary.fNumber) : nil,
                summary.iso > 0
                    ? "ISO \(Int(summary.iso.rounded()))" : nil,
            ].compactMap { $0 }
            items.append(item(.commonIdentifierDescription,
                              parts.joined(separator: " · ")))
        }
        if let location {
            items.append(item(.commonIdentifierLocation,
                              location.iso6709String))
        }
        // QuickTime 原生键（与系统相机同名）：相册据此
        // 显示机型/镜头/等效焦距，如「主相机 — 24 mm」
        func qtItem(_ key: String, _ value: String)
            -> AVMutableMetadataItem {
            let item = AVMutableMetadataItem()
            item.keySpace = .quickTimeMetadata
            item.key = key as NSString
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
        items.append(qtItem("com.apple.quicktime.make", "Apple"))
        items.append(qtItem("com.apple.quicktime.model",
                            Self.deviceModelName()))
        items.append(qtItem("com.apple.quicktime.software",
                            UIDevice.current.systemVersion))
        if !summary.lens.isEmpty {
            items.append(qtItem(
                "com.apple.quicktime.camera.lens_model",
                summary.lens))
        }
        if summary.focal35 > 0 {
            items.append(qtItem(
                "com.apple.quicktime.camera.focal_length.35mm_equivalent",
                "\(summary.focal35)"))
        }
        return items
    }

    /// 当前 device 状态 -> 静图 EXIF 元数据字典（合成 Live
    /// 静图用：静图来自预览帧、无 AVCapturePhoto.metadata，
    /// 旧版 metadata=[:] 保存后系统相册无相机/镜头/参数）。
    /// 键结构与 AVCapturePhoto.metadata 一致，PhotoSaver
    /// embeddingMetadata/shootingInfo 直接消费。
    private func currentShootingMetadata(
        filterName: String?, pixelSize: CGSize?,
        location: CLLocation?) -> [String: Any] {
        let summary = shootingSummary()
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let stamp = fmt.string(from: Date())
        var tiff: [String: Any] = [
            kCGImagePropertyTIFFMake as String: "Apple",
            kCGImagePropertyTIFFModel as String:
                Self.deviceModelName(),
            kCGImagePropertyTIFFSoftware as String: "Lumen Film",
            kCGImagePropertyTIFFDateTime as String: stamp,
        ]
        var exif: [String: Any] = [
            kCGImagePropertyExifDateTimeOriginal as String: stamp,
            kCGImagePropertyExifDateTimeDigitized as String: stamp,
            kCGImagePropertyExifLensMake as String: "Apple",
        ]
        if !summary.lens.isEmpty {
            exif[kCGImagePropertyExifLensModel as String] = summary.lens
        }
        if summary.focal35 > 0 {
            // SHORT 整数键只写 Int（写 Double 小数会被
            // ImageIO 写成 65535 哨兵）；FocalLength 写
            // 物理焦距有理数，与原生 EXIF 同口径
            exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] =
                summary.focal35
            if summary.physicalFocal > 0 {
                exif[kCGImagePropertyExifFocalLength as String] =
                    summary.physicalFocal
            }
        }
        if summary.fNumber > 0 {
            exif[kCGImagePropertyExifFNumber as String] =
                summary.fNumber
            exif[kCGImagePropertyExifApertureValue as String] =
                2 * log2(summary.fNumber)
        }
        if summary.iso > 0 {
            exif[kCGImagePropertyExifISOSpeedRatings as String] =
                [Int(summary.iso.rounded())]
        }
        if summary.shutter > 0, summary.shutter.isFinite {
            exif[kCGImagePropertyExifExposureTime as String] =
                summary.shutter
            exif[kCGImagePropertyExifShutterSpeedValue as String] =
                -log2(summary.shutter)
        }
        if let device {
            exif[kCGImagePropertyExifExposureBiasValue as String] =
                Double(device.exposureTargetBias)
        }
        if let pixelSize, pixelSize.width > 0, pixelSize.height > 0 {
            exif[kCGImagePropertyExifPixelXDimension as String] =
                Int(pixelSize.width)
            exif[kCGImagePropertyExifPixelYDimension as String] =
                Int(pixelSize.height)
        }
        if let filterName, !filterName.isEmpty {
            exif[kCGImagePropertyExifUserComment as String] = filterName
            tiff[kCGImagePropertyTIFFImageDescription as String] =
                filterName
        }
        var metadata: [String: Any] = [
            kCGImagePropertyTIFFDictionary as String: tiff,
            kCGImagePropertyExifDictionary as String: exif,
        ]
        if let location,
           CLLocationCoordinate2DIsValid(location.coordinate),
           location.horizontalAccuracy >= 0 {
            let coord = location.coordinate
            let utc = DateFormatter()
            utc.locale = Locale(identifier: "en_US_POSIX")
            utc.timeZone = TimeZone(secondsFromGMT: 0)
            utc.dateFormat = "yyyy:MM:dd"
            let dateStamp = utc.string(from: location.timestamp)
            utc.dateFormat = "HH:mm:ss"
            metadata[kCGImagePropertyGPSDictionary as String] = [
                kCGImagePropertyGPSVersion as String: [2, 3, 0, 0],
                kCGImagePropertyGPSLatitude as String:
                    abs(coord.latitude),
                kCGImagePropertyGPSLatitudeRef as String:
                    coord.latitude >= 0 ? "N" : "S",
                kCGImagePropertyGPSLongitude as String:
                    abs(coord.longitude),
                kCGImagePropertyGPSLongitudeRef as String:
                    coord.longitude >= 0 ? "E" : "W",
                kCGImagePropertyGPSAltitude as String:
                    abs(location.altitude),
                kCGImagePropertyGPSAltitudeRef as String:
                    location.altitude >= 0 ? 0 : 1,
                kCGImagePropertyGPSDateStamp as String: dateStamp,
                kCGImagePropertyGPSTimeStamp as String:
                    utc.string(from: location.timestamp),
                kCGImagePropertyGPSHPositioningError as String:
                    location.horizontalAccuracy,
            ] as [String: Any]
        }
        return metadata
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


    /// 武装 120 writer（writerQueue）：writer 本体等首帧
    /// 样本到达才建，宽高/像素格式以样本真实 format 为准
    /// （连接旋转后竖帧 2160x3840），不拿档位标称猜。
    private func armWriter120(url: URL, metadata: [AVMetadataItem],
                              hdrMode: VideoHDRMode, withAudio: Bool,
                              audioSampleRate: Double,
                              audioChannels: Int,
                              colorSpace: AVCaptureColorSpace) {
        writerQueue.async {
            guard self.writer120Pending == nil, self.writer120 == nil else {
                // 已有录制未收尾：明示并复位 UI，不让调用方
                // 已置的 isRecording 假录（旧版只记日志）
                BootLog.write("writer120 arm REJECTED already active pending=\(self.writer120Pending != nil) writer=\(self.writer120 != nil) finishing=\(self.writer120Finishing)")
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.async {
                    self.isRecording = false
                    self.recordTimer?.invalidate()
                    self.recordTimer = nil
                    self.recordingSeconds = 0
                    self.onVideoMessage?("上一段录制尚未结束，请稍候再录")
                }
                return
            }
            self.writer120Pending = (url, metadata, hdrMode, withAudio,
                                     audioSampleRate, audioChannels,
                                     colorSpace)
            self.writer120URL = url
            self.writer120Started = false
            self.writer120Finishing = false
            self.writer120Frames = 0
            self.writer120Dropped = 0
            self.writer120AudioFrames = 0
            self.writer120Dims = CMVideoDimensions(width: 0, height: 0)
            self.writer120StartPTS = .invalid
            self.writer120LastPTS = .invalid
            self.writer120LastAudioPTS = .invalid
            BootLog.write("writer120 arm ok hdrMode=\(hdrMode) audio=\(withAudio) rate=\(audioSampleRate) ch=\(audioChannels) metadata=\(metadata.count) file=\(url.lastPathComponent)")
        }
    }

    /// 首帧建 writer（writerQueue）：HEVC Main10/HLG 色彩/
    /// 动态 HDR 元数据保留与 MovieFileOutput 路径同口径；
    /// 压缩期望帧率 120、码率按原生 4K120 量级（约
    /// 90Mbps），样本 PTS 原样写入即实时 120 轨道，
    /// 不做任何重定时。防御（4K120 闪退审计）：PTS 无效/
    /// 尺寸异常/像素格式与 HDR 声明不符/音频参数越界/
    /// metadata 无效项一律先拦截或降级，失败清状态并
    /// toast 明示，绝不把非法参数喂给 startSession/
    /// AVAssetWriterInput 抛 ObjC 异常闪退。
    private func makeWriter120(firstSample: CMSampleBuffer) -> Bool {
        guard let pending = writer120Pending else {
            BootLog.write("writer120 make skipped: no pending")
            return false
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(firstSample)
        guard let formatDesc = CMSampleBufferGetFormatDescription(firstSample)
        else {
            BootLog.write("writer120 make FAIL no formatDescription pts=\(pts.seconds)")
            failWriter120(message: "4K120 录制初始化失败，请重试")
            return false
        }
        let dims = CMVideoFormatDescriptionGetDimensions(formatDesc)
        let subtype = CMFormatDescriptionGetMediaSubType(formatDesc)
        BootLog.write("writer120 make begin dims=\(dims.width)x\(dims.height) subtype=\(subtype) pts=\(pts.seconds) ptsValid=\(pts.isValid) numeric=\(pts.isNumeric) hdrMode=\(pending.hdrMode) audio=\(pending.withAudio) samples=\(CMSampleBufferGetNumSamples(firstSample)) dataReady=\(CMSampleBufferDataIsReady(firstSample))")
        // startSession(atSourceTime:) 喂 invalid/indefinite
        // PTS 直接抛异常；尺寸奇数/超界 HEVC 设置与样本
        // 不符 append 时抛异常。任一异常优雅失败不闪退。
        guard pts.isValid, pts.isNumeric,
              dims.width >= 16, dims.height >= 16,
              dims.width <= 8192, dims.height <= 8192,
              dims.width % 2 == 0, dims.height % 2 == 0,
              CMSampleBufferGetNumSamples(firstSample) > 0,
              CMSampleBufferDataIsReady(firstSample) else {
            BootLog.write("writer120 make FAIL invalid first sample dims=\(dims.width)x\(dims.height) ptsValid=\(pts.isValid) numeric=\(pts.isNumeric)")
            failWriter120(message: "4K120 录制初始化失败，请重试")
            return false
        }
        // HDR 声明与样本像素格式对齐：声明 HLG/DV 却拿到
        // 8-bit 420v（configureWriter120Output 目标格式
        // 不可用时走系统默认）时，Main10/PreserveDynamic
        // HDRMetadata 与样本不符是 startWriting/append
        // 异常面——降级 SDR 设置如实录，不冒充 HDR。
        let is10Bit = subtype
            == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || subtype
            == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let effectiveHDR: VideoHDRMode =
            pending.hdrMode != .sdr && !is10Bit ? .sdr : pending.hdrMode
        if effectiveHDR != pending.hdrMode {
            BootLog.write("writer120 HDR downgraded to SDR: subtype=\(subtype) not 10-bit")
        }
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: pending.url,
                                       fileType: .mov)
        } catch {
            BootLog.write("writer120 create failed: \(error)")
            failWriter120(message: "4K120 录制初始化失败，请重试")
            return false
        }
        // recommendedMediaTimeScaleForAssetWriter 新系统
        // API 须守卫；旧系统不设 movieTimeScale，走
        // AVAssetWriter 默认时间刻度。
        if #available(iOS 26.0, *) {
            let timescale = writerVideoOutput
                .recommendedMediaTimeScaleForAssetWriter
            if timescale > 0 { writer.movieTimeScale = timescale }
        }
        var compression: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: 120,
            AVVideoAverageBitRateKey: 90_000_000,
            AVVideoMaxKeyFrameIntervalKey: 120,
            AVVideoAllowFrameReorderingKey: false,
        ]
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(dims.width),
            AVVideoHeightKey: Int(dims.height),
        ]
        if effectiveHDR == .dolbyVision84 {
            settings[AVVideoProfileLevelKey] =
                kVTProfileLevel_HEVC_Main10_AutoLevel as String
        }
        if effectiveHDR != .sdr {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey:
                    AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey:
                    AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey:
                    AVVideoYCbCrMatrix_ITU_R_2020]
            compression[kVTCompressionPropertyKey_PreserveDynamicHDRMetadata
                as String] = true
        } else if pending.colorSpace == .P3_D65 {
            // AVVideoTransferFunction_IEC_sRGB iOS 18 起
            // （部署目标 17.0 须守卫）；iOS 17 回退
            // ITU_R_709_2 传递函数，P3 原色不变。
            let transfer: String
            if #available(iOS 18.0, *) {
                transfer = AVVideoTransferFunction_IEC_sRGB
            } else {
                transfer = AVVideoTransferFunction_ITU_R_709_2
            }
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey:
                    AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey:
                    AVVideoYCbCrMatrix_ITU_R_709_2]
        } else {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey:
                    AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey:
                    AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey:
                    AVVideoYCbCrMatrix_ITU_R_709_2]
        }
        settings[AVVideoCompressionPropertiesKey] = compression
        let videoInput = AVAssetWriterInput(
            mediaType: .video, outputSettings: settings,
            sourceFormatHint: formatDesc)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else {
            BootLog.write("writer120 canAdd video=false status=\(writer.status.rawValue) error=\(String(describing: writer.error))")
            failWriter120(message: "4K120 录制初始化失败，请重试")
            return false
        }
        writer.add(videoInput)
        var audioInput: AVAssetWriterInput?
        if pending.withAudio {
            // AAC 参数钳制：采样率/声道越界的 outputSettings
            // 会让 writer 初始化/append 抛异常，越界直接
            // 无声录制不拖垮视频轨
            let rate = pending.audioSampleRate
            let channels = pending.audioChannels
            if rate.isFinite, rate >= 8000, rate <= 96000,
               channels >= 1, channels <= 2 {
                let input = AVAssetWriterInput(
                    mediaType: .audio, outputSettings: [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: rate,
                        AVNumberOfChannelsKey: channels,
                        AVEncoderBitRateKey: 128_000])
                input.expectsMediaDataInRealTime = true
                if writer.canAdd(input) {
                    writer.add(input)
                    audioInput = input
                } else {
                    BootLog.write("writer120 canAdd audio=false, silent")
                }
            } else {
                BootLog.write("writer120 audio settings invalid rate=\(rate) ch=\(channels), silent")
            }
        }
        // metadata 只留有 identifier/key 且有值的项：
        // 无效项喂 writer.metadata 可能抛异常
        let validMetadata = pending.metadata.filter {
            ($0.identifier != nil || $0.key != nil) && $0.value != nil
        }
        if validMetadata.count != pending.metadata.count {
            BootLog.write("writer120 metadata filtered \(pending.metadata.count)->\(validMetadata.count)")
        }
        writer.metadata = validMetadata
        guard writer.startWriting() else {
            BootLog.write("writer120 startWriting failed status=\(writer.status.rawValue) error=\(String(describing: writer.error))")
            failWriter120(message: "4K120 录制初始化失败，请重试")
            return false
        }
        writer.startSession(atSourceTime: pts)
        writer120 = writer
        writer120VideoInput = videoInput
        writer120AudioInput = audioInput
        writer120Started = true
        writer120StartPTS = pts
        writer120Dims = dims
        BootLog.write("writer120 make ok started \(dims.width)x\(dims.height) subtype=\(subtype) hdrMode=\(effectiveHDR) audio=\(audioInput != nil) timescale=\(writer.movieTimeScale) status=\(writer.status.rawValue)")
        return true
    }

    private func appendWriter120Video(_ sampleBuffer: CMSampleBuffer) {
        guard writer120Pending != nil, !writer120Finishing else { return }
        if writer120 == nil {
            guard makeWriter120(firstSample: sampleBuffer) else { return }
        }
        guard let writer = writer120, let input = writer120VideoInput
        else { return }
        // writer 已失败/取消/完成：不再 append（抛异常面），
        // 立即收尾保已录部分并 toast，不假录到用户停录
        guard writer.status == .writing else {
            BootLog.write("writer120 append abort status=\(writer.status.rawValue) frames=\(writer120Frames) error=\(String(describing: writer.error))")
            finishWriter120(salvage: true)
            return
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        // PTS 无效/早于 session 起点/非单调、样本未就绪、
        // 尺寸与首帧定版不符（录制中换镜头/旋转）：
        // append 任一都会抛 ObjC 异常，逐帧拦截丢弃；
        // 尺寸变化说明管线已变，收尾保已录部分。
        guard pts.isValid, pts.isNumeric,
              CMSampleBufferDataIsReady(sampleBuffer),
              CMSampleBufferGetNumSamples(sampleBuffer) > 0,
              CMTimeCompare(pts, writer120StartPTS) >= 0,
              !writer120LastPTS.isValid
                || CMTimeCompare(pts, writer120LastPTS) > 0 else {
            writer120Dropped += 1
            if writer120Dropped <= 3 || writer120Dropped % 120 == 0 {
                BootLog.write("writer120 append drop invalid/nonmonotonic pts=\(pts.seconds) last=\(writer120LastPTS.seconds) dropped=\(writer120Dropped)")
            }
            return
        }
        if let desc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            if dims.width != writer120Dims.width
                || dims.height != writer120Dims.height {
                BootLog.write("writer120 append abort dims changed \(writer120Dims.width)x\(writer120Dims.height)->\(dims.width)x\(dims.height) frames=\(writer120Frames)")
                finishWriter120(salvage: true)
                DispatchQueue.main.async {
                    self.onVideoMessage?("录制中画面尺寸变化，已保存已录部分")
                }
                return
            }
        } else {
            writer120Dropped += 1
            return
        }
        // 背压丢帧不排队：编码跟不上时丢帧保实时性，
        // 轨道时长仍按 PTS 走，不变成慢动作
        guard input.isReadyForMoreMediaData else {
            writer120Dropped += 1
            if writer120Dropped % 240 == 0 {
                BootLog.write("writer120 append backpressure dropped=\(writer120Dropped) frames=\(writer120Frames)")
            }
            return
        }
        if input.append(sampleBuffer) {
            writer120Frames += 1
            writer120LastPTS = pts
            if writer120Frames == 1 || writer120Frames % 600 == 0 {
                BootLog.write("writer120 append ok frames=\(writer120Frames) dropped=\(writer120Dropped) pts=\(pts.seconds) status=\(writer.status.rawValue)")
            }
        } else {
            writer120Dropped += 1
            BootLog.write("writer120 append returned false status=\(writer.status.rawValue) frames=\(writer120Frames) error=\(String(describing: writer.error))")
            if writer.status == .failed || writer.status == .cancelled {
                finishWriter120(salvage: true)
            }
        }
    }

    private func appendWriter120Audio(_ sampleBuffer: CMSampleBuffer) {
        guard writer120Started, !writer120Finishing,
              let writer = writer120, let input = writer120AudioInput
        else { return }
        guard writer.status == .writing else {
            BootLog.write("writer120 audio append abort status=\(writer.status.rawValue) audioFrames=\(writer120AudioFrames) error=\(String(describing: writer.error))")
            finishWriter120(salvage: true)
            return
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        // 音频同视频：PTS 无效/早于起点/非单调/未就绪
        // 一律丢弃不 append；背压丢弃不排队
        guard pts.isValid, pts.isNumeric,
              CMSampleBufferDataIsReady(sampleBuffer),
              CMSampleBufferGetNumSamples(sampleBuffer) > 0,
              CMTimeCompare(pts, writer120StartPTS) >= 0,
              !writer120LastAudioPTS.isValid
                || CMTimeCompare(pts, writer120LastAudioPTS) > 0,
              input.isReadyForMoreMediaData else { return }
        if input.append(sampleBuffer) {
            writer120AudioFrames += 1
            writer120LastAudioPTS = pts
            if writer120AudioFrames == 1 {
                BootLog.write("writer120 audio append ok first pts=\(pts.seconds)")
            }
        } else {
            BootLog.write("writer120 audio append returned false status=\(writer.status.rawValue) audioFrames=\(writer120AudioFrames) error=\(String(describing: writer.error))")
            if writer.status == .failed || writer.status == .cancelled {
                finishWriter120(salvage: true)
            }
        }
    }

    /// writer 失败清场（writerQueue）：删残片、UI 复位明示。
    /// cancelWriting 只对 writing/unknown 状态调用，
    /// 已完成/已取消再 cancel 是异常面。
    private func failWriter120(message: String) {
        let url = writer120URL
        if let writer = writer120,
           writer.status == .writing || writer.status == .unknown {
            writer.cancelWriting()
        }
        BootLog.write("writer120 fail message=\(message) frames=\(writer120Frames) dropped=\(writer120Dropped) audioFrames=\(writer120AudioFrames) status=\(writer120?.status.rawValue ?? -1)")
        writer120 = nil
        writer120VideoInput = nil
        writer120AudioInput = nil
        writer120Pending = nil
        writer120URL = nil
        writer120Started = false
        writer120Finishing = false
        writer120Dims = CMVideoDimensions(width: 0, height: 0)
        writer120LastAudioPTS = .invalid
        if let url { try? FileManager.default.removeItem(at: url) }
        DispatchQueue.main.async {
            self.isRecording = false
            self.recordTimer?.invalidate()
            self.recordTimer = nil
            self.recordingSeconds = 0
            self.onVideoMessage?(message)
        }
    }

    /// 停录收尾（writerQueue）：帧数/时长/实际 fps 记
    /// BootLog 供真机核对实时 120；成片走与 movie 相同
    /// 的保存链（相册权限/空文件校验一致）。writer 已
    /// 失败时不 markAsFinished/finishWriting（异常面），
    /// 直接走保存链尝试保住部分文件并 toast。
    private func finishWriter120(salvage: Bool = false) {
        guard writer120Pending != nil || writer120 != nil,
              !writer120Finishing else {
            BootLog.write("writer120 finish ignored pending=\(writer120Pending != nil) writer=\(writer120 != nil) finishing=\(writer120Finishing)")
            return
        }
        writer120Finishing = true
        BootLog.write("writer120 finish begin salvage=\(salvage) frames=\(writer120Frames) dropped=\(writer120Dropped) audioFrames=\(writer120AudioFrames) status=\(writer120?.status.rawValue ?? -1)")
        guard let writer = writer120, let url = writer120URL,
              writer120Frames > 0 else {
            BootLog.write("writer120 finish no frames salvage=\(salvage)")
            failWriter120(message: "录制失败，请重试")
            return
        }
        let frames = writer120Frames
        let dropped = writer120Dropped
        let duration = writer120LastPTS.isValid
            && writer120StartPTS.isValid
            ? CMTimeSubtract(writer120LastPTS, writer120StartPTS).seconds
            : 0
        guard writer.status == .writing else {
            let status = writer.status
            let error = writer.error
            BootLog.write("writer120 finish writer not writing status=\(status.rawValue) frames=\(frames) error=\(String(describing: error)), salvage save")
            writer120 = nil
            writer120VideoInput = nil
            writer120AudioInput = nil
            writer120Pending = nil
            writer120URL = nil
            writer120Started = false
            writer120Finishing = false
            writer120Dims = CMVideoDimensions(width: 0, height: 0)
            writer120LastAudioPTS = .invalid
            DispatchQueue.main.async {
                self.isRecording = false
                self.recordTimer?.invalidate()
                self.recordTimer = nil
                self.recordingSeconds = 0
                self.onVideoMessage?("录制中断，正在保存已录部分")
            }
            saveRecordedVideo(url: url,
                              error: error ?? NSError(
                                domain: "LumenFilm.Writer120",
                                code: status.rawValue))
            return
        }
        writer120VideoInput?.markAsFinished()
        writer120AudioInput?.markAsFinished()
        writer.finishWriting {
            let status = writer.status
            let error = writer.error
            // 状态先在 writerQueue 清干净再保存/UI 复位：
            // 旧版异步清状态，保存期间新录制 arm 会撞上
            // 未清的 pending 被拒
            self.writerQueue.async {
                self.writer120 = nil
                self.writer120VideoInput = nil
                self.writer120AudioInput = nil
                self.writer120Pending = nil
                self.writer120URL = nil
                self.writer120Started = false
                self.writer120Finishing = false
                self.writer120Dims = CMVideoDimensions(width: 0, height: 0)
                self.writer120LastAudioPTS = .invalid
                let fps = duration > 0 ? Double(frames) / duration : 0
                BootLog.write("writer120 finished status=\(status.rawValue) frames=\(frames) dropped=\(dropped) duration=\(duration) fps=\(fps) error=\(String(describing: error))")
                DispatchQueue.main.async {
                    self.isRecording = false
                    self.recordTimer?.invalidate()
                    self.recordTimer = nil
                    self.recordingSeconds = 0
                    if status != .completed {
                        self.onVideoMessage?("录制中断，正在保存已录部分")
                    }
                }
                self.saveRecordedVideo(
                    url: url,
                    error: status == .completed ? nil : error)
            }
        }
    }

    /// 成片保存共用链（movie/writer120 同口径）：空文件
    /// 不进相册、带 error 的部分文件先尝试保存。
    private func saveRecordedVideo(url: URL, error: Error?) {
        let fileSize = (try? url.resourceValues(
            forKeys: [.fileSizeKey]))?.fileSize ?? 0
        BootLog.write("movie didFinish size=\(fileSize) error=\(String(describing: error)) file=\(url.lastPathComponent)")
        if fileSize <= 0 {
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async {
                self.onVideoMessage?("录制失败，请重试")
            }
            return
        }
        Task {
            do {
                guard await PhotoSaver.requestAuthorization() else {
                    await MainActor.run { self.onVideoMessage?("相册权限未开启，视频未保存") }
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                try await PhotoSaver.saveVideo(url: url)
                await MainActor.run { self.onVideoMessage?("视频已保存到相册") }
            } catch {
                try? FileManager.default.removeItem(at: url)
                await MainActor.run { self.onVideoMessage?("视频保存失败，请重试") }
            }
        }
    }

    /// 开始/停止录制。首次录制请求麦克风权限；拒绝则无声录制不崩。
    func toggleRecording() {
        if isRecording {
            // 停录派发会话队列（P0）：movieOutput 与录制
            // 状态的其余操作都在会话队列，主线程直调
            // stopRecording 与之竞态
            sessionQueue.async {
                if self.queueUsesWriter120 {
                    self.writerQueue.async {
                        self.finishWriter120()
                    }
                } else if self.movieOutput.isRecording {
                    self.movieOutput.stopRecording()
                }
            }
            return
        }
        guard isVideoMode, !isLiveMode else { return }
        guard videoPipelineReady else {
            BootLog.write("record blocked pipeline not ready")
            onVideoMessage?("视频准备中，请稍候")
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            startRecording(withAudio: true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted { self.prepareRecordingAudio() }
                    self.startRecording(withAudio: granted)
                }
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
            guard self.queueVideoMode, !self.queueLiveMode,
                  !self.movieOutput.isRecording,
                  !self.isWriter120Active else { return }
            guard self.queueVideoFormatSupported else {
                BootLog.write("record blocked unsupported format=\(self.queueVideoFormat.label)")
                DispatchQueue.main.async {
                    self.onVideoMessage?("当前镜头不支持 \(self.queueVideoFormat.label)，请换档位或镜头")
                }
                return
            }
            // 续批三十七：录制入口永不改会话配置（不 begin/
            // commit、不挂输入输出）。音频在进视频/切档/
            // 换镜头/首次授权时已一次配齐；此处只核对就绪，
            // 未就绪降级无声录制并明示，绝不硬上闪退。
            let audioInputReady = withAudio
                && self.audioInput != nil
                && self.session.inputs.contains(self.audioInput!)
            let audioOutputReady = self.queueUsesWriter120
                ? self.session.outputs.contains(self.writerAudioOutput)
                    && (self.writerAudioOutput.connection(with: .audio)?
                        .isEnabled ?? false)
                : self.movieOutput.connection(with: .audio) != nil
            let effectiveWithAudio = audioInputReady && audioOutputReady
            if withAudio, !effectiveWithAudio {
                BootLog.write("record audio fallback silent inputReady=\(audioInputReady) outputReady=\(audioOutputReady) writer120=\(self.queueUsesWriter120)")
            }
            let silentToast = withAudio && !effectiveWithAudio
                ? "录制中（音频未就绪，无声）"
                : effectiveWithAudio
                    ? "录制中" : "录制中（无麦克风权限，无声）"
            // 录制方向=按下录制时设备方向（横拍录横视频），镜像与预览一致
            if let recordAngle { self.queueCaptureRotationAngle = recordAngle }
            self.applyConnectionSettings()
            if !self.session.isRunning {
                self.session.startRunning()
            }
            guard self.session.isRunning,
                  self.device != nil, !self.session.inputs.isEmpty,
                  self.recordOutputReady else {
                BootLog.write("record aborted notReady running=\(self.session.isRunning) inputs=\(self.session.inputs.count) writer120=\(self.queueUsesWriter120) recordOutputReady=\(self.recordOutputReady)")
                DispatchQueue.main.async {
                    self.isRecording = false
                    self.onVideoMessage?("相机未就绪，请重试")
                }
                return
            }
            if self.queueUsesWriter120 {
                // 实时 120：武装 writer 等首帧建文件，样本
                // PTS 原样写入，不经 MovieFileOutput 重定时
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("video-\(UUID().uuidString).mov")
                var sampleRate = 48000.0
                var channels = 2
                if let mic = self.audioInput?.device,
                   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(
                       mic.activeFormat.formatDescription)?.pointee {
                    if asbd.mSampleRate > 0 {
                        sampleRate = asbd.mSampleRate
                    }
                    if asbd.mChannelsPerFrame > 0 {
                        channels = Int(asbd.mChannelsPerFrame)
                    }
                }
                self.armWriter120(
                    url: url,
                    metadata: self.movieMetadataItems(
                        location: recordLocation),
                    hdrMode: self.queueVideoHDRMode,
                    withAudio: effectiveWithAudio,
                    audioSampleRate: sampleRate,
                    audioChannels: channels,
                    colorSpace: self.device?.activeColorSpace ?? .sRGB)
                BootLog.write("record start format=\(self.queueVideoFormat.label) writer120=true hdr=\(self.queueVideoHDRActive) audio=\(effectiveWithAudio)")
                DispatchQueue.main.async {
                    self.isRecording = true
                    self.recordingSeconds = 0
                    self.recordTimer?.invalidate()
                    self.recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                        self?.recordingSeconds += 1
                    }
                    self.onVideoMessage?(silentToast)
                }
                return
            }
            // 编码显式 HEVC（Apple 文档 Recording movies in
            // alternative formats）：commit 后、录制前在连接上
            // 下发，只下发 codec 不带 profile；不拦截不降档，
            // available 不含 hevc 时走系统默认并记日志。
            if let conn = self.movieOutput.connection(with: .video),
               conn.isEnabled,
               self.session.outputs.contains(self.movieOutput),
               self.movieOutput.availableVideoCodecTypes
                   .contains(.hevc) {
                // HDR 时按 Apple Dolby Vision 文档下发全套：
                // HEVC Main10 + Rec.2020/HLG 色彩属性 +
                // HDR 元数据自动插入；只下发 codec 会被编
                // 成 Main 8-bit SDR（真机无杜比标识根源）。
                // 每个键先查 supportedOutputSettingsKeys，
                // 不支持的键不下发防抛异常。
                var settings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.hevc]
                if self.queueVideoHDRActive {
                    let supported = Set(self.movieOutput
                        .supportedOutputSettingsKeys(for: conn))
                    // Main10 只给杜比 8.4（HLG+10bit 已严格
                    // 判定）；纯 HLG 8-bit format 硬下发
                    // Main10 profile 会抛异常，只下发色彩
                    // 属性走 HLG 编码不冒充杜比
                    if self.queueVideoHDRMode == .dolbyVision84,
                       supported.contains(AVVideoProfileLevelKey) {
                        settings[AVVideoProfileLevelKey] =
                            kVTProfileLevel_HEVC_Main10_AutoLevel
                            as String
                    }
                    if supported.contains(AVVideoColorPropertiesKey) {
                        settings[AVVideoColorPropertiesKey] = [
                            AVVideoColorPrimariesKey:
                                AVVideoColorPrimaries_ITU_R_2020,
                            AVVideoTransferFunctionKey:
                                AVVideoTransferFunction_ITU_R_2100_HLG,
                            AVVideoYCbCrMatrixKey:
                                AVVideoYCbCrMatrix_ITU_R_2020]
                    }
                    if supported.contains(
                        AVVideoCompressionPropertiesKey) {
                        var compression: [String: Any] = [
                            AVVideoExpectedSourceFrameRateKey:
                                Int(self.queueVideoFormat.fps)]
                        // HDR 元数据自动插入只给 DV 8.4
                        // （HLG+10bit 已严格判定）；纯 HLG
                        // 不冒充杜比元数据
                        if self.queueVideoHDRMode == .dolbyVision84 {
                            compression[
                                kVTCompressionPropertyKey_HDRMetadataInsertionMode
                                as String] =
                                kVTHDRMetadataInsertionMode_Auto as String
                        }
                        settings[AVVideoCompressionPropertiesKey] =
                            compression
                    }
                }
                self.movieOutput.setOutputSettings(settings, for: conn)
                BootLog.write("record settings hdr=\(self.queueVideoHDRActive) mode=\(self.queueVideoHDRMode) keys=\(settings.keys.sorted())")
            }
            BootLog.write("record codecs available=\(self.movieOutput.availableVideoCodecTypes.map(\.rawValue)) subtype=\(self.device.map { CMFormatDescriptionGetMediaSubType($0.activeFormat.formatDescription) } ?? 0)")
            // 全量 metadata：创建时间/机型/软件/镜头参数/位置
            self.movieOutput.metadata = self.movieMetadataItems(
                location: recordLocation)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("video-\(UUID().uuidString).mov")
            BootLog.write("record start format=\(self.queueVideoFormat.label) hdr=\(self.queueVideoHDRActive) audio=\(effectiveWithAudio)")
            // 无声兜底时关 movie 音频连接，防残留输入偷录；
            // 有声时确保连接开启（连接属性可直接改，不重配会话）
            if let audioConn = self.movieOutput.connection(with: .audio),
               audioConn.isEnabled != effectiveWithAudio {
                audioConn.isEnabled = effectiveWithAudio
            }
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
            DispatchQueue.main.async {
                self.isRecording = true
                self.recordingSeconds = 0
                self.recordTimer?.invalidate()
                self.recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    self?.recordingSeconds += 1
                }
                self.onVideoMessage?(silentToast)
            }
        }
    }
}


// MARK: - Live 相机（视频管线防抖 + 滤镜烘片段）

extension CameraManager {
    /// ContentView 同步当前滤镜：参数一变立即更新，合成时
    /// 读最新值，绝不缓存旧滤镜（Fu：优化不能把功能优化没）
    func setLiveFilter(stock: FilmStock, adj: FilmAdjustments,
                       cubeLUT: CubeLUT?) {
        liveFilterLock.lock()
        // 未变化的重复同步直接跳过（UI 高频 onChange）；
        // 任一参数变化立即写入，合成读到的恒是最新值，
        // 不存在缓存旧参数的问题
        let unchanged = liveFilterStock == stock
            && liveFilterAdj == adj
            && liveFilterCube?.id == cubeLUT?.id
            && liveFilterCube?.data.count == cubeLUT?.data.count
        if !unchanged {
            liveFilterStock = stock
            liveFilterAdj = adj
            liveFilterCube = cubeLUT
        }
        liveFilterLock.unlock()
    }

    private func clearLiveRing() {
        liveQueue.async {
            self.liveRingFrames.removeAll()
            self.stateLock.lock()
            self.liveRingAudio.removeAll()
            self.stateLock.unlock()
        }
    }

    /// 环形缓冲存降采样 JPEG 帧（1080 宽）：4K 原始帧
    /// 90 张内存爆炸，JPEG 约 9MB。编码忙时丢帧不积压，
    /// 预览帧回调绝不被编码阻塞。
    private func appendLiveRingFrame(_ image: CIImage, time: Double) {
        // 派发前门控：编码忙或距上次编码 <1/30 秒直接丢帧，
        // liveQueue 不堆积；环形片段 30fps 足够（静图取
        // lastFrame 全尺寸帧，不受此节流）
        liveRingGateLock.lock()
        let accepted = !liveEncodeBusy && !liveSynthesizingGate
            && (time - lastLiveRingEncodeTime >= 1.0 / 30.0
                || time < lastLiveRingEncodeTime)
        if accepted {
            liveEncodeBusy = true
            lastLiveRingEncodeTime = time
        }
        liveRingGateLock.unlock()
        guard accepted else { return }
        liveQueue.async {
            defer {
                self.liveRingGateLock.lock()
                self.liveEncodeBusy = false
                self.liveRingGateLock.unlock()
            }
            var frame = image
            // 长边封顶 1280（竖帧 2160x3840 旧版只看宽
            // 缩到 1920x3413，90 帧合成内存爆炸偶发闪退）
            let longSide = max(frame.extent.width, frame.extent.height)
            if longSide > 1280 {
                let scale = 1280 / longSide
                frame = frame.transformed(
                    by: CGAffineTransform(scaleX: scale, y: scale))
            }
            guard let data = try? FilmProcessor.shared.context
                .jpegRepresentation(of: frame,
                                    colorSpace: FilmProcessor.sRGBSpace,
                                    options: [CIImageRepresentationOption(
                                        rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.82])
            else { return }
            self.liveRingFrames.append((time, data))
            self.liveRingFrames.removeAll { time - $0.time > 3.5 }
        }
    }

    /// Live 点按照片：取最新全尺寸帧走现有直存管线套滤镜
    func captureLiveStill() {
        guard isLiveMode, state == .running, !isCapturing,
              !isLiveSynthesizing else { return }
        frameLock.lock(); let frame = lastFrame; frameLock.unlock()
        guard let frame else {
            onVideoMessage?("画面未就绪，请重试")
            return
        }
        deliverLiveCapture(still: frame, liveURL: nil)
    }

    /// Live 长按：定格静图，等后 1.5 秒进环形缓冲后合成
    /// 前后各 1.5 秒片段（滤镜逐帧烘入）。合成失败只丢
    /// 片段、静图照常保存，绝不丢照片。
    func captureLivePhoto() {
        guard isLiveMode, state == .running, !isCapturing,
              !isLiveSynthesizing else { return }
        frameLock.lock(); let frame = lastFrame; frameLock.unlock()
        guard let frame else {
            onVideoMessage?("画面未就绪，请重试")
            return
        }
        isLiveSynthesizing = true
        isCapturing = true
        // 不在按下时关环形门控（GPT 审查 P0）：后 1.5 秒
        // 帧还要进环形缓冲，门控改到快照冻结后、合成前
        onVideoMessage?("Live 合成中，保持稳定…")
        // 配对标识在按下时生成：同一 UUID 写进片段
        // content.identifier 并随 CapturedPhoto 交给保存层
        // 写静图 MakerApple 17，两边一致系统才认 Live
        let liveID = UUID().uuidString
        LocationTracker.shared.refresh()
        let pressLocation = LocationTracker.shared.latestLocation
        // 按下瞬间定格拍摄参数（ISO/快门/镜头/滤镜），
        // 合成耗时 1.5 秒后 device 状态已变，不拿事后值冒充
        let pressMetadata = currentShootingMetadata(
            filterName: liveFilterName(),
            pixelSize: frame.extent.size, location: pressLocation)
        let pressTime = CACurrentMediaTime()
        // 静图按下瞬间物化拷贝（GPT 审查 P0）：lastFrame
        // 背靠像素缓冲池，延迟物化时缓冲可能已被回收复用
        let stillCopy: CIImage = {
            if let cg = FilmProcessor.shared.context
                .createCGImage(frame, from: frame.extent) {
                return CIImage(cgImage: cg)
            }
            return frame
        }()
        // 环形帧时间戳是采集时钟，与 CACurrentMediaTime 同源
        liveQueue.asyncAfter(deadline: .now() + 1.55) {
            // 快照冻结（数组拷贝，独立于环形缓冲后续写入），
            // 此刻才关门控暂停环形编码，合成与编码不并发
            // 抢共享 CIContext；后 1.5 秒帧已完整入环
            let frames = self.liveRingFrames.filter {
                $0.time >= pressTime - 1.55 && $0.time <= pressTime + 1.55
            }
            self.stateLock.lock()
            let audio = self.liveRingAudio.filter {
                $0.time >= pressTime - 1.55 && $0.time <= pressTime + 1.55
            }
            self.stateLock.unlock()
            self.liveRingGateLock.lock()
            self.liveSynthesizingGate = true
            self.liveRingGateLock.unlock()
            self.synthesizeLiveClip(
                frames: frames, audio: audio, pressTime: pressTime,
                aspect: self.captureAspect, liveContentIdentifier: liveID,
                location: pressLocation) { url in
                self.liveRingGateLock.lock()
                self.liveSynthesizingGate = false
                self.liveRingGateLock.unlock()
                DispatchQueue.main.async {
                    self.isLiveSynthesizing = false
                    self.isCapturing = false
                    if url == nil {
                        self.onVideoMessage?("Live 合成失败，已保存照片")
                    }
                    self.deliverLiveCapture(
                        still: stillCopy, liveURL: url,
                        liveContentIdentifier: url == nil ? nil : liveID,
                        metadata: pressMetadata,
                        location: pressLocation)
                }
            }
        }
    }

    /// 当前 Live 滤镜名（EXIF UserComment 用，与直存管线
    /// 命名口径一致）；参数变化由 setLiveFilter 立即更新，
    /// 这里读到的恒是最新值，不缓存旧滤镜名。
    private func liveFilterName() -> String? {
        liveFilterLock.lock()
        let stock = liveFilterStock
        let adj = liveFilterAdj
        liveFilterLock.unlock()
        guard let stock else { return nil }
        return adj.originalMode
            ? (adj.sharpeningEnabled ? "原生" : "油润直出")
            : "\(stock.cameraName) · \(stock.name)"
                + " · 强度 \(Int((adj.strength * 100).rounded()))%"
    }

    private func deliverLiveCapture(
        still: CIImage, liveURL: URL?,
        liveContentIdentifier: String? = nil,
        metadata: [String: Any]? = nil,
        location: CLLocation? = nil) {
        LocationTracker.shared.refresh()
        let captureLocation = location
            ?? LocationTracker.shared.latestLocation
        // 静图全量 EXIF：相机/镜头/ISO/焦距/光圈/快门/GPS/
        // 滤镜。长按路径用按下瞬间定格的 metadata，点按
        // 路径此刻现采 device 状态，两条都不再交空字典。
        let captureMetadata = metadata ?? currentShootingMetadata(
            filterName: liveFilterName(),
            pixelSize: still.extent.size, location: captureLocation)
        let capture = CapturedPhoto(
            orientedImage: still, rawData: nil, liveURL: liveURL,
            size: still.extent.size, isRAW: false,
            cropAspect: captureAspect,
            location: captureLocation,
            metadata: captureMetadata,
            liveContentIdentifier: liveContentIdentifier,
            isLiveCameraCapture: true)
        DispatchQueue.main.async {
            self.lastCaptureInfo = liveURL != nil
                ? "Live · 防抖合成" : "Live 相机照片"
            self.onCapture?(capture)
        }
    }

    /// 片段合成（liveQueue）：逐帧解码 JPEG -> 同款滤镜 ->
    /// AVAssetWriter HEVC。静图由直存管线套同一滤镜，
    /// 两边同色。音频有样本才加音轨，失败静音不拖垮片段。
    private func synthesizeLiveClip(
        frames: [(time: Double, data: Data)],
        audio: [(time: Double, buffer: CMSampleBuffer)],
        pressTime: Double, aspect: CGFloat?,
        liveContentIdentifier: String, location: CLLocation?,
        completion: @escaping (URL?) -> Void) {
        guard frames.count >= 10,
              let firstRaw = CIImage(data: frames[0].data) else {
            completion(nil); return
        }
        // 片段与静图同画幅中心裁切，配对画幅一致
        func croppedToAspect(_ image: CIImage) -> CIImage {
            guard let aspect, aspect > 0 else { return image }
            let e = image.extent
            guard e.width > 0, e.height > 0 else { return image }
            let current = e.width / e.height
            if abs(current - aspect) < 0.01 { return image }
            let size = current > aspect
                ? CGSize(width: e.height * aspect, height: e.height)
                : CGSize(width: e.width, height: e.width / aspect)
            return image.cropped(to: CGRect(
                x: e.midX - size.width / 2, y: e.midY - size.height / 2,
                width: size.width, height: size.height))
        }
        let first = croppedToAspect(firstRaw)
        liveFilterLock.lock()
        let stock = liveFilterStock ?? FilmStock.all[0]
        let adj = liveFilterAdj
        let cube = liveFilterCube
        liveFilterLock.unlock()
        let width = Int(first.extent.width) / 2 * 2
        let height = Int(first.extent.height) / 2 * 2
        guard width > 0, height > 0 else { completion(nil); return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-\(UUID().uuidString).mov")
        guard let writer = try? AVAssetWriter(outputURL: url,
                                              fileType: .mov) else {
            completion(nil); return
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width, AVVideoHeightKey: height])
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String:
                    kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height])
        guard writer.canAdd(videoInput) else { completion(nil); return }
        writer.add(videoInput)
        var audioInput: AVAssetWriterInput?
        if !audio.isEmpty {
            // 音频参数取源样本真实格式（写死 44.1k/单声道与
            // 48k 源不匹配时 append 抛异常偶发闪退）
            var sampleRate = 48000.0
            var channels = 1
            if let desc = CMSampleBufferGetFormatDescription(audio[0].buffer),
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                if asbd.mSampleRate > 0 { sampleRate = asbd.mSampleRate }
                if asbd.mChannelsPerFrame > 0 {
                    channels = Int(asbd.mChannelsPerFrame)
                }
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }
        // Live 配对标识（与静图 MakerApple 17 同一 UUID，
        // 按下时生成随 CapturedPhoto 传递）+ 静图时刻 +
        // 创建时间/机型/软件/镜头/位置全量 metadata
        let idItem = AVMutableMetadataItem()
        idItem.keySpace = .quickTimeMetadata
        idItem.key = "com.apple.quicktime.content.identifier" as NSString
        idItem.value = liveContentIdentifier as NSString
        idItem.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [idItem]
            + movieMetadataItems(location: location)
        // still-image-time 必须是独立定时元数据轨道
        // （GPT 审查 P0），不是顶层 metadata 项：用
        // AVAssetWriterInputMetadataAdaptor 写 timed sample，
        // 时间点 = 按下时刻在片段中的偏移
        var metadataAdaptor: AVAssetWriterInputMetadataAdaptor?
        var metadataInput: AVAssetWriterInput?
        var formatDesc: CMMetadataFormatDescription?
        let spec: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier
                as String:
                "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType
                as String: kCMMetadataBaseDataType_SInt8 as String]
        let descStatus = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray,
            formatDescriptionOut: &formatDesc)
        if descStatus == noErr, let formatDesc {
            let input = AVAssetWriterInput(
                mediaType: .metadata, outputSettings: nil,
                sourceFormatHint: formatDesc)
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                metadataInput = input
                metadataAdaptor = AVAssetWriterInputMetadataAdaptor(
                    assetWriterInput: input)
            }
        }
        guard writer.startWriting() else {
            BootLog.write("live writer start failed: \(String(describing: writer.error))")
            completion(nil); return
        }
        writer.startSession(atSourceTime: .zero)
        if let metadataAdaptor {
            let timeItem = AVMutableMetadataItem()
            // 无系统常量（quickTimeMetadataStillImageTime
            // 不存在），用 mdta 标识字符串；真机 Live 的
            // 样本值恒 -1，时刻由样本 PTS 表达
            timeItem.identifier = AVMetadataIdentifier(
                rawValue: "mdta/com.apple.quicktime.still-image-time")
            timeItem.dataType = kCMMetadataBaseDataType_SInt8 as String
            timeItem.value = NSNumber(value: -1)
            let stillOffset = max(0, pressTime - frames[0].time)
            let group = AVTimedMetadataGroup(
                items: [timeItem],
                timeRange: CMTimeRange(
                    start: CMTime(seconds: stillOffset,
                                  preferredTimescale: 600),
                    duration: CMTime(value: 1, timescale: 600)))
            if !metadataAdaptor.append(group) {
                BootLog.write("live still-image-time append failed: \(String(describing: writer.error))")
            }
        }
        metadataInput?.markAsFinished()
        let startTime = frames[0].time
        var pool: CVPixelBufferPool?
        let poolStatus = CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height] as CFDictionary, &pool)
        if poolStatus != kCVReturnSuccess || pool == nil {
            BootLog.write("live pixel pool failed status=\(poolStatus)")
            writer.cancelWriting(); completion(nil); return
        }
        var appended = 0
        var lastPTS = -1.0
        for (index, frame) in frames.enumerated() {
          autoreleasepool {
            guard let raw = CIImage(data: frame.data) else { return }
            let ci = croppedToAspect(raw)
            let processed = FilmProcessor.shared.process(
                ci, stock: stock, adj: adj, cubeLUT: cube,
                seed: CGFloat(index), preview: false)
            var pixelBuffer: CVPixelBuffer?
            if let pool {
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
            }
            guard let pixelBuffer else { return }
            let placed = processed.transformed(by: CGAffineTransform(
                translationX: -processed.extent.origin.x,
                y: -processed.extent.origin.y))
            FilmProcessor.shared.context.render(
                placed, to: pixelBuffer,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                colorSpace: FilmProcessor.sRGBSpace)
            // pts 严格递增（重复/倒退 pts writer 报错）
            let rawPTS = max(0, frame.time - startTime)
            let ptsSeconds = max(rawPTS, lastPTS + 1.0 / 60.0)
            lastPTS = ptsSeconds
            let pts = CMTime(seconds: ptsSeconds,
                             preferredTimescale: 600)
            var waited = 0
            while !videoInput.isReadyForMoreMediaData, waited < 200,
                  writer.status == .writing {
                Thread.sleep(forTimeInterval: 0.005); waited += 1
            }
            if writer.status == .writing {
                if adaptor.append(pixelBuffer,
                                  withPresentationTime: pts) {
                    appended += 1
                } else {
                    BootLog.write("live video append failed: \(String(describing: writer.error))")
                }
            }
          }
        }
        videoInput.markAsFinished()
        if let audioInput {
            var lastAudioPTS = -1.0
            for item in audio {
                // timing 条目数只能是 0/1/numSamples（官方
                // CMSampleBuffer.h），没有按条目数查询的 API：
                // 先 entryCount=0/arrayToFill=nil 查询实际条目数
                // （头文件只保证这种问法回填 entriesNeededOut，
                // 数组够大成功时不保证），再按实际值分配填充，
                // CreateCopy 也只传实际值（传 numSamples 会把
                // 未填充的空条目一起传进去被判 InvalidEntryCount）；
                // pts 严格递增；等 writer 就绪再 append，
                // 不就绪硬 append 会抛 ObjC 异常闪退
                let numSamples = CMSampleBufferGetNumSamples(
                    item.buffer)
                guard numSamples > 0 else { continue }
                var entriesNeeded: CMItemCount = 0
                let queryStatus =
                    CMSampleBufferGetSampleTimingInfoArray(
                        item.buffer, entryCount: 0,
                        arrayToFill: nil,
                        entriesNeededOut: &entriesNeeded)
                guard queryStatus == noErr,
                      entriesNeeded == 1 ||
                        entriesNeeded == numSamples else {
                    BootLog.write("live audio timing query failed status=\(queryStatus) entries=\(entriesNeeded) samples=\(numSamples)")
                    continue
                }
                var timings = [CMSampleTimingInfo](
                    repeating: CMSampleTimingInfo(),
                    count: entriesNeeded)
                let timingStatus =
                    CMSampleBufferGetSampleTimingInfoArray(
                        item.buffer, entryCount: entriesNeeded,
                        arrayToFill: &timings,
                        entriesNeededOut: nil)
                guard timingStatus == noErr else {
                    BootLog.write("live audio timing failed status=\(timingStatus)")
                    continue
                }
                let basePTS = max(0, item.time - startTime)
                guard basePTS > lastAudioPTS else { continue }
                let shift = basePTS
                    - timings[0].presentationTimeStamp.seconds
                for i in timings.indices {
                    timings[i].presentationTimeStamp = CMTime(
                        seconds: timings[i].presentationTimeStamp.seconds
                            + shift,
                        preferredTimescale: 600)
                }
                var copy: CMSampleBuffer?
                let copyStatus = CMSampleBufferCreateCopyWithNewTiming(
                    allocator: nil, sampleBuffer: item.buffer,
                    sampleTimingEntryCount: entriesNeeded,
                    sampleTimingArray: timings,
                    sampleBufferOut: &copy)
                guard copyStatus == noErr, let copy else {
                    BootLog.write("live audio copy failed status=\(copyStatus)")
                    continue
                }
                var waited = 0
                while !audioInput.isReadyForMoreMediaData,
                      waited < 100, writer.status == .writing {
                    Thread.sleep(forTimeInterval: 0.005)
                    waited += 1
                }
                if writer.status == .writing,
                   audioInput.isReadyForMoreMediaData,
                   audioInput.append(copy) {
                    lastAudioPTS = basePTS
                }
            }
            audioInput.markAsFinished()
        }
        writer.finishWriting {
            if writer.status == .failed {
                BootLog.write("live writer failed: \(String(describing: writer.error))")
            }
            let ok = writer.status == .completed && appended >= 10
                && FileManager.default.fileExists(atPath: url.path)
            BootLog.write("live synthesize frames=\(appended) audio=\(audio.count) ok=\(ok)")
            if !ok { try? FileManager.default.removeItem(at: url) }
            completion(ok ? url : nil)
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
        saveRecordedVideo(url: outputFileURL, error: error)
    }
}
