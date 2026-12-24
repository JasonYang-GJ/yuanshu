import Foundation
import Security

public enum ProviderKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case claude
    case openai
    case gemini
    case qwen
    case deepseek

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Anthropic Claude"
        case .openai: return "OpenAI"
        case .gemini: return "Google Gemini"
        case .qwen: return "阿里云千问 (Qwen)"
        case .deepseek: return "DeepSeek"
        }
    }

    public var defaultModel: String {
        switch self {
        case .claude: return "claude-sonnet-5-6"
        case .openai: return "gpt-4o"
        case .gemini: return "gemini-helium"
        case .qwen: return "qwen3.7-plus"
        case .deepseek: return "deepseek-chat"
        }
    }

    /// Models worth offering by name, best choice for screen control first.
    public var suggestedModels: [(id: String, note: String)] {
        switch self {
        case .gemini:
            return [
                ("gemini-helium", "更聪明，速度快（推荐）"),
                ("gemini-3.5-flash-lite", "最快最省，复杂任务容易出错")
            ]
        default:
            return []
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .claude: return "https://api.anthropic.com/v1/messages"
        case .openai: return "https://api.openai.com/v1/chat/completions"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"
        case .deepseek: return "https://api.deepseek.com/chat/completions"
        }
    }
}

public enum KeychainError: Error, LocalizedError {
    case unexpectedStatus(OSStatus)
    case emptyKey

    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            return "macOS Keychain 错误（OSStatus \(status)）"
        case .emptyKey:
            return "没有输入 Key，已有的 Key 保持不变。"
        }
    }
}

/// Stores provider API keys exclusively in the current user's macOS Keychain.
public struct KeychainStore: Sendable {
    private let service: String

    public init(service: String = "com.yuanshu.mac.credentials") {
        self.service = service
    }

    public func saveKey(_ apiKey: String, for provider: ProviderKind) throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // Removing a key is `deleteKey`'s job; an empty field is more likely a slip.
        guard !trimmed.isEmpty else { throw KeychainError.emptyKey }

        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var createQuery = query
            createQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(createQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw KeychainError.unexpectedStatus(updateStatus)
        }
    }

    public func loadKey(for provider: ProviderKind) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func hasKey(for provider: ProviderKind) -> Bool {
        // Asks for attributes only: reading the secret itself can make macOS prompt the user.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    public func deleteKey(for provider: ProviderKind) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
