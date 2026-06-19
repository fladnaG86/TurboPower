// TurboPower — menu bar app to toggle Turbo Boost and set Power Limits
// Talks to turbopower-daemon over a Unix socket. No privileges in the GUI itself.

import SwiftUI
import Network
import Foundation

let SOCKET_PATH = "/var/run/turbopower.sock"
let APP_VERSION  = "1.0"

// MARK: - Socket client

func sendToDaemon(_ payload: String) async -> String {
    await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
        let params = NWParameters.tcp
        let conn = NWConnection(to: .unix(path: SOCKET_PATH), using: params)
        var resumed = false
        func resume(_ s: String) {
            if !resumed { resumed = true; cont.resume(returning: s) }
        }
        conn.stateUpdateHandler = { st in
            if case .ready = st {
                let data = (payload + "\n").data(using: .utf8)!
                conn.send(content: data, completion: .contentProcessed { _ in
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                        resume(String(data: data ?? Data(), encoding: .utf8) ?? "")
                        conn.cancel()
                    }
                })
            }
        }
        conn.start(queue: .global())
        DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) {
            resume("")
            conn.cancel()
        }
    }
}

struct Diagnose: Decodable {
    let voltageshift_present: Bool?
    let kext_loaded: Bool?
    let sip_status: String?
    let gpuswitch: Int?   // 0 integrata / 1 dedicata / 2 auto
}

struct DaemonResponse: Decodable {
    let ok: Bool?
    let rc: Int?
    let raw: String?
    let error: String?
}

// MARK: - Profili (turbo + PL1/PL2) per i9-9980HK OC_Locked

struct PowerProfile: Identifiable {
    let id: String
    let label: String
    let symbol: String
    let turbo: Bool
    let pl1: Int
    let pl2: Int
    let gpuswitch: Int   // 0 integrata / 1 dedicata / 2 auto
    let desc: String
}

let PROFILES: [PowerProfile] = [
    PowerProfile(id: "low",    label: "Low",    symbol: "leaf.fill",          turbo: false, pl1: 20,  pl2: 25,  gpuswitch: 0, desc: "Silenzioso / batteria (dGPU off)"),
    PowerProfile(id: "medium", label: "Medium", symbol: "speedometer",        turbo: true,  pl1: 45,  pl2: 80,  gpuswitch: 2, desc: "Bilanciato (stock)"),
    PowerProfile(id: "high",   label: "High",   symbol: "flame.fill",         turbo: true,  pl1: 100, pl2: 125, gpuswitch: 2, desc: "Massime prestazioni"),
]

// label GPU mode -> nome
func gpuLabel(_ m: Int) -> String { ["Integrata", "Dedicata", "Automatica"].indices.contains(m) ? ["Integrata","Dedicata","Automatica"][m] : "—" }

// MARK: - Controller

class TurboController: ObservableObject {
    @Published var connected = false
    @Published var diag: Diagnose?
    @Published var infoRaw = "—"
    @Published var lastError = ""
    @Published var busy = false

    @Published var turboOn = true
    @Published var pl1: Double = 45
    @Published var pl2: Double = 80
    @Published var gpuMode: Int = 2   // 0 integrata / 1 dedicata / 2 auto (da diagnose)

    private var timer: Timer?

    init() {
        pl1 = UserDefaults.standard.object(forKey: "pl1") as? Double ?? 45
        pl2 = UserDefaults.standard.object(forKey: "pl2") as? Double ?? 80
        turboOn = UserDefaults.standard.object(forKey: "turbo") as? Bool ?? true
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit { timer?.invalidate() }

    func refresh() {
        Task { @MainActor in
            await self.poll()
        }
    }

    @MainActor
    func poll() async {
        // diagnose
        let dResp = await sendToDaemon("{\"cmd\":\"diagnose\"}")
        if dResp.isEmpty {
            connected = false
            return
        }
        connected = true
        if let data = dResp.data(using: .utf8) {
            self.diag = try? JSONDecoder().decode(Diagnose.self, from: data)
            if let g = self.diag?.gpuswitch, (0...2).contains(g) { self.gpuMode = g }
        }
        // info
        let iResp = await sendToDaemon("{\"cmd\":\"info\"}")
        if let data = iResp.data(using: .utf8),
           let r = try? JSONDecoder().decode(DaemonResponse.self, from: data) {
            infoRaw = r.raw ?? "—"
        }
    }

    @MainActor
    func setTurbo(_ on: Bool) async {
        busy = true
        defer { busy = false }
        let val = on ? 1 : 0
        let resp = await sendToDaemon("{\"cmd\":\"turbo\",\"val\":\(val)}")
        if let data = resp.data(using: .utf8),
           let r = try? JSONDecoder().decode(DaemonResponse.self, from: data), r.ok == true {
            turboOn = on
            UserDefaults.standard.set(on, forKey: "turbo")
            lastError = ""
        } else {
            lastError = "Errore turbo: \(resp)"
            await poll()
        }
        await poll()
    }

    @MainActor
    func applyPower() async {
        busy = true
        defer { busy = false }
        let resp = await sendToDaemon("{\"cmd\":\"power\",\"pl1\":\(Int(pl1)),\"pl2\":\(Int(pl2))}")
        if let data = resp.data(using: .utf8),
           let r = try? JSONDecoder().decode(DaemonResponse.self, from: data), r.ok == true {
            UserDefaults.standard.set(pl1, forKey: "pl1")
            UserDefaults.standard.set(pl2, forKey: "pl2")
            lastError = ""
        } else {
            lastError = "Errore power: \(resp)"
        }
        await poll()
    }

    @MainActor
    func revert() async {
        busy = true
        defer { busy = false }
        _ = await sendToDaemon("{\"cmd\":\"revert\"}")
        turboOn = true
        pl1 = 45
        pl2 = 80
        UserDefaults.standard.set(true, forKey: "turbo")
        UserDefaults.standard.set(45.0, forKey: "pl1")
        UserDefaults.standard.set(80.0, forKey: "pl2")
        await poll()
    }

    // profilo = turbo + PL1/PL2 + gpuswitch applicati atomicamente dal daemon
    @MainActor
    func applyProfile(_ p: PowerProfile) async {
        busy = true
        defer { busy = false }
        let resp = await sendToDaemon("{\"cmd\":\"profile\",\"turbo\":\(p.turbo ? 1 : 0),\"pl1\":\(p.pl1),\"pl2\":\(p.pl2),\"gpuswitch\":\(p.gpuswitch)}")
        if let data = resp.data(using: .utf8),
           let r = try? JSONDecoder().decode(DaemonResponse.self, from: data), r.ok == true {
            turboOn = p.turbo
            pl1 = Double(p.pl1)
            pl2 = Double(p.pl2)
            gpuMode = p.gpuswitch
            UserDefaults.standard.set(p.turbo, forKey: "turbo")
            UserDefaults.standard.set(Double(p.pl1), forKey: "pl1")
            UserDefaults.standard.set(Double(p.pl2), forKey: "pl2")
            lastError = ""
        } else {
            lastError = "Errore profilo \(p.label): \(resp)"
            await poll()
        }
        await poll()
    }

    // modalita' GPU singola (0 integrata / 1 dedicata / 2 auto)
    @MainActor
    func setGPU(_ mode: Int) async {
        busy = true
        defer { busy = false }
        let resp = await sendToDaemon("{\"cmd\":\"gpu\",\"val\":\(mode)}")
        if let data = resp.data(using: .utf8),
           let r = try? JSONDecoder().decode(DaemonResponse.self, from: data), r.ok == true {
            gpuMode = mode
            lastError = ""
        } else {
            lastError = "Errore GPU: \(resp)"
        }
        await poll()
    }

    // profilo attualmente attivo (in base a turbo/pl1/pl2/gpuswitch correnti)
    var activeProfile: String? {
        PROFILES.first {
            $0.turbo == turboOn && $0.pl1 == Int(pl1) && $0.pl2 == Int(pl2) && $0.gpuswitch == gpuMode
        }?.id
    }

    func installHelper() {
        let url = URL(fileURLWithPath: Bundle.main.bundlePath)
            .deletingLastPathComponent()
            .appendingPathComponent("install.sh")
        let script = "do shell script \"bash \\\"\(url.path)\\\"\" with administrator privileges"
        if let ns = NSAppleScript(source: script) {
            var err: NSDictionary?
            ns.executeAndReturnError(&err)
            if err != nil { lastError = "Installazione fallita (vedi Console)" }
        }
        refresh()
    }
}

// MARK: - UI

@main
struct TurboPowerApp: App {
    @StateObject private var ctrl = TurboController()
    var body: some Scene {
        MenuBarExtra("TurboPower", systemImage: "bolt.horizontal") {
            ContentView().environmentObject(ctrl)
        }
        .menuBarExtraStyle(.window)
    }
}

struct ContentView: View {
    @EnvironmentObject var ctrl: TurboController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // status / diagnose
            statusBlock

            if !ctrl.connected {
                helperBlock
            } else {
                Divider()
                profileBlock
                Divider()
                turboBlock
                Divider()
                powerBlock
                Divider()
                gpuBlock
                Divider()
                infoBlock
                HStack {
                    Button("Revert default") { Task { await ctrl.revert() } }
                        .disabled(ctrl.busy)
                    Spacer()
                    Button("Aggiorna") { ctrl.refresh() }
                }
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private var statusBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: ctrl.connected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundColor(ctrl.connected ? .green : .orange)
                Text(ctrl.connected ? "Helper connesso" : "Helper non connesso")
                    .font(.headline)
            }
            if let d = ctrl.diag {
                Group {
                    Text("voltageshift: \(d.voltageshift_present == true ? "✓" : "✗ mancante")")
                    Text("kext: \(d.kext_loaded == true ? "✓ caricato" : "✗ non caricato")")
                    Text("SIP: \(d.sip_status ?? "—")")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var helperBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Installa l'helper root per attivare i controlli (una sola password admin).")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Installa helper…") { ctrl.installHelper() }
        }
    }

    private var profileBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Profili").font(.caption).foregroundStyle(.secondary)
            VStack(spacing: 6) {
                ForEach(PROFILES) { p in
                    Button {
                        Task { await ctrl.applyProfile(p) }
                    } label: {
                        HStack {
                            Image(systemName: p.symbol)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.label).font(.callout.weight(.semibold))
                                Text(p.desc).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("PL\(p.pl1)/\(p.pl2)W  turbo \(p.turbo ? "on" : "off")")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            if ctrl.activeProfile == p.id {
                                Image(systemName: "checkmark").foregroundColor(.green)
                            }
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                    .disabled(ctrl.busy)
                }
            }
        }
    }

    private var turboBlock: some View {
        Toggle(isOn: Binding(
            get: { ctrl.turboOn },
            set: { newVal in Task { await ctrl.setTurbo(newVal) } }
        )) {
            Label("Turbo Boost", systemImage: "bolt.fill")
        }
    }

    private var powerBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Power Limit").font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("PL1")
                Stepper(value: $ctrl.pl1, in: 5...140, step: 1) {
                    Text("\(Int(ctrl.pl1)) W").monospacedDigit()
                }
            }
            HStack {
                Text("PL2")
                Stepper(value: $ctrl.pl2, in: 5...140, step: 1) {
                    Text("\(Int(ctrl.pl2)) W").monospacedDigit()
                }
            }
            Button("Applica PL") { Task { await ctrl.applyPower() } }
                .disabled(ctrl.busy)
        }
    }

    private var gpuBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("GPU (switch integrata/dedicata)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("attiva: \(gpuLabel(ctrl.gpuMode))").font(.caption2).foregroundStyle(.secondary)
            }
            Picker("GPU", selection: Binding(
                get: { ctrl.gpuMode },
                set: { v in Task { await ctrl.setGPU(v) } }
            )) {
                Text("Integrata").tag(0)
                Text("Auto").tag(2)
                Text("Dedicata").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(ctrl.busy)
            Text("Integrata = dGPU spenta (risparmio). Auto = switching. Dedicata = sempre accesa.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("voltageshift info").font(.caption).foregroundStyle(.secondary)
            ScrollView { Text(ctrl.infoRaw).font(.system(size: 10, design: .monospaced)) }
                .frame(maxHeight: 80)
            if !ctrl.lastError.isEmpty {
                Text(ctrl.lastError).font(.caption).foregroundColor(.red)
            }
        }
    }
}