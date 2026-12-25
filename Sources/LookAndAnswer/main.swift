import AppKit

// main.swift 的顶层代码在非隔离上下文里，这里明确告诉编译器：下面就在主线程上运行。
MainActor.assumeIsolated {
    // 维护命令（正常使用不会遇到）：
    //   LookAndAnswer --import-api-key-file <文件路径>
    // 从文件读取一行 API Key 写入本机 API Key 文件后立即退出。
    // 用途：批量/脚本化写入 API Key（不经过设置窗口，也不进终端历史）。
    let arguments = CommandLine.arguments
    if let flagIndex = arguments.firstIndex(of: "--import-api-key-file"), flagIndex + 1 < arguments.count {
        let path = arguments[flagIndex + 1]
        let raw = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            FileHandle.standardError.write(Data("API Key 为空\n".utf8))
            exit(2)
        }
        do {
            try APIKeyStore.saveAPIKey(key)
            FileHandle.standardError.write(Data("API Key 已写入本机文件\n".utf8))
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("写入 API Key 文件失败：\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    let application = NSApplication.shared
    let appController = AppController()
    application.delegate = appController
    application.setActivationPolicy(.accessory)
    application.run()
}