import Foundation
import Darwin

/// Only open the private, process-announced log, never search other sessions.
final class SessionLog {
    private var file: FileHandle?
    private(set) var diagnostics = StreamDiagnostics()
    private(set) var readBytes = 0
    let started:Date
    init(started: Date = Date()) { self.started = started }

    static func announcedPath(_ data: Data) -> String? {
        let line = String(decoding:data.prefix(8192),as:UTF8.self)
        guard let range = line.range(of:#"/tmp/Moonlight-[0-9]{1,16}\.log\b"#, options:.regularExpression) else { return nil }
        return String(line[range])
    }

    func attach(_ path:String) -> Bool {
        guard file == nil, Self.announcedPath(Data(path.utf8)) == path else { return false }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_uid == getuid(),
              st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              Double(st.st_mtimespec.tv_sec) >= started.timeIntervalSince1970 - 2 else {
            close(fd)
            return false
        }
        file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        return true
    }

    // At most 64 KiB on each poll. Never reread the growing file or persist raw lines.
    @discardableResult func poll() -> Bool {
        guard let file, let chunk = try? file.read(upToCount:65_536), !chunk.isEmpty else { return false }
        readBytes += chunk.count
        diagnostics.ingest(String(decoding:chunk,as:UTF8.self))
        return true
    }

    func finish() {
        for _ in 0..<32 { if !poll() { break } }
        diagnostics.finish()
        try? file?.close()
        file = nil
    }
}

struct SessionSummary: Codable, Identifiable {
    var id:UUID
    let when:Date
    let title:String
    let text:String
    let failed:Bool

    init(id:UUID, time:Date, request:Settings, diagnostics:StreamDiagnostics, modes:RefreshTargets?) {
        self.id=id
        when=time
        failed=diagnostics.hasDeviceLoss
        title="请求 \(request.fps) FPS · \((request.renderer ?? .metal).title)"
        text = (modes.map { "Windows \($0.windowsHz) Hz · Mac \($0.macHz) Hz\n" } ?? "") + diagnostics.summary
    }
}

struct SessionArchive {
    let url:URL
    init(folder:URL = Settings.folder) { url=folder.appendingPathComponent("session-summaries.json") }
    func load() -> [SessionSummary] {
        guard let data=try? Data(contentsOf:url), let rows=try? JSONDecoder().decode([SessionSummary].self,from:data) else {return []}
        return Array(rows.prefix(12))
    }
    func save(_ rows:[SessionSummary]) throws {
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(Array(rows.prefix(12))).write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
}
