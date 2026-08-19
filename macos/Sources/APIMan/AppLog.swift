import Foundation

/// Minimal file logger for troubleshooting. Writes to
/// `~/Library/Logs/APIMan/apiman.log`. Never log secrets: API keys, master
/// passwords, vault keys, tokens — log presence/metadata only.
enum AppLog {
    private static let queue = DispatchQueue(label: "apiman.log", qos: .utility)

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static var fileHandle: FileHandle? = {
        let fm = FileManager.default
        guard let logsDir = fm.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs/APIMan", isDirectory: true) else {
            return nil
        }
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let url = logsDir.appendingPathComponent("apiman.log")
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        return try? FileHandle(forWritingTo: url)
    }()

    /// Location of the log file, for display/debugging.
    static var logFileURL: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs/APIMan/apiman.log")
    }

    static func info(_ message: String) {
        write("INFO", message)
    }

    static func error(_ message: String) {
        write("ERROR", message)
    }

    private static func write(_ level: String, _ message: String) {
        let line = "\(dateFormatter.string(from: Date())) [\(level)] \(message)\n"
        queue.async {
            fileHandle?.seekToEndOfFile()
            fileHandle?.write(Data(line.utf8))
        }
    }
}
