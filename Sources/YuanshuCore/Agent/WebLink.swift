import Foundation

public enum WebLink {
    /// Accepts complete http and https addresses only. Everything else (`file:`, app schemes,
    /// `javascript:`) could run or reveal something on this Mac.
    public static func parse(_ text: String) -> URL? {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              // "https://bank.com@evil.com" reads like one site and opens another.
              components.user == nil, components.password == nil else { return nil }
        return components.url
    }
}
