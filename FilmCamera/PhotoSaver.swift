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

    /// Live 配对标识：成片重编码/视频转码后原 content identifier 丢失，
    /// 系统相册认不出 Live。导出时生成同一 UUID 写进静态图
    /// MakerApple 17 与配对视频 quicktime content.identifier，
    /// 并给视频写 still-image-time，系统才认 Live Photo。
    static func embeddingLiveIdentifier(_ id: String, into data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) else { return data }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return data }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
                out as CFMutableData, type, count, nil) else { return data }
        for index in 0..<count {
            var props = (CGImageSourceCopyPropertiesAtIndex(source, index, nil)
                            as? [CFString: Any]) ?? [:]
            props[kCGImagePropertyOrientation] = 1
            var maker = (props[kCGImagePropertyMakerAppleDictionary]
                            as? [String: Any]) ?? [:]
            maker["17"] = id
            props[kCGImagePropertyMakerAppleDictionary] = maker
            props[kCGImageDestinationLossyCompressionQuality] = 0.92
            CGImageDestinationAddImageFromSource(dest, source, index,
                                                 props as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest), out.length > 0 else { return data }
        return out as Data
    }

    /// 给配对视频写 content identifier（透传导出不重编码画面）；
    /// 失败返回原 URL，绝不因写标识丢视频。
    static func movieWithLiveIdentifier(_ url: URL, id: String) async -> URL {
        let asset = AVURLAsset(url: url)
        guard let exporter = AVAssetExportSession(
                asset: asset, presetName: AVAssetExportPresetPassthrough)
        else { return url }
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-id-\(UUID().uuidString).mov")
        exporter.outputURL = outURL
        exporter.outputFileType = .mov
        let idItem = AVMutableMetadataItem()
        idItem.keySpace = .quickTimeMetadata
        idItem.key = "com.apple.quicktime.content.identifier" as NSString
        idItem.value = id as NSString
        idItem.dataType = kCMMetadataBaseDataType_UTF8 as String
        let timeItem = AVMutableMetadataItem()
        timeItem.keySpace = .quickTimeMetadata
        timeItem.key = "com.apple.quicktime.still-image-time" as NSString
        timeItem.value = NSNumber(value: 0)
        timeItem.dataType = kCMMetadataBaseDataType_SInt8 as String
        exporter.metadata = [idItem, timeItem]
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { cont.resume() }
        }
        if exporter.status == .completed,
           FileManager.default.fileExists(atPath: outURL.path) {
            return outURL
        }
        try? FileManager.default.removeItem(at: outURL)
        return url
    }

    static func options(filename: String) -> PHAssetResourceCreationOptions {
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = filename
        return options
    }

    /// 当前系统相册授权状态（设置页开关与系统同步用，不弹窗）
    static var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    /// 显式请求相册权限并返回最终状态：未决定弹系统弹窗，
    /// 已拒绝直接返回 .denied（设置页据此提示去系统设置）。
    static func requestAuthorizationStatus() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    static func requestAuthorization() async -> Bool {
        let status = await requestAuthorizationStatus()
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

    static func isHEIF(_ data: Data) -> Bool {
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

    // MARK: EXIF GPS 嵌入 / 读取（APP 内相册文件自带地点，导出不丢）

    /// 把 GPS 写进图片数据（JPEG/HEIC）的 EXIF GPS IFD，保留其余元数据
    /// 与方向；无位置/坐标无效/编码失败时原样返回，绝不因写 GPS 丢照片。
    /// 质量 0.92 与成片 renderJPEG 一致，避免二次编码明显掉画质。
    static func embeddingGPS(_ location: CLLocation?, into data: Data) -> Data {
        guard let location,
              CLLocationCoordinate2DIsValid(location.coordinate),
              location.horizontalAccuracy >= 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) else { return data }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return data }
        let coord = location.coordinate
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(secondsFromGMT: 0)
        utc.dateFormat = "yyyy:MM:dd"
        let dateStamp = utc.string(from: location.timestamp)
        utc.dateFormat = "HH:mm:ss"
        var gps: [CFString: Any] = [
            kCGImagePropertyGPSVersion: [2, 3, 0, 0],
            kCGImagePropertyGPSLatitude: abs(coord.latitude),
            kCGImagePropertyGPSLatitudeRef: coord.latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude: abs(coord.longitude),
            kCGImagePropertyGPSLongitudeRef: coord.longitude >= 0 ? "E" : "W",
            kCGImagePropertyGPSAltitude: abs(location.altitude),
            kCGImagePropertyGPSAltitudeRef: location.altitude >= 0 ? 0 : 1,
            kCGImagePropertyGPSDateStamp: dateStamp,
            kCGImagePropertyGPSTimeStamp: utc.string(from: location.timestamp),
            kCGImagePropertyGPSHPositioningError: location.horizontalAccuracy,
        ]
        if location.speed >= 0 {
            gps[kCGImagePropertyGPSSpeed] = location.speed * 3.6   // m/s -> km/h
            gps[kCGImagePropertyGPSSpeedRef] = "K"
        }
        if location.course >= 0 {
            gps[kCGImagePropertyGPSImgDirection] = location.course
            gps[kCGImagePropertyGPSImgDirectionRef] = "T"
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
                out as CFMutableData, type, count, nil) else { return data }
        for index in 0..<count {
            var props = (CGImageSourceCopyPropertiesAtIndex(source, index, nil)
                            as? [CFString: Any]) ?? [:]
            // 上游像素已转正：强制方向=1，防复制元数据带旧 Orientation 双转
            props[kCGImagePropertyOrientation] = 1
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                props[kCGImagePropertyTIFFDictionary] = tiff
            }
            props[kCGImagePropertyGPSDictionary] = gps
            props[kCGImageDestinationLossyCompressionQuality] = 0.92
            CGImageDestinationAddImageFromSource(dest, source, index,
                                                 props as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest), out.length > 0 else { return data }
        return out as Data
    }

    /// 从图片数据（JPEG/HEIC/DNG）的 EXIF GPS IFD 读回位置；
    /// 无 GPS/坐标无效返回 nil。导出系统相册、相册图进编辑页都用它，
    /// 保证地点随文件走、不靠内存里的拍摄状态。
    static func gpsLocation(from data: Data) -> CLLocation? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              let lat = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
              let lon = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue
        else { return nil }
        let latitude = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S"
            ? -abs(lat) : abs(lat)
        let longitude = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W"
            ? -abs(lon) : abs(lon)
        let coordinate = CLLocationCoordinate2D(latitude: latitude,
                                                longitude: longitude)
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        var altitude = (gps[kCGImagePropertyGPSAltitude] as? NSNumber)?.doubleValue ?? 0
        if (gps[kCGImagePropertyGPSAltitudeRef] as? NSNumber)?.intValue == 1 {
            altitude = -abs(altitude)
        }
        // 精度缺失时给定位跟踪的档位（NearestTenMeters），
        // 避免负精度让相册资产 location 被系统忽略
        let accuracy = (gps[kCGImagePropertyGPSHPositioningError] as? NSNumber)?
            .doubleValue ?? 10
        var timestamp = Date()
        if let date = gps[kCGImagePropertyGPSDateStamp] as? String,
           let time = gps[kCGImagePropertyGPSTimeStamp] as? String {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = TimeZone(secondsFromGMT: 0)
            parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
            timestamp = parser.date(from: "\(date) \(time)") ?? timestamp
        }
        return CLLocation(coordinate: coordinate, altitude: altitude,
                          horizontalAccuracy: max(accuracy, 0),
                          verticalAccuracy: -1, timestamp: timestamp)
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
        let liveID = UUID().uuidString
        var pairedMovie: URL? = nil
        if let movie = processedMovie ?? liveMovieURL {
            pairedMovie = await movieWithLiveIdentifier(movie, id: liveID)
        }
        defer {
            if let pairedMovie, pairedMovie != processedMovie,
               pairedMovie != liveMovieURL {
                try? FileManager.default.removeItem(at: pairedMovie)
            }
            // 清理临时 Live 文件，避免 tmp 堆积占空间
            if let processedMovie { try? FileManager.default.removeItem(at: processedMovie) }
            if let liveMovieURL { try? FileManager.default.removeItem(at: liveMovieURL) }
        }
        try await PHPhotoLibrary.shared().performChanges {
            // 第一张：带胶片模拟的成片（+ Live 配对视频）
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = Date()
            request.location = saveLocation   // GPS 进相册资产（地图/地点可见）
            request.addResource(with: .photo,
                                data: pairedMovie == nil ? still.data
                                    : embeddingLiveIdentifier(liveID, into: still.data),
                                options: options(filename: "\(base).\(still.fileExtension)"))
            if let movie = pairedMovie {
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

// MARK: - APP 内相册（Documents/AppAlbum）

/// APP 内相册实现核：成片先落 App 沙盒，UI 浏览/编辑后再决定是否
/// 导出系统相册。文件命名 IMG_时间戳（毫秒），RAW/Live 同基名配对：
/// IMG_20261227_041700_123.JPG（或 .HEIC）+ 同名 .DNG / .MOV。
/// 顶层 AppAlbum 与 PhotoSaver.AppAlbum 两个入口共用此实现。
private enum AppAlbumCore {
    private static let lock = NSLock()

    static var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("AppAlbum", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir,
                                                 withIntermediateDirectories: true)
        return dir
    }

    /// 保存成片到 APP 内相册，返回主图 URL。
    /// jpeg 实为 HEIF 数据时自动用 .HEIC 扩展名；rawData 存同名 .DNG，
    /// liveMovieURL 复制为同名 .MOV（复制不移动，调用方临时文件自理）。
    /// location（拍摄瞬间位置）写入主图 EXIF GPS，导出系统相册时读回；
    /// 只认显式传入、不回退最新定位，免得编辑旧图盖上当前位置。
    /// 任一步失败回滚已写文件，不留半套配对。
    static func save(jpeg: Data, rawData: Data?, liveMovieURL: URL?,
                     location: CLLocation? = nil) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        let dir = directory
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        var base = "IMG_\(formatter.string(from: Date()))"
        var suffix = 1
        while FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(base + ".JPG").path)
            || FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(base + ".HEIC").path) {
            suffix += 1
            base = "IMG_\(formatter.string(from: Date()))_\(suffix)"
        }
        let stillURL = dir.appendingPathComponent(
            base + (PhotoSaver.isHEIF(jpeg) ? ".HEIC" : ".JPG"))
        var written: [URL] = []
        do {
            // 地点随文件走：GPS 嵌入主图 EXIF（无位置时原样写）
            try PhotoSaver.embeddingGPS(location, into: jpeg)
                .write(to: stillURL, options: .atomic)
            written.append(stillURL)
            if let rawData {
                let rawURL = dir.appendingPathComponent(base + ".DNG")
                try rawData.write(to: rawURL, options: .atomic)
                written.append(rawURL)
            }
            if let liveMovieURL {
                let movieURL = dir.appendingPathComponent(base + ".MOV")
                try FileManager.default.copyItem(at: liveMovieURL, to: movieURL)
                written.append(movieURL)
            }
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        return stillURL
    }

    /// 相册条目：只列主图（JPG/HEIC/PNG），DNG/MOV 是同名配对不单独
    /// 成条，UI 按基名找配对文件；按文件名倒序 = 最新在前。
    static func listItems() -> [URL] {
        let dir = directory
        let items = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? []
        return items
            .filter { ["JPG", "JPEG", "HEIC", "PNG"].contains($0.pathExtension.uppercased()) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// 导出到系统相册：主图走方向归一化 + HEIF 优先（同 PhotoSaver
    /// 既有逻辑），同名 .MOV 自动作为 Live 配对、同名 .DNG 作为独立
    /// RAW 资产一并导出；直接传 .MOV/.DNG 则只导出该文件本身。
    /// 地点保留：主图 EXIF GPS 读回后写入资产 location（地图/地点
    /// 可见）并重新嵌入导出文件（归一化重编码会剥 EXIF）；RAW 资产
    /// 同地点；.MOV 读其 location metadata、.DNG 读其 EXIF GPS。
    /// 保留 IMG_时间戳 原文件名；无相册权限时抛错。
    static func exportToSystem(url: URL) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NSError(domain: "FilmCamera", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "文件不存在：\(url.lastPathComponent)"])
        }
        guard await PhotoSaver.requestAuthorization() else {
            throw NSError(domain: "FilmCamera", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "没有相册权限"])
        }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.uppercased()
        if ext == "MOV" || ext == "MP4" {
            let movieLocation = await Self.movieLocation(url: url)
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = Date()
                request.location = movieLocation
                let opts = PhotoSaver.options(filename: url.lastPathComponent)
                opts.shouldMoveFile = false
                request.addResource(with: .video, fileURL: url, options: opts)
            }
            return
        }
        if ext == "DNG" {
            let data = try Data(contentsOf: url)
            let rawLocation = PhotoSaver.gpsLocation(from: data)
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = Date()
                request.location = rawLocation
                request.addResource(with: .photo, data: data,
                                    options: PhotoSaver.options(filename: url.lastPathComponent))
            }
            return
        }
        let originalData = try Data(contentsOf: url)
        let still = PhotoSaver.normalizedStill(originalData)
        let dir = url.deletingLastPathComponent()
        let movieURL = dir.appendingPathComponent(base + ".MOV")
        let rawURL = dir.appendingPathComponent(base + ".DNG")
        let hasMovie = FileManager.default.fileExists(atPath: movieURL.path)
        let rawData = FileManager.default.fileExists(atPath: rawURL.path)
            ? try? Data(contentsOf: rawURL) : nil
        // 地点以主图 EXIF 为准，主图无 GPS 时退而读 RAW 的
        let exportLocation = PhotoSaver.gpsLocation(from: originalData)
            ?? rawData.flatMap { PhotoSaver.gpsLocation(from: $0) }
        // 归一化重编码会剥 EXIF，把 GPS 重新嵌入导出文件本身；
        // 有配对视频时再写同一 Live content identifier，系统才认 Live
        let liveID = UUID().uuidString
        let pairedMovieURL = hasMovie
            ? await PhotoSaver.movieWithLiveIdentifier(movieURL, id: liveID)
            : nil
        defer {
            if let pairedMovieURL, pairedMovieURL != movieURL {
                try? FileManager.default.removeItem(at: pairedMovieURL)
            }
        }
        var exportData = PhotoSaver.embeddingGPS(exportLocation, into: still.data)
        if pairedMovieURL != nil {
            exportData = PhotoSaver.embeddingLiveIdentifier(liveID, into: exportData)
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = Date()
            request.location = exportLocation
            request.addResource(with: .photo, data: exportData,
                                options: PhotoSaver.options(
                                    filename: "\(base).\(still.fileExtension)"))
            if let pairedMovieURL {
                let opts = PhotoSaver.options(filename: "\(base).MOV")
                opts.shouldMoveFile = false
                request.addResource(with: .pairedVideo, fileURL: pairedMovieURL, options: opts)
            }
            if let rawData {
                let rawRequest = PHAssetCreationRequest.forAsset()
                rawRequest.creationDate = Date()
                rawRequest.location = exportLocation
                rawRequest.addResource(with: .photo, data: rawData,
                                       options: PhotoSaver.options(filename: "\(base).DNG"))
            }
        }
    }

    /// 读视频 location metadata（ISO 6709，如 +31.2304+121.4737/，
    /// 录制时由 CLLocation.iso6709String 写入）；无/解析失败返回 nil。
    private static func movieLocation(url: URL) async -> CLLocation? {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return nil }
        for item in items where item.identifier == .commonIdentifierLocation {
            guard let text = try? await item.load(.stringValue) else { continue }
            // ISO 6709：纬度、经度各带符号，末尾可有海拔与 /
            let pattern = #"^([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)?/?$"#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(
                    in: text, range: NSRange(text.startIndex..., in: text)),
                  let latRange = Range(match.range(at: 1), in: text),
                  let lonRange = Range(match.range(at: 2), in: text),
                  let latitude = Double(text[latRange]),
                  let longitude = Double(text[lonRange]) else { continue }
            let coordinate = CLLocationCoordinate2D(latitude: latitude,
                                                    longitude: longitude)
            guard CLLocationCoordinate2DIsValid(coordinate) else { continue }
            var altitude = 0.0
            if match.range(at: 3).location != NSNotFound,
               let altRange = Range(match.range(at: 3), in: text) {
                altitude = Double(text[altRange]) ?? 0
            }
            return CLLocation(coordinate: coordinate, altitude: altitude,
                              horizontalAccuracy: 10, verticalAccuracy: -1,
                              timestamp: Date())
        }
        return nil
    }
}

/// APP 内相册 API（UI 直接用这个名字）。
enum AppAlbum {
    static var directory: URL { AppAlbumCore.directory }
    static func save(jpeg: Data, rawData: Data?, liveMovieURL: URL?,
                     location: CLLocation? = nil) throws -> URL {
        try AppAlbumCore.save(jpeg: jpeg, rawData: rawData,
                              liveMovieURL: liveMovieURL, location: location)
    }
    static func listItems() -> [URL] { AppAlbumCore.listItems() }
    static func exportToSystem(url: URL) async throws {
        try await AppAlbumCore.exportToSystem(url: url)
    }
}

extension PhotoSaver {
    /// 同顶层 AppAlbum，两个入口等价（防 UI 按 PhotoSaver.AppAlbum 接）。
    enum AppAlbum {
        static var directory: URL { AppAlbumCore.directory }
        static func save(jpeg: Data, rawData: Data?, liveMovieURL: URL?,
                         location: CLLocation? = nil) throws -> URL {
            try AppAlbumCore.save(jpeg: jpeg, rawData: rawData,
                                  liveMovieURL: liveMovieURL, location: location)
        }
        static func listItems() -> [URL] { AppAlbumCore.listItems() }
        static func exportToSystem(url: URL) async throws {
            try await AppAlbumCore.exportToSystem(url: url)
        }
    }
}
