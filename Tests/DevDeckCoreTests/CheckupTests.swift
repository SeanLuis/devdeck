import Foundation
import Testing
@testable import DevDeckCore

@Suite("Mac checkup")
struct CheckupTests {
    private func entry(_ kind: CacheKind, safe: Bool, project: String? = "/p") -> CacheEntry {
        CacheEntry(path: "/p/x", label: "x", kind: kind, sizeBytes: 1 << 30, projectRoot: project, note: "", regenerate: "", method: .deleteDirectory, safe: safe)
    }

    @Test func onlyWhatComesBackOnItsOwnStartsTicked() {
        #expect(CheckupRules.preselected(entry(.toolCache, safe: true, project: nil), inUse: false))
        #expect(CheckupRules.preselected(entry(.buildCache, safe: true), inUse: false))
        // A build a running server works with, a build output that is not safe, dependencies and history never start ticked.
        #expect(!CheckupRules.preselected(entry(.buildCache, safe: true), inUse: true))
        #expect(!CheckupRules.preselected(entry(.buildOutput, safe: false), inUse: false))
        #expect(!CheckupRules.preselected(entry(.dependencies, safe: false), inUse: false))
        #expect(!CheckupRules.preselected(entry(.agentData, safe: true, project: nil), inUse: false))
    }

    @Test func cachesFallInTheirGroup() {
        #expect(CheckupRules.group(of: entry(.toolCache, safe: true, project: nil)) == .toolCaches)
        #expect(CheckupRules.group(of: entry(.buildCache, safe: true)) == .projectBuilds)
        #expect(CheckupRules.group(of: entry(.virtualEnv, safe: false)) == .dependencies)
        #expect(CheckupRules.group(of: entry(.appData, safe: false, project: nil)) == .history)
        #expect(CheckupGroup.docker.isDisk && !CheckupGroup.swap.isDisk)
    }

    @Test func aLeftoverServingAPortIsNotTicked() {
        let quiet = AgentLeftover(kind: .command, rootPid: 1, pids: [1], memoryBytes: 1, cpuPercent: 0, command: "watch", cwd: nil, since: Date())
        var serving = quiet
        serving.ports = [3000]
        #expect(CheckupRules.preselected(quiet))
        #expect(!CheckupRules.preselected(serving))
    }

    @Test func readsDockerDiskUsage() throws {
        let output = """
        {"Active":"2","Reclaimable":"1.071GB (48%)","Size":"2.214GB","TotalCount":"5","Type":"Images"}
        {"Active":"1","Reclaimable":"0B (0%)","Size":"12.3kB","TotalCount":"3","Type":"Containers"}
        {"Active":"1","Reclaimable":"512MB (50%)","Size":"1.5GB","TotalCount":"2","Type":"Local Volumes"}
        {"Active":"0","Reclaimable":"3.4GB","Size":"3.4GB","TotalCount":"40","Type":"Build Cache"}
        """
        let usage = try #require(DockerDisk.parse(output))
        #expect(usage.imagesReclaimable == 1_071_000_000)
        #expect(usage.buildCacheReclaimable == 3_400_000_000)
        #expect(usage.volumesSize == 1_500_000_000)
        #expect(DockerDisk.parse("failed to connect to the docker API") == nil)
        #expect(DockerDisk.bytes("512kB") == 512_000)
        #expect(DockerDisk.bytes("0B") == 0)
    }
}

@Suite("Parked projects")
struct ParkedProjectTests {
    @Test func onlyAQuietProjectNobodyIsRunningCounts() {
        let now = Date()
        let old = now.addingTimeInterval(-120 * 86400), recent = now.addingTimeInterval(-10 * 86400)
        #expect(CheckupRules.isAbandoned(lastTouched: old, running: false, now: now))
        #expect(!CheckupRules.isAbandoned(lastTouched: old, running: true, now: now))
        #expect(!CheckupRules.isAbandoned(lastTouched: recent, running: false, now: now))
        #expect(!CheckupRules.isAbandoned(lastTouched: nil, running: false, now: now))
        #expect(CheckupGroup.abandoned.isDisk)
    }
}
