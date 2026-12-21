import Foundation
@main struct LiveStatus {
    static func main() async {
        do {
            guard let s = Settings.localProfile() else { throw Failure("Missing profile") }
            let link = try await Link.resolve(s)
            print("Stream route",link.device,link.address,link.broadcast)
            print("Sunshine ready",await link.sunshine(s))
            print(try await Link.ssh(s,"status"))
        } catch { print(error.localizedDescription); exit(1) }
    }
}
