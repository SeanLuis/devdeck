import Foundation

/// The coding agent that made a worktree, told from where it put it.
public enum WorktreeOwner: String, Sendable, CaseIterable {
    case claude = "Claude Code"
    case codex = "Codex"
    case gemini = "Gemini"
    /// A `.worktrees` folder: a person, or an agent that follows that convention.
    case person = "manual"

    /// Where each agent keeps the worktrees it makes for its subagents, relative to the repository.
    public static let folders: [(owner: WorktreeOwner, folder: String)] = [
        (.claude, ".claude/worktrees"), (.codex, ".codex/worktrees"), (.gemini, ".gemini/worktrees"), (.person, ".worktrees"),
    ]

    /// Folders in the home directory where agents keep worktrees outside the repository (`~/.codex/worktrees/<id>/<repo>`…).
    public static let homeFolders: [(owner: WorktreeOwner?, folder: String)] = [
        (.codex, ".codex/worktrees"), (.claude, ".claude/worktrees"), (.claude, ".claude-worktrees"), (.gemini, ".gemini/worktrees"),
        (nil, ".cursor/worktrees"), (nil, "conductor/workspaces"),
    ]

    public static func of(path: String) -> WorktreeOwner? {
        for (owner, folder) in folders where path.contains("/" + folder + "/") { return owner }
        for (owner, folder) in homeFolders where path.contains("/" + folder + "/") { return owner }
        return nil
    }

    /// From the branch an agent names it with (`claude/fix-login`), for worktrees it put next to the repository.
    public static func of(branch: String?) -> WorktreeOwner? {
        guard let branch else { return nil }
        if branch.hasPrefix("claude/") { return .claude }
        if branch.hasPrefix("codex/") { return .codex }
        if branch.hasPrefix("gemini/") { return .gemini }
        return nil
    }
}

/// One file that differs between a worktree and the main checkout.
public struct GitDiffFile: Hashable, Sendable {
    /// A, M, D, R… as `git diff --name-status` prints it.
    public let status: String
    public let path: String
    public init(status: String, path: String) { self.status = status; self.path = path }
}

/// A checkout of a repository: the main folder or one of its worktrees.
public struct GitWorktree: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    /// Who made it, when it sits in an agent's folder.
    public var owner: WorktreeOwner? { WorktreeOwner.of(path: path) ?? WorktreeOwner.of(branch: branch) }
    /// nil when HEAD is detached.
    public var branch: String?
    public var head: String = ""
    /// The repository's own folder, as opposed to an extra worktree.
    public var isMain = false
    /// Git says its folder is gone.
    public var missing = false
    public var locked = false
    /// Files changed or untracked.
    public var changes = 0
    public var ahead = 0
    public var behind = 0
    public var lastCommit: Date?
    public var sizeBytes: UInt64?
    /// Commits here that the main checkout does not have. Git does not count them when removing a worktree: we do.
    public var unmergedCommits = 0
    /// Commits the main checkout has that this one does not.
    public var behindMain = 0
    /// Files that differ from the main checkout (committed or not), at most `GitWork.diffLimit`.
    public var diff: [GitDiffFile] = []
    public var diffTruncated = false

    public init(path: String) { self.path = path }

    /// Everything here is already in the main checkout: nothing to commit and nothing main lacks. Removing it loses nothing.
    public var isSynced: Bool { !isMain && !missing && changes == 0 && unmergedCommits == 0 }

    /// Removing it would lose work: files not committed, or commits main does not have.
    public var holdsWork: Bool { !missing && (changes > 0 || unmergedCommits > 0) }

    /// An extra worktree nobody is working in: nothing to commit and no commit in a while. Safe to remove.
    public func isLeftover(hasSession: Bool, now: Date = Date(), after days: Double = 14) -> Bool {
        guard !isMain, !locked, !hasSession else { return false }
        if missing { return true }
        guard changes == 0, let last = lastCommit else { return false }
        return now.timeIntervalSince(last) > days * 86_400
    }
}

public extension GitRepo {
    /// The main checkout, when its folder is still there.
    var main: GitWorktree? { worktrees.first(where: \.isMain) }
    /// Extra worktrees whose removal loses nothing.
    var syncedWorktrees: [GitWorktree] { worktrees.filter { ($0.isSynced || $0.missing) && !$0.locked } }
    /// Disk the extra worktrees take, all together.
    var worktreeBytes: UInt64 { worktrees.filter { !$0.isMain }.compactMap(\.sizeBytes).reduce(0, +) }
    /// The extra worktrees, by the agent that made them (nil for ones in no agent's folder), each list in disk order.
    var worktreesByOwner: [(owner: WorktreeOwner?, worktrees: [GitWorktree])] {
        let extra = worktrees.filter { !$0.isMain }
        let owners: [WorktreeOwner?] = WorktreeOwner.allCases + [nil]
        return owners.compactMap { owner in
            let list = extra.filter { $0.owner == owner }
            return list.isEmpty ? nil : (owner, list)
        }
    }
}

public struct GitRepo: Identifiable, Hashable, Sendable {
    public var id: String { root }
    public let root: String
    public var worktrees: [GitWorktree]
    /// The commit the main checkout is on: what every worktree is compared with.
    public var mainHead = ""
    /// Branches agents made that are already in the main checkout and no worktree uses: safe to delete.
    public var mergedAgentBranches: [String] = []

    public init(root: String, worktrees: [GitWorktree]) { self.root = root; self.worktrees = worktrees }

    public var name: String { (root as NSString).lastPathComponent }
}

/// Branches and worktrees of the repositories the agents work in. Reads with `git`; the only thing it ever
/// changes is removing a worktree the user picked, and git itself refuses when there is uncommitted work.
public enum GitWork {
    public static let git = "/usr/bin/git"
    /// Files listed per worktree when comparing with main; past this only the count is kept.
    public static let diffLimit = 200
    /// Branch prefixes the coding agents use for the worktrees they make.
    public static let agentBranchPrefixes = ["claude/", "codex/", "gemini/", "agent/", "cursor/"]

    /// The worktrees git has on record for a repository, read from `.git/worktrees/*/gitdir` without running git.
    /// Finds them wherever they are, inside the repo or not. Only ones whose folder still exists.
    public static func linkedWorktrees(of repo: String) -> [String] {
        let fm = FileManager.default
        let records = repo + "/.git/worktrees"
        guard let names = try? fm.contentsOfDirectory(atPath: records) else { return [] }
        return names.sorted().compactMap { name in
            guard let text = try? String(contentsOfFile: "\(records)/\(name)/gitdir", encoding: .utf8) else { return nil }
            let gitFile = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard gitFile.hasSuffix("/.git") else { return nil }
            let folder = String(gitFile.dropLast(5))
            return fm.fileExists(atPath: gitFile) ? folder : nil
        }
    }

    /// A linked worktree's `.git` is a file, `gitdir: /repo/.git/worktrees/<name>`. Returns that repository and record.
    /// nil for a normal repository (`.git` is a folder) and for a submodule (`gitdir: …/.git/modules/…`).
    public static func worktreeRecord(of folder: String) -> (repo: String, record: String)? {
        var isDir: ObjCBool = false
        let dotGit = folder + "/.git"
        guard FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDir), !isDir.boolValue,
              let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
              let line = text.split(separator: "\n").first, line.hasPrefix("gitdir:") else { return nil }
        var gitdir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        if !gitdir.hasPrefix("/") { gitdir = ((folder as NSString).appendingPathComponent(gitdir) as NSString).standardizingPath }
        guard let range = gitdir.range(of: "/.git/worktrees/") else { return nil }
        return (String(gitdir[..<range.lowerBound]), gitdir)
    }

    /// The repository a worktree folder belongs to, wherever the folder is.
    public static func mainRepo(ofWorktree folder: String) -> String? { worktreeRecord(of: folder)?.repo }

    /// The repository root a folder sits in, walking up: the main repository when it is inside a linked worktree.
    /// Reads `.git` only; no git process.
    public static func repoRoot(of folder: String) -> String? {
        let fm = FileManager.default
        var dir = (folder as NSString).standardizingPath
        let home = NSHomeDirectory()
        while dir != "/" && dir != home && !dir.isEmpty {
            if fm.fileExists(atPath: dir + "/.git") {
                if let record = worktreeRecord(of: dir) { return record.repo }
                return dir
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// A worktree folder found in an agent's own folder (`~/.codex/worktrees/…`).
    public struct HomeWorktree: Hashable, Sendable {
        public let path: String
        /// The repository it belongs to; nil when its `.git` does not point to one.
        public let repo: String?
        /// Git no longer has it on record (the repository was deleted or the worktree pruned): only a folder is left.
        public let orphan: Bool
        public var owner: WorktreeOwner? { WorktreeOwner.of(path: path) }
    }

    /// Every worktree folder under the agents' home folders, a few levels down, with the repository it belongs to.
    public static func homeWorktrees(home: String = NSHomeDirectory(), maxDepth: Int = 3) -> [HomeWorktree] {
        let fm = FileManager.default
        var found: [HomeWorktree] = []
        for (_, folder) in WorktreeOwner.homeFolders {
            var queue: [(String, Int)] = [(home + "/" + folder, 0)]
            while !queue.isEmpty {
                let (dir, depth) = queue.removeFirst()
                if depth > 0, fm.fileExists(atPath: dir + "/.git") {
                    if let record = worktreeRecord(of: dir) {
                        let recorded = fm.fileExists(atPath: record.record) && fm.fileExists(atPath: record.repo + "/.git")
                        found.append(HomeWorktree(path: dir, repo: record.repo, orphan: !recorded))
                    }
                    continue
                }
                guard depth < maxDepth, let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for name in names where !name.hasPrefix(".") {
                    var isDir: ObjCBool = false
                    let child = dir + "/" + name
                    if fm.fileExists(atPath: child, isDirectory: &isDir), isDir.boolValue { queue.append((child, depth + 1)) }
                }
            }
        }
        return found
    }

    /// `git branch --merged` output → agent branches, minus those checked out somewhere.
    public static func agentBranches(_ text: String, checkedOut: Set<String>) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { branch in !branch.isEmpty && !checkedOut.contains(branch) && agentBranchPrefixes.contains { branch.hasPrefix($0) } }
    }

    /// Deletes branches with `git branch -d`, which refuses any that is not merged. Returns the ones deleted.
    public static func deleteBranches(_ branches: [String], in repo: GitRepo, env: [String: String]? = nil) async -> [String] {
        var deleted: [String] = []
        for branch in branches {
            if (await Shell.run(git, ["-C", repo.root, "branch", "-d", branch], env: env, timeout: 15)).ok { deleted.append(branch) }
        }
        return deleted
    }

    /// One file's changes in a worktree against the main checkout's commit, as a patch. Empty when nothing differs.
    public static func patch(of file: String, in worktree: GitWorktree, against head: String, env: [String: String]? = nil) async -> String {
        await Shell.run(git, ["-C", worktree.path, "diff", head, "--", file], env: env, timeout: 20).stdout
    }

    /// `git diff --name-status` → files, in order.
    public static func parseNameStatus(_ text: String) -> [GitDiffFile] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { return nil }
            // Renames and copies list the old path and then the new one: keep the new.
            return GitDiffFile(status: String(parts[0].prefix(1)), path: String(parts.last ?? ""))
        }
    }

    /// `git worktree list --porcelain` → worktrees, the main one first.
    public static func parseWorktrees(_ text: String) -> [GitWorktree] {
        var out: [GitWorktree] = []
        var current: GitWorktree?
        func close() { if let c = current { out.append(c) }; current = nil }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { close(); continue }
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "worktree":
                close()
                current = GitWorktree(path: value)
            case "HEAD": current?.head = String(value.prefix(8))
            case "branch": current?.branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst(11)) : value
            case "locked": current?.locked = true
            case "prunable": current?.missing = true
            default: break
            }
        }
        close()
        if !out.isEmpty { out[0].isMain = true }
        return out
    }

    /// `git status --porcelain=v1 -b` → files changed, and how far the branch is from its upstream.
    public static func parseStatus(_ text: String) -> (changes: Int, ahead: Int, behind: Int) {
        var changes = 0, ahead = 0, behind = 0
        for line in text.split(separator: "\n") {
            if line.hasPrefix("##") {
                func number(after word: String) -> Int {
                    guard let range = line.range(of: word + " ") else { return 0 }
                    return Int(line[range.upperBound...].prefix { $0.isNumber }) ?? 0
                }
                ahead = number(after: "ahead")
                behind = number(after: "behind")
            } else {
                changes += 1
            }
        }
        return (changes, ahead, behind)
    }

    /// The repository that holds `folder`, with every worktree and its state. nil when it is not a repository.
    public static func repo(containing folder: String, env: [String: String]? = nil, measure: Bool = true) async -> GitRepo? {
        let listed = await Shell.run(git, ["-C", folder, "worktree", "list", "--porcelain"], env: env, timeout: 8)
        guard listed.ok else { return nil }
        var worktrees = parseWorktrees(listed.stdout)
        guard let main = worktrees.first else { return nil }
        // Where the main checkout stands, so each worktree can be compared with it.
        let mainHead = await Shell.run(git, ["-C", main.path, "rev-parse", "HEAD"], env: env, timeout: 8).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        for index in worktrees.indices where !worktrees[index].missing {
            let path = worktrees[index].path
            guard FileManager.default.fileExists(atPath: path) else { worktrees[index].missing = true; continue }
            let status = await Shell.run(git, ["-C", path, "status", "--porcelain=v1", "-b"], env: env, timeout: 15)
            if status.ok {
                let parsed = parseStatus(status.stdout)
                worktrees[index].changes = parsed.changes
                worktrees[index].ahead = parsed.ahead
                worktrees[index].behind = parsed.behind
            }
            let log = await Shell.run(git, ["-C", path, "log", "-1", "--format=%ct"], env: env, timeout: 8)
            if let seconds = Double(log.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) { worktrees[index].lastCommit = Date(timeIntervalSince1970: seconds) }
            if !worktrees[index].isMain, !mainHead.isEmpty {
                let counts = await Shell.run(git, ["-C", path, "rev-list", "--left-right", "--count", "HEAD...\(mainHead)"], env: env, timeout: 15)
                let pair = counts.stdout.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
                if counts.ok, pair.count == 2 { worktrees[index].unmergedCommits = pair[0]; worktrees[index].behindMain = pair[1] }
                // Against main's commit, working tree included: what the person would lose, committed or not.
                let diff = await Shell.run(git, ["-C", path, "diff", "--name-status", "--no-renames", mainHead], env: env, timeout: 20)
                // New files not yet added are a difference too; git marks them "?".
                let untracked = await Shell.run(git, ["-C", path, "ls-files", "--others", "--exclude-standard"], env: env, timeout: 20)
                if diff.ok {
                    let files = parseNameStatus(diff.stdout)
                        + untracked.stdout.split(separator: "\n").map { GitDiffFile(status: "?", path: String($0)) }
                    worktrees[index].diff = Array(files.prefix(diffLimit))
                    worktrees[index].diffTruncated = files.count > diffLimit
                }
            }
            // What an extra worktree takes on disk (its own copy of the files and whatever was installed in it).
            if measure, !worktrees[index].isMain {
                let du = await Shell.run("/usr/bin/du", ["-sk", path], timeout: 20)
                if let kb = UInt64(du.stdout.split(separator: "\t").first ?? "") { worktrees[index].sizeBytes = kb << 10 }
            }
        }
        var repo = GitRepo(root: main.path, worktrees: worktrees)
        repo.mainHead = mainHead
        if !mainHead.isEmpty {
            let merged = await Shell.run(git, ["-C", main.path, "branch", "--merged", mainHead, "--format=%(refname:short)"], env: env, timeout: 15)
            if merged.ok { repo.mergedAgentBranches = agentBranches(merged.stdout, checkedOut: Set(worktrees.compactMap(\.branch))) }
        }
        return repo
    }

    /// The repositories behind a list of folders, each one once, in the order given.
    public static func scan(folders: [String], env: [String: String]? = nil, limit: Int = 24) async -> [GitRepo] {
        var repos: [GitRepo] = []
        var covered = Set<String>()
        for folder in folders where repos.count < limit {
            let path = (folder as NSString).standardizingPath
            guard !path.isEmpty, path != "/", path != NSHomeDirectory(), !covered.contains(path),
                  FileManager.default.fileExists(atPath: path) else { continue }
            covered.insert(path)
            guard let repo = await repo(containing: path, env: env) else { continue }
            guard !repos.contains(where: { $0.root == repo.root }) else { continue }
            for worktree in repo.worktrees { covered.insert(worktree.path) }
            repos.append(repo)
        }
        return repos
    }

    /// The worktree a folder is in: the deepest one that contains it.
    public static func worktree(of folder: String, in repos: [GitRepo]) -> GitWorktree? {
        let path = (folder as NSString).standardizingPath
        return repos.flatMap(\.worktrees)
            .filter { path == $0.path || path.hasPrefix($0.path + "/") }
            .max { $0.path.count < $1.path.count }
    }

    /// Removes an extra worktree. Git refuses when it holds uncommitted work; that answer is returned as is.
    /// Git does not mind commits main lacks, so those are refused here unless `force` says the person accepts losing them.
    public static func remove(_ worktree: GitWorktree, from repo: GitRepo, env: [String: String]? = nil, force: Bool = false) async -> ShellResult {
        if worktree.missing { return await Shell.run(git, ["-C", repo.root, "worktree", "prune"], env: env, timeout: 20) }
        if worktree.unmergedCommits > 0, !force {
            return ShellResult(status: 1, stdout: "", stderr: "\(worktree.unmergedCommits) commit(s) not in \(repo.main?.branch ?? "main")", timedOut: false)
        }
        return await Shell.run(git, ["-C", repo.root, "worktree", "remove", worktree.path], env: env, timeout: 60)
    }

    /// Removes every extra worktree that is synced with main, idle and unattended. Returns what was removed and what git refused.
    public static func removeSynced(in repo: GitRepo, attended: Set<String> = [], env: [String: String]? = nil) async -> (removed: [GitWorktree], refused: [(GitWorktree, String)]) {
        var removed: [GitWorktree] = [], refused: [(GitWorktree, String)] = []
        for tree in repo.syncedWorktrees where !attended.contains(tree.path) {
            let result = await remove(tree, from: repo, env: env)
            if result.ok { removed.append(tree) } else { refused.append((tree, result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))) }
        }
        // Their agent branches go too: everything on them is in main, and `branch -d` refuses otherwise.
        let branches = removed.compactMap(\.branch).filter { branch in agentBranchPrefixes.contains { branch.hasPrefix($0) } }
        _ = await deleteBranches(branches, in: repo, env: env)
        return (removed, refused)
    }
}
