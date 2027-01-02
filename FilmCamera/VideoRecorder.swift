import AVFoundation
import CoreImage
import ImageIO
import CoreLocation
import Photos
import UIKit
import VideoToolbox

// 视频录制：模式/格式/音频挂载/movie 落盘（拆包：自 CameraManager extension 纯结构迁移，逻辑不变）

// MARK: - 视频模式（原始相机录制，不套胶片/颗粒）

extension CameraManager {
    /// 进入/退出视频模式：进时挂 movie 输出并按视频格式选 format，
    /// 退时摘掉 movie 输出并恢复拍照 format/像素。预览帧仍走 videoOutput，
    /// UI 在视频模式直通原帧（不套滤镜颗粒）。
    func setVideoMode(_ enabled: Bool) {
        setPipelineMode(video: enabled, live: false)
    }

    /// Live 相机模式开关（系统 Live 第一步）：照片管线变体，
    /// isVideoMode=false、isLiveMode=true。静图与带声音片段
    /// 由 AVCapturePhotoOutput 一次拍出，静图走现有滤镜
    /// 直存，片段原样保存（滤镜烘片段第二步）。手动环形
    /// 缓冲合成代码保留在 LiveCapture 作回退，未启用。
    func setLiveMode(_ enabled: Bool) {
        // Live 声音根因（续批七十五）：ensureLiveAudioInput
        // 只在已授权时挂麦克风，进 Live 从不请求权限——
        // 续批二十删照片档 Live 死代码时连麦克风权限请求
        // 一并删掉，未录过视频/重装后权限未定者 Live
        // 永远静音合成（导出系统相册同样无声）。进 Live
        // 即请求，授权回来补挂输入+音频输出。
        if enabled {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) {
                    [weak self] granted in
                    BootLog.write("liveAudio permission granted=\(granted)")
                    if granted { self?.prepareLiveAudio() }
                }
            case .denied, .restricted:
                BootLog.write("liveAudio permission denied, silent")
                onVideoMessage?("麦克风权限未开启，Live 无声")
            default:
                break
            }
        }
        setPipelineMode(video: false, live: enabled)
    }

    /// 首次授权后补挂 Live 麦克风（独立事务，授权弹窗
    /// 回来时管线已建好）；仍在 Live 档才挂，失败静默。
    func prepareLiveAudio() {
        sessionQueue.async {
            guard self.queueLiveMode, self.isConfigured else { return }
            // 授权回来补挂麦克风并重新探针开启系统 Live
            // （reconcile 自带事务：挂麦/探针/启用一并定版）
            self.captureConfigVerified = false
            let liveOK = self.reconcilePhotoFeatures(
                reason: "liveAudioGranted", notify: true,
                forceSearch: false)
            BootLog.write("liveAudio prepared after grant liveOK=\(liveOK) outputs=\(self.session.outputs.map { String(describing: type(of: $0)) })")
        }
    }

    func setPipelineMode(video: Bool, live: Bool) {
        guard !isRecording, !isLiveSynthesizing else { return }
        guard video != isVideoMode || live != isLiveMode else { return }
        let wasVideoPipeline = isVideoMode
        // 切模式清旧预览帧/掩膜与 AE/AF 锁定（续批四十九），
        // 新模式首帧不闪旧画面、不带旧焦点
        clearPreviewBuffer()
        unlockAEAF()
        pipelineGeneration += 1
        let generation = pipelineGeneration
        // 先占位后准备：就绪校验通过前 UI 不绑定预览层
        videoPipelineReady = false
        isVideoMode = video
        isLiveMode = live
        if !video && !live && torchOn { setTorch(false) }
        BootLog.write("setPipelineMode video=\(video) live=\(live)")
        // 所选格式如实带入 queueVideoFormat：旧版进 Live
        // 硬编码 uhd30 覆盖用户选择，4K60 防抖封顶二级
        // 因此永不触发。注意 Live 片段是系统 Live 默认
        // 格式、不可调，所选格式在 Live 下只决定防抖封顶
        // 口径（4K60 封顶二级），不冒充改变片段格式；
        // video=false 时不走 applyVideoFormat，不碰
        // device format（照片/Live format 由 applyPhotoTier 管）
        let format = videoFormat
        sessionQueue.async {
            self.queueVideoMode = video
            self.queueLiveMode = live
            self.queueVideoFormat = format
            self.publishFrameState()
            self.captureConfigVerified = false
            // 进/出 Live 都清环形缓冲：旧片段不串新一次合成
            self.clearLiveRing()
            guard self.isConfigured else {
                // 冷启动直点视频：相机尚未 configure，先占位
                // 并触发异步准备，configure 完成时按
                // queueVideoMode 一并挂 movie 输出并发布就绪
                BootLog.write("setPipelineMode deferred notConfigured video=\(video) live=\(live) gen=\(generation)")
                if video || live {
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
            // 系统 Live 静图由 photoOutput 出，预览恒小帧省
            // 管线（手动环形缓冲已停喂）。顺序硬约束：先关
            // automatically 再改 delivers。纯视频已卸下
            // videoOutput：卸下的输出不再触碰其配置，回
            // 照片/Live 重新挂上时本行自然补设。
            if self.session.outputs.contains(self.videoOutput) {
                self.videoOutput.automaticallyConfiguresOutputBufferDimensions = false
                self.videoOutput.deliversPreviewSizedOutputBuffers = true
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
                self.applyConnectionSettings()
                if live {
                    self.ensureLiveAudioInput()
                } else {
                    self.ensureRecordingAudioInput(
                        reason: "setPipelineMode")
                }
                DispatchQueue.main.async {
                    self.onVideoMessage?(live
                        ? self.liveStabilization == .off ? "Live 相机 · 点按拍 Live" : "Live 相机 · 防抖开 · 点按拍 Live"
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
                self.reconcileRecordOutputs(video: false, live: live,
                                            format: format)
                // 麦克风去留由 commit 后 reconcile 定版：
                // Live 只挂麦克风输入（系统录音），照片摘除；
                // audioOutput（手动环形缓冲）一并在那里卸下
                if wasVideoPipeline, let device = self.device {
                    // 退纯视频必重申像素档（视频 format 已冲掉
                    // maxPhotoDimensions）；照片<->Live 同管线
                    // 不重申，reconcile 按档位不符自愈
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
                BootLog.write("videoPipeline ready=\(ready) gen=\(generation) inputs=\(self.session.inputs.count) recordOutputReady=\(self.recordOutputReady)")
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
            } else {
                // 照片/Live 恒 reconcile 定版：进 Live 探针
                // 开启系统 Live+挂麦，进照片关 Live+摘麦；
                // wasVideoPipeline 仅日志区分来源
                let liveOK = self.reconcilePhotoFeatures(
                    reason: live ? "enterLiveMode"
                        : wasVideoPipeline ? "exitVideoMode"
                        : "enterPhotoMode",
                    notify: true, forceSearch: false)
                if live {
                    DispatchQueue.main.async {
                        self.onVideoMessage?(liveOK
                            ? "Live 相机 · 点按拍 Live"
                            : "当前配置不支持系统 Live，点按只拍照片")
                    }
                }
            }
            self.updateMaxPhotoText()
        }
    }

    /// 系统 Live 声音：只挂麦克风输入，录音由系统
    /// photoOutput 完成，不挂 audioOutput（手动环形
    /// 缓冲已停用）。调用方已 beginConfiguration。
    /// 未授权不挂：片段无声，进 Live 时已明示。
    func ensureSystemLiveAudioInput() {
        if session.outputs.contains(audioOutput) {
            session.removeOutput(audioOutput)
        }
        if let audioInput, !session.inputs.contains(audioInput) {
            self.audioInput = nil
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio)
                == .authorized else {
            BootLog.write("systemLiveAudio skip unauthorized")
            return
        }
        if audioInput == nil {
            guard let mic = AVCaptureDevice.default(for: .audio),
                  let input = try? AVCaptureDeviceInput(device: mic),
                  session.canAddInput(input) else {
                BootLog.write("systemLiveAudio no mic/canAdd=false, silent")
                return
            }
            session.addInput(input)
            audioInput = input
        }
        try? AVAudioSession.sharedInstance().setCategory(
            .playAndRecord, mode: .videoRecording,
            options: [.defaultToSpeaker])
        // 录音会话默认抑制触感（allowHaptics 默认 false）：
        // Live 激活 playAndRecord 后快门震动被系统吞掉，
        // 这是 Live 无震、照片有震的根源。显式允许。
        try? AVAudioSession.sharedInstance()
            .setAllowHapticsAndSystemSoundsDuringRecording(true)
        try? AVAudioSession.sharedInstance().setActive(true)
        BootLog.write("systemLiveAudio ready input=\(audioInput != nil)")
    }

    /// Live 环形缓冲声音（手动合成回退保留，当前未启用）：
    /// 已授权才挂麦克风输入，未授权静音合成不崩。
    /// 调用方已 beginConfiguration。audioOutput 挂不上时
    /// 连输入一起撤，提交的恒是合法音频配置。
    func ensureLiveAudioInput() {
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
        // 相册播放把会话切到 .playback 后回 Live 拍摄：
        // 采集会话已在运行不会自动切回，麦克风样本会
        // 静音/不来。挂齐后显式切 playAndRecord 激活。
        try? AVAudioSession.sharedInstance().setCategory(
            .playAndRecord, mode: .videoRecording,
            options: [.defaultToSpeaker])
        // 录音会话默认抑制触感（allowHaptics 默认 false）：
        // Live 激活 playAndRecord 后快门震动被系统吞掉，
        // 这是 Live 无震、照片有震的根源。显式允许。
        try? AVAudioSession.sharedInstance()
            .setAllowHapticsAndSystemSoundsDuringRecording(true)
        try? AVAudioSession.sharedInstance().setActive(true)
        BootLog.write("liveAudio ready category=\(AVAudioSession.sharedInstance().category.rawValue)")
    }

    /// 纯视频录音配置（调用方已 beginConfiguration，会话
    /// 队列）：麦克风输入在同一事务内挂齐（movieOutput
    /// 已由 reconcileRecordOutputs 挂好收音），
    /// 提交时音频配置恒完整合法。续批三十七根治点录制
    /// 闪退：旧版在 startRecording 里分两次 commit、
    /// 中间态音频输入无音频输出，
    /// _validateAudioConfiguration 抛未捕获 NSException
    /// SIGABRT（真机崩溃日志坐实，非内存）。未授权/
    /// canAdd 失败一律不挂、录制走无声兜底，绝不硬上。
    func ensureRecordingAudioInput(reason: String) {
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
        BootLog.write("recordAudio ready reason=\(reason) input=\(audioInput != nil)")
    }

    /// 首次授权后补配录音（独立事务、startRecording 之前
    /// FIFO 入队）：授权弹窗回来时管线已建好，只能在此
    /// 一次挂齐；与 startRecording 分离，录制入口永不改
    /// 会话配置。失败静默，startRecording 无声兜底。
    func prepareRecordingAudio() {
        sessionQueue.async {
            guard self.queueVideoMode, !self.queueLiveMode,
                  !self.isRecording else { return }
            self.session.beginConfiguration()
            self.ensureRecordingAudioInput(reason: "micGranted")
            self.session.commitConfiguration()
        }
    }

    func setVideoFormat(_ option: VideoFormatOption) {
        guard option != videoFormat else { return }
        videoFormat = option
        BootLog.write("setVideoFormat \(option.label) liveMode=\(isLiveMode) videoMode=\(isVideoMode)")
        if isLiveMode {
            // Live 下选格式：片段是系统 Live 默认格式、不可
            // 调，绝不冒充改片段格式；但 queueVideoFormat
            // 必须真实更新并重申防抖，否则 4K60 封顶二级
            // 只是摆设（旧版 guard isVideoMode 直接返回，
            // Live 下选档什么都不更新）。reconcile 按新
            // 所需档（封顶后 effective）核对 activeFormat，
            // 不支持所需档时强制重选 format，commit 后
            // Live 已开启状态下重申防抖；随后 notify 下发
            // 一次，settled 按 photoLive active 明示实际档。
            sessionQueue.async {
                self.queueVideoFormat = option
                self.publishFrameState()
                self.captureConfigVerified = false
                BootLog.write("setVideoFormat live queueVideoFormat=\(option.label) selectedStab=\(self.queueLiveStabilization.label) effectiveStab=\(self.effectiveStabilization.label) note=systemLiveClipFormatUnchanged")
                if self.isConfigured {
                    self.reconcilePhotoFeatures(
                        reason: "setVideoFormatLive",
                        notify: false, forceSearch: false)
                    self.applyStabilization(
                        self.effectiveStabilization,
                        notify: true, confirm: true)
                }
            }
            onVideoMessage?("已选 \(option.label)；实况片段为系统格式，所选格式仅决定防抖封顶")
            return
        }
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
    static func is420Format(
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
    /// 只查 max（旧逻辑）会选到高帧率慢动作 format 录
    /// 30 帧，随后硬设 1/30 帧时长越界抛异常。max 容差
    /// 0.5 兼容 119.88/59.94 类标称值，帧时长再钳进区间。
    static func frameRateRange(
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
    func setPreviewPixelFormat(_ pixelFormat: OSType) {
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
    /// 目标者（不为 30 帧选高帧率 format 白耗管线）。
    /// HDR：activeColorSpace=.HLG_BT2020 + isVideoHDREnabled，
    /// movie 输出 HEVC Main10（Dolby Vision 兼容 profile），
    /// 系统自动写 Dolby Vision 元数据。预览帧同步切 10-bit
    /// biplanar（HLG）/32BGRA（SDR）：旧版恒 8-bit BGRA，
    /// HLG 高亮在预览端被截断，预览亮度与录制回放对不上。
    @discardableResult
    func applyVideoFormat(_ option: VideoFormatOption,
                                  hdrAllowed: Bool = true)
        -> VideoFormatResult {
        // hdrAllowed=false（Live）恒 SDR；纯视频最高
        // 4K60，HDR 按 format 真支持判定。
        let effectiveHDRAllowed = hdrAllowed
        guard let device else {
            return VideoFormatResult(supported: false, exact: false,
                                     hdr: false)
        }
        // 统一评分（旧两遍选的根源 bug：HDR 遍不看精确度，
        // 任意 HDR format 胜过精确 SDR；且尺寸精确权重压过
        // 帧率，高帧率档选到低帧率 format 录出慢动作）。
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
                // 降级（高帧率档选到低帧率 format 根源）；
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
                let mode: VideoHDRMode = !effectiveHDRAllowed || !hasHLG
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
            // 帧时长用精确 timescale（1/fps），不用 600
            // 近似，避免成片轨道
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
            // 切到 maxZoom 更低的视频 format 时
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
    static func deviceModelName() -> String {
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
    static func deviceModelIdentifier() -> String {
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
    func shootingSummary()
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
    func movieMetadataItems(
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
            item(.commonIdentifierSoftware, "Lueur"),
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
    func currentShootingMetadata(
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
            kCGImagePropertyTIFFSoftware as String: "Lueur",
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
        // 说明只留机型·滤镜（续批六十六清洗兜底）
        if let description =
            PhotoSaver.cleanPhotoDescription(filterName) {
            exif[kCGImagePropertyExifUserComment as String] = description
            tiff[kCGImagePropertyTIFFImageDescription as String] =
                description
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

    /// 成片保存共用链（movieOutput）：空文件
    /// 不进相册、带 error 的部分文件先尝试保存。
    func saveRecordedVideo(url: URL, error: Error?) {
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
                if self.movieOutput.isRecording {
                    self.movieOutput.stopRecording()
                }
            }
            return
        }
        guard isVideoMode, !isLiveMode else { return }
        if isInterrupted {
            onVideoMessage?("相机被系统打断，恢复后即可录制")
            return
        }
        // 发热不拦录制（用户明确意图），只提示可能降帧
        if thermalState == .critical || thermalState == .serious {
            onVideoMessage?("机身发热，录制可能降帧")
        }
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

    func startRecording(withAudio: Bool) {
        let recordAngle = Self.rotationAngle(for: UIDevice.current.orientation)
        LocationTracker.shared.refresh()
        let recordLocation = LocationTracker.shared.latestLocation
        sessionQueue.async {
            guard self.queueVideoMode, !self.queueLiveMode,
                  !self.movieOutput.isRecording else { return }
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
            let audioOutputReady =
                self.movieOutput.connection(with: .audio) != nil
            let effectiveWithAudio = audioInputReady && audioOutputReady
            if withAudio, !effectiveWithAudio {
                BootLog.write("record audio fallback silent inputReady=\(audioInputReady) outputReady=\(audioOutputReady)")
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
                BootLog.write("record aborted notReady running=\(self.session.isRunning) inputs=\(self.session.inputs.count) recordOutputReady=\(self.recordOutputReady)")
                DispatchQueue.main.async {
                    self.isRecording = false
                    self.onVideoMessage?("相机未就绪，请重试")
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
