import SwiftUI
import AVFoundation
import CoreImage
import CoreLocation
import ImageIO
import Photos
import PhotosUI
import AVKit
import UIKit

// APP 相册：存储核 + 相册/大图/信息卡 UI（拆包：自 PhotoSaver/EditView 纯结构迁移，逻辑不变）

// MARK: - APP 内相册（Documents/AppAlbum）

/// APP 内相册实现核：成片先落 App 沙盒，UI 浏览/编辑后再决定是否
/// 导出系统相册。文件命名与系统一致 IMG_XXXX（序号持久化递增，
/// Fu 2026-12-27：旧 IMG_时间戳 与系统不一致），RAW/Live 同基名
/// 配对：IMG_0001.HEIC（或 .JPG）+ 同名 .DNG / .MOV，导出系统
/// 相册沿用同名。旧时间戳文件仍可列出（按修改时间排序混排）。
/// 顶层 AppAlbum 与 PhotoSaver.AppAlbum 两个入口共用此实现。

enum AppAlbumCore {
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


/// 相册图片内存缓存（缩略图 420 / 大图 2600 分开）：网格滚动
/// 单元格回收后回来不再重复解码，大图左右滑回也不再等，
/// 丝滑跟手（Fu 2026-12-27）。文件名唯一不覆写，路径作 key；
/// NSCache 内存压力时系统自动回收，不爆内存。
enum AlbumImageCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 220 * 1024 * 1024
        return c
    }()
    /// 进行中的解码（同图同尺寸只解一次）：快速滚动/预取与
    /// 可见格子撞上同一张时共享同一任务，不重复解码抢 CPU
    private static let inflightLock = NSLock()
    private static var inflight: [String: Task<UIImage?, Never>] = [:]
    /// 解码并发闸（分优先级）：可见格（userInitiated）最多
    /// 6 路且永远插队先解；预取（utility）最多 2 路、且
    /// 有可见格在等时绝不抢跑。旧版不分优先级，打开相册
    /// 预取 60 张先占满闸门，首屏可见格反而排队等预取
    /// = 打开慢（Fu 2027-01-01 反馈加载慢，深优化）
    private actor DecodeGate {
        private var runningHigh = 0
        private var runningLow = 0
        private var highWaiters: [CheckedContinuation<Void, Never>] = []
        private var lowWaiters: [CheckedContinuation<Void, Never>] = []
        private var total: Int { runningHigh + runningLow }
        func acquire(high: Bool) async {
            if high {
                if total < 6, highWaiters.isEmpty {
                    runningHigh += 1
                    return
                }
                await withCheckedContinuation { highWaiters.append($0) }
            } else {
                if total < 6, runningLow < 2,
                   highWaiters.isEmpty, lowWaiters.isEmpty {
                    runningLow += 1
                    return
                }
                await withCheckedContinuation { lowWaiters.append($0) }
            }
        }
        func release(high: Bool) {
            if high { runningHigh -= 1 } else { runningLow -= 1 }
            // 先放行全部等待的可见格，再轮到预取
            while total < 6, !highWaiters.isEmpty {
                runningHigh += 1
                highWaiters.removeFirst().resume()
            }
            while total < 6, runningLow < 2,
                  highWaiters.isEmpty, !lowWaiters.isEmpty {
                runningLow += 1
                lowWaiters.removeFirst().resume()
            }
        }
    }
    private static let decodeGate = DecodeGate()

    /// 快速滚动标记：甩动中经过的格子不解码（解了也
    /// 马上滚走、白抢 CPU），停稳后才解当前可见格；
    /// 预取在快速滚动期间同样暂停。AlbumView 按滚动
    /// 速度打点，这里只存时间戳、不触发任何刷新
    private static let scrollLock = NSLock()
    private static var lastFastScrollAt = Date.distantPast
    static func noteFastScroll() {
        scrollLock.lock()
        lastFastScrollAt = Date()
        scrollLock.unlock()
    }
    static var isFastScrolling: Bool {
        scrollLock.lock()
        defer { scrollLock.unlock() }
        return Date().timeIntervalSince(lastFastScrollAt) < 0.18
    }

    /// 预取代次：相册刷新/重开时旧预取整批作废，
    /// 不让上一批的图继续占解码闸门
    private static var prefetchGeneration = 0
    private static func nextPrefetchGeneration() -> Int {
        scrollLock.lock()
        defer { scrollLock.unlock() }
        prefetchGeneration += 1
        return prefetchGeneration
    }
    private static func isCurrentPrefetch(_ generation: Int) -> Bool {
        scrollLock.lock()
        defer { scrollLock.unlock() }
        return generation == prefetchGeneration
    }

    private static func key(url: URL, maxPixelSize: CGFloat) -> NSString {
        // IMG_XXXX 文件名唯一且落盘后不覆写（编辑生成新文件），
        // 路径+尺寸即可作 key；旧版每次查 mtime 做文件系统
        // 调用，照片多时滚动每格都付一次 stat
        return "\(url.path)|\(Int(maxPixelSize))" as NSString
    }

    static func image(url: URL, maxPixelSize: CGFloat) -> UIImage? {
        cache.object(forKey: key(url: url, maxPixelSize: maxPixelSize))
    }

    static func store(_ image: UIImage, url: URL, maxPixelSize: CGFloat) {
        let cost = Int(image.size.width * image.size.height
                       * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key(url: url, maxPixelSize: maxPixelSize),
                        cost: max(cost, 1))
    }

    /// 共享解码入口：缓存命中直返；进行中共享；否则后台解码
    /// 并回填缓存。主线程滚动时零文件系统调用。
    static func load(url: URL, maxPixelSize: CGFloat,
                     priority: TaskPriority = .userInitiated,
                     deferWhileFastScrolling: Bool = false) async -> UIImage? {
        if let cached = image(url: url, maxPixelSize: maxPixelSize) {
            return cached
        }
        // 快速甩动中先不解：格子马上滚走，解码纯属浪费；
        // 停稳（或格子被回收取消）后再决定。缓存命中不
        // 受影响，甩动中已缓存的图照常立刻显示
        if deferWhileFastScrolling {
            while isFastScrolling, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 80_000_000)
                if let cached = image(url: url,
                                      maxPixelSize: maxPixelSize) {
                    return cached
                }
            }
            if Task.isCancelled { return nil }
        }
        return await shared(key: "\(url.path)|\(Int(maxPixelSize))",
                     priority: priority) {
            if let cached = image(url: url, maxPixelSize: maxPixelSize) {
                return cached
            }
            let loaded = ExportImageNormalizer.downsampledImage(
                url: url, maxPixelSize: maxPixelSize)
            if let loaded {
                store(loaded, url: url, maxPixelSize: maxPixelSize)
            }
            return loaded
        }
    }

    /// 大图 HDR 解码（与看图页同一路径，预取不把 SDR 版
    /// 写进大图缓存冲掉 gain map）：UIImageReader 保 HDR，
    /// 失败回退 ImageIO 降采样。
    static func loadLarge(url: URL,
                          priority: TaskPriority = .userInitiated) async -> UIImage? {
        if let cached = image(url: url, maxPixelSize: 2600) {
            return cached
        }
        return await shared(key: "\(url.path)|2600", priority: priority) {
            if let cached = image(url: url, maxPixelSize: 2600) {
                return cached
            }
            var config = UIImageReader.Configuration()
            config.prefersHighDynamicRange = true
            config.preferredThumbnailSize = CGSize(width: 2600, height: 2600)
            config.preparesImagesForDisplay = true
            let reader = UIImageReader(configuration: config)
            var loaded = await reader.image(contentsOf: url)
            if loaded == nil {
                loaded = ExportImageNormalizer.downsampledImage(
                    url: url, maxPixelSize: 2600)
            }
            if let loaded {
                store(loaded, url: url, maxPixelSize: 2600)
            }
            return loaded
        }
    }

    private static func shared(
        key: String, priority: TaskPriority,
        work: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
        inflightLock.lock()
        if let existing = inflight[key] {
            inflightLock.unlock()
            return await existing.value
        }
        let high = priority != .utility && priority != .background
        let task = Task.detached(priority: priority) {
            await decodeGate.acquire(high: high)
            let result = await work()
            await decodeGate.release(high: high)
            return result
        }
        inflight[key] = task
        inflightLock.unlock()
        let result = await task.value
        inflightLock.lock()
        if inflight[key] == task { inflight[key] = nil }
        inflightLock.unlock()
        return result
    }

    /// 后台预取缩略图（深优化）：只预取首屏之后的两屏
    /// （调用方已跳过首屏可见格，首屏只解可见的）、延迟
    /// 起步让首屏先解完、最多 2 路、快速滚动时暂停、
    /// 刷新时旧批作废。尺寸与格子实际像素一致，预取的
    /// 图滚动到时直接命中缓存、不闪占位
    static func prefetchThumbnails(urls: [URL],
                                   maxPixelSize: CGFloat) {
        guard !urls.isEmpty else { return }
        let generation = nextPrefetchGeneration()
        Task.detached(priority: .utility) {
            // 等首屏可见格先解完再开始预取
            try? await Task.sleep(nanoseconds: 350_000_000)
            // 两条 lane 交错分图、各自顺序解（最多 2 路）
            await withTaskGroup(of: Void.self) { group in
                for lane in 0..<2 {
                    group.addTask {
                        var index = lane
                        while index < urls.count {
                            // 快速滚动中暂停预取，停稳再继续；
                            // 本批已被新刷新作废则直接放弃
                            while isFastScrolling,
                                  isCurrentPrefetch(generation) {
                                try? await Task.sleep(
                                    nanoseconds: 120_000_000)
                            }
                            guard isCurrentPrefetch(generation)
                            else { return }
                            _ = await load(
                                url: urls[index],
                                maxPixelSize: maxPixelSize,
                                priority: .utility)
                            index += 2
                        }
                    }
                }
            }
        }
    }

    /// 后台预取大图邻页（utility）：左右滑到时已解好不转圈
    static func prefetchLarge(urls: [URL]) {
        for url in urls {
            Task.detached(priority: .utility) {
                _ = await loadLarge(url: url, priority: .utility)
            }
        }
    }
}

// MARK: - APP 内置相册（拍摄先存这里，查看页才导出系统相册）

/// 点拍摄页相册按钮进入：只显示 APP 内相册（AppAlbum）照片，
/// 不读系统相册。点图先看大图（放大拖动平移、下滑返回），
/// 查看页点「保存到系统相册」才导出；点「编辑」进编辑页，
/// 编辑保存生成新照片回 APP 相册。点「选择」进多选模式，
/// 可全选/取消全选，批量导出到系统相册（逐张复用单张
/// exportToSystem，同名 Live/RAW 配对文件一并导出）。
struct AlbumView: View {
    let cubeCache: [String: CubeLUT]
    let stock: FilmStock
    let adj: FilmAdjustments
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    @State private var items: [URL] = []
    @State private var isLoading = true
    @State private var editingCapture: CapturedPhoto?
    @State private var viewing: ViewingItem?
    @State private var openingURL: URL?
    @State private var toast: String?
    /// 多选模式（批量导出）：选中集存主图 path，与 items 顺序无关，
    /// 导出时按 items 顺序逐张进行
    @State private var isSelecting = false
    @State private var selectedPaths: Set<String> = []
    @State private var isExportingBatch = false
    /// 批量导出进度（已处理/总数），导出中显示在导出按钮与 toast
    @State private var showDeleteConfirm = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isImporting = false
    @State private var exportDone = 0
    @State private var exportTotal = 0
    /// 网格滚动偏移（顶端约 0，下滑内容时为负）：只供快速
    /// 滚动检测与拖选自动滚动定位。下拉返回不再依赖这个
    /// Preference 偏移（真机上它在 overscroll 时不越过阈值，
    /// 见 AlbumPullProbe），改由 UIKit 桥接直读 UIScrollView
    /// 的 contentOffset 判定。滚动偏移存引用盒子：@State
    /// 每帧变化会让整个相册页每帧重绘 = 滚动卡顿不跟手；
    /// 盒子赋值不触发 SwiftUI 刷新，用时读当前值即可。
    @State private var scrollBox = AlbumScrollBox()
    /// 长按滑动拖选：格子 frame 表 + 锚点/模式/拖选前选中集
    /// 格子 frame 表存引用盒子：滚动每帧 preference 更新，
    /// @State 赋值会让整个相册页每帧重算 = 滚动卡顿；
    /// 盒子赋值不触发刷新，拖选时读当前值即可
    @State private var cellFrameBox = AlbumCellFrameBox()
    @State private var dragSelecting = false
    @State private var dragAnchorIndex: Int?
    @State private var dragSelectMode = true
    @State private var dragBaseSelection: Set<String> = []
    @State private var albumPullOffset: CGFloat = 0
    /// 下拉关闭已触发：冻结跟随量、忽略探针后续回调，
    /// 防 dismiss 动画期间 offset 被回弹/复位改写跳帧闪烁
    @State private var albumDismissing = false
    /// 整页退出位移：下拉关闭不再走 fullScreenCover 系统
    /// 消失动画（系统下滑与 ScrollView 橡皮筋回弹反向
    /// 叠加、背景条与相机预览硬切，是残余闪烁来源），
    /// 改整页（含背景）从当前位置连续下滑出屏，再无
    /// 动画 dismiss，相机预览在透明呈现背景后渐进露出
    @State private var albumExitOffset: CGFloat = 0
    /// 整页高度（背景 GeometryReader 实测），退出行程用
    @State private var albumPageHeight: CGFloat = 0
    @State private var suppressTapUntil = Date.distantPast

    /// 网格列数随宽度（横屏相册）：竖屏 3 列、横屏
    /// 6 列，格子大小与竖屏接近，不横屏变巨格
    private func columns(forWidth width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 3),
              count: width > 600 ? 6 : 3)
    }

    /// 缩略图目标像素 = 格子边长 × 屏幕 scale，按 16px
    /// 向上取整分桶（防宽度微变导致缓存碎片）。旧版固定
    /// 360px：竖屏格子约 128pt×3=384px 不够锐、横屏
    /// 更不够；按格子精确生成不多解一像素也不糊
    private func thumbPixelSize(forWidth width: CGFloat) -> CGFloat {
        let cols: CGFloat = width > 600 ? 6 : 3
        let cell = (width - 6 - 3 * (cols - 1)) / cols
        guard cell > 0 else { return 400 }
        let exact = cell * displayScale
        return (exact / 16).rounded(.up) * 16
    }

    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()
            VStack(spacing: 12) {
                // 玻璃容器只包按钮组，绝不包整页：旧版
                // liquidGlassContainer 挂根视图，ScrollView
                // 也在 GlassEffectContainer 内，真机滚动被
                // 容器层吞掉（Fu 2027-01-01 两批仍不能滚）
                // 下拉跟随只移顶栏、且与网格同量：网格顶部
                // 已随 ScrollView 橡皮筋下移 overscroll，
                // 顶栏同量下移才保持间距、整页像一张纸
                // 跟手。旧版整页再叠 0.4 倍偏移，网格实际
                // 移动 1.4 倍、顶栏 0.4 倍，速度不一致，
                // 拉住下滑时来回跳动（Fu 2027-01-02）
                header.liquidGlassContainer(spacing: 8)
                    .offset(y: albumPullOffset)
                    .animation(nil, value: albumPullOffset)
                content
                if isSelecting {
                    selectionBar.liquidGlassContainer(spacing: 8)
                }
                if let toast {
                    Text(toast).font(.footnote).foregroundStyle(Color.appPrimaryText.opacity(0.85))
                        .lineLimit(2).multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }
            }
            .padding(.top, 10).padding(.bottom, 12)
        }
        // 整页退出位移挂在含背景的根 ZStack 上：背景与
        // 内容同速下滑，顶部渐进露出相机预览，不再有
        // 背景条停住、内容先走的错位闪烁
        .offset(y: albumExitOffset)
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { albumPageHeight = geo.size.height }
                    .onChange(of: geo.size.height) { _, h in
                        albumPageHeight = h
                    }
            }
        }
        // 退出动画中整页不再接触摸，防二次触发/误点
        .allowsHitTesting(!albumDismissing)
        // 根视图不挂任何拖动手势、不套玻璃容器：下拉返回
        // 由 AlbumPullProbe 只读观察 UIScrollView 的
        // contentOffset + pan 状态判定（不拦截触摸、不改
        // ScrollView 任何属性），见 content 的 overlay。
        // 旧版根 simultaneous DragGesture 与 ScrollView 的
        // pan 抢触摸，是不能滚动的拦截层
        .appAppearance()
        .buttonStyle(TapPressButtonStyle())
        // 多选模式/选中数切换平滑过渡，不生硬跳变
        .animation(.tapSelect, value: isSelecting)
        .animation(.tapSelect, value: selectedPaths.count)
        .task { await load() }
        .onAppear {
            // 每次打开相册下拉判定从零开始：旧版
            // pullDismissFired 触发后从不复位，@State 盒子
            // 若跨次打开存活，后续下拉永远不再触发
            scrollBox.pullDismissFired = false
            albumDismissing = false
            if albumPullOffset != 0 { albumPullOffset = 0 }
            if albumExitOffset != 0 { albumExitOffset = 0 }
        }
        .onDisappear {
            dragSelecting = false
            // 不复位 albumPullOffset：dismiss 动画进行中
            // 复位会让整页瞬间弹回顶部再消失 = 闪烁；
            // 下次 onAppear 再复位
        }
        .fullScreenCover(item: $editingCapture) { capture in
            EditView(capture: capture, cubeCache: cubeCache, stock: stock, adj: adj)
        }
        .fullScreenCover(item: $viewing) { item in
            // 大图可左右滑切换全部照片，从点开的那张开始；
            // 编辑作用于当前滑到的那张
            PhotoViewerView(urls: items,
                            initialIndex: items.firstIndex(of: item.url) ?? 0) { url in
                // 先关看图页，再进编辑页，避免两个全屏呈现冲突
                viewing = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    open(url)
                }
            }
        }
        .onChange(of: pickerItems) { _, items in
            if !items.isEmpty { importPicked(items) }
        }
        // 删除确认自定义无箭头卡片（Fu 定）：系统
        // confirmationDialog 在 iOS 26 渲染成带箭头弹窗
        // 并盖住多选底栏；改为屏幕中下、底栏上方留
        // 间距的卡片，不遮底部导出/删除按钮，点外取消
        .overlay {
            if showDeleteConfirm {
                ZStack(alignment: .bottom) {
                    Color.black.opacity(0.25).ignoresSafeArea()
                        .onTapGesture { showDeleteConfirm = false }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("删除所选 \(selectedPaths.count) 张照片？")
                            .font(.headline)
                            .foregroundStyle(Color.appPrimaryText)
                        Text("只删 APP 相册里的副本，系统相册不受影响")
                            .font(.caption)
                            .foregroundStyle(Color.appPrimaryText.opacity(0.7))
                            .fixedSize(horizontal: false, vertical: true)
                        Button(role: .destructive) {
                            showDeleteConfirm = false
                            deleteSelected()
                        } label: {
                            Text("删除（含 Live/RAW 配对）")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.red, in: Capsule())
                                .contentShape(Capsule())
                        }
                        Button {
                            showDeleteConfirm = false
                        } label: {
                            Text("取消").font(.subheadline.bold())
                                .foregroundStyle(Color.appPrimaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .liquidGlass(cornerRadius: 999,
                                             interactive: true)
                                .contentShape(Capsule())
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: 340)
                    .liquidGlass(cornerRadius: GlassRadius.small,
                                 clearGlass: true)
                    .shadow(color: .black.opacity(0.22), radius: 10, y: 5)
                    .padding(.horizontal, 20)
                    // 底栏高约 72（含上下边距），卡片底边
                    // 再抬 24 间距，完整露在底栏上方
                    .padding(.bottom, 96)
                    .transition(.scale(scale: 0.95, anchor: .bottom)
                        .combined(with: .opacity))
                }
            }
        }
        .animation(.tapSelect, value: showDeleteConfirm)
        .onChange(of: viewing?.id) { _, newID in
            if newID == nil { Task { await load() } }
        }
        .onChange(of: editingCapture?.id) { _, newID in
            // 编辑保存返回后刷新网格，新照片出现在最前面
            if newID == nil { Task { await load() } }
        }
    }

    /// 顶栏固定 38 高：普通模式关闭+标题+「选择」；多选模式
    /// 取消+已选数+「全选/取消全选」，切换模式顶栏不跳动。
    /// 批量导出进行中所有顶栏按钮禁用，避免中途改选/退出。
    private var header: some View {
        HStack(spacing: 12) {
            if isSelecting {
                Button {
                    exitSelection()
                } label: {
                    Text("取消").font(.footnote.bold()).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                        .frame(width: ButtonSize.capsuleWidth, height: ButtonSize.capsuleHeight)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(isExportingBatch)
                .accessibilityLabel("取消多选")
                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedPaths.isEmpty
                         ? "选择照片" : "已选 \(selectedPaths.count) 张")
                        .font(.headline).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                    Text("含 Live/RAW 配对文件一并导出")
                        .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer()
                Button {
                    toggleSelectAll()
                } label: {
                    Text(allSelected ? "取消全选" : "全选")
                        .font(.footnote.bold()).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                        .frame(width: ButtonSize.capsuleWidth, height: ButtonSize.capsuleHeight)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(isExportingBatch || items.isEmpty)
                .accessibilityLabel(allSelected ? "取消全选" : "全选")
            } else {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .appIcon(size: AppIcon.small).foregroundStyle(Color.appPrimaryText)
                        .frame(width: ButtonSize.compact, height: ButtonSize.compact)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .accessibilityLabel("关闭相册")
                VStack(alignment: .leading, spacing: 2) {
                    Text("APP 相册").font(.headline).foregroundStyle(Color.appPrimaryText)
                    Text("照片先存这里，点大图可保存到系统相册或编辑")
                        .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer()
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 20,
                             matching: .images) {
                    Group {
                        if isImporting {
                            ProgressView().tint(Color.appPrimaryText)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .appIcon(size: AppIcon.small)
                                .foregroundStyle(Color.appPrimaryText)
                        }
                    }
                    .frame(width: ButtonSize.compact, height: ButtonSize.compact)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(isImporting)
                .accessibilityLabel("导入系统照片到 APP 相册加滤镜")
                Button {
                    isSelecting = true
                    toast = nil
                } label: {
                    Text("选择").font(.footnote.bold()).foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                        .frame(width: ButtonSize.capsuleWidth, height: ButtonSize.capsuleHeight)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .disabled(isLoading || items.isEmpty)
                .opacity(isLoading || items.isEmpty ? 0.4 : 1)
                .accessibilityLabel("选择多张照片批量导出或删除")
            }
        }
        .frame(height: 38)
        .padding(.horizontal, 16)
    }

    /// 多选底栏：导出到系统相册（黄色胶囊，导出中显示进度），
    /// 未选任何照片时禁用置灰
    private var selectionBar: some View {
        HStack(spacing: 10) {
        Button(role: .destructive) {
            showDeleteConfirm = true
        } label: {
            Label("删除", systemImage: "trash")
                .font(.headline).foregroundStyle(.red)
                .frame(maxWidth: .infinity).frame(height: ButtonSize.regular)
                .liquidGlass(cornerRadius: 999, interactive: true)
        }
        .disabled(isExportingBatch || selectedPaths.isEmpty)
        .opacity(selectedPaths.isEmpty ? 0.4 : 1)
        .accessibilityLabel("删除所选照片")
        Button {
            exportSelectedToSystem()
        } label: {
            Group {
                if isExportingBatch {
                    HStack(spacing: 8) {
                        ProgressView().tint(.black)
                        Text("正在导出 \(exportDone)/\(exportTotal)…")
                            .font(.headline).foregroundStyle(AppTheme.onAccent)
                            .lineLimit(1)
                    }
                } else {
                    Label(selectedPaths.isEmpty
                          ? "导出"
                          : "导出（\(selectedPaths.count)）",
                          systemImage: "square.and.arrow.down")
                        .font(.headline).foregroundStyle(AppTheme.onAccent)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: ButtonSize.regular)
            .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
        }
        .disabled(isExportingBatch || selectedPaths.isEmpty)
        .opacity(selectedPaths.isEmpty && !isExportingBatch ? 0.4 : 1)
        .accessibilityLabel("导出所选照片到系统相册")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .padding(.horizontal, 10)
    }

    private var allSelected: Bool {
        !items.isEmpty && selectedPaths.count >= items.count
    }

    private func toggleSelectAll() {
        if allSelected {
            selectedPaths.removeAll()
        } else {
            selectedPaths = Set(items.map(\.path))
        }
        Haptics.impact(.light)
    }

    private func exitSelection() {
        dragSelecting = false
        dragAnchorIndex = nil
        isSelecting = false
        selectedPaths.removeAll()
    }

    private func toggleSelection(_ url: URL) {
        if selectedPaths.contains(url.path) {
            selectedPaths.remove(url.path)
        } else {
            selectedPaths.insert(url.path)
        }
        Haptics.impact(.light)
    }

    /// 批量导出：按相册顺序逐张复用单张 exportToSystem（同名
    /// .MOV 作为 Live 配对、.DNG 作为 RAW 独立资产已由它一并
    /// 导出），逐张更新进度；全部成功退出多选，部分失败只保留
    /// 失败项选中留在多选模式可重试，toast 报清成功/失败数。
    /// @MainActor：toast/exportDone/selectedPaths 全在主线程
    /// 更新；Task 继承主 actor，await 导出挂起不阻塞 UI，
    /// 每张完成回主线程更新进度（续批二十）。
    @MainActor
    private func exportSelectedToSystem() {
        guard !isExportingBatch else { return }
        let targets = items.filter { selectedPaths.contains($0.path) }
        guard !targets.isEmpty else { return }
        isExportingBatch = true
        exportDone = 0
        exportTotal = targets.count
        toast = "正在导出 0/\(targets.count)…"
        Task {
            var failedPaths: Set<String> = []
            var lastError: String?
            for url in targets {
                do {
                    try await PhotoSaver.AppAlbum.exportToSystem(url: url)
                } catch {
                    failedPaths.insert(url.path)
                    lastError = error.localizedDescription
                }
                exportDone += 1
                toast = "正在导出 \(exportDone)/\(exportTotal)…"
            }
            isExportingBatch = false
            let succeeded = targets.count - failedPaths.count
            if failedPaths.isEmpty {
                Haptics.success()
                toast = "已导出 \(succeeded) 张到系统相册"
                exitSelection()
            } else {
                selectedPaths = failedPaths
                toast = succeeded > 0
                    ? "已导出 \(succeeded) 张，\(failedPaths.count) 张失败，可重试"
                    : "导出失败：\(lastError ?? "请重试")"
            }
        }
    }

    @ViewBuilder private var content: some View {
        if isLoading {
            Spacer()
            ProgressView().tint(Color.appPrimaryText)
            Spacer()
        } else if items.isEmpty {
            Spacer()
            VStack(spacing: 14) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: AppIcon.large, weight: .medium))
                    .foregroundStyle(Color.appPrimaryText.opacity(0.8))
                Text("APP 相册还没有照片，拍一张会先存到这里")
                    .font(.subheadline).foregroundStyle(Color.appPrimaryText.opacity(0.85))
                    .multilineTextAlignment(.center)
            }
            .padding(28)
            Spacer()
        } else {
            GeometryReader { gridGeo in
            ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns(forWidth: gridGeo.size.width),
                          spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.path) { index, url in
                        AlbumThumbnailView(
                            url: url,
                            isOpening: openingURL == url,
                            isSelecting: isSelecting,
                            isSelected: selectedPaths.contains(url.path),
                            targetPixelSize: thumbPixelSize(
                                forWidth: gridGeo.size.width))
                            .equatable()
                            .onLongPressGesture(minimumDuration: 0.35,
                                                maximumDistance: 10) {
                                // 普通模式长按进多选并选中本格；
                                // 这是 ScrollView 内的标准手势，
                                // 手指移动即失败、滚动照常，不像
                                // 网格层 sequenced 手势那样抢 pan
                                guard !isSelecting, !isExportingBatch
                                else { return }
                                suppressTapUntil =
                                    Date().addingTimeInterval(0.6)
                                beginDragSelection(atIndex: index,
                                                   dragging: false)
                            }
                            .onTapGesture {
                                guard Date() >= suppressTapUntil else { return }
                                if isSelecting {
                                    // 导出中不改选，避免进度与选中集对不上
                                    guard !isExportingBatch else { return }
                                    toggleSelection(url)
                                } else {
                                    viewing = ViewingItem(url: url)
                                }
                            }
                            .accessibilityLabel(isSelecting
                                ? (selectedPaths.contains(url.path)
                                   ? "已选照片，点按取消选择" : "照片，点按选择")
                                : "照片，点按查看大图")
                            .accessibilityAddTraits(
                                isSelecting && selectedPaths.contains(url.path)
                                ? [.isButton, .isSelected] : .isButton)
                            .id(url.path)
                            // 不再每格挂 GeometryReader 上报 frame：
                            // 照片多时 Preference 字典每帧合并全部
                            // 格子、LazyVGrid 懒加载被拖垮，滚动
                            // 卡死滚不到最早的照片。拖选命中改按
                            // 网格几何公式算下标（indexAt）
                    }
                }
                .padding(.horizontal, 3)
                .coordinateSpace(name: "albumGrid")
                // 拖选 DragGesture 只在多选模式挂载；普通
                // 模式传 nil，网格上没有任何自定义手势，
                // ScrollView pan 独占触摸、必然可滚
                .simultaneousGesture(isSelecting
                    ? dragSelectGesture(proxy: proxy) : nil)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: AlbumScrollOffsetKey.self,
                            value: geo.frame(in: .named("albumScroll")).minY)
                    })
            }
            .coordinateSpace(name: "albumScroll")
            .onPreferenceChange(AlbumScrollOffsetKey.self) { value in
                // 只做滚动速度打点（只写引用盒子、不触发
                // 刷新）：甩动超过约 1000pt/s 视为快速
                // 滚动，经过的格子与预取暂停解码，停稳后
                // 只解可见格。下拉返回判定已迁到
                // AlbumPullProbe 直读 UIScrollView，不再
                // 依赖这里的偏移值：旧版靠网格 minY>56
                // 触发，真机下拉关不掉且无日志可查——
                // 命名坐标系挂在 ScrollView 上时内容 frame
                // 在 overscroll 回弹区不保证越过阈值上报，
                // pullDismissFired 又从不复位，两个失效
                // 点叠加且不可观测。offsetY 仍供拖选近
                // 边缘自动滚动定位（autoScrollIfNeeded）
                let now = Date()
                let dt = now.timeIntervalSince(scrollBox.lastTime)
                if dt > 0.001, dt < 0.5,
                   abs(value - scrollBox.offsetY) / CGFloat(dt) > 1000 {
                    AlbumImageCache.noteFastScroll()
                }
                scrollBox.lastTime = now
                scrollBox.offsetY = value
            }
            .scrollDisabled(dragSelecting)
            // 顶部下拉 overscroll 必须能回弹，下拉返回靠它判定
            .scrollBounceBehavior(.always)
            // 视口显式等于 GeometryReader 剩余区域，
            // 内容再多也在此区域内滚动
            .frame(width: gridGeo.size.width,
                   height: gridGeo.size.height)
            // 下拉返回探针：透明、零命中，只读观察真正的
            // UIScrollView（KVO contentOffset + pan 状态），
            // 不挂手势、不改 ScrollView 属性，普通模式
            // 滚动路径与之前完全一致。多选/导出/拖选中
            // isEnabled=false，探针不跟随、不触发
            .overlay {
                AlbumPullProbe(
                    isEnabled: !isSelecting && !isExportingBatch
                        && !dragSelecting,
                    isDismissing: albumDismissing,
                    onPullChange: { overscroll in
                        handleAlbumPullChange(overscroll)
                    },
                    onPullRelease: { overscroll in
                        handleAlbumPullRelease(overscroll)
                    })
                    // 探针铺满视口：定位 UIScrollView 时
                    // 靠与探针区域的重叠面积选候选
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            }
            // 网格下方空白区也属 ScrollView 区域，下拉手势可达；
            // 背景跟随外观（续批四十：写死黑色时浅色模式
            // 有照片整片黑、空相册才是浅色）
            .background(Color.appBackground)
            .onChange(of: gridGeo.size, initial: true) { _, size in
                cellFrameBox.gridWidth = size.width
                cellFrameBox.viewportHeight = size.height
                cellFrameBox.thumbPixelSize =
                    thumbPixelSize(forWidth: size.width)
            }
            }
        }
    }
    /// 下拉跟随 + 拉过阈值即返回（AlbumPullProbe 回调，
    /// overscroll = -(contentOffset.y + adjustedContentInset.top)，
    /// 顶部静止为 0、下拉回弹区为正）。返回本次是否已
    /// 触发 dismiss，供探针写会话日志。overscroll 回到
    /// <=0 时复位 pullDismissFired，下一次下拉可再触发
    /// （旧版从不复位是真机失效点之一）。多选/导出/
    /// 拖选中禁用（探针 isEnabled 已挡一层，这里再挡
    /// 状态切换竞态）
    /// 下拉关闭统一入口：先冻结跟随量并置 albumDismissing
    /// 挡住探针后续回调，再 dismiss。旧版 dismiss 后
    /// overscroll 回弹与 onDisappear 复位继续改 offset，
    /// 整页在消失动画中弹回/跳帧，Fu 真机见闪烁
    private func beginPullDismiss() {
        guard !albumDismissing else { return }
        scrollBox.pullDismissFired = true
        albumDismissing = true
        Haptics.impact(.medium)
        // 整页连续下滑出屏后无动画 dismiss：旧版直接
        // dismiss() 走 fullScreenCover 系统下滑动画，
        // 与 ScrollView 橡皮筋回弹（内容上弹）反向叠加，
        // 网格先上跳再下走；背景不跟随 offset，顶部
        // 背景条与相机预览在动画中硬切——残余闪烁即
        // 此。现探针先冻结 ScrollView 回弹（见
        // AlbumPullProbe isDismissing），整页含背景以
        // 一条 timing 曲线滑出屏（呈现背景已设透明，
        // 相机预览渐进露出），出屏后无动画关闭，
        // onChange(showAlbum) 的转屏锁/缩略图刷新也
        // 随之在出屏后才发生，不再动画中途改布局。
        // 高度未测到时回退系统 dismiss，不卡死页面
        guard albumPageHeight > 0 else {
            dismiss()
            return
        }
        withAnimation(.timingCurve(0.25, 0.1, 0.35, 1,
                                   duration: 0.32)) {
            albumExitOffset = albumPageHeight + 40
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        }
    }

    private func handleAlbumPullChange(_ overscroll: CGFloat) -> Bool {
        if albumDismissing { return true }
        guard !isSelecting, !isExportingBatch, !dragSelecting else {
            if albumPullOffset != 0 { albumPullOffset = 0 }
            return false
        }
        if overscroll <= 0 {
            scrollBox.pullDismissFired = false
            if albumPullOffset != 0 { albumPullOffset = 0 }
            return false
        }
        // 跟随量逐帧直达 overscroll 本身（与网格同量），
        // 不设死区：旧版差 >1 才更新，小步拖动时顶栏
        // 一顿一顿跳。只在顶部 overscroll>0 时进这里，
        // 正常上下滑 overscroll<=0、跟随量恒 0，滚动
        // 路径完全不变
        let pull = min(overscroll, 120)
        if albumPullOffset != pull {
            albumPullOffset = pull
        }
        if overscroll > 56, !scrollBox.pullDismissFired {
            beginPullDismiss()
            return true
        }
        return scrollBox.pullDismissFired
    }

    /// 松手判定（下拉返回主路径）：pan 结束瞬间直读的
    /// overscroll 超过 28 即返回——橡皮筋有阻尼，手指
    /// 拉 100pt 内容也只 overscroll 约 30-50pt，只靠
    /// 拉动中越过 56 太苛刻，松手判定才是确定性主路。
    /// 未触发则跟随量动画回零。返回是否已触发 dismiss
    private func handleAlbumPullRelease(_ overscroll: CGFloat) -> Bool {
        if albumDismissing { return true }
        guard !isSelecting, !isExportingBatch, !dragSelecting else {
            if albumPullOffset != 0 { albumPullOffset = 0 }
            return false
        }
        if overscroll > 28, !scrollBox.pullDismissFired {
            beginPullDismiss()
            return true
        }
        if scrollBox.pullDismissFired { return true }
        // 轻拉未触发：不自己动画回零。旧版 easeOut 回零
        // 与 ScrollView 橡皮筋弹簧回弹两套运动不同步，
        // 顶栏与网格来回跳。现跟随量继续由探针上报的
        // 回弹 overscroll 逐帧驱动（见 AlbumPullProbe
        // suppressUntilReset 分支），与网格同一运动源
        // 平滑回位到 0
        return false
    }

    /// 滑动拖选（系统相册式）：只在多选模式挂载（普通
    /// 模式网格零自定义手势，滚动不被任何一层拦截——
    /// Fu 2027-01-01 真机两批仍不能滚，拦截层就是根
    /// DragGesture + 网格 sequenced 长按 + 整页玻璃容器）。
    /// 进多选靠每格 onLongPressGesture；多选内拖动即
    /// 连选、锁滚动、近边缘自动滚动，松手抑制同触摸 tap。
    private func dragSelectGesture(proxy: ScrollViewProxy) -> some Gesture {
        DragGesture(minimumDistance: 0,
                    coordinateSpace: .named("albumGrid"))
            .onChanged { value in
                guard isSelecting, !isExportingBatch else { return }
                if !dragSelecting {
                    beginDragSelection(at: value.startLocation)
                    guard dragSelecting else { return }
                }
                if let index = indexAt(value.location),
                   index != cellFrameBox.lastDragIndex {
                    cellFrameBox.lastDragIndex = index
                    applyDragSelection(to: index)
                    autoScrollIfNeeded(location: value.location,
                                       index: index, proxy: proxy)
                }
            }
            .onEnded { _ in
                if dragSelecting {
                    suppressTapUntil = Date().addingTimeInterval(0.35)
                }
                cellFrameBox.lastDragIndex = nil
                dragSelecting = false
                dragAnchorIndex = nil
            }
    }

    private func beginDragSelection(at point: CGPoint) {
        guard let index = indexAt(point) else { return }
        beginDragSelection(atIndex: index, dragging: true)
    }

    /// dragging=false 为长按进多选（只选中本格、不锁
    /// 滚动，松手后可正常滑动；拖选由多选内下一次
    /// 拖动触发），true 为拖选进行中（锁滚动）
    private func beginDragSelection(atIndex index: Int,
                                    dragging: Bool) {
        guard items.indices.contains(index) else { return }
        dragSelecting = dragging
        isSelecting = true
        cellFrameBox.lastDragIndex = index
        dragAnchorIndex = index
        dragSelectMode = !selectedPaths.contains(items[index].path)
        dragBaseSelection = selectedPaths
        applyDragSelection(to: index)
        Haptics.impact(.medium)
    }

    /// 按网格几何公式算命中下标：列数/格宽/间距与
    /// LazyVGrid 布局一致（横向 padding 3、spacing 3、
    /// 格子正方形），不再依赖每格 frame 上报
    private func indexAt(_ point: CGPoint) -> Int? {
        guard !items.isEmpty, cellFrameBox.gridWidth > 0 else {
            return nil
        }
        let cols = cellFrameBox.gridWidth > 600 ? 6 : 3
        let cell = (cellFrameBox.gridWidth - 6
                    - 3 * CGFloat(cols - 1)) / CGFloat(cols)
        guard cell > 0 else { return nil }
        let col = min(max(Int((point.x - 3) / (cell + 3)), 0),
                      cols - 1)
        let row = max(Int(max(point.y, 0) / (cell + 3)), 0)
        return min(row * cols + col, items.count - 1)
    }

    private func applyDragSelection(to index: Int) {
        guard let anchor = dragAnchorIndex else { return }
        let range = min(anchor, index)...max(anchor, index)
        var next = dragBaseSelection
        for i in range where items.indices.contains(i) {
            if dragSelectMode { next.insert(items[i].path) }
            else { next.remove(items[i].path) }
        }
        if next != selectedPaths {
            selectedPaths = next
            Haptics.impact(.light)
        }
    }

    private func autoScrollIfNeeded(location: CGPoint, index: Int,
                                    proxy: ScrollViewProxy) {
        // 近上下边缘滚到当前拖选端点行，拖选可跨屏；
        // 可见区在网格坐标系中为 [-offsetY, -offsetY+视高]
        guard items.indices.contains(index),
              cellFrameBox.viewportHeight > 0 else { return }
        let visibleTop = -scrollBox.offsetY
        let visibleBottom = visibleTop + cellFrameBox.viewportHeight
        if location.y < visibleTop + 70 {
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(items[index].path, anchor: .top)
            }
        } else if location.y > visibleBottom - 70 {
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(items[index].path, anchor: .bottom)
            }
        }
    }

    private func deleteSelected() {
        let targets = items.filter { selectedPaths.contains($0.path) }
        guard !targets.isEmpty else { return }
        let deleted = PhotoSaver.AppAlbum.delete(urls: targets)
        NotificationCenter.default.post(
            name: .albumContentsChanged, object: nil)
        exitSelection()
        toast = "已删除 \(deleted) 张"
        Haptics.success()
        Task { await load() }
    }

    /// 导入系统照片：原数据落盘保 EXIF/HDR，导入后点图编辑加滤镜
    private func importPicked(_ picked: [PhotosPickerItem]) {
        isImporting = true
        toast = "正在导入…"
        Task {
            var ok = 0
            for item in picked {
                if let data = try? await item.loadTransferable(type: Data.self),
                   (try? PhotoSaver.AppAlbum.importData(data)) != nil {
                    ok += 1
                }
            }
            pickerItems = []
            isImporting = false
            toast = ok > 0 ? "已导入 \(ok) 张，点图可编辑加滤镜" : "导入失败，请重试"
            if ok > 0 {
                Haptics.success()
                NotificationCenter.default.post(
                    name: .albumContentsChanged, object: nil)
            }
            await load()
        }
    }

    private func load() async {
        // listItems 已过滤主图并按修改时间倒序；旧版在此
        // 再逐文件查一遍 mtime 重排，照片多时打开相册
        // 白付一轮全量文件系统查询 = 加载慢
        let fetched: [URL] = await Task.detached(
            priority: .userInitiated) {
            PhotoSaver.AppAlbum.listItems()
        }.value
        // 列表没变不赋值：从看图/编辑返回时免整页重算
        if fetched != items { items = fetched }
        if isLoading { isLoading = false }
        // 刷新后清掉已不存在的选中项；相册空了自动退出多选
        let fetchedPaths = Set(fetched.map(\.path))
        if !selectedPaths.isSubset(of: fetchedPaths) {
            selectedPaths.formIntersection(fetchedPaths)
        }
        if fetched.isEmpty { exitSelection() }
        // 首屏只解可见格（格子自己 userInitiated 加载）；
        // 预取只备首屏之后两屏，且等几何尺寸就绪后按
        // 格子实际像素预取，尺寸对不上缓存等于白解
        let box = cellFrameBox
        Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            let cols = box.gridWidth > 600 ? 6 : 3
            let cell = box.gridWidth > 0
                ? (box.gridWidth - 6 - 3 * CGFloat(cols - 1))
                    / CGFloat(cols)
                : 128
            let rows = box.viewportHeight > 0 && cell > 0
                ? Int((box.viewportHeight / (cell + 3)).rounded(.up)) + 1
                : 6
            let firstScreen = rows * cols
            let prefetch = Array(fetched.dropFirst(firstScreen)
                .prefix(min(firstScreen * 2, 48)))
            AlbumImageCache.prefetchThumbnails(
                urls: prefetch,
                maxPixelSize: box.thumbPixelSize > 0
                    ? box.thumbPixelSize : 400)
        }
    }

    /// 点「编辑」：读 APP 相册原图（同名 RAW/Live 伴随文件一并带上）
    /// 进编辑页。Live 先复制到临时文件，避免编辑保存时原伴随文件被移走。
    private func open(_ url: URL) {
        guard openingURL == nil else { return }
        openingURL = url
        toast = nil
        Task.detached(priority: .userInitiated) {
            // 读文件/解码/EXIF 解析/景深 sidecar 全在后台
            // （续批五十二）：旧版在主线程解析元数据且
            // DepthSidecar.load 连读五次同一 JSON（每次
            // 读文件+解码+PNG 转 CIImage），点编辑卡一下；
            // 现在只读一次，主线程只组装 CapturedPhoto
            let data = try? Data(contentsOf: url)
            let base = url.deletingPathExtension()
            let rawURL = base.appendingPathExtension("DNG")
            let rawData = try? Data(contentsOf: rawURL)
            var liveCopy: URL?
            let liveURL = base.appendingPathExtension("MOV")
            if FileManager.default.fileExists(atPath: liveURL.path) {
                let copy = FileManager.default.temporaryDirectory
                    .appendingPathComponent("live-edit-\(UUID().uuidString).MOV")
                if (try? FileManager.default.copyItem(at: liveURL, to: copy)) != nil {
                    liveCopy = copy
                }
            }
            let ci = data.flatMap {
                CIImage(data: $0,
                        options: [.applyOrientationProperty: true])
            }
            let albumMetadata = data.flatMap {
                PhotoSaver.imageProperties(from: $0)
            } ?? [:]
            let location = data.flatMap {
                PhotoSaver.gpsLocation(from: $0)
            }
            let liveID = PhotoSaver.liveIdentifier(
                fromMetadata: albumMetadata)
            let sidecar = DepthSidecar.load(forAlbumURL: url)
            let depthImage = sidecar?.depthImage
            let matteImage = sidecar?.matteImage
            await MainActor.run {
                openingURL = nil
                guard let data, let ci else {
                    // 读图失败：live-edit- 临时副本即刻清理，
                    // 不等 clearCache（P0 临时文件泄漏）
                    if let liveCopy {
                        try? FileManager.default.removeItem(at: liveCopy)
                    }
                    toast = "这张照片无法读取，请重试"
                    return
                }
                let isRaw = rawData != nil
                    || (data.count > 4 && (data[0] == 0x49 && data[1] == 0x49
                                           || data[0] == 0x4D && data[1] == 0x4D))
                editingCapture = CapturedPhoto(
                    orientedImage: ci,
                    rawData: rawData,
                    liveURL: liveCopy,
                    size: ci.extent.size,
                    isRAW: isRaw,
                    // 原图 EXIF GPS 读回，编辑保存时写回新成片
                    location: location,
                    // 原图相机/镜头参数读回，编辑保存不丢
                    metadata: albumMetadata,
                    originalData: data,
                    originalDataIsDisplayReady: true,
                    // Live 配对标识从原图 MakerApple 17 读回，
                    // 编辑保存写回静图与配对视频保持一致
                    focusPoint: sidecar?.focusPoint,
                    liveContentIdentifier: liveID,
                    depthImage: depthImage,
                    matteImage: matteImage,
                    apertureValue: sidecar?.aperture ?? 16,
                    sidecarOriginalData: sidecar?.originalData)
            }
        }
    }
}

/// 相册网格缩略图：ImageIO 降采样异步加载；RAW/Live 伴随文件角标；
/// 多选模式右上角选择圈（选中落日橙黄填充对勾+描边，未选玻璃空圈）
private struct AlbumThumbnailView: View, Equatable {
    let url: URL
    var isOpening: Bool = false
    var isSelecting: Bool = false
    var isSelected: Bool = false
    /// 格子实际像素（边长×scale 分桶），缩略图按此精确解
    var targetPixelSize: CGFloat = 400

    init(url: URL, isOpening: Bool = false,
         isSelecting: Bool = false, isSelected: Bool = false,
         targetPixelSize: CGFloat = 400) {
        self.url = url
        self.isOpening = isOpening
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.targetPixelSize = targetPixelSize
        // 缓存命中在首帧就上图：旧版 image 初始 nil、
        // task 里才赋值，滚回来先闪一帧占位图再出图
        _image = State(initialValue: AlbumImageCache.image(
            url: url, maxPixelSize: targetPixelSize))
    }

    /// 输入没变的格子整棵跳过：下拉跟随/选中数变化时
    /// 不再重建全部可见格子（内部图片状态照常更新）
    static func == (lhs: AlbumThumbnailView,
                    rhs: AlbumThumbnailView) -> Bool {
        lhs.url == rhs.url
            && lhs.isOpening == rhs.isOpening
            && lhs.isSelecting == rhs.isSelecting
            && lhs.isSelected == rhs.isSelected
            && lhs.targetPixelSize == rhs.targetPixelSize
    }
    @State private var image: UIImage?
    /// RAW/Live 角标只查一次文件系统（body 每帧查 = 滚动卡顿）
    @Environment(\.colorScheme) private var colorScheme
    @State private var hasRaw = false
    @State private var hasLive = false

    var body: some View {
        Rectangle().fill(Color.appFill.opacity(0.08))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable().scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(Color.appPrimaryText.opacity(0.35))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if hasRaw || hasLive {
                    Text(hasRaw && hasLive ? "RAW · LIVE" : hasRaw ? "RAW" : "LIVE")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? .white : .black)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        // 角标用实色底不用玻璃：每格一块 backdrop
                        // 模糊是网格滚动掉帧大户，实色视觉几乎无差
                        .background(colorScheme == .dark ? Color.black.opacity(0.45) : Color.white.opacity(0.72), in: Capsule())
                        .padding(5)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isSelecting {
                    ZStack {
                        if isSelected {
                            Circle().fill(Color.sunset)
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
                            Image(systemName: "checkmark")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                        } else {
                            Circle().fill(Color.white.opacity(0.88))
                                .overlay(Circle().strokeBorder(Color.black.opacity(0.28),
                                                              lineWidth: 1.2))
                        }
                    }
                    .frame(width: 24, height: 24)
                    .padding(6)
                }
            }
            .overlay {
                if isSelecting && isSelected {
                    Rectangle()
                        .strokeBorder(Color.sunset, lineWidth: 3)
                }
            }
            .overlay {
                if isOpening {
                    ZStack {
                        Color.black.opacity(0.45)
                        ProgressView().tint(Color.appPrimaryText)
                    }
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: "\(url.path)|\(Int(targetPixelSize))") {
                let target = url
                let size = targetPixelSize
                // 角标文件检查后台并行，绝不挡上图：旧版
                // 先等角标再赋图，图已解好也要等文件检查
                let badgeTask = Task.detached(priority: .utility) {
                    let base = target.deletingPathExtension()
                    return (raw: FileManager.default.fileExists(
                                atPath: base.appendingPathExtension("DNG").path),
                            live: FileManager.default.fileExists(
                                atPath: base.appendingPathExtension("MOV").path))
                }
                // 缓存命中立刻上图（init 已同步取过，这里
                // 兜底旋转改尺寸等情况），不闪占位
                if let cached = AlbumImageCache.image(
                    url: target, maxPixelSize: size) {
                    if image !== cached { image = cached }
                } else {
                    // 快速甩动中不解经过的格子，停稳后只解
                    // 当前可见的；解码走共享缓存去重+优先级闸
                    let img = await AlbumImageCache.load(
                        url: target, maxPixelSize: size,
                        deferWhileFastScrolling: true)
                    guard !Task.isCancelled else { return }
                    if let img, image !== img { image = img }
                }
                let badges = await badgeTask.value
                guard !Task.isCancelled else { return }
                if hasRaw != badges.raw { hasRaw = badges.raw }
                if hasLive != badges.live { hasLive = badges.live }
            }
    }
}

/// 相册看图项（URL 包一层供 fullScreenCover）
private struct ViewingItem: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// 滚动偏移引用盒子（赋值不触发 SwiftUI 刷新，见 AlbumView）
private final class AlbumScrollBox {
    var offsetY: CGFloat = 0
    /// 上次偏移上报时刻（算滚动速度用）
    var lastTime = Date.distantPast
    /// 下拉返回已触发（防 overscroll 连续上报重复
    /// dismiss）；overscroll 回到 <=0 或相册重开时复位，
    /// 绝不跨次下拉锁死（旧版从不复位，真机失效点）
    var pullDismissFired = false
}

/// 网格几何引用盒子（赋值不触发 SwiftUI 刷新，见 AlbumView）：
/// 拖选命中按公式算下标，只需网格宽与视口高
private final class AlbumCellFrameBox {
    var gridWidth: CGFloat = 0
    var viewportHeight: CGFloat = 0
    /// 当前格子缩略图像素（预取与格子共用同一尺寸，
    /// 保证预取命中缓存）
    var thumbPixelSize: CGFloat = 0
    /// 拖选上次已应用的格子：同格内移动不重复建选中集
    var lastDragIndex: Int?
}

/// 相册网格滚动偏移上报（只供快速滚动检测与拖选
/// 自动滚动定位；下拉返回已改 AlbumPullProbe 直读
/// UIScrollView，不再依赖此偏移）
private struct AlbumScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// 下拉返回探针（UIKit 桥接，确定性判定）：透明零命中
/// 视图挂在 ScrollView 的 overlay 上，找到真正的
/// UIScrollView 后只读观察——KVO contentOffset +
/// panGestureRecognizer 状态，不挂手势、不改 ScrollView
/// 任何属性、不做 delegate，普通模式滚动路径零影响。
/// overscroll = -(contentOffset.y + adjustedContentInset.top)：
/// 顶部静止为 0，下拉回弹区为正，正常下滚为负。
/// 判定：拉动中 overscroll>56 即触发（onPullChange），
/// 松手瞬间 overscroll>28 即触发（onPullRelease，主
/// 路径）；overscroll 回到 <=0 复位。每次下拉会话
/// （overscroll>0 的连续一段）结束写一行 BootLog：
/// albumPull maxOverscroll=<pt> fired=<bool> reason=<...>
/// 找不到 UIScrollView 同样写 BootLog，不再静默失效。
/// 多选/导出/拖选中 isEnabled=false：不跟随、不触发、
/// 不记会话（进行中的会话以 reason=disabled 收尾）
private struct AlbumPullProbe: UIViewRepresentable {
    var isEnabled: Bool
    /// 整页退出中：冻结 ScrollView（停橡皮筋回弹），
    /// 防内部内容上弹与整页下滑反向叠加闪烁
    var isDismissing: Bool
    /// 拉动中 overscroll 上报（<=0 为回到顶部复位信号），
    /// 返回是否已触发 dismiss
    var onPullChange: (CGFloat) -> Bool
    /// 松手瞬间 overscroll 上报，返回是否已触发 dismiss
    var onPullRelease: (CGFloat) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled,
                    onPullChange: onPullChange,
                    onPullRelease: onPullRelease)
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.coordinator = context.coordinator
        context.coordinator.probe = view
        // 首帧层级可能还没挂到 window，下一轮再找一次
        DispatchQueue.main.async { [weak coordinator = context.coordinator] in
            coordinator?.probeMoved()
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.coordinator = context.coordinator
        context.coordinator.probe = uiView
        context.coordinator.update(isEnabled: isEnabled,
                                   onPullChange: onPullChange,
                                   onPullRelease: onPullRelease)
        context.coordinator.setDismissing(isDismissing)
        context.coordinator.probeMoved()
    }

    static func dismantleUIView(_ uiView: ProbeView,
                                coordinator: Coordinator) {
        coordinator.teardown()
        uiView.coordinator = nil
    }

    /// 探针视图：透明、零命中；进 window / 布局变化时
    /// 通知 coordinator 尝试定位 UIScrollView
    final class ProbeView: UIView {
        weak var coordinator: Coordinator?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            backgroundColor = .clear
            isUserInteractionEnabled = false
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.probeMoved()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            coordinator?.probeMoved()
        }
    }

    /// 全部回调都在主线程（KVO contentOffset 与 pan
    /// target 均由 UIKit 在主线程投递）
    final class Coordinator: NSObject {
        private var isEnabled: Bool
        private var onPullChange: (CGFloat) -> Bool
        private var onPullRelease: (CGFloat) -> Bool

        weak var probe: ProbeView?
        private weak var scrollView: UIScrollView?
        private var offsetObservation: NSKeyValueObservation?
        private var notFoundLogged = false
        private var notFoundCheckScheduled = false

        /// 下拉会话状态：overscroll>0 的连续一段为一次
        /// 会话，结束时写一行 BootLog（见 endSession）
        private var sessionActive = false
        private var sessionMaxOverscroll: CGFloat = 0
        private var sessionFired = false
        /// 会话已收尾（触发/松手）但 overscroll 还没回
        /// 到 <=0：回弹过程的 KVO 不再开启新会话，
        /// overscroll<=0 或下一次 pan began 时解除
        private var suppressUntilReset = false
        private var lastOverscroll: CGFloat = 0

        init(isEnabled: Bool,
             onPullChange: @escaping (CGFloat) -> Bool,
             onPullRelease: @escaping (CGFloat) -> Bool) {
            self.isEnabled = isEnabled
            self.onPullChange = onPullChange
            self.onPullRelease = onPullRelease
            super.init()
        }

        func update(isEnabled: Bool,
                    onPullChange: @escaping (CGFloat) -> Bool,
                    onPullRelease: @escaping (CGFloat) -> Bool) {
            self.onPullChange = onPullChange
            self.onPullRelease = onPullRelease
            guard isEnabled != self.isEnabled else { return }
            self.isEnabled = isEnabled
            if !isEnabled, sessionActive {
                // 多选/导出/拖选在下拉中途开启：会话收尾
                // 不触发，跟随量复位。updateUIView 在视图
                // 更新期调用，状态写入延后一轮避免警告
                endSession(reason: "disabled")
                suppressUntilReset = true
                DispatchQueue.main.async { [weak self] in
                    _ = self?.onPullChange(0)
                }
            }
        }

        func teardown() {
            if sessionActive { endSession(reason: "dismantle") }
            detach()
            probe = nil
        }

        /// 退出冻结：停 pan 并把 contentOffset 定在当前
        /// 值，橡皮筋回弹不再把网格上弹；重开相册
        /// （isDismissing 复位）时解冻恢复滚动。只在
        /// 本探针冻结过时才解冻，不与 SwiftUI 的
        /// scrollDisabled(dragSelecting) 抢 isScrollEnabled
        private var scrollFrozen = false
        /// 同步冻结：触发关闭的同一帧就停回弹，不等
        /// SwiftUI updateUIView 下一轮才 setDismissing——
        /// 等一帧橡皮筋已把网格上弹一截、整页再下滑，
        /// 就是一跳。只在下拉关闭触发时调用，正常滚动
        /// 永不冻结
        func freezeScrollView() {
            guard let scrollView, !scrollFrozen else { return }
            scrollFrozen = true
            let offset = scrollView.contentOffset
            scrollView.panGestureRecognizer.isEnabled = false
            scrollView.setContentOffset(offset, animated: false)
            scrollView.isScrollEnabled = false
        }

        func setDismissing(_ dismissing: Bool) {
            guard let scrollView else { return }
            if dismissing {
                freezeScrollView()
            } else if scrollFrozen {
                scrollFrozen = false
                scrollView.isScrollEnabled = true
                scrollView.panGestureRecognizer.isEnabled = true
            }
        }

        // MARK: 定位 UIScrollView

        func probeMoved() {
            guard let probe, probe.window != nil else { return }
            if let scrollView {
                if scrollView.window != nil { return }
                detach()
            }
            guard let found = findScrollView(from: probe) else {
                scheduleNotFoundCheck()
                return
            }
            attach(to: found)
        }

        /// 先查祖先链（探针若在 ScrollView 内容内，祖先
        /// 即是它）；否则逐层向上在祖先子树里找与探针
        /// 区域重叠的 UIScrollView，最近一层优先——
        /// 探针 overlay 与 ScrollView 同属一个容器，
        /// 第一层就能命中，不会误抓下层页面的滚动视图
        private func findScrollView(from probe: UIView) -> UIScrollView? {
            var node = probe.superview
            while let current = node {
                if let scrollView = current as? UIScrollView {
                    return scrollView
                }
                node = current.superview
            }
            let probeFrame = probe.convert(probe.bounds, to: nil)
            guard probeFrame.width > 0, probeFrame.height > 0 else {
                return nil
            }
            var ancestor = probe.superview
            while let container = ancestor {
                var best: UIScrollView?
                var bestOverlap: CGFloat = 0
                var queue = container.subviews
                var index = 0
                var visited = 0
                while index < queue.count, visited < 4000 {
                    let view = queue[index]
                    index += 1
                    visited += 1
                    if view === probe { continue }
                    if let candidate = view as? UIScrollView {
                        if candidate.isScrollEnabled,
                           !candidate.isHidden,
                           candidate.alpha > 0.01,
                           candidate.bounds.width > 100,
                           candidate.bounds.height > 100 {
                            let frame = candidate.convert(
                                candidate.bounds, to: nil)
                            let overlap = frame.intersection(probeFrame)
                            let area = overlap.isNull
                                ? 0 : overlap.width * overlap.height
                            if area > bestOverlap {
                                bestOverlap = area
                                best = candidate
                            }
                        }
                        // 不深入已找到的滚动视图内部，
                        // 避免误抓嵌套滚动视图、也省遍历
                        continue
                    }
                    queue.append(contentsOf: view.subviews)
                }
                if let best { return best }
                ancestor = container.superview
            }
            return nil
        }

        private func scheduleNotFoundCheck() {
            guard !notFoundLogged, !notFoundCheckScheduled else {
                return
            }
            notFoundCheckScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                [weak self] in
                guard let self else { return }
                self.notFoundCheckScheduled = false
                guard self.scrollView == nil,
                      let probe = self.probe,
                      probe.window != nil else { return }
                self.probeMoved()
                if self.scrollView == nil, !self.notFoundLogged {
                    self.notFoundLogged = true
                    BootLog.write("albumPull scrollViewNotFound probeFrame=\(Int(probe.bounds.width))x\(Int(probe.bounds.height))")
                }
            }
        }

        private func attach(to found: UIScrollView) {
            scrollView = found
            offsetObservation = found.observe(
                \.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                guard let self else { return }
                self.handleOverscroll(
                    Self.overscroll(of: scrollView),
                    isDragging: scrollView.isDragging)
            }
            found.panGestureRecognizer.addTarget(
                self, action: #selector(panChanged(_:)))
            BootLog.write("albumPull scrollViewFound class=\(String(describing: type(of: found))) bounds=\(Int(found.bounds.width))x\(Int(found.bounds.height)) insetTop=\(Int(found.adjustedContentInset.top.rounded())) contentHeight=\(Int(found.contentSize.height.rounded()))")
            handleOverscroll(Self.overscroll(of: found),
                             isDragging: found.isDragging)
        }

        private func detach() {
            offsetObservation?.invalidate()
            offsetObservation = nil
            if let scrollView {
                scrollView.panGestureRecognizer.removeTarget(
                    self, action: #selector(panChanged(_:)))
            }
            scrollView = nil
        }

        // MARK: overscroll 判定

        private static func overscroll(of scrollView: UIScrollView) -> CGFloat {
            -(scrollView.contentOffset.y
              + scrollView.adjustedContentInset.top)
        }

        private func handleOverscroll(_ overscroll: CGFloat,
                                      isDragging: Bool) {
            if overscroll <= 0 {
                if sessionActive {
                    endSession(reason: "returnToTop")
                }
                suppressUntilReset = false
                // 只在从回弹区回到顶部这一跳上报复位，
                // 正常下滚的每帧 KVO 不进 SwiftUI
                if lastOverscroll > 0 {
                    _ = onPullChange(overscroll)
                }
                lastOverscroll = overscroll
                return
            }
            lastOverscroll = overscroll
            if suppressUntilReset {
                // 会话已收尾（松手轻拉/已触发关闭）但橡皮筋
                // 还在回弹：继续上报 overscroll 驱动顶栏
                // 跟随量与网格同源平滑回位，不再由 SwiftUI
                // 另起动画回零（两套运动不同步 = 来回跳）。
                // 已触发关闭时 SwiftUI 侧 albumDismissing
                // 直接忽略；多选禁用时跟随量复位 0
                if onPullChange(overscroll) {
                    freezeScrollView()
                }
                return
            }
            if !isEnabled {
                if sessionActive {
                    endSession(reason: "disabled")
                    suppressUntilReset = true
                    _ = onPullChange(0)
                }
                return
            }
            if !sessionActive {
                // 回弹/减速中的残余 overscroll 不是下拉
                // 会话；只有手指拖动中进入回弹区才开启
                guard isDragging else { return }
                sessionActive = true
                sessionMaxOverscroll = overscroll
                sessionFired = false
            } else {
                sessionMaxOverscroll = max(sessionMaxOverscroll,
                                           overscroll)
            }
            if onPullChange(overscroll) {
                sessionFired = true
                // 拉住过阈值即默认关闭：同帧冻结回弹，
                // 整页从当前位置连续下滑，不先上弹一跳
                freezeScrollView()
                endSession(reason: "dragThreshold")
                suppressUntilReset = true
            }
        }

        @objc private func panChanged(
            _ recognizer: UIPanGestureRecognizer) {
            guard let scrollView else { return }
            let overscroll = Self.overscroll(of: scrollView)
            switch recognizer.state {
            case .began:
                // 新一次触摸：解除上一会话的抑制；已在
                // 顶部则顺手复位触发标志，确定性清零
                suppressUntilReset = false
                if overscroll <= 0 {
                    _ = onPullChange(overscroll)
                }
            case .ended, .cancelled, .failed:
                handleRelease(overscroll: overscroll)
            default:
                break
            }
        }

        /// 松手判定（主路径）：pan 结束瞬间直读
        /// overscroll 交 SwiftUI 按 >28 判定，不依赖
        /// KVO 是否恰好在松手帧上报过
        private func handleRelease(overscroll: CGFloat) {
            if sessionActive {
                sessionMaxOverscroll = max(sessionMaxOverscroll,
                                           overscroll)
                if isEnabled, overscroll > 0 {
                    if onPullRelease(overscroll) {
                        sessionFired = true
                        freezeScrollView()
                    }
                } else {
                    _ = onPullChange(0)
                }
                endSession(reason: "release")
                suppressUntilReset = overscroll > 0
                lastOverscroll = overscroll
            } else if !suppressUntilReset, isEnabled, overscroll > 0 {
                // KVO 没开启过会话（探针中途挂载等）：
                // 松手 overscroll 本身即证据，补记一次
                sessionActive = true
                sessionMaxOverscroll = overscroll
                sessionFired = onPullRelease(overscroll)
                if sessionFired { freezeScrollView() }
                endSession(reason: "release")
                suppressUntilReset = true
                lastOverscroll = overscroll
            }
        }

        private func endSession(reason: String) {
            guard sessionActive else { return }
            BootLog.write("albumPull maxOverscroll=\(Int(sessionMaxOverscroll.rounded())) fired=\(sessionFired) reason=\(reason)")
            sessionActive = false
            sessionMaxOverscroll = 0
            sessionFired = false
        }
    }
}

/// 相册大图预览：左右滑切换全部照片（TabView 分页，从点开的那张
/// 开始，顶部显示张数）；捏合/双击放大，放大后拖动平移看其他
/// 区域且锁定分页不误切页，缩回 1 倍恢复左右滑；未放大时下滑
/// 关闭返回；「保存到系统相册」/「编辑」作用于当前滑到的那张。
private struct PhotoViewerView: View {
    let urls: [URL]
    var onEdit: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int
    /// 自定义分页拖动量/轴锁定（续批四十一）：ScrollView
    /// 分页被页内手势+chrome 覆盖层抢走，真机左右滑不动，
    /// 改父级 DragGesture 手工分页，横滑必达
    @State private var pageDragX: CGFloat = 0
    @State private var pageDragAxis: Int = 0 // 0未定 1横 2竖
    @State private var pageSwipeUpFired = false
    /// 当前正放大（>1 倍）的页下标：非 nil 时锁定 TabView 分页，
    /// 放大平移绝不误切到下一张
    @State private var zoomedIndex: Int?
    /// 未放大下滑关闭的跟随位移（当前页上报，驱动背景变淡/控件淡出）
    @State private var dismissOffset: CGFloat = 0
    @State private var isExporting = false
    @State private var showDeleteConfirm = false
    @State private var toast: String?
    /// 上滑信息卡（仿系统相册）：滤镜名 + 拍摄参数，快速对比
    @State private var showInfo = false
    @State private var info: PhotoInfo?

    init(urls: [URL], initialIndex: Int, onEdit: @escaping (URL) -> Void) {
        self.urls = urls
        self.onEdit = onEdit
        let start = urls.isEmpty ? 0
            : min(max(initialIndex, 0), urls.count - 1)
        _currentIndex = State(initialValue: start)
    }

    private var currentURL: URL? {
        urls.indices.contains(currentIndex) ? urls[currentIndex] : urls.first
    }

    var body: some View {
        ZStack {
            // 大图页跟随浅/深（续批七十四）：浅色灰白底、
            // 深色黑底（appBackground 动态色），下滑渐淡
            Color.appBackground.opacity(1 - min(dismissOffset / 420, 0.45))
                .ignoresSafeArea()
            // 自定义横向分页（续批四十一）：旧 ScrollView
            // 分页 + 页内 simultaneous DragGesture/长按/
            // 双击 + 全屏 chrome 覆盖，横滑被抢真机滑不动。
            // 改父级单一 DragGesture 手工分页：横滑切页、
            // 竖下滑关闭、竖上滑信息卡，轴锁定互不串；
            // 页内只留双击/捏合/Live 长按/放大平移。
            GeometryReader { geo in
                let pageWidth = geo.size.width
                HStack(spacing: 0) {
                    ForEach(Array(urls.enumerated()),
                            id: \.element.path) { index, url in
                        Group {
                            if abs(index - currentIndex) <= 1 {
                                PhotoViewerPage(
                                    url: url,
                                    isCurrent: index == currentIndex,
                                    onZoomChanged: { zoomed in
                                        if zoomed {
                                            // 捏合放大清父级残留位移防串页（续批六十五）
                                            pageDragX = 0; dismissOffset = 0; pageDragAxis = 0
                                        }
                                        if zoomed, zoomedIndex != index {
                                            zoomedIndex = index
                                        } else if !zoomed,
                                                  zoomedIndex == index {
                                            zoomedIndex = nil
                                        }
                                    })
                                .equatable()
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: pageWidth,
                               height: geo.size.height)
                    }
                }
                .frame(width: pageWidth * CGFloat(max(urls.count, 1)),
                       height: geo.size.height, alignment: .leading)
                .offset(x: -CGFloat(currentIndex) * pageWidth + pageDragX,
                        y: dismissOffset)
                // 锚定左上：宽 HStack 不被 GeometryReader 居中，
                // offset 分页数学恒准；手势区只占一屏宽
                .frame(width: pageWidth, height: geo.size.height,
                       alignment: .topLeading)
                .contentShape(Rectangle())
                .simultaneousGesture(pageDragGesture(pageWidth: pageWidth))
            }
            .clipped()
            // 层级审计：分页图 0、chrome（顶/底钮）2、信息卡 3；
            // 删除确认挂下方根视图走系统呈现，恒在最上完整可见
            // 玻璃容器只包 chrome+信息卡（续批六十五），
            // 不再套整个看图页/分页图，排除吃手势嫌疑
            // ZStack 叠层（续批七十五追加）：旧 Group 在
            // GlassEffectContainer 内被纵向排布，信息卡打开
            // 把保存/编辑挤到照片中间；叠层后 chrome 位置
            // 固定底部，信息卡只盖在其上
            ZStack {
                chrome.zIndex(2)
                if showInfo {
                    infoOverlay.zIndex(3)
                }
            }
            .liquidGlassContainer(spacing: 8)
            if showDeleteConfirm {
                // 删除确认贴垃圾桶下方弹出（续批七十三）：
                // 与按钮留 11pt 空隙、箭头指回垃圾桶，
                // 不再沉底盖保存/编辑；点外或取消关闭
                Color.black.opacity(0.25).ignoresSafeArea()
                    .onTapGesture { showDeleteConfirm = false }
                    .zIndex(4)
                VStack(alignment: .trailing, spacing: 0) {
                    // 无箭头（续批七十四 Fu 定）
                    VStack(alignment: .leading, spacing: 10) {
                        Text("删除这张照片？")
                            .font(.headline)
                            .foregroundStyle(Color.appPrimaryText)
                        Text("只删 APP 相册里的副本，系统相册不受影响。Live/RAW 配对一并删除。")
                            .font(.caption)
                            .foregroundStyle(Color.appPrimaryText.opacity(0.7))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Button {
                                showDeleteConfirm = false
                            } label: {
                                Text("取消").font(.subheadline.bold())
                                    .foregroundStyle(Color.appPrimaryText)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .liquidGlass(cornerRadius: 999,
                                                 interactive: true)
                                    .contentShape(Capsule())
                            }
                            Button(role: .destructive) {
                                showDeleteConfirm = false
                                if let currentURL {
                                    PhotoSaver.AppAlbum.delete(
                                        urls: [currentURL])
                                    NotificationCenter.default.post(
                                        name: .albumContentsChanged,
                                        object: nil)
                                }
                                dismiss()
                            } label: {
                                Text("删除").font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.red, in: Capsule())
                                    .contentShape(Capsule())
                            }
                        }
                    }
                    .padding(16)
                    .frame(width: 264)
                    .liquidGlass(cornerRadius: GlassRadius.small,
                                 clearGlass: true)
                    .shadow(color: .black.opacity(0.22), radius: 10, y: 5)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .topTrailing)
                .padding(.top, 69)
                .padding(.trailing, 18)
                .transition(.scale(scale: 0.95, anchor: .topTrailing)
                    .combined(with: .opacity))
                .zIndex(5)
            }
        }
        .animation(.tapSelect, value: showDeleteConfirm)
        .task(id: currentIndex) {
            // 预取左右各两张大图（HDR 同路径），滑到不转圈
            let neighbors = [currentIndex - 2, currentIndex - 1,
                             currentIndex + 1, currentIndex + 2]
                .filter { urls.indices.contains($0) }
                .map { urls[$0] }
            AlbumImageCache.prefetchLarge(urls: neighbors)
        }
        .onChange(of: currentIndex) { _, newIndex in
            toast = nil
            dismissOffset = 0
            // 滑到新页清掉旧页的放大锁，分页不被残留状态锁死
            if zoomedIndex != newIndex { zoomedIndex = nil }
            // 信息卡开着左右滑：跟随当前张刷新，快速对比滤镜
            if showInfo { loadInfo() }
        }
        .animation(.tapSelect, value: showInfo)
        .appAppearance()
        .buttonStyle(TapPressButtonStyle())
    }

    /// 分页/下滑关闭/上滑信息卡单一手势（续批四十一，
    /// 续批四十四手感微调）：放大时整手势短路让给页内
    /// 平移（横滑分页与竖滑关图都不接）；位移满 16pt 才
    /// 轴锁定，锁死本轮方向防中途抖动串向
    private func pageDragGesture(pageWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                // 放大态整手势短路：分页/关图/信息卡全不接，
                // 捏合松手瞬间不误关、放大平移不误切页
                guard zoomedIndex == nil, !urls.isEmpty else { return }
                let w = value.translation.width
                let h = value.translation.height
                if pageDragAxis == 0 {
                    // 新一轮手势清残留收尾标记；满 16pt 才锁轴
                    pageSwipeUpFired = false
                    guard max(abs(w), abs(h)) >= 16 else { return }
                    pageDragAxis = abs(w) >= abs(h) ? 1 : 2
                }
                if pageDragAxis == 1 {
                    dismissOffset = 0
                    // 首尾渐近橡皮筋（越拉越沉、有上限），
                    // 其余跟手；替代旧线性 0.35
                    let atEdge = (currentIndex == 0 && w > 0)
                        || (currentIndex == urls.count - 1 && w < 0)
                    pageDragX = atEdge
                        ? Self.rubberBand(w, dimension: pageWidth)
                        : w
                } else if h > 0 {
                    pageDragX = 0
                    // 本轮已上滑开信息卡：与下滑关闭互斥，
                    // 同一手势后段下拖不再积 dismissOffset，
                    // 免信息卡刚弹起又被回弹/关图拉扯
                    dismissOffset = pageSwipeUpFired ? 0 : h
                } else if h < -60, !pageSwipeUpFired {
                    // 开卡前双偏移归零：先下拖后上滑的残留
                    // dismissOffset 不带进信息卡状态
                    pageDragX = 0
                    dismissOffset = 0
                    pageSwipeUpFired = true
                    openInfo()
                }
            }
            .onEnded { value in
                // 顶部统一收口：先快照本轮轴向/上滑标记，
                // 再清状态；各分支只清自己不用的那侧偏移，
                // 斜向试探/手势打断不留残影（续批四十五）
                let axis = pageDragAxis
                let swipeUpFired = pageSwipeUpFired
                pageDragAxis = 0
                pageSwipeUpFired = false
                guard zoomedIndex == nil, !urls.isEmpty else {
                    // 放大/空相册兜底：双偏移全清，捏合松手
                    // 残留的竖向偏移不串进下一轮
                    pageDragX = 0
                    dismissOffset = 0
                    return
                }
                if swipeUpFired {
                    // 本轮已开信息卡：与下滑关闭互斥，松手
                    // 只归零偏移，绝不走关图/回弹分支
                    pageDragX = 0
                    dismissOffset = 0
                    return
                }
                if axis == 1 {
                    // 翻页判定带宽度兜底：慢拖过约三成屏宽
                    // 或快扫预测量过约四成半才认账，轻微斜滑
                    // /停顿调整不误翻
                    let dragThreshold = max(50, pageWidth * 0.22)
                    let predictedThreshold = max(120, pageWidth * 0.35)
                    let w = value.translation.width
                    let predicted = value.predictedEndTranslation.width
                    var target = currentIndex
                    if w < -dragThreshold
                        || predicted < -predictedThreshold {
                        target = min(currentIndex + 1, urls.count - 1)
                    } else if w > dragThreshold
                                || predicted > predictedThreshold {
                        target = max(currentIndex - 1, 0)
                    }
                    // 首尾守卫：越界（或未过阈值）目标=当前页
                    // 时只回弹偏移，不写 currentIndex 走切页
                    // 分支，免同值赋值与偏移归零同帧跳一下
                    withAnimation(.spring(response: 0.32,
                                          dampingFraction: 0.95)) {
                        if target != currentIndex {
                            currentIndex = target
                        }
                        pageDragX = 0
                        dismissOffset = 0
                    }
                } else if axis == 2 {
                    if dismissOffset > 110
                        || value.predictedEndTranslation.height > 220 {
                        // 关图前清横向残留，离场不带斜向残影
                        pageDragX = 0
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.32,
                                              dampingFraction: 0.95)) {
                            dismissOffset = 0
                            pageDragX = 0
                        }
                    }
                } else {
                    // 未锁轴（轻触/小位移）：双偏移兜底归零
                    withAnimation(.spring(response: 0.32,
                                          dampingFraction: 0.95)) {
                        pageDragX = 0
                        dismissOffset = 0
                    }
                }
            }
    }

    /// 渐近橡皮筋（仿系统 UIScrollView 边缘阻尼）：
    /// 起步约 0.55 倍跟手，越往外越沉，上限为一屏宽，
    /// 不再线性发飘
    private static func rubberBand(_ x: CGFloat,
                                   dimension: CGFloat) -> CGFloat {
        let d = max(dimension, 1)
        let c: CGFloat = 0.55
        let magnitude = (abs(x) * d * c) / (d + c * abs(x))
        return x < 0 ? -magnitude : magnitude
    }

    private func openInfo() {
        loadInfo()
        showInfo = true
        Haptics.impact(.light)
    }

    private func loadInfo() {
        guard let url = currentURL else { return }
        info = nil
        Task { @MainActor in
            let loaded = await PhotoInfo.load(url: url)
            // 滑太快时只认当前张的结果
            if currentURL == url { info = loaded }
        }
    }

    private var infoFilterLabel: String {
        guard let info else { return "读取信息…" }
        return info.filterName
            ?? (info.isVideo ? "视频（原始录制）"
                             : "滤镜未记录（旧照片）")
    }

    /// 信息卡（统一版式，照片/Live/视频同一套行序，左右滑
    /// 对比时不跳版）：「照片信息」标题 + 类型徽标行（LIVE/RAW/
    /// HDR/视频），下方固定行 类型/文件/尺寸/时间/参数/设备/
    /// 位置/动态，缺项写「未记录」占位；下滑或点关闭收起。
    private var infoOverlay: some View {
        VStack {
            Spacer().allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    // 顶部不再显示相机/滤镜名（续批七十五追加
                    // Fu 定：长名截断只剩一字、图标重叠）；
                    // 标题固定「照片信息」，机型·滤镜移入下方
                    // 「风格」行完整换行显示
                    Text("照片信息")
                        .font(.headline)
                        .foregroundStyle(Color.appPrimaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    Button {
                        showInfo = false
                    } label: {
                        Image(systemName: "xmark")
                            .appIcon(size: 13)
                            .foregroundStyle(Color.appPrimaryText)
                            .frame(width: 32, height: 32)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                            // 热区扩到 44 全圆：旧版只有 × 字形
                            // 可点，点圆圈边缘无反应（item 2）
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("关闭信息")
                }
                if let info {
                    // 类型徽标行：Live 必有 LIVE 徽标（与大图左上
                    // 角标一致），RAW/HDR/视频同理
                    HStack(spacing: 6) {
                        if info.hasLive {
                            infoBadge("LIVE", icon: "livephoto")
                        }
                        if info.isVideo {
                            infoBadge("视频", icon: "video.fill")
                        }
                        if info.hasRaw {
                            infoBadge("RAW", icon: "doc.on.doc")
                        }
                        if info.hasHDR {
                            infoBadge("HDR", icon: "sun.max.fill")
                        }
                        if !info.hasLive && !info.isVideo
                            && !info.hasRaw && !info.hasHDR {
                            infoBadge("照片", icon: "photo")
                        }
                        Spacer(minLength: 0)
                    }
                    infoRow("风格", infoFilterLabel)
                    infoRow("类型", info.kindText)
                    infoRow("文件", info.fileName)
                    infoRow("尺寸", info.sizeText)
                    infoRow("时间", info.dateText ?? "未记录")
                    infoRow("参数", info.paramsText ?? "未记录")
                    infoRow("设备", info.deviceText ?? "未记录")
                    infoRow("位置", info.gpsText ?? "未记录")
                    infoRow("动态", info.movieText ?? "无（静态照片）")
                } else {
                    ProgressView().tint(Color.appPrimaryText)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(18)
            // Fu 定所有面板统一 clear 透明，不再垫 0.86 背板
            .liquidGlass(cornerRadius: GlassRadius.large,
                         clearGlass: true)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .contentShape(RoundedRectangle(cornerRadius: GlassRadius.large,
                                           style: .continuous))
            // simultaneous：卡片下滑关闭手势不抢 X 单点
            // （旧版 .gesture 挂整卡，X 点按被拖动手势吞）
            .simultaneousGesture(
                DragGesture(minimumDistance: 24).onEnded { value in
                if value.translation.height > 50 { showInfo = false }
            })
        }
        .transition(.panelRise)
    }

    private func infoBadge(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption2.bold())
            .foregroundStyle(Color.appPrimaryText)
            .padding(.horizontal, 9).padding(.vertical, 5)
            // 信息卡本身已是玻璃，徽标用实色底免 glass-on-glass（续批四十八）
            .background(AppTheme.fill.opacity(0.18), in: Capsule())
            .accessibilityLabel(title)
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.footnote).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                .frame(width: 36, alignment: .leading)
            Text(value)
                .font(.footnote).foregroundStyle(Color.appPrimaryText.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var chrome: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .appIcon(size: 16)
                        .foregroundStyle(Color.appPrimaryText)
                        .frame(width: ButtonSize.compact, height: ButtonSize.compact)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                        // 热区 44 全圆（旧版仅字形可点，单点
                        // 圆圈边缘落到图片手势上无反应）
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .accessibilityLabel("返回相册")
                Spacer().allowsHitTesting(false)
                Button {
                    if showInfo { showInfo = false } else { openInfo() }
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                        .frame(width: ButtonSize.compact, height: ButtonSize.compact)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                        // 热区 44 全圆（旧版仅字形可点，单点
                        // 圆圈边缘落到图片手势上无反应）
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .accessibilityLabel("照片信息（也可上滑打开）")
                Button(role: .destructive) {
                    // 先收信息卡再弹确认，弹窗不与面板叠压
                    showInfo = false
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.red)
                        .frame(width: ButtonSize.compact, height: ButtonSize.compact)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                        // 热区 44 全圆（旧版仅字形可点，单点
                        // 圆圈边缘落到图片手势上无反应）
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .disabled(currentURL == nil)
                .accessibilityLabel("删除这张照片")
                if urls.count > 1 {
                    Text("\(currentIndex + 1) / \(urls.count)")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .liquidGlass(cornerRadius: 999)
                        .allowsHitTesting(false)
                        .accessibilityLabel("第 \(currentIndex + 1) 张，共 \(urls.count) 张")
                }
            }
            Spacer().allowsHitTesting(false)
            if let toast, !showInfo {
                Text(toast)
                    .font(.footnote).foregroundStyle(Color.appPrimaryText)
                    .lineLimit(2).multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .liquidGlass(cornerRadius: 999)
                    .allowsHitTesting(false)
                    .padding(.bottom, 10)
            }
            HStack {
                Button {
                    exportToSystem()
                } label: {
                    Group {
                        if isExporting {
                            ProgressView().tint(Color.appPrimaryText)
                        } else {
                            Label("保存", systemImage: "square.and.arrow.down")
                                .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                                .lineLimit(1).minimumScaleFactor(0.8).fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                    .contentShape(Capsule())
                }
                .disabled(isExporting || currentURL == nil)
                .accessibilityLabel("保存")
                Spacer().allowsHitTesting(false)
                Button {
                    if let currentURL { onEdit(currentURL) }
                } label: {
                    Label("编辑", systemImage: "slider.horizontal.3")
                        .font(.subheadline.bold()).foregroundStyle(AppTheme.onAccent)
                        .padding(.horizontal, 20).padding(.vertical, 9)
                        .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                        .contentShape(Capsule())
                }
                .disabled(currentURL == nil)
                .accessibilityLabel("编辑这张照片")
            }
            // 信息卡打开时保存/编辑淡出不可点（续批七十五
            // 追加），占位保留位置固定底部不被面板挤压；
            // 关闭面板恢复。顶栏返回/信息/删除/计数不变
            .opacity(showInfo ? 0 : (dismissOffset > 8 ? 0.25 : 1))
            .allowsHitTesting(!showInfo)
            .accessibilityHidden(showInfo)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    /// 导出当前滑到的那张（同名 Live/RAW 配对由 exportToSystem 一并处理）
    private func exportToSystem() {
        guard !isExporting, let target = currentURL else { return }
        isExporting = true
        toast = nil
        Task {
            do {
                try await PhotoSaver.AppAlbum.exportToSystem(url: target)
                isExporting = false
                Haptics.success()
                toast = "已保存到系统相册"
            } catch {
                isExporting = false
                toast = "导出失败：\(error.localizedDescription)"
            }
        }
    }
}

/// Live 原生播放层（续批六十六）：AVPlayerLayer 直出，
/// 无 SwiftUI VideoPlayer 控制条层级，画面等比完整显示
/// 与静图 scaledToFit 口径一致
private struct LivePlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: PlayerLayerUIView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
    }
    final class PlayerLayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// 大图单页：捏合/双击放大、放大平移（带边界）、未放大下滑关闭。
/// 拖动手势与 TabView 分页同时识别（simultaneousGesture）：横滑
/// 交给分页切图，本页只处理竖直下滑与放大后的平移；放大状态经
/// onZoomChanged 上报父级锁定分页。滑走后自动复位缩放。
private struct PhotoViewerPage: View, Equatable {
    let url: URL
    var isCurrent: Bool

    /// 只比 url/当前页：父级 dismissOffset/信息卡等状态变化
    /// 不再重建全部邻页（页内缩放/图片状态照常更新）
    static func == (lhs: PhotoViewerPage, rhs: PhotoViewerPage) -> Bool {
        lhs.url == rhs.url && lhs.isCurrent == rhs.isCurrent
    }
    var onZoomChanged: (Bool) -> Void
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var loadFailed = false
    /// Live 长按播放：配对 .MOV 播放器，按住播松开停回静图
    @State private var livePlayer: AVPlayer?
    @State private var livePlaying = false
    /// 手指仍按住：播完循环重播，松手才停（续批六十八）
    @State private var liveHolding = false
    /// 长按计时令牌：按下起表 0.22 秒（轻触发，爸爸反馈
    /// 0.35 秒需刻意用力按），松手/大移动作废
    @State private var livePressToken = UUID()
    @State private var livePressArmed = false
    @State private var liveScale: CGFloat = 1
    /// Live 配对路径只查一次（旧版 computed 每帧 body 都查
    /// 文件系统，捏合/平移时每帧一次 syscall）
    @State private var liveURL: URL?
    /// 已上报的放大态：只在跨过 1 倍阈值时回调父级
    @State private var reportedZoomed = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear
                // 静图恒在层级里（Live 播放时只被 player 盖住）：
                // 旧版播放时把 Image 换成 VideoPlayer，长按手势
                // 挂在 Image 上随之下树被取消、onEnded 不触发，
                // 松手/播完都停在视频帧，下滑/分页手势一并丢失。
                if let image {
                    // HDR EDR 显示（Fu：大图要像视频一样亮）：
                    // loadImage 用 UIImageReader 保 gain map 解码，
                    // 这里 allowedDynamicRange(.high) 放行 EDR
                    // headroom；SDR 图无 gain map 时无副作用。
                    // 旧版 ImageIO 缩略图降采样把 gain map 剥掉，
                    // 大图恒 SDR 暗于视频/Live。
                    Image(uiImage: image)
                        .resizable().scaledToFit()
                        .allowedDynamicRange(.high)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(scale)
                        .offset(x: offset.width, y: offset.height)
                        // 整框（含黑边）都是手势区，上滑/下滑
                        // 从黑边起手也认；chrome 按钮在上层
                        // 且热区完整，单点优先于本页手势
                        .contentShape(Rectangle())
                        // 1倍时页内拖动不参与识别（续批六十五）：
                        // 旧版回调 return 仍消费触摸，父级分页
                        // 永远收不到横滑；放大后才启用平移
                        .simultaneousGesture(dragGesture(
                            container: geo.size, image: image),
                            including: scale > 1.01 ? .all : .none)
                        .simultaneousGesture(magnificationGesture(
                            container: geo.size, image: image))
                        .onTapGesture(count: 2) { toggleZoom() }
                        // 长按识别即播（爸爸反馈）：旧
                        // onLongPressGesture perform 被手势链
                        // 拖到松手才触发，长按不松不播、松手
                        // 才震动播放。改按下即起表 0.22 秒
                        // 轻触发（原 0.35 秒+移动超 10pt 作废，
                        // 手指稍滚就取消、感觉需刻意用力按），
                        // 到点仍按住就震动+播放，松手停播
                        // （原生逻辑）；移动超 20pt 才作废，
                        // 让位分页/下滑/放大平移
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let moved = hypot(
                                        value.translation.width,
                                        value.translation.height)
                                    if moved > 20 {
                                        livePressToken = UUID()
                                        livePressArmed = false
                                        if livePlaying { stopLive() }
                                        return
                                    }
                                    guard !livePressArmed,
                                          !livePlaying else { return }
                                    livePressArmed = true
                                    let token = UUID()
                                    livePressToken = token
                                    DispatchQueue.main.asyncAfter(
                                        deadline: .now() + 0.22) {
                                        guard livePressToken == token,
                                              livePressArmed else { return }
                                        BootLog.write("album live longPress recognized liveURL=\(liveURL != nil) scale=\(scale) playing=\(livePlaying)")
                                        liveHolding = true
                                        startLive()
                                    }
                                }
                                .onEnded { _ in
                                    livePressToken = UUID()
                                    livePressArmed = false
                                    if livePlaying { stopLive() }
                                })
                    // Live 播放层盖在静图上但不吃手势：下滑关闭/
                    // 横滑分页/松手停止全部穿透到静图手势
                    if livePlaying, let livePlayer {
                        // 原生播放层（续批六十六）：SwiftUI
                        // VideoPlayer 带控制条层级且现建现播
                        // 首帧慢；AVPlayerLayer 直出无控件
                        LivePlayerLayerView(player: livePlayer)
                            .frame(width: geo.size.width,
                                   height: geo.size.height)
                            .scaleEffect(liveScale)
                            .allowsHitTesting(false)
                    }
                } else if loadFailed {
                    Text("这张照片无法读取")
                        .font(.footnote).foregroundStyle(Color.appPrimaryText.opacity(0.85))
                } else {
                    ProgressView().tint(Color.appPrimaryText)
                }
                if liveURL != nil {
                    VStack {
                        HStack {
                            Label("LIVE", systemImage: "livephoto")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.appPrimaryText)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .liquidGlass(cornerRadius: 999)
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 18).padding(.top, 64)
                    .allowsHitTesting(false)
                }
                if scale > 1.01 {
                    VStack {
                        HStack {
                            Spacer()
                            Text(String(format: "%.1f×", scale))
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(Color.appPrimaryText)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .liquidGlass(cornerRadius: 999)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 18).padding(.top, 64)
                    .allowsHitTesting(false)
                }
            }
        }
        .task(id: url.path) {
            if liveURL == nil {
                let candidate = url.deletingPathExtension()
                    .appendingPathExtension("MOV")
                let exists = await Task.detached(priority: .utility) {
                    FileManager.default.fileExists(atPath: candidate.path)
                }.value
                if exists, !Task.isCancelled { liveURL = candidate }
            }
            // 当前页预载 Live 播放器（续批六十六）：长按
            // 时现建 player+seek+play 首帧迟到、像只播
            // 两帧；预先建好停在 0 秒，长按即播
            if isCurrent { prepareLivePlayer() }
            await loadImage()
        }
        .onChange(of: isCurrent) { _, current in
            // 滑走即复位：回来是 1 倍全图，分页锁也随之释放
            if !current { resetZoom(); stopLive() }
            else { prepareLivePlayer() }
        }
        .onDisappear { releaseLivePlayer() }
        // 播到结尾自动停并移除 player 回静图（按住不松也恢复，
        // 不停在最后一帧）；只认本页 player 的 item
        .onReceive(NotificationCenter.default.publisher(
            for: .AVPlayerItemDidPlayToEndTime)) { note in
            if let item = note.object as? AVPlayerItem,
               item === livePlayer?.currentItem {
                // 原生逻辑（续批七十五）：长按一次只播一次，
                // 播完停回封面，绝不循环
                stopLive()
            }
        }
    }

    /// 预载播放器停在 0 秒（续批六十六）：本地文件
    /// 缓冲拉满、不等缓冲策略，长按即刻出帧
    private func prepareLivePlayer() {
        // 进相册预热触感引擎/常驻 generator（爸爸转发
        // 排查第 3 类）：相机切相册后引擎可能已停，
        // 长按首击不等冷启动
        Haptics.primeLive()
        guard livePlayer == nil, let liveURL else { return }
        try? AVAudioSession.sharedInstance().setCategory(
            .playback, mode: .moviePlayback)
        // 类别切换失败仍停在录音会话时也不抑制触感
        try? AVAudioSession.sharedInstance()
            .setAllowHapticsAndSystemSoundsDuringRecording(true)
        try? AVAudioSession.sharedInstance().setActive(true)
        let item = AVPlayerItem(url: liveURL)
        item.preferredForwardBufferDuration = 3
        // 预载轨道/时长（续批六十九）：长按时现解析
        // 容器首帧迟到、像只动两下；当前页先备好
        item.asset.loadValuesAsynchronously(
            forKeys: ["tracks", "duration", "playable"]) {}
        let player = AVPlayer(playerItem: item)
        player.volume = 1
        player.isMuted = false
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        livePlayer = player
    }

    private func startLive() {
        guard scale <= 1.01, liveURL != nil, !livePlaying else {
            BootLog.write("album live startLive skipped scale=\(scale) liveURL=\(liveURL != nil) playing=\(livePlaying)")
            return
        }
        // 音频会话先切再震（爸爸转发排查第 3 类）：旧序
        // 先震后切，会话还停在相机 playAndRecord 时
        // UIFeedback 被系统抑制，相册首击无震。Live MOV
        // 有 AAC 音轨，播放前切 playback 并激活，
        // 同系统相册行为；allowHaptics 兜底类别切换失败
        try? AVAudioSession.sharedInstance().setCategory(
            .playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance()
            .setAllowHapticsAndSystemSoundsDuringRecording(true)
        try? AVAudioSession.sharedInstance().setActive(true)
        // 原生逻辑（续批七十五）：长按识别瞬间震动，
        // 再开始播放，不等播完。用相册独立 livePlay，
        // 不吃相机 livePress 的 0.3 秒共享防抖
        Haptics.livePlay()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { liveScale = 1.02 }
        prepareLivePlayer()
        guard let livePlayer else { return }
        livePlayer.isMuted = false
        livePlayer.volume = 1
        // 音轨存在性/启用诊断（续批七十五修无声）
        let audioTracks = livePlayer.currentItem?.tracks.filter {
            $0.assetTrack?.mediaType == .audio
        } ?? []
        audioTracks.forEach { $0.isEnabled = true }
        BootLog.write("live play audioTracks=\(audioTracks.count) muted=\(livePlayer.isMuted) volume=\(livePlayer.volume) category=\(AVAudioSession.sharedInstance().category.rawValue)")
        // 已播过才回 0 秒（容差 0 精确回首帧），
        // 预载停在 0 秒时直接播不 seek
        livePlaying = true
        if livePlayer.currentTime().seconds > 0.05 {
            livePlayer.seek(to: .zero, toleranceBefore: .zero,
                            toleranceAfter: .zero) { _ in
                if liveHolding {
                    livePlayer.playImmediately(atRate: 1)
                }
            }
        } else {
            livePlayer.playImmediately(atRate: 1)
        }
    }

    /// 停播回静图并回 0 秒待下次长按（续批六十六）：
    /// player 保留预载不销毁，播放层随 livePlaying
    /// 撤下，静图手势/分页/下滑立即恢复
    private func stopLive() {
        // 松手/播完不震（Fu 2026-12-31：长按全程只
        // 开始播时震一次，旧版这里补的 light 是第三记）
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { liveScale = 1 }
        liveHolding = false
        livePlayer?.pause()
        livePlaying = false
        livePlayer?.seek(to: .zero, toleranceBefore: .zero,
                         toleranceAfter: .zero)
    }

    /// 页面销毁才真正释放 player（邻页不常驻解码器）
    private func releaseLivePlayer() {
        livePlayer?.pause()
        livePlayer?.replaceCurrentItem(with: nil)
        livePlaying = false
        liveHolding = false
        liveScale = 1
        livePlayer = nil
    }

    private func resetZoom() {
        scale = 1
        baseScale = 1
        offset = .zero
        baseOffset = .zero
        reportZoom(false)
    }

    // MARK: 手势（放大平移 / 下滑关闭 / 横滑切页互不冲突）

    private func magnificationGesture(container: CGSize,
                                      image: UIImage) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(max(baseScale * value, 1), 5)
                offset = clamped(offset, scale: scale,
                                 container: container, image: image)
                reportZoom(scale > 1.01)
            }
            .onEnded { _ in
                baseScale = scale
                if scale <= 1.01 {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        scale = 1
                        offset = .zero
                    }
                    baseScale = 1
                    baseOffset = .zero
                    reportZoom(false)
                } else {
                    baseOffset = offset
                    reportZoom(true)
                }
            }
    }

    private func dragGesture(container: CGSize, image: UIImage) -> some Gesture {
        // 只处理放大平移（续批四十一）：未放大横滑分页/
        // 竖滑关闭信息卡全归父级单一手势，页内拖动
        // 不再与分页抢识别（旧版 simultaneous DragGesture
        // 是大图左右滑不动的真凶）
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if livePlaying,
                   abs(value.translation.width) > 40
                    || abs(value.translation.height) > 40 {
                    stopLive()
                }
                guard scale > 1.01 else { return }
                offset = clamped(
                    CGSize(width: baseOffset.width + value.translation.width,
                           height: baseOffset.height + value.translation.height),
                    scale: scale, container: container, image: image)
            }
            .onEnded { _ in
                if scale > 1.01 { baseOffset = offset }
            }
    }

    private func toggleZoom() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            if scale > 1.01 {
                scale = 1
                offset = .zero
            } else {
                scale = 2.5
            }
        }
        baseScale = scale
        baseOffset = offset
        reportZoom(scale > 1.01)
    }

    private func reportZoom(_ zoomed: Bool) {
        guard zoomed != reportedZoomed else { return }
        reportedZoomed = zoomed
        onZoomChanged(zoomed)
    }

    /// 平移边界：放大后图片超出容器的部分才可平移，边缘不露黑边外
    private func clamped(_ proposed: CGSize, scale: CGFloat,
                         container: CGSize, image: UIImage) -> CGSize {
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let fit = min(container.width / imageSize.width,
                      container.height / imageSize.height)
        let displayed = CGSize(width: imageSize.width * fit * scale,
                               height: imageSize.height * fit * scale)
        let maxX = max(0, (displayed.width - container.width) / 2)
        let maxY = max(0, (displayed.height - container.height) / 2)
        return CGSize(width: min(max(proposed.width, -maxX), maxX),
                      height: min(max(proposed.height, -maxY), maxY))
    }

    private func loadImage() async {
        guard image == nil else { return }
        // HDR 大图走共享缓存（去重：预取/邻页同图只解一次，
        // gain map 保留逻辑在 AlbumImageCache.loadLarge）
        let loaded = await AlbumImageCache.loadLarge(url: url)
        guard !Task.isCancelled else { return }
        image = loaded
        loadFailed = loaded == nil
    }
}

/// 相册上滑信息卡数据（统一拍摄信息）：照片/Live/视频同一
/// 字段集——滤镜名（EXIF UserComment）+ 类型/尺寸/时间/参数/
/// 设备/位置 + 动态影像（Live 配对或视频本体：时长·分辨率·
/// 帧率）。async load（AVAsset 元数据异步读），主线程展示。
struct PhotoInfo {
    var fileName: String
    var filterName: String?
    /// 照片 / Live 照片 / 视频（+ RAW/HDR 后缀）
    var kindText: String
    var sizeText: String
    var dateText: String?
    var paramsText: String?
    var deviceText: String?
    var gpsText: String?
    /// Live 配对/视频本体信息；静态照片为 nil
    var movieText: String?
    var hasLive: Bool
    var hasRaw: Bool
    var hasHDR: Bool
    var isVideo: Bool

    private static let videoExtensions: Set<String> =
        ["mov", "mp4", "m4v"]

    static func load(url: URL) async -> PhotoInfo? {
        let base = url.deletingPathExtension()
        let isVideo = videoExtensions.contains(
            url.pathExtension.lowercased())
        let liveURL = base.appendingPathExtension("MOV")
        let hasLive = !isVideo && FileManager.default.fileExists(
            atPath: liveURL.path)
        let hasRaw = FileManager.default.fileExists(
            atPath: base.appendingPathExtension("DNG").path)
        let fileSize = (try? url.resourceValues(
            forKeys: [.fileSizeKey]))?.fileSize ?? 0
        var info = PhotoInfo(
            fileName: url.lastPathComponent,
            filterName: nil, kindText: "", sizeText: "",
            dateText: nil, paramsText: nil, deviceText: nil,
            gpsText: nil, movieText: nil,
            hasLive: hasLive, hasRaw: hasRaw,
            hasHDR: false, isVideo: isVideo)

        if isVideo {
            await fillVideo(&info, url: url, fileSize: fileSize)
        } else {
            // 按需读元数据（续批二十）：CGImageSourceCreateWithURL
            // 只读 EXIF/gain map 存在性，不把 24/48MP 原图
            // 整张读入内存，左右滑信息卡内存不抖。
            guard let source = CGImageSourceCreateWithURL(
                    url as CFURL, nil) else { return nil }
            fillPhoto(&info, source: source, fileSize: fileSize)
            if hasLive {
                info.movieText = await movieSummary(url: liveURL)
            }
        }
        var kind = isVideo ? "视频" : hasLive ? "Live 照片" : "照片"
        if hasRaw { kind += " · RAW" }
        if info.hasHDR { kind += " · HDR" }
        info.kindText = kind
        return info
    }

    // MARK: 照片（EXIF）

    /// 参数/设备/时间/位置/滤镜统一走 PhotoSaver.ShootingInfo
    /// 解析（续批二十），信息卡不再自 parse EXIF 字典，
    /// 与编辑页/水印/导出同一口径不漂移。
    private static func fillPhoto(_ info: inout PhotoInfo,
                                  source: CGImageSource,
                                  fileSize: Int) {
        info.hasHDR = PhotoSaver.hasGainMap(source)
        let shot = PhotoSaver.shootingInfo(from: source)
        // 原生判定（9/10）：写了「原片」或无滤镜名但有
        // 拍摄元数据（设备/镜头/参数/时间任一）= 原生无
        // 模拟，不再误报「滤镜未记录（旧照片）」；两者皆
        // 无才是真旧照片。导入的系统原图同理显示原生。
        let recorded = shot.filterName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasMetadata = shot.make != nil || shot.model != nil
            || shot.lensModel != nil
            || !shot.summaryLine.isEmpty
            || shot.dateTimeOriginal != nil
        if recorded == "原片" || recorded == "原生" {
            info.filterName = "原生"
        } else if let recorded, !recorded.isEmpty {
            info.filterName = recorded
        } else {
            info.filterName = hasMetadata ? "原生" : nil
        }
        var sizeParts: [String] = []
        if let w = shot.pixelWidth, let h = shot.pixelHeight,
           w > 0, h > 0 {
            sizeParts.append("\(w) × \(h)")
            sizeParts.append(String(format: "%.0f MP",
                                    Double(w * h) / 1_000_000))
        }
        sizeParts.append(String(format: "%.1f MB",
                                Double(fileSize) / 1_000_000))
        info.sizeText = sizeParts.joined(separator: " · ")
        if let date = shot.dateTimeOriginal {
            info.dateText = formatDate(date)
        }
        info.paramsText = shot.summaryLine.isEmpty
            ? nil : shot.summaryLine
        info.deviceText = shot.cameraLine.isEmpty
            ? nil : Self.localizedDevice(shot.cameraLine)
        if let lat = shot.latitude, let lon = shot.longitude {
            info.gpsText = String(format: "%.5f, %.5f", lat, lon)
        }
    }

    // MARK: 视频本体 / Live 配对（AVAsset）

    private static func fillVideo(_ info: inout PhotoInfo,
                                  url: URL, fileSize: Int) async {
        let asset = AVURLAsset(url: url)
        var sizeParts: [String] = []
        if let track = try? await asset.loadTracks(
            withMediaType: .video).first {
            let natural = (try? await track.load(.naturalSize)) ?? .zero
            let transform = (try? await track.load(
                .preferredTransform)) ?? .identity
            let display = natural.applying(transform)
            let w = Int(abs(display.width).rounded())
            let h = Int(abs(display.height).rounded())
            if w > 0, h > 0 { sizeParts.append("\(w) × \(h)") }
            if let fps = try? await track.load(.nominalFrameRate),
               fps > 0 {
                info.paramsText = String(format: "%.0f fps", fps)
            }
        }
        sizeParts.append(String(format: "%.1f MB",
                                Double(fileSize) / 1_000_000))
        info.sizeText = sizeParts.joined(separator: " · ")
        info.movieText = await movieSummary(url: url)
        if let item = try? await asset.load(.creationDate),
           let date = try? await item.load(.dateValue) {
            info.dateText = formatDate(date)
        }
        if let metadata = try? await asset.load(.metadata) {
            var deviceParts: [String] = []
            for item in metadata {
                guard let id = item.identifier else { continue }
                if id == .commonIdentifierMake
                    || id == .commonIdentifierModel,
                   let value = try? await item.load(.stringValue),
                   !value.isEmpty {
                    deviceParts.append(value)
                }
                if id == .quickTimeMetadataLocationISO6709,
                   let value = try? await item.load(.stringValue),
                   !value.isEmpty {
                    info.gpsText = value
                }
            }
            if !deviceParts.isEmpty {
                info.deviceText = Self.localizedDevice(
                    deviceParts.joined(separator: " "))
            }
        }
    }

    /// 动态影像一行：时长 · 分辨率 · 帧率（Live 配对/视频共用）
    private static func movieSummary(url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        var parts: [String] = []
        if let duration = try? await asset.load(.duration),
           duration.seconds.isFinite, duration.seconds > 0 {
            parts.append(String(format: "%.1f 秒", duration.seconds))
        }
        if let track = try? await asset.loadTracks(
            withMediaType: .video).first {
            let natural = (try? await track.load(.naturalSize)) ?? .zero
            let transform = (try? await track.load(
                .preferredTransform)) ?? .identity
            let display = natural.applying(transform)
            let w = Int(abs(display.width).rounded())
            let h = Int(abs(display.height).rounded())
            if w > 0, h > 0 { parts.append("\(w) × \(h)") }
            if let fps = try? await track.load(.nominalFrameRate),
               fps > 0 {
                parts.append(String(format: "%.0f fps", fps))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 设备/镜头行中文化（10）：EXIF LensModel 英文镜头名
    /// （如 iPhone 16 Pro back triple camera 6.765mm f/1.78）
    /// 显示为中文镜头名，长词组优先替换、大小写不敏感，
    /// 机型/焦距/光圈原样保留
    private static func localizedDevice(_ text: String) -> String {
        var result = text
        let pairs: [(String, String)] = [
            ("back triple camera", "主摄像头"),
            ("back dual camera", "主摄像头"),
            ("back ultra wide camera", "超广角摄像头"),
            ("back telephoto camera", "长焦摄像头"),
            ("back wide camera", "主摄像头"),
            ("back camera", "主摄像头"),
            ("front camera", "前置摄像头"),
            ("ultra wide camera", "超广角摄像头"),
            ("telephoto camera", "长焦摄像头"),
        ]
        for (english, chinese) in pairs {
            result = result.replacingOccurrences(
                of: english, with: chinese,
                options: .caseInsensitive)
        }
        return result
    }

    private static func formatDate(_ date: Date) -> String {
        let out = DateFormatter()
        out.locale = Locale(identifier: "zh_CN")
        out.dateFormat = "yyyy年M月d日 HH:mm"
        return out.string(from: date)
    }
}
