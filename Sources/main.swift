import AppKit
import IOKit
import IOKit.hidsystem
import ServiceManagement

let version = "1.0.0"

// MARK: - Config

enum When: String, Codable { case running, focused }

struct Rule: Codable {
    var name: String
    var enabled: Bool?
    /// "running" (default): active while the app is open. "focused": only while it is in front.
    var when: When?
    /// Matches the Minecraft game itself, whichever launcher started it.
    var minecraft: Bool?
    /// App names or bundle identifiers.
    var apps: [String]?
    /// Matches any process whose command line contains all of these.
    var command: [String]?
    /// What the "Use F1, F2, etc. keys as standard function keys" toggle should be. Default true.
    var standardFunctionKeys: Bool?
}

struct Config: Codable {
    /// The toggle's state when no rule is active.
    var standardFunctionKeys: Bool
    /// Default true. Set to false to run without a menu bar icon.
    var showMenuBarIcon: Bool?
    /// Earlier rules win if several are active.
    var rules: [Rule]

    static let initial = Config(
        standardFunctionKeys: false,
        rules: [Rule(name: "Minecraft", enabled: true, when: .running, minecraft: true)])

    static let url = ProcessInfo.processInfo.environment["FNSWITCH_CONFIG"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/fnswitch/config.json")

    static func load() throws -> Config {
        if !FileManager.default.fileExists(atPath: url.path) { try initial.save() }
        return try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
    }

    func save() throws {
        try FileManager.default.createDirectory(
            at: Config.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: Config.url, options: .atomic)
    }
}

// MARK: - The toggle

enum FunctionKeys {
    static func set(_ standard: Bool) -> Bool {
        var succeeded = false
        // The saved preference, which System Settings shows.
        let key = "com.apple.keyboard.fnState" as CFString
        CFPreferencesSetValue(
            key, standard as CFBoolean, kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

        // The live keyboard driver.
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        if service != 0 {
            var connection: io_connect_t = 0
            if IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection) == KERN_SUCCESS {
                let result = IOHIDSetCFTypeParameter(
                    connection, "HIDFKeyMode" as CFString, (standard ? 1 : 0) as CFNumber)
                succeeded = result == KERN_SUCCESS
                if !succeeded { NSLog("FnSwitch: setting HIDFKeyMode failed (\(result))") }
                IOServiceClose(connection)
            }
            IOObjectRelease(service)
        }

        // Make the rest of the system reread the preference.
        let activate = Process()
        activate.executableURL = URL(fileURLWithPath:
            "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        activate.arguments = ["-u"]
        do { try activate.run() } catch { NSLog("FnSwitch: activateSettings failed: \(error)") }
        return succeeded
    }
}

// MARK: - Processes

final class Proc {
    let pid: pid_t
    let executable: String

    init?(pid: pid_t) {
        var path = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return nil }
        self.pid = pid
        executable = (String(decoding: path.prefix(Int(length)), as: UTF8.self) as NSString)
            .lastPathComponent.lowercased()
    }

    /// Lowercased. Game command lines hold login tokens, so this is never logged.
    lazy var command: String = {
        // KERN_PROCARGS2: argc, executable path, padding, then argv and the environment.
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return "" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return "" }
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        return buffer[4..<size].split(separator: 0, omittingEmptySubsequences: true)
            .dropFirst().prefix(argc)
            .map { String(decoding: $0, as: UTF8.self) }
            .joined(separator: " ").lowercased()
    }()

    var isMinecraft: Bool {
        guard executable == "java" || executable == "javaw" else { return false }
        let entryPoints = [
            "com.modrinth.theseus.minecraftlaunch", "org.prismlauncher.entrypoint",
            "org.multimc.entrypoint", "net.minecraft.client.main.main",
            "net.minecraft.launchwrapper.launch", "knotclient", "--assetindex",
        ]
        if entryPoints.contains(where: command.contains) { return true }
        // Other launchers: the game client loads LWJGL, a server does not.
        return command.contains("lwjgl") && (command.contains("minecraft") || command.contains("mojang"))
    }

    static func all() -> [Proc] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(max(0, Int(count))).compactMap(Proc.init(pid:))
    }
}

// MARK: - Matching

func isActive(_ rule: Rule, processes: [Proc]) -> Bool {
    guard rule.enabled ?? true else { return false }
    var pids = Set<pid_t>()

    if let apps = rule.apps?.map({ $0.lowercased() }), !apps.isEmpty {
        for app in NSWorkspace.shared.runningApplications {
            let names = [app.bundleIdentifier, app.localizedName].compactMap { $0?.lowercased() }
            if names.contains(where: apps.contains) { pids.insert(app.processIdentifier) }
        }
    }
    let command = rule.command?.map { $0.lowercased() } ?? []
    for process in processes {
        if (rule.minecraft ?? false) && process.isMinecraft
            || !command.isEmpty && command.allSatisfy(process.command.contains) {
            pids.insert(process.pid)
        }
    }

    if rule.when == .focused {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        return pids.contains(front.processIdentifier)
    }
    return !pids.isEmpty
}

func activeRule(in config: Config) -> Rule? {
    let needsProcesses = config.rules.contains { $0.minecraft == true || $0.command != nil }
    let processes = needsProcesses ? Proc.all() : []
    return config.rules.first { isActive($0, processes: processes) }
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var config = Config.initial
    private var configError: String?
    private var hasLoaded = false
    private var failed = false
    private var active: Rule?
    private var applied: Bool?
    private var paused = false
    private var signals: [DispatchSourceSignal] = []
    /// Homebrew installs start at login through `brew services` instead.
    private let fromHomebrew = Bundle.main.bundlePath.contains("/Cellar/")
        || Bundle.main.bundlePath.contains("/opt/fn-switch/")

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        // Restore the normal state when killed or logging out, too.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(update), name: name, object: nil)
        }
        // Sleep or switching users can reset the keyboard, so apply again afterwards.
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(reapply), name: name, object: nil)
        }
        // Java started by a launcher doesn't always send notifications, so poll as well.
        let timer = Timer(timeInterval: 2, target: self, selector: #selector(update), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        update()
    }

    func applicationWillTerminate(_ notification: Notification) {
        apply(config.standardFunctionKeys)
    }

    @objc private func reapply() {
        applied = nil
        update()
    }

    @objc private func update() {
        do {
            config = try Config.load()
            configError = nil
            hasLoaded = true
        } catch {
            configError = "Rules file has an error. Using \(hasLoaded ? "the last working" : "the default") rules."
        }
        active = paused ? nil : activeRule(in: config)
        apply(active.map { $0.standardFunctionKeys ?? true } ?? config.standardFunctionKeys)

        let symbol = configError != nil || failed ? "exclamationmark.triangle"
            : active != nil ? "keyboard.fill" : "keyboard"
        item.isVisible = config.showMenuBarIcon ?? true
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "FnSwitch")
    }

    /// Only acts on changes, so flipping the toggle by hand sticks until a rule starts or stops.
    private func apply(_ standard: Bool) {
        guard standard != applied else {
            failed = false
            return
        }
        // Left unapplied on failure, so the next poll tries again.
        failed = !FunctionKeys.set(standard)
        guard !failed else { return }
        applied = standard
        NSLog("FnSwitch: standard function keys \(standard ? "on" : "off") (\(active?.name ?? "no rule active"))")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let on = CFPreferencesCopyAppValue(
            "com.apple.keyboard.fnState" as CFString, kCFPreferencesAnyApplication) as? Bool ?? false
        var status = "Standard function keys \(on ? "on" : "off")"
        if failed {
            status = "Couldn't change function keys. Retrying…"
        } else if paused {
            status = "Paused. " + status
        } else if let active, on == (active.standardFunctionKeys ?? true) {
            status += " for \(short(active.name))"
        }
        menu.addItem(withTitle: status, action: nil, keyEquivalent: "")
        if let configError { menu.addItem(withTitle: configError, action: nil, keyEquivalent: "") }
        menu.addItem(.separator())

        for (index, rule) in config.rules.enumerated() {
            let entry = add(to: menu, short(rule.name), #selector(toggleRule(_:)))
            entry.tag = index
            entry.state = (rule.enabled ?? true) ? .on : .off
        }
        if config.rules.isEmpty { menu.addItem(withTitle: "No rules yet", action: nil, keyEquivalent: "") }
        menu.addItem(.separator())
        add(to: menu, paused ? "Resume Rules" : "Pause Rules", #selector(togglePause))

        let apps = NSMenu()
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        for app in running {
            let id = app.bundleIdentifier!
            let name = app.localizedName ?? id
            if config.rules.contains(where: { $0.apps == [id] }) {
                apps.addItem(withTitle: "\(short(name)) (added)", action: nil, keyEquivalent: "")
            } else {
                let entry = add(to: apps, short(name), #selector(addRule(_:)))
                entry.representedObject = [id, name]
            }
        }
        let addItem = menu.addItem(withTitle: "Add Rule for App", action: nil, keyEquivalent: "")
        addItem.submenu = apps

        add(to: menu, "Edit Rules File", #selector(editConfig))
        if !fromHomebrew {
            add(to: menu, "Start at Login", #selector(toggleLogin)).state =
                SMAppService.mainApp.status == .enabled ? .on : .off
        }
        add(to: menu, "Hide Menu Bar Icon…", #selector(hideIcon))
        menu.addItem(.separator())
        add(to: menu, "Quit FnSwitch", #selector(quit))
    }

    private func short(_ name: String) -> String {
        name.count > 40 ? name.prefix(39) + "…" : name
    }

    @discardableResult
    private func add(to menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        entry.target = self
        return entry
    }

    @objc private func togglePause() {
        paused.toggle()
        update()
    }

    @objc private func toggleRule(_ sender: NSMenuItem) {
        guard var latest = try? Config.load(), latest.rules.indices.contains(sender.tag) else { return }
        latest.rules[sender.tag].enabled = !(latest.rules[sender.tag].enabled ?? true)
        save(latest)
    }

    private func save(_ changed: Config) {
        do { try changed.save() } catch {
            NSLog("FnSwitch: saving config failed: \(error)")
            warn("Couldn't save your change", "The rules file is as it was. Check that you can edit \(Config.url.path).")
        }
        update()
    }

    @objc private func addRule(_ sender: NSMenuItem) {
        // Never overwrite a config that doesn't parse.
        guard let app = sender.representedObject as? [String], var latest = try? Config.load() else { return }
        let id = app[0]
        guard !latest.rules.contains(where: { $0.apps == [id] }) else { return }
        latest.rules.append(Rule(name: app[1], enabled: true, when: .running, apps: [id]))
        save(latest)
    }

    @objc private func editConfig() {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-t", Config.url.path]
        do { try open.run() } catch { NSLog("FnSwitch: opening config failed: \(error)") }
    }

    @objc private func toggleLogin() {
        let wasOn = SMAppService.mainApp.status == .enabled
        do {
            if wasOn {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("FnSwitch: changing Start at Login failed: \(error)")
            warn("Couldn't turn \(wasOn ? "off" : "on") Start at Login",
                 "You can change it in System Settings under Login Items.")
        }
    }

    private func warn(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func hideIcon() {
        guard var latest = try? Config.load() else { return }
        let alert = NSAlert()
        alert.messageText = "Hide the menu bar icon?"
        let command = fromHomebrew ? "fnswitch" : "\"\(Bundle.main.executablePath ?? "fnswitch")\""
        alert.informativeText = "Your rules keep working. To show the icon again, run this in Terminal:\n\n\(command) --show-icon"
        alert.addButton(withTitle: "Hide Icon")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        latest.showMenuBarIcon = false
        save(latest)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

// MARK: - Entry point

/// Held until exit, so only one copy changes the toggle.
func lockSingleInstance() -> Bool {
    let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/fnswitch")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = open(directory.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    return file >= 0 && flock(file, LOCK_EX | LOCK_NB) == 0
}

switch CommandLine.arguments.dropFirst().first {
case "--hide-icon", "--show-icon":
    // The running app picks this up within a couple of seconds.
    do {
        var config = try Config.load()
        config.showMenuBarIcon = CommandLine.arguments[1] == "--show-icon"
        try config.save()
        print("Menu bar icon \(config.showMenuBarIcon == true ? "shown" : "hidden")")
    } catch {
        print("Couldn't read \(Config.url.path). Nothing was changed. Fix the file and try again.\n\(error)")
        exit(1)
    }
case "--version":
    print("fnswitch \(version)")
case "--check":
    // Reports which rule would be active, without changing anything.
    do {
        let rule = activeRule(in: try Config.load())
        print(rule.map { "active: \($0.name)" } ?? "no rule active")
    } catch {
        print("Couldn't read \(Config.url.path). Nothing was changed. Fix the file and try again.\n\(error)")
        exit(1)
    }
case "--login":
    do {
        try SMAppService.mainApp.register()
        print("Start at Login enabled")
    } catch {
        print("Couldn't turn on Start at Login.\n\(error)")
        exit(1)
    }
case "--no-login":
    do {
        try SMAppService.mainApp.unregister()
        print("Start at Login disabled")
    } catch {
        print("Couldn't turn off Start at Login.\n\(error)")
        exit(1)
    }
case .some(let argument):
    print("unknown option \(argument)\nusage: fnswitch [--check | --hide-icon | --show-icon | --login | --no-login | --version]")
    exit(2)
case nil:
    // Exit cleanly, so `brew services` doesn't keep restarting a second copy.
    guard lockSingleInstance() else {
        print("FnSwitch is already running")
        exit(0)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
