import AppKit
import SwiftUI

@main
struct TVDeckApp: App {
    var body: some Scene {
        WindowGroup {
            DeckView()
                .frame(minWidth: 700, minHeight: 610)
        }
        .defaultSize(width: 760, height: 650)
        .windowResizability(.contentMinSize)
    }
}

struct DeckView: View {
    private let accent = Color(red: 0.79, green: 0.94, blue: 0.52)
    private let panel = Color(red: 0.12, green: 0.14, blue: 0.17)
    @StateObject private var remote = RemoteModel()
    @FocusState private var navigationFocused: Bool
    @State private var pin = ""
    @State private var showAddress = false
    @State private var heldKeys: Set<String> = []
    @State private var keyFlashes: [String: UUID] = [:]

    var body: some View {
        VStack(spacing: 18) {
            header
            HStack(alignment: .top, spacing: 16) {
                navigation
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(22)
                    .background(panel, in: RoundedRectangle(cornerRadius: 22))
                VStack(alignment: .leading, spacing: 14) {
                    nowPlayingPanel
                    keyboard
                    launcher
                }
                .frame(width: 238)
            }
            status
        }
        .padding(24)
        .background(Color(red: 0.075, green: 0.086, blue: 0.105))
        .preferredColorScheme(.dark)
        .tint(accent)
        .task { await remote.scan(reconnect: true) }
        .task(id: remote.connected?.id) {
            if remote.connected != nil { await remote.followPlayback() }
        }
        .onChange(of: remote.connected?.id) { _, device in
            if device != nil {
                navigationFocused = true
                Task { await remote.loadApps() }
            }
        }
        .sheet(isPresented: Binding(
            get: { remote.pairing != nil },
            set: { shown in if !shown && remote.pairing != nil { Task { await remote.cancelPairing() } } }
        )) {
            pairingSheet
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "tv")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: 48, height: 48)
                .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 2) {
                Text("TV Deck").font(.system(size: 26, weight: .semibold))
                Text(remote.connected?.name ?? "Apple TV remote")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if remote.busy { ProgressView().controlSize(.small) }
            Menu {
                if remote.devices.isEmpty { Text("No devices found") }
                ForEach(remote.devices) { device in
                    Button("\(device.name) · \(device.address)") {
                        Task { await remote.connect(device) }
                    }
                }
                Divider()
                Button("Scan local network", action: scanLocalNetwork)
                Button("Find by IP address…") { showAddress = true }
                if let device = remote.connected ?? (remote.devices.count == 1 ? remote.devices.first : nil) {
                    Button("Pair \(device.name) again") { Task { await remote.connect(device, repair: true) } }
                } else if !remote.devices.isEmpty {
                    Menu("Pair again") {
                        ForEach(remote.devices) { device in
                            Button("\(device.name) · \(device.address)") {
                                Task { await remote.connect(device, repair: true) }
                            }
                        }
                    }
                }
            } label: {
                Label("Devices", systemImage: "tv")
            }
            .disabled(remote.busy)
            .popover(isPresented: $showAddress) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Apple TV IP address").font(.headline)
                    TextField("192.168.1.50", text: $remote.host)
                        .onSubmit(findByAddress)
                    Button("Find Apple TV", action: findByAddress)
                        .disabled(remote.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(16)
                .frame(width: 260)
            }
        }
    }

    private var navigation: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Remote").font(.title3.bold())
                Spacer()
                Button {
                    navigationFocused = true
                } label: {
                    Label("Forward Mac keyboard", systemImage: "keyboard")
                        .labelStyle(.iconOnly)
                }
                .help("Send navigation keys and typing to Apple TV")
                .disabled(remote.connected == nil)
            }
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                remoteKey("Up", "chevron.up", "up")
                HStack(spacing: 6) {
                    remoteKey("Left", "chevron.left", "left")
                    remoteKey("Select", "circle.inset.filled", "select", primary: true)
                    remoteKey("Right", "chevron.right", "right")
                }
                remoteKey("Down", "chevron.down", "down")
            }
            .padding(10)
            .background(.black.opacity(0.23), in: RoundedRectangle(cornerRadius: 19))
            .focusable(remote.connected != nil)
            .focused($navigationFocused)
            .focusEffectDisabled()
            .overlay {
                RoundedRectangle(cornerRadius: 19)
                    .strokeBorder(accent.opacity(navigationFocused ? 0.65 : 0), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .onTapGesture { navigationFocused = true }
            .background(NavigationKeyMonitor { event in
                guard navigationFocused, remote.connected != nil, !remote.busy else { return false }
                let keys: [UInt16: String] = [
                    123: "left", 124: "right", 125: "down", 126: "up",
                    36: "select", 76: "select", 53: "menu",
                ]
                guard let operation = keys[event.keyCode] else { return false }
                if event.type == .keyUp {
                    heldKeys.remove(operation)
                    return true
                }
                guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                    return false
                }
                heldKeys.insert(operation)
                flashKey(operation)
                Task { await remote.command(operation) }
                return true
            })
            .onKeyPress(phases: [.down, .repeat, .up], action: forwardKey)
            .onChange(of: navigationFocused) { _, focused in
                if !focused { heldKeys.removeAll() }
            }
            HStack(spacing: 8) {
                remoteKey("Back", "arrow.uturn.backward", "menu", caption: true)
                remoteKey("Home", "house", "home", caption: true)
                remoteKey("Play / pause", "playpause", "play_pause", caption: true)
                Menu {
                    Button("Wake Apple TV") { Task { await remote.command("wake") } }
                    Button("Sleep Apple TV") { Task { await remote.command("sleep") } }
                } label: {
                    Image(systemName: "power").font(.system(size: 16, weight: .semibold))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Power")
                .disabled(remote.connected == nil || remote.busy)
            }
            HStack(spacing: 8) {
                remoteKey("Skip back", "gobackward", "skip_backward")
                remoteKey("Volume down", "speaker.minus", "volume_down")
                remoteKey("Volume up", "speaker.plus", "volume_up")
                remoteKey("Skip forward", "goforward", "skip_forward")
            }
            HStack(spacing: 8) {
                Button {
                    navigationFocused = true
                    Task { await remote.command("audio_output") }
                } label: {
                    Label("Audio Output", systemImage: "airplay.audio")
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .help("Open the Apple TV speaker picker (⇧⌘O)")

                Button {
                    navigationFocused = true
                    Task { await remote.command("control_center") }
                } label: {
                    Label("Control Center", systemImage: "switch.2")
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .help("Open Apple TV Control Center (⇧⌘C)")
            }
            .disabled(remote.connected == nil || remote.busy)
            Spacer(minLength: 0)
            Text(navigationFocused
                 ? "Keyboard active · Arrow keys to move · Return to select"
                 : "Select the pad to use your Mac keyboard")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func forwardKey(_ press: KeyPress) -> KeyPress.Result {
        guard remote.connected != nil, !remote.busy,
              press.modifiers.intersection([.command, .control, .option]).isEmpty else {
            return .ignored
        }
        let navigation: [KeyEquivalent: String] = [
            .upArrow: "up", .downArrow: "down", .leftArrow: "left", .rightArrow: "right",
            .return: "select", .escape: "menu",
        ]
        if press.phase == .up {
            if let operation = navigation[press.key] {
                heldKeys.remove(operation)
                return .handled
            }
            return .ignored
        }
        if let operation = navigation[press.key] {
            heldKeys.insert(operation)
            flashKey(operation)
            Task { await remote.command(operation) }
        } else if press.key == .delete {
            Task { await remote.command("keyboard_delete") }
        } else if press.key == .space {
            Task { await remote.command("keyboard_space") }
        } else {
            guard !press.characters.isEmpty,
                  press.characters.unicodeScalars.allSatisfy({
                      !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
                  }) else { return .ignored }
            Task { await remote.command("keyboard_text", value: press.characters) }
        }
        return .handled
    }

    private var nowPlayingPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Now Playing").font(.headline)
                Spacer()
                if remote.connected != nil && !remote.mediaNeedsPairing {
                    Button {
                        Task { await remote.refreshMedia() }
                    } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Refresh playback details")
                }
            }
            if remote.connected == nil {
                Text("Connect to an Apple TV to view playback.")
                    .foregroundStyle(.secondary)
            } else if remote.mediaNeedsPairing {
                Button("Pair AirPlay for playback details") {
                    Task { await remote.pairMedia() }
                }
                .disabled(remote.busy)
                if let issue = remote.mediaIssue {
                    Text(issue).foregroundStyle(.secondary).lineLimit(3)
                }
            } else if let issue = remote.mediaIssue {
                Text(issue).foregroundStyle(.secondary).lineLimit(3)
            } else if let playing = remote.nowPlaying {
                if let app = playing.app {
                    Text(app).foregroundStyle(.secondary).lineLimit(1)
                }
                if let title = playing.title {
                    Text(title).fontWeight(.medium).lineLimit(2)
                } else if playing.app == nil {
                    Text("No media reported").fontWeight(.medium)
                }
                if let detail = playing.detail {
                    Text(detail).foregroundStyle(.secondary).lineLimit(1)
                }
                if let state = playing.state, playing.title != nil || playing.app != nil {
                    Text(state).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                Text("Waiting for playback details…").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 18))
    }

    private var keyboard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Send text").font(.headline)
            TextField("Type here", text: $remote.text)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await remote.sendText() } }
            Button("Send to Apple TV") { Task { await remote.sendText() } }
                .disabled(remote.text.isEmpty)
            Text("Open a search or text field on your Apple TV first.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(panel, in: RoundedRectangle(cornerRadius: 18))
        .disabled(remote.connected == nil || remote.busy)
    }

    private var launcher: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Apps").font(.headline)
                Spacer()
                if remote.loadingApps {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        Task { await remote.loadApps() }
                    } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Refresh app list")
                    .disabled(remote.connected == nil || remote.busy)
                }
            }
            if remote.apps.isEmpty {
                Text(remote.connected == nil ? "Connect to an Apple TV to see its apps." :
                        remote.loadingApps ? "Loading apps…" : "No apps loaded. Use Refresh to try again.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(remote.apps) { app in
                            Button {
                                Task { await remote.command("launch", value: app.id) }
                            } label: {
                                HStack {
                                    Text(app.name).lineLimit(1)
                                    Spacer()
                                    Image(systemName: "arrow.up.right").font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(8)
                                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .disabled(remote.busy)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity)
        .background(panel, in: RoundedRectangle(cornerRadius: 18))
    }

    private var status: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(remote.message != nil ? .orange : remote.connected == nil ? .gray : accent)
                .frame(width: 7, height: 7)
            Text(remote.message ?? (remote.connected == nil
                ? (remote.busy ? "Looking for your Apple TV…" : "Choose your Apple TV from Devices.")
                : "Connected to \(remote.connected?.name ?? "Apple TV")"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Spacer()
            if remote.connected == nil {
                Button("Search Again", systemImage: "arrow.clockwise", action: scanLocalNetwork)
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .disabled(remote.busy)
            }
            if remote.message != nil {
                Button("Dismiss", systemImage: "xmark") { remote.message = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
    }

    private var pairingSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pair with \(remote.pairing?.name ?? "Apple TV")").font(.title2.bold())
            Text(remote.pairingMedia
                 ? "Enter the AirPlay code shown on your television."
                 : "Enter the four digits shown on your television.")
                .foregroundStyle(.secondary)
            TextField("Pairing code", text: $pin)
                .textFieldStyle(.roundedBorder)
                .onChange(of: pin) { _, value in
                    pin = String(value.filter { "0123456789".contains($0) }.prefix(4))
                }
                .disabled(remote.busy)
            HStack {
                Spacer()
                Button("Cancel") { Task { await remote.cancelPairing() } }
                    .keyboardShortcut(.cancelAction)
                Button("Pair") { Task { await remote.submit(pin) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pin.count != 4)
            }
            .disabled(remote.busy)
        }
        .padding(24)
        .frame(width: 365)
        .onAppear { pin = "" }
        .interactiveDismissDisabled(remote.busy)
    }

    private func scanLocalNetwork() {
        remote.host = ""
        Task { await remote.scan() }
    }

    private func findByAddress() {
        showAddress = false
        Task { await remote.scan() }
    }

    private func flashKey(_ command: String) {
        let flash = UUID()
        keyFlashes[command] = flash
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            if keyFlashes[command] == flash { keyFlashes[command] = nil }
        }
    }

    private func remoteKey(
        _ title: String, _ symbol: String, _ command: String,
        primary: Bool = false, caption: Bool = false
    ) -> some View {
        Button {
            navigationFocused = true
            flashKey(command)
            Task { await remote.command(command) }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
                if caption { Text(title).font(.caption2).lineLimit(1) }
            }
            .frame(width: caption ? 66 : 56, height: caption ? 42 : 38)
        }
        .buttonStyle(DeckKeyStyle(
            primary: primary, accent: accent,
            highlighted: heldKeys.contains(command) || keyFlashes[command] != nil
        ))
        .accessibilityLabel(title)
        .help(title)
        .disabled(remote.connected == nil || remote.busy)
    }
}

private struct DeckKeyStyle: ButtonStyle {
    let primary: Bool
    let accent: Color
    let highlighted: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && (configuration.isPressed || highlighted)
        return configuration.label
            .foregroundStyle(primary || pressed ? Color.black : Color.white)
            .background(
                pressed ? (primary ? Color.white : accent) : (primary ? accent : .white.opacity(0.09)),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .scaleEffect(pressed && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
            .opacity(enabled ? 1 : 0.32)
    }
}

private struct NavigationKeyMonitor: NSViewRepresentable {
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) {
            [weak view, weak coordinator] event in
            guard let window = view?.window, event.window === window,
                  !(window.firstResponder is NSTextView),
                  coordinator?.handle(event) == true else { return event }
            return nil
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.handle = handle
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(handle: handle)
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }

    final class Coordinator {
        var handle: (NSEvent) -> Bool
        var monitor: Any?

        init(handle: @escaping (NSEvent) -> Bool) {
            self.handle = handle
        }
    }
}
