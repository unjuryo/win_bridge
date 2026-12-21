import Foundation
@main struct LogTests {
    static func main() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:tmp)}
        let path="/tmp/Moonlight-\(Int.random(in:100000000000...999999999999)).log"
        let file=URL(fileURLWithPath:path)
        let reader=SessionLog()
        precondition(SessionLog.announcedPath(Data("Log \(path)\n".utf8)) == path)
        precondition(!reader.attach("/tmp/other-file"))
        let text="Video stream is 3840x2160x160 (format 0x100)\nRenderer 'Metal' chosen\n"
        try Data(text.utf8).write(to:file,options:.withoutOverwriting)
        defer { try? FileManager.default.removeItem(at:file) }
        precondition(reader.attach(path))
        precondition(reader.poll() && reader.diagnostics.renderer=="Metal")
        precondition(!reader.poll())
        let h=try FileHandle(forWritingTo:file)
        try h.seekToEnd()
        try h.write(contentsOf:Data("sensitive text\n00:00:20 - VK_ERROR_DEVI".utf8))
        precondition(reader.poll() && !reader.diagnostics.hasDeviceLoss)
        try h.write(contentsOf:Data("CE_LOST\nRendering frame rate: 155.22 FPS".utf8))
        try h.close()
        reader.finish()
        precondition(reader.diagnostics.hasDeviceLoss && reader.diagnostics.deviceLostCount==1)
        precondition(reader.diagnostics.summary.contains("155.22") && !reader.diagnostics.summary.contains("sensitive"))
        let archive=SessionArchive(folder:tmp)
        let rows=(0..<14).map { _ in SessionSummary(id:UUID(),time:Date(),request:Settings(),diagnostics:reader.diagnostics,modes:nil) }
        try archive.save(rows)
        let kept=archive.load()
        precondition(kept.count==12 && kept.first?.failed==true && kept.first?.id==rows.first?.id)
        print("Session log tail, redaction and retention passed")
    }
}
