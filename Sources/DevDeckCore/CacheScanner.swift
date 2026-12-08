import Foundation

public enum CacheKind: String, Codable, Sendable, CaseIterable {
    case buildCache, dependencies, buildOutput, virtualEnv, toolCache, agentData, appData

    public var title: String {
        switch self {
        case .buildCache: return L("Caché de build")
        case .dependencies: return L("Dependencias")
        case .buildOutput: return L("Salida de build")
        case .virtualEnv: return L("Entorno virtual")
        case .toolCache: return L("Caché de herramienta")
        case .agentData: return L("Datos de agentes")
        case .appData: return L("Datos de apps")
        }
    }
}

public enum CleanMethod: Codable, Sendable, Hashable {
    case deleteDirectory
    case deleteContents
    case command([String])
    case deleteFilesOlderThan(days: Int, extensions: [String])
    /// Removes the folders and files `depth` levels down (1 = direct children) that nothing touched in `days` days.
    /// For folders, the newest file inside counts, so one still being written to stays. `prefix`: only names that start with it.
    case deleteStale(days: Int, depth: Int, prefix: String? = nil)
}

public struct CacheEntry: Identifiable, Codable, Sendable, Hashable {
    public var id: String { path }
    public let path: String
    public let label: String
    public let kind: CacheKind
    public var sizeBytes: UInt64
    public let projectRoot: String?
    public let note: String
    public let regenerate: String
    public let method: CleanMethod
    /// Regenerable without losing work (safe for automation).
    public let safe: Bool

    public var relativePath: String {
        guard let root = projectRoot, path.hasPrefix(root) else { return Fmt.tilde(path) }
        let rel = path.dropFirst(root.count)
        return rel.isEmpty ? "." : String(rel.dropFirst())
    }
}

public enum CacheScanner {
    struct Pattern {
        let name: String
        let kind: CacheKind
        let note: String
        let safe: Bool
        let requires: [String]   // sibling files that must exist (any)
    }

    static let patterns: [Pattern] = [
        Pattern(name: ".next", kind: .buildCache, note: "Build y caché de Next.js", safe: true, requires: []),
        Pattern(name: ".turbo", kind: .buildCache, note: "Caché de Turborepo", safe: true, requires: []),
        Pattern(name: ".vite", kind: .buildCache, note: "Caché de Vite", safe: true, requires: []),
        Pattern(name: ".parcel-cache", kind: .buildCache, note: "Caché de Parcel", safe: true, requires: []),
        Pattern(name: ".svelte-kit", kind: .buildCache, note: "Build de SvelteKit", safe: true, requires: []),
        Pattern(name: ".nuxt", kind: .buildCache, note: "Build de Nuxt", safe: true, requires: []),
        Pattern(name: ".output", kind: .buildOutput, note: "Salida de Nitro/Nuxt", safe: true, requires: ["package.json"]),
        Pattern(name: ".angular", kind: .buildCache, note: "Caché de Angular", safe: true, requires: []),
        Pattern(name: ".expo", kind: .buildCache, note: "Caché de Expo", safe: true, requires: []),
        Pattern(name: ".astro", kind: .buildCache, note: "Caché de Astro", safe: true, requires: []),
        Pattern(name: ".docusaurus", kind: .buildCache, note: "Caché de Docusaurus", safe: true, requires: []),
        Pattern(name: ".wrangler", kind: .buildCache, note: "Estado local de Wrangler", safe: false, requires: []),
        Pattern(name: "storybook-static", kind: .buildOutput, note: "Build de Storybook", safe: true, requires: []),
        Pattern(name: "coverage", kind: .buildOutput, note: "Reportes de cobertura", safe: true, requires: ["package.json"]),
        Pattern(name: ".pytest_cache", kind: .buildCache, note: "Caché de pytest", safe: true, requires: []),
        Pattern(name: ".mypy_cache", kind: .buildCache, note: "Caché de mypy", safe: true, requires: []),
        Pattern(name: ".ruff_cache", kind: .buildCache, note: "Caché de ruff", safe: true, requires: []),
        Pattern(name: "dist", kind: .buildOutput, note: "Salida de build", safe: false, requires: ["package.json"]),
        Pattern(name: "target", kind: .buildCache, note: "Build de Rust (cargo)", safe: true, requires: ["Cargo.toml"]),
        Pattern(name: ".gradle", kind: .buildCache, note: "Caché de Gradle", safe: true, requires: []),
        Pattern(name: ".dart_tool", kind: .buildCache, note: "Caché de Dart y Flutter", safe: true, requires: ["pubspec.yaml"]),
        Pattern(name: "build", kind: .buildOutput, note: "Salida de build de Flutter", safe: true, requires: ["pubspec.yaml"]),
        Pattern(name: "Pods", kind: .dependencies, note: "Dependencias de CocoaPods", safe: false, requires: ["Podfile"]),
        Pattern(name: "node_modules", kind: .dependencies, note: "Dependencias instaladas", safe: false, requires: ["package.json"]),
        Pattern(name: ".venv", kind: .virtualEnv, note: "Entorno virtual de Python", safe: false, requires: []),
        Pattern(name: "venv", kind: .virtualEnv, note: "Entorno virtual de Python", safe: false, requires: ["requirements.txt", "pyproject.toml"]),
    ]

    static let byName: [String: Pattern] = Dictionary(uniqueKeysWithValues: patterns.map { ($0.name, $0) })
    static let neverDescend: Set<String> = Set(patterns.map(\.name)).union([".git", "Pods", "DerivedData", "__pycache__", ".worktrees"])

    /// Finds cache directories inside a project (monorepo-aware, depth-limited).
    public static func findCaches(projectRoot: String, maxDepth: Int = 4) -> [(path: String, pattern: String)] {
        let fm = FileManager.default
        var out: [(String, String)] = []
        var queue: [(String, Int)] = [(projectRoot, 0)]
        while !queue.isEmpty {
            let (dir, depth) = queue.removeFirst()
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            let itemSet = Set(items)
            for item in items {
                let path = dir + "/" + item
                if let pattern = byName[item] {
                    if pattern.requires.isEmpty || pattern.requires.contains(where: itemSet.contains) {
                        var isDir: ObjCBool = false
                        if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { out.append((path, item)) }
                    }
                    continue
                }
                guard depth < maxDepth, !neverDescend.contains(item) else { continue }
                if item.hasPrefix(".") { continue }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
                if (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
                queue.append((path, depth + 1))
            }
        }
        return out
    }

    public static func regenerateHint(for pattern: String, dir: String, projectRoot: String) -> String {
        switch pattern {
        case "node_modules":
            let pm = PackageScripts.packageManager(dir: dir, projectRoot: projectRoot)
            return pm == "npm" ? "npm ci" : "\(pm) install"
        case ".venv", "venv": return "uv sync / pip install -r requirements.txt"
        case "target": return "cargo build"
        case ".dart_tool": return "flutter pub get"
        case "build" where FileManager.default.fileExists(atPath: dir + "/pubspec.yaml"): return "flutter build / flutter run"
        case "Pods": return "pod install"
        case "dist", ".output", "storybook-static", "coverage": return "Se vuelve a generar con el build"
        default: return "Se regenera solo en el próximo dev/build"
        }
    }

    /// Size on disk in bytes (du is far faster than walking node_modules from Swift).
    public static func size(of path: String) async -> UInt64 {
        let r = await Shell.run("/usr/bin/du", ["-sk", path], timeout: 120)
        guard let kb = r.stdout.split(whereSeparator: { $0 == "\t" || $0 == " " }).first.flatMap({ UInt64($0) }) else { return 0 }
        return kb * 1024
    }

    /// How Claude Code names a project's folder under `~/.claude/projects` and `/tmp/claude-<uid>`: the path with every
    /// character that is not a letter or digit turned into "-".
    public static func claudeProjectKey(_ root: String) -> String {
        String(root.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// Claude Code's scratch folder: one folder per project, one per session inside, with what the agent's tools wrote.
    public static var claudeTemp: String { "/tmp/claude-\(getuid())" }

    /// What the agents keep about one project outside its folder: transcripts and scratch files.
    public static func agentFolders(for project: ProjectIdentity) -> [GlobalDefinition] {
        let key = claudeProjectKey(project.root)
        return [
            .init(path: "\(NSHomeDirectory())/.claude/projects/\(key)", label: "Claude Code — transcripts", kind: .agentData,
                  note: "Historial de sesiones de Claude Code en este proyecto; borra las de más de 14 días", regenerate: "No se regenera (historial)",
                  method: .deleteFilesOlderThan(days: 14, extensions: ["jsonl"]), safe: false),
            .init(path: "\(claudeTemp)/\(key)", label: "Claude Code — temporales", kind: .agentData,
                  note: "Carpeta de trabajo de cada sesión de Claude Code (archivos intermedios, capturas, logs); borra las sesiones de más de 1 día",
                  regenerate: "Se crea sola en cada sesión", method: .deleteStale(days: 1, depth: 1), safe: true),
        ]
    }

    public static func scanProject(_ project: ProjectIdentity) async -> [CacheEntry] {
        let found = findCaches(projectRoot: project.root)
        var entries: [CacheEntry] = []
        for def in agentFolders(for: project) where FileManager.default.fileExists(atPath: def.path) {
            let bytes = await size(of: def.path)
            guard bytes > 1_048_576 else { continue }
            entries.append(CacheEntry(path: def.path, label: def.label, kind: def.kind, sizeBytes: bytes, projectRoot: project.root,
                                      note: def.note, regenerate: def.regenerate, method: def.method, safe: def.safe))
        }
        for (path, name) in found {
            guard let pattern = byName[name] else { continue }
            let bytes = await size(of: path)
            guard bytes > 1_048_576 else { continue }  // ignore < 1 MB
            let dir = (path as NSString).deletingLastPathComponent
            entries.append(CacheEntry(path: path, label: name, kind: pattern.kind, sizeBytes: bytes, projectRoot: project.root,
                                      note: pattern.note, regenerate: regenerateHint(for: name, dir: dir, projectRoot: project.root),
                                      method: .deleteDirectory, safe: pattern.safe))
        }
        return entries.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - Global caches

    public struct GlobalDefinition: Sendable {
        let path: String
        let label: String
        let kind: CacheKind
        let note: String
        let regenerate: String
        let method: CleanMethod
        let safe: Bool
    }

    public static var globalDefinitions: [GlobalDefinition] {
        let h = NSHomeDirectory()
        return [
            .init(path: "\(h)/.npm/_cacache", label: "npm", kind: .toolCache, note: "Caché de paquetes npm", regenerate: "Se descarga de nuevo al instalar", method: .command(["npm", "cache", "clean", "--force"]), safe: true),
            .init(path: "\(h)/Library/pnpm/store", label: "pnpm store", kind: .toolCache, note: "Store global de pnpm (prune quita lo que ningún proyecto usa)", regenerate: "pnpm install", method: .command(["pnpm", "store", "prune"]), safe: true),
            .init(path: "\(h)/Library/Caches/pnpm", label: "pnpm (metadata)", kind: .toolCache, note: "Metadata de pnpm", regenerate: "Automático", method: .deleteContents, safe: true),
            .init(path: "\(h)/.bun/install/cache", label: "Bun", kind: .toolCache, note: "Caché de paquetes de Bun", regenerate: "bun install", method: .command(["bun", "pm", "cache", "rm"]), safe: true),
            .init(path: "\(h)/Library/Caches/Yarn", label: "Yarn", kind: .toolCache, note: "Caché de Yarn", regenerate: "yarn install", method: .deleteContents, safe: true),
            .init(path: "\(h)/.cache/uv", label: "uv", kind: .toolCache, note: "Caché de uv (Python)", regenerate: "uv sync", method: .command(["uv", "cache", "clean"]), safe: true),
            .init(path: "\(h)/Library/Caches/pip", label: "pip", kind: .toolCache, note: "Caché de pip", regenerate: "pip install", method: .deleteContents, safe: true),
            .init(path: "\(h)/Library/Caches/Homebrew", label: "Homebrew", kind: .toolCache, note: "Descargas viejas de Homebrew", regenerate: "brew install", method: .command(["brew", "cleanup", "-s", "--prune=all"]), safe: true),
            .init(path: "\(h)/Library/Caches/node-gyp", label: "node-gyp", kind: .toolCache, note: "Headers de Node para módulos nativos", regenerate: "Automático", method: .deleteContents, safe: true),
            .init(path: "\(h)/Library/Caches/go-build", label: "Go build", kind: .toolCache, note: "Caché de compilación de Go", regenerate: "go build", method: .deleteContents, safe: true),
            .init(path: "\(h)/.cargo/registry", label: "Cargo registry", kind: .toolCache, note: "Crates descargados", regenerate: "cargo build", method: .deleteContents, safe: true),
            .init(path: "\(h)/.gradle/caches", label: "Gradle", kind: .toolCache, note: "Caché de Gradle", regenerate: "Gradle build", method: .deleteContents, safe: true),
            .init(path: "\(h)/Library/Developer/Xcode/DerivedData", label: "Xcode DerivedData", kind: .toolCache, note: "Builds intermedios de Xcode", regenerate: "Rebuild en Xcode", method: .deleteContents, safe: true),
            .init(path: "\(h)/Library/Caches/ms-playwright", label: "Playwright", kind: .toolCache, note: "Navegadores de Playwright", regenerate: "npx playwright install", method: .deleteContents, safe: true),
            .init(path: "\(h)/.cache/puppeteer", label: "Puppeteer", kind: .toolCache, note: "Navegadores de Puppeteer", regenerate: "Se descarga al usarlo", method: .deleteContents, safe: true),
            .init(path: "\(h)/.cache/huggingface", label: "Hugging Face", kind: .toolCache, note: "Modelos descargados (pesados de volver a bajar)", regenerate: "Se descargan de nuevo", method: .deleteContents, safe: false),
            .init(path: "\(h)/.claude/projects", label: "Claude Code — transcripts", kind: .agentData, note: "Historial de sesiones; borra las de más de 14 días", regenerate: "No se regenera (historial)", method: .deleteFilesOlderThan(days: 14, extensions: ["jsonl"]), safe: false),
            .init(path: "\(h)/.codex/sessions", label: "Codex — sesiones", kind: .agentData, note: "Historial de Codex; borra las de más de 14 días", regenerate: "No se regenera (historial)", method: .deleteFilesOlderThan(days: 14, extensions: ["jsonl"]), safe: false),
            .init(path: claudeTemp, label: "Claude Code — temporales", kind: .agentData, note: "Carpeta de trabajo de las sesiones de Claude Code, por proyecto; borra las sesiones de más de 1 día", regenerate: "Se crea sola en cada sesión", method: .deleteStale(days: 1, depth: 2), safe: true),
            .init(path: "\(h)/.claude/file-history", label: "Claude Code — copias de archivos", kind: .agentData, note: "Copias que Claude Code guarda de cada archivo antes de editarlo, para deshacer; borra las de más de 14 días", regenerate: "Se crean al editar", method: .deleteStale(days: 14, depth: 1), safe: true),
            .init(path: "\(h)/.claude/shell-snapshots", label: "Claude Code — snapshots de shell", kind: .agentData, note: "Copia del entorno de shell de cada sesión; las de sesiones cerradas sobran", regenerate: "Se crea al abrir una sesión", method: .deleteStale(days: 2, depth: 1), safe: true),
            .init(path: "\(h)/.claude/debug", label: "Claude Code — logs de depuración", kind: .agentData, note: "Logs de depuración de Claude Code", regenerate: "—", method: .deleteStale(days: 7, depth: 1), safe: true),
            .init(path: "\(h)/.claude/paste-cache", label: "Claude Code — pegados", kind: .agentData, note: "Textos e imágenes pegados en sesiones", regenerate: "—", method: .deleteStale(days: 7, depth: 1), safe: true),
            .init(path: "\(h)/.codex/shell_snapshots", label: "Codex — snapshots de shell", kind: .agentData, note: "Copia del entorno de shell de cada sesión de Codex", regenerate: "Se crea al abrir una sesión", method: .deleteStale(days: 2, depth: 1), safe: true),
            .init(path: "\(h)/.codex/tmp", label: "Codex — temporales", kind: .agentData, note: "Archivos temporales de Codex", regenerate: "Se crean solos", method: .deleteStale(days: 1, depth: 1), safe: true),
            .init(path: "\(h)/.codex/.tmp", label: "Codex — copias temporales de repos", kind: .agentData, note: "Copias de repositorios que Codex clona para trabajar (git-…); borra las de más de 1 día", regenerate: "Se crean solas", method: .deleteStale(days: 1, depth: 1, prefix: "git-"), safe: true),
            .init(path: "\(h)/.codex/cache", label: "Codex — caché", kind: .agentData, note: "Caché de apps y plugins de Codex", regenerate: "Automático", method: .deleteContents, safe: true),
            .init(path: "\(h)/.codex/log", label: "Codex — logs", kind: .agentData, note: "Logs de Codex", regenerate: "—", method: .deleteStale(days: 7, depth: 1), safe: true),
            .init(path: "\(h)/.gemini/tmp", label: "Gemini — temporales", kind: .agentData, note: "Archivos temporales de Gemini CLI", regenerate: "Se crean solos", method: .deleteStale(days: 1, depth: 1), safe: true),
            .init(path: "\(h)/Library/Application Support/Antigravity/Cache", label: "Antigravity — caché web", kind: .agentData, note: "Caché web de la app de Antigravity", regenerate: "Automático", method: .deleteContents, safe: true),
            .init(path: "\(h)/Library/Application Support/Antigravity/CachedData", label: "Antigravity — código compilado", kind: .agentData, note: "Código que Antigravity compila al abrirse; lo vuelve a generar", regenerate: "Automático", method: .deleteContents, safe: true),
            .init(path: "\(h)/Library/Caches/com.google.antigravity", label: "Antigravity — actualización descargada", kind: .agentData, note: "Versión nueva de Antigravity ya descargada, a la espera de instalarse", regenerate: "Se descarga de nuevo", method: .deleteContents, safe: false),
            .init(path: "\(h)/.gemini/antigravity-browser-profile/Default/Cache", label: "Antigravity — caché del navegador", kind: .agentData, note: "Caché web del navegador de Antigravity (Gemini); las sesiones iniciadas se conservan", regenerate: "Automático", method: .deleteContents, safe: true),
            .init(path: "\(h)/.gemini/antigravity-browser-profile/Default/Code Cache", label: "Antigravity — caché de código", kind: .agentData, note: "Caché de scripts del navegador de Antigravity", regenerate: "Automático", method: .deleteContents, safe: true),
            .init(path: "\(h)/.local/share/devin/cli/logs", label: "Devin — logs", kind: .agentData, note: "Logs del CLI de Devin", regenerate: "—", method: .deleteContents, safe: true),
            .init(path: "\(h)/Library/Application Support/Devin/logs", label: "Devin (app) — logs", kind: .agentData, note: "Logs de la app Devin", regenerate: "—", method: .deleteContents, safe: true),
            .init(path: "\(h)/Library/Application Support/Devin/CachedData", label: "Devin (app) — caché", kind: .agentData, note: "Caché de la app Devin", regenerate: "Automático", method: .deleteContents, safe: true),
            .init(path: "\(h)/.Trash", label: "Papelera", kind: .appData, note: "Archivos en la papelera", regenerate: "No se recupera", method: .deleteContents, safe: false),
        ]
    }

    public static func scanGlobal() async -> [CacheEntry] {
        var entries: [CacheEntry] = []
        for def in globalDefinitions where FileManager.default.fileExists(atPath: def.path) {
            let bytes = await size(of: def.path)
            guard bytes > 10 * 1_048_576 else { continue }
            entries.append(CacheEntry(path: def.path, label: def.label, kind: def.kind, sizeBytes: bytes, projectRoot: nil,
                                      note: def.note, regenerate: def.regenerate, method: def.method, safe: def.safe))
        }
        return entries.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Performs the cleanup. Returns a human summary.
    public static func clean(_ entry: CacheEntry, env: [String: String]) async -> String {
        let fm = FileManager.default
        switch entry.method {
        case .deleteDirectory:
            do { try fm.removeItem(atPath: entry.path); return L("Borrado %@ (%@)", L(entry.label), Fmt.bytes(entry.sizeBytes)) }
            catch { return L("No se pudo borrar %@: %@", L(entry.label), error.localizedDescription) }
        case .deleteContents:
            let items = (try? fm.contentsOfDirectory(atPath: entry.path)) ?? []
            var failures = 0
            for item in items { do { try fm.removeItem(atPath: entry.path + "/" + item) } catch { failures += 1 } }
            return failures == 0 ? L("Vaciado %@", L(entry.label)) : L("Vaciado %@ con %@ errores", L(entry.label), "\(failures)")
        case .command(let argv):
            guard let exe = LoginEnvironment.which(argv[0], env: env) else { return L("No encuentro '%@' para limpiar %@", argv[0], L(entry.label)) }
            let r = await Shell.run(exe, Array(argv.dropFirst()), env: env, timeout: 600)
            return r.ok ? L("Limpio: %@", L(entry.label)) : L("Falló %@: %@", argv.joined(separator: " "), String(r.stderr.prefix(200)))
        case .deleteFilesOlderThan(let days, let extensions):
            let removed = deleteFiles(in: entry.path, olderThanDays: days, extensions: extensions)
            return L("Borrados %@ archivos de más de %@ días en %@", "\(removed)", "\(days)", L(entry.label))
        case .deleteStale(let days, let depth, let prefix):
            let removed = deleteStaleItems(in: entry.path, olderThanDays: days, depth: depth, prefix: prefix)
            return L("Borrados %@ elementos sin tocar en %@ días en %@", "\(removed)", "\(days)", L(entry.label))
        }
    }

    /// The newest modification date anywhere under `path` (the item itself included).
    static func newestDate(under path: String) -> Date? {
        let fm = FileManager.default
        var newest = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        if let walker = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.contentModificationDateKey]) {
            while let url = walker.nextObject() as? URL {
                if let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, date > newest ?? .distantPast { newest = date }
            }
        }
        return newest
    }

    /// Removes the items `depth` levels under `path` that nothing touched in `days` days. Returns how many went.
    static func deleteStaleItems(in path: String, olderThanDays days: Int, depth: Int, prefix: String? = nil, now: Date = Date()) -> Int {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        var level = [path]
        for _ in 0..<max(depth, 1) {
            level = level.flatMap { dir -> [String] in
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { return [] }
                return ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).map { dir + "/" + $0 }
            }
        }
        var removed = 0
        for item in level where prefix.map({ (item as NSString).lastPathComponent.hasPrefix($0) }) ?? true {
            guard let newest = newestDate(under: item), newest < cutoff else { continue }
            if (try? fm.removeItem(atPath: item)) != nil { removed += 1 }
        }
        return removed
    }

    static func deleteFiles(in path: String, olderThanDays days: Int, extensions: [String]) -> Int {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        var removed = 0
        guard let walker = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { return 0 }
        while let url = walker.nextObject() as? URL {
            guard extensions.contains(url.pathExtension) else { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            if values?.isRegularFile == true, let date = values?.contentModificationDate, date < cutoff,
               (try? fm.removeItem(at: url)) != nil {
                removed += 1
            }
        }
        return removed
    }
}
