import Foundation

/// What Xcode leaves on the Mac: simulators, their runtimes, and the folders it fills over time.
/// Everything is read with `simctl` and `du`; nothing is changed unless one of the actions is called.

public struct XcodeInstall: Sendable, Hashable, Codable {
    /// `/Applications/Xcode.app`; nil with only the Command Line Tools.
    public let appPath: String?
    public let version: String?
    public let developerDir: String

    public init(appPath: String?, version: String?, developerDir: String) {
        self.appPath = appPath; self.version = version; self.developerDir = developerDir
    }
}

/// One simulator device, as `simctl list devices` lists it.
public struct Simulator: Sendable, Hashable, Codable, Identifiable {
    public var id: String { udid }
    public let udid: String
    public let name: String
    public let runtimeIdentifier: String
    public let state: String
    public let isAvailable: Bool
    public let dataPath: String
    public let dataPathSize: UInt64
    public let lastUsedAt: Date?

    public var isBooted: Bool { state == "Booted" }
    /// "iOS 26.1", from `com.apple.CoreSimulator.SimRuntime.iOS-26-1`.
    public var runtimeName: String { XcodeProbe.runtimeName(runtimeIdentifier) }

    public init(udid: String, name: String, runtimeIdentifier: String, state: String, isAvailable: Bool, dataPath: String, dataPathSize: UInt64, lastUsedAt: Date?) {
        self.udid = udid; self.name = name; self.runtimeIdentifier = runtimeIdentifier; self.state = state
        self.isAvailable = isAvailable; self.dataPath = dataPath; self.dataPathSize = dataPathSize; self.lastUsedAt = lastUsedAt
    }
}

/// A simulator runtime (the iOS, watchOS… disk image): several GB each, downloaded again when deleted.
public struct SimRuntime: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let runtimeIdentifier: String
    public let platform: String
    public let version: String
    public let build: String
    public let sizeBytes: UInt64
    public let deletable: Bool
    public let state: String
    public let lastUsedAt: Date?

    public var name: String { "\(platform) \(version)" }

    public init(id: String, runtimeIdentifier: String, platform: String, version: String, build: String, sizeBytes: UInt64, deletable: Bool, state: String, lastUsedAt: Date?) {
        self.id = id; self.runtimeIdentifier = runtimeIdentifier; self.platform = platform; self.version = version; self.build = build
        self.sizeBytes = sizeBytes; self.deletable = deletable; self.state = state; self.lastUsedAt = lastUsedAt
    }
}

/// One entry inside a folder (a DerivedData project, a DeviceSupport version, an Archives day).
public struct XcodeFolderItem: Sendable, Hashable, Codable, Identifiable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let sizeBytes: UInt64
    public let modified: Date?

    public init(path: String, name: String, sizeBytes: UInt64, modified: Date?) {
        self.path = path; self.name = name; self.sizeBytes = sizeBytes; self.modified = modified
    }
}

public enum XcodeFolderKind: String, Sendable, Codable {
    /// Generated again by the next build or download: safe to delete whole.
    case cache
    /// Symbols of the physical devices you connected: Xcode downloads them again when the device is plugged in.
    case deviceSupport
    /// Archives, products: work that does not come back.
    case artifacts
}

/// A folder Xcode fills: where it is, how big, and what deleting it means.
public struct XcodeFolder: Sendable, Hashable, Codable, Identifiable {
    public var id: String { path }
    public let path: String
    public let label: String
    public let kind: XcodeFolderKind
    public let note: String
    public let regenerate: String
    public var sizeBytes: UInt64
    /// The biggest entries inside, when it helps to delete only some.
    public var items: [XcodeFolderItem]

    public var safe: Bool { kind != .artifacts }

    public init(path: String, label: String, kind: XcodeFolderKind, note: String, regenerate: String, sizeBytes: UInt64 = 0, items: [XcodeFolderItem] = []) {
        self.path = path; self.label = label; self.kind = kind; self.note = note; self.regenerate = regenerate
        self.sizeBytes = sizeBytes; self.items = items
    }
}

public struct XcodeReport: Sendable, Codable {
    public var date: Date
    public var install: XcodeInstall
    public var simulators: [Simulator]
    public var runtimes: [SimRuntime]
    public var folders: [XcodeFolder]

    public init(date: Date, install: XcodeInstall, simulators: [Simulator], runtimes: [SimRuntime], folders: [XcodeFolder]) {
        self.date = date; self.install = install; self.simulators = simulators; self.runtimes = runtimes; self.folders = folders
    }

    public var simulatorBytes: UInt64 { simulators.reduce(0) { $0 + $1.dataPathSize } }
    public var runtimeBytes: UInt64 { runtimes.reduce(0) { $0 + $1.sizeBytes } }
    public var folderBytes: UInt64 { folders.reduce(0) { $0 + $1.sizeBytes } }
    public var totalBytes: UInt64 { simulatorBytes + runtimeBytes + folderBytes }

    /// Runtimes no simulator is built on: the first thing to delete, and nothing is lost.
    public var orphanRuntimes: [SimRuntime] {
        let used = Set(simulators.map(\.runtimeIdentifier))
        return runtimes.filter { $0.deletable && !used.contains($0.runtimeIdentifier) }
    }

    public func simulators(on runtime: SimRuntime) -> [Simulator] {
        simulators.filter { $0.runtimeIdentifier == runtime.runtimeIdentifier }
    }
}

public enum XcodeProbe {
    /// Simulators not booted or used in this long are listed as idle in the checkup.
    public static let idleAfter: TimeInterval = 60 * 86400

    // MARK: - Detection

    /// nil without the full Xcode: the Command Line Tools alone have no simulators and no Xcode folders to manage.
    public static func detect(env: [String: String]) async -> XcodeInstall? {
        let select = await Shell.run("/usr/bin/xcode-select", ["-p"], env: env, timeout: 5)
        let developerDir = select.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard select.ok, !developerDir.isEmpty else { return nil }
        var appPath: String?
        if let range = developerDir.range(of: ".app/") {
            appPath = String(developerDir[..<range.lowerBound]) + ".app"
        } else if FileManager.default.fileExists(atPath: "/Applications/Xcode.app") {
            appPath = "/Applications/Xcode.app"
        }
        let version = appPath.flatMap { app -> String? in
            let plist = NSDictionary(contentsOfFile: app + "/Contents/version.plist")
            return plist?["CFBundleShortVersionString"] as? String
        }
        guard appPath != nil else { return nil }
        return XcodeInstall(appPath: appPath, version: version, developerDir: developerDir)
    }

    public static var hasXcodeData: Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/Developer/Xcode")
    }

    // MARK: - Simulators

    public static func simulators(env: [String: String]) async -> [Simulator]? {
        let r = await Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"], env: env, timeout: 30)
        guard r.ok else { return nil }
        return parseDevices(r.stdout)
    }

    public static func parseDevices(_ json: String) -> [Simulator]? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let devices = obj["devices"] as? [String: [[String: Any]]] else { return nil }
        var list: [Simulator] = []
        for (runtime, entries) in devices {
            for d in entries {
                guard let udid = d["udid"] as? String, let name = d["name"] as? String else { continue }
                list.append(Simulator(udid: udid, name: name, runtimeIdentifier: runtime,
                                      state: d["state"] as? String ?? "Shutdown",
                                      isAvailable: d["isAvailable"] as? Bool ?? false,
                                      dataPath: d["dataPath"] as? String ?? "",
                                      dataPathSize: (d["dataPathSize"] as? NSNumber)?.uint64Value ?? 0,
                                      lastUsedAt: (d["lastUsedAt"] as? String).flatMap(date)))
            }
        }
        return list.sorted { ($0.isBooted ? 0 : 1, $1.dataPathSize, $0.name) < ($1.isBooted ? 0 : 1, $0.dataPathSize, $1.name) }
    }

    public static func runtimes(env: [String: String]) async -> [SimRuntime]? {
        let r = await Shell.run("/usr/bin/xcrun", ["simctl", "runtime", "list", "-j"], env: env, timeout: 30)
        guard r.ok else { return nil }
        return parseRuntimes(r.stdout)
    }

    public static func parseRuntimes(_ json: String) -> [SimRuntime]? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]] else { return nil }
        var list: [SimRuntime] = []
        for (id, r) in obj {
            guard let identifier = r["runtimeIdentifier"] as? String else { continue }
            let platform = (r["platformIdentifier"] as? String ?? "").replacingOccurrences(of: "com.apple.platform.", with: "")
            list.append(SimRuntime(id: id, runtimeIdentifier: identifier,
                                   platform: platformName(platform, fallback: identifier),
                                   version: r["version"] as? String ?? "",
                                   build: r["build"] as? String ?? "",
                                   sizeBytes: (r["sizeBytes"] as? NSNumber)?.uint64Value ?? 0,
                                   deletable: r["deletable"] as? Bool ?? false,
                                   state: r["state"] as? String ?? "",
                                   lastUsedAt: (r["lastUsedAt"] as? String).flatMap(date)))
        }
        return list.sorted { ($0.platform, $0.version) < ($1.platform, $1.version) }
    }

    /// "iOS 26.1" from the runtime identifier.
    public static func runtimeName(_ identifier: String) -> String {
        let tail = identifier.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
        let parts = tail.split(separator: "-", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return tail }
        return parts[0] + " " + parts[1].replacingOccurrences(of: "-", with: ".")
    }

    static func platformName(_ platform: String, fallback identifier: String) -> String {
        switch platform {
        case "iphonesimulator": return "iOS"
        case "watchsimulator": return "watchOS"
        case "appletvsimulator": return "tvOS"
        case "xrsimulator": return "visionOS"
        default:
            let name = runtimeName(identifier)
            return name.split(separator: " ").first.map(String.init) ?? platform
        }
    }

    static func date(_ text: String) -> Date? {
        let iso = ISO8601DateFormatter()
        return iso.date(from: text)
    }

    // MARK: - Folders

    public static var folderDefinitions: [XcodeFolder] {
        let h = NSHomeDirectory()
        let x = "\(h)/Library/Developer/Xcode"
        return [
            XcodeFolder(path: "\(x)/DerivedData", label: "DerivedData", kind: .cache, note: "Builds intermedios e índices de cada proyecto", regenerate: "El próximo build lo vuelve a generar"),
            XcodeFolder(path: "\(x)/iOS DeviceSupport", label: "iOS DeviceSupport", kind: .deviceSupport, note: "Símbolos de cada iPhone y versión de iOS que conectaste", regenerate: "Se descargan al conectar el dispositivo"),
            XcodeFolder(path: "\(x)/watchOS DeviceSupport", label: "watchOS DeviceSupport", kind: .deviceSupport, note: "Símbolos de cada Apple Watch que conectaste", regenerate: "Se descargan al conectar el dispositivo"),
            XcodeFolder(path: "\(x)/tvOS DeviceSupport", label: "tvOS DeviceSupport", kind: .deviceSupport, note: "Símbolos de cada Apple TV que conectaste", regenerate: "Se descargan al conectar el dispositivo"),
            XcodeFolder(path: "\(x)/visionOS DeviceSupport", label: "visionOS DeviceSupport", kind: .deviceSupport, note: "Símbolos de cada Vision Pro que conectaste", regenerate: "Se descargan al conectar el dispositivo"),
            XcodeFolder(path: "\(x)/Archives", label: "Archives", kind: .artifacts, note: "Builds archivados para distribuir, con sus dSYM", regenerate: "No se recuperan: son tus archives"),
            XcodeFolder(path: "\(x)/DocumentationCache", label: "DocumentationCache", kind: .cache, note: "Documentación descargada para ver sin conexión", regenerate: "Xcode la descarga de nuevo"),
            XcodeFolder(path: "\(x)/Products", label: "Products", kind: .artifacts, note: "Productos exportados", regenerate: "No se recuperan"),
            XcodeFolder(path: "\(x)/CodingAssistant", label: "CodingAssistant", kind: .cache, note: "Modelos y caché del asistente de código de Xcode", regenerate: "Se descarga al usarlo"),
            XcodeFolder(path: "\(x)/UserData/Previews", label: "Previews", kind: .cache, note: "Caché de las previews de SwiftUI", regenerate: "Automático"),
            XcodeFolder(path: "\(h)/Library/Developer/XCPGDevices", label: "Preview devices", kind: .cache, note: "Simuladores internos de las previews de SwiftUI", regenerate: "Automático"),
            XcodeFolder(path: "\(h)/Library/Developer/XCTestDevices", label: "Test devices", kind: .cache, note: "Simuladores clonados para tests en paralelo", regenerate: "Automático"),
            XcodeFolder(path: "\(h)/Library/Developer/CoreSimulator/Caches", label: "CoreSimulator caches", kind: .cache, note: "Caché de los simuladores (dyld)", regenerate: "Automático"),
            XcodeFolder(path: "\(h)/Library/Logs/CoreSimulator", label: "CoreSimulator logs", kind: .cache, note: "Logs de cada simulador", regenerate: "—"),
            XcodeFolder(path: "\(h)/Library/Caches/com.apple.dt.Xcode", label: "Xcode cache", kind: .cache, note: "Caché de descargas de Xcode", regenerate: "Automático"),
        ]
    }

    /// Folders that exist, measured, with their biggest entries. `minimum`: folders under it are left out.
    public static func folders(minimum: UInt64 = 1 << 20) async -> [XcodeFolder] {
        var out: [XcodeFolder] = []
        for var folder in folderDefinitions where FileManager.default.fileExists(atPath: folder.path) {
            folder.sizeBytes = await CacheScanner.size(of: folder.path)
            guard folder.sizeBytes >= minimum else { continue }
            if folder.kind == .deviceSupport || folder.label == "DerivedData" || folder.label == "Archives" {
                folder.items = await items(in: folder.path, label: folder.label)
            }
            out.append(folder)
        }
        return out.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// The entries of a folder with their sizes, biggest first. DerivedData hashes are stripped from the names.
    static func items(in path: String, label: String) async -> [XcodeFolderItem] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }
        var items: [XcodeFolderItem] = []
        for name in names {
            let full = path + "/" + name
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue else { continue }
            let size = await CacheScanner.size(of: full)
            guard size >= 1 << 20 else { continue }
            let modified = (try? fm.attributesOfItem(atPath: full))?[.modificationDate] as? Date
            items.append(XcodeFolderItem(path: full, name: displayName(name, label: label), sizeBytes: size, modified: modified))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// "MyApp-abcdefgh…" → "MyApp"; module and compilation caches keep their names.
    public static func displayName(_ name: String, label: String) -> String {
        guard label == "DerivedData" else { return name }
        if name.hasSuffix(".noindex") { return name }
        guard let dash = name.lastIndex(of: "-") else { return name }
        let suffix = name[name.index(after: dash)...]
        return suffix.count >= 20 && suffix.allSatisfy(\.isLetter) ? String(name[..<dash]) : name
    }

    // MARK: - Actions

    public static func shutdown(_ udid: String, env: [String: String]) async -> Bool {
        await Shell.run("/usr/bin/xcrun", ["simctl", "shutdown", udid], env: env, timeout: 60).ok
    }

    /// Wipes the simulator's data: apps and settings gone, the device stays.
    public static func erase(_ udid: String, env: [String: String]) async -> Bool {
        _ = await Shell.run("/usr/bin/xcrun", ["simctl", "shutdown", udid], env: env, timeout: 60)
        return await Shell.run("/usr/bin/xcrun", ["simctl", "erase", udid], env: env, timeout: 120).ok
    }

    public static func delete(_ udid: String, env: [String: String]) async -> Bool {
        _ = await Shell.run("/usr/bin/xcrun", ["simctl", "shutdown", udid], env: env, timeout: 60)
        return await Shell.run("/usr/bin/xcrun", ["simctl", "delete", udid], env: env, timeout: 120).ok
    }

    public static func deleteUnavailable(env: [String: String]) async -> Bool {
        await Shell.run("/usr/bin/xcrun", ["simctl", "delete", "unavailable"], env: env, timeout: 300).ok
    }

    public static func deleteRuntime(_ id: String, env: [String: String]) async -> Bool {
        await Shell.run("/usr/bin/xcrun", ["simctl", "runtime", "delete", id], env: env, timeout: 300).ok
    }

    /// Deletes everything inside the folder, the folder stays. Returns how many entries failed.
    /// Async so it runs off the main actor: a DeviceSupport folder holds tens of thousands of files.
    public static func empty(_ path: String) async -> Int {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(atPath: path)) ?? []
        var failures = 0
        for item in items { do { try fm.removeItem(atPath: path + "/" + item) } catch { failures += 1 } }
        return failures
    }

    public static func remove(_ path: String) async -> Bool {
        (try? FileManager.default.removeItem(atPath: path)) != nil
    }

    // MARK: - Processes

    /// Executables that belong to Xcode or its simulators, by path.
    public static func isXcodeProcess(path: String, name: String) -> Bool {
        if path.contains("/Xcode.app/") || path.contains("/Xcode-") && path.contains(".app/") { return true }
        if path.contains("/CoreSimulator.framework/") || path.contains("/CoreSimulator/Volumes/") { return true }
        if path.contains("/Simulator.app/") { return true }
        let names: Set<String> = ["Xcode", "Simulator", "SourceKitService", "swift-frontend", "xcodebuild", "XCBBuildService",
                                  "lldb-rpc-server", "IBAgent-iOS", "IBCocoaTouchImageCatalogTool", "com.apple.CoreSimulator.CoreSimulatorService",
                                  "launchd_sim", "SimRenderServer", "swift-build", "swift-package", "sourcekit-lsp", "clangd"]
        return names.contains(name)
    }

    /// Short role for the process list.
    public static func role(path: String, name: String) -> String {
        if name == "Xcode" { return "Xcode" }
        if name == "Simulator" { return "Simulator.app" }
        if path.contains("/CoreSimulator/Volumes/") || name == "launchd_sim" { return "Simulador" }
        if name.hasPrefix("com.apple.CoreSimulator") || path.contains("/CoreSimulator.framework/") { return "Servicio de simuladores" }
        if name == "SourceKitService" || name == "sourcekit-lsp" || name == "clangd" { return "Indexado y autocompletado" }
        if name == "swift-frontend" || name == "XCBBuildService" || name == "xcodebuild" || name == "swift-build" || name == "clang" { return "Compilación" }
        if name.hasPrefix("IB") { return "Interface Builder" }
        if name.hasPrefix("lldb") { return "Depurador" }
        if name.contains("Preview") || name.contains("XCPreview") { return "Previews" }
        return "Xcode"
    }

    // MARK: - Demo

    public static func demoReport() -> XcodeReport {
        let h = "/Users/alex"
        let now = Date()
        let sims = [
            Simulator(udid: "A1", name: "iPhone 17 Pro", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-26-1", state: "Booted", isAvailable: true, dataPath: "\(h)/Library/Developer/CoreSimulator/Devices/A1/data", dataPathSize: 3_900_000_000, lastUsedAt: now),
            Simulator(udid: "A2", name: "iPhone 17", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-26-1", state: "Shutdown", isAvailable: true, dataPath: "\(h)/Library/Developer/CoreSimulator/Devices/A2/data", dataPathSize: 2_100_000_000, lastUsedAt: now.addingTimeInterval(-3 * 86400)),
            Simulator(udid: "A3", name: "iPad Pro 13-inch (M5)", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-26-1", state: "Shutdown", isAvailable: true, dataPath: "\(h)/Library/Developer/CoreSimulator/Devices/A3/data", dataPathSize: 1_400_000_000, lastUsedAt: now.addingTimeInterval(-20 * 86400)),
            Simulator(udid: "A4", name: "iPhone 16", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-18-4", state: "Shutdown", isAvailable: true, dataPath: "\(h)/Library/Developer/CoreSimulator/Devices/A4/data", dataPathSize: 5_600_000_000, lastUsedAt: now.addingTimeInterval(-140 * 86400)),
            Simulator(udid: "A5", name: "Apple Watch Series 11", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.watchOS-26-1", state: "Shutdown", isAvailable: true, dataPath: "\(h)/Library/Developer/CoreSimulator/Devices/A5/data", dataPathSize: 400_000_000, lastUsedAt: nil),
            Simulator(udid: "A6", name: "iPhone 15", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-17-5", state: "Shutdown", isAvailable: false, dataPath: "\(h)/Library/Developer/CoreSimulator/Devices/A6/data", dataPathSize: 1_900_000_000, lastUsedAt: now.addingTimeInterval(-300 * 86400)),
        ]
        let runtimes = [
            SimRuntime(id: "R1", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-26-1", platform: "iOS", version: "26.1", build: "23B80", sizeBytes: 8_300_000_000, deletable: true, state: "Ready", lastUsedAt: now),
            SimRuntime(id: "R2", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-26-0", platform: "iOS", version: "26.0", build: "23A343", sizeBytes: 8_100_000_000, deletable: true, state: "Ready", lastUsedAt: now.addingTimeInterval(-70 * 86400)),
            SimRuntime(id: "R3", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-18-4", platform: "iOS", version: "18.4", build: "22E238", sizeBytes: 7_600_000_000, deletable: true, state: "Ready", lastUsedAt: now.addingTimeInterval(-140 * 86400)),
            SimRuntime(id: "R4", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.watchOS-26-1", platform: "watchOS", version: "26.1", build: "23R60", sizeBytes: 3_200_000_000, deletable: true, state: "Ready", lastUsedAt: nil),
        ]
        let x = "\(h)/Library/Developer/Xcode"
        var folders = folderDefinitions.filter { ["DerivedData", "iOS DeviceSupport", "Archives", "DocumentationCache", "CodingAssistant", "watchOS DeviceSupport"].contains($0.label) }
        for i in folders.indices {
            switch folders[i].label {
            case "DerivedData":
                folders[i].sizeBytes = 6_800_000_000
                folders[i].items = [
                    XcodeFolderItem(path: "\(x)/DerivedData/Storefront-abcd", name: "Storefront", sizeBytes: 2_900_000_000, modified: now.addingTimeInterval(-3600)),
                    XcodeFolderItem(path: "\(x)/DerivedData/ModuleCache.noindex", name: "ModuleCache.noindex", sizeBytes: 1_700_000_000, modified: now),
                    XcodeFolderItem(path: "\(x)/DerivedData/Billing-efgh", name: "Billing", sizeBytes: 1_300_000_000, modified: now.addingTimeInterval(-9 * 86400)),
                    XcodeFolderItem(path: "\(x)/DerivedData/Playground-ijkl", name: "Playground", sizeBytes: 900_000_000, modified: now.addingTimeInterval(-60 * 86400)),
                ]
            case "iOS DeviceSupport":
                folders[i].sizeBytes = 31_000_000_000
                folders[i].items = (0..<5).map { n in
                    XcodeFolderItem(path: "\(x)/iOS DeviceSupport/v\(n)", name: ["iPhone17,1 26.1 (23B80)", "iPhone17,1 26.0 (23A343)", "iPhone15,2 18.6 (22G86)", "iPhone15,2 18.5 (22F76)", "iPhone14,5 17.6 (21G80)"][n],
                                    sizeBytes: [6_800_000_000, 6_600_000_000, 6_100_000_000, 5_900_000_000, 5_600_000_000][n], modified: now.addingTimeInterval(-Double(n * 45) * 86400))
                }
            case "Archives":
                folders[i].sizeBytes = 4_200_000_000
                folders[i].items = (0..<3).map { n in
                    XcodeFolderItem(path: "\(x)/Archives/d\(n)", name: ["2026-11-20", "2026-09-02", "2026-04-14"][n], sizeBytes: [1_600_000_000, 1_400_000_000, 1_200_000_000][n], modified: now.addingTimeInterval(-Double(n * 90) * 86400))
                }
            case "DocumentationCache": folders[i].sizeBytes = 1_500_000_000
            case "CodingAssistant": folders[i].sizeBytes = 420_000_000
            case "watchOS DeviceSupport": folders[i].sizeBytes = 430_000_000
            default: break
            }
        }
        return XcodeReport(date: now.addingTimeInterval(-600), install: XcodeInstall(appPath: "/Applications/Xcode.app", version: "26.1", developerDir: "/Applications/Xcode.app/Contents/Developer"),
                           simulators: sims, runtimes: runtimes, folders: folders.sorted { $0.sizeBytes > $1.sizeBytes })
    }
}
