import Foundation
import QuartzCore

/// Developer aid for tuning scroll tracking. When the `debugScrollTrace`
/// default is on, writes a CSV of scroll events and the positions Slack reports
/// for each encrypted message to ~/Library/Logs/Veil/scroll-trace.csv.
/// Numbers only: no message text, no ciphertext, no channel names.
///
///     S,time,deltaY,precise,phase,momentumPhase,pointerX,pointerY
///     A,time,cardIndex,axY,axHeight,shownY
enum ScrollTrace {
    static let enabled = UserDefaults.standard.bool(forKey: "debugScrollTrace")
    private static let queue = DispatchQueue(label: "veil.scroll-trace")
    private static var handle: FileHandle? = {
        guard enabled else { return nil }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Veil")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("scroll-trace.csv")
        FileManager.default.createFile(atPath: url.path, contents: Data("kind,t,a,b,c,d,e,f\n".utf8))
        return try? FileHandle(forWritingTo: url)
    }()

    static func log(_ fields: [Any]) {
        guard enabled else { return }
        let line = fields.map { "\($0)" }.joined(separator: ",") + "\n"
        queue.async {
            handle?.seekToEndOfFile()
            handle?.write(Data(line.utf8))
        }
    }

    static var now: String { String(format: "%.4f", CACurrentMediaTime()) }
}
