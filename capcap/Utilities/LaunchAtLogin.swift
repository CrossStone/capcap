import Foundation
import ServiceManagement

enum LaunchAtLogin {
    static var isEnabled: Bool {
        // SMAppService is macOS 13+. On Monterey we have no equivalent that
        // works without shipping a helper bundle, so launch-at-login is
        // simply not supported on 12.3 — the toggle reads as off and the
        // setter no-ops.
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        guard #available(macOS 13.0, *) else { return false }
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status == .enabled { return true }
                try service.register()
            } else {
                try service.unregister()
            }
            return true
        } catch {
            NSLog("[capcap] LaunchAtLogin toggle failed: \(error.localizedDescription)")
            return false
        }
    }
}
