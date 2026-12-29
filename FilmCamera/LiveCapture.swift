import AVFoundation
import CoreImage
import ImageIO
import CoreLocation
import Photos
import UIKit
import AudioToolbox
import VideoToolbox

// Live 相机：帧环/合成/配对（拆包：自 CameraManager extension 纯结构迁移，逻辑不变）

// MARK: - Live 相机（视频管线防抖 + 滤镜烘片段）

/// Live 代次令牌：每次长按一个独立令牌，看门狗与合成
/// 回调竞争 claimFinish，先到者负责解锁+交付，后到者
/// （超时后的迟到回调/完成后的看门狗）直接丢弃，绝不
/// 解锁或重复交付下一次拍摄。
private final class LiveCaptureGeneration {
    let id: Int
    private let lock = NSLock()
    private var finished = false
    init(id: Int) { self.id = id }
    func claimFinish() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }
}

private let liveGenerationLock = NSLock()
private var liveGenerationCounter = 0
private func nextLiveGeneration() -> LiveCaptureGeneration {
    liveGenerationLock.lock(); defer { liveGenerationLock.unlock() }
    liveGenerationCounter += 1
    return LiveCaptureGeneration(id: liveGenerationCounter)
}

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

    func clearLiveRing() {
        liveQueue.async {
            self.liveRingFrames.removeAll()
            self.stateLock.lock()
            self.liveRingAudio.removeAll()
            self.stateLock.unlock()
        }
    }

    /// 环形缓冲存降采样 JPEG 帧（长边 1280）：4K 原始帧
    /// 90 张内存爆炸，JPEG 约 9MB。双路并发编码（续批
    /// 六十六），单帧编码慢不再整段丢帧；预览帧回调
    /// 绝不被编码阻塞。
    func appendLiveRingFrame(_ image: CIImage, time: Double,
                             angle: CGFloat = 90) {
        // 派发前门控：在飞编码满 2 路或距上次接受
        // <1/30 秒直接丢帧，队列不堆积；环形片段
        // 30fps，静图取 lastFrame 全尺寸帧不受节流
        liveRingGateLock.lock()
        let accepted = liveEncodeInFlight < 3 // 三路编码（续批六十八）
            && !liveSynthesizingGate
            && (time - lastLiveRingEncodeTime >= 1.0 / 30.0
                || time < lastLiveRingEncodeTime)
        if accepted {
            liveEncodeInFlight += 1
            lastLiveRingEncodeTime = time
        }
        liveRingGateLock.unlock()
        guard accepted else { return }
        liveEncodeQueue.async {
            defer {
                self.liveRingGateLock.lock()
                self.liveEncodeInFlight -= 1
                self.liveRingGateLock.unlock()
            }
            var frame = image
            // 长边封顶 960（续批六十八）：1280 JPEG 编码
            // 与预览共用 CIContext 太慢，环形帧稀疏到
            // 播放只动两下；960 仍够 Live 片段清晰度，
            // 编码快约四成，30fps 密度跟得上
            let longSide = max(frame.extent.width, frame.extent.height)
            if longSide > 960 {
                let scale = 960 / longSide
                frame = frame.transformed(
                    by: CGAffineTransform(scaleX: scale, y: scale))
            }
            guard let data = try? FilmProcessor.shared.context
                .jpegRepresentation(of: frame,
                                    colorSpace: FilmProcessor.sRGBSpace,
                                    options: [CIImageRepresentationOption(
                                        rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.72])
            else { return }
            // 环形数组仍 liveQueue 独占；并发编码完成顺序
            // 不定，按时间戳插入保序，合成取帧不乱序
            self.liveQueue.async {
                let at = self.liveRingFrames.firstIndex {
                    $0.time > time
                } ?? self.liveRingFrames.endIndex
                self.liveRingFrames.insert((time, data, angle), at: at)
                self.liveRingFrames.removeAll { time - $0.time > 3.5 }
            }
        }
    }

    /// 预览帧恒 90° 竖屏转正（连接口径）；横握时内容
    /// 横置，存盘前按拍摄角度补转到正向（续批六十九：
    /// 横屏拍相册里还是横的根源，照片档有 EXIF 转正、
    /// Live 取预览帧一直没转）。角度差映射 EXIF：
    /// 0°->8（逆时针90）、180°->6（顺时针90）、
    /// 270°->3（180），90° 不转。
    static func uprightLiveFrame(_ image: CIImage,
                                 angle: CGFloat) -> CIImage {
        switch angle {
        case 0: return image.oriented(forExifOrientation: 8)
        case 180: return image.oriented(forExifOrientation: 6)
        case 270: return image.oriented(forExifOrientation: 3)
        default: return image
        }
    }

    /// Live 点按即拍 Live 动图（Fu 定版，不用长按）：
    /// 系统一次拍静图+带声音片段，静图走现有滤镜直存，
    /// 片段原样保存。快门动效/按下震动在 CameraView
    /// 原样保留，双震挂 movie 回调（CameraControl）。
    func captureLivePhoto() {
        guard isLiveMode, state == .running, !isCapturing,
              !isLiveSynthesizing else { return }
        Haptics.livePress()
        capturePhoto(wantLive: true)
    }

    /// 手动合成回退（保留未启用）：点按取最新帧直存。
    /// 恢复需切回旧视频管线+环形缓冲喂帧，勿直接调用。
    func captureLiveStillManualFallback() {
        guard isLiveMode, state == .running, !isCapturing,
              !isLiveSynthesizing else { return }
        frameLock.lock(); let frame = lastFrame; frameLock.unlock()
        guard let frame else {
            onVideoMessage?("画面未就绪，请重试")
            return
        }
        let angle = Self.rotationAngle(
            for: UIDevice.current.orientation) ?? 90
        deliverLiveCapture(
            still: Self.uprightLiveFrame(frame, angle: angle),
            liveURL: nil, angle: angle)
    }

    /// 手动合成回退（保留未启用）：定格静图，等后 1.5 秒
    /// 进环形缓冲后合成前后各 1.5 秒片段（滤镜逐帧烘入）。
    func captureLivePhotoManualFallback() {
        guard isLiveMode, state == .running, !isCapturing,
              !isLiveSynthesizing else { return }
        if isInterrupted {
            onVideoMessage?("相机被系统打断，恢复后即可拍摄")
            return
        }
        // Live 合成是重活，发热时与拍照同口径节流（续批五十五）
        guard thermalCaptureGate() else { return }
        frameLock.lock(); let frame = lastFrame; frameLock.unlock()
        guard let frame else {
            onVideoMessage?("画面未就绪，请重试")
            return
        }
        isLiveSynthesizing = true
        isCapturing = true
        // 代次令牌：看门狗改到合成真正开始时才计时
        // （见下方 1.8 秒取环后），按下到取环的等待不
        // 吃合成预算；旧代次回调不解锁新拍摄。
        let generation = nextLiveGeneration()
        BootLog.write("live capture begin gen=\(generation.id)")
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
        let pressAngle = Self.rotationAngle(
            for: UIDevice.current.orientation) ?? 90
        // 静图物化移 liveQueue（续批四十一）：主线程同步
        // createCGImage 全尺寸帧内存尖峰+卡顿；CIImage
        // 持有像素缓冲引用，延迟物化不会被池回收复用
        let stillFrame = frame
        // 环形帧时间戳是采集时钟，与 CACurrentMediaTime 同源
        liveQueue.asyncAfter(deadline: .now() + 1.8) { // 多等 0.25 秒让尾部帧编码入环（续批六十八）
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
            let stillCopy: CIImage = {
                let upright = Self.uprightLiveFrame(
                    stillFrame, angle: pressAngle)
                if let cg = FilmProcessor.shared.context
                    .createCGImage(upright, from: upright.extent) {
                    return CIImage(cgImage: cg)
                }
                return upright
            }()
            BootLog.write("live still materialized gen=\(generation.id)")
            // 看门狗从合成开始计时 15 秒：超时先 claim
            // 本代次，解锁并交付静图（只丢片段不丢照片）；
            // 迟到的合成回调 claim 失败直接丢弃，不解锁
            // 可能已开始的下一次拍摄、不重复交付。
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self, generation.claimFinish() else { return }
                BootLog.write("live synthesize watchdog unlock gen=\(generation.id)")
                self.liveRingGateLock.lock()
                self.liveSynthesizingGate = false
                self.liveRingGateLock.unlock()
                self.isLiveSynthesizing = false
                self.isCapturing = false
                Haptics.doubleLight()
                self.onVideoMessage?("Live 合成超时，已保存照片")
                self.deliverLiveCapture(
                    still: stillCopy, liveURL: nil,
                    metadata: pressMetadata,
                    location: pressLocation, angle: pressAngle)
            }
            self.synthesizeLiveClip(
                frames: frames, audio: audio, pressTime: pressTime,
                aspect: self.captureAspect.map {
                    (pressAngle == 0 || pressAngle == 180) && $0 > 0
                        ? 1 / $0 : $0
                }, liveContentIdentifier: liveID,
                location: pressLocation) { url in
                guard generation.claimFinish() else {
                    BootLog.write("live stale completion dropped gen=\(generation.id)")
                    return
                }
                self.liveRingGateLock.lock()
                self.liveSynthesizingGate = false
                self.liveRingGateLock.unlock()
                DispatchQueue.main.async {
                    self.isLiveSynthesizing = false
                    self.isCapturing = false
                    // 合成真正完成才双震（续批四十），
                    // 成功失败都给收尾反馈
                    Haptics.doubleLight()
                    BootLog.write("live capture done gen=\(generation.id) url=\(url != nil)")
                    if url == nil {
                        self.onVideoMessage?("Live 合成失败，已保存照片")
                    }
                    self.deliverLiveCapture(
                        still: stillCopy, liveURL: url,
                        liveContentIdentifier: url == nil ? nil : liveID,
                        metadata: pressMetadata,
                        location: pressLocation, angle: pressAngle)
                }
            }
        }
    }

    /// 当前 Live 滤镜名（EXIF UserComment 用，与直存管线
    /// 命名口径一致）；参数变化由 setLiveFilter 立即更新，
    /// 这里读到的恒是最新值，不缓存旧滤镜名。
    func liveFilterName() -> String? {
        liveFilterLock.lock()
        let stock = liveFilterStock
        let adj = liveFilterAdj
        liveFilterLock.unlock()
        guard let stock else { return nil }
        return adj.originalMode
            ? (adj.sharpeningEnabled ? "原生" : "油润直出")
            : "\(stock.cameraName) · \(stock.name)"
    }

    func deliverLiveCapture(
        still: CIImage, liveURL: URL?,
        liveContentIdentifier: String? = nil,
        metadata: [String: Any]? = nil,
        location: CLLocation? = nil, angle: CGFloat = 90) {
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
            // 横拍画幅宽高互换（与照片档同口径），
            // 不把横图裁成竖图
            cropAspect: captureAspect.map {
                (angle == 0 || angle == 180) && $0 > 0 ? 1 / $0 : $0
            },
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
    func synthesizeLiveClip(
        frames: [(time: Double, data: Data, angle: CGFloat)],
        audio: [(time: Double, buffer: CMSampleBuffer)],
        pressTime: Double, aspect: CGFloat?,
        liveContentIdentifier: String, location: CLLocation?,
        completion: @escaping (URL?) -> Void) {
        let synthStart = CACurrentMediaTime()
        BootLog.write("live synthesize begin t=\(String(format: "%.3f", synthStart)) frames=\(frames.count) audio=\(audio.count)")
        liveFilterLock.lock()
        BootLog.write("live filter stock=\(liveFilterStock?.id ?? "nil") strength=\(liveFilterAdj.strength) original=\(liveFilterAdj.originalMode) lut=\(liveFilterCube != nil)")
        liveFilterLock.unlock()
        guard frames.count >= 6,
              let firstDecoded = CIImage(data: frames[0].data) else {
            BootLog.write("live synthesize abort frames=\(frames.count)")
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
        let firstRaw = Self.uprightLiveFrame(
            firstDecoded, angle: frames[0].angle)
        let first = croppedToAspect(firstRaw)
        liveFilterLock.lock()
        let stock = liveFilterStock ?? FilmStock.all[0]
        var adj = liveFilterAdj
        let cube = liveFilterCube
        liveFilterLock.unlock()
        // 片段不走光圈景深（续批四十）：逐帧深度虚化
        // 既慢又是合成异常面，静图仍按原 adj 保存。
        // 颗粒/暗角/halation/漏光/水印同理只留静图
        // （续批六十六）：逐帧随机颗粒闪烁且拖慢合成，
        // writer 未就绪丢帧是片段两帧跳的主因之一；
        // 色彩/强度与静图同参不变
        adj.aperture = 16
        // 颗粒/暗角与静图同参逐帧烘入（续批六十九：
        // 旧版只静图有、片段清零，看着只有第一帧有
        // 滤镜）；颗粒种子逐帧固定不闪烁。halation/
        // 漏光/水印仍只留静图（逐帧贵且水印不进片段）
        adj.halation = 0; adj.lightLeak = 0
        adj.markStyle = .off
        // Live 颗粒单独降强降粒径（续批七十三）：静图同参
        // 在 960 长边片段上颗粒相对粗约一倍、固定种子又
        // 像蒙层贴屏；强度 0.4 倍、粒径收小，种子逐源帧
        // 变化像胶片逐帧换图案，不再飘
        adj.grain *= 0.4
        adj.grainSize = max(0.15, adj.grainSize * 0.55)
        let width = Int(first.extent.width) / 2 * 2
        let height = Int(first.extent.height) / 2 * 2
        guard width >= 16, height >= 16,
              width <= 1920, height <= 1920 else {
            BootLog.write("live synthesize bad dims \(width)x\(height)")
            completion(nil); return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-\(UUID().uuidString).mov")
        guard let writer = try? AVAssetWriter(outputURL: url,
                                              fileType: .mov) else {
            completion(nil); return
        }
        // 压缩参数明示（续批六十六）：默认质量编码慢，
        // writer 长期未就绪丢帧；30fps 预期帧率+关键帧
        // 间隔+码率封顶，编码跟得上逐帧 append
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey:
                    AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey:
                    AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey:
                    AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 30,
                AVVideoAverageBitRateKey:
                    max(2_000_000, width * height * 12)]])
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
        var liveAudioSampleRate = 48000.0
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
            // 参数钳制（续批四十）：越界 AAC 设置会让
            // writer append 抛 ObjC 异常，钳进合法区
            sampleRate = min(max(sampleRate, 8000), 96000)
            channels = min(max(channels, 1), 2)
            liveAudioSampleRate = sampleRate
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: 128_000])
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
        // 固定约 3 秒时间轴按下点：音视频/元数据统一
        // 以 startTime 为 PTS 零点交织喂入（见下）
        let startTime = pressTime - 1.5
        var metadataFed = false
        // still-image-time 元数据在步进到 1.5 秒时才喂，
        // 与音视频同 PTS 交织，不在开头抢先 append 让
        // writer 交织判定等其它轨追赶。
        func feedMetadata() {
            guard !metadataFed else { return }
            metadataFed = true
            guard let metadataAdaptor else { return }
            let timeItem = AVMutableMetadataItem()
            // 无系统常量（quickTimeMetadataStillImageTime
            // 不存在），用 mdta 标识字符串；真机 Live 的
            // 样本值恒 -1，时刻由样本 PTS 表达
            timeItem.identifier = AVMetadataIdentifier(
                rawValue: "mdta/com.apple.quicktime.still-image-time")
            timeItem.dataType = kCMMetadataBaseDataType_SInt8 as String
            timeItem.value = NSNumber(value: -1)
            let stillOffset = 1.5 // 固定时间轴按下点恒在 1.5 秒（续批六十八）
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
        // 固定约 3 秒时间轴（续批六十八）：按下前/后各
        // 1.5 秒，首尾缺帧用最近帧垫齐，时长不再随
        // 环形帧跨度缩水成只动两下（startTime 见上）
        // 用 adaptor 自己的 pixelBufferPool（续批四十，
        // Apple 文档口径）：自建 pool 属性与 adaptor
        // 声明不一致时 append 可能抛异常
        let pool = adaptor.pixelBufferPool
        if pool == nil {
            BootLog.write("live pixel pool nil")
            writer.cancelWriting(); completion(nil); return
        }
        // 音频交织喂入：按 PTS 与视频步进交错 append，
        // 不再先写完整段视频（PTS 0->3 秒）才写音频
        // （PTS 0->3 秒）——writer 交织判定会让
        // videoInput.isReadyForMoreMediaData 长期为假等
        // 音频追赶，顺序写轨即死等/大量丢帧。每步先喂
        // PTS <= 当前视频 PTS+0.5 秒前瞻的音频样本。
        var audioAppended = 0
        var audioSkipped = 0
        var audioIndex = 0
        var lastAudioPTS = -1.0
        let sortedAudio = audio.sorted { $0.time < $1.time }
        func feedAudio(upTo limit: Double) {
            guard let audioInput else {
                audioIndex = sortedAudio.count
                return
            }
            while audioIndex < sortedAudio.count {
                let item = sortedAudio[audioIndex]
                guard max(0, item.time - startTime) <= limit else { break }
                audioIndex += 1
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
                // 与上一段音频尾部重叠也跳过，writer 对
                // 音频时间重叠报错/异常
                guard basePTS >= lastAudioPTS else {
                    audioSkipped += 1; continue
                }
                let shift = basePTS
                    - timings[0].presentationTimeStamp.seconds
                for i in timings.indices {
                    timings[i].presentationTimeStamp = CMTime(
                        seconds: timings[i].presentationTimeStamp.seconds
                            + shift,
                        preferredTimescale: 600)
                    // duration/decode 归一（续批四十）：
                    // 源样本 duration 可能 invalid，带进
                    // CreateCopy 后 append 抛异常
                    // entries=1 时一条 timing 代表整段
                    // numSamples，duration 须为整段时长；
                    // 旧版恒写单样本时长，整段被压成
                    // 1/48000 秒，AAC 编码器丢弃/静音
                    // （续批四十归一引入的无声回归面）
                    timings[i].duration = CMTime(
                        seconds: Double(entriesNeeded == 1
                            ? numSamples : 1)
                            / max(liveAudioSampleRate, 8000),
                        preferredTimescale: 600)
                    timings[i].decodeTimeStamp = .invalid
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
                    audioAppended += 1
                    lastAudioPTS = basePTS + Double(numSamples)
                        / max(liveAudioSampleRate, 8000)
                } else {
                    audioSkipped += 1
                }
            }
        }
        var appended = 0
        // 均匀 30fps 时间轴（续批六十六）：环形帧再稀疏
        // 也按 1/30 网格取最近一帧（重复帧复用已处理
        // pixelBuffer 不重算），片段恒定帧率播放，
        // 不再两帧跳/忽快忽慢。时长以首尾帧真实跨度为准
        let duration = 3.0
        let stepCount = Int((duration * 30).rounded())
        var sourceIndex = 0
        var uniqueUsed = Set<Int>()
        var cachedIndex = -1
        var cachedBuffer: CVPixelBuffer?
        for step in 0...stepCount {
            // 交织：先喂音频（+0.5 秒前瞻）与 1.5 秒
            // 元数据，再 append 本步视频帧
            feedAudio(upTo: Double(step) / 30.0 + 0.5)
            if step >= 45 { feedMetadata() }
          autoreleasepool {
            let target = startTime + Double(step) / 30.0
            while sourceIndex + 1 < frames.count,
                  frames[sourceIndex + 1].time <= target {
                sourceIndex += 1
            }
            // 目标时刻落在两帧之间取更近一帧，稀疏帧
            // 也不长时间冻在旧帧上
            if sourceIndex + 1 < frames.count,
               frames[sourceIndex + 1].time - target
                < target - frames[sourceIndex].time {
                sourceIndex += 1
            }
            uniqueUsed.insert(sourceIndex)
            let pixelBuffer: CVPixelBuffer?
            if sourceIndex == cachedIndex {
                pixelBuffer = cachedBuffer
            } else {
                guard let decoded = CIImage(
                    data: frames[sourceIndex].data) else { return }
                let raw = Self.uprightLiveFrame(
                    decoded, angle: frames[sourceIndex].angle)
                let ci = croppedToAspect(raw)
                let processed = FilmProcessor.shared.process(
                    ci, stock: stock, adj: adj, cubeLUT: cube,
                    seed: 42 + CGFloat(sourceIndex), preview: false)
                var buffer: CVPixelBuffer?
                if let pool {
                    CVPixelBufferPoolCreatePixelBuffer(
                        nil, pool, &buffer)
                }
                guard let buffer else { return }
                let placed = processed.transformed(
                    by: CGAffineTransform(
                        translationX: -processed.extent.origin.x,
                        y: -processed.extent.origin.y))
                FilmProcessor.shared.context.render(
                    placed, to: buffer,
                    bounds: CGRect(x: 0, y: 0,
                                   width: width, height: height),
                    colorSpace: FilmProcessor.sRGBSpace)
                // 色彩标记随帧走（续批六十九）：无标记时
                // 播放器按默认矩阵解 HEVC，滤镜色被洗淡
                // 看着像没套；与 writer 709 标记对齐
                CVBufferSetAttachment(
                    buffer, kCVImageBufferColorPrimariesKey,
                    kCVImageBufferColorPrimaries_ITU_R_709_2,
                    .shouldPropagate)
                CVBufferSetAttachment(
                    buffer, kCVImageBufferTransferFunctionKey,
                    kCVImageBufferTransferFunction_ITU_R_709_2,
                    .shouldPropagate)
                CVBufferSetAttachment(
                    buffer, kCVImageBufferYCbCrMatrixKey,
                    kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                    .shouldPropagate)
                cachedIndex = sourceIndex
                cachedBuffer = buffer
                pixelBuffer = buffer
            }
            guard let pixelBuffer else { return }
            let pts = CMTime(seconds: Double(step) / 30.0,
                             preferredTimescale: 600)
            // 等就绪再 append，宁等不丢（续批六十六）：
            // 旧版等 1 秒未就绪直接丢帧，编码一慢片段
            // 就只剩几帧；上限 5 秒防 writer 卡死挂合成，
            // 未就绪硬 append 抛 ObjC 异常的防线不变
            var waited = 0
            while !videoInput.isReadyForMoreMediaData, waited < 40,
                  writer.status == .writing {
                Thread.sleep(forTimeInterval: 0.005); waited += 1
            }
            if writer.status == .writing,
               videoInput.isReadyForMoreMediaData {
                if adaptor.append(pixelBuffer,
                                  withPresentationTime: pts) {
                    appended += 1
                } else {
                    BootLog.write("live video append failed: \(String(describing: writer.error))")
                }
            } else {
                BootLog.write("live video frame dropped notReady status=\(writer.status.rawValue)")
            }
          }
        }
        BootLog.write("live video done elapsed=\(String(format: "%.2f", CACurrentMediaTime() - synthStart)) appended=\(appended) sourceFrames=\(frames.count) uniqueUsed=\(uniqueUsed.count) span=\(String(format: "%.2f", frames[frames.count - 1].time - frames[0].time)) duration=3.0")
        // 收尾喂完剩余音频（PTS 超出视频尾部的样本）与
        // 元数据（正常已在 1.5 秒喂过，此处兜底）
        feedAudio(upTo: .infinity)
        feedMetadata()
        audioInput?.markAsFinished()
        BootLog.write("live audio done elapsed=\(String(format: "%.2f", CACurrentMediaTime() - synthStart)) appended=\(audioAppended) skipped=\(audioSkipped) source=\(audio.count)")
        // 视频/元数据在音频写完后才 markAsFinished：
        // 先关视频输入再 append 音频，writer 交织判定
        // 可能不再接受音频样本（无声回归面一并排除）
        videoInput.markAsFinished()
        metadataInput?.markAsFinished()
        BootLog.write("live finishing writer elapsed=\(String(format: "%.2f", CACurrentMediaTime() - synthStart))")
        writer.finishWriting {
            if writer.status == .failed {
                BootLog.write("live writer failed: \(String(describing: writer.error))")
            }
            let ok = writer.status == .completed && appended >= 60
                && FileManager.default.fileExists(atPath: url.path)
            BootLog.write("live synthesize finish elapsed=\(String(format: "%.2f", CACurrentMediaTime() - synthStart)) frames=\(appended) audioSource=\(audio.count) audioAppended=\(audioAppended) ok=\(ok)")
            if !ok { try? FileManager.default.removeItem(at: url) }
            completion(ok ? url : nil)
        }
    }
}

