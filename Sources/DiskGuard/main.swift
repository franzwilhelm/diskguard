import Cocoa
import Foundation
import Darwin
import Sparkle


// Settings come from the environment (DG_*), then `defaults write no.franzvonderlippe.DiskGuard <key>`.
func setting(_ env: String, _ key: String) -> String? {
    if let value = ProcessInfo.processInfo.environment[env], !value.isEmpty { return value }
    if let value = UserDefaults.standard.object(forKey: key) { return "\(value)" }
    return nil
}

func settingDouble(_ env: String, _ key: String, _ fallback: Double) -> Double {
    Double(setting(env, key) ?? "") ?? fallback
}

func settingInt(_ env: String, _ key: String, _ fallback: Int) -> Int {
    Int(setting(env, key) ?? "") ?? fallback
}

func settingList(_ env: String, _ key: String) -> [String] {
    if let value = ProcessInfo.processInfo.environment[env], !value.isEmpty {
        return value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    return UserDefaults.standard.stringArray(forKey: key) ?? []
}

enum Config {
    static let autoCleanThresholdGiB = settingDouble("DG_AUTOCLEAN_GIB", "autoCleanGiB", 15.0)
    static let notifyThresholdGiB = settingDouble("DG_NOTIFY_GIB", "notifyGiB", 10.0)
    static let autoCleanCooldownSec = settingDouble("DG_AUTOCLEAN_COOLDOWN_SEC", "autoCleanCooldownSec", 2 * 3600)
    static let notifyCooldownSec = settingDouble("DG_NOTIFY_COOLDOWN_SEC", "notifyCooldownSec", 3600)
    static let janitorIntervalSec = settingDouble("DG_JANITOR_INTERVAL_SEC", "janitorIntervalSec", 600)
    static let dailyCleanIntervalSec = settingDouble("DG_DAILY_CLEAN_SEC", "dailyCleanSec", 24 * 3600)

    static let diskStopGiB = settingDouble("DG_DISK_STOP_GIB", "diskStopGiB", 5.0)
    static let memCriticalLevel = settingInt("DG_MEM_CRITICAL_LEVEL", "memCriticalLevel", 4)
    static let memFreeCriticalPct = settingInt("DG_MEM_FREE_CRITICAL_PCT", "memFreeCriticalPct", 5)
    static let memFreeWarnPct = settingInt("DG_MEM_FREE_WARN_PCT", "memFreeWarnPct", 15)

    static let watchIntervalSec = settingDouble("DG_WATCH_INTERVAL_SEC", "watchIntervalSec", 15)
    static let consecutiveSamples = settingInt("DG_CONSECUTIVE_SAMPLES", "consecutiveSamples", 2)
    static let sigkillDelaySec = settingDouble("DG_SIGKILL_DELAY_SEC", "sigkillDelaySec", 6)
    static let settleSec = settingDouble("DG_SETTLE_SEC", "settleSec", 8)
    static let maxGroupsPerEpisode = settingInt("DG_MAX_GROUPS_PER_EPISODE", "maxGroupsPerEpisode", 5)
    static let warnCooldownSec = settingDouble("DG_WARN_COOLDOWN_SEC", "warnCooldownSec", 900)

    // Only processes whose working directory is under this folder can be stopped.
    static let workRoot: String = {
        var root = setting("DG_WORK_ROOT", "workRoot") ?? (NSHomeDirectory() + "/Programming")
        root = (root as NSString).expandingTildeInPath
        return root.hasSuffix("/") ? root : root + "/"
    }()
    // Extra command names to treat as test/build runners or wrappers, e.g. ["mytool"].
    static let extraRunners = settingList("DG_EXTRA_RUNNERS", "extraRunners")
    static let extraWrappers = settingList("DG_EXTRA_WRAPPERS", "extraWrappers")
    // Subcommands that count as runners, e.g. ["mytool verify"].
    static let runnerSubcommands = settingList("DG_RUNNER_SUBCOMMANDS", "runnerSubcommands")
    static let dryRun = setting("DG_DRY_RUN", "dryRun") == "1"
    static let notificationsEnabled = setting("DG_NO_NOTIFY", "noNotify") != "1"

    static let supportDir = NSHomeDirectory() + "/Library/Application Support/DiskGuard"
    static let logDir = NSHomeDirectory() + "/Library/Logs/DiskGuard"
    static let logPath = setting("DG_LOG_PATH", "watchLogPath") ?? (logDir + "/watch.log")
    static let janitorLogPath = logDir + "/janitor.log"
    static let stopOffPath = supportDir + "/stop-off"
}

struct DiskInfo {
    let totalGiB: Double
    let availGiB: Double
    let usedPct: Double
}

func currentDiskInfo() -> DiskInfo {
    var st = statvfs()
    let path = FileManager.default.fileExists(atPath: "/System/Volumes/Data") ? "/System/Volumes/Data" : "/"
    guard statvfs(path, &st) == 0 else {
        return DiskInfo(totalGiB: 0, availGiB: 0, usedPct: 0)
    }
    let blockSize = Double(st.f_frsize)
    let gib = Double(1024 * 1024 * 1024)
    let total = Double(st.f_blocks) * blockSize / gib
    let avail = Double(st.f_bavail) * blockSize / gib
    let used = (Double(st.f_blocks) - Double(st.f_bfree)) * blockSize / gib
    let pct = total > 0 ? (used / total) * 100.0 : 0.0
    return DiskInfo(totalGiB: total, availGiB: avail, usedPct: pct)
}

func sysctlInt(_ name: String) -> Int? {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
}

func appleScriptEscaped(_ text: String) -> String {
    text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
}

func sendNotification(title: String, message: String, sound: String = "Basso") {
    guard Config.notificationsEnabled else { return }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    proc.arguments = ["-e", "display notification \"\(appleScriptEscaped(message))\" with title \"\(appleScriptEscaped(title))\" sound name \"\(sound)\""]
    try? proc.run()
}

struct ProcInfo {
    let pid: Int32
    let ppid: Int32
    let rssKB: Int
    let command: String
    let tokens: [String]
}

struct StopGroup {
    let root: ProcInfo
    let members: [ProcInfo]
    let rssKB: Int
    let rootCwd: String
}

struct WatchSample {
    let level: Int
    let freePct: Int
    let diskGiB: Double
}

final class DevWatch {
    private let runnerNames: Set<String> = Set<String>([
        "vitest", "jest", "pytest", "py.test", "tsc", "tsgo", "oxlint", "knip", "dbt", "test-suite", "unittest"
    ]).union(Config.extraRunners)
    private let runnerSubcommands: [(String, String)] = Config.runnerSubcommands.compactMap {
        let parts = $0.split(separator: " ").map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
    private let wrapperNames: Set<String> = Set<String>([
        "pnpm", "npm", "npx", "yarn", "uv", "uvx", "make", "turbo", "env", "time", "nohup", "bun", "bunx"
    ]).union(Config.extraWrappers)
    private let launcherNames: Set<String> = Set<String>([
        "node", "python", "uv", "uvx", "npx", "pnpm", "npm", "yarn", "bun", "bunx", "tsx", "env", "make", "turbo",
        "time", "nohup", "dotenv", "pipx", "poetry", "hatch", "sh", "bash", "zsh", "dash"
    ]).union(Config.extraWrappers)
    private let shellNames: Set<String> = ["sh", "bash", "zsh", "dash", "fish"]
    private let excludedFlags: Set<String> = ["--lsp", "--stdio", "--language-server"]
    private let protectedNames: [String] = [
        "claude", "codex", "rex", "colima", "lima", "limactl", "docker", "containerd", "dockerd", "qemu", "vz",
        "postgres", "postmaster", "pg_", "mysqld", "mariadbd", "mongod", "redis", "valkey", "clickhouse",
        "chrome", "firefox", "safari", "zen", "brave", "arc", "slack", "vmnet"
    ]
    private let protectedPathPrefixes = ["/Applications/", "/System/", "/Library/", "/usr/libexec/", "/usr/sbin/", "/sbin/"]
    private let protectedPathParts = ["/claude/", "/colima/", "/lima/", "/.docker/", ".app/"]

    private var exeAtSnapshot: [Int32: String] = [:]
    private var streak = 0
    private var lastWarn: Date = .distantPast
    private var lastNote: Date = .distantPast
    private var exeCache: [Int32: String] = [:]
    private var cwdCache: [Int32: String] = [:]
    private let selfPid = ProcessInfo.processInfo.processIdentifier
    private let selfUid = getuid()

    func sample() -> WatchSample {
        WatchSample(
            level: sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1,
            freePct: sysctlInt("kern.memorystatus_level") ?? 100,
            diskGiB: currentDiskInfo().availGiB
        )
    }

    func reasons(_ s: WatchSample) -> [String] {
        var found: [String] = []
        if s.level >= Config.memCriticalLevel || s.freePct <= Config.memFreeCriticalPct {
            found.append("minne-kritisk")
        }
        if s.diskGiB < Config.diskStopGiB {
            found.append("disk-lav")
        }
        return found
    }

    func isWarning(_ s: WatchSample) -> Bool {
        s.freePct <= Config.memFreeWarnPct
    }

    func describe(_ s: WatchSample) -> String {
        String(format: "level=%d free=%d%% disk=%.1fGiB", s.level, s.freePct, s.diskGiB)
    }

    @discardableResult
    func cycle(skipDebounce: Bool = false) -> WatchSample {
        let s = sample()
        let found = reasons(s)
        if found.isEmpty {
            streak = 0
            if isWarning(s) && Date().timeIntervalSince(lastWarn) >= Config.warnCooldownSec {
                lastWarn = Date()
                log("VARSEL \(describe(s)) ingenting stoppet")
                sendNotification(
                    title: "Minnetrykk",
                    message: String(format: "Trykk %d, %d %% ledig minne. Ingenting stoppet.", s.level, s.freePct),
                    sound: "Funk"
                )
            }
            return s
        }
        streak += 1
        guard skipDebounce || streak >= Config.consecutiveSamples else { return s }
        return act(initial: s, reasons: found)
    }

    private func act(initial: WatchSample, reasons initialReasons: [String]) -> WatchSample {
        var current = initial
        var currentReasons = initialReasons
        var stopped = 0
        while true {
            exeCache.removeAll()
            cwdCache.removeAll()
            let groups = findGroups()
            guard let group = groups.first else {
                note("\(currentReasons.joined(separator: "+")) \(describe(current)) ingen utviklerprosesser å stoppe", title: "Kritisk ressursnivå")
                break
            }
            if Config.dryRun {
                for (index, candidate) in groups.enumerated() {
                    logGroup(candidate, action: index == 0 ? "DRYRUN-ville-stoppet-først" : "DRYRUN-kandidat", reasons: currentReasons, sample: current)
                }
                break
            }
            if FileManager.default.fileExists(atPath: Config.stopOffPath) {
                note("\(currentReasons.joined(separator: "+")) \(describe(current)) automatisk stopp er av, stoppet ingenting", title: "Kritisk ressursnivå")
                break
            }
            stop(group, reasons: currentReasons, sample: current)
            stopped += 1
            Thread.sleep(forTimeInterval: Config.settleSec)
            current = sample()
            currentReasons = reasons(current)
            if currentReasons.isEmpty || stopped >= Config.maxGroupsPerEpisode { break }
        }
        streak = 0
        return current
    }

    private func note(_ line: String, title: String) {
        guard Date().timeIntervalSince(lastNote) >= Config.warnCooldownSec else { return }
        lastNote = Date()
        log("MERKNAD \(line)")
        sendNotification(title: title, message: line)
    }

    private func stop(_ group: StopGroup, reasons: [String], sample: WatchSample) {
        logGroup(group, action: "SIGTERM", reasons: reasons, sample: sample)
        let names = group.members.map { (($0.tokens.first ?? "?") as NSString).lastPathComponent }
        let summary = Set(names).sorted().prefix(4).joined(separator: ", ")
        sendNotification(
            title: "Stoppet utviklerprosesser",
            message: String(
                format: "%@ (%d prosesser, %.1f GiB). Årsak: %@, minnetrykk %d, ledig %d %%, disk %.1f GiB.",
                summary, group.members.count, Double(group.rssKB) / 1048576.0, reasons.joined(separator: "+"), sample.level, sample.freePct, sample.diskGiB
            )
        )
        let ordered = group.members.reversed()
        for member in ordered { kill(member.pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(Config.sigkillDelaySec)
        while Date() < deadline && ordered.contains(where: { alive($0) }) {
            Thread.sleep(forTimeInterval: 0.5)
        }
        for member in ordered where alive(member) {
            logProcess(member, action: "SIGKILL", group: group, reasons: reasons, sample: sample)
            kill(member.pid, SIGKILL)
        }
    }

    private func alive(_ p: ProcInfo) -> Bool {
        kill(p.pid, 0) == 0 && readExePath(p.pid) == exeAtSnapshot[p.pid]
    }

    private func logGroup(_ group: StopGroup, action: String, reasons: [String], sample: WatchSample) {
        for member in group.members {
            logProcess(member, action: action, group: group, reasons: reasons, sample: sample)
        }
    }

    private func logProcess(_ p: ProcInfo, action: String, group: StopGroup, reasons: [String], sample: WatchSample) {
        log("\(action) reason=\(reasons.joined(separator: "+")) \(describe(sample)) group=\(group.root.pid) groupRss=\(group.rssKB / 1024)MiB pid=\(p.pid) ppid=\(p.ppid) rss=\(p.rssKB / 1024)MiB cwd=\(cwd(p.pid) ?? "?") cmd=\(p.command)")
    }

    func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        let url = URL(fileURLWithPath: Config.logPath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: false, encoding: .utf8)
        }
    }

    func snapshot() -> [ProcInfo] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axww", "-o", "pid=,ppid=,uid=,rss=,command="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        guard (try? proc.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        var result: [ProcInfo] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard parts.count == 5,
                  let pid = Int32(parts[0]), let ppid = Int32(parts[1]),
                  let uid = UInt32(parts[2]), let rss = Int(parts[3]),
                  uid == selfUid, pid != selfPid else { continue }
            let command = String(parts[4])
            result.append(ProcInfo(pid: pid, ppid: ppid, rssKB: rss, command: command, tokens: command.split(separator: " ").map(String.init)))
        }
        return result
    }

    private func readExePath(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : ""
    }

    func exePath(_ pid: Int32) -> String {
        if let cached = exeCache[pid] { return cached }
        let path = readExePath(pid)
        exeCache[pid] = path
        return path
    }

    func cwd(_ pid: Int32) -> String? {
        if let cached = cwdCache[pid] { return cached.isEmpty ? nil : cached }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        var path = ""
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size {
            path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
        }
        cwdCache[pid] = path
        return path.isEmpty ? nil : path
    }

    private func underWorkRoot(_ pid: Int32) -> Bool {
        guard let dir = cwd(pid) else { return false }
        return dir + "/" == Config.workRoot || dir.hasPrefix(Config.workRoot)
    }

    private func baseName(_ token: String) -> String {
        var name = (token as NSString).lastPathComponent.lowercased()
        for ext in [".js", ".mjs", ".cjs", ".ts", ".py", ".sh"] where name.hasSuffix(ext) {
            name = String(name.dropLast(ext.count))
            break
        }
        return name
    }

    private func programName(_ p: ProcInfo) -> String {
        var name = baseName(p.tokens.first ?? "")
        while name.hasPrefix("-") { name.removeFirst() }
        return name.hasPrefix("python") ? "python" : name
    }

    private func leadingNames(_ p: ProcInfo) -> [String] {
        var names = [programName(p)]
        for token in p.tokens.dropFirst() where !token.hasPrefix("-") {
            names.append(baseName(token))
            if names.count == 4 { break }
        }
        return names
    }

    private func hasShellCommandFlag(_ p: ProcInfo) -> Bool {
        for token in p.tokens.dropFirst() {
            guard token.hasPrefix("-") else { return false }
            if !token.hasPrefix("--") && token.contains("c") { return true }
        }
        return false
    }

    func isInteractiveShell(_ p: ProcInfo) -> Bool {
        shellNames.contains(programName(p)) && !hasShellCommandFlag(p) && leadingNames(p).count == 1
    }

    func isProtected(_ p: ProcInfo) -> Bool {
        let path = exePath(p.pid)
        if path.isEmpty { return true }
        if protectedPathPrefixes.contains(where: { path.hasPrefix($0) }) { return true }
        let lowerPath = path.lowercased()
        if protectedPathParts.contains(where: { lowerPath.contains($0) }) { return true }
        let exeBase = (lowerPath as NSString).lastPathComponent
        let leading = leadingNames(p).prefix(2)
        return protectedNames.contains(where: { name in
            exeBase.hasPrefix(name) || leading.contains(where: { $0.hasPrefix(name) })
        })
    }

    func isRunner(_ p: ProcInfo) -> Bool {
        let names = leadingNames(p)
        guard let program = names.first,
              launcherNames.contains(program) || runnerNames.contains(program) || runnerSubcommands.contains(where: { $0.0 == program })
        else { return false }
        if p.tokens.contains(where: { excludedFlags.contains($0) }) { return false }
        if names.contains(where: { runnerNames.contains($0) }) { return true }
        for index in 0..<max(p.tokens.count - 1, 0) {
            let pair = (baseName(p.tokens[index]), p.tokens[index + 1])
            if runnerSubcommands.contains(where: { $0 == pair }) { return true }
        }
        return false
    }

    func isWrapper(_ p: ProcInfo) -> Bool {
        let names = leadingNames(p)
        guard let program = names.first else { return false }
        if shellNames.contains(program) { return hasShellCommandFlag(p) }
        guard launcherNames.contains(program) || wrapperNames.contains(program) else { return false }
        return names.contains(where: { wrapperNames.contains($0) })
    }

    func classify(_ p: ProcInfo) -> String {
        if isProtected(p) { return "beskyttet" }
        if isInteractiveShell(p) { return "interaktivt-skall" }
        if !underWorkRoot(p.pid) { return "utenfor-arbeidsmappe" }
        if isRunner(p) { return "kandidat" }
        if isWrapper(p) { return "innpakning" }
        return "ingen"
    }

    private func killable(_ p: ProcInfo) -> Bool {
        !isProtected(p) && !isInteractiveShell(p) && underWorkRoot(p.pid)
    }

    func findGroups() -> [StopGroup] {
        let all = snapshot()
        var byPid: [Int32: ProcInfo] = [:]
        var children: [Int32: [ProcInfo]] = [:]
        for p in all {
            byPid[p.pid] = p
            children[p.ppid, default: []].append(p)
            exeAtSnapshot[p.pid] = exePath(p.pid)
        }
        var roots: [Int32: ProcInfo] = [:]
        for seed in all where killable(seed) && isRunner(seed) {
            var current = seed
            while let parent = byPid[current.ppid], killable(parent), isRunner(parent) || isWrapper(parent) {
                current = parent
            }
            roots[current.pid] = current
        }
        var groups: [StopGroup] = []
        var claimed: Set<Int32> = []
        for root in roots.values.sorted(by: { $0.pid < $1.pid }) {
            var members: [ProcInfo] = []
            var stack = [root]
            while let next = stack.popLast() {
                guard !claimed.contains(next.pid) else { continue }
                claimed.insert(next.pid)
                if killable(next) { members.append(next) }
                stack.append(contentsOf: children[next.pid] ?? [])
            }
            guard !members.isEmpty else { continue }
            groups.append(StopGroup(root: root, members: members, rssKB: members.reduce(0) { $0 + $1.rssKB }, rootCwd: cwd(root.pid) ?? "?"))
        }
        return groups.sorted { $0.rssKB > $1.rssKB }
    }

    func explain() {
        for p in snapshot().sorted(by: { $0.pid < $1.pid }) {
            print("\(p.pid)\t\(classify(p))\t\(cwd(p.pid) ?? "?")\t\(p.command.prefix(120))")
        }
    }
}


struct JanitorStatus: Decodable {
    let timestamp: String?
    let mode: String?
    let freed_gib: Double?
}

struct BreakdownItem: Decodable {
    let label: String
    let gib: Double
    let approx: Bool?
}

struct StatusPayload: Decodable {
    let breakdown: [BreakdownItem]
    let last_run: JanitorStatus?
}

final class DiskGuardApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var timer: Timer?

    private let autoCleanThresholdGiB: Double = Config.autoCleanThresholdGiB
    private let notifyThresholdGiB: Double = Config.notifyThresholdGiB
    private let autoCleanCooldownSec: TimeInterval = Config.autoCleanCooldownSec
    private let notifyCooldownSec: TimeInterval = Config.notifyCooldownSec
    private let devWatch = DevWatch()
    private let watchQueue = DispatchQueue(label: "disk-guard.watch", qos: .utility)
    private var watchTimer: Timer?
    private var watchBusy = false
    private var lastWatchSample: WatchSample?

    private var lastAutoClean: Date = .distantPast
    private var lastNotify: Date = .distantPast
    private var isCleaning: Bool = false
    private var lastPayload: StatusPayload?

    // Sparkle reads SUFeedURL and SUPublicEDKey from Info.plist and checks in the background.
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    private let lastDailyKey = "lastDailyClean"

    private var janitorPath: String {
        Bundle.main.path(forResource: "disk-janitor", ofType: nil) ?? ""
    }

    private var logPath: String { Config.janitorLogPath }

    private func makeJanitorProcess(_ arguments: [String]) -> Process {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [janitorPath] + arguments
        var env = ProcessInfo.processInfo.environment
        env["DG_SUPPORT_DIR"] = Config.supportDir
        env["DG_LOG_DIR"] = Config.logDir
        proc.environment = env
        return proc
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bundleId = Bundle.main.bundleIdentifier ?? ""
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !bundleId.isEmpty && !others.isEmpty {
            NSApp.terminate(nil)
            return
        }
        try? FileManager.default.createDirectory(atPath: Config.supportDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: Config.logDir, withIntermediateDirectories: true)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        statusItem.menu = menu

        refresh(triggerWatchdog: false)
        fetchBreakdownAsync()
        // Catch up on the daily cleanup (and low disk) shortly after login, without slowing startup.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            self?.refresh(triggerWatchdog: true)
        }

        timer = Timer.scheduledTimer(withTimeInterval: Config.janitorIntervalSec, repeats: true) { [weak self] _ in
            self?.refresh(triggerWatchdog: true)
        }
        timer?.tolerance = 30

        watchTimer = Timer.scheduledTimer(withTimeInterval: Config.watchIntervalSec, repeats: true) { [weak self] _ in
            self?.runWatchCycle()
        }
        watchTimer?.tolerance = 2
        runWatchCycle()

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    private func runWatchCycle() {
        guard !watchBusy else { return }
        watchBusy = true
        watchQueue.async { [weak self] in
            guard let self else { return }
            let result = self.devWatch.cycle()
            DispatchQueue.main.async {
                self.lastWatchSample = result
                self.watchBusy = false
            }
        }
    }

    @objc private func handleWake() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.refresh(triggerWatchdog: true)
        }
    }

    private func readDiskInfo() -> DiskInfo {
        currentDiskInfo()
    }

    private func updateButton(info: DiskInfo) {
        guard let button = statusItem.button else { return }
        let label = isCleaning ? " Rydder…" : String(format: " %.1fG", info.availGiB)

        let symbolName: String
        let tintColor: NSColor?
        if isCleaning {
            symbolName = "arrow.triangle.2.circlepath"
            tintColor = nil
        } else if info.availGiB < notifyThresholdGiB {
            symbolName = "exclamationmark.triangle.fill"
            tintColor = .systemRed
        } else if info.availGiB < autoCleanThresholdGiB {
            symbolName = "internaldrive.fill"
            tintColor = .systemOrange
        } else {
            symbolName = "internaldrive"
            tintColor = nil
        }

        if let baseImg = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Diskplass") {
            let config: NSImage.SymbolConfiguration
            if let tint = tintColor {
                config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
                let img = baseImg.withSymbolConfiguration(config)
                img?.isTemplate = false
                button.image = img
            } else {
                config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
                let img = baseImg.withSymbolConfiguration(config)
                img?.isTemplate = true
                button.image = img
            }
        }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: info.availGiB < autoCleanThresholdGiB ? .semibold : .regular)
        var attrs: [NSAttributedString.Key: Any] = [.font: font]
        if let tint = tintColor {
            attrs[.foregroundColor] = tint
        }
        button.attributedTitle = NSAttributedString(string: label, attributes: attrs)
        button.imagePosition = .imageLeading
    }

    private func refresh(triggerWatchdog: Bool) {
        let info = readDiskInfo()
        updateButton(info: info)

        guard triggerWatchdog, !isCleaning else { return }

        let now = Date()
        let lastDaily = UserDefaults.standard.object(forKey: lastDailyKey) as? Date ?? .distantPast
        if now.timeIntervalSince(lastDaily) >= Config.dailyCleanIntervalSec {
            UserDefaults.standard.set(now, forKey: lastDailyKey)
            runJanitor(mode: "daily")
        } else if info.availGiB < autoCleanThresholdGiB && now.timeIntervalSince(lastAutoClean) >= autoCleanCooldownSec {
            lastAutoClean = now
            runJanitor(mode: "threshold")
        } else if info.availGiB < notifyThresholdGiB && now.timeIntervalSince(lastNotify) >= notifyCooldownSec {
            lastNotify = now
            sendLowDiskNotification(availGiB: info.availGiB)
        }
    }

    private func runJanitor(mode: String) {
        guard !isCleaning else { return }
        isCleaning = true
        updateButton(info: readDiskInfo())

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let proc = self.makeJanitorProcess(["--mode", mode])
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()

            DispatchQueue.main.async {
                self.isCleaning = false
                let after = self.readDiskInfo()
                self.updateButton(info: after)
                self.fetchBreakdownAsync()

                if mode == "threshold" && after.availGiB < self.notifyThresholdGiB {
                    let now = Date()
                    if now.timeIntervalSince(self.lastNotify) >= self.notifyCooldownSec {
                        self.lastNotify = now
                        self.sendLowDiskNotification(availGiB: after.availGiB)
                    }
                }
            }
        }
    }

    private func fetchBreakdownAsync() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let proc = self.makeJanitorProcess(["--status-only"])
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                if let decoded = try? JSONDecoder().decode(StatusPayload.self, from: data) {
                    DispatchQueue.main.async {
                        self.lastPayload = decoded
                    }
                }
            } catch {}
        }
    }

    private func sendLowDiskNotification(availGiB: Double) {
        let msg = String(format: "Bare %.1f GiB ledig etter auto-rydding. Klikk DiskGuard i menylinjen for oversikt.", availGiB)
        sendNotification(title: "Lav diskplass", message: msg)
    }

    func menuWillOpen(_ menu: NSMenu) {
        let info = readDiskInfo()
        updateButton(info: info)
        rebuildMenu(info: info)
        fetchBreakdownAsync()
    }

    private func rebuildMenu(info: DiskInfo) {
        menu.removeAllItems()

        let header = NSMenuItem(
            title: String(format: "Ledig: %.1f GiB av %.0f GiB (%.0f %% brukt)", info.availGiB, info.totalGiB, info.usedPct),
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)

        let thresholds = NSMenuItem(
            title: String(format: "Auto-rydd < %.0f GiB · Varsel < %.0f GiB", autoCleanThresholdGiB, notifyThresholdGiB),
            action: nil,
            keyEquivalent: ""
        )
        thresholds.isEnabled = false
        menu.addItem(thresholds)

        let memoryLine = lastWatchSample.map {
            String(format: "Minne: trykk %d · %d %% ledig", $0.level, $0.freePct)
        } ?? "Minne: måler…"
        let memory = NSMenuItem(title: memoryLine, action: nil, keyEquivalent: "")
        memory.isEnabled = false
        menu.addItem(memory)

        let stopLimits = NSMenuItem(
            title: String(
                format: "Stopp dev-prosesser: trykk ≥ %d · ledig ≤ %d %% · disk < %.0f GiB",
                Config.memCriticalLevel, Config.memFreeCriticalPct, Config.diskStopGiB
            ),
            action: nil,
            keyEquivalent: ""
        )
        stopLimits.isEnabled = false
        menu.addItem(stopLimits)

        if let payload = lastPayload {
            if !payload.breakdown.isEmpty {
                menu.addItem(.separator())
                let title = NSMenuItem(title: "Største poster:", action: nil, keyEquivalent: "")
                title.isEnabled = false
                menu.addItem(title)
                for item in payload.breakdown {
                    let prefix = (item.approx == true) ? "~" : ""
                    let row = NSMenuItem(
                        title: String(format: "  %@: %@%.1f GiB", item.label, prefix, item.gib),
                        action: nil,
                        keyEquivalent: ""
                    )
                    row.isEnabled = false
                    menu.addItem(row)
                }
            }
            if let last = payload.last_run, let ts = last.timestamp {
                menu.addItem(.separator())
                let freed = last.freed_gib ?? 0
                let sign = freed >= 0 ? "+" : ""
                let row = NSMenuItem(
                    title: String(format: "Siste rydding: %@ (%@%.2f GiB)", ts, sign, freed),
                    action: nil,
                    keyEquivalent: ""
                )
                row.isEnabled = false
                menu.addItem(row)
            }
        }

        menu.addItem(.separator())

        let cleanItem = NSMenuItem(
            title: isCleaning ? "Rydder nå…" : "Rydd nå (trygg)",
            action: isCleaning ? nil : #selector(onManualClean),
            keyEquivalent: "r"
        )
        cleanItem.target = self
        menu.addItem(cleanItem)

        let refreshItem = NSMenuItem(title: "Oppdater måling", action: #selector(onRefresh), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let stopOff = FileManager.default.fileExists(atPath: Config.stopOffPath)
        let stopItem = NSMenuItem(
            title: stopOff ? "Automatisk stopp: AV (slå på)" : "Automatisk stopp: på (slå av)",
            action: #selector(onToggleStop),
            keyEquivalent: ""
        )
        stopItem.target = self
        menu.addItem(stopItem)

        let watchLogItem = NSMenuItem(title: "Åpne vaktlogg", action: #selector(onOpenWatchLog), keyEquivalent: "")
        watchLogItem.target = self
        menu.addItem(watchLogItem)

        let logItem = NSMenuItem(title: "Åpne logg", action: #selector(onOpenLog), keyEquivalent: "l")
        logItem.target = self
        menu.addItem(logItem)

        menu.addItem(.separator())

        let updateItem = NSMenuItem(title: "Se etter oppdateringer …", action: #selector(onCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        updateItem.isEnabled = updater.updater.canCheckForUpdates
        menu.addItem(updateItem)

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let versionItem = NSMenuItem(title: "DiskGuard \(version)", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)

        let quitItem = NSMenuItem(title: "Avslutt DiskGuard", action: #selector(onQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func onManualClean() {
        runJanitor(mode: "manual")
    }

    @objc private func onRefresh() {
        refresh(triggerWatchdog: false)
        fetchBreakdownAsync()
    }

    @objc private func onOpenLog() {
        if !FileManager.default.fileExists(atPath: logPath) {
            FileManager.default.createFile(atPath: logPath, contents: nil)
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
    }

    @objc private func onToggleStop() {
        if FileManager.default.fileExists(atPath: Config.stopOffPath) {
            try? FileManager.default.removeItem(atPath: Config.stopOffPath)
        } else {
            FileManager.default.createFile(atPath: Config.stopOffPath, contents: nil)
        }
    }

    @objc private func onOpenWatchLog() {
        if !FileManager.default.fileExists(atPath: Config.logPath) {
            FileManager.default.createFile(atPath: Config.logPath, contents: nil)
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: Config.logPath))
    }

    @objc private func onCheckForUpdates() {
        updater.checkForUpdates(nil)
    }

    @objc private func onQuit() {
        NSApplication.shared.terminate(nil)
    }
}

if CommandLine.arguments.contains("--explain") {
    DevWatch().explain()
    exit(0)
}

if CommandLine.arguments.contains("--check-once") {
    let watch = DevWatch()
    let result = watch.cycle(skipDebounce: true)
    print("sample: \(watch.describe(result)) reasons: \(watch.reasons(result))")
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = DiskGuardApp()
app.delegate = delegate
app.run()
