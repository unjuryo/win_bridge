import Foundation

/// Incremental, per-session parser. Keep numeric fields and known labels only.
/// Moonlight logs can also contain pairing details and signed URLs.
struct StreamDiagnostics: Sendable {
    private(set) var stream: String?
    private(set) var renderer: String?
    private(set) var deviceLostCount = 0
    private(set) var firstDeviceLossTime: String?
    var hasDeviceLoss: Bool { deviceLostCount > 0 }

    private var codec: String?
    private var targetKbps: Int?
    private var received: String?
    private var decoded: String?
    private var rendered: String?
    private var decodeMS: String?
    private var queueMS: String?
    private var networkDrop: String?

    // Bound the unfinished line across reads. A slice into a full log must
    // never be retained, including after a rapid series of duplicate errors.
    private static let maxLine = 2048
    private var partial: [UInt8] = []
    private var skipping = false

    mutating func ingest(_ text: String) {
        var bytes = text.utf8[...]
        while !bytes.isEmpty {
            let end = bytes.firstIndex { $0 == 10 || $0 == 13 }
            let fragment = bytes[..<(end ?? bytes.endIndex)]
            if !skipping {
                if fragment.count > Self.maxLine - partial.count {
                    partial = []
                    skipping = true
                } else if partial.isEmpty && end != nil {
                    if !fragment.isEmpty { parse(String(decoding: fragment, as: UTF8.self)) }
                } else {
                    partial.append(contentsOf: fragment)
                }
            }
            guard let end else { return }
            finish()
            bytes = bytes[bytes.index(after: end)...]
        }
    }

    mutating func finish() {
        if !partial.isEmpty {
            parse(String(decoding: partial, as: UTF8.self))
            partial = []
        }
        skipping = false
    }

    private mutating func parse(_ line: String) {
        // Match the repeated swapchain error before parsing other messages.
        // A count of log lines is not a count of separate GPU resets.
        if line.hasSuffix("VK_ERROR_DEVICE_LOST") || line.contains("VK_ERROR_DEVICE_LOST (") ||
           line.contains("kIOGPUCommandBufferCallbackErrorInnocentVictim") ||
           line.contains("MTLCommandBufferErrorTimeout") ||
           line.contains("MTLCommandBufferErrorDeviceRemoved") ||
           line.contains("MTLCommandBufferErrorDomain Code=2 ") ||
           line.contains("MTLCommandBufferErrorDomain Code=4 ") ||
           line.contains("victim of GPU error/recovery") {
            if !hasDeviceLoss { firstDeviceLossTime = Self.elapsed(line) }
            deviceLostCount += 1
            return
        }

        // Ignore "Using Metal renderer ..." during the hardware capability
        // probe. The final selection can be a different frontend renderer.
        if line.hasSuffix(" chosen"), let marker = line.range(of: "Renderer '") {
            let tail = line[marker.upperBound...]
            guard let end = tail.firstIndex(of: "'") else { return }
            let suffix = tail[end...]
            guard suffix == "' chosen" ||
                  (suffix.hasPrefix("' with '") && suffix.hasSuffix("' backend chosen")) else { return }
            switch tail[..<end] {
            case "Vulkan (libplacebo)", "Vulkan": renderer = "Vulkan"
            case "VideoToolbox (Metal)", "Metal": renderer = "Metal"
            case "VideoToolbox (AVSampleBufferDisplayLayer)", "AVSampleBufferDisplayLayer": renderer = "AVSampleBuffer"
            default: renderer = nil
            }
        } else if let marker = line.range(of: "Video stream is ") {
            let value = line[marker.upperBound...]
            let resolution = value.prefix { $0 != " " }
            let dimensions = resolution.split(separator: "x", omittingEmptySubsequences: false)
            guard dimensions.count == 3, dimensions.allSatisfy({
                $0.utf8.count <= 5 && Self.digits($0) && (Int($0) ?? 0) > 0
            }) else { return }
            stream = String(resolution)
            switch value.dropFirst(resolution.count) {
            case " (format 0x1)": codec = "H.264"
            case " (format 0x100)": codec = "HEVC 8-bit"
            case " (format 0x200)": codec = "HEVC 10-bit"
            case " (format 0x1000)": codec = "AV1 8-bit"
            case " (format 0x2000)": codec = "AV1 10-bit"
            default: codec = nil
            }
        } else if let marker = line.range(of: "Video bitrate: "), line.hasSuffix(" kbps") {
            let number = line[marker.upperBound...].dropLast(5)
            if number.utf8.count <= 7 && Self.digits(number) { targetKbps = Int(number) }
        } else if line.hasSuffix(" FPS") {
            if let n = Self.number(line, "Incoming frame rate from network: ", 4) { received = n }
            if let n = Self.number(line, "Decoding frame rate: ", 4) { decoded = n }
            if let n = Self.number(line, "Rendering frame rate: ", 4) { rendered = n }
        } else if line.hasSuffix(" ms") {
            if let n = Self.number(line, "Average decoding time: ", 3) { decodeMS = n }
            if let n = Self.number(line, "Average frame queue delay: ", 3) { queueMS = n }
        } else if line.hasSuffix("%"),
                  let n = Self.number(line, "Frames dropped by your network connection: ", 1) {
            networkDrop = n
        }
    }

    private static func digits(_ s: Substring) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func number(_ line: String, _ label: String, _ unitLength: Int) -> String? {
        guard let match = line.range(of: label) else { return nil }
        let value = line[match.upperBound...].dropLast(unitLength)
        guard value.utf8.count <= 10 else { return nil }
        let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count), pieces.allSatisfy(digits) else { return nil }
        return String(value)
    }

    private static func elapsed(_ line: String) -> String? {
        let time = line.prefix { $0 != " " }
        let parts = time.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ $0.utf8.count == 2 && digits($0) }) else { return nil }
        return String(time)
    }

    var summary: String {
        var rows: [String] = []
        if hasDeviceLoss {
            rows.append("GPU 设备异常 · 首次 \(firstDeviceLossTime ?? "N/A") · \(deviceLostCount) 条错误日志")
        }
        var format: [String] = []
        if let stream {
            let parts = stream.split(separator: "x")
            format.append("协商 \(parts[0])×\(parts[1]) \(parts[2]) FPS")
        }
        if let codec { format.append(codec) }
        if let targetKbps {
            format.append(targetKbps % 1000 == 0 ? "目标 \(targetKbps / 1000) Mbps" : "目标 \(targetKbps) kbps")
        }
        if !format.isEmpty { rows.append(format.joined(separator: " · ")) }
        rows.append("渲染器 \(renderer ?? "N/A") · 网络归类丢帧 \(networkDrop.map { $0 + "%" } ?? "N/A")")
        rows.append("接收 / 解码 / 渲染 \(received ?? "N/A") / \(decoded ?? "N/A") / \(rendered ?? "N/A") FPS")
        rows.append("平均解码 \(decodeMS.map { $0 + " ms" } ?? "N/A") · 平均排队 \(queueMS.map { $0 + " ms" } ?? "N/A")")
        return rows.joined(separator: "\n")
    }
}
