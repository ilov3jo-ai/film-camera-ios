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
    /// 会话被系统打断（来电/Siri/控制中心/切后台，续批五十五）：
    /// 打断期间预览冻结，UI 叠提示且快门明确拒绝，不装作能拍；
    /// 中断结束或回前台校验恢复后清除
    @Published var isInterrupted = false
    /// 机身热状态（续批五十五）：serious/critical 时预览降级
    /// + 连拍节流，防发热掉帧与系统杀后台保存任务
    @Published var thermalState: ProcessInfo.ThermalState =
        ProcessInfo.processInfo.thermalState
    /// 连拍节流记账（主线程独占）：上次拍照/Live 起始与
    /// 热提示上次弹出时刻（提示 5 秒内不重复弹）
    var lastCaptureStartAt: TimeInterval = 0
    var lastThermalToastAt: TimeInterval = 0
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
    var apertureValueStorage: Double = 16
    var apertureValue: Double {
        get { stateLock.lock(); defer { stateLock.unlock() }
              return apertureValueStorage }
        set { stateLock.lock()
              let crossed = (apertureValueStorage < 15.9)
                  != (newValue < 15.9)
              apertureValueStorage = newValue
              stateLock.unlock()
              if crossed {
                  sessionQueue.async {
                      self.captureConfigVerified = false
                  }
              } }
    }
    @Published var manualShutterSeconds: Double? = nil
    @Published var isoRange: ClosedRange<Float> = 50...3200
    @Published var shutterRange: ClosedRange<Double> = (1.0/8000)...1.0
    /// 当前自动 ISO/快门（滑杆初始位置与手动定格基准）
    @Published var currentISO: Float = 100
    /// 油润暗光保底提示（续批五十）：油润 48MP 且 ISO>=1600
    /// （24MP 且 >=3200）时为真，UI 弹一次建议切低像素档；
    /// 只建议不自动切档（像素是用户选择，不擅自改），
    /// ISO 回落到阈值 0.8 倍以下自动解除（迟滞防闪烁）
    @Published var oilyDarkHint = false
    /// 无 UI 订阅（只作手动定格记录）：不发布，
    /// 免每次曝光同步触发整个拍摄页重算（流畅专项）
    var currentShutterSeconds: Double = 1.0/250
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
    /// 顶栏显示的实际生效像素档（切镜头当帧乐观发布，
    /// 会话重配后由 applyPhotoTier 校正）：偏好 48 切
    /// 超广角实际降档时顶栏立即跟随，不再恒显偏好档
    @Published var displayResolution: PhotoResolution = .mp24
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
    /// 微距两档（Fu 2026-12-31 定版）：自动=主摄对焦到
    /// 最近限位仍合不上焦（主体太近）时自动切超广角镜头
    /// 并裁切到当前显示倍率（1× 构图不变，超广角最近
    /// 对焦约 2cm），与官方自动微距同原理，主体远离自动
    /// 切回主摄；关=永不自动触发，生效中立即切回主摄。
    /// 不设强制开档。顶栏花朵图标在闪光与 HDR 中间，
    /// 点按呼出自动/关两档弹窗（与顶栏其他弹窗同款）；
    /// 模式持久化记住（旧布尔开关迁移：关->关，开/无->自动；
    /// 短暂三档版存的 on 迁移为自动）。
    enum MacroMode: String {
        case auto, off
        static var persisted: MacroMode {
            if let raw = UserDefaults.standard
                .string(forKey: "macroMode") {
                if raw == "on" { return .auto }
                if let mode = MacroMode(rawValue: raw) {
                    return mode
                }
            }
            let legacy = UserDefaults.standard
                .object(forKey: "macroAutoEnabled") as? Bool
            return legacy == false ? .off : .auto
        }
    }
    @Published var isMacroActive = false
    @Published var macroMode: MacroMode = .persisted
    /// 当前拍摄画幅（宽/高），UI 顶栏画幅图标设置，拍后编辑页
    /// 据此裁切。主线程写、会话/Live 队列读，锁保护（P0）。
    var captureAspectStorage: CGFloat? = 3.0 / 4.0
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
    /// 整机提速：上一张处理中再按快门不吞掉，排队一张，
    /// 上一张释放快门后立即自动拍（单槽状态不变，不做多张队列）
    private var queuedCaptureWantLive: Bool?
    /// AE/AF 长按锁定（续批四十九）：锁定后场景变化不自动
    /// 恢复连续对焦/测光，点按取景或切模式解锁
    @Published var aeAfLocked = false
    @Published var maxPhotoSizeText = "—"
    @Published var lastCaptureInfo = ""
    @Published var errorMessage: String?
    /// 视频模式（原始相机录制，不套胶片/颗粒）；录制状态与时长
    @Published var isVideoMode = false
    /// Live 相机模式（系统 Live：静图滤镜+片段原样，Fu 定版）
    @Published var isLiveMode = false
    @Published var isLiveSynthesizing = false
    @Published var isRecording = false
    /// 录制计时独立仓（流畅专项）：每秒发布只刷顶栏
    /// 计时小窗，不再重算整个拍摄页；recordingSeconds
    /// 转发保留旧调用点口径
    let recordingClock = RecordingClock()
    var recordingSeconds: Int {
        get { recordingClock.seconds }
        set { recordingClock.seconds = newValue }
    }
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
    var pipelineGeneration = 0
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

    let session = AVCaptureSession()
    /// 视频模式原生预览层直连会话（Fu：套用原生管线）
    var captureSession: AVCaptureSession { session }
    let sessionQueue = DispatchQueue(label: "film.camera.session")
    let videoOutput = AVCaptureVideoDataOutput()
    let photoOutput = AVCapturePhotoOutput()
    let movieOutput = AVCaptureMovieFileOutput()
    let audioOutput = AVCaptureAudioDataOutput()
    let liveQueue = DispatchQueue(label: "film.camera.live")
    /// Live 环形 JPEG 编码专用并发队列（续批六十六）：
    /// 旧版编码与音频回调/合成共用 liveQueue 串行队列，
    /// 单帧编码慢时后续帧全被 busy 门控丢弃，环里只剩
    /// 稀疏帧，合成片段播放像两帧跳。双路编码+按时间
    /// 插入环形缓冲，30fps 不因单帧慢整段丢帧
    let liveEncodeQueue = DispatchQueue(
        label: "film.camera.live.encode",
        qos: .userInitiated, attributes: .concurrent)
    var audioInput: AVCaptureDeviceInput?
    var recordTimer: Timer?
    /// 变焦发布合并（续批五十二，主线程独占）：捏合高频
    /// 回调每步发布 zoom 会让整个拍摄页每步重算；发布
    /// 封顶约 30Hz，间隔内的最新值尾随补发，松手后
    /// 最终倍率精确到位（设备变焦本身不节流、立即生效）
    var lastZoomPublishAt: TimeInterval = 0
    var pendingZoomPublish: DispatchWorkItem?
    var device: AVCaptureDevice?
    var pendingStill: (data: Data, size: CGSize, image: CIImage, metadata: [String: Any])?
    var pendingDepthImage: CIImage?
    var pendingMatteImage: CIImage?
    var pendingGainMapImage: CIImage?
    var pendingHDRHeadroom: Float = 0
    var pendingCaptureHDR = true
    var pendingRawData: Data?
    var pendingLiveURL: URL?
    var expectingLive = false
    var expectingRaw = false
    var captureTimeout: DispatchWorkItem?
    /// 当前拍摄的 uniqueID：超时/失败后迟到的回调凭此丢弃，防串到下一张
    var currentCaptureID: Int64?
    /// 快门按下时刻（拍照提速计时：按下->静图回调完成，
    /// 与保存段日志拼全链路，真机定位瓶颈段）
    var capturePressAt: TimeInterval = 0
    /// 会话队列副本：避免帧/会话线程跨线程读 @Published（数据竞态）
    var queueResolution: PhotoResolution = .mp24
    var queueRawEnabled = false
    var queueMirrorFront = true
    var queueLiveEnabled = false
    var queueLiveStabilization: LiveStabilizationLevel = .off
    var queueManualISO: Float? = nil
    var queueManualShutterSeconds: Double? = nil
    var queueExposureBias: Float = 0
    /// 实际生效像素档（Live 约束下可能低于用户偏好
    /// queueResolution）
    var actualPhotoTier: PhotoResolution = .mp24
    var isReconciling = false
    /// 防抖下发代次（会话队列独占）：每次非 quiet 下发递增，
    /// settled 复核只认最新一次，旧复核（reconcile 后紧跟
    /// setLiveStabilization 等）直接作废不重复发布/提示
    var stabilizationApplyGeneration = 0
    static let hlgColorSpace = CGColorSpace(
        name: CGColorSpace.itur_2100_HLG) ?? FilmProcessor.sRGBSpace
    var queueVideoMode = false
    /// Live 模式是照片管线变体：queueVideoMode=false 且本标记 true；纯视频 queueVideoMode=true 且本标记 false
    var queueLiveMode = false
    var queueVideoFormat: VideoFormatOption = .hd30
    var queueOriginalMode = false
    var queueSharpeningEnabled = false
    /// 油润预设判定（会话队列）：油润=原片+无锐化、原生=
    /// 原片+锐化、胶片=非原片（ContentView 预设口径，经
    /// setOriginalMode 同步，无需 UI 新增钩子）。油润高光
    /// 易过曝，设备曝光补偿叠加 -0.08EV（见
    /// applyExposureBiasToDevice），原生/胶片不叠加。
    var queueOilyPreset: Bool {
        queueOriginalMode && !queueSharpeningEnabled
    }
    // 续批七十三：-0.3 一律压暗致油润比原生暗约三成
    // （Fu 两组 A/B 实测），收至 -0.08 只留高光余量，
    // 中间调亮度靠影调曲线补回接近原生
    static let oilyExposureOffsetEV: Float = -0.08
    var queueVideoHDRActive = false
    /// 视频 HDR 模式（GPT 审查 P1）：SDR/HLG/Dolby Vision
    /// 8.4 分开判定，不再一个 Bool 包打天下。DV 只在
    /// HLG 色彩空间 + 10-bit format 同时满足时声明，
    /// isVideoHDRSupported 单独为真不声明 HLG/DV。
    /// 本项目自定义枚举（AVFoundation 无 VideoHDRMode
    /// 类型，勿与系统类型混淆）；声明、bestCandidate
    /// 返回值与全部调用处统一用此类型，不做强转。
    enum VideoHDRMode { case sdr, hlg, dolbyVision84 }
    var queueVideoHDRMode: VideoHDRMode = .sdr
    /// 当前档位 format 是否真支持（帧率硬筛选结果）：
    /// 不支持时录制直接明示拦截，不拿旧 format 静默降级
    /// 冒充所选档位录制。
    var queueVideoFormatSupported = true
    var queueFrontLandscapeSim = false
    /// 成片连接旋转角（会话队列副本）：随设备物理方向变，竖拍 90/横拍 0 或 180。
    /// 预览连接恒 90（UI 竖屏锁定），只有照片/视频连接跟随设备方向。
    var queueCaptureRotationAngle: CGFloat = 90
    /// 连接层是否已做前置镜像（支持时为 true，帧/成片不再手动翻转，防双重镜像）
    var previewMirroredByConnection = false
    var photoMirroredByConnection = false
    var pendingLocation: CLLocation?
    var pendingCropAspect: CGFloat?
    /// 拍摄瞬间新鲜读到的设备方向角（平放/未知为 nil）：方向兜底只认它，
    /// 不认 queueCaptureRotationAngle 的旧值，防平放/换握后误转 90°。
    var pendingFreshCaptureAngle: CGFloat?
    var pendingOriginalDisplayReady = false
    /// 最近点按对焦点（成片归一化坐标）与恢复连续对焦的计时令牌
    var lastFocusPoint: CGPoint?
    var focusRestoreToken = 0
    /// AE/AF 锁定会话队列副本（subjectAreaDidChange 守卫用）
    var queueAeAfLocked = false
    /// 照片配置已定版（续批四十九）：reconcile 成功后置真，
    /// 连拍/高频点按不再每张 begin/commit 重配会话；
    /// 像素/RAW/光圈深度开关/切模式/换镜头时失效重探
    var captureConfigVerified = false
    var lastZoomApplied: CGFloat = 0
    /// 显示倍率会话队列副本
    var queueDisplayZoom: CGFloat = 1.0
    var lastExposureApplied: Float = .nan
    // Live 相机环形缓冲（liveQueue 独占）：JPEG 帧 + 音频样本，
    // 保留约 3.5 秒供长按合成前 1.5s + 后 1.5s
    var liveRingFrames: [(time: Double, data: Data, angle: CGFloat)] = []
    var liveRingAudio: [(time: Double, buffer: CMSampleBuffer)] = []
    /// 在飞编码数（liveRingGateLock 保护，上限 2）
    var liveEncodeInFlight = 0
    var liveFilterStock: FilmStock?
    var liveFilterAdj = FilmAdjustments()
    var liveFilterCube: CubeLUT?
    let liveFilterLock = NSLock()
    /// 跨线程共享状态锁（P0）：帧回调队列读、会话队列写的
    /// 管线状态走不可变快照；apertureValue/captureAspect
    /// 的 backing 与 liveRingAudio 亦由此锁保护。
    let stateLock = NSLock()
    /// 帧回调所需管线状态的不可变快照：会话队列在状态
    /// 变更处 publishFrameState() 整包替换，帧/音频回调
    /// 一次加锁取整包，永不逐字段跨线程读 queue* 副本
    /// （旧版帧队列直读会话队列写的 queueVideoHDRActive/
    /// currentPosition/queueMirrorFront 等，数据竞态）。
    struct FrameState {
        var hdrActive = false
        var position: AVCaptureDevice.Position = .back
        var mirrorFront = true
        var previewMirrored = false
        var photoMirrored = false
        var frontLandscapeSim = false
        var videoMode = false
        var liveMode = false
        var videoFormat: VideoFormatOption = .hd30
        var oilyPreset = false
        var photoTierRaw = 24
    }
    var frameStateStorage = FrameState()
    var frameStateSnapshot: FrameState {
        stateLock.lock(); defer { stateLock.unlock() }
        return frameStateStorage
    }
    /// 会话队列调用：把 queue* 副本整包发布为帧回调快照
    func publishFrameState() {
        let snap = FrameState(
            hdrActive: queueVideoHDRActive,
            position: currentPosition,
            mirrorFront: queueMirrorFront,
            previewMirrored: previewMirroredByConnection,
            photoMirrored: photoMirroredByConnection,
            frontLandscapeSim: queueFrontLandscapeSim,
            videoMode: queueVideoMode,
            liveMode: queueLiveMode,
            videoFormat: queueVideoFormat,
            oilyPreset: queueOilyPreset,
            photoTierRaw: actualPhotoTier.rawValue)
        stateLock.lock(); frameStateStorage = snap; stateLock.unlock()
    }

    var isConfigured = false
    /// 镜头（超广角/主摄/前后置）切换进行中，防捏合手势反复触发重配
    var isSwitchingLens = false
    /// 当前摄像头位置的会话队列副本（帧回调里读取，避免跨线程读 @Published）
    var currentPosition: AVCaptureDevice.Position = .back
    /// 超广角激活状态的会话队列副本（帧/变焦回调里读取，避免跨线程读 @Published）
    var currentUltraWide = false
    /// 自动微距会话队列状态：生效标志/手动关闭后的抑制
    /// （主体远离后解除，不跟用户抢）/近远判定连续采样数/
    /// 生效时刻（切入后 1.5 秒宽限，防对焦未稳误退）
    var macroActive = false
    /// 微距两档的会话队列副本（与持久化同源初始化，
    /// setMacroMode 同步更新）：关=永不切入，自动=近切远回
    var queueMacroMode: MacroMode = .persisted
    /// 微距切入失败后的重试时刻，防每 0.2 秒反复换镜头
    var macroNextEngageAttempt: TimeInterval = 0
    var macroSuppressed = false
    var macroNearSamples = 0
    var macroFarSamples = 0
    var macroEngagedAt: TimeInterval = 0
    var queueHasUltraWide = false
    /// 微距判定采样节流（帧队列独占，0.2 秒一次）
    var lastMacroSampleTime: Double = 0
    /// 最近一帧（供风格抽屉生成实时缩略图），帧回调线程写、主线程读，加锁
    let frameLock = NSLock()
    var lastFrame: CIImage?
    var lastPreviewAspect: CGFloat = 0
    var loggedFirstFrameAttachments = false
    /// 上次 onFrame 回调的帧时间戳（帧队列独占）：预览处理
    /// 封顶 60fps，不让 UI 管线高频跑；
    /// lastFrame/Live 环形缓冲不受节流影响，静图恒最新帧
    var lastPreviewCallbackTime: Double = 0
    /// 帧计时标签缓存（帧队列独占）：模式/热状态不变
    /// 不逐帧拼字符串（热标签本身 1 秒缓存）
    var captureTimingLabel = ""
    var captureTimingLabelKey = ""
    /// ISO 采样节流（帧队列独占，续批五十）：每秒读一次
    /// device.iso 发布 currentISO + 油润暗光提示判定，
    /// 不逐帧跨线程读、不逐帧触发 UI 重算
    var lastISOSampleTime: Double = 0
    var lastPublishedISO: Float = 0
    var lastOilyDarkHint = false
    /// Live 环形编码门控锁：帧队列派发前先抢门，编码忙/
    /// 未到 30fps 间隔直接丢帧，不让 liveQueue 堆积待编码
    /// 闭包（旧版每帧派发、忙时在队列里排队等检查）
    let liveRingGateLock = NSLock()
    var lastLiveRingEncodeTime: Double = 0
    /// Live 合成期间暂停环形编码：合成与编码同用共享
    /// CIContext 并发渲染是偶发闪退嫌疑，合成时只合成
    var liveSynthesizingGate = false

    /// 取景帧快照：渲染成小图拷贝，避免长期占着像素缓冲池。
    /// 相机未运行时返回 nil，UI 走渐变占位，不崩。
    /// 缩略图快照缓存（200ms）：风格抽屉一排缩略图共用
    /// 同一帧渲染结果，不逐个 createCGImage。只缓存原始
    /// 帧画面，滤镜/参数由调用方每次现套，参数变化立即
    /// 生效；200ms 后自动失效取新帧。
    var cachedSnapshot: (image: CIImage, at: Date)?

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
        NotificationCenter.default.addObserver(
            self, selector: #selector(thermalStateChanged),
            name: ProcessInfo.thermalStateDidChangeNotification,
            object: nil)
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

    @objc func deviceOrientationChanged() {
        guard let angle = Self.rotationAngle(for: UIDevice.current.orientation) else { return }
        sessionQueue.async {
            guard angle != self.queueCaptureRotationAngle else { return }
            self.queueCaptureRotationAngle = angle
            BootLog.verbose("device orientation -> capture rotationAngle \(angle)")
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
    func applyConnectionSettings() {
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
    static func centerCropped(_ image: CIImage, aspect: CGFloat) -> CIImage {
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

    @objc func sessionRuntimeError(_ note: Notification) {
        let err = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
        BootLog.write("session runtime error: \(String(describing: err))")
        // 媒体服务重置类错误可自愈：先尝试重启会话，失败才报错误界面
        sessionQueue.async {
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async {
                if self.session.isRunning {
                    self.state = .running
                    self.isRunning = true
                    self.isInterrupted = false
                } else {
                    self.state = .failed("相机运行时错误")
                    self.errorMessage = "相机运行时错误，请重开 App 再试"
                }
            }
        }
    }

    @objc func sessionInterrupted(_ note: Notification) {
        let reason = (note.userInfo?[
            AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
        BootLog.write("session interrupted reason=\(String(describing: reason))")
        DispatchQueue.main.async {
            self.isInterrupted = true
            self.isRunning = false
        }
    }

    /// 来电/切后台等中断结束后自动恢复预览，不让用户手动重开。
    /// 中断在后台结束时 startRunning 可能仍被系统拒绝，此时
    /// 保留 isInterrupted，回前台 recoverSessionIfNeeded 再试，
    /// 不假装已恢复（旧版无条件清状态会黑屏但按钮还能点）
    @objc func sessionInterruptionEnded(_ note: Notification) {
        BootLog.write("session interruption ended, restarting")
        sessionQueue.async {
            if !self.session.isRunning { self.session.startRunning() }
            let running = self.session.isRunning
            DispatchQueue.main.async {
                self.isRunning = running
                if running {
                    self.isInterrupted = false
                    self.state = .running
                }
            }
        }
    }

    /// 热状态变化（续批五十五）：发布给 UI 做预览降级/提示，
    /// 连拍节流在 thermalCaptureGate 按当前状态现算
    @objc func thermalStateChanged() {
        let state = ProcessInfo.processInfo.thermalState
        BootLog.write("thermal state -> \(state.rawValue)")
        DispatchQueue.main.async { self.thermalState = state }
    }

    /// 回前台会话校验（续批五十五，UI scenePhase=.active 调用，
    /// 主线程）：中断结束通知可能在后台错过/当时启动被拒，
    /// 回前台必须复核 session 真在跑，不留黑屏假活状态。
    /// 顺带补设备方向（后台横竖转过、通知错过时连接角度
    /// 不 stale，视频/Live 方向与 EXIF 口径一致）与权限
    /// 在系统设置里刚打开的恢复。录制中不改方向配置
    func recoverSessionIfNeeded(reason: String) {
        BootLog.write("recoverSessionIfNeeded \(reason) state=\(state) interrupted=\(isInterrupted)")
        if state == .denied {
            if AVCaptureDevice.authorizationStatus(for: .video)
                == .authorized { start() }
            return
        }
        guard isConfigured else {
            if state == .idle { start() }
            return
        }
        let angle = Self.rotationAngle(
            for: UIDevice.current.orientation)
        sessionQueue.async {
            if let angle, angle != self.queueCaptureRotationAngle {
                self.queueCaptureRotationAngle = angle
                if !self.movieOutput.isRecording {
                    self.session.beginConfiguration()
                    self.applyConnectionSettings()
                    self.session.commitConfiguration()
                }
            }
            if !self.session.isRunning { self.session.startRunning() }
            let running = self.session.isRunning
            BootLog.write("recoverSession running=\(running)")
            DispatchQueue.main.async {
                self.isRunning = running
                if running {
                    self.isInterrupted = false
                    self.state = .running
                } else {
                    // 仍被系统占用（另一 App 用相机等）：保留
                    // 打断态提示，中断结束通知到时自动恢复
                    self.isInterrupted = true
                }
            }
        }
    }

    /// 热/低电量连拍节流（续批五十五，主线程调用）：
    /// 返回 true 放行并记账。单张/间隔够久恒放行；发热时
    /// 高频连按直接拒绝并节流提示，不排队积压成片处理
    /// 与后台保存（系统发热杀任务的根源），快门不吞按装死
    func thermalCaptureGate() -> Bool {
        let now = Date().timeIntervalSince1970
        let interval: TimeInterval
        switch thermalState {
        case .critical:
            interval = LumenConstants.thermalCriticalCaptureInterval
        case .serious:
            interval = LumenConstants.thermalSeriousCaptureInterval
        default:
            interval = ProcessInfo.processInfo.isLowPowerModeEnabled
                ? LumenConstants.lowPowerCaptureInterval : 0
        }
        if interval > 0, now - lastCaptureStartAt < interval {
            if now - lastThermalToastAt > 5 {
                lastThermalToastAt = now
                onVideoMessage?("机身发热，已放慢连拍节奏")
            }
            return false
        }
        lastCaptureStartAt = now
        return true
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
                        self.errorMessage = "需要相机权限才能拍摄，请在系统设置里允许「Lueur」使用相机"
                    }
                }
            }
        default:
            state = .denied
            errorMessage = "相机权限未开启，请在系统设置里允许「Lueur」使用相机"
        }
    }

    /// 主线程把设置同步到会话队列副本（调用方在主线程）
    func syncQueueCopies() {
        let res = resolution, raw = rawEnabled
        let mirror = mirrorFront, live = false
        let liveStab = LiveStabilizationLevel.off // 防抖已屏蔽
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
    var effectiveStabilization: LiveStabilizationLevel {
        // 实况防抖已屏蔽，系统自动处理，恒 off
        guard false, queueLiveMode else { return .off }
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

    // MARK: 录制输出

    /// 当前录制输出就绪判定（会话队列）：纯视频只认
    /// movieOutput，守卫口径与实际录制一致。
    var recordOutputReady: Bool {
        session.outputs.contains(movieOutput)
            && (movieOutput.connection(with: .video)?.isEnabled ?? false)
    }
    /// 收敛录制输出集合（调用方已 beginConfiguration）：
    /// 纯视频只挂 movieOutput，Live/照片卸下。麦克风输入
    /// 在进视频/切档事务里由 ensureRecordingAudioInput
    /// 一并挂（录制瞬间分两次 commit、中间态音频输入无
    /// 音频输出会触发音频配置校验异常，见续批三十七）。
    func reconcileRecordOutputs(video: Bool, live: Bool,
                                        format: VideoFormatOption) {
        let wantMovie = video && !live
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

    // MARK: 配置

    func configure() {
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
        queueHasUltraWide = ultraWide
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
            if queueLiveMode {
                // 冷启动直进 Live 也挂麦克风（旧版只挂录制
                // 音频，Live 冷启动恒无声）
                ensureLiveAudioInput()
            } else {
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

    /// format 是否精确支持某防抖档（Enhanced 为 iOS 18+，
    /// 部署目标 iOS 17 必须可用性判断；低版本恒不支持）
    static func formatExactlySupportsStabilization(
        _ format: AVCaptureDevice.Format,
        _ mode: AVCaptureVideoStabilizationMode) -> Bool {
        if #available(iOS 18.0, *) {
            return format.isVideoStabilizationModeSupported(mode)
        }
        // iOS 17 无 Enhanced 档：其余档直接查
        return mode != .off
            && format.isVideoStabilizationModeSupported(mode)
    }

    /// format 是否满足所需防抖档：所需 cinematicExtended 时
    /// Enhanced 同属三级、亦算满足（下发时再按精确支持选档，
    /// 见 downgradedStabilizationMode）；off 恒满足。
    static func formatSupportsRequiredStabilization(
        _ format: AVCaptureDevice.Format,
        _ required: AVCaptureVideoStabilizationMode) -> Bool {
        if required == .off { return true }
        if formatExactlySupportsStabilization(format, required) {
            return true
        }
        if #available(iOS 18.0, *),
           required == .cinematicExtended {
            return format.isVideoStabilizationModeSupported(
                .cinematicExtendedEnhanced)
        }
        return false
    }

    /// 按 activeFormat 支持矩阵把目标防抖档降到最高可支持档
    /// （不高于所选）：三级 ext/Enhanced -> 二级 cinematic ->
    /// 一级 standard，全不支持返回 off。官方口径下 format
    /// 不支持的档 preferred 下发后 active 恒 off，与其假装
    /// 下发强档，不如明示降到真能生效的档。
    static func downgradedStabilizationMode(
        desired: AVCaptureVideoStabilizationMode,
        format: AVCaptureDevice.Format?)
        -> AVCaptureVideoStabilizationMode {
        guard desired != .off, let format else { return desired }
        let desiredLevel = LiveStabilizationLevel(mode: desired)
            .rawValue
        // 由高到低逐档精确查支持，首个命中即目标档
        if desiredLevel >= LiveStabilizationLevel.level3.rawValue {
            if formatExactlySupportsStabilization(
                format, .cinematicExtended) {
                return .cinematicExtended
            }
            if #available(iOS 18.0, *),
               format.isVideoStabilizationModeSupported(
                   .cinematicExtendedEnhanced) {
                return .cinematicExtendedEnhanced
            }
        }
        if desiredLevel >= LiveStabilizationLevel.level2.rawValue,
           formatExactlySupportsStabilization(format, .cinematic) {
            return .cinematic
        }
        if desiredLevel >= LiveStabilizationLevel.level1.rawValue,
           formatExactlySupportsStabilization(format, .standard) {
            return .standard
        }
        return .off
    }

    /// format 防抖支持矩阵日志串：standard/cinematic/extended
    /// (+Enhanced，iOS 17 记 na)，判定日志统一口径
    static func stabilizationMatrixDescription(
        _ format: AVCaptureDevice.Format) -> String {
        let std = format.isVideoStabilizationModeSupported(.standard)
        let cine = format.isVideoStabilizationModeSupported(.cinematic)
        let ext = format.isVideoStabilizationModeSupported(
            .cinematicExtended)
        var enh = "na"
        if #available(iOS 18.0, *) {
            enh = "\(format.isVideoStabilizationModeSupported(.cinematicExtendedEnhanced))"
        }
        return "std=\(std) cine=\(cine) ext=\(ext) extEnh=\(enh)"
    }

    /// 选中 format 判定日志串：视频尺寸/fps 区间/最高画质
    /// 标志/防抖支持矩阵，真机日志据此定位选错 format
    static func formatJudgeDescription(
        _ format: AVCaptureDevice.Format) -> String {
        let video = CMVideoFormatDescriptionGetDimensions(
            format.formatDescription)
        let fps = format.videoSupportedFrameRateRanges.map {
            String(format: "%.1f-%.1f", $0.minFrameRate,
                   $0.maxFrameRate)
        }.joined(separator: ",")
        return "video=\(video.width)x\(video.height) fps=[\(fps)] "
            + "highestPhoto=\(format.isHighestPhotoQualitySupported) "
            + "highPhoto=\(format.isHighPhotoQualitySupported) "
            + "stab[\(stabilizationMatrixDescription(format))]"
    }

    /// 一个 (format, maxPhotoDimensions) 候选。Live 支持没有
    /// per-format 属性可查（isLivePhotoCaptureSupported 只在
    /// AVCapturePhotoOutput 上，反映当前会话最终配置），
    /// 只能逐个激活实测。
    struct FormatCandidate {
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
    /// requiredStabilizationMode 非 nil/off（Live 且防抖开）时，
    /// 支持该档的 format 排最前——旧排序只把强防抖作次级条件、
    /// isHighestPhotoQualitySupported 优先，选中的 24MP format
    /// 可能连所选 standard/cinematic 都不支持，preferred 下发后
    /// active 恒 off（Fu 真机「24MP 仍实际关闭」根源之一）。
    static func formatCandidates(
        device: AVCaptureDevice, resolution: PhotoResolution,
        requiredStabilizationMode: AVCaptureVideoStabilizationMode? = nil)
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
            // 所需防抖档支持优先于一切画质标志：不支持所需档的
            // format 再「最高画质」，防抖也恒实际关闭
            if let required = requiredStabilizationMode,
               required != .off {
                let aOK = Self.formatSupportsRequiredStabilization(
                    $0.format, required)
                let bOK = Self.formatSupportsRequiredStabilization(
                    $1.format, required)
                if aOK != bOK { return aOK }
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
    static func applyCandidate(_ candidate: FormatCandidate,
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
    static func applyFormat(to device: AVCaptureDevice,
                                    photoOutput: AVCapturePhotoOutput,
                                    resolution: PhotoResolution,
                                    requiredStabilizationMode:
                                        AVCaptureVideoStabilizationMode? = nil)
        -> CMVideoDimensions? {
        let scored = formatCandidates(
            device: device, resolution: resolution,
            requiredStabilizationMode: requiredStabilizationMode)
        guard let best = scored.first else { return nil }
        guard applyCandidate(best, to: device,
                             photoOutput: photoOutput) else {
            return nil
        }
        let requiredText = requiredStabilizationMode
            .map { "\($0.rawValue)" } ?? "none"
        let supportsRequired = requiredStabilizationMode.map {
            Self.formatSupportsRequiredStabilization(best.format, $0)
        } ?? true
        BootLog.write("applyFormat chosen \(formatJudgeDescription(best.format)) requiredStab=\(requiredText) supportsRequired=\(supportsRequired) candidates=\(scored.count) colorSpace=\(device.activeColorSpace.rawValue) videoHDR=\(device.isVideoHDREnabled) maxPhoto=\(best.dim.width)x\(best.dim.height) device=\(device.deviceType.rawValue) tier=\(resolution.label)")
        return best.dim
    }

    /// 镜头像素上限档：48MP 只给后置主摄（wideAngle）；
    /// 超广角/长焦/前置封顶 24MP 再逐档回退（达不到
    /// 24 自动 12）。偏好档不改，切回主摄恢复 48。
    static func tierCap(for device: AVCaptureDevice)
        -> PhotoResolution {
        device.position == .back
            && device.deviceType == .builtInWideAngleCamera
            ? .mp48 : .mp24
    }

    /// 当前模式下的像素上限：实况开防抖时封顶 24MP。
    /// 系统相机在 48MP（HEIF Max）下本就不提供 Live Photo，
    /// 48MP format 的 photoLive 连接 active 防抖恒 off
    /// （Fu 真机提示「主摄 48MP 格式不支持防抖」），不是
    /// 探针误判。开防抖自动实际切 24MP（偏好档不改），
    /// 关防抖/退实况按偏好恢复 48MP。
    func effectiveTierCap(for device: AVCaptureDevice)
        -> PhotoResolution {
        let cap = Self.tierCap(for: device)
        if queueLiveMode, queueLiveStabilization != .off,
           cap.rawValue > PhotoResolution.mp24.rawValue {
            return .mp24
        }
        return cap
    }

    /// 按当前镜头重申像素档（会话队列、调用方 begin/commit
    /// 内）：偏好档先按镜头上限钳制，达不到逐档回退可达
    /// 最高档，actualPhotoTier 与 maxPhotoDimensions 同步
    /// 更新并记日志。换镜头/退视频/切档/拍照兜底共用，
    /// 杜绝旧版 actualPhotoTier 残留旧镜头档位、maxPhoto
    /// 已被视频 format/回退冲成 12MP 却因「档位没变」
    /// 不重配、切回 1/2/5x 仍卡 12MP。
    @discardableResult
    func applyPhotoTier(device: AVCaptureDevice,
                                reason: String) -> PhotoResolution {
        let cap = effectiveTierCap(for: device)
        let wanted = PhotoResolution(
            rawValue: min(queueResolution.rawValue, cap.rawValue))
            ?? .mp12
        var tiers = [wanted]
        for fallback in [PhotoResolution.mp24, .mp12]
        where fallback.rawValue < wanted.rawValue {
            tiers.append(fallback)
        }
        // Live 且防抖非关时把所需档（4K60 封顶后的
        // effectiveStabilization）传给选 format：支持该档的
        // format 优先，不再选到防抖恒关的同像素 format
        let requiredStab: AVCaptureVideoStabilizationMode? =
            queueLiveMode && effectiveStabilization != .off
            ? effectiveStabilization.mode : nil
        for tier in tiers {
            if let dim = Self.applyFormat(
                to: device, photoOutput: photoOutput,
                resolution: tier,
                requiredStabilizationMode: requiredStab) {
                actualPhotoTier = tier
                DispatchQueue.main.async {
                    if self.displayResolution != tier {
                        self.displayResolution = tier
                    }
                }
                publishFrameState()
                BootLog.write("photoTier reason=\(reason) device=\(device.deviceType.rawValue) pos=\(device.position.rawValue) pref=\(queueResolution.label) cap=\(cap.label) actual=\(tier.label) dim=\(dim.width)x\(dim.height) liveMode=\(queueLiveMode) selectedStab=\(queueLiveStabilization.label) effectiveStab=\(effectiveStabilization.label) requiredStab=\(requiredStab.map { "\($0.rawValue)" } ?? "none") \(Self.formatJudgeDescription(device.activeFormat))")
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
    var photoTierDimMismatch: Bool {
        guard session.outputs.contains(photoOutput) else { return false }
        let dim = photoOutput.maxPhotoDimensions
        let pixels = Double(dim.width) * Double(dim.height)
        guard pixels > 0 else { return true }
        return abs(pixels - actualPhotoTier.targetPixels)
            / actualPhotoTier.targetPixels > 0.2
    }

    // MARK: 照片最终配置（深度交付）

    /// photoLive 连接当前 active 防抖（无连接恒 off，仅日志/
    /// 信息展示；照片档防抖定版关闭）。只认连接 active 本身，
    /// 不以 supported 标志预判——supported=false 时 active
    /// 自然为 off，系统若已生效也如实报，不拿标志盖事实。
    var photoLiveActiveStabilizationMode: AVCaptureVideoStabilizationMode {
        guard session.outputs.contains(photoOutput),
              let conn = photoOutput.connection(with: .video)
        else { return .off }
        return conn.activeVideoStabilizationMode
    }

    /// 光圈深度/抠图交付配置（会话队列、begin/commit 内调用）：
    /// ƒ<16 才开，关时恒关不占资源；支持性逐项查，不支持
    /// 静默降级。语义 matte 只启用 available 的
    /// hair/skin/teeth/glasses（sky 无关不启用），回调并入
    /// portrait 保护补边缘；无 portrait 时不单独成掩膜。
    /// 续批二十从旧 Live 探针抽出保留——删探针不能删深度。
    func configureDepthDelivery() {
        // 系统 Live 第一步与深度交付互斥让位：Live 档恒关，
        // 回照片档按光圈恢复（预览虚化不受影响）
        let wantDepth = apertureValue < 15.9 && !queueLiveMode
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

    /// 拍照提速（会话队列调用，输出已挂会话后才有意义）：
    /// 零快门延迟（环形缓冲取按下瞬间帧）+ 响应式采集
    /// （上一张处理中即可开始下一张采集），两者都不降
    /// 画质（WWDC23 同口径，Deep Fusion 最高质量保留）。
    /// 快速采集优先（连拍自动降 quality->balanced）会
    /// 降画质，明确不开。支持标志随 format/镜头变化，
    /// reconcile 定版时重申，值相同不重复下发。
    func enableResponsiveCapture() {
        guard session.outputs.contains(photoOutput) else { return }
        if photoOutput.isZeroShutterLagSupported,
           !photoOutput.isZeroShutterLagEnabled {
            photoOutput.isZeroShutterLagEnabled = true
        }
        if photoOutput.isResponsiveCaptureSupported,
           !photoOutput.isResponsiveCaptureEnabled {
            photoOutput.isResponsiveCaptureEnabled = true
        }
        BootLog.verbose("responsiveCapture zeroLag=\(photoOutput.isZeroShutterLagSupported)/\(photoOutput.isZeroShutterLagEnabled) responsive=\(photoOutput.isResponsiveCaptureSupported)/\(photoOutput.isResponsiveCaptureEnabled)")
    }

    /// 照片/Live 配置定版（会话队列调用，自带 begin/commit）：
    /// 照片档不拍 Live（Fu 定版）；Live 档是照片管线变体，
    /// 在此最终配置下探针 isLivePhotoCaptureSupported，
    /// 支持才开启系统 Live 并挂麦克风输入，不支持明示
    /// 只拍静图（不降像素档冒充）。Live 档 RAW/深度让位。
    /// 返回 Live 是否已开启（照片档恒 false）。
    @discardableResult
    func reconcilePhotoFeatures(reason: String, notify: Bool,
                                        forceSearch: Bool) -> Bool {
        guard isConfigured, !queueVideoMode, !isReconciling,
              let currentDevice = device,
              session.outputs.contains(photoOutput) else {
            BootLog.write("reconcile skip reason=\(reason) configured=\(isConfigured) video=\(queueVideoMode) photoInSession=\(session.outputs.contains(photoOutput))")
            return false
        }
        isReconciling = true
        defer { isReconciling = false }
        BootLog.write("reconcile begin reason=\(reason) resolution=\(queueResolution.label) actualTier=\(actualPhotoTier.label) raw=\(queueRawEnabled) device=\(currentDevice.deviceType.rawValue) liveMode=\(queueLiveMode) selectedStab=\(queueLiveStabilization.label) effectiveStab=\(effectiveStabilization.label) videoFormat=\(queueVideoFormat.label) liveEnabled=\(photoOutput.isLivePhotoCaptureEnabled) \(Self.formatJudgeDescription(currentDevice.activeFormat))")
        session.beginConfiguration()
        if session.sessionPreset != .photo {
            session.sessionPreset = .photo
        }
        // 改 format/像素前先关 Live：开启状态下重配会翻转
        // 支持性，探针必须在最终配置定版后做（见下方）
        photoOutput.isLivePhotoCaptureEnabled = false
        if queueLiveMode {
            // 系统 Live 只挂麦克风输入（录音系统完成）
            ensureSystemLiveAudioInput()
        } else {
            // 照片档不用麦克风：摘残留音频输入/输出不亮橙点
            if let audioInput {
                session.removeInput(audioInput)
                self.audioInput = nil
            }
            if session.outputs.contains(audioOutput) {
                session.removeOutput(audioOutput)
            }
        }
        if photoOutput.isAppleProRAWSupported {
            // Live 与 ProRAW 互斥：Live 档关，回照片按偏好恢复
            photoOutput.isAppleProRAWEnabled =
                queueRawEnabled && !queueLiveMode
        }
        // 像素档应用：切档/强制刷新/实际档与偏好（按镜头
        // 上限钳制后）不符/maxPhotoDimensions 已被冲掉
        // （视频 format、换镜头回退残留 12MP）任一成立即
        // 重申；全相符才走快速路径不加延迟。旧版只比
        // actualPhotoTier 记忆值，记忆与实际尺寸脱节时
        // 拍照兜底不重配，卡 12MP 自愈不了。
        let cap = effectiveTierCap(for: currentDevice)
        let wantedTier = min(queueResolution.rawValue, cap.rawValue)
        // Live+防抖开但当前 activeFormat 不支持所需档：
        // 即使像素档没变也强制重选 format（已在 24MP 时旧
        // 逻辑不重选，防抖恒实际关闭）。重选时 applyPhotoTier
        // 按所需档优先挑 format；全档无一支持时保留最优
        // format，applyStabilization 再按矩阵降档/明示关闭。
        let stabFormatMismatch = queueLiveMode
            && effectiveStabilization != .off
            && !Self.formatSupportsRequiredStabilization(
                currentDevice.activeFormat,
                effectiveStabilization.mode)
        if stabFormatMismatch {
            BootLog.write("reconcile stabFormatMismatch reason=\(reason) requiredStab=\(effectiveStabilization.mode.rawValue) effectiveStab=\(effectiveStabilization.label) tier=\(actualPhotoTier.label) \(Self.formatJudgeDescription(currentDevice.activeFormat)) -> force reselect format")
        }
        if forceSearch || actualPhotoTier.rawValue != wantedTier
            || photoTierDimMismatch || stabFormatMismatch {
            applyPhotoTier(device: currentDevice,
                           reason: "reconcile:\(reason)")
        }
        photoOutput.maxPhotoQualityPrioritization = .quality
        enableResponsiveCapture()
        configureDepthDelivery()
        applyConnectionSettings()
        // 防抖先定版再探针：Live 预览与 photoLive 片段连接
        // 都按所选等级上档；照片恒关
        applyStabilization(effectiveStabilization,
                           notify: false, quiet: true)
        var liveEnabled = false
        if queueLiveMode {
            if !photoOutput.isLivePhotoCaptureSupported {
                // .quality 质量优先可能翻转支持性：降一档
                // balanced 再探，支持才保留降档，不支持恢复
                photoOutput.maxPhotoQualityPrioritization = .balanced
                if !photoOutput.isLivePhotoCaptureSupported {
                    photoOutput.maxPhotoQualityPrioritization = .quality
                }
            }
            liveEnabled = photoOutput.isLivePhotoCaptureSupported
            photoOutput.isLivePhotoCaptureEnabled = liveEnabled
            BootLog.write("systemLive probe supported=\(liveEnabled) enabled=\(photoOutput.isLivePhotoCaptureEnabled) quality=\(photoOutput.maxPhotoQualityPrioritization.rawValue) tier=\(actualPhotoTier.label) maxPhoto=\(photoOutput.maxPhotoDimensions.width)x\(photoOutput.maxPhotoDimensions.height) mic=\(audioInput != nil) device=\(currentDevice.deviceType.rawValue)")
        }
        session.commitConfiguration()
        // commit 后 Live 已开启状态下再下发一次防抖：事务内
        // quiet 下发发生在 isLivePhotoCaptureEnabled=true 之前，
        // photoLive 连接当时 supported 可能为 false 而被系统
        // 忽略、之后无人重申，active 恒 off。非 quiet 下发
        // 同时记判定日志并排 settled 复核（notify=false，
        // 提示由调用方 setLiveStabilization 等负责）。
        if queueLiveMode {
            applyStabilization(effectiveStabilization,
                               notify: false)
        }
        // format/配置定版可能把 videoZoomFactor 重置回 1：
        // 按当前显示倍率补下发，镜头档位与画面一致
        // （Live 切档后点 .5/2/5 没效果的修复之一）
        let zoomFactor = currentUltraWide
            ? queueDisplayZoom / 0.5 : queueDisplayZoom
        let clampedZoom = min(
            max(zoomFactor, 1.0),
            min(currentDevice.activeFormat.videoMaxZoomFactor, 10))
        if abs(currentDevice.videoZoomFactor - clampedZoom) >= 0.01 {
            do {
                try currentDevice.lockForConfiguration()
                currentDevice.videoZoomFactor = clampedZoom
                currentDevice.unlockForConfiguration()
            } catch {}
            lastZoomApplied = clampedZoom
        }
        DispatchQueue.main.async {
            self.liveStabilizationUnavailable = false
        }
        publishPhotoFeatureState()
        applyExposureBiasToDevice()
        captureConfigVerified = true
        BootLog.write("reconcile end reason=\(reason) liveMode=\(queueLiveMode) liveEnabled=\(liveEnabled) tier=\(actualPhotoTier.label) selectedStab=\(queueLiveStabilization.label) effectiveStab=\(effectiveStabilization.label) photoLiveActive=\(photoLiveActiveStabilizationMode.rawValue) \(Self.formatJudgeDescription(currentDevice.activeFormat)) depth=\(photoOutput.isDepthDataDeliveryEnabled) matte=\(photoOutput.isPortraitEffectsMatteDeliveryEnabled) semantic=\(photoOutput.enabledSemanticSegmentationMatteTypes.count)")
        return liveEnabled
    }

    func publishPhotoFeatureState() {
        // 纯视频 photoOutput 已卸下：不读卸下输出状态，
        // Live 支持恒发布 false（回照片 reconcile 重探）
        let live = session.outputs.contains(photoOutput)
            && photoOutput.isLivePhotoCaptureSupported
        DispatchQueue.main.async {
            self.livePhotoSupported = live
        }
    }

    /// 设备最高可达像素 + RAW/ProRAW 支持情况（会话队列调用，结果发布到主线程）
    func refreshCapabilities(device: AVCaptureDevice) {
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
            self.captureConfigVerified = false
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
                    : "偏好 \(target.label)，当前实际 \(actualTier.label)（实况防抖约束，关防抖恢复）"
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
            self.captureConfigVerified = false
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

    /// 实况防抖已屏蔽：WWDC2017 起系统 Live 片段防抖由
    /// 系统管线自动处理，AVCapturePhotoOutput 连接没有公开
    /// 的手动档位接口（isVideoStabilizationSupported 要求
    /// 输出支持防抖，photo 输出不暴露此能力；真机多轮验证
    /// preferred 下发后 active 恒 off）。任何档位一律强制
    /// off，不再让用户选了没生效；预览连接也不上防抖，
    /// 取景与片段口径一致。
    func setLiveStabilization(_ level: LiveStabilizationLevel) {
        liveStabilization = .off
        BootLog.write("setLiveStabilization shielded requested=\(level.label) forced=off")
        sessionQueue.async {
            self.queueLiveStabilization = .off
            guard self.isConfigured, self.queueLiveMode else { return }
            // 防抖改动可能翻转系统 Live 支持性：reconcile
            // 内先定版防抖再重新探针开启，不假装仍支持。
            // forceSearch=true：已在 24MP 时也要按新所需档
            // 重选 format，旧 false 时 format 不重选、选中
            // format 不支持所选档则防抖恒实际关闭
            self.captureConfigVerified = false
            let liveOK = self.reconcilePhotoFeatures(
                reason: "setLiveStabilization", notify: true,
                forceSearch: true)
            self.applyStabilization(self.effectiveStabilization,
                                    notify: true, confirm: true)
            if !liveOK {
                DispatchQueue.main.async {
                    self.onVideoMessage?("当前防抖档不支持系统 Live，点按只拍照片")
                }
            }
        }
    }

    /// 由 Live 连接 active 防抖模式反查实际档并发布给顶栏图标。
    /// 纯视频/照片模式恒 off；只认系统 Live 片段所在的
    /// photoLive 连接 active，绝不拿偏好/preferred、也不回退
    /// 预览连接 active 冒充成片防抖（旧回退会让图标显示有
    /// 防抖而片段实际关闭）。supported 标志不预判：连接在
    /// 会话内即读 active，真的不支持时 active 自然为 off。
    /// 会话队列调用，返回实际档供 toast 核对。
    @discardableResult
    func publishActualStabilization() -> LiveStabilizationLevel {
        let actual: LiveStabilizationLevel
        if queueLiveMode,
           session.outputs.contains(photoOutput),
           let conn = photoOutput.connection(with: .video) {
            actual = LiveStabilizationLevel(
                mode: conn.activeVideoStabilizationMode)
        } else {
            actual = .off
        }
        DispatchQueue.main.async { self.actualStabilization = actual }
        return actual
    }

    /// 把防抖应用到三条连接（会话队列调用）：
    /// 只有 Live 相机给连接上所选等级；纯视频模式原生
    /// 管线不要防抖、照片模式也不开，三条连接恒 off，
    /// 清掉切模式前可能残留的 preferred 档位。
    /// 目标档先按 activeFormat 支持矩阵降到最高可支持档
    /// （不高于所选）：format 不支持的档下发后 active 恒
    /// off，降档后至少真生效一档，全不支持才实际关闭。
    /// photoLive 连接即使 isVideoStabilizationSupported=false
    /// 也下发 preferred：该标志在 Live 未开启/format 刚切换
    /// 时可能为 false，旧逻辑据此跳过下发且无人重申，防抖
    /// 恒实际关闭；下发后 supported 标志如实记日志判定。
    /// 其余连接仍只在 supported 时下发。
    /// preferred 只在档位不同时才赋值，不打断已生效管线/
    /// Live 预录。actualStabilization 立即按 photoLive
    /// active 发布，0.5 秒后系统 active 定版再复核发布
    /// 一次（quiet=true 时跳过日志与复核，供事务内预下发；
    /// 最终状态由 reconcile commit 后非 quiet 调用发布）。
    /// notify=true 时 settled 后按 active 实际档 toast
    /// （confirm=true 时无降级也确认）。
    /// 不改用户偏好档位，换镜头/格式后重新应用可能恢复。
    func applyStabilization(_ level: LiveStabilizationLevel,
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
        let activeFormat = device?.activeFormat
        // 降档后的真实目标档：三条连接同一 format、同一矩阵，
        // 预览与 photoLive 片段口径一致，不出现取景稳片段抖
        let desiredMode: AVCaptureVideoStabilizationMode =
            queueLiveMode ? level.mode : .off
        let targetMode = Self.downgradedStabilizationMode(
            desired: desiredMode, format: activeFormat)
        for item in existing {
            let supported = item.conn.isVideoStabilizationSupported
            // photoLive 即使 supported=false 也下发（见上）；
            // preview/movie 不支持时跳过，不硬碰连接
            guard item.name == "photoLive" || supported else {
                continue
            }
            if item.conn.preferredVideoStabilizationMode != targetMode {
                item.conn.preferredVideoStabilizationMode = targetMode
            }
        }
        if !quiet {
            publishActualStabilization()
            let liveEnabled = session.outputs.contains(photoOutput)
                && photoOutput.isLivePhotoCaptureEnabled
            let formatText = activeFormat.map {
                Self.formatJudgeDescription($0)
            } ?? "format=nil"
            for item in existing {
                BootLog.write("stabilization conn=\(item.name) supported=\(item.conn.isVideoStabilizationSupported) preferred=\(item.conn.preferredVideoStabilizationMode.rawValue) active=\(item.conn.activeVideoStabilizationMode.rawValue) target=\(targetMode.rawValue) desired=\(desiredMode.rawValue) selected=\(queueLiveStabilization.label) applied=\(level.label) liveMode=\(queueLiveMode) videoMode=\(queueVideoMode) liveEnabled=\(liveEnabled) tier=\(actualPhotoTier.label) videoFormat=\(queueVideoFormat.label) \(formatText)")
            }
        }
        guard !quiet else { return }
        // 等系统把 active 档位定下来再复核发布，避免图标停在
        // 切换前的旧 active；期间又有新下发则旧复核作废，
        // 只认最新一次（代次守卫），不发布旧结果/重复提示
        stabilizationApplyGeneration += 1
        let generation = stabilizationApplyGeneration
        let selectedSnapshot = queueLiveStabilization
        func settledCheck(attempt: Int) {
            guard generation == stabilizationApplyGeneration else {
                return
            }
            let actual = publishActualStabilization()
            // active 定版可能慢于 0.5 秒：目标档非 off 却读到
            // off 时重下发 preferred（photoLive 即使
            // supported=false 也下发，目标按当前 format 矩阵
            // 降档、含 4K60 封顶后的 effective 档，不再拿
            // 未封顶的 selected 直下）并在 0.8 秒后复核一次，
            // 仍 off 才判定未生效，避免误报实际关闭。目标档
            // 本就是 off（format 全不支持）时不重试，直接按
            // 实际关闭明示镜头/像素档。
            let retryTarget = Self.downgradedStabilizationMode(
                desired: queueLiveMode
                    ? effectiveStabilization.mode : .off,
                format: device?.activeFormat)
            if attempt == 0, actual == .off,
               selectedSnapshot != .off, queueLiveMode,
               retryTarget != .off,
               session.outputs.contains(photoOutput),
               let conn = photoOutput.connection(with: .video) {
                conn.preferredVideoStabilizationMode = retryTarget
                BootLog.write("stabilization settled retry preferred=\(retryTarget.rawValue) supported=\(conn.isVideoStabilizationSupported) active=\(conn.activeVideoStabilizationMode.rawValue) selected=\(selectedSnapshot.label) effective=\(effectiveStabilization.label) liveEnabled=\(photoOutput.isLivePhotoCaptureEnabled) tier=\(actualPhotoTier.label)")
                sessionQueue.asyncAfter(deadline: .now() + 0.8) {
                    settledCheck(attempt: 1)
                }
                return
            }
            let liveEnabled = session.outputs.contains(photoOutput)
                && photoOutput.isLivePhotoCaptureEnabled
            let formatText = device.map {
                Self.formatJudgeDescription($0.activeFormat)
            } ?? "format=nil"
            // 复核时按当前会话输出重建连接清单，卸下的输出
            // 不触碰（与下发时同一口径）
            let currentNamed: [(name: String,
                                conn: AVCaptureConnection?)] = [
                ("preview", session.outputs.contains(videoOutput)
                    ? videoOutput.connection(with: .video) : nil),
                ("photoLive", session.outputs.contains(photoOutput)
                    ? photoOutput.connection(with: .video) : nil),
                ("movie", session.outputs.contains(movieOutput)
                    ? movieOutput.connection(with: .video) : nil),
            ]
            let connText = currentNamed.compactMap { item in
                item.conn.map {
                    "\(item.name)[supported=\($0.isVideoStabilizationSupported) preferred=\($0.preferredVideoStabilizationMode.rawValue) active=\($0.activeVideoStabilizationMode.rawValue)]"
                }
            }.joined(separator: " ")
            BootLog.write("stabilization settled attempt=\(attempt) previewActive=\(session.outputs.contains(videoOutput) ? videoOutput.connection(with: .video)?.activeVideoStabilizationMode.rawValue ?? -1 : -1) photoLiveActive=\(session.outputs.contains(photoOutput) ? photoOutput.connection(with: .video)?.activeVideoStabilizationMode.rawValue ?? -1 : -1) actual=\(actual.label) selected=\(selectedSnapshot.label) effective=\(effectiveStabilization.label) target=\(retryTarget.rawValue) liveMode=\(queueLiveMode) liveEnabled=\(liveEnabled) tier=\(actualPhotoTier.label) videoFormat=\(queueVideoFormat.label) \(connText) \(formatText)")
            guard notify else { return }
            let selected = selectedSnapshot
            let liveModeSnapshot = queueLiveMode
            let capped4K60 = liveModeSnapshot
                && queueVideoFormat == .uhd60
                && selected.rawValue > LiveStabilizationLevel.level2.rawValue
            let lensName: String
            switch device?.deviceType {
            case .builtInUltraWideCamera: lensName = "超广角"
            case .builtInTelephotoCamera: lensName = "长焦"
            default: lensName = "主摄"
            }
            let tierLabel = actualPhotoTier.label
            // 偏好 48MP 但实况防抖实际切了 24MP：明示自动切档，
            // 不让用户以为还在 48MP 拍
            let autoDowngraded48 = liveModeSnapshot
                && queueResolution == .mp48
                && actualPhotoTier == .mp24
            DispatchQueue.main.async {
                if autoDowngraded48, actual != .off,
                   actual.rawValue >= selected.rawValue {
                    self.onStabilizationMessage?(
                        "48MP 不支持实况防抖，已自动切 24MP · 防抖\(actual.label)")
                } else if liveModeSnapshot,
                          actual.rawValue < selected.rawValue {
                    // 实际关闭优先于 4K60 封顶话术：全不支持时
                    // 明示镜头/像素档，不拿封顶二级冒充生效
                    self.onStabilizationMessage?(
                        actual == .off
                        ? "\(lensName) \(tierLabel) 格式不支持防抖（实际关闭）"
                        : capped4K60
                            ? "4K60 防抖最高二级，已按\(actual.label)生效"
                            : "\(lensName) \(tierLabel) 防抖最高\(actual.label)，已按\(actual.label)生效")
                } else if confirm, liveModeSnapshot {
                    self.onStabilizationMessage?(
                        level == .off ? "防抖已关闭" : "防抖\(actual.label)")
                }
            }
        }
        sessionQueue.asyncAfter(deadline: .now() + 0.5) {
            settledCheck(attempt: 0)
        }
    }

    static func device(type: AVCaptureDevice.DeviceType,
                               position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [type], mediaType: .video,
                                         position: position).devices.first
    }

    static func bestDevice(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera]
            : [.builtInWideAngleCamera]
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: types, mediaType: .video, position: position)
        return discovery.devices.first { $0.deviceType == .builtInWideAngleCamera }
            ?? discovery.devices.first
    }

    func updateMaxPhotoText() {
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
    func replaceInput(with newDevice: AVCaptureDevice,
                              position newPosition: AVCaptureDevice.Position) -> Bool {
        guard let newInput = try? AVCaptureDeviceInput(device: newDevice) else { return false }
        // 换镜头：旧 AE/AF 锁定与照片配置定版失效，新镜头重探
        captureConfigVerified = false
        if queueAeAfLocked {
            queueAeAfLocked = false
            DispatchQueue.main.async { self.aeAfLocked = false }
        }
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
        // 换镜头改 format 前先关系统 Live，commit 后
        // reconcile 在新镜头最终配置下重新探针开启
        if session.outputs.contains(photoOutput) {
            photoOutput.isLivePhotoCaptureEnabled = false
        }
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
        // 乐观更新（主线程当帧）：顶栏/变焦胶囊先跟
        // 翻转手势走，不等会话重配完才异步回写；
        // 失败回滚到翻转前状态
        let prevPosition = position
        let prevUltraWide = isUltraWideActive
        let prevZoom = zoom
        let prevDisplayResolution = displayResolution
        let optimisticPosition: AVCaptureDevice.Position =
            prevPosition == .back ? .front : .back
        if Thread.isMainThread {
            position = optimisticPosition
            isUltraWideActive = false
            isMacroActive = false
            pendingZoomPublish?.cancel(); pendingZoomPublish = nil
            lastZoomPublishAt = Date().timeIntervalSince1970
            zoom = 1.0
            displayResolution = PhotoResolution(
                rawValue: min(resolution.rawValue,
                              optimisticPosition == .front
                                ? PhotoResolution.mp24.rawValue
                                : PhotoResolution.mp48.rawValue))
                ?? resolution
        }
        sessionQueue.async {
            defer { self.isSwitchingLens = false }
            let newPosition: AVCaptureDevice.Position = self.currentPosition == .back ? .front : .back
            guard let newDevice = Self.bestDevice(position: newPosition),
                  self.replaceInput(with: newDevice, position: newPosition) else {
                DispatchQueue.main.async {
                    self.position = prevPosition
                    self.isUltraWideActive = prevUltraWide
                    self.zoom = prevZoom
                    self.displayResolution = prevDisplayResolution
                }
                return
            }
            self.currentUltraWide = false
            self.macroActive = false
            self.macroSuppressed = false
            self.macroNearSamples = 0
            self.macroFarSamples = 0
            self.lastZoomApplied = 0
            DispatchQueue.main.async {
                self.position = newPosition
                self.isUltraWideActive = false
                self.isMacroActive = false
                self.zoom = 1.0
            }
            if newPosition == .front {
                self.setZoom(self.frontWide ? 1.0 : 1.31)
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
            // 合并判据认设备实际系数，不只认记账值：切模式/
            // 换 format 会把 videoZoomFactor 重置回 1，记账仍
            // 停在旧档时点同档会被吞掉、镜头切换没效果
            if abs(target - self.lastZoomApplied) < 0.01,
               abs(target - device.videoZoomFactor) < 0.01 { return }
            self.lastZoomApplied = target
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = target
                device.unlockForConfiguration()
            } catch {}
            let display = self.currentUltraWide ? target * 0.5 : target
            self.queueDisplayZoom = display
            self.publishZoom(display)
        }
    }

    /// 合并发布显示倍率（见 lastZoomPublishAt）：距上次
    /// 发布满 1/30 秒立即发，否则只留最新值尾随补发；
    /// 同值不重复发布。任意线程可调，状态只在主线程动。
    func publishZoom(_ display: CGFloat) {
        DispatchQueue.main.async {
            let now = Date().timeIntervalSince1970
            let wait = 1.0 / 30 - (now - self.lastZoomPublishAt)
            if wait <= 0 {
                self.pendingZoomPublish?.cancel()
                self.pendingZoomPublish = nil
                self.lastZoomPublishAt = now
                if self.zoom != display { self.zoom = display }
            } else {
                self.pendingZoomPublish?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingZoomPublish = nil
                    self.lastZoomPublishAt = Date().timeIntervalSince1970
                    if self.zoom != display { self.zoom = display }
                }
                self.pendingZoomPublish = work
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + wait, execute: work)
            }
        }
    }


    // MARK: 自动微距（官方同原理：近摄切超广角裁切）

    /// 微距判定（会话队列，帧回调 0.2 秒采样派发）：
    /// lensPosition 0=最近对焦限位、1=无限远。主摄在
    /// 1× 附近持续顶到最近限位（<=0.05 连续 3 次约
    /// 0.6 秒）说明主体近于主摄最近对焦距离，切超广角
    /// 微距；微距中 lensPosition 持续 >=0.6（主体远离
    /// 约 5 次 1 秒）切回主摄。迟滞+宽限防来回跳。
    /// 录制中/AEAF 锁定/纯视频/前置不自动切换；手动
    /// 关闭后抑制到主体远离（lensPosition>=0.35）解除。
    func checkMacro(lensPosition: Float,
                    deviceType: AVCaptureDevice.DeviceType) {
        guard isConfigured, queueHasUltraWide,
              currentPosition == .back, !isSwitchingLens,
              !movieOutput.isRecording, !queueAeAfLocked
        else { return }
        // 关：永不切入，生效中立即切回（Fu 2026-12-31）
        if queueMacroMode == .off {
            macroNearSamples = 0
            if macroActive { exitMacro(suppress: false) }
            return
        }
        // 纯视频不保留微距（录制管线不换镜头）；Live/照片可。
        if queueVideoMode, !queueLiveMode {
            if macroActive { exitMacro(suppress: false) }
            return
        }
        // 自动：以下近切入/远切回判定
        if macroActive {
            guard deviceType == .builtInUltraWideCamera,
                  Date().timeIntervalSince1970 - macroEngagedAt > 1.5
            else { return }
            if lensPosition >= 0.6 {
                macroFarSamples += 1
                if macroFarSamples >= 5 { exitMacro(suppress: false) }
            } else {
                macroFarSamples = 0
            }
            return
        }
        if macroSuppressed {
            if lensPosition >= 0.35 { macroSuppressed = false }
            macroNearSamples = 0
            return
        }
        guard deviceType == .builtInWideAngleCamera,
              !currentUltraWide,
              queueDisplayZoom >= 0.8, queueDisplayZoom <= 1.6
        else { macroNearSamples = 0; return }
        if lensPosition <= 0.05 {
            macroNearSamples += 1
            if macroNearSamples >= 3 { engageMacro() }
        } else {
            macroNearSamples = 0
        }
    }

    /// 切入微距（会话队列）：换超广角输入，变焦系数设为
    /// 显示倍率/0.5 使构图与切入前一致（1× 时系数 2）；
    /// isUltraWideActive 保持 false，变焦胶囊仍停在 1×，
    /// 只亮花朵徽标，与官方表现一致。
    func engageMacro() {
        guard queueMacroMode != .off, !macroActive,
              !isSwitchingLens, currentPosition == .back,
              queueHasUltraWide, !movieOutput.isRecording,
              !(queueVideoMode && !queueLiveMode),
              Date().timeIntervalSince1970
                >= macroNextEngageAttempt,
              let uw = Self.device(type: .builtInUltraWideCamera,
                                   position: .back)
        else { return }
        isSwitchingLens = true
        defer { isSwitchingLens = false }
        // 显示倍率钳进微距可用区（自动切入本就在
        // 0.8–1.6×，此钳制仅作兜底）。
        let display = queueDisplayZoom < 0.8
            ? 1.0 : min(queueDisplayZoom, 2.0)
        // 已在普通超广角（.5 档）时不换输入，只转微距态
        if !currentUltraWide {
            guard replaceInput(with: uw, position: .back) else {
                macroNearSamples = 0
                macroNextEngageAttempt =
                    Date().timeIntervalSince1970 + 1.0
                return
            }
        }
        currentUltraWide = true
        macroActive = true
        macroNearSamples = 0
        macroFarSamples = 0
        macroEngagedAt = Date().timeIntervalSince1970
        applyMacroZoomFactor(display: display)
        configureContinuousFocus(uw)
        let tier = PhotoResolution(
            rawValue: min(queueResolution.rawValue,
                          PhotoResolution.mp24.rawValue))
            ?? queueResolution
        DispatchQueue.main.async {
            self.isMacroActive = true
            self.isUltraWideActive = false
            self.displayResolution = tier
        }
        BootLog.write("macro engaged mode=\(queueMacroMode.rawValue) display=\(display)")
    }

    /// 退出微距（会话队列）：换回主摄，显示倍率不变；
    /// suppress=true 为手动关闭，主体远离前不再自动切入。
    func exitMacro(suppress: Bool) {
        guard macroActive, !isSwitchingLens else { return }
        isSwitchingLens = true
        defer { isSwitchingLens = false }
        let display = queueDisplayZoom
        guard let wide = Self.bestDevice(position: .back),
              replaceInput(with: wide, position: .back) else {
            macroFarSamples = 0
            return
        }
        currentUltraWide = false
        macroActive = false
        macroSuppressed = suppress
        macroNearSamples = 0
        macroFarSamples = 0
        applyMacroZoomFactor(display: display)
        configureContinuousFocus(wide)
        DispatchQueue.main.async {
            self.isMacroActive = false
            self.displayResolution = self.resolution
        }
        BootLog.write("macro exited suppress=\(suppress) display=\(display)")
    }

    /// 微距切入/退出后按显示倍率设物理变焦系数（会话队列）：
    /// 超广角系数=显示/0.5，主摄系数=显示；同步记账防
    /// setZoom 的 0.01 合并把后续同值请求吞掉。
    func applyMacroZoomFactor(display: CGFloat) {
        guard let device else { return }
        let factor = currentUltraWide ? display / 0.5 : display
        let clamped = min(max(factor, 1.0),
                          min(device.activeFormat.videoMaxZoomFactor, 10))
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
        } catch {}
        lastZoomApplied = clamped
        queueDisplayZoom = currentUltraWide ? clamped * 0.5 : clamped
        publishZoom(queueDisplayZoom)
    }

    /// 顶栏微距弹窗两档（Fu 2026-12-31 定版）：自动=
    /// 靠近切入远离切回；关=生效中立即切回且永不自动
    /// 触发。持久化记住，同步写旧布尔键兼容旧包。
    /// 返回设置后的模式供 UI 提示。
    @discardableResult
    func setMacroMode(_ mode: MacroMode) -> MacroMode {
        // 点已选档不重复下发
        guard macroMode != mode else { return mode }
        macroMode = mode
        UserDefaults.standard.set(mode.rawValue,
                                  forKey: "macroMode")
        UserDefaults.standard.set(mode != .off,
                                  forKey: "macroAutoEnabled")
        sessionQueue.async {
            self.queueMacroMode = mode
            self.macroNearSamples = 0
            self.macroFarSamples = 0
            self.macroSuppressed = false
            self.macroNextEngageAttempt = 0
            switch mode {
            case .auto:
                // 生效中保持，之后按距离自动切回/切入
                break
            case .off:
                if self.macroActive {
                    self.exitMacro(suppress: false)
                }
            }
        }
        BootLog.write("macro mode=\(mode.rawValue)")
        return mode
    }

    /// 按显示倍率变焦（变焦胶囊 .5/1×/2/5 与捏合共用，原生手感）：
    /// <.8 切超广角镜头，>=.8 切回主摄再变焦；无超广角时最低 1×。
    /// 镜头切换中丢弃重复请求，防捏合反复重配卡顿/闪退。
    func setDisplayZoom(_ target: CGFloat,
                        optimisticZoom: Bool = true) {
        guard state == .running else { return }
        let clampedTarget = min(max(target, hasUltraWide && position == .back ? 0.5 : 1.0), 10)
        // 微距中手动变焦衔接：捏合（optimisticZoom=false）
        // 在 0.8–2× 内留在超广角上裁切变焦不退出微距；
        // 其余点按档位/捏合超出则退出微距并抑制自动
        // 切入，.5 档直接转普通超广角不换镜头。
        if isMacroActive {
            if clampedTarget >= 0.8, clampedTarget <= 2,
               !optimisticZoom {
                if optimisticZoom {
                    pendingZoomPublish?.cancel()
                    pendingZoomPublish = nil
                    lastZoomPublishAt =
                        Date().timeIntervalSince1970
                    zoom = clampedTarget
                }
                setZoom(clampedTarget / 0.5)
                return
            }
            if clampedTarget < 0.8 {
                isMacroActive = false
                isUltraWideActive = true
                pendingZoomPublish?.cancel(); pendingZoomPublish = nil
                lastZoomPublishAt = Date().timeIntervalSince1970
                zoom = clampedTarget
                sessionQueue.async {
                    self.macroActive = false
                    self.macroSuppressed = true
                }
                setZoom(clampedTarget / 0.5)
                return
            }
            isMacroActive = false
            pendingZoomPublish?.cancel(); pendingZoomPublish = nil
            lastZoomPublishAt = Date().timeIntervalSince1970
            zoom = clampedTarget
            displayResolution = resolution
            sessionQueue.async {
                self.exitMacro(suppress: true)
                // exitMacro 按旧显示倍率恢复系数，随后补设目标
                self.setZoom(clampedTarget)
            }
            return
        }
        let wantUltraWide = clampedTarget < 0.8 && position == .back && hasUltraWide
        let wasUltraWide = isUltraWideActive
        // 录制中禁换物理镜头（样本尺寸突变会让 writer/
        // movie 管线异常）；同镜头 1/2/5x 变焦照常
        if isRecording, wantUltraWide != wasUltraWide {
            BootLog.write("setDisplayZoom lens switch blocked while recording target=\(clampedTarget)")
            return
        }
        if wantUltraWide != wasUltraWide, isSwitchingLens { return }
        // 乐观更新（主线程当帧）：顶栏像素档/镜头态/倍率
        // 先跟手势走，不等会话队列 replaceInput 重配完
        // 才异步回写（旧版顶栏慢半拍根源）；实际档随后
        // 由 applyPhotoTier 校正，换镜头失败回滚。
        // 离散切档绕过 publishZoom 的 30Hz 合并节流。
        let prevDisplayResolution = displayResolution
        let prevZoom = zoom
        let optimisticTier = PhotoResolution(
            rawValue: min(resolution.rawValue,
                          wantUltraWide ? PhotoResolution.mp24.rawValue
                                        : PhotoResolution.mp48.rawValue))
            ?? resolution
        if Thread.isMainThread {
            if isUltraWideActive != wantUltraWide {
                isUltraWideActive = wantUltraWide
            }
            if displayResolution != optimisticTier {
                displayResolution = optimisticTier
            }
            // 捏合连续变焦（optimisticZoom=false）仍走
            // 30Hz 合并发布防整页高频重算；离散切档当帧发
            if optimisticZoom {
                pendingZoomPublish?.cancel(); pendingZoomPublish = nil
                lastZoomPublishAt = Date().timeIntervalSince1970
                if zoom != clampedTarget { zoom = clampedTarget }
            }
        }
        if wantUltraWide == wasUltraWide {
            // 同镜头 1/2/5x 不换输入，但像素档可能已被
            // 视频 format/上一镜头回退冲成 12MP：先在会话
            // 队列核对尺寸、脱节即重申（FIFO 在 setZoom
            // 的异步块之前），相符零开销不重配
            sessionQueue.async {
                guard !self.queueVideoMode, self.isConfigured,
                      let device = self.device,
                      self.session.outputs.contains(self.photoOutput)
                else { return }
                let cap = self.effectiveTierCap(for: device)
                let wanted = min(self.queueResolution.rawValue,
                                 cap.rawValue)
                if self.actualPhotoTier.rawValue != wanted
                    || self.photoTierDimMismatch {
                    self.session.beginConfiguration()
                    self.applyPhotoTier(
                        device: device, reason: "setDisplayZoom")
                    self.session.commitConfiguration()
                    // format 已重选：防抖目标档按新 format 矩阵
                    // 重申，避免 preferred 停在旧 format 的
                    // 降档值上（新 format 支持强档也不升级）
                    if self.queueLiveMode {
                        self.applyStabilization(
                            self.effectiveStabilization,
                            notify: false)
                    }
                    self.updateMaxPhotoText()
                }
            }
            setZoom(wasUltraWide ? clampedTarget / 0.5 : clampedTarget)
            return
        }
        isSwitchingLens = true
        BootLog.verbose("setDisplayZoom \(clampedTarget) ultraWide=\(wantUltraWide)")
        sessionQueue.async {
            defer { self.isSwitchingLens = false }
            let newDevice = wantUltraWide
                ? Self.device(type: .builtInUltraWideCamera, position: .back)
                : Self.bestDevice(position: .back)
            guard let newDevice,
                  self.replaceInput(with: newDevice, position: .back) else {
                // 换镜头失败：回滚乐观发布的顶栏/倍率状态
                DispatchQueue.main.async {
                    self.isUltraWideActive = wasUltraWide
                    self.displayResolution = prevDisplayResolution
                    self.zoom = prevZoom
                }
                return
            }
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
            self.publishZoom(display)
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
    func publishExposureBias(_ value: Float) {
        DispatchQueue.main.async {
            if abs(self.exposureBias - value) >= 0.005 {
                self.exposureBias = value
            }
        }
    }

    func applyExposureBiasToDevice(force: Bool = false) {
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
            // 同值不重复发布：曝光拖动每步都走到这里，
            // 范围没变也发布会让整个拍摄页跟手重算
            if self.exposureBiasLimits != lower...upper {
                self.exposureBiasLimits = lower...upper
            }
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
            BootLog.verbose("exposureBias user=\(clamped) device=\(deviceBias) oily=\(queueOilyPreset) video=\(queueVideoMode)")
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
    func applyManualExposure() {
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
    func configureContinuousFocus(_ device: AVCaptureDevice) {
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
    @objc func subjectAreaDidChange(_ note: Notification) {
        sessionQueue.async {
            guard let device = self.device,
                  !self.queueAeAfLocked,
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
    /// 再次点按对焦先把用户拖小太阳调的曝光补偿恢复原始
    /// （归零，油润预设自身的 -0.08EV 设备偏移不受影响），
    /// 再按新点重新测光——不带着上一处的手动曝光拍新主体。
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
            // 再次对焦曝光恢复原始：先归零用户曝光补偿并下发
            // （含发布值归零，小太阳回到中位），再换点测光；
            // 本来就是 0 时不重复锁设备，点按不添卡顿。
            if abs(self.queueExposureBias) > 0.001 {
                BootLog.write("focus tap resets exposureBias \(self.queueExposureBias) -> 0")
                self.queueExposureBias = 0
                self.applyExposureBiasToDevice(force: true)
            }
            guard let device = self.device else { return }
            if self.queueAeAfLocked {
                self.queueAeAfLocked = false
                DispatchQueue.main.async { self.aeAfLocked = false }
                BootLog.write("aeAf unlock by tap")
            }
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

    /// AE/AF 长按锁定（续批四十九）：对焦/曝光定格在长按点，
    /// 取消 4 秒恢复连续与场景变化自动恢复；点按/切模式解锁。
    /// 模式不支持 .locked 时退单次 autoFocus/autoExpose 定格，
    /// 不硬设抛异常。手动 ISO/快门时只锁对焦不动曝光。
    func lockAEAF(at point: CGPoint) {
        let clamped = CGPoint(x: min(max(point.x, 0), 1),
                              y: min(max(point.y, 0), 1))
        var px = clamped.x
        if position == .front && mirrorFront { px = 1 - px }
        let devicePoint = CGPoint(x: clamped.y, y: 1 - px)
        sessionQueue.async {
            guard let device = self.device else { return }
            self.lastFocusPoint = clamped
            self.focusRestoreToken += 1   // 取消待恢复连续
            self.queueAeAfLocked = true
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                }
                if device.isFocusModeSupported(.locked) {
                    device.focusMode = .locked
                } else if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
                if self.queueManualISO == nil,
                   self.queueManualShutterSeconds == nil {
                    if device.isExposurePointOfInterestSupported {
                        device.exposurePointOfInterest = devicePoint
                    }
                    if device.isExposureModeSupported(.locked) {
                        device.exposureMode = .locked
                    } else if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    }
                }
                device.unlockForConfiguration()
            } catch {}
            DispatchQueue.main.async { self.aeAfLocked = true }
            BootLog.write("aeAf locked at \(clamped)")
        }
    }

    /// 解锁 AE/AF 并恢复连续对焦/测光（切模式/点按新点前）。
    func unlockAEAF() {
        sessionQueue.async {
            guard self.queueAeAfLocked else { return }
            self.queueAeAfLocked = false
            self.focusRestoreToken += 1
            if let device = self.device {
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
            DispatchQueue.main.async { self.aeAfLocked = false }
            BootLog.write("aeAf unlocked")
        }
    }

    /// 切模式清预览缓冲（续批四十九）：旧模式最后一帧/快照/
    /// 景深掩膜不残留到新模式首帧，防切回拍照黑屏/旧画面闪现。
    /// frameLock 保护，可任意线程调用。
    func clearPreviewBuffer() {
        frameLock.lock()
        lastFrame = nil
        cachedSnapshot = nil
        frameLock.unlock()
        FilmProcessor.shared.clearPreviewMask()
    }

    // MARK: 拍照

    /// wantLive=true 仅 Live 档点按：系统一次拍静图+带
    /// 声音片段；照片档 wantLive=false 只拍静图
    func capturePhoto(wantLive: Bool = false) {
        if isCapturing {
            // 处理中按下：排队一张（连按只留最后一次意图），
            // 不再静默吞掉；释放快门时自动执行
            queuedCaptureWantLive = wantLive
            return
        }
        guard !isSwitchingResolution, !isVideoMode else { return }
        guard !wantLive || isLiveMode else { return }
        if isInterrupted {
            errorMessage = "相机被系统打断，恢复后即可拍摄"
            return
        }
        guard thermalCaptureGate() else { return }
        capturePressAt = CFAbsoluteTimeGetCurrent()
        isCapturing = true
        // 系统 Live 在飞锁：复用合成锁挡模式切换，movie
        // 回调/完成/超时/失败各路径统一解锁（见下方）
        if wantLive { isLiveSynthesizing = true }
        let wantRaw = rawEnabled && rawSupported && !isLiveMode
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
                    self.releaseShutterAndRunQueued()
                    self.errorMessage = "相机尚未就绪，请稍后再试"
                }
                return
            }
            if let captureAngle { self.queueCaptureRotationAngle = captureAngle }
            self.pendingFreshCaptureAngle = captureAngle
            // 拍照前兜底重配一次：最终配置探针 Live，已满足
            // 走快速路径不加延迟；被其他路径（换镜头/视频模式/
            // 防抖）冲掉时在此搜回真支持配置，不假装支持。
            // 续批四十九：配置已定版时连拍不重配会话
            // （旧版每张 begin/commit+探针，高频点按卡顿面）；
            // 未定版（切档/换镜头/切模式后首张）才 reconcile
            let liveReady = self.captureConfigVerified
                ? wantLive
                    && self.photoOutput.isLivePhotoCaptureSupported
                    && self.photoOutput.isLivePhotoCaptureEnabled
                : self.reconcilePhotoFeatures(
                    reason: "capturePhoto", notify: false,
                    forceSearch: false)
            self.applyConnectionSettings()   // 照片/Live 连接方向=拍摄瞬间设备方向
            // 拍摄前只发布 active 实际档，不再改 preferred：
            // reconcile 已在开 Live 前定版，临拍改 preferred
            // 会打断 Live 预录/翻转 Live 支持
            if wantLive { self.publishActualStabilization() }
            BootLog.verbose("capture stabilization live=\(liveReady) photoLiveActive=\(self.photoLiveActiveStabilizationMode.rawValue) previewActive=\(self.videoOutput.connection(with: .video)?.activeVideoStabilizationMode.rawValue ?? -1)")
            // 原生/油润/胶片采集口径明示：三者恒 .quality
            // 最高融合不降档（降档曾致油润画质差一截）；
            // 区别只在油润设备曝光 -0.3EV（见
            // applyExposureBiasToDevice）与后处理去锐化
            // （FilmProcessor originalMode&&!sharpening）。
            BootLog.verbose("capture preset=\(self.queueOilyPreset ? "oily" : self.queueOriginalMode ? "native" : "film") tier=\(self.actualPhotoTier.label) pref=\(self.queueResolution.label) maxPhoto=\(self.photoOutput.maxPhotoDimensions.width)x\(self.photoOutput.maxPhotoDimensions.height) device=\(self.device?.deviceType.rawValue ?? "nil") zoom=\(self.queueDisplayZoom)")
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
            BootLog.verbose("photoQualityPrioritization=\(settings.photoQualityPrioritization.rawValue) (always max)")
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
            BootLog.verbose("capture live want=\(wantLive) supported=\(self.photoOutput.isLivePhotoCaptureSupported) enabled=\(self.photoOutput.isLivePhotoCaptureEnabled) expecting=\(self.expectingLive) flashBlocksLive=\(flashBlocksLive)")
            if wantLive && !self.expectingLive {
                DispatchQueue.main.async {
                    self.onVideoMessage?(flashBlocksLive
                        ? "闪光灯开启，Live 暂停，已拍静态图"
                        : "当前配置不支持 Live，已拍静态图")
                }
            }
            // 光圈景深：ƒ<16 且输出层已开交付时 settings 同步开；
            // 不嵌入深度数据（只取来虚化，不进文件）
            let wantDepth = self.apertureValue < 15.9 && !self.queueLiveMode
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
            BootLog.verbose("capture aperture=\(self.apertureValue) depth=\(settings.isDepthDataDeliveryEnabled) matte=\(settings.isPortraitEffectsMatteDeliveryEnabled) semantic=\(settings.enabledSemanticSegmentationMatteTypes.count)")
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
                        self.releaseShutterAndRunQueued()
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

    /// 释放快门并执行排队的那一按（主线程调用）。
    /// 排队期间切了模式/视频时 capturePhoto 自身守卫会挡下。
    private func releaseShutterAndRunQueued() {
        isCapturing = false
        isLiveSynthesizing = false
        if let wantLive = queuedCaptureWantLive {
            queuedCaptureWantLive = nil
            capturePhoto(wantLive: wantLive)
        }
    }

    func finishIfReady() {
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
        BootLog.write("captureTiming pressToStill ms=\(Int((CFAbsoluteTimeGetCurrent() - capturePressAt) * 1000)) tier=\(actualPhotoTier.label) live=\(capture.liveURL != nil) raw=\(capture.isRAW)")
        DispatchQueue.main.async {
            self.releaseShutterAndRunQueued()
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
        let captureStart = Date().timeIntervalSince1970
        // 管线状态整包快照（P0）：帧队列只读快照，不逐
        // 字段跨线程读会话队列写的 queue* 副本
        let snap = frameStateSnapshot
        // ISO 每秒采样（续批五十）：currentISO 供预览降级
        // 与油润暗光提示；变化 <5% 不发布防 UI 抖动
        let sampleTime = CMSampleBufferGetPresentationTimeStamp(
            sampleBuffer).seconds
        // 自动微距采样：0.2 秒读一次 lensPosition 派发会话
        // 队列判定（不在帧队列读 queue* 状态）；纯视频帧
        // 回调提前返回前也要采，微距退出靠它触发
        if sampleTime - lastMacroSampleTime >= 0.2
            || sampleTime < lastMacroSampleTime {
            lastMacroSampleTime = sampleTime
            if let device {
                let lensPosition = device.lensPosition
                let deviceType = device.deviceType
                sessionQueue.async {
                    self.checkMacro(lensPosition: lensPosition,
                                    deviceType: deviceType)
                }
            }
        }
        if sampleTime - lastISOSampleTime >= 1
            || sampleTime < lastISOSampleTime {
            lastISOSampleTime = sampleTime
            let iso = device?.iso ?? 0
            if iso > 0 {
                let threshold: Float = snap.photoTierRaw >= 48
                    ? LumenConstants.oilyDarkISO48
                    : LumenConstants.oilyDarkISO24
                let hint = snap.oilyPreset && !snap.videoMode
                    && snap.photoTierRaw >= 24
                    && iso >= (lastOilyDarkHint
                               ? threshold * 0.8 : threshold)
                // currentISO 的 UI 用途只有预览降级阈值
                // （>=1600）与暗光提示文案：只在跨阈值或
                // 提示翻转时发布精确值，旧版 ISO 变化 >5%
                // 每秒发布、整个拍摄页每秒重算（流畅专项）
                let degrade = LumenConstants.previewDegradeISO
                let isoChanged = lastPublishedISO == 0
                    || (iso >= degrade)
                        != (lastPublishedISO >= degrade)
                if isoChanged || hint != lastOilyDarkHint {
                    lastPublishedISO = iso
                    lastOilyDarkHint = hint
                    DispatchQueue.main.async {
                        if isoChanged || hint {
                            self.currentISO = iso
                        }
                        if self.oilyDarkHint != hint {
                            self.oilyDarkHint = hint
                            if hint {
                                BootLog.write("oily dark hint iso=\(Int(iso)) tier=\(snap.photoTierRaw)MP")
                            }
                        }
                    }
                }
            }
        }
        // 视频模式原生管线：预览走 AVCaptureVideoPreviewLayer
        // 直连会话，帧回调不做任何处理（不建 CIImage），
        // 帧率由 device 帧时长决定与录制档位天然一致。
        if snap.videoMode, !snap.liveMode { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // 输入色彩空间按管线状态判定，不逐帧拷贝附件字典
        // （逐帧 CVBufferCopyAttachments 是纯浪费）：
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
        // 预览回调节流跟随档位：视频按所选 fps（30/60
        // 分别约 33/16ms，阈值留 10% 抖动余量不误杀源
        // 帧），照片/Live 60fps。device 帧时长已在
        // applyVideoFormat 按档位钳制下发，源帧率与档位
        // 一致，预览不再与录制帧率不匹配。参数变化下一帧
        // 即按新参数处理，立即生效。
        let frameTime = CMSampleBufferGetPresentationTimeStamp(
            sampleBuffer).seconds
        // 省电自适应：照片/Live 常态 60，发热 fair 45、
        // serious/critical/低电量 30，回调与呈现同档
        // （CameraView previewFPS 同口径）；视频按档位不变
        // 热状态/低电量 1 秒缓存（FrameTiming），
        // 帧回调不再逐帧读 ProcessInfo 两属性
        let thermalCap = FrameTiming.previewFPSCap()
        let previewFPS = snap.videoMode && !snap.liveMode
            ? snap.videoFormat.fps : thermalCap
        let minInterval = 0.9 / max(previewFPS, 1)
        if frameTime - lastPreviewCallbackTime >= minInterval
            || frameTime < lastPreviewCallbackTime {
            lastPreviewCallbackTime = frameTime
            onFrame?(image)
            let modeKey = snap.liveMode ? "live"
                : snap.videoMode ? "video" : "photo"
            let key = modeKey + FrameTiming.thermalLabel()
            if key != captureTimingLabelKey {
                captureTimingLabelKey = key
                captureTimingLabel =
                    "\(modeKey)/\(FrameTiming.thermalLabel())"
            }
            FrameTiming.record(
                .capture,
                ms: (Date().timeIntervalSince1970 - captureStart) * 1000,
                label: captureTimingLabel)
        }
        // 系统 Live 不再喂手动环形缓冲（合成代码保留作
        // 回退，恢复需切回旧管线）；预览帧照常供取景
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
                    self.releaseShutterAndRunQueued()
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
                    self.releaseShutterAndRunQueued()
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
                self.releaseShutterAndRunQueued()
                self.errorMessage = "照片解码失败，请重试"
            }
            return
        }
        var oriented = ci
        let exifOrientation = (photo.metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
        // 兜底（仅 EXIF 缺失/=1 且新鲜方向非 0°、像素仍横向时）：
        // 说明连接角度没写进 EXIF，解码器无从转正，按拍摄瞬间方向补转
        // 一次。竖拍 90/270 补转 90°，横拍倒置侧 180 补转 180°
        // （旧版只兜竖拍，横屏拍相册里倒置横图、方向错的根源）。
        // EXIF 有值时绝不补转（解码已应用），平放无新鲜方向时
        // 也不猜，防把本来正确的图转错。
        if (exifOrientation == nil || exifOrientation == 1),
           oriented.extent.width > oriented.extent.height,
           let fresh = pendingFreshCaptureAngle,
           fresh == 90 || fresh == 270 || fresh == 180 {
            oriented = oriented.oriented(
                forExifOrientation: fresh == 90 ? 6
                    : fresh == 270 ? 8 : 3)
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
                     || pendingFreshCaptureAngle == 270
                     || pendingFreshCaptureAngle == 180))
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
               let fresh = pendingFreshCaptureAngle,
               fresh == 90 || fresh == 270 || fresh == 180 {
                gain = gain.oriented(
                    forExifOrientation: fresh == 90 ? 6
                        : fresh == 270 ? 8 : 3)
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
               fresh == 90 || fresh == 270 || fresh == 180 {
                a = a.oriented(
                    forExifOrientation: fresh == 90 ? 6
                        : fresh == 270 ? 8 : 3)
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
            // 片段完成不再额外震（Fu 2026-12-31：实况
            // 震动太多不干脆，力度次数同拍照——只剩按下
            // 单次 medium + 保存成功震，与拍照一致）
            BootLog.write("systemLive movie done duration=\(duration.seconds) displayTime=\(photoDisplayTime.seconds)")
        } else {
            expectingLive = false
            BootLog.write("systemLive movie error: \(String(describing: error))")
            DispatchQueue.main.async {
                self.onVideoMessage?("Live 片段失败，已保存照片")
            }
        }
        finishIfReady()
    }
}

