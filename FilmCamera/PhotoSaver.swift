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
            // 方向原样保留：直通原文件像素未转正，强制=1 会转错
            var maker = (props[kCGImagePropertyMakerAppleDictionary]
                            as? [String: Any]) ?? [:]
            maker["17"] = id
            props[kCGImagePropertyMakerAppleDictionary] = maker
            // 带 gain map 时提高重编码质量：基底+gain map 每
            // 重编码一代都损耗一分 HDR 峰值，0.98 减小代际损耗
            props[kCGImageDestinationLossyCompressionQuality] =
                0.98
            // 重编码默认丢 gain map（HDR 高亮随之消失），显式保留
            props[kCGImageDestinationPreserveGainMap] = true
            CGImageDestinationAddImageFromSource(dest, source, index,
                                                 props as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest), out.length > 0 else { return data }
        return out as Data
    }

    /// 给配对视频写 content identifier（透传导出不重编码画面）；
    /// 原有 metadata（创建时间/机型/位置/软件）全部保留，只
    /// 覆盖 content.identifier 一项（still-image-time 定时轨道透传保留）——旧版
    /// exporter.metadata 只写这两项，把录制时写的创建时间/
    /// 机型/位置全冲掉。失败返回原 URL，调用方必须比对
    /// 返回值与入参：相同即没写成，静图不能单独带新标识。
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
        // still-image-time 是独立定时轨道，透传导出原样
        // 保留，不再写顶层同名项（GPT 审查 P0）
        let existing = (try? await asset.load(.metadata)) ?? []
        exporter.metadata = mergedMovieMetadata(
            existing: existing, overrides: [idItem])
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

    /// 图片是否带 HDR gain map（legacy Apple 或 ISO 21496-1
    /// 辅助图任一存在）。重编码质量/保 HDR 决策用。
    static func hasGainMap(_ source: CGImageSource) -> Bool {
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil {
            return true
        }
        if #available(iOS 18.0, *) {
            return CGImageSourceCopyAuxiliaryDataInfoAtIndex(
                source, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil
        }
        return false
    }

    /// 读已有 Live 配对标识（MakerApple 17）：系统原文件
    /// 自带，与配对视频一致时导出复用，不重编码不转码。
    static func liveIdentifier(from data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let maker = props[kCGImagePropertyMakerAppleDictionary]
                as? [String: Any],
              let id = maker["17"] as? String, !id.isEmpty
        else { return nil }
        return id
    }

    /// 合并视频 metadata：保留 existing 全部项，overrides
    /// 按 (keySpace,key)/identifier 覆盖同名项。导出器写
    /// exporter.metadata 是整体替换，不合并就会丢创建时间/
    /// 机型/位置（Live 重写、胶片转码都走这里）。
    static func mergedMovieMetadata(
        existing: [AVMetadataItem],
        overrides: [AVMetadataItem]) -> [AVMetadataItem] {
        func identity(_ item: AVMetadataItem) -> String {
            if let identifier = item.identifier {
                return "id:\(identifier.rawValue)"
            }
            return "\(item.keySpace?.rawValue ?? "")|"
                + "\(String(describing: item.key))"
        }
        let overrideIDs = Set(overrides.map(identity))
        return existing.filter { !overrideIDs.contains(identity($0)) }
            + overrides
    }

    /// 读配对视频的 Live content identifier（quicktime
    /// content.identifier）；无/读失败返回 nil。导出时与静图
    /// MakerApple 17 比对，不一致必须重写视频或降级，
    /// 不能只给静图写新标识就宣称配对成功。
    static func liveIdentifier(fromMovie url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else {
            return nil
        }
        for item in items {
            let key = (item.key as? String)
                ?? item.identifier?.rawValue
            guard key == "com.apple.quicktime.content.identifier"
                    || (item.identifier?.rawValue.contains(
                        "content.identifier") ?? false)
            else { continue }
            if let value = try? await item.load(.stringValue),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// 读视频创建时间 metadata（common creationDate，
    /// 录制时由 CameraManager 写入）；无返回 nil，调用方
    /// 回退文件修改时间/当前时间，不拿导出时刻冒充拍摄时刻。
    static func creationDate(fromMovie url: URL) async -> Date? {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else {
            return nil
        }
        for item in items
        where item.identifier == .commonIdentifierCreationDate {
            if let date = try? await item.load(.dateValue) {
                return date
            }
            if let text = try? await item.load(.stringValue) {
                let parser = ISO8601DateFormatter()
                if let date = parser.date(from: text) { return date }
            }
        }
        return nil
    }

    /// 从拍摄元数据字典读 Live 标识（MakerApple 17）：
    /// 系统 Live 原图 metadata 自带，处理成片保存时靠它
    /// 把同一标识写回静图，与配对视频保持一致。
    static func liveIdentifier(
        fromMetadata metadata: [String: Any]?) -> String? {
        guard let metadata else { return nil }
        let maker = normalizedKeys(
            metadata[kCGImagePropertyMakerAppleDictionary as String])
        if let id = maker["17"] as? String, !id.isEmpty { return id }
        return nil
    }

    // MARK: 拍摄信息（统一解析/格式化，相册信息卡/编辑页/水印共用）

    /// 一张照片的拍摄信息：相机/镜头/焦距/光圈/快门/ISO/
    /// EV/时间/地点/滤镜。所有 UI 只读这个结构，不再各自
    /// 解析 EXIF 字典（旧版各处解析口径不一、合成 Live
    /// 静图干脆无参数）。字段缺失为 nil，格式化文本随之缺项，
    /// 不编造数值。
    struct ShootingInfo {
        var make: String?
        var model: String?
        var lensMake: String?
        var lensModel: String?
        var focalLengthMM: Double?
        var focalLength35MM: Double?
        var fNumber: Double?
        var exposureTimeSeconds: Double?
        var iso: Double?
        var exposureBiasEV: Double?
        var dateTimeOriginal: Date?
        var pixelWidth: Int?
        var pixelHeight: Int?
        var filterName: String?
        var latitude: Double?
        var longitude: Double?

        var cameraLine: String {
            [make, model, lensModel]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        }
        var focalText: String? {
            // 旧成片可能带 65535 哨兵焦距，超界不显示
            guard let focal = focalLength35MM ?? focalLengthMM,
                  focal > 0, focal <= 400 else { return nil }
            return "\(Int(focal.rounded()))mm"
        }
        var apertureText: String? {
            guard let fNumber, fNumber > 0 else { return nil }
            return String(format: "ƒ/%.1f", fNumber)
        }
        var shutterText: String? {
            guard let t = exposureTimeSeconds, t > 0 else {
                return nil
            }
            if t >= 1 {
                return String(format: "%.1f\"", t)
            }
            return "1/\(Int((1 / t).rounded()))"
        }
        var isoText: String? {
            guard let iso, iso > 0 else { return nil }
            return "ISO \(Int(iso.rounded()))"
        }
        var evText: String? {
            guard let ev = exposureBiasEV, abs(ev) > 0.01 else {
                return nil
            }
            return String(format: "%+.1fEV", ev)
        }
        /// 参数一行：24mm · ƒ/1.8 · 1/125 · ISO 100 · +0.3EV
        var summaryLine: String {
            [focalText, apertureText, shutterText, isoText, evText]
                .compactMap { $0 }
                .joined(separator: " · ")
        }
    }

    /// 从拍摄元数据字典（AVCapturePhoto.metadata 或
    /// imageProperties 读回）解析拍摄信息。
    static func shootingInfo(
        fromMetadata metadata: [String: Any]?) -> ShootingInfo {
        var info = ShootingInfo()
        guard let metadata else { return info }
        let tiff = normalizedKeys(
            metadata[kCGImagePropertyTIFFDictionary as String])
        let exif = normalizedKeys(
            metadata[kCGImagePropertyExifDictionary as String])
        let gps = normalizedKeys(
            metadata[kCGImagePropertyGPSDictionary as String])
        func text(_ dict: [String: Any], _ key: CFString) -> String? {
            let value = dict[key as String] as? String
            return (value?.isEmpty ?? true) ? nil : value
        }
        func number(_ dict: [String: Any],
                    _ key: CFString) -> Double? {
            (dict[key as String] as? NSNumber)?.doubleValue
        }
        info.make = text(tiff, kCGImagePropertyTIFFMake)
        info.model = text(tiff, kCGImagePropertyTIFFModel)
        info.lensMake = text(exif, kCGImagePropertyExifLensMake)
        info.lensModel = text(exif, kCGImagePropertyExifLensModel)
        info.focalLengthMM = number(exif, kCGImagePropertyExifFocalLength)
        info.focalLength35MM = number(
            exif, kCGImagePropertyExifFocalLenIn35mmFilm)
        info.fNumber = number(exif, kCGImagePropertyExifFNumber)
        info.exposureTimeSeconds = number(
            exif, kCGImagePropertyExifExposureTime)
        if let ratings = exif[kCGImagePropertyExifISOSpeedRatings
                                as String] as? [Any],
           let first = ratings.first as? NSNumber {
            info.iso = first.doubleValue
        } else {
            info.iso = number(exif, kCGImagePropertyExifISOSpeedRatings)
        }
        info.exposureBiasEV = number(
            exif, kCGImagePropertyExifExposureBiasValue)
        info.pixelWidth = (metadata[kCGImagePropertyPixelWidth
                                      as String] as? NSNumber)?.intValue
            ?? number(exif, kCGImagePropertyExifPixelXDimension)
                .map(Int.init)
        info.pixelHeight = (metadata[kCGImagePropertyPixelHeight
                                       as String] as? NSNumber)?.intValue
            ?? number(exif, kCGImagePropertyExifPixelYDimension)
                .map(Int.init)
        info.filterName = text(exif, kCGImagePropertyExifUserComment)
            ?? text(tiff, kCGImagePropertyTIFFImageDescription)
        if let lat = number(gps, kCGImagePropertyGPSLatitude) {
            info.latitude = text(gps, kCGImagePropertyGPSLatitudeRef)
                == "S" ? -abs(lat) : abs(lat)
        }
        if let lon = number(gps, kCGImagePropertyGPSLongitude) {
            info.longitude = text(gps, kCGImagePropertyGPSLongitudeRef)
                == "W" ? -abs(lon) : abs(lon)
        }
        if let stamp = text(exif, kCGImagePropertyExifDateTimeOriginal)
            ?? text(tiff, kCGImagePropertyTIFFDateTime) {
            info.dateTimeOriginal = parseEXIFDate(stamp)
        }
        return info
    }

    /// 从图片数据解析拍摄信息（相册文件直读，不经注册表副作用）。
    static func shootingInfo(from data: Data) -> ShootingInfo {
        guard let source = CGImageSourceCreateWithData(
                data as CFData, nil)
        else { return ShootingInfo() }
        return shootingInfo(from: source)
    }

    /// 从文件 URL 解析拍摄信息（续批二十）：CGImageSource
    /// 按需读元数据，不把 24/48MP 原图整张读入内存；
    /// 相册信息卡左右滑走这里，与数据版同一解析口径。
    static func shootingInfo(fromURL url: URL) -> ShootingInfo {
        guard let source = CGImageSourceCreateWithURL(
                url as CFURL, nil)
        else { return ShootingInfo() }
        return shootingInfo(from: source)
    }

    /// 从已打开的 CGImageSource 解析（URL/数据两路共用，
    /// 调用方已持有 source 时免重复打开，如信息卡查
    /// gain map 与参数同读一份 properties）。
    static func shootingInfo(
        from source: CGImageSource) -> ShootingInfo {
        guard let props = CGImageSourceCopyPropertiesAtIndex(
                source, 0, nil) as? [CFString: Any]
        else { return ShootingInfo() }
        var metadata: [String: Any] = [:]
        for (key, value) in props {
            metadata[key as String] = value
        }
        return shootingInfo(fromMetadata: metadata)
    }

    /// EXIF 日期 "yyyy:MM:dd HH:mm:ss"（本地时区）解析；
    /// 资产 creationDate 以拍摄时刻为准，不用导出时刻。
    static func parseEXIFDate(_ text: String) -> Date? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return parser.date(from: text)
    }

    /// 拍摄时刻：metadata 的 DateTimeOriginal 优先，
    /// 缺失返回 nil 由调用方决定回退。
    static func creationDate(
        fromMetadata metadata: [String: Any]?) -> Date? {
        shootingInfo(fromMetadata: metadata).dateTimeOriginal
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
        // HEIF/JPEG 原样直通（任何 EXIF 方向）：系统相册与
        // ImageIO 缩略图都认方向元数据，旧版方向≠1 就解码
        // 重编码一代，画质/HDR/P3 全损耗——画质差来源之一。
        if isHEIF(data) { return (data, "HEIC") }
        if data.count > 2, data[0] == 0xFF, data[1] == 0xD8 {
            return (data, "JPG")
        }
        guard let image = CIImage(data: data, options: [
                .applyOrientationProperty: true]),
              image.extent.width > 0, image.extent.height > 0 else {
            return (data, "JPG")
        }
        if let gain = CIImage(data: data, options: [
                .applyOrientationProperty: true,
                .auxiliaryHDRGainMap: true]),
           gain.extent.width > 0, gain.extent.height > 0,
           let heif = FilmProcessor.shared.renderHEIFData(
                image: image, gainMap: gain, quality: 0.98,
                adj: nil) {
            return (heif, "HEIC")
        }
        let quality: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(
                rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.98]
        if let heif = try? FilmProcessor.shared.context.heifRepresentation(
                of: image, format: .RGBA8,
                colorSpace: FilmProcessor.sRGBSpace, options: quality),
           !heif.isEmpty {
            return (heif, "HEIC")
        }
        if let jpeg = try? FilmProcessor.shared.context.jpegRepresentation(
                of: image, colorSpace: FilmProcessor.sRGBSpace,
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


    /// 保存用位置：显式传入（拍摄瞬间）优先，否则取定位跟踪的最新新鲜位置
    private static func effectiveLocation(_ location: CLLocation?) -> CLLocation? {
        location ?? LocationTracker.shared.latestLocation
    }

    // MARK: EXIF GPS 嵌入 / 读取（APP 内相册文件自带地点，导出不丢）

    /// 把 GPS 写进图片数据（JPEG/HEIC）的 EXIF GPS IFD，保留其余元数据
    /// 与方向；无位置/坐标无效/编码失败时原样返回，绝不因写 GPS 丢照片。
    /// 质量 0.98 与成片 renderJPEG 一致，避免二次编码明显掉画质。
    static func embeddingGPS(_ location: CLLocation?, into data: Data) -> Data {
        embeddingMetadata(location: location, userComment: nil, into: data)
    }

    /// 一次重编码同时写 GPS + 滤镜名（EXIF UserComment +
    /// TIFF ImageDescription）：相册上滑信息卡靠它显示
    /// 「哪个滤镜拍的」快速对比，导出系统相册也随文件走。
    /// liveIdentifier 非 nil 时同一次重编码写 Live 配对标识
    /// （MakerApple 17），避免为写标识再重编码一代损耗
    /// 基底与 gain map。都无/编码失败原样返回，绝不因写
    /// 元数据丢照片。
    static func embeddingMetadata(location: CLLocation?,
                                  userComment: String?,
                                  captureMetadata: [String: Any]? = nil,
                                  liveIdentifier: String? = nil,
                                  into data: Data) -> Data {
        // 已写齐的项不再重编码：GPS/滤镜名/Live 标识与文件
        // 现有值一致、EXIF 已有相机/镜头/ISO 时，整段跳过
        // 返回原数据——省 CPU 且零代际损耗。任一项不同
        // 立即按新值写入，不存在缓存旧元数据问题。
        var locationToWrite = location
        if let loc = location, let existing = gpsLocation(from: data),
           abs(existing.coordinate.latitude
               - loc.coordinate.latitude) < 1e-5,
           abs(existing.coordinate.longitude
               - loc.coordinate.longitude) < 1e-5 {
            locationToWrite = nil
        }
        var userCommentToWrite = userComment
        if let comment = userComment,
           Self.userComment(from: data) == comment {
            userCommentToWrite = nil
        }
        var liveIdentifierToWrite = liveIdentifier
        if let ident = liveIdentifier,
           Self.liveIdentifier(from: data) == ident {
            liveIdentifierToWrite = nil
        }
        var captureMetadata = captureMetadata
        if captureMetadata != nil {
            // 短路条件须全项齐（P0）：旧版只查 model/
            // lensModel/iso 三项就整包跳过，缺光圈/快门/
            // MakerApple 时永远补不齐。现要求相机/镜头/
            // ISO/光圈/快门全有且 MakerApple 存在才跳过，
            // 缺任一项走下方只补缺失项的合并（不覆盖已有）
            let existing = shootingInfo(from: data)
            let hasMakerApple = imageProperties(from: data)?[
                kCGImagePropertyMakerAppleDictionary as String] != nil
            // 焦距哨兵/超界（旧 Live 成片 65535）不算齐，
            // 必须走下方清洗/覆盖，不能短路原样返回
            let focalSane = (existing.focalLength35MM ?? 0) <= 400
                && (existing.focalLengthMM ?? 0) <= 400
            // 英文 LensModel（Back Triple Camera 等）不算齐：
            // 必须走下方改写中文镜头名，不能短路原样返回
            let lensChinese = existing.lensModel?
                .contains("摄像头") ?? false
            if existing.model != nil, existing.lensModel != nil,
               existing.iso != nil, existing.fNumber != nil,
               existing.exposureTimeSeconds != nil, hasMakerApple,
               focalSane, lensChinese {
                captureMetadata = nil
            }
        }
        let validLocation = locationToWrite.flatMap {
            CLLocationCoordinate2DIsValid($0.coordinate)
                && $0.horizontalAccuracy >= 0 ? $0 : nil
        }
        let comment = userCommentToWrite?.trimmingCharacters(
            in: .whitespacesAndNewlines)
        // 仅英文镜头名待改写时也要进重编码（无 GPS/滤镜/
        // captureMetadata 时旧 guard 会原样返回英文名）
        let existingLens = shootingInfo(from: data).lensModel
        let lensNeedsChinese = existingLens != nil
            && !(existingLens?.contains("摄像头") ?? true)
        guard validLocation != nil || !(comment?.isEmpty ?? true)
                || !(captureMetadata?.isEmpty ?? true)
                || liveIdentifierToWrite != nil
                || lensNeedsChinese,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) else { return data }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return data }
        var gps: [CFString: Any]?
        if let location = validLocation {
            let coord = location.coordinate
            let utc = DateFormatter()
            utc.locale = Locale(identifier: "en_US_POSIX")
            utc.timeZone = TimeZone(secondsFromGMT: 0)
            utc.dateFormat = "yyyy:MM:dd"
            let dateStamp = utc.string(from: location.timestamp)
            utc.dateFormat = "HH:mm:ss"
            var dict: [CFString: Any] = [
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
                dict[kCGImagePropertyGPSSpeed] = location.speed * 3.6   // m/s -> km/h
                dict[kCGImagePropertyGPSSpeedRef] = "K"
            }
            if location.course >= 0 {
                dict[kCGImagePropertyGPSImgDirection] = location.course
                dict[kCGImagePropertyGPSImgDirectionRef] = "T"
            }
            gps = dict
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
                out as CFMutableData, type, count, nil) else { return data }
        for index in 0..<count {
            var props = (CGImageSourceCopyPropertiesAtIndex(source, index, nil)
                            as? [CFString: Any]) ?? [:]
            // 拍摄元数据写回：成片重编码剥了 EXIF，把 AVCapturePhoto
            // .metadata（或相册原图属性）里的相机/镜头/ISO/焦距/EV/
            // 光圈/快门合并回来，系统相册才不显示「无相机/镜头信息」。
            // 只补缺失项，不覆盖目标图已有值；方向/尺寸类键不带回。
            var tiff = (props[kCGImagePropertyTIFFDictionary]
                            as? [CFString: Any]) ?? [:]
            var exif = (props[kCGImagePropertyExifDictionary]
                            as? [CFString: Any]) ?? [:]
            if let captureMetadata {
                let src = normalizedKeys(captureMetadata)
                for (k, v) in normalizedKeys(
                        src[kCGImagePropertyTIFFDictionary as String])
                where tiff[k as CFString] == nil
                    && k != (kCGImagePropertyTIFFOrientation as String) {
                    tiff[k as CFString] = v
                }
                // 拍摄参数键以 captureMetadata 为权威覆盖：
                // 成片渲染文件可能自带错误值（如 Live 帧
                // 渲染出的 FocalLenIn35mmFilm=65535、
                // LensModel=Back Camera），只补缺失会把
                // 错值留到系统相册。captureMetadata 来源
                // 是 AVCapturePhoto.metadata / 按下瞬间
                // device 状态 / 相册原图属性，覆盖同键
                // 不丢真值；其余 EXIF 键仍只补缺失。
                let authoritativeKeys: Set<String> = [
                    kCGImagePropertyExifLensMake as String,
                    kCGImagePropertyExifLensModel as String,
                    kCGImagePropertyExifFocalLength as String,
                    kCGImagePropertyExifFocalLenIn35mmFilm as String,
                    kCGImagePropertyExifFNumber as String,
                    kCGImagePropertyExifApertureValue as String,
                    kCGImagePropertyExifISOSpeedRatings as String,
                    kCGImagePropertyExifExposureTime as String,
                    kCGImagePropertyExifShutterSpeedValue as String,
                    kCGImagePropertyExifExposureBiasValue as String,
                ]
                for (k, v) in normalizedKeys(
                        src[kCGImagePropertyExifDictionary as String])
                where exif[k as CFString] == nil
                    || authoritativeKeys.contains(k) {
                    exif[k as CFString] = v
                }
                if props[kCGImagePropertyMakerAppleDictionary] == nil,
                   let maker = src[kCGImagePropertyMakerAppleDictionary
                                    as String] {
                    props[kCGImagePropertyMakerAppleDictionary] = maker
                }
            }
            // 焦距类型归一化：SHORT 键只留整数（小数
            // Double 会被 ImageIO 写成 65535），物理
            // 焦距与等效焦距超界/哨兵值直接删除，
            // 宁缺勿错（相册不再显示 65535 mm）
            if let focal35 = (exif[
                    kCGImagePropertyExifFocalLenIn35mmFilm]
                    as? NSNumber)?.doubleValue {
                if focal35 > 0, focal35 <= 400 {
                    exif[kCGImagePropertyExifFocalLenIn35mmFilm] =
                        Int(focal35.rounded())
                } else {
                    exif.removeValue(
                        forKey: kCGImagePropertyExifFocalLenIn35mmFilm)
                }
            }
            if let focal = (exif[
                    kCGImagePropertyExifFocalLength]
                    as? NSNumber)?.doubleValue,
               !(focal > 0 && focal <= 400) {
                exif.removeValue(
                    forKey: kCGImagePropertyExifFocalLength)
            }
            // 中文镜头名（Fu 定版）：系统 AVCapturePhoto
            // .metadata 的 LensModel 是英文（iPhone 16 Pro
            // back triple camera 6.765mm f/1.78），相册显示
            // Back Triple Camera；改写「主摄像头 24mm
            // f/1.78」式原样显示。基础等效焦距由物理焦距
            // 判定（主摄 ~6.8mm->24/超广 ~2.2->13/前置
            // ~2.7->23/长焦 >8 用等效焦距），2/5x 数码
            // 变焦不改镜头名，有效焦距仍在 FocalLen35。
            if let lens = exif[kCGImagePropertyExifLensModel]
                as? String, !lens.contains("摄像头") {
                exif[kCGImagePropertyExifLensModel] =
                    chineseLensModel(
                        existing: lens,
                        focal35: (exif[
                            kCGImagePropertyExifFocalLenIn35mmFilm]
                            as? NSNumber)?.doubleValue,
                        physical: (exif[
                            kCGImagePropertyExifFocalLength]
                            as? NSNumber)?.doubleValue,
                        fNumber: (exif[kCGImagePropertyExifFNumber]
                            as? NSNumber)?.doubleValue)
            }
            // 相机信息兜底：metadata 缺 Make/Model 时补本机，
            // 至少系统相册不显示「无相机信息」
            if tiff[kCGImagePropertyTIFFMake] == nil {
                tiff[kCGImagePropertyTIFFMake] = "Apple"
            }
            if tiff[kCGImagePropertyTIFFModel] == nil {
                tiff[kCGImagePropertyTIFFModel] = deviceModelName()
            }
            if tiff[kCGImagePropertyTIFFSoftware] == nil {
                tiff[kCGImagePropertyTIFFSoftware] = "Lumen Film"
            }
            if exif[kCGImagePropertyExifLensModel] != nil,
               exif[kCGImagePropertyExifLensMake] == nil {
                exif[kCGImagePropertyExifLensMake] = "Apple"
            }
            if exif[kCGImagePropertyExifDateTimeOriginal] == nil {
                let fmt = DateFormatter()
                fmt.locale = Locale(identifier: "en_US_POSIX")
                fmt.dateFormat = "yyyy:MM:dd HH:mm:ss"
                exif[kCGImagePropertyExifDateTimeOriginal] =
                    fmt.string(from: Date())
            }
            if tiff[kCGImagePropertyTIFFDateTime] == nil {
                tiff[kCGImagePropertyTIFFDateTime] =
                    exif[kCGImagePropertyExifDateTimeOriginal]
            }
            if exif[kCGImagePropertyExifDateTimeDigitized] == nil {
                exif[kCGImagePropertyExifDateTimeDigitized] =
                    exif[kCGImagePropertyExifDateTimeOriginal]
            }
            // 裁切后像素尺寸以成片为准，防 EXIF 尺寸与实际不符
            if let w = props[kCGImagePropertyPixelWidth] {
                exif[kCGImagePropertyExifPixelXDimension] = w
            }
            if let h = props[kCGImagePropertyPixelHeight] {
                exif[kCGImagePropertyExifPixelYDimension] = h
            }
            // 方向以文件自身为准原样保留：处理成片像素已转正且
            // 方向=1/缺失，直通原文件方向在 EXIF 里。旧版强制
            // =1 会把直通原文件转错 90°。缺失时补 1。
            if props[kCGImagePropertyOrientation] == nil {
                props[kCGImagePropertyOrientation] = 1
            }
            if tiff[kCGImagePropertyTIFFOrientation] == nil {
                tiff[kCGImagePropertyTIFFOrientation] =
                    props[kCGImagePropertyOrientation]
            }
            if let comment, !comment.isEmpty {
                tiff[kCGImagePropertyTIFFImageDescription] = comment
                exif[kCGImagePropertyExifUserComment] = comment
            }
            if !exif.isEmpty {
                props[kCGImagePropertyExifDictionary] = exif
            }
            props[kCGImagePropertyTIFFDictionary] = tiff
            if let gps {
                props[kCGImagePropertyGPSDictionary] = gps
            }
            if let liveIdentifier = liveIdentifierToWrite {
                var maker = (props[kCGImagePropertyMakerAppleDictionary]
                                as? [String: Any]) ?? [:]
                maker["17"] = liveIdentifier
                props[kCGImagePropertyMakerAppleDictionary] = maker
            }
            // 带 gain map 时提高重编码质量，减小 HDR 代际损耗
            props[kCGImageDestinationLossyCompressionQuality] =
                0.98
            // 重编码默认丢 gain map（HDR 高亮随之消失），显式保留
            props[kCGImageDestinationPreserveGainMap] = true
            CGImageDestinationAddImageFromSource(dest, source, index,
                                                 props as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest), out.length > 0 else { return data }
        return out as Data
    }

    /// 英文 LensModel -> 中文镜头名：按原名关键词分
    /// 前置/超广角/长焦/主摄，基础等效焦距优先由物理
    /// 焦距吸附原生档位，缺物理焦距时用等效焦距，
    /// 光圈有值才拼 f/，不编造参数。
    private static func chineseLensModel(
        existing: String, focal35: Double?,
        physical: Double?, fNumber: Double?) -> String {
        let lower = existing.lowercased()
        let name: String
        let baseMM: Int
        if lower.contains("front") || lower.contains("truedepth") {
            name = "前置摄像头"; baseMM = 23
        } else if lower.contains("ultra") {
            name = "超广角摄像头"; baseMM = 13
        } else if lower.contains("telephoto") {
            name = "长焦摄像头"
            baseMM = focal35.map { Int($0.rounded()) } ?? 0
        } else {
            // back triple/dual/wide 一律主摄；物理焦距
            // ~2.2 是超广角（原名未带 ultra 时兜底判定）
            if let physical, physical > 0, physical < 2.5 {
                name = "超广角摄像头"; baseMM = 13
            } else if let physical, physical > 8 {
                name = "长焦摄像头"
                baseMM = focal35.map { Int($0.rounded()) } ?? 0
            } else {
                name = "主摄像头"; baseMM = 24
            }
        }
        var lens = name
        if baseMM > 0 { lens += " \(baseMM)mm" }
        if let fNumber, fNumber > 0 {
            let text = String(format: "%.2f", fNumber)
                .replacingOccurrences(of: "0+$", with: "",
                                      options: .regularExpression)
                .replacingOccurrences(of: "\\.$", with: "",
                                      options: .regularExpression)
            lens += " f/\(text)"
        }
        return lens
    }

    /// 元数据字典键归一化为 String（AVCapturePhoto.metadata 是
    /// [String: Any]，ImageIO 属性是 [CFString: Any]，统一后合并）。
    private static func normalizedKeys(_ value: Any?) -> [String: Any] {
        if let dict = value as? [String: Any] { return dict }
        if let dict = value as? [CFString: Any] {
            return Dictionary(uniqueKeysWithValues:
                dict.map { ($0.key as String, $0.value) })
        }
        if let dict = value as? NSDictionary {
            var out: [String: Any] = [:]
            for (k, v) in dict { out[String(describing: k)] = v }
            return out
        }
        return [:]
    }

    /// 本机营销型号名（相册按此映射镜头显示）
    private static func deviceModelName() -> String {
        let id = deviceModelIdentifier()
        let names: [String: String] = [
            "iPhone17,1": "iPhone 16 Pro",
            "iPhone17,2": "iPhone 16 Pro Max",
            "iPhone17,3": "iPhone 16",
            "iPhone17,4": "iPhone 16 Plus",
            "iPhone16,1": "iPhone 15 Pro",
            "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone15,4": "iPhone 15",
            "iPhone15,5": "iPhone 15 Plus",
            "iPhone15,2": "iPhone 14 Pro",
            "iPhone15,3": "iPhone 14 Pro Max",
        ]
        return names[id] ?? id
    }

    /// 本机型号标识（如 iPhone17,1），EXIF Model 兜底用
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

    /// 读图片全部属性为 [String: Any]（含 EXIF/TIFF 子字典），
    /// 相册图进编辑/导出归一化后靠它把相机镜头参数写回新成片。
    /// 副作用：HEIF/JPEG 图的 gain map 登记到 FilmProcessor
    /// 注册表——相册图进编辑页时靠它在编辑保存时把 HDR 带回
    /// 新成片（编辑保存链路本身不传 gain map）；无 gain map
    /// 时登记清除，防上一张串图。DNG 不触碰注册表。
    static func imageProperties(from data: Data) -> [String: Any]? {
        registerHDRGainMap(from: data)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any] else { return nil }
        var out: [String: Any] = [:]
        for (k, v) in props {
            if let sub = v as? [CFString: Any] {
                out[k as String] = normalizedKeys(sub as Any)
            } else {
                out[k as String] = v
            }
        }
        return out
    }

    /// 把图片数据里的 gain map 登记到 FilmProcessor（见
    /// imageProperties 说明）。基底 extent 以方向应用后的
    /// 解码尺寸为准，与编辑页底图 extent 对齐匹配。
    private static func registerHDRGainMap(from data: Data) {
        let isJPEG = data.count > 2 && data[0] == 0xFF && data[1] == 0xD8
        guard isHEIF(data) || isJPEG else { return }
        let base = CIImage(data: data, options: [
            .applyOrientationProperty: true])
        let gain = CIImage(data: data, options: [
            .applyOrientationProperty: true,
            .auxiliaryHDRGainMap: true])
        if let base, let gain,
           base.extent.width > 0, base.extent.height > 0,
           gain.extent.width > 0, gain.extent.height > 0 {
            FilmProcessor.shared.registerHDRGainMap(
                gain.settingStringProperties(gain.properties),
                baseExtent: base.extent,
                headroom: FilmProcessor.hdrHeadroom(from: data))
        } else {
            FilmProcessor.shared.registerHDRGainMap(
                nil, baseExtent: .zero, headroom: 0)
        }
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

    /// 读回滤镜名（embeddingMetadata 写的 EXIF UserComment，
    /// 回退 TIFF ImageDescription）；旧照片没写过返回 nil。
    static func userComment(from data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any] else { return nil }
        if let exif = props[kCGImagePropertyExifDictionary]
            as? [CFString: Any],
           let text = exif[kCGImagePropertyExifUserComment] as? String,
           !text.isEmpty {
            return text
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary]
            as? [CFString: Any],
           let text = tiff[kCGImagePropertyTIFFImageDescription] as? String,
           !text.isEmpty {
            return text
        }
        return nil
    }

    /// 保存胶片处理后的静态图；如有 Live 视频，先把视频也套同一胶片管线再成对保存，
    /// 这样长按 Live Photo 时动态部分与静态图影调一致。
    /// RAW 模式保存两张独立资产：一张带胶片模拟的成片，一张原始 RAW
    /// （不带任何胶片效果、数据原样写入），相册里两张都可见、可各自后期。
    /// 普通格式 rawData 为 nil，只存胶片成片一张。
    static func save(stillJPEG: Data, liveMovieURL: URL?,
                     stock: FilmStock, adj: FilmAdjustments, cubeLUT: CubeLUT?,
                     rawData: Data? = nil, location: CLLocation? = nil,
                     metadata: [String: Any]? = nil) async throws {
        // 成片归一化（方向转正 + HEIF 优先）；RAW 原片不转码、EXIF 原样
        let still = normalizedStill(stillJPEG)
        let saveLocation = effectiveLocation(location)
        var processedMovie: URL? = nil
        if let liveMovieURL {
            processedMovie = try? await processMovie(
                url: liveMovieURL, stock: stock, adj: adj,
                cubeLUT: cubeLUT, location: saveLocation)
        }
        // 原生文件名：成片 IMG_XXXX.HEIC（回退 JPG），Live 配对 IMG_XXXX.MOV，
        // RAW 原片 IMG_XXXX.DNG（同基名配对，一眼对应）
        let base = nextBaseFilename()
        let liveID = UUID().uuidString
        var pairedMovie: URL? = nil
        if let movie = processedMovie ?? liveMovieURL {
            pairedMovie = await movieWithLiveIdentifier(movie, id: liveID)
        }
        // 归一化重编码剥 EXIF：相机/镜头/ISO/焦距/EV/光圈/快门
        // 写回；Live 标识同一次重编码写入，少一代损耗 HDR。
        // 重编码是 CPU 活，放 detached 不占协作线程池/主线程，
        // 保存期间预览与 UI 不卡。
        let embedLiveID = pairedMovie == nil ? nil : liveID
        let stillData = await Task.detached(priority: .userInitiated) {
            embeddingMetadata(
                location: saveLocation, userComment: nil,
                captureMetadata: metadata,
                liveIdentifier: embedLiveID,
                into: still.data)
        }.value
        defer {
            if let pairedMovie, pairedMovie != processedMovie,
               pairedMovie != liveMovieURL {
                try? FileManager.default.removeItem(at: pairedMovie)
            }
            // 清理临时 Live 文件，避免 tmp 堆积占空间
            if let processedMovie { try? FileManager.default.removeItem(at: processedMovie) }
            if let liveMovieURL { try? FileManager.default.removeItem(at: liveMovieURL) }
        }
        let captureDate = creationDate(fromMetadata: metadata) ?? Date()
        try await PHPhotoLibrary.shared().performChanges {
            // 第一张：带胶片模拟的成片（+ Live 配对视频）
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = captureDate
            request.location = saveLocation   // GPS 进相册资产（地图/地点可见）
            request.addResource(with: .photo, data: stillData,
                                options: options(filename: "\(base).\(still.fileExtension)"))
            if let movie = pairedMovie {
                let movieOptions = options(filename: "\(base).MOV")
                movieOptions.shouldMoveFile = false
                request.addResource(with: .pairedVideo, fileURL: movie, options: movieOptions)
            }
            // 第二张：原始 RAW 原片，独立资产，不套任何效果
            if let rawData {
                let rawRequest = PHAssetCreationRequest.forAsset()
                rawRequest.creationDate = captureDate
                rawRequest.location = saveLocation
                rawRequest.addResource(with: .photo, data: rawData,
                                       options: options(filename: "\(base).DNG"))
            }
        }
    }

    /// 保存原始视频（视频模式录制，不套胶片），原生文件名 IMG_XXXX.MOV
    static func saveVideo(url: URL, location: CLLocation? = nil) async throws {
        let base = nextBaseFilename()
        // 录制时写进文件的创建时间/位置优先：资产时刻=
        // 按下录制时刻，不是保存完成时刻
        var saveLocation = effectiveLocation(location)
        if saveLocation == nil {
            saveLocation = await AppAlbumCore.movieLocation(url: url)
        }
        let captureDate = await creationDate(fromMovie: url) ?? Date()
        defer { try? FileManager.default.removeItem(at: url) }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = captureDate
            request.location = saveLocation
            let opts = options(filename: "\(base).MOV")
            opts.shouldMoveFile = false
            request.addResource(with: .video, fileURL: url, options: opts)
        }
    }

    static func saveStill(jpeg: Data, location: CLLocation? = nil,
                          metadata: [String: Any]? = nil) async throws {
        let base = nextBaseFilename()
        let still = normalizedStill(jpeg)
        let saveLocation = effectiveLocation(location)
        let stillData = await Task.detached(priority: .userInitiated) {
            embeddingMetadata(location: saveLocation,
                              userComment: nil,
                              captureMetadata: metadata,
                              into: still.data)
        }.value
        let captureDate = creationDate(fromMetadata: metadata) ?? Date()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = captureDate
            request.location = saveLocation
            request.addResource(with: .photo, data: stillData,
                                options: options(filename: "\(base).\(still.fileExtension)"))
        }
    }

    /// 清除缓存：临时 Live/导出文件（设置页「清除缓存」），
    /// 含编辑页 live-edit- 临时配对视频，返回清理字节数
    @discardableResult
    static func clearCache() -> Int64 {
        var freed: Int64 = 0
        let tmp = FileManager.default.temporaryDirectory
        let items = (try? FileManager.default.contentsOfDirectory(
            at: tmp, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        for url in items where url.lastPathComponent.hasPrefix("live-")
            || url.lastPathComponent.hasPrefix("live-edit-")
            || url.lastPathComponent.hasPrefix("live-film-")
            || url.lastPathComponent.hasPrefix("video-") {
            freed += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            try? FileManager.default.removeItem(at: url)
        }
        return freed
    }

    /// 用 AVVideoComposition + CoreImage 对 Live 视频逐帧套胶片管线并导出
    static func processMovie(url: URL, stock: FilmStock,
                             adj: FilmAdjustments, cubeLUT: CubeLUT?,
                             location: CLLocation? = nil) async throws -> URL {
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
        // 保留原片段全部 metadata（创建时间/机型/软件/Live
        // 标识），位置以拍摄定格优先、最新定位兜底覆盖写入；
        // 旧版只写位置一项，创建时间/机型全丢
        var overrides: [AVMetadataItem] = []
        if let loc = location ?? LocationTracker.shared.latestLocation {
            let item = AVMutableMetadataItem()
            item.identifier = .commonIdentifierLocation
            item.keySpace = .common
            item.value = loc.iso6709String as NSString
            overrides.append(item)
        }
        let existing = (try? await asset.load(.metadata)) ?? []
        exporter.metadata = mergedMovieMetadata(
            existing: existing, overrides: overrides)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { cont.resume() }
        }
        if exporter.status == .completed { return outURL }
        throw exporter.error ?? NSError(domain: "FilmCamera", code: 3)
    }
}

// MARK: - APP 内相册（Documents/AppAlbum）

/// APP 内相册实现核：成片先落 App 沙盒，UI 浏览/编辑后再决定是否
/// 导出系统相册。文件命名与系统一致 IMG_XXXX（序号持久化递增，
/// Fu 2026-12-27：旧 IMG_时间戳 与系统不一致），RAW/Live 同基名
/// 配对：IMG_0001.HEIC（或 .JPG）+ 同名 .DNG / .MOV，导出系统
/// 相册沿用同名。旧时间戳文件仍可列出（按修改时间排序混排）。
/// 顶层 AppAlbum 与 PhotoSaver.AppAlbum 两个入口共用此实现。

/// 光圈深度 sidecar（非破坏编辑包）：拍摄原文件 + 深度/
/// 抠图 PNG（降采样）+ 光学参数（ƒ/焦点/等效焦距），随
/// APP 相册同基名保存，编辑页读回重调光圈/焦点，保存时
/// 原图与深度原样带回不被成片覆盖；无 sidecar 的照片
/// 编辑页明示无深度数据，不假装可调。
/// 深度存储：视差按最大值归一化进 8-bit PNG，depthMax
/// 记录真实最大值，读回乘回真实视差（旧版 ×2.2 钳制存
/// 法读回除 2.2 兼容）；matte 不缩放直存。
struct DepthSidecar: Codable {
    var aperture: Double
    var focusX: Double?
    var focusY: Double?
    var depthPNG: Data?
    var mattePNG: Data?
    /// v2 新增（旧 sidecar 无此字段，解码为 nil 兼容）
    var version: Int?
    var focalLengthMM: Double?
    var depthMax: Double?
    var originalData: Data?

    /// 从拍摄 metadata 读等效焦距（EXIF 35mm），无则 24
    static func focalLengthMM(fromMetadata metadata: [String: Any])
        -> Double {
        let exif = metadata[kCGImagePropertyExifDictionary as String]
            as? [String: Any]
        let value = (exif?[kCGImagePropertyExifFocalLenIn35mmFilm
                           as String] as? NSNumber)?.doubleValue
        return (value ?? 0) > 0 ? value! : 24
    }

    static func make(aperture: Double, focus: CGPoint?,
                     depth: CIImage?, matte: CIImage?,
                     focalLengthMM: Double = 24,
                     originalData: Data? = nil) -> Data? {
        func downsampled(_ image: CIImage) -> CIImage? {
            guard image.extent.width > 0,
                  image.extent.height > 0 else { return nil }
            var img = image
            if img.extent.width > 768 {
                let s = 768 / img.extent.width
                img = img.transformed(
                    by: CGAffineTransform(scaleX: s, y: s))
            }
            return img
        }
        func png(_ image: CIImage) -> Data? {
            guard let cg = FilmProcessor.shared.context.createCGImage(
                image, from: image.extent) else { return nil }
            return UIImage(cgImage: cg).pngData()
        }
        var depthData: Data?
        var depthMax: Double?
        if let depth, let small = downsampled(depth) {
            // 采样最大值做归一化（96 宽），保相对视差精度
            let e = small.extent
            let w = 96, h = max(1, Int(96 * e.height / e.width))
            let probe = small.transformed(by: CGAffineTransform(
                scaleX: CGFloat(w) / e.width,
                y: CGFloat(h) / e.height))
            var px = [Float](repeating: 0, count: w * h)
            FilmProcessor.shared.context.render(
                probe, toBitmap: &px, rowBytes: w * 4,
                bounds: CGRect(x: 0, y: 0, width: w, height: h),
                format: .Rf, colorSpace: nil)
            let maxV = px.filter { $0.isFinite && $0 > 0 }.max() ?? 0
            if maxV > 0 {
                depthMax = Double(maxV)
                let inv = CGFloat(1 / maxV)
                let normalized = small.applyingFilter(
                    "CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: inv, y: 0, z: 0, w: 0),
                        "inputGVector": CIVector(x: inv, y: 0, z: 0, w: 0),
                        "inputBVector": CIVector(x: inv, y: 0, z: 0, w: 0),
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
                depthData = png(normalized)
            }
        }
        let matteData = matte.flatMap { downsampled($0) }
            .flatMap { png($0) }
        guard depthData != nil || matteData != nil else { return nil }
        let side = DepthSidecar(
            aperture: aperture,
            focusX: focus.map { Double($0.x) },
            focusY: focus.map { Double($0.y) },
            depthPNG: depthData, mattePNG: matteData,
            version: 2, focalLengthMM: focalLengthMM,
            depthMax: depthMax,
            // 原图只在光圈开时存（非破坏重调才需要），
            // 关光圈不占双倍空间
            originalData: aperture < 15.9 ? originalData : nil)
        return try? JSONEncoder().encode(side)
    }

    static func load(forAlbumURL url: URL) -> DepthSidecar? {
        let sideURL = url.deletingPathExtension()
            .appendingPathExtension("depth.json")
        guard let data = try? Data(contentsOf: sideURL) else {
            return nil
        }
        return try? JSONDecoder().decode(DepthSidecar.self, from: data)
    }

    var depthImage: CIImage? {
        guard let raw = depthPNG.flatMap({ CIImage(data: $0) })
        else { return nil }
        // 乘回真实视差：v2 用 depthMax，旧版除 2.2 还原
        let scale = CGFloat(depthMax ?? (1.0 / 2.2))
        return raw.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: scale, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: scale, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
    }
    var matteImage: CIImage? {
        mattePNG.flatMap { CIImage(data: $0) }
    }
    var focusPoint: CGPoint? {
        guard let focusX, let focusY else { return nil }
        return CGPoint(x: focusX, y: focusY)
    }
}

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
    /// location（拍摄瞬间位置）+ filterName（滤镜名）写入主图 EXIF，
    /// 导出系统相册/上滑信息卡读回；只认显式传入、不回退最新定位，
    /// 免得编辑旧图盖上当前位置。任一步失败回滚已写文件，不留半套。
    static func save(jpeg: Data, rawData: Data?, liveMovieURL: URL?,
                     location: CLLocation? = nil,
                     filterName: String? = nil,
                     metadata: [String: Any]? = nil,
                     liveContentIdentifier: String? = nil,
                     depthSidecar: Data? = nil) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        let dir = directory
        // 系统命名 IMG_XXXX：序号与系统导出共用计数器递增不重名；
        // 撞上已有文件（恢复备份等）继续取下一个序号
        var base = PhotoSaver.nextBaseFilename()
        while FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(base + ".JPG").path)
            || FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(base + ".HEIC").path) {
            base = PhotoSaver.nextBaseFilename()
        }
        let stillURL = dir.appendingPathComponent(
            base + (PhotoSaver.isHEIF(jpeg) ? ".HEIC" : ".JPG"))
        var written: [URL] = []
        // Live 配对标识定版：调用方传入（合成 Live 生成的
        // UUID / 系统 Live 的 MakerApple 17）优先，其次从
        // metadata/静图自身读回；都没有才新生成——新生成的
        // 标识此刻只写进静图，配对视频在导出系统相册时
        // 按静图标识重写对齐（exportToSystem 校验比对），
        // APP 内相册靠同基名配对不依赖标识。静图已带同一
        // 标识时不传，避免为写标识白重编码一代损 HDR。
        let liveID: String? = liveMovieURL == nil ? nil
            : (liveContentIdentifier
               ?? PhotoSaver.liveIdentifier(fromMetadata: metadata)
               ?? PhotoSaver.liveIdentifier(from: jpeg)
               ?? UUID().uuidString)
        let embedLiveID = liveID.flatMap {
            $0 == PhotoSaver.liveIdentifier(from: jpeg) ? nil : $0
        }
        do {
            // 地点+滤镜名+Live 标识随文件走：同一次重编码
            // 嵌入主图 EXIF（都无时原样写）
            try PhotoSaver.embeddingMetadata(
                    location: location, userComment: filterName,
                    captureMetadata: metadata,
                    liveIdentifier: embedLiveID, into: jpeg)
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
            if let depthSidecar {
                // 光圈深度 sidecar（JSON+PNG base64，见
                // DepthSidecar）：拍后编辑重调 ƒ/焦点用，
                // 不进系统相册导出，删除时同名一并清
                let sideURL = dir.appendingPathComponent(
                    base + ".depth.json")
                try depthSidecar.write(to: sideURL, options: .atomic)
                written.append(sideURL)
            }
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        return stillURL
    }

    /// 相册条目：只列主图（JPG/HEIC/PNG），DNG/MOV 是同名配对不单独
    /// 成条，UI 按基名找配对文件；按修改时间倒序最新在前
    /// （IMG_XXXX 超 9999 后文件名排序会乱，旧时间戳文件也混排）。
    static func listItems() -> [URL] {
        let dir = directory
        let items = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        // 修改时间每文件只读一次预计算：旧版排序比较器里
        // 反复 resourceValues，照片多时 O(n log n) 次文件
        // 系统查询卡相册打开
        let dated = items
            .filter { ["JPG", "JPEG", "HEIC", "PNG"].contains($0.pathExtension.uppercased()) }
            .map { url in
                (url: url,
                 date: (try? url.resourceValues(
                    forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast)
            }
        return dated.sorted {
            $0.date != $1.date ? $0.date > $1.date
                : $0.url.lastPathComponent > $1.url.lastPathComponent
        }.map(\.url)
    }

    /// 删除主图及同名 Live(.MOV)/RAW(.DNG) 配对，不留孤儿。
    /// 返回成功删除的主图数。
    @discardableResult
    static func delete(urls: [URL]) -> Int {
        lock.lock(); defer { lock.unlock() }
        var deleted = 0
        for url in urls {
            let base = url.deletingPathExtension()
            var ok = (try? FileManager.default.removeItem(at: url)) != nil
            for ext in ["MOV", "DNG", "depth.json"] {
                let companion = base.appendingPathExtension(ext)
                if FileManager.default.fileExists(atPath: companion.path) {
                    ok = (try? FileManager.default.removeItem(at: companion)) != nil && ok
                }
            }
            if ok { deleted += 1 }
        }
        return deleted
    }

    /// 导入系统照片原数据：HEIF/JPEG 原样落盘（EXIF/HDR gain
    /// map/P3 全保留）；PNG 等走 normalizedStill 转 HEIF。
    /// 不写滤镜名/位置，进编辑页即可套模拟。
    static func importData(_ data: Data) throws -> URL {
        let still = PhotoSaver.normalizedStill(data)
        return try save(jpeg: still.data, rawData: nil,
                        liveMovieURL: nil, location: nil,
                        filterName: nil, metadata: nil)
    }

    /// 导出到系统相册：主图走方向归一化 + HEIF 优先（同 PhotoSaver
    /// 既有逻辑），同名 .MOV 自动作为 Live 配对、同名 .DNG 作为独立
    /// RAW 资产一并导出；直接传 .MOV/.DNG 则只导出该文件本身。
    /// 地点保留：主图 EXIF GPS 读回后写入资产 location（地图/地点
    /// 可见）并重新嵌入导出文件（归一化重编码会剥 EXIF）；RAW 资产
    /// 同地点；.MOV 读其 location metadata、.DNG 读其 EXIF GPS。
    /// 保留 IMG_XXXX 原文件名；无相册权限时抛错。
    /// 导出与删除互斥（P0）：exportToSystem 是 async，
    /// 不能整段持 NSLock 跨 await（阻塞删除/保存且有
    /// 死锁面）。改为锁内先把主图+配对文件快照复制到
    /// 临时目录，释放锁后全程用快照导出——并发删除/
    /// 批量导出互不踩文件。快照目录导出结束清理。
    private static func snapshotForExport(url: URL) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NSError(domain: "FilmCamera", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "文件不存在：\(url.lastPathComponent)"])
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        do {
            let base = url.deletingPathExtension()
            // 去重：url 本身是 MOV/DNG 时不重复复制同名文件
            for ext in Set([url.pathExtension, "MOV", "DNG"]) {
                let src = base.appendingPathExtension(ext)
                if FileManager.default.fileExists(atPath: src.path) {
                    try FileManager.default.copyItem(
                        at: src,
                        to: dir.appendingPathComponent(
                            src.lastPathComponent))
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return dir.appendingPathComponent(url.lastPathComponent)
    }

    static func exportToSystem(url: URL) async throws {
        // 先锁内快照（与 delete/save 互斥），后续只读快照
        let url = try snapshotForExport(url: url)
        defer {
            try? FileManager.default.removeItem(
                at: url.deletingLastPathComponent())
        }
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
            let movieDate = await PhotoSaver.creationDate(fromMovie: url)
                ?? fileModificationDate(url)
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = movieDate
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
            let rawDate = PhotoSaver.shootingInfo(from: data)
                .dateTimeOriginal ?? fileModificationDate(url)
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = rawDate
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
        // Live 配对校验：静图 MakerApple 17 与视频
        // content.identifier 必须一致系统才认 Live。旧版
        // 静图有标识就默认视频也对（合成 Live 的视频标识
        // 是合成时另生成的 UUID，与静图从未对齐过），
        // 导出后系统相册只认静态图。现在逐项比对：
        // 一致才零转码复用；不一致/缺失按静图标识（无则
        // 新生成）透传重写视频 metadata（画面不重编码、
        // 原 metadata 保留）；重写失败则降级为静图 +
        // 独立视频两个资产，绝不拿不一致的标识硬凑配对。
        let stillLiveID = hasMovie
            ? PhotoSaver.liveIdentifier(from: originalData) : nil
        let movieLiveID = hasMovie
            ? await PhotoSaver.liveIdentifier(fromMovie: movieURL)
            : nil
        let liveID = stillLiveID ?? movieLiveID ?? UUID().uuidString
        var pairedMovieURL: URL? = nil
        var pairingFailed = false
        if hasMovie {
            if movieLiveID == liveID {
                pairedMovieURL = movieURL
            } else {
                let rewritten = await PhotoSaver
                    .movieWithLiveIdentifier(movieURL, id: liveID)
                if rewritten != movieURL {
                    pairedMovieURL = rewritten
                } else {
                    pairingFailed = true
                    BootLog.write("export live pairing rewrite failed base=\(base), exporting still + separate video")
                }
            }
        }
        let movieIDVerified = pairedMovieURL != nil
        defer {
            if let pairedMovieURL, pairedMovieURL != movieURL {
                try? FileManager.default.removeItem(at: pairedMovieURL)
            }
        }
        // 滤镜名同样读回重嵌（归一化重编码会剥 EXIF）
        // 原图 EXIF 全量读回重嵌：相机/镜头/ISO/焦距/EV/光圈/快门；
        // 旧成片已被剥参数时退而读配对 RAW 的 EXIF 补回
        var exportMetadata = PhotoSaver.imageProperties(from: originalData)
        let exifKey = kCGImagePropertyExifDictionary as String
        if (exportMetadata?[exifKey] as? [String: Any])?.isEmpty ?? true,
           let rawData,
           let rawMetadata = PhotoSaver.imageProperties(from: rawData) {
            var merged = rawMetadata
            for (k, v) in exportMetadata ?? [:] { merged[k] = v }
            merged[exifKey] = rawMetadata[exifKey]
            exportMetadata = merged
        }
        // 直通且元数据/GPS/Live 标识都已在文件里：零重编码导出。
        // 缺任一项才同一次重编码补齐（0.98 + 保 gain map）。
        // 旧 Live 成片焦距哨兵 65535 时不直通，走下方
        // embeddingMetadata 清洗/覆盖后再导出
        let exportFocal = PhotoSaver.shootingInfo(from: originalData)
        let exportFocalSane = (exportFocal.focalLength35MM ?? 0) <= 400
            && (exportFocal.focalLengthMM ?? 0) <= 400
        let passthroughComplete = exportFocalSane
            && still.data == originalData
            && !((exportMetadata?[exifKey] as? [String: Any])?.isEmpty ?? true)
            && (exportLocation == nil
                || PhotoSaver.gpsLocation(from: originalData) != nil)
            && (!hasMovie || (movieIDVerified && stillLiveID == liveID))
        let exportData = passthroughComplete ? still.data
            : PhotoSaver.embeddingMetadata(
                location: exportLocation,
                userComment: PhotoSaver.userComment(from: originalData),
                captureMetadata: exportMetadata,
                liveIdentifier: movieIDVerified && stillLiveID != liveID
                    ? liveID : nil,
                into: still.data)
        // 资产时刻 = 拍摄时刻（EXIF），不用导出时刻
        let captureDate = PhotoSaver.creationDate(
                fromMetadata: exportMetadata)
            ?? PhotoSaver.shootingInfo(from: originalData)
                .dateTimeOriginal
            ?? fileModificationDate(url)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = captureDate
            request.location = exportLocation
            request.addResource(with: .photo, data: exportData,
                                options: PhotoSaver.options(
                                    filename: "\(base).\(still.fileExtension)"))
            if let pairedMovieURL {
                let opts = PhotoSaver.options(filename: "\(base).MOV")
                opts.shouldMoveFile = false
                request.addResource(with: .pairedVideo, fileURL: pairedMovieURL, options: opts)
            } else if pairingFailed {
                // 配对重写失败降级：片段作独立视频资产导出，
                // 不丢动态部分，也不伪造 Live 配对
                let videoRequest = PHAssetCreationRequest.forAsset()
                videoRequest.creationDate = captureDate
                videoRequest.location = exportLocation
                let opts = PhotoSaver.options(filename: "\(base).MOV")
                opts.shouldMoveFile = false
                videoRequest.addResource(with: .video, fileURL: movieURL,
                                         options: opts)
            }
            if let rawData {
                let rawRequest = PHAssetCreationRequest.forAsset()
                rawRequest.creationDate = captureDate
                rawRequest.location = exportLocation
                rawRequest.addResource(with: .photo, data: rawData,
                                       options: PhotoSaver.options(filename: "\(base).DNG"))
            }
        }
    }

    /// 文件修改时间（资产 creationDate 的最后回退，
    /// 优于导出时刻：APP 内相册文件 mtime≈保存时刻）
    static func fileModificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(
            forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? Date()
    }

    /// 读视频 location metadata（ISO 6709，如 +31.2304+121.4737/，
    /// 录制时由 CLLocation.iso6709String 写入）；无/解析失败返回 nil。
    static func movieLocation(url: URL) async -> CLLocation? {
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
                     location: CLLocation? = nil,
                     filterName: String? = nil,
                     metadata: [String: Any]? = nil,
                     liveContentIdentifier: String? = nil,
                     depthSidecar: Data? = nil) throws -> URL {
        try AppAlbumCore.save(jpeg: jpeg, rawData: rawData,
                              liveMovieURL: liveMovieURL, location: location,
                              filterName: filterName, metadata: metadata,
                              liveContentIdentifier: liveContentIdentifier,
                              depthSidecar: depthSidecar)
    }
    /// 异步保存：元数据嵌入/写盘在后台队列，调用方 await
    /// 期间 UI/预览不卡；参数在调用瞬间定格传入，保存
    /// 内容恒为调用时参数，不读事后变化的全局状态。
    static func saveAsync(jpeg: Data, rawData: Data?,
                          liveMovieURL: URL?,
                          location: CLLocation? = nil,
                          filterName: String? = nil,
                          metadata: [String: Any]? = nil,
                          liveContentIdentifier: String? = nil,
                          depthSidecar: Data? = nil)
        async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try AppAlbumCore.save(
                jpeg: jpeg, rawData: rawData,
                liveMovieURL: liveMovieURL, location: location,
                filterName: filterName, metadata: metadata,
                liveContentIdentifier: liveContentIdentifier,
                depthSidecar: depthSidecar)
        }.value
    }
    static func listItems() -> [URL] { AppAlbumCore.listItems() }
    @discardableResult
    static func delete(urls: [URL]) -> Int { AppAlbumCore.delete(urls: urls) }
    static func importData(_ data: Data) throws -> URL {
        try AppAlbumCore.importData(data)
    }
    static func exportToSystem(url: URL) async throws {
        try await AppAlbumCore.exportToSystem(url: url)
    }
}

extension PhotoSaver {
    /// 同顶层 AppAlbum，两个入口等价（防 UI 按 PhotoSaver.AppAlbum 接）。
    enum AppAlbum {
        static var directory: URL { AppAlbumCore.directory }
        static func save(jpeg: Data, rawData: Data?, liveMovieURL: URL?,
                         location: CLLocation? = nil,
                         filterName: String? = nil,
                         metadata: [String: Any]? = nil,
                         liveContentIdentifier: String? = nil,
                         depthSidecar: Data? = nil) throws -> URL {
            try AppAlbumCore.save(jpeg: jpeg, rawData: rawData,
                                  liveMovieURL: liveMovieURL, location: location,
                                  filterName: filterName, metadata: metadata,
                                  liveContentIdentifier: liveContentIdentifier,
                                  depthSidecar: depthSidecar)
        }
        static func saveAsync(jpeg: Data, rawData: Data?,
                              liveMovieURL: URL?,
                              location: CLLocation? = nil,
                              filterName: String? = nil,
                              metadata: [String: Any]? = nil,
                              liveContentIdentifier: String? = nil,
                              depthSidecar: Data? = nil)
            async throws -> URL {
            // 直调 AppAlbumCore：此处 AppAlbum 指嵌套枚举
            // 自身，写 AppAlbum.saveAsync 会无限递归
            try await Task.detached(priority: .userInitiated) {
                try AppAlbumCore.save(
                    jpeg: jpeg, rawData: rawData,
                    liveMovieURL: liveMovieURL, location: location,
                    filterName: filterName, metadata: metadata,
                    liveContentIdentifier: liveContentIdentifier,
                    depthSidecar: depthSidecar)
            }.value
        }
        static func listItems() -> [URL] { AppAlbumCore.listItems() }
        @discardableResult
        static func delete(urls: [URL]) -> Int { AppAlbumCore.delete(urls: urls) }
        static func importData(_ data: Data) throws -> URL {
            try AppAlbumCore.importData(data)
        }
        static func exportToSystem(url: URL) async throws {
            try await AppAlbumCore.exportToSystem(url: url)
        }
    }
}
