import Foundation
import Darwin

@main enum LifecycleTests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("miniserve-lifecycle-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let helper = root.appendingPathComponent("helper")
        try "#!/bin/sh\nexec /bin/sleep 60\n".write(to:helper,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:helper.path)
        let controller = TunnelController(installer:{_ in helper})
        var routes = 0
        controller.onRoute = { _ in routes += 1 }
        controller.start(port:8088,siteID:UUID().uuidString,root:root)
        try await Task.sleep(nanoseconds:500_000_000)
        guard let pid = controller.helperPID else { throw HostingError("Test helper did not start") }
        controller.stop()
        try await Task.sleep(nanoseconds:500_000_000)
        guard !controller.active, controller.publicURL == nil, !controller.verified, kill(pid,0) != 0, routes > 0 else { throw HostingError("Stop did not terminate helper and clear public state") }
        print("PASS: Stop terminates owned helper and clears public route")
        let slow = TunnelController(installer:{_ in try await Task.sleep(nanoseconds:3_000_000_000); return helper})
        slow.start(port:8088,siteID:UUID().uuidString,root:root); slow.stop()
        try await Task.sleep(nanoseconds:200_000_000)
        guard !slow.active, slow.helperPID == nil else { throw HostingError("Cancelled install started a helper") }
        print("PASS: Cancelled preparation cannot publish or start helper")
        let failing = root.appendingPathComponent("failure")
        try "#!/bin/sh\nexit 1\n".write(to:failing,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:failing.path)
        let reconnect = TunnelController(installer:{_ in failing})
        reconnect.start(port:8088,siteID:UUID().uuidString,root:root)
        for _ in 0..<30 { if reconnect.retryCount > 0 || !reconnect.active { break }; try await Task.sleep(nanoseconds:100_000_000) }
        guard reconnect.active, reconnect.retryCount == 1 else { throw HostingError("Unexpected exit did not schedule retry: " + reconnect.status + " active=\(reconnect.active) attempts=\(reconnect.retryCount)") }
        reconnect.stop()
        try await Task.sleep(nanoseconds:2_500_000_000)
        guard !reconnect.active, reconnect.helperPID == nil, reconnect.retryCount == 1 else { throw HostingError("Retry escaped cancellation") }
        print("PASS: Unexpected exit schedules retry; Stop cancels scheduled restart")
        print("3 lifecycle tests passed (no external network)")
    }
}
