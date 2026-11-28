// NetPriority — choose which network (Wi-Fi / Ethernet / …) macOS uses first.
// Uses `networksetup -ordernetworkservices` (needs admin password once per change).
// Note: no SwiftUI macros (@State/@Observable) so it builds with Command Line Tools only.

import SwiftUI
import AppKit
import Network
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Model

enum Kind: String {
    case wifi, ethernet, vpn, bridge, phone, other
    var icon: String {
        switch self {
        case .wifi: return "wifi"
        case .ethernet: return "cable.connector.horizontal"
        case .vpn: return "lock.shield.fill"
        case .bridge: return "bolt.horizontal.fill"
        case .phone: return "iphone"
        case .other: return "network"
        }
    }
    var tint: Color {
        switch self {
        case .wifi: return .blue
        case .ethernet: return .orange
        case .vpn: return .purple
        case .phone: return .green
        default: return .gray
        }
    }
}

struct Service: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let port: String
    let device: String
    let disabled: Bool
    var ip: String? = nil
    var cableActive = false
    var latency: Double? = nil
    var pinging = false

    var connected: Bool { ip != nil }

    var kind: Kind {
        if port == "Wi-Fi" || port == "AirPort" { return .wifi }
        if device.isEmpty { return .vpn }
        if device.hasPrefix("bridge") { return .bridge }
        if port.localizedCaseInsensitiveContains("iphone") || port.localizedCaseInsensitiveContains("bluetooth") { return .phone }
        if device.hasPrefix("en") { return .ethernet }
        return .other
    }

    var statusText: String {
        if disabled { return "Απενεργοποιημένο" }
        if connected { return ip! }
        if kind == .vpn { return "VPN" }
        if cableActive { return "Συνδεδεμένο, χωρίς IP" }
        return "Αποσυνδεδεμένο"
    }
}

@discardableResult
func sh(_ cmd: String) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", cmd]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = Pipe()
    do { try p.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
}

func shQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// Average RTT in ms to 1.1.1.1 forced through a given interface.
func pingLatency(device: String) -> Double? {
    let out = sh("/sbin/ping -c 3 -i 0.3 -t 4 -b \(shQuote(device)) 1.1.1.1 2>/dev/null")
    guard let line = out.split(separator: "\n").first(where: { $0.contains("min/avg/max") }),
          let eq = line.split(separator: "=").last else { return nil }
    let parts = eq.trimmingCharacters(in: .whitespaces).split(separator: "/")
    return parts.count > 1 ? Double(parts[1]) : nil
}

func readServices() -> [Service] {
    let out = sh("/usr/sbin/networksetup -listnetworkserviceorder")
    var result: [Service] = []
    var pendingName: String?
    var pendingDisabled = false
    for line in out.split(separator: "\n").map(String.init) {
        if line.hasPrefix("(Hardware Port:"), let name = pendingName {
            let inner = line.dropFirst(1).dropLast(1)
            let parts = inner.components(separatedBy: ", Device: ")
            let port = parts[0].replacingOccurrences(of: "Hardware Port: ", with: "")
            let dev = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            var s = Service(name: name, port: port, device: dev, disabled: pendingDisabled)
            if !dev.isEmpty {
                s.cableActive = sh("/sbin/ifconfig \(shQuote(dev)) 2>/dev/null").contains("status: active")
                let ip = sh("/usr/sbin/ipconfig getifaddr \(shQuote(dev))").trimmingCharacters(in: .whitespacesAndNewlines)
                s.ip = ip.isEmpty ? nil : ip
            }
            result.append(s)
            pendingName = nil
        } else if line.hasPrefix("("), let close = line.firstIndex(of: ")") {
            pendingDisabled = line.hasPrefix("(*)")
            pendingName = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        }
    }
    return result
}

func readDefaultInterface() -> String {
    sh("/sbin/route -n get default 2>/dev/null | awk '/interface:/{print $2}'")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    @Published var services: [Service] = []
    @Published var defaultIface = ""
    @Published var message = ""
    @Published var messageIsError = false
    @Published var dirty = false
    @Published var busy = false
    @Published var hideInactive: Bool {
        didSet { UserDefaults.standard.set(hideInactive, forKey: "hideInactive") }
    }
    // menu bar panel state (no @State: SwiftUI macros aren't available with CLT)
    @Published var panelShown = false
    @Published var hoveredID: String?
    @Published var refreshTick = 0
    private var lastPing = Date.distantPast

    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    private let monitor = NWPathMonitor()
    private var savedLatencies: [String: Double] = [:]

    init() {
        hideInactive = UserDefaults.standard.object(forKey: "hideInactive") as? Bool ?? true
        reload()
        // Auto-refresh when a cable is plugged in / Wi-Fi changes.
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 800_000_000)
                if self?.dirty == false { self?.reload() }
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    var current: Service? { services.first { !$0.device.isEmpty && $0.device == defaultIface } }
    var firstKind: Kind? { services.first { $0.kind == .wifi || $0.kind == .ethernet }?.kind }

    var visible: [Service] {
        hideInactive
            ? services.filter { $0.connected || $0.cableActive || $0.kind == .wifi }
            : services
    }

    func reload() {
        var list = readServices()
        for i in list.indices { list[i].latency = savedLatencies[list[i].name] }
        services = list
        defaultIface = readDefaultInterface()
        dirty = false
    }

    // Reordering works on the full list even when some rows are hidden.
    func move(_ id: String, before target: String) {
        guard id != target,
              let from = services.firstIndex(where: { $0.id == id }),
              let toOrig = services.firstIndex(where: { $0.id == target }) else { return }
        let item = services.remove(at: from)
        var to = services.firstIndex(where: { $0.id == target }) ?? services.count
        if from < toOrig { to += 1 }   // dragging down → place after the target
        services.insert(item, at: to)
        dirty = true
    }

    func shift(_ id: String, by delta: Int) {
        let vis = visible.map(\.id)
        guard let vi = vis.firstIndex(of: id) else { return }
        let ni = vi + delta
        guard vis.indices.contains(ni),
              let a = services.firstIndex(where: { $0.id == id }),
              let b = services.firstIndex(where: { $0.id == vis[ni] }) else { return }
        withAnimation(.snappy) { services.swapAt(a, b) }
        dirty = true
    }

    func prioritize(_ kind: Kind) {
        let first = services.filter { $0.kind == kind }
        let rest = services.filter { $0.kind != kind }
        guard !busy else { return }
        busy = true
        withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) { services = first + rest }
        // let the reorder animation play before the (blocking) password dialog appears
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            apply()
        }
    }

    func apply() {
        busy = true
        let args = services.map { shQuote($0.name) }.joined(separator: " ")
        let cmd = "/usr/sbin/networksetup -ordernetworkservices \(args)"
        let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var err: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&err)
        if let err = err {
            messageIsError = true
            message = (err[NSAppleScript.errorNumber] as? Int) == -128
                ? "Ακυρώθηκε"
                : "Σφάλμα: \(err[NSAppleScript.errorMessage] ?? "")"
            busy = false
            withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) { reload() }
            return
        }
        messageIsError = false
        message = "Η σειρά αποθηκεύτηκε"
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            reload()
            busy = false
        }
    }

    func refreshAnimated() {
        refreshTick += 1
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { reload() }
    }

    /// Ping at most every 30 s (used when the menu bar panel opens).
    func autoPing() {
        guard Date().timeIntervalSince(lastPing) > 30 else { return }
        testLatency()
    }

    func testLatency() {
        lastPing = Date()
        for s in services where s.connected {
            guard let i = services.firstIndex(of: s) else { continue }
            services[i].pinging = true
            let dev = s.device, name = s.name
            Task.detached {
                let ms = pingLatency(device: dev)
                await MainActor.run {
                    self.savedLatencies[name] = ms
                    if let j = self.services.firstIndex(where: { $0.name == name }) {
                        self.services[j].latency = ms
                        self.services[j].pinging = false
                    }
                }
            }
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            message = "Login item: \(error.localizedDescription)"
            messageIsError = true
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - Liquid Glass helpers (macOS 26+, falls back to materials on 14/15)

extension View {
    @ViewBuilder
    func glassCard(cornerRadius r: CGFloat = 18, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            let g: Glass = tint.map { Glass.regular.tint($0.opacity(0.35)) } ?? .regular
            self.glassEffect(interactive ? g.interactive() : g, in: .rect(cornerRadius: r))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: r, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(.white.opacity(0.15)))
        }
    }

    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }

    @ViewBuilder
    func glassGroup(spacing: CGFloat = 12) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else { self }
    }
}

// MARK: - Views

struct Backdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.18, blue: 0.40),
                                    Color(red: 0.05, green: 0.30, blue: 0.42)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color.blue.opacity(0.55)).frame(width: 340).blur(radius: 90).offset(x: -170, y: -220)
            Circle().fill(Color.orange.opacity(0.40)).frame(width: 300).blur(radius: 100).offset(x: 190, y: 240)
            Circle().fill(Color.teal.opacity(0.45)).frame(width: 260).blur(radius: 90).offset(x: 160, y: -120)
        }
        .ignoresSafeArea()
    }
}

struct HeroCard: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let cur = store.current
        HStack(spacing: 14) {
            Image(systemName: cur?.kind.icon ?? "wifi.slash")
                .font(.system(size: 26, weight: .semibold))
                .frame(width: 54, height: 54)
                .glassCard(cornerRadius: 27, tint: cur?.kind.tint ?? .red)
            VStack(alignment: .leading, spacing: 3) {
                Text("ΧΡΗΣΙΜΟΠΟΙΕΙΤΑΙ ΤΩΡΑ").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                Text(cur?.name ?? "Χωρίς σύνδεση").font(.title3.weight(.semibold))
                Text([cur?.device, cur?.ip].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            if let ms = cur?.latency {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(String(format: "%.0f", ms)).font(.title.weight(.bold).monospacedDigit())
                    Text("ms").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 24)
    }
}

struct QuickSwitch: View {
    @EnvironmentObject var store: Store
    var body: some View {
        HStack(spacing: 10) {
            choice(.wifi, "Wi-Fi πρώτα")
            choice(.ethernet, "Ethernet πρώτα")
        }
        .glassGroup()
    }

    func choice(_ kind: Kind, _ title: String) -> some View {
        let isOn = store.firstKind == kind
        return Button { store.prioritize(kind) } label: {
            HStack {
                Image(systemName: kind.icon)
                Text(title).fontWeight(.semibold)
                if isOn { Image(systemName: "checkmark.circle.fill") }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .controlSize(.large)
        .glassButton(prominent: isOn)
        .tint(isOn ? kind.tint : nil)
        .disabled(store.busy)
    }
}

struct ServiceRow: View {
    @EnvironmentObject var store: Store
    let s: Service
    let rank: Int
    let isFirst: Bool
    let isLast: Bool

    var body: some View {
        let inUse = !s.device.isEmpty && s.device == store.defaultIface
        HStack(spacing: 12) {
            Text("\(rank)")
                .font(.callout.weight(.bold).monospacedDigit())
                .frame(width: 26, height: 26)
                .glassCard(cornerRadius: 13)
            Image(systemName: s.kind.icon)
                .font(.title3)
                .foregroundStyle(s.connected ? s.kind.tint : .secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(s.name).fontWeight(inUse ? .semibold : .regular)
                    if inUse {
                        Text("ΕΝΕΡΓΟ").font(.caption2.weight(.heavy))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.green.opacity(0.25), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                Text(s.device.isEmpty ? s.statusText : "\(s.device) · \(s.statusText)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            if s.pinging {
                ProgressView().controlSize(.small)
            } else if let ms = s.latency {
                Text(String(format: "%.0f ms", ms)).font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(ms < 40 ? .green : ms < 100 ? .yellow : .red)
            }
            Circle()
                .fill(s.connected ? Color.green : s.cableActive ? .orange : .gray.opacity(0.5))
                .frame(width: 8, height: 8)
            VStack(spacing: 2) {
                Button { store.shift(s.id, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(isFirst)
                Button { store.shift(s.id, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(isLast)
            }
            .buttonStyle(.borderless)
            .font(.caption.weight(.bold))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .glassCard(cornerRadius: 16, tint: inUse ? s.kind.tint : nil, interactive: true)
        .opacity(s.disabled ? 0.55 : 1)
        .contentShape(Rectangle())
        .onDrag { NSItemProvider(object: s.id as NSString) }
        .onDrop(of: [UTType.text], isTargeted: nil) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: NSString.self) { obj, _ in
                guard let id = obj as? String else { return }
                Task { @MainActor in withAnimation(.snappy) { store.move(id, before: s.id) } }
            }
            return true
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let vis = store.visible
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("NetPriority").font(.largeTitle.weight(.bold))
                    Text("Διάλεξε ποιο δίκτυο χρησιμοποιεί πρώτα το Mac").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 8) {
                    Button { store.testLatency() } label: { Label("Ping", systemImage: "speedometer") }
                        .help("Μέτρηση καθυστέρησης σε κάθε συνδεδεμένο δίκτυο")
                    Button { store.reload() } label: { Image(systemName: "arrow.clockwise") }
                        .help("Ανανέωση")
                }
                .glassButton()
                .glassGroup()
            }

            HeroCard()
            QuickSwitch()

            HStack {
                Text("Σειρά προτεραιότητας").font(.headline)
                Spacer()
                Toggle("Μόνο ενεργά", isOn: $store.hideInactive).toggleStyle(.switch).controlSize(.mini)
            }
            .padding(.top, 4)

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(Array(vis.enumerated()), id: \.element.id) { i, s in
                        ServiceRow(s: s, rank: (store.services.firstIndex(of: s) ?? i) + 1,
                                   isFirst: i == 0, isLast: i == vis.count - 1)
                    }
                }
                .padding(2)
                .glassGroup(spacing: 8)
            }
            .scrollIndicators(.never)

            HStack(spacing: 10) {
                if !store.message.isEmpty {
                    Label(store.message, systemImage: store.messageIsError ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(store.messageIsError ? .orange : .green)
                }
                Spacer()
                if store.busy { ProgressView().controlSize(.small) }
                Button("Αναίρεση") { store.reload() }.disabled(!store.dirty).glassButton()
                Button("Εφαρμογή") { store.apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!store.dirty || store.busy)
                    .glassButton(prominent: true)
            }
            .controlSize(.large)
        }
        .padding(22)
        .padding(.top, 6)
        .frame(minWidth: 500, idealWidth: 540, minHeight: 600, idealHeight: 680)
        .background(Backdrop())
        .preferredColorScheme(.dark)
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Form {
            Toggle("Άνοιγμα κατά την εκκίνηση (Launch at login)",
                   isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
            Toggle("Εμφάνιση μόνο ενεργών δικτύων", isOn: $store.hideInactive)
        }
        .padding(20)
        .frame(width: 420)
    }
}

// MARK: - Menu bar panel

struct MenuPanel: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow
    @Namespace private var ns

    var body: some View {
        VStack(spacing: 12) {
            hero.appear(store.panelShown, 0)
            switcher.appear(store.panelShown, 1)
            list.appear(store.panelShown, 2)
            footer.appear(store.panelShown, 3)
        }
        .padding(14)
        .frame(width: 320)
        .background(alignment: .top) {
            // soft colour wash that follows the active network
            LinearGradient(colors: [(store.current?.kind.tint ?? .gray).opacity(0.35), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 160)
                .animation(.easeInOut(duration: 0.6), value: store.current?.kind)
        }
        .onAppear {
            store.reload()
            withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { store.panelShown = true }
            store.autoPing()
        }
        .onDisappear { store.panelShown = false; store.hoveredID = nil }
    }

    // current connection
    var hero: some View {
        let cur = store.current
        return HStack(spacing: 12) {
            Image(systemName: cur?.kind.icon ?? "wifi.slash")
                .font(.system(size: 20, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: cur?.id)
                .frame(width: 44, height: 44)
                .glassCard(cornerRadius: 22, tint: cur?.kind.tint ?? .red)
            VStack(alignment: .leading, spacing: 2) {
                Text("ΤΩΡΑ").font(.caption2.weight(.heavy)).foregroundStyle(.secondary)
                Text(cur?.name ?? "Χωρίς σύνδεση").font(.headline)
                    .contentTransition(.interpolate)
                Text(cur?.ip ?? "—").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Spacer()
            Group {
                if cur?.pinging == true {
                    ProgressView().controlSize(.small)
                } else if let ms = cur?.latency {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(String(format: "%.0f", ms)).font(.title2.weight(.bold).monospacedDigit())
                            .contentTransition(.numericText(value: ms))
                        Text("ms").font(.caption2).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(ms < 40 ? .green : ms < 100 ? .yellow : .red)
                }
            }
            .transition(.scale.combined(with: .opacity))
        }
        .padding(12)
        .glassCard(cornerRadius: 20)
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: cur?.id)
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: cur?.latency)
    }

    // Wi-Fi / Ethernet segmented switch with a sliding glass pill
    var switcher: some View {
        HStack(spacing: 4) {
            segment(.wifi, "Wi-Fi")
            segment(.ethernet, "Ethernet")
        }
        .padding(4)
        .glassCard(cornerRadius: 16)
        .animation(.spring(response: 0.45, dampingFraction: 0.72), value: store.firstKind)
    }

    func segment(_ kind: Kind, _ title: String) -> some View {
        let on = store.firstKind == kind
        return Button { store.prioritize(kind) } label: {
            HStack(spacing: 6) {
                Image(systemName: kind.icon)
                    .symbolEffect(.bounce, value: on)
                Text(title).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .foregroundStyle(on ? Color.white : Color.primary.opacity(0.75))
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(kind.tint.gradient)
                        .shadow(color: kind.tint.opacity(0.5), radius: 8, y: 2)
                        .matchedGeometryEffect(id: "pill", in: ns)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.busy)
        .overlay(alignment: .trailing) {
            if store.busy && on {
                ProgressView().controlSize(.mini).tint(.white).padding(.trailing, 10)
                    .transition(.opacity)
            }
        }
    }

    // compact priority list
    var list: some View {
        let vis = store.visible
        return VStack(spacing: 4) {
            ForEach(Array(vis.enumerated()), id: \.element.id) { i, s in
                let inUse = !s.device.isEmpty && s.device == store.defaultIface
                let hovered = store.hoveredID == s.id
                HStack(spacing: 10) {
                    Text("\(i + 1)").font(.caption.weight(.bold).monospacedDigit())
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(.primary.opacity(0.08)))
                        .contentTransition(.numericText())
                    Image(systemName: s.kind.icon)
                        .foregroundStyle(s.connected ? s.kind.tint : .secondary)
                        .frame(width: 18)
                    Text(s.name).font(.callout).lineLimit(1)
                    Spacer()
                    if let ms = s.latency {
                        Text(String(format: "%.0f ms", ms)).font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Circle()
                        .fill(s.connected ? Color.green : s.cableActive ? .orange : .gray.opacity(0.5))
                        .frame(width: 7, height: 7)
                        .shadow(color: s.connected ? .green : .clear, radius: inUse ? 4 : 0)
                        .scaleEffect(inUse ? 1.25 : 1)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(inUse ? s.kind.tint.opacity(0.18) : hovered ? Color.primary.opacity(0.07) : .clear)
                )
                .scaleEffect(hovered ? 1.015 : 1)
                .onHover { h in
                    withAnimation(.easeOut(duration: 0.15)) { store.hoveredID = h ? s.id : (store.hoveredID == s.id ? nil : store.hoveredID) }
                }
                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                        removal: .opacity))
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.78), value: vis.map(\.id))
    }

    var footer: some View {
        HStack(spacing: 8) {
            Button {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Άνοιγμα", systemImage: "macwindow").frame(maxWidth: .infinity)
            }
            Button { store.refreshAnimated(); store.testLatency() } label: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(Double(store.refreshTick) * 360))
                    .animation(.spring(response: 0.6, dampingFraction: 0.7), value: store.refreshTick)
            }
            .help("Ανανέωση + ping")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .keyboardShortcut("q")
                .help("Έξοδος")
        }
        .controlSize(.large)
        .glassButton()
        .glassGroup(spacing: 8)
    }
}

extension View {
    /// Staggered slide-up + fade when the panel opens.
    func appear(_ shown: Bool, _ i: Int) -> some View {
        self.opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .scaleEffect(shown ? 1 : 0.97)
            .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(Double(i) * 0.05), value: shown)
    }
}

@main
struct NetPriorityApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        Window("NetPriority", id: "main") {
            ContentView().environmentObject(store)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 540, height: 680)

        Settings { SettingsView().environmentObject(store) }

        MenuBarExtra {
            MenuPanel().environmentObject(store)
        } label: {
            Image(systemName: store.current?.kind.icon ?? "network.slash")
        }
        .menuBarExtraStyle(.window)
    }
}
