import Foundation

enum LeasePolicy {
    /// 仅对 IM 类即时通讯软件启用 180s 租约心跳保活，禁止定时解冻大内存浏览器引发 Swap 换页风暴
    static let imKeywords: [String] = [
        "wechat", "微信", "qq", "lark", "feishu", "dingtalk", "slack", "telegram", "discord"
    ]

    static func isIMApp(_ appName: String) -> Bool {
        let lower = appName.lowercased()
        return imKeywords.contains { lower.contains($0) }
    }

    static func expiredApps(
        frozenSince: [String: Date],
        now: Date,
        maxFreezeSeconds: Int
    ) -> [String] {
        var expired: [String] = []
        for (app, since) in frozenSince {
            guard isIMApp(app) else { continue }
            if now.timeIntervalSince(since) >= Double(maxFreezeSeconds) {
                expired.append(app)
            }
        }
        return expired.sorted()
    }
}
