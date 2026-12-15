import AppKit
import CoreImage.CIFilterBuiltins
import Foundation

enum Pairing {
    /// Rebuilds the link Even Terminal encodes in its startup QR code:
    /// `http://<phone-reachable address>:<port>/?token=<token>&name=<name>`.
    static func link(for host: Host, tailscale: String?) -> Result<URL, HostError> {
        guard let tokenText = try? String(contentsOfFile: host.tokenPath, encoding: .utf8) else {
            return .failure(.failed("No pairing token yet. It's created the first time the host starts."))
        }
        let token = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return .failure(.failed("The pairing token file is empty.")) }

        let address: String?
        switch host.networkMode {
        case "tailscale":
            guard let tailscale else {
                return .failure(.failed("Tailscale CLI not found, so the phone address is unknown."))
            }
            address = Shell.run(tailscale, ["ip", "-4"], timeout: 5).output
                .split(whereSeparator: \.isWhitespace).map(String.init).first(where: isIPv4)
            if address == nil {
                return .failure(.failed("Tailscale has no IPv4 address. Is Tailscale connected?"))
            }
        case "lan":
            address = interfaceAddresses().first(where: { isPrivate($0.address) })?.address
        case "interface":
            let name = (host.settings["network"] as? [String: Any])?["name"] as? String
            address = interfaceAddresses().first(where: { $0.name == name })?.address
        default:
            address = host.settings["host"] as? String
        }
        guard let address, !["127.0.0.1", "0.0.0.0", "localhost"].contains(address) else {
            return .failure(.failed("This host only listens on this Mac. Switch its phone connection to Tailscale or local network."))
        }

        var components = URLComponents()
        components.scheme = "http"
        components.host = address
        components.port = host.port
        components.path = "/"
        var query = [URLQueryItem(name: "token", value: token)]
        if let name = host.settings["name"] as? String {
            query.append(URLQueryItem(name: "name", value: name))
        }
        components.queryItems = query
        guard let url = components.url else { return .failure(.failed("Couldn't build the pairing link.")) }
        return .success(url)
    }

    static func qrImage(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        let representation = NSCIImageRep(ciImage: output)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }

    private static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".")
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    /// Same private ranges Even Terminal's `--lan` picks from.
    private static func isPrivate(_ address: String) -> Bool {
        let octets = address.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        return octets[0] == 10
            || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 172 && (16...31).contains(octets[1]))
    }

    private static func interfaceAddresses() -> [(name: String, address: String)] {
        var results: [(String, String)] = []
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var cursor = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let socketAddress = entry.pointee.ifa_addr,
                  socketAddress.pointee.sa_family == UInt8(AF_INET),
                  (entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(socketAddress, socklen_t(socketAddress.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                results.append((String(cString: entry.pointee.ifa_name), String(cString: buffer)))
            }
        }
        return results
    }
}
