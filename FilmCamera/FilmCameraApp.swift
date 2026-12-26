import SwiftUI
import UIKit

/// 启动打点日志：写到 Documents/crashlog.txt（「文件」App 里可查看/分享）。
/// 闪退后看最后一行停在哪一步，即可定位。
enum BootLog {
    private static let queue = DispatchQueue(label: "film.camera.bootlog")
    private static var started = false

    static func start() {
        queue.sync {
            guard !started else { return }
            started = true
            NSSetUncaughtExceptionHandler { exception in
                BootLog.write("UNCAUGHT EXCEPTION: \(exception.name.rawValue) \(exception.reason ?? "") \(exception.callStackSymbols.joined(separator: " | "))")
            }
        }
        write("=== launch \(Date()) iOS \(UIDevice.current.systemVersion) \(UIDevice.current.model) ===")
    }

    static func write(_ message: String) {
        // 同步落盘：异步写在崩溃瞬间会丢最后几行检查点，定位不到崩溃点。
        // 只在关键节点调用，频率低，同步开销可接受。
        queue.sync {
            guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            else { return }
            let url = docs.appendingPathComponent("crashlog.txt")
            let line = "[\(Date())] \(message)\n"
            if let data = line.data(using: .utf8) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                } else {
                    try? data.write(to: url)
                }
            }
        }
    }
}

@main
struct FilmCameraApp: App {
    init() {
        BootLog.start()
        BootLog.write("App init")
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}
