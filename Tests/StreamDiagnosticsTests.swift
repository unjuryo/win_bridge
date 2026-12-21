import Foundation

@main struct StreamDiagnosticsTests {
    private static func chunked(_ text: String, size: Int) -> StreamDiagnostics {
        var result = StreamDiagnostics()
        var rest = text[...]
        while !rest.isEmpty {
            let part = rest.prefix(size)
            result.ingest(String(part))
            rest = rest[part.endIndex...]
        }
        result.finish()
        return result
    }

    static func main() throws {
        let failure = "00:00:42 - SDL Error (0): libplacebo: Failed acquiring swapchain image: VK_ERROR_DEVICE_LOST"
        let fixture = """
        00:00:00 - SDL Info (0): Video bitrate: 500000 kbps
        00:00:00 - SDL Info (0): Using Metal renderer with hardware decoding
        00:00:04 - SDL Info (0): Video stream is 3840x2160x240 (format 0x100)
        00:00:05 - SDL Info (0): Renderer 'Vulkan (libplacebo)' chosen
        \(failure)
        00:00:47 - SDL Error (0): VK_ERROR_DEVICE_LOST
        Incoming frame rate from network: 239.75 FPS
        Decoding frame rate: 238.50 FPS
        Rendering frame rate: 175.25 FPS
        Frames dropped by your network connection: 0.00%
        Frames dropped due to network jitter: 0.99%
        Average decoding time: 3.25 ms
        Average frame queue delay: 0.50 ms
        """
        let result = chunked(fixture, size: 4096)
        precondition(result.stream == "3840x2160x240" && result.renderer == "Vulkan")
        precondition(result.hasDeviceLoss && result.deviceLostCount == 2 && result.firstDeviceLossTime == "00:00:42")
        for value in ["3840×2160 240 FPS", "HEVC 8-bit", "目标 500 Mbps", "239.75 / 238.50 / 175.25", "0.00%", "3.25 ms", "0.50 ms"] {
            precondition(result.summary.contains(value))
        }
        for size in [1, 2, 7, 81, 129] {
            precondition(chunked(fixture.replacingOccurrences(of: "\n", with: "\r\n"), size: size).summary == result.summary)
        }
        var probe = StreamDiagnostics()
        probe.ingest("Using Metal renderer with hardware decoding\nNo Metal device found!\nControl stream connection failed: 4\n")
        probe.ingest("kIOGPUCommandBufferCallbackErrorNone\nAUDIO: Timeout\n")
        precondition(probe.renderer == nil && !probe.hasDeviceLoss)
        probe.ingest("Renderer 'VideoToolbox (Metal)' chosen\n")
        precondition(probe.renderer == "Metal")
        probe.ingest("Renderer 'VideoToolbox (AVSampleBufferDisplayLayer)' with 'Vulkan' backend chosen\n")
        precondition(probe.renderer == "AVSampleBuffer")
        probe.ingest("00:00:10 - Metal: kIOGPUCommandBufferCallbackErrorInnocentVictim")
        precondition(!probe.hasDeviceLoss)
        probe.finish()
        probe.finish()
        precondition(probe.deviceLostCount == 1 && probe.firstDeviceLossTime == "00:00:10")

        let bad = """
        Renderer 'SECRET' chosen
        Video bitrate: SECRET kbps
        Video stream is 1x2xSECRET (format 0x100)
        Rendering frame rate: 0.8SECRET FPS
        Average decoding time: SECRET ms
        Frames dropped by your network connection: SECRET%
        SECRET - VK_ERROR_DEVICE_LOST
        """
        let redacted = chunked(bad, size: 3)
        precondition(redacted.hasDeviceLoss && redacted.firstDeviceLossTime == nil)
        precondition(!redacted.summary.contains("SECRET") && redacted.stream == nil)
        let large = String(repeating: "x", count: 5000) + failure + "\n" + String(repeating: failure + "\n", count: 5000)
        precondition(chunked(large, size: 512).deviceLostCount == 5000)
        print("Stream diagnostics tests passed")

        // Optional local verification. Only print sanitized summaries.
        for file in CommandLine.arguments.dropFirst() {
            let content = try String(contentsOfFile: file, encoding: .utf8)
            let full = chunked(content, size: max(1, content.count))
            let partial = chunked(content, size: 211)
            precondition(full.summary == partial.summary)
            print(full.summary)
        }
    }
}
