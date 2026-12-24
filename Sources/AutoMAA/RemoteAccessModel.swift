import AutoMAAKit
import Foundation
import SwiftUI

@MainActor
final class RemoteAccessModel: ObservableObject {
    @Published private(set) var endpoint: RemoteEndpoint?
    @Published private(set) var running = false
    @Published private(set) var busy = false
    @Published private(set) var devices: [RemoteDevice] = []
    @Published private(set) var invitation: RemoteInvitation?
    @Published var error: String?

    private let store: RemoteAccessStore
    private let directories: AppDirectories
    private let manager: LaunchAgentManager
    private let runner: URL
    private let systemIntegration: Bool
    private var deferredSync: Task<Void, Never>?

    init(directories: AppDirectories, manager: LaunchAgentManager, runner: URL, systemIntegration: Bool) {
        self.directories = directories
        self.manager = manager
        self.runner = runner
        self.systemIntegration = systemIntegration
        store = RemoteAccessStore(directories: directories)
        refresh()
    }

    func refresh() {
        do {
            endpoint = try store.endpoint()
            running = endpoint.map(store.isRunning) ?? false
            devices = try store.devices()
            if let invitation, try !store.isPending(invitation) { self.invitation = nil }
        } catch {
            running = false
            self.error = error.localizedDescription
        }
    }

    // An upgrade or a move can change the Runner path. Never unload a job during a workflow.
    func restore() {
        deferredSync?.cancel()
        guard endpoint != nil || manager.hasRemoteAgent else { return }
        let lock = directories.lock
        deferredSync = Task { [weak self] in
            while ProcessLock.isHeld(at: lock) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard let self, !Task.isCancelled, !busy else { return }
            busy = true
            defer { busy = false }
            do {
                try await manager.synchronizeRemote(runnerURL: runner, serviceID: store.endpoint()?.id)
                refresh()
            } catch {
                self.error = RemoteAccessError.unavailable.localizedDescription
            }
        }
    }

    func enable(_ target: RemoteEndpoint, certificate: RemoteCertificate?) async {
        guard !busy, endpoint == nil else { return }
        guard !ProcessLock.isHeld(at: directories.lock) else {
            error = "请等当前任务结束后再开启远程访问。"
            return
        }
        busy = true
        error = nil
        defer { busy = false; refresh() }
        if let id = target.certificateID {
            guard systemIntegration, let certificate else {
                error = "当前环境不支持导入证书。"
                return
            }
            do { try await certificate.save(id: id, runner: runner) }
            catch {
                self.error = error.localizedDescription
                return
            }
        }
        deferredSync?.cancel()
        do {
            try store.configure(target)
            try await manager.synchronizeRemote(runnerURL: runner, serviceID: target.id)
        } catch {
            self.error = error is CommandRunnerError ? RemoteAccessError.unavailable.localizedDescription : error.localizedDescription
            do { try store.configure(nil) }
            catch { self.error = RemoteAccessError.storage.localizedDescription }
            await removeCertificate(for: target)
            restore()
        }
    }

    func disable() async {
        guard !busy, let endpoint else { return }
        error = nil
        do { try store.configure(nil) }
        catch {
            self.error = RemoteAccessError.storage.localizedDescription
            return
        }
        invitation = nil
        refresh()
        busy = true
        await removeCertificate(for: endpoint)
        busy = false
        restore()
    }

    private func removeCertificate(for endpoint: RemoteEndpoint) async {
        guard systemIntegration, let id = endpoint.certificateID else { return }
        do { try await RemoteCertificate.remove(id: id, runner: runner) }
        catch { self.error = "请在钥匙串访问中手动移除 AutoMAA · HTTPS 证书。" }
    }

    func invite(canControl: Bool) {
        guard let endpoint, running else { return }
        error = nil
        do { invitation = try store.invite(for: endpoint, canControl: canControl) }
        catch { self.error = error.localizedDescription }
    }

    func cancelInvitation() {
        guard let invitation else { return }
        do { try store.cancel(invitation); self.invitation = nil }
        catch { self.error = error.localizedDescription }
    }

    func revoke(_ device: RemoteDevice) {
        do { try store.revoke(device.id); refresh() }
        catch { self.error = error.localizedDescription }
    }
}
