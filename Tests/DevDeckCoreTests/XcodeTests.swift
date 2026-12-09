import Foundation
import Testing
@testable import DevDeckCore

@Suite("Xcode")
struct XcodeTests {
    static let devices = """
    {"devices": {
      "com.apple.CoreSimulator.SimRuntime.iOS-26-4": [],
      "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
        {"dataPath": "/Users/me/Library/Developer/CoreSimulator/Devices/A/data", "dataPathSize": 18337792, "udid": "A",
         "lastUsedAt": "2026-12-04T00:04:53Z", "isAvailable": true, "state": "Booted", "name": "iPhone 18 Pro"},
        {"dataPath": "/Users/me/Library/Developer/CoreSimulator/Devices/B/data", "dataPathSize": 5000000000, "udid": "B",
         "isAvailable": false, "availabilityError": "runtime profile not found", "state": "Shutdown", "name": "iPhone 15"}
      ]
    }}
    """

    static let runtimes = """
    {"R1": {"build": "23E244", "deletable": true, "identifier": "R1", "lastUsedAt": "2026-04-20T12:29:58Z",
            "platformIdentifier": "com.apple.platform.iphonesimulator", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-4",
            "sizeBytes": 8485747282, "state": "Ready", "version": "26.4"},
     "R2": {"build": "24A434", "deletable": true, "identifier": "R2",
            "platformIdentifier": "com.apple.platform.iphonesimulator", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
            "sizeBytes": 9000000000, "state": "Ready", "version": "27.0"},
     "R3": {"build": "23R60", "deletable": false, "identifier": "R3",
            "platformIdentifier": "com.apple.platform.watchsimulator", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.watchOS-26-1",
            "sizeBytes": 3000000000, "state": "Ready", "version": "26.1"}}
    """

    @Test func parsesSimulatorsWithTheirRuntimeAndState() throws {
        let sims = try #require(XcodeProbe.parseDevices(Self.devices))
        #expect(sims.count == 2)
        let booted = try #require(sims.first { $0.udid == "A" })
        #expect(booted.isBooted && booted.isAvailable && booted.runtimeName == "iOS 27.0")
        #expect(booted.lastUsedAt != nil)
        #expect(booted.dataPathSize == 18_337_792)
        let broken = try #require(sims.first { $0.udid == "B" })
        #expect(!broken.isAvailable && broken.lastUsedAt == nil)
        // Booted first.
        #expect(sims.first?.udid == "A")
        #expect(XcodeProbe.parseDevices("not json") == nil)
    }

    @Test func parsesRuntimesWithPlatformNames() throws {
        let runtimes = try #require(XcodeProbe.parseRuntimes(Self.runtimes))
        #expect(runtimes.count == 3)
        #expect(runtimes.map(\.name) == ["iOS 26.4", "iOS 27.0", "watchOS 26.1"])
        #expect(runtimes.first { $0.id == "R1" }?.sizeBytes == 8_485_747_282)
        #expect(runtimes.first { $0.id == "R3" }?.deletable == false)
    }

    @Test func orphanRuntimesAreThoseNoSimulatorIsBuiltOn() throws {
        let sims = try #require(XcodeProbe.parseDevices(Self.devices))
        let runtimes = try #require(XcodeProbe.parseRuntimes(Self.runtimes))
        let report = XcodeReport(date: Date(), install: XcodeInstall(appPath: nil, version: nil, developerDir: "/x"), simulators: sims, runtimes: runtimes, folders: [])
        // iOS 27.0 has two devices; iOS 26.4 has none; watchOS has none but cannot be deleted.
        #expect(report.orphanRuntimes.map(\.id) == ["R1"])
        #expect(report.simulators(on: runtimes[1]).count == 2)
    }

    @Test func derivedDataNamesLoseTheirHash() {
        #expect(XcodeProbe.displayName("Storefront-abcdefghijklmnopqrstuvwxyz", label: "DerivedData") == "Storefront")
        #expect(XcodeProbe.displayName("My-App-abcdefghijklmnopqrstuvwxyz", label: "DerivedData") == "My-App")
        #expect(XcodeProbe.displayName("ModuleCache.noindex", label: "DerivedData") == "ModuleCache.noindex")
        #expect(XcodeProbe.displayName("iPhone16,2 27.2 (24B119)", label: "iOS DeviceSupport") == "iPhone16,2 27.2 (24B119)")
    }

    @Test func xcodeProcessesAreToldByPathOrName() {
        #expect(XcodeProbe.isXcodeProcess(path: "/Applications/Xcode.app/Contents/MacOS/Xcode", name: "Xcode"))
        #expect(XcodeProbe.isXcodeProcess(path: "/Library/Developer/CoreSimulator/Volumes/iOS_23B80/x/launchd_sim", name: "launchd_sim"))
        #expect(XcodeProbe.isXcodeProcess(path: "/usr/bin/swift-frontend", name: "swift-frontend"))
        #expect(!XcodeProbe.isXcodeProcess(path: "/usr/local/bin/node", name: "node"))
        #expect(XcodeProbe.role(path: "/Library/Developer/CoreSimulator/Volumes/iOS_23B80/x/SpringBoard", name: "SpringBoard") == "Simulador")
        #expect(XcodeProbe.role(path: "/x", name: "SourceKitService") == "Indexado y autocompletado")
    }

    @Test func checkupTicksOnlyWhatIsSafe() throws {
        let now = Date()
        let sims = try #require(XcodeProbe.parseDevices(Self.devices))
        let runtimes = try #require(XcodeProbe.parseRuntimes(Self.runtimes))
        let idle = Simulator(udid: "C", name: "iPad", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0", state: "Shutdown", isAvailable: true,
                             dataPath: "/d", dataPathSize: 2 << 30, lastUsedAt: now.addingTimeInterval(-100 * 86400))
        let folders = [
            XcodeFolder(path: "/x/DerivedData", label: "DerivedData", kind: .cache, note: "", regenerate: "", sizeBytes: 5 << 30),
            XcodeFolder(path: "/x/DocumentationCache", label: "DocumentationCache", kind: .cache, note: "", regenerate: "", sizeBytes: 1 << 30),
            XcodeFolder(path: "/x/iOS DeviceSupport", label: "iOS DeviceSupport", kind: .deviceSupport, note: "", regenerate: "",
                        sizeBytes: 12 << 30, items: [XcodeFolderItem(path: "/x/iOS DeviceSupport/a", name: "a", sizeBytes: 6 << 30, modified: now),
                                                      XcodeFolderItem(path: "/x/iOS DeviceSupport/b", name: "b", sizeBytes: 6 << 30, modified: now)]),
            XcodeFolder(path: "/x/Archives", label: "Archives", kind: .artifacts, note: "", regenerate: "", sizeBytes: 3 << 30),
        ]
        let report = XcodeReport(date: now, install: XcodeInstall(appPath: nil, version: nil, developerDir: "/x"), simulators: sims + [idle], runtimes: runtimes, folders: folders)
        let items = CheckupRules.xcodeItems(report, now: now)
        let ticked = Set(items.filter(\.preselected).map(\.id))
        // Unavailable simulators and caches: ticked. DerivedData: not listed (already a tool cache).
        #expect(ticked == ["xcode:unavailable", "xcode:folder:/x/DocumentationCache"])
        #expect(!items.contains { $0.id.contains("DerivedData") })
        // Orphan runtime, idle simulator, each device-support version and the archives: listed, unticked.
        #expect(items.contains { $0.id == "xcode:runtime:R1" })
        #expect(items.contains { $0.id == "xcode:sim:C" })
        #expect(!items.contains { $0.id == "xcode:sim:A" })
        #expect(items.filter { $0.id.hasPrefix("xcode:support:") }.count == 2)
        #expect(items.contains { $0.id == "xcode:folder:/x/Archives" })
        #expect(items.first { $0.id == "xcode:unavailable" }?.bytes == 5_000_000_000)
    }
}

@Suite("Xcode advice")
struct XcodeAdviceTests {
    @Test func sortsWhatToDeleteFromWhatToKeep() throws {
        let now = Date()
        let sims = try #require(XcodeProbe.parseDevices(XcodeTests.devices))
        let runtimes = try #require(XcodeProbe.parseRuntimes(XcodeTests.runtimes))
        let idle = Simulator(udid: "C", name: "iPad", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0", state: "Shutdown", isAvailable: true,
                             dataPath: "/d", dataPathSize: 2 << 30, lastUsedAt: now.addingTimeInterval(-100 * 86400))
        // A second "iPhone 18 Pro" on the same iOS, used more recently than the booted one: the booted one is still kept.
        let twin = Simulator(udid: "D", name: "iPhone 18 Pro", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0", state: "Shutdown", isAvailable: true,
                             dataPath: "/e", dataPathSize: 1 << 30, lastUsedAt: now.addingTimeInterval(-60))
        let old = now.addingTimeInterval(-60 * 86400)
        let folders = [
            XcodeFolder(path: "/x/DerivedData", label: "DerivedData", kind: .cache, note: "", regenerate: "", sizeBytes: 6 << 30,
                        items: [XcodeFolderItem(path: "/x/DerivedData/Old-abcdefghijklmnopqrstuvwxyz", name: "Old-abcdefghijklmnopqrstuvwxyz", sizeBytes: 4 << 30, modified: old),
                                XcodeFolderItem(path: "/x/DerivedData/New-abcdefghijklmnopqrstuvwxyz", name: "New-abcdefghijklmnopqrstuvwxyz", sizeBytes: 2 << 30, modified: now)]),
            XcodeFolder(path: "/x/iOS DeviceSupport", label: "iOS DeviceSupport", kind: .deviceSupport, note: "", regenerate: "", sizeBytes: 18 << 30,
                        items: [XcodeFolderItem(path: "/s/a", name: "iPhone16,2 27.2 (24B119)", sizeBytes: 6 << 30, modified: now),
                                XcodeFolderItem(path: "/s/b", name: "iPhone16,2 26.6.1 (23G83)", sizeBytes: 6 << 30, modified: now),
                                XcodeFolderItem(path: "/s/c", name: "iPhone14,5 26.5 (23F77)", sizeBytes: 6 << 30, modified: now)]),
            XcodeFolder(path: "/x/Archives", label: "Archives", kind: .artifacts, note: "", regenerate: "", sizeBytes: 3 << 30),
            XcodeFolder(path: "/x/DocumentationCache", label: "DocumentationCache", kind: .cache, note: "n", regenerate: "r", sizeBytes: 1 << 30),
        ]
        let report = XcodeReport(date: now, install: XcodeInstall(appPath: nil, version: nil, developerDir: "/x"), simulators: sims + [idle, twin], runtimes: runtimes, folders: folders)
        let advice = XcodeAdvisor.advice(report, now: now)
        let level = Dictionary(uniqueKeysWithValues: advice.map { ($0.id, $0.level) })
        #expect(level["runtimes:orphan"] == .safe)
        #expect(level["sims:unavailable"] == .safe)
        #expect(level["derived:stale"] == .safe && level["derived:fresh"] == .keep)
        #expect(level["support:old:iOS DeviceSupport"] == .safe && level["support:current:iOS DeviceSupport"] == .decide)
        #expect(level["cache:DocumentationCache"] == .safe)
        #expect(level["sims:idle"] == .decide)
        #expect(level["sims:dup:A"] == .decide)
        #expect(level["artifacts:Archives"] == .keep && level["runtimes:used"] == .keep && level["sims:active"] == .keep)
        // Only the older symbols of iPhone16,2 go; iPhone14,5 has a single version.
        let oldSymbols = try #require(advice.first { $0.id == "support:old:iOS DeviceSupport" })
        #expect(oldSymbols.bytes == 6 << 30 && oldSymbols.actions.count == 1)
        // The twin to delete is never the booted one.
        let dup = try #require(advice.first { $0.id == "sims:dup:A" })
        if case .deleteSimulator(let s) = dup.actions[0] { #expect(s.udid == "D") } else { Issue.record("expected a simulator") }
        // Safe comes first, keep last.
        #expect(advice.first?.level == .safe && advice.last?.level == .keep)
        #expect(XcodeAdvisor.versionKey("iPhone16,2 26.6.1 (23G83)") == [26, 6, 1])
    }
}
