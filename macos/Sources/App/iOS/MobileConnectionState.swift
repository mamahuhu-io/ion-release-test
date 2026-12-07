import Foundation

/// State is independent of translated labels and is never persisted as display text.
enum MobileConnectionState: Equatable {
    case preparing
    case connecting(String)
    case waitingForTrust
    case connected
    case ended
    case failed
    case disconnected

    var title: String {
        switch self {
        case .preparing: return L10n.tr("准备连接")
        case .connecting(let endpoint): return L10n.tr("正在连接 \(endpoint)")
        case .waitingForTrust: return L10n.tr("等待确认服务器指纹")
        case .connected: return L10n.tr("已连接")
        case .ended: return L10n.tr("连接已结束")
        case .failed: return L10n.tr("连接失败或已断开")
        case .disconnected: return L10n.tr("连接已断开")
        }
    }
}
