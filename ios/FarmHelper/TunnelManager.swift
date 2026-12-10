import Darwin
import Foundation
import NetworkExtension
import Security

final class TunnelManager: @unchecked Sendable {
    static let shared = TunnelManager()
    static let providerBundleIdentifier = "io.github.ccpopy.farmhelper.tunnel"

    private var cached: NETunnelProviderManager?

    private init() {}

    func currentManager() async throws -> NETunnelProviderManager {
        if let cached { return cached }
        let managers = try await Self.loadAll()
        if let existing = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.providerBundleIdentifier
        }) {
            cached = existing
            return existing
        }
        let manager = NETunnelProviderManager()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Self.providerBundleIdentifier
        proto.serverAddress = "127.0.0.1"
        proto.includeAllNetworks = false
        proto.excludeLocalNetworks = true
        manager.protocolConfiguration = proto
        manager.localizedDescription = "农场助手"
        manager.isEnabled = true
        try await Self.save(manager)
        cached = manager
        return manager
    }

    func start(settings: AppSettings) async throws {
        try Self.validateBundle()

        let manager: NETunnelProviderManager
        do {
            manager = try await currentManager()
        } catch {
            throw Self.mapStartError(error)
        }
        guard let proto = manager.protocolConfiguration as? NETunnelProviderProtocol else {
            throw TunnelError.invalid("VPN 配置不可用")
        }
        var random = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw TunnelError.invalid("无法生成本地代理凭据")
        }
        let password = Data(random).base64EncodedString()
        proto.providerConfiguration = [
            "platform": settings.capturePlatform.rawValue,
            "passthrough": settings.passthrough,
            "friendCapture": settings.friendCapture,
            "socksPassword": password,
        ]
        proto.serverAddress = "127.0.0.1"
        proto.includeAllNetworks = false
        proto.excludeLocalNetworks = true
        manager.protocolConfiguration = proto
        manager.isEnabled = true
        do {
            try await Self.save(manager)
            try await Self.load(manager)
            try manager.connection.startVPNTunnel()
        } catch {
            throw Self.mapStartError(error)
        }
    }

    /// Fail early with an actionable message when the installed bundle is incomplete.
    private static func validateBundle() throws {
        let plugins = Bundle.main.bundleURL.appendingPathComponent("PlugIns", isDirectory: true)
        guard FileManager.default.fileExists(atPath: plugins.path) else {
            throw TunnelError.invalid("安装包没有 PlugIns 目录，FarmHelperTunnel.appex 未嵌入；请安装完整的签名 App。")
        }
        let appex = plugins.appendingPathComponent("FarmHelperTunnel.appex")
        guard FileManager.default.fileExists(atPath: appex.path) else {
            throw TunnelError.invalid("安装包缺少 FarmHelperTunnel.appex；请重新安装完整应用，不要只复制主 App。")
        }
        let appProfile = Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")
        let tunnelProfile = appex.appendingPathComponent("embedded.mobileprovision")
        let hasAppProfile = FileManager.default.fileExists(atPath: appProfile.path)
        let hasTunnelProfile = FileManager.default.fileExists(atPath: tunnelProfile.path)
        if (!hasAppProfile || !hasTunnelProfile)
            && Bundle.main.object(forInfoDictionaryKey: "FarmHelperTrollStoreBuild") as? Bool != true {
            SharedLog.append(
                "VPN",
                "签名诊断：未找到 App 或扩展的 embedded.mobileprovision；普通签名安装需检查两个描述文件，巨魔/越狱安装需检查主程序与扩展的实际 entitlements",
                source: .app
            )
        }
    }

    /// Keep the original error details; installation methods have different signing rules.
    private static func mapStartError(_ error: Error) -> Error {
        if let tunnel = error as? TunnelError { return tunnel }
        let ns = error as NSError
        let text = ns.localizedDescription
        let lower = text.lowercased()
        let permissionDenied = lower.contains("permission denied")
            || lower.contains("not permitted")
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(EPERM))

        if permissionDenied {
            return TunnelError.invalid("""
            系统拒绝创建或启动 VPN（permission denied）。请检查主 App 和 VPN 扩展的实际签名权限，以及设备对扩展的支持。
            普通签名安装：主 App 与扩展需使用同一 Team 的有效描述文件，包含 Network Extension（packet-tunnel-provider）、App Group 和共享 Keychain 权限。
            巨魔 / 越狱白巨魔安装：请使用带完整 entitlements 的 trollstore IPA；仅给 unsigned IPA 补普通签名不会自动获得 VPN 权限。白巨魔还依赖当前越狱环境支持扩展运行。
            两者的 App Group 与共享 Keychain 标识必须一致。若已有旧的农场助手 VPN 配置，可先停止 VPN，在系统设置中移除旧配置后重新允许添加。
            错误域：\(ns.domain) / 错误代码：\(ns.code)
            """)
        }

        if ns.domain == NEVPNErrorDomain {
            switch ns.code {
            case 1:
                return TunnelError.invalid("VPN 配置无效。请确认 FarmHelperTunnel.appex 已完整嵌入并使用同一 Team 的合法描述文件签名。")
            case 2:
                return TunnelError.invalid("VPN 配置被系统禁用。请检查屏幕使用时间、MDM 或设备管理限制。")
            case 4:
                return TunnelError.invalid("VPN 配置已过期。请到 设置 › 通用 › VPN 与设备管理 删除旧配置后重试。")
            case 5:
                return TunnelError.invalid("VPN 配置无法写入。请检查钥匙串访问权限，并删除旧 App 后重新安装。")
            default:
                break
            }
        }

        return TunnelError.invalid("VPN 启动失败：\(text)（错误域 \(ns.domain) / \(ns.code)）")
    }

    func stop() {
        if let cached {
            cached.connection.stopVPNTunnel()
            return
        }
        Task {
            let all = (try? await Self.loadAll()) ?? []
            if let manager = all.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.providerBundleIdentifier
            }) {
                cached = manager
                manager.connection.stopVPNTunnel()
            }
        }
    }

    var status: NEVPNStatus {
        cached?.connection.status ?? .invalid
    }

    func refreshStatus() async -> NEVPNStatus {
        if cached == nil {
            let managers = (try? await Self.loadAll()) ?? []
            cached = managers.first {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.providerBundleIdentifier
            }
        }
        return cached?.connection.status ?? .invalid
    }

    func send(_ command: String) {
        Task {
            let manager: NETunnelProviderManager?
            if let cached {
                manager = cached
            } else {
                let all = (try? await Self.loadAll()) ?? []
                manager = all.first {
                    ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.providerBundleIdentifier
                }
                cached = manager
            }
            guard let manager,
                  let session = manager.connection as? NETunnelProviderSession else { return }
            try? session.sendProviderMessage(Data(command.utf8)) { _ in }
        }
    }

    private static func loadAll() async throws -> [NETunnelProviderManager] {
        try await withCheckedThrowingContinuation { continuation in
            NETunnelProviderManager.loadAllFromPreferences { managers, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: managers ?? [])
                }
            }
        }
    }

    private static func save(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.saveToPreferences { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private static func load(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.loadFromPreferences { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }
}
