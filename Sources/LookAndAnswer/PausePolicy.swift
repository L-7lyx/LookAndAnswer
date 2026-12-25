import Foundation

/// 自动暂停的判定结果。
enum PauseDecision: Equatable {
    case allow
    case pause(reason: String)

    var isPaused: Bool {
        if case .pause = self { return true }
        return false
    }

    var reason: String? {
        if case .pause(let reason) = self { return reason }
        return nil
    }
}

/// 纯函数式的暂停策略，不依赖 AppKit，方便单元测试和逐条审计。
///
/// 判定顺序：
/// 1. 只要“运行就暂停”名单里的应用出现在运行列表中 → 暂停（用于屏幕共享、远程控制）。
/// 2. 当前前台应用（排除本应用自己）在“前台时暂停”名单里 → 暂停（会议、密码管理器等）。
/// 3. 打开“仅允许白名单内的应用”后，前台应用不在白名单里 → 暂停。
/// 4. 其余情况 → 允许。
///
/// 说明：这里的“白名单”是允许名单（allowList）；默认的暂停名单是黑名单。
/// 两种模式同时生效时，黑名单优先，白名单再兜底。
struct PausePolicy: Equatable {
    let pauseWhenFrontmost: Set<String>
    let pauseWhenRunning: Set<String>
    let whitelistOnly: Bool
    let allowList: Set<String>

    init(
        pauseWhenFrontmost: Set<String>,
        pauseWhenRunning: Set<String>,
        whitelistOnly: Bool,
        allowList: Set<String>
    ) {
        self.pauseWhenFrontmost = Set(pauseWhenFrontmost.map { $0.lowercased() })
        self.pauseWhenRunning = Set(pauseWhenRunning.map { $0.lowercased() })
        self.whitelistOnly = whitelistOnly
        self.allowList = Set(allowList.map { $0.lowercased() })
    }

    func evaluate(frontmostBundleID: String?, runningBundleIDs: Set<String>) -> PauseDecision {
        // 比较时统一转小写；显示原因时保留应用原本的 Bundle ID 写法。
        if let hit = runningBundleIDs.sorted().first(where: { pauseWhenRunning.contains($0.lowercased()) }) {
            return .pause(reason: "\(hit) 正在运行")
        }

        if let front = frontmostBundleID {
            if pauseWhenFrontmost.contains(front.lowercased()) {
                return .pause(reason: "\(front) 在前台")
            }
            if whitelistOnly && !allowList.contains(front.lowercased()) {
                return .pause(reason: "\(front) 不在白名单中")
            }
        }

        return .allow
    }
}