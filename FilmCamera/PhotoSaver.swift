import AVFoundation
import CoreImage
import Photos
import UIKit

/// 保存到相册：静态图 / Live Photo（照片+配对视频）/ 胶片化 Live 视频导出。
enum PhotoSaver {

    static func requestAuthorization() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// 保存胶片处理后的静态图；如有 Live 视频，先把视频也套同一胶片管线再成对保存，
    /// 这样长按 Live Photo 时动态部分与静态图影调一致。
    static func save(stillJPEG: Data, liveMovieURL: URL?,
                     stock: FilmStock, adj: FilmAdjustments, cubeLUT: CubeLUT?,
                     rawData: Data? = nil) async throws {
        var processedMovie: URL? = nil
        if let liveMovieURL {
            processedMovie = try? await processMovie(url: liveMovieURL, stock: stock,
                                                     adj: adj, cubeLUT: cubeLUT)
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: stillJPEG, options: nil)
            if let rawData {
                // RAW/ProRAW 原片作为 alternate 资源与成片成对保存（相册里可切换查看）
                let rawOptions = PHAssetResourceCreationOptions()
                rawOptions.originalFilename = "FilmCamera-RAW.dng"
                request.addResource(with: .alternatePhoto, data: rawData, options: rawOptions)
            }
            if let movie = processedMovie ?? liveMovieURL {
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                request.addResource(with: .pairedVideo, fileURL: movie, options: options)
            }
        }
    }

    static func saveStill(jpeg: Data) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: jpeg, options: nil)
        }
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
        videoComposition.renderSize = CGSize(width: abs(renderSize.width),
                                             height: abs(renderSize.height))
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-film-\(UUID().uuidString).mov")
        guard let exporter = AVAssetExportSession(asset: composition,
                                                  presetName: AVAssetExportPresetHighestQuality)
        else { throw NSError(domain: "FilmCamera", code: 2) }
        exporter.videoComposition = videoComposition
        exporter.outputURL = outURL
        exporter.outputFileType = .mov
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { cont.resume() }
        }
        if exporter.status == .completed { return outURL }
        throw exporter.error ?? NSError(domain: "FilmCamera", code: 3)
    }
}
