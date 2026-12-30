import SwiftUI

@MainActor
final class RemoteModel: ObservableObject {
    @Published var devices: [TVDevice] = []
    @Published var connected: TVDevice?
    @Published var pairing: TVDevice?
    @Published var apps: [TVApp] = []
    @Published var busy = false
    @Published var loadingApps = false
    @Published var message: String?
    @Published var text = ""
    @Published var host = ""

    private let bridge = Bridge()
    private var queued = 0

    func scan(reconnect: Bool = false) async {
        guard !busy, queued == 0 else { return }
        busy = true
        message = nil
        do {
            let result = try await bridge.request("scan", host.trimmingCharacters(in: .whitespacesAndNewlines))
            devices = result.devices ?? []
            if devices.isEmpty {
                message = "No Apple TVs found. Check Local Network access and make sure the Apple TV is awake."
            }
        } catch { message = error.localizedDescription }
        busy = false
        let paired = devices.filter(\.paired)
        if reconnect, message == nil, connected == nil, paired.count == 1, let device = paired.first {
            await connect(device)
        }
    }

    func connect(_ device: TVDevice, repair: Bool = false) async {
        guard !busy, queued == 0 else { return }
        busy = true
        message = nil
        connected = nil
        apps = []
        defer { busy = false }
        do {
            let reply = try await bridge.request(repair ? "pair" : "connect", device.id)
            if reply.needsPIN == true { pairing = device } else { connected = device }
        } catch { message = error.localizedDescription }
    }

    func submit(_ pin: String) async {
        guard !busy, let device = pairing else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await bridge.request("pin", pin)
            connected = device
        } catch {
            message = error.localizedDescription
        }
        pairing = nil
    }

    func cancelPairing() async {
        guard !busy else { return }
        busy = true
        pairing = nil
        defer { busy = false }
        do { _ = try await bridge.request("cancel") }
        catch { message = error.localizedDescription }
    }

    @discardableResult
    func command(_ key: String, value: String = "") async -> Bool {
        let queueLimit = key.hasPrefix("keyboard_") ? 64 : 6
        guard connected != nil, !busy, queued < queueLimit else { return false }
        queued += 1
        defer { queued -= 1 }
        do {
            _ = try await bridge.request(key, value)
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func sendText() async {
        let draft = text
        guard !draft.isEmpty else { return }
        if await command("text", value: draft), text == draft { text = "" }
    }

    func loadApps() async {
        guard connected != nil, !busy, queued == 0, !loadingApps else { return }
        loadingApps = true
        queued += 1
        defer {
            queued -= 1
            loadingApps = false
        }
        do { apps = try await bridge.request("apps").apps ?? [] }
        catch { message = error.localizedDescription }
    }
}
