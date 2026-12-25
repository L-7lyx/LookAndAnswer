import Foundation

enum APIKeyStoreError: LocalizedError {
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .writeFailed(let reason):
            return "写入 API Key 文件失败：\(reason)。"
        }
    }
}

/// API Key 存在本机应用支持目录下的一个纯文本文件里（权限 0600，只有当前用户能读）。
///
/// 为什么不用钥匙串：本机没有 Apple 开发者证书，应用是本地自签名的，
/// 钥匙串条目的访问控制绑定在二进制哈希（cdhash）上，而每次重新编译 cdhash 都会变，
/// 结果每重编译一次就要在系统弹窗里重新授权一次。存成 0600 文件没有这个问题，
/// 且位置、内容都可直接审计（想清掉直接删文件或在设置里点「清除 API Key」）。
enum APIKeyStore {
    /// 文件路径：~/Library/Application Support/LookAndAnswer/api-key.txt
    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("LookAndAnswer", isDirectory: true)
            .appendingPathComponent("api-key.txt")
    }

    static func loadAPIKey() -> String? {
        guard let data = try? Data(contentsOf: fileURL),
              let key = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            return nil
        }
        return key
    }

    static func saveAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw APIKeyStoreError.writeFailed("内容为空") }
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try Data(trimmed.utf8).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            throw APIKeyStoreError.writeFailed(error.localizedDescription)
        }
    }

    static func deleteAPIKey() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}