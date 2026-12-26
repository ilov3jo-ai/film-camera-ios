import AVFoundation
import CoreImage
import CoreLocation
import ImageIO
import Photos
import UIKit

/// 保存到相册：静态图 / Live Photo（照片+配对视频）/ 胶片化 Live 视频导出。
enum PhotoSaver {

    // MARK: 原生文件名 IMG_XXXX（序号持久化递增，不重名；RAW/Live 同名配对）
    private static let counterLock = NSLock()
    private static let counterKey = "photoFilenameCounter"

    /// 下一个原生风格文件名基名，如 IMG_0001。序号存 UserDefaults，
    /// 每次保存递增；超过 9999 继续 IMG_10000，不回绕重名。
    static func nextBaseFilename() -> String {
        counterLock.lock(); defer { counterLock.unlock() }
        let next = UserDefaults.standard.integer(forKey: counterKey) + 1
        UserDefaults.standard.set(next, forKey: counterKey)
        return String(format: "IMG_%04d", next)
    }

    private static func options(filename: String) -> PHAssetResourceCreationOptions {
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = filename
        return options
    }

    static func requestAuthorization() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// 成片归一化：方向 + HEIF 优先。
    /// 解码时 applyOrientationProperty 把 EXIF 方向一次性应用到像素，
    /// 再编码 HEIF（失败回退 JPEG），输出不带方向元数据（等价 orientation=1），
    /// 像素方向与元数据永远一致，杜绝双重旋转。相册原生支持 HEIC，
    /// Live Photo 配对 HEIC+MOV 也是原生组合，文件名 IMG_XXXX.HEIC。
    /// 已是 HEIF 且 orientation=1/无方向的输入原样保留（保 HDR gain map）；
    /// 解码失败原样返回 JPG，绝不因转码丢照片。RAW DNG 不走这里，原样保存。
    static func normalizedStill(_ data: Data) -> (data: Data, fileExtension: String) {
        if isHEIF(data), (imageOrientation(data) ?? 1) == 1 {
            return (data, "HEIC")
        }
        guard let image = CIImage(data: data, options: [
                .applyOrientationProperty: true,
                .colorSpace: CGColorSpaceCreateDeviceRGB()]),
              image.extent.width > 0, image.extent.height > 0 else {
            return (data, "JPG")
        }
        let quality: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(
                rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92]
        if let heif = try? FilmProcessor.shared.context.heifRepresentation(
                of: image, format: .RGBA8,
                colorSpace: CGColorSpaceCreateDeviceRGB(), options: quality),
           !heif.isEmpty {
            return (heif, "HEIC")
        }
        if let jpeg = try? FilmProcessor.shared.context.jpegRepresentation(
                of: image, colorSpace: CGColorSpaceCreateDeviceRGB(),
                options: quality), !jpeg.isEmpty {
            return (jpeg, "JPG")
        }
        return (data, "JPG")
    }

    private static func isHEIF(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(12))
        guard head.count == 12 else { return false }
        let brand = String(bytes: head[8..<12], encoding: .ascii) ?? ""
        return ["heic", "heix", "hevc", "mif1", "mif2", "heim", "heis"].contains(brand)
            && String(bytes: head[4..<8], encoding: .ascii) == "ftyp"
    }

    private static func imageOrientation(_ data: Data) -> Int? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any] else { return nil }
        return props[kCGImagePropertyOrientation] as? Int
    }

    /// 保存用位置：显式传入（拍摄瞬间）优先，否则取定位跟踪的最新新鲜位置
    private static func effectiveLocation(_ location: CLLocation?) -> CLLocation? {
        location ?? LocationTracker.shared.latestLocation
    }

    /// 保存胶片处理后的静态图；如有 Live 视频，先把视频也套同一胶片管线再成对保存，
    /// 这样长按 Live Photo 时动态部分与静态图影调一致。
    /// RAW 模式保存两张独立资产：一张带胶片模拟的成片，一张原始 RAW
    /// （不带任何胶片效果、数据原样写入），相册里两张都可见、可各自后期。
    /// 普通格式 rawData 为 nil，只存胶片成片一张。
    static func save(stillJPEG: Data, liveMovieURL: URL?,
                     stock: FilmStock, adj: FilmAdjustments, cubeLUT: CubeLUT?,
                     rawData: Data? = nil, location: CLLocation? = nil) async throws {
        // 成片归一化（方向转正 + HEIF 优先）；RAW 原片不转码、EXIF 原样
        let still = normalizedStill(stillJPEG)
        let saveLocation = effectiveLocation(location)
        var processedMovie: URL? = nil
        if let liveMovieURL {
            processedMovie = try? await processMovie(url: liveMovieURL, stock: stock,
                                                     adj: adj, cubeLUT: cubeLUT)
        }
        // 原生文件名：成片 IMG_XXXX.HEIC（回退 JPG），Live 配对 IMG_XXXX.MOV，
        // RAW 原片 IMG_XXXX.DNG（同基名配对，一眼对应）
        let base = nextBaseFilename()
        defer {
            // 清理临时 Live 文件，避免 tmp 堆积占空间
            if let processedMovie { try? FileManager.default.removeItem(at: processedMovie) }
            if let liveMovieURL { try? FileManager.default.removeItem(at: liveMovieURL) }
        }
        try await PHPhotoLibrary.shared().performChanges {
            // 第一张：带胶片模拟的成片（+ Live 配对视频）
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = Date()
            request.location = saveLocation   // GPS 进相册资产（地图/地点可见）
            request.addResource(with: .photo, data: still.data,
                                options: options(filename: "\(base).\(still.fileExtension)"))
            if let movie = processedMovie ?? liveMovieURL {
                let movieOptions = options(filename: "\(base).MOV")
                movieOptions.shouldMoveFile = false
                request.addResource(with: .pairedVideo, fileURL: movie, options: movieOptions)
            }
            // 第二张：原始 RAW 原片，独立资产，不套任何效果
            if let rawData {
                let rawRequest = PHAssetCreationRequest.forAsset()
                rawRequest.creationDate = Date()
                rawRequest.location = saveLocation
                rawRequest.addResource(with: .photo, data: rawData,
                                       options: options(filename: "\(base).DNG"))
            }
        }
    }

    /// 保存原始视频（视频模式录制，不套胶片），原生文件名 IMG_XXXX.MOV
    static func saveVideo(url: URL, location: CLLocation? = nil) async throws {
        let base = nextBaseFilename()
        let saveLocation = effectiveLocation(location)
        defer { try? FileManager.default.removeItem(at: url) }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = Date()
            request.location = saveLocation
            let opts = options(filename: "\(base).MOV")
            opts.shouldMoveFile = false
            request.addResource(with: .video, fileURL: url, options: opts)
        }
    }

    static func saveStill(jpeg: Data, location: CLLocation? = nil) async throws {
        let base = nextBaseFilename()
        let still = normalizedStill(jpeg)
        let saveLocation = effectiveLocation(location)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = Date()
            request.location = saveLocation
            request.addResource(with: .photo, data: still.data,
                                options: options(filename: "\(base).\(still.fileExtension)"))
        }
    }

    /// 清除缓存：临时 Live/导出文件（设置页「清除缓存」），返回清理字节数
    @discardableResult
    static func clearCache() -> Int64 {
        var freed: Int64 = 0
        let tmp = FileManager.default.temporaryDirectory
        let items = (try? FileManager.default.contentsOfDirectory(
            at: tmp, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        for url in items where url.lastPathComponent.hasPrefix("live-")
            || url.lastPathComponent.hasPrefix("live-film-")
            || url.lastPathComponent.hasPrefix("video-") {
            freed += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            try? FileManager.default.removeItem(at: url)
        }
        return freed
    }

    /// 用 AVVideoComposition + CoreImage 对 Live 视频逐帧套胶片管线并导出
    static func processMovie(url: URL, stock: FilmStock,
                             adj: FilmAdjustments, cubeLUT: CubeLUT?) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let composition = AVMutableComposition()
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              let compTrack = composition.addMutableTrack(withMediaType: .video,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw NSError(domain: "FilmCamera", code: 1) }
        let duration = try await asset.load(.duration)
        guard duration.seconds > 0, duration.seconds.isFinite else {
            throw NSError(domain: "FilmCamera", code: 5)
        }
        try compTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration),
                                      of: track, at: .zero)
        compTrack.preferredTransform = try await track.load(.preferredTransform)

        let naturalSize = try await track.load(.naturalSize)
        let transform = compTrack.preferredTransform
        let renderSize = CGRect(origin: .zero, size: naturalSize).applying(transform).size

        let videoComposition = AVMutableVideoComposition(asset: composition) { request in
            let source = request.sourceImage.clampedToExtent()
            let processed = FilmProcessor.shared.process(
                source, stock: stock, adj: adj, cubeLUT: cubeLUT,
                seed: CGFloat(request.compositionTime.seconds * 24))
            request.finish(with: processed.cropped(to: request.sourceImage.extent), context: nil)
        }
        guard renderSize.width != 0, renderSize.height != 0 else {
            throw NSError(domain: "FilmCamera", code: 4)
        }
        // 编码器要求偶数尺寸，奇数宽高会导致导出失败
        videoComposition.renderSize = CGSize(
            width: max(2, (abs(renderSize.width) / 2).rounded() * 2),
            height: max(2, (abs(renderSize.height) / 2).rounded() * 2))
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-film-\(UUID().uuidString).mov")
        guard let exporter = AVAssetExportSession(asset: composition,
                                                  presetName: AVAssetExportPresetHighestQuality)
        else { throw NSError(domain: "FilmCamera", code: 2) }
        exporter.videoComposition = videoComposition
        exporter.outputURL = outURL
        exporter.outputFileType = .mov
        // Live 配对视频也带位置 metadata（资产 location 在 save() 里另设）
        if let loc = LocationTracker.shared.latestLocation {
            let item = AVMutableMetadataItem()
            item.identifier = .commonIdentifierLocation
            item.keySpace = .common
            item.value = loc.iso6709String as NSString
            exporter.metadata = [item]
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { cont.resume() }
        }
        if exporter.status == .completed { return outURL }
        throw exporter.error ?? NSError(domain: "FilmCamera", code: 3)
    }
}
