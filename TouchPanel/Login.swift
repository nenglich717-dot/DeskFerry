import Foundation
import ServiceManagement

enum Login {
    /// Installation is the only entry point that opts into login. Once installed
    /// a user's later change in System Settings must not be undone on launch.
    static func configure() -> String {
        let service = SMAppService.mainApp
        if CommandLine.arguments.contains("--enable-login"),
            Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
                == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                    "Applications/随航触控.app"
                ).resolvingSymlinksInPath().standardizedFileURL.path,
            service.status == .notRegistered || service.status == .notFound
        {
            do { try service.register() } catch {
                if service.status != .enabled {
                    let error = error as NSError
                    return "registration-failed \(error.domain) \(error.code) \(error.localizedDescription)"
                }
            }
        }
        switch service.status {
        case .enabled: return "enabled"
        case .requiresApproval: return "requires-approval"
        case .notFound: return "not-found"
        case .notRegistered: return "not-registered"
        @unknown default: return "unknown"
        }
    }
}
