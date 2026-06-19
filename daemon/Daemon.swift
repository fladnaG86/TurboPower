// turbopower-daemon — root helper that applies VoltageShift turbo/power settings
// Listens on a Unix socket and executes voltageshift(1) as root.
// On boot it re-applies the last saved state from /usr/local/etc/turbopower/state.json.

import Foundation

let VOLTAGESHIFT = "/usr/local/bin/voltageshift"
let STATE_DIR     = "/usr/local/etc/turbopower"
let STATE_FILE    = "\(STATE_DIR)/state.json"
let SOCKET_PATH   = "/var/run/turbopower.sock"

struct DaemonState: Codable {
    var turbo: Int?       // 0 off, 1 on, nil = unchanged
    var pl1: Int?          // watts, nil = unchanged
    var pl2: Int?          // watts, nil = unchanged
    var gpuswitch: Int?    // 0 integrata, 1 dedicata, 2 auto, nil = unchanged
}

// ---- helpers ----------------------------------------------------------------

func log(_ msg: String) {
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    FileHandle.standardError.write(("[turbopower-daemon \(df.string(from: Date()))] " + msg + "\n").data(using: .utf8)!)
}

func run(_ args: [String]) -> (rc: Int, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: args[0])
    p.arguments = Array(args.dropFirst())
    let outPipe = Pipe(); p.standardOutput = outPipe
    p.standardError = outPipe
    do {
        try p.run()
        p.waitUntilExit()
    } catch {
        return (-1, "exec error: \(error)")
    }
    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
    return (Int(p.terminationStatus), String(data: data, encoding: .utf8) ?? "")
}

func loadState() -> DaemonState {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: STATE_FILE)) else { return DaemonState() }
    return (try? JSONDecoder().decode(DaemonState.self, from: data)) ?? DaemonState()
}

func saveState(_ s: DaemonState) {
    try? FileManager.default.createDirectory(atPath: STATE_DIR, withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(s) {
        try? data.write(to: URL(fileURLWithPath: STATE_FILE))
    }
}

// ---- apply state ------------------------------------------------------------

func applyState(_ s: DaemonState) {
    if let t = s.turbo {
        let (rc, out) = run([VOLTAGESHIFT, "turbo", String(t)])
        log("turbo \(t): rc=\(rc) \(out.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    if let pl1 = s.pl1, let pl2 = s.pl2 {
        let (rc, out) = run([VOLTAGESHIFT, "power", String(pl1), String(pl2)])
        log("power \(pl1) \(pl2): rc=\(rc) \(out.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    if let g = s.gpuswitch, (0...2).contains(g) {
        let (rc, out) = run(["/usr/bin/pmset", "-a", "gpuswitch", String(g)])
        log("gpuswitch \(g): rc=\(rc) \(out.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
}

// ---- request handling -------------------------------------------------------

struct Request: Codable {
    var cmd: String
    var val: Int?
    var turbo: Int?      // profili: 0 off, 1 on
    var pl1: Int?
    var pl2: Int?
    var gpuswitch: Int?  // profili: 0/1/2
}

func diagnose() -> [String: Any] {
    let vsExists = FileManager.default.isExecutableFile(atPath: VOLTAGESHIFT)
    let kextRc = run(["/usr/sbin/kextstat"]).out
    let kextLoaded = kextRc.contains("com.sicreative.VoltageShift") || kextRc.contains("VoltageShift")
    var sip = "unknown"
    let csr = run(["/usr/bin/csrutil", "status"]).out
    if csr.contains("disabled") { sip = "disabled" }
    else if csr.contains("enabled") { sip = "enabled" }
    // gpuswitch corrente (0 integrata / 1 dedicata / 2 auto)
    var gpuswitch = -1
    let pm = run(["/usr/bin/pmset", "-g"]).out
    for line in pm.split(separator: "\n") {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0].trimmingCharacters(in: .whitespaces) == "gpuswitch" {
            gpuswitch = Int(parts[1]) ?? -1
        }
    }
    return ["voltageshift_present": vsExists, "kext_loaded": kextLoaded, "sip_status": sip, "gpuswitch": gpuswitch]
    // Note: SIP 'enabled' may still have the kext exception; csrutil status text is returned raw too.
}

func handle(_ line: String) -> String {
    guard let data = line.data(using: .utf8),
          let req = try? JSONDecoder().decode(Request.self, from: data) else {
        return "{\"ok\":false,\"error\":\"bad request\"}"
    }
    return handleRequest(req)
}

func handleRequest(_ req: Request) -> String {
    switch req.cmd {
    case "diagnose":
        return jsonDict(diagnose())
    case "info":
        let (rc, out) = run([VOLTAGESHIFT, "info"])
        return "{\"ok\":\(rc == 0),\"rc\":\(rc),\"raw\":\(jsonString(out))}"
    case "turbo":
        guard let t = req.val, t == 0 || t == 1 else { return "{\"ok\":false,\"error\":\"val must be 0 or 1\"}" }
        let (rc, out) = run([VOLTAGESHIFT, "turbo", String(t)])
        if rc == 0 {
            var s = loadState(); s.turbo = t; saveState(s)
        }
        return "{\"ok\":\(rc == 0),\"rc\":\(rc),\"raw\":\(jsonString(out))}"
    case "power":
        guard let pl1 = req.pl1, let pl2 = req.pl2,
              (5...140).contains(pl1), (5...140).contains(pl2) else {
            return "{\"ok\":false,\"error\":\"pl1/pl2 must be 5..140\"}"
        }
        let (rc, out) = run([VOLTAGESHIFT, "power", String(pl1), String(pl2)])
        if rc == 0 {
            var s = loadState(); s.pl1 = pl1; s.pl2 = pl2; saveState(s)
        }
        return "{\"ok\":\(rc == 0),\"rc\":\(rc),\"raw\":\(jsonString(out))}"
    case "revert":
        // restore sensible defaults: turbo on, PL1=45 PL2=80
        let tRc = run([VOLTAGESHIFT, "turbo", "1"])
        let pRc = run([VOLTAGESHIFT, "power", "45", "80"])
        let ok = tRc.rc == 0 && pRc.rc == 0
        if ok { saveState(DaemonState(turbo: 1, pl1: 45, pl2: 80)) }
        return "{\"ok\":\(ok)}"
    case "profile":
        // applica turbo + PL1/PL2 + gpuswitch in un colpo e persiste lo stato.
        // Usato dai pulsanti Low/Medium/High della GUI.
        guard let t = req.turbo, t == 0 || t == 1 else {
            return "{\"ok\":false,\"error\":\"turbo must be 0 or 1\"}"
        }
        guard let pl1 = req.pl1, let pl2 = req.pl2,
              (5...140).contains(pl1), (5...140).contains(pl2) else {
            return "{\"ok\":false,\"error\":\"pl1/pl2 must be 5..140\"}"
        }
        let (tRc, tOut) = run([VOLTAGESHIFT, "turbo", String(t)])
        let (pRc, pOut) = run([VOLTAGESHIFT, "power", String(pl1), String(pl2)])
        var ok = tRc == 0 && pRc == 0
        var gOut = ""
        // gpuswitch opzionale (0 integrata / 1 dedicata / 2 auto)
        if let g = req.gpuswitch, (0...2).contains(g) {
            let (gRc, gRaw) = run(["/usr/bin/pmset", "-a", "gpuswitch", String(g)])
            gOut = gRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            if gRc != 0 { ok = false }
        }
        if ok {
            var s = loadState()   // merge: preserva gpuswitch se il profilo non lo tocca
            s.turbo = t; s.pl1 = pl1; s.pl2 = pl2
            if let g = req.gpuswitch, (0...2).contains(g) { s.gpuswitch = g }
            saveState(s)
        }
        let raw = jsonString("\(tOut.trimmingCharacters(in: .whitespacesAndNewlines)) | \(pOut.trimmingCharacters(in: .whitespacesAndNewlines)) | \(gOut)")
        return "{\"ok\":\(ok),\"rc\":\(ok ? 0 : -1),\"raw\":\(raw)}"
    case "gpu":
        // imposta il gpuswitch di pmset: 0 integrata / 1 dedicata / 2 auto
        guard let g = req.val, (0...2).contains(g) else {
            return "{\"ok\":false,\"error\":\"val must be 0/1/2\"}"
        }
        let (rc, out) = run(["/usr/bin/pmset", "-a", "gpuswitch", String(g)])
        if rc == 0 { var s = loadState(); s.gpuswitch = g; saveState(s) }
        return "{\"ok\":\(rc == 0),\"rc\":\(rc),\"raw\":\(jsonString(out))}"
    default:
        return "{\"ok\":false,\"error\":\"unknown cmd \(req.cmd)\"}"
    }
}

func jsonString(_ s: String) -> String {
    // safe JSON string escaping
    let esc = s.replacingOccurrences(of: "\\", with: "\\\\")
                 .replacingOccurrences(of: "\"", with: "\\\"")
                 .replacingOccurrences(of: "\n", with: "\\n")
    return "\"\(esc)\""
}

func jsonDict(_ d: [String: Any]) -> String {
    var parts: [String] = []
    for (k, v) in d {
        let vstr: String
        if let b = v as? Bool { vstr = b ? "true" : "false" }
        else if let i = v as? Int { vstr = String(i) }
        else if let s = v as? String { vstr = jsonString(s) }
        else { vstr = jsonString(String(describing: v)) }
        parts.append("\"\(k)\":\(vstr)")
    }
    return "{" + parts.joined(separator: ",") + "}"
}

// ---- socket server ----------------------------------------------------------

func startServer() {
    // re-apply saved state at boot
    let s = loadState()
    log("boot: re-applying state turbo=\(String(describing: s.turbo)) pl1=\(String(describing: s.pl1)) pl2=\(String(describing: s.pl2))")
    applyState(s)

    unlink(SOCKET_PATH)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { log("socket() failed"); exit(1) }
    var addr = sockaddr_un()
    // Darwin sockaddr_un = { sun_len:1, sun_family:1, sun_path[104] }.
    // Impostiamo entrambi i campi di testa e scriviamo il path all'offset corretto
    // di sun_path (non all'offset di sun_family, altrimenti il primo byte '/' del path
    // sovrascriverebbe sun_family -> bind() ritorna EAFNOSUPPORT).
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathC = SOCKET_PATH.utf8CString
    let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path) ?? 2
    withUnsafeMutablePointer(to: &addr) { addrPtr in
        let raw = UnsafeMutableRawPointer(addrPtr)
        let cap = MemoryLayout<sockaddr_un>.size - pathOffset
        let n = min(pathC.count, cap)
        pathC.withUnsafeBufferPointer { buf in
            _ = memcpy(raw.advanced(by: pathOffset), buf.baseAddress, n)
        }
    }
    let rc = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard rc == 0 else { log("bind() failed: \(String(cString: strerror(errno)))"); exit(1) }
    chmod(SOCKET_PATH, 0o666)
    guard listen(fd, 8) == 0 else { log("listen() failed"); exit(1) }
    log("listening on \(SOCKET_PATH)")

    let bufSize = 4096
    // Serializza l'esecuzione dei comandi (voltageshift + read/write di state.json):
    // un solo comando alla volta -> niente race su state.json, niente processi
    // voltageshift sovrapposti che si pestano i piedi sui MSR. La I/O di ogni
    // connessione invece gira sul suo thread, cosi' un client lento/bloccato non
    // ferma mai l'accept() loop.
    let workQueue = DispatchQueue(label: "turbopower.work", qos: .userInitiated)

    while true {
        let client = accept(fd, nil, nil)
        if client < 0 { log("accept() failed"); continue }
        // Ogni connessione su un thread separato: accept() resta sempre libero di
        // servire il client successivo. Un client appeso blocca solo il suo thread
        // (e al massimo per il timeout di 5s, poi viene chiuso).
        DispatchQueue.global(qos: .userInitiated).async {
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var buf = [UInt8](repeating: 0, count: bufSize)
            let n = read(client, &buf, bufSize)
            if n > 0 {
                let line = String(bytes: buf.prefix(Int(n)), encoding: .utf8)?
                           .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                // diagnose/info sono read-only (non toccano state.json ne' scrivono MSR):
                // li eseguiamo in concorrenza piena sul thread della connessione.
                // I comandi mutanti (turbo/power/profile/gpu/revert) vanno serializzati
                // per evitare race su state.json e processi voltageshift sovrapposti.
                let resp: String
                if let data = line.data(using: .utf8),
                   let req = try? JSONDecoder().decode(Request.self, from: data),
                   req.cmd == "diagnose" || req.cmd == "info" {
                    resp = handleRequest(req) + "\n"
                } else {
                    resp = workQueue.sync { handle(line) } + "\n"
                }
                _ = resp.withCString { ptr in write(client, ptr, resp.utf8.count) }
            }
            // n<=0: EOF del client oppure timeout di ricezione -> chiudiamo.
            close(client)
        }
    }
}

startServer()