import Foundation

/// Which brain answers the copilot.
public enum AIProvider: String, Codable, CaseIterable, Sendable {
    case claudeCode, codex, gemini, openAI

    public var title: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .gemini: return "Gemini CLI"
        case .openAI: return "OpenAI API"
        }
    }

    public var detail: String {
        switch self {
        case .claudeCode: return L("Usa tu sesión de Claude Code. Sin API key.")
        case .codex: return L("Usa tu sesión de Codex. Sin API key.")
        case .gemini: return L("Usa tu sesión de Gemini CLI. Sin API key.")
        case .openAI: return L("Llama a la API con tu propia key.")
        }
    }

    public var binary: String? {
        switch self {
        case .claudeCode: return "claude"
        case .codex: return "codex"
        case .gemini: return "gemini"
        case .openAI: return nil
        }
    }
}

/// Common interface for every backend (local agent CLIs or an HTTP API).
public protocol AIBackend: Sendable {
    func diagnose(snapshotJSON: String, focus: String?) async throws -> AIDiagnosis
    func streamChat(history: [AIChatTurn], snapshotJSON: String) -> AsyncThrowingStream<String, Error>
    /// One structured response following a JSON schema (used by the agent loop).
    func structured(instructions: String, prompt: String, schemaJSON: String) async throws -> Data
}

extension OpenAIClient: AIBackend {}

public enum AgentEngineError: LocalizedError {
    case notInstalled(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let name): return L("No encuentro '%@' instalado. Elige otro motor en Ajustes → IA.", name)
        case .failed(let message): return message
        }
    }
}

/// Runs the locally installed agent CLI headless, with no tools, as the copilot's model.
/// Same idea as editors that embed Claude Code / Codex: the user's own login, no key stored in the app.
public struct AgentCLIBackend: AIBackend {
    public let provider: AIProvider
    public let binaryPath: String
    public let model: String?
    public let instructions: String
    public let environment: [String: String]
    public let workingDirectory: URL
    /// What the call is for, for DevDeck's own usage ledger: "copilot" or "automatic".
    public var purpose = "copilot"

    private func record(_ usage: [String: Any]?) {
        OwnUsage.shared.record(purpose: purpose, model: "\(provider.title) · \(model ?? "default")", tokens: OwnUsage.tokens(fromUsage: usage))
    }

    public init(provider: AIProvider, binaryPath: String, model: String?, instructions: String,
                environment: [String: String], workingDirectory: URL) {
        self.provider = provider
        self.binaryPath = binaryPath
        self.model = (model?.isEmpty ?? true) || model == "default" ? nil : model
        self.instructions = instructions
        var env = environment
        // Never let a parent agent session leak into the child CLI.
        for key in env.keys where key.hasPrefix("CLAUDECODE") || key.hasPrefix("CLAUDE_CODE_") || key.hasPrefix("CODEX_") { env[key] = nil }
        self.environment = env
        self.workingDirectory = workingDirectory
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
    }

    static let schemaJSON: String = {
        let data = (try? JSONSerialization.data(withJSONObject: OpenAIClient.diagnosisSchema, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }()

    // MARK: Diagnose

    public func diagnose(snapshotJSON: String, focus: String?) async throws -> AIDiagnosis {
        var prompt = "Snapshot del sistema:\n\(snapshotJSON)\n\n"
        prompt += focus.map { "Pregunta concreta del usuario: \($0)" } ?? "Diagnostica el estado actual y propone acciones si hacen falta."
        switch provider {
        case .claudeCode:
            var args = ["-p", prompt, "--output-format", "json", "--json-schema", Self.schemaJSON, "--system-prompt", instructions]
            args += claudeSafetyArgs
            let result = try await run(args)
            guard let obj = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] else {
                throw AgentEngineError.failed(L("Claude Code devolvió una respuesta no válida: %@", String(result.prefix(200))))
            }
            record(obj["usage"] as? [String: Any])
            if (obj["is_error"] as? Bool) == true { throw AgentEngineError.failed((obj["result"] as? String) ?? L("Claude Code falló")) }
            if let structured = obj["structured_output"], let data = try? JSONSerialization.data(withJSONObject: structured) {
                return try JSONDecoder().decode(AIDiagnosis.self, from: data)
            }
            return try decodeLoose((obj["result"] as? String) ?? "")
        case .codex:
            let schemaURL = workingDirectory.appendingPathComponent("diagnosis-schema.json")
            try Self.schemaJSON.write(to: schemaURL, atomically: true, encoding: .utf8)
            let args = codexArgs + ["--output-schema", schemaURL.path, instructions + "\n\n" + prompt]
            return try decodeLoose(codexMessage(from: try await run(args)))
        case .gemini:
            let schema = "\n\nResponde solo con un objeto JSON que siga este JSON Schema, sin texto alrededor:\n" + Self.schemaJSON
            return try decodeLoose(try await gemini(prompt + schema))
        case .openAI:
            throw AgentEngineError.failed(L("Motor incorrecto"))
        }
    }

    public func structured(instructions: String, prompt: String, schemaJSON: String) async throws -> Data {
        switch provider {
        case .claudeCode:
            let args = ["-p", prompt, "--output-format", "json", "--json-schema", schemaJSON, "--system-prompt", instructions] + claudeSafetyArgs
            let result = try await run(args)
            guard let obj = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] else {
                throw AgentEngineError.failed(L("Claude Code devolvió una respuesta no válida"))
            }
            record(obj["usage"] as? [String: Any])
            if (obj["is_error"] as? Bool) == true { throw AgentEngineError.failed((obj["result"] as? String) ?? L("Claude Code falló")) }
            if let structured = obj["structured_output"], let data = try? JSONSerialization.data(withJSONObject: structured) { return data }
            return Data(Self.jsonBody((obj["result"] as? String) ?? "").utf8)
        case .codex:
            let schemaURL = workingDirectory.appendingPathComponent("step-schema.json")
            try schemaJSON.write(to: schemaURL, atomically: true, encoding: .utf8)
            let output = try await run(codexArgs + ["--output-schema", schemaURL.path, instructions + "\n\n" + prompt])
            return Data(Self.jsonBody(codexMessage(from: output)).utf8)
        case .gemini:
            let schema = "\n\nResponde solo con un objeto JSON que siga este JSON Schema, sin texto alrededor:\n" + schemaJSON
            return Data(Self.jsonBody(try await gemini(prompt + schema, instructions: instructions)).utf8)
        case .openAI:
            throw AgentEngineError.failed(L("Motor incorrecto"))
        }
    }

    static func jsonBody(_ text: String) -> String {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") else { return text }
        return String(text[start...end])
    }

    private func decodeLoose(_ text: String) throws -> AIDiagnosis {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}") { body = String(body[start...end]) }
        do { return try JSONDecoder().decode(AIDiagnosis.self, from: Data(body.utf8)) }
        catch { throw AgentEngineError.failed(L("No pude interpretar la respuesta de %@: %@", provider.title, String(text.prefix(160)))) }
    }

    // MARK: Chat

    public func streamChat(history: [AIChatTurn], snapshotJSON: String) -> AsyncThrowingStream<String, Error> {
        var prompt = "Snapshot actual del sistema (contexto, no lo repitas):\n\(snapshotJSON)\n\n"
        for turn in history.suffix(12) { prompt += (turn.role == "user" ? "Usuario: " : "Asistente: ") + turn.text + "\n\n" }
        prompt += "Responde al último mensaje del usuario en texto (markdown simple), breve y accionable."
        let finalPrompt = prompt
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch provider {
                    case .claudeCode:
                        let args = ["-p", finalPrompt, "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                                    "--system-prompt", instructions] + claudeSafetyArgs
                        var sawDelta = false
                        try await stream(args) { line in
                            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return }
                            switch obj["type"] as? String {
                            case "stream_event":
                                if let event = obj["event"] as? [String: Any], (event["type"] as? String) == "content_block_delta",
                                   let delta = event["delta"] as? [String: Any], let text = delta["text"] as? String {
                                    sawDelta = true
                                    continuation.yield(text)
                                }
                            case "result":
                                record(obj["usage"] as? [String: Any])
                                if (obj["is_error"] as? Bool) == true {
                                    continuation.yield("\n⚠️ " + ((obj["result"] as? String) ?? L("Claude Code falló")))
                                } else if !sawDelta, let text = obj["result"] as? String {
                                    continuation.yield(text)
                                }
                            default: break
                            }
                        }
                    case .codex:
                        let output = try await run(codexArgs + [instructions + "\n\n" + finalPrompt])
                        continuation.yield(codexMessage(from: output))
                    case .gemini:
                        continuation.yield(try await gemini(finalPrompt))
                    case .openAI:
                        break
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: CLI plumbing

    /// No tools, no MCP servers, no user hooks/plugins, nothing written to the session history.
    private var claudeSafetyArgs: [String] {
        var args = ["--tools", "", "--no-session-persistence", "--strict-mcp-config", "--setting-sources", ""]
        if let model { args += ["--model", model] }
        return args
    }

    private var codexArgs: [String] {
        var args = ["exec", "--json", "--ephemeral", "--skip-git-repo-check", "-s", "read-only", "--color", "never"]
        if let model { args += ["-m", model] }
        return args
    }

    /// One headless Gemini CLI run: read-only (plan mode), no extensions or MCP servers, the instructions as its system prompt.
    /// Returns the answer text. A Gemini CLI that is not signed in says so instead of waiting for a browser.
    private func gemini(_ prompt: String, instructions: String? = nil) async throws -> String {
        let system = workingDirectory.appendingPathComponent("gemini-system.md")
        try (instructions ?? self.instructions).write(to: system, atomically: true, encoding: .utf8)
        var args = ["-p", prompt, "-o", "json", "--approval-mode", "plan", "--skip-trust", "-e", "none", "--allowed-mcp-server-names", "none"]
        if let model { args += ["-m", model] }
        var env = environment
        env["GEMINI_SYSTEM_MD"] = system.path
        // Without a login it would offer to open a browser and wait; this makes it fail at once with a message instead.
        env["NO_BROWSER"] = "true"
        let result = await Shell.run(binaryPath, args, cwd: workingDirectory.path, env: env, timeout: 180)
        let output = result.stdout + "\n" + result.stderr
        if Self.geminiNeedsLogin(output) { throw AgentEngineError.failed(L("Gemini CLI necesita iniciar sesión: abre Terminal, ejecuta “gemini” y entra con tu cuenta de Google.")) }
        if result.timedOut { throw AgentEngineError.failed(L("%@ tardó demasiado en responder", provider.title)) }
        let parsed = Self.geminiAnswer(result.stdout)
        if let usage = parsed.usage { record(usage) }
        if let error = parsed.error { throw AgentEngineError.failed(L("%@ falló: %@", provider.title, error)) }
        guard let answer = parsed.text else {
            throw AgentEngineError.failed(L("%@ falló (%@): %@", provider.title, "\(result.status)", String(output.suffix(300))))
        }
        return answer
    }

    /// Gemini CLI asks to open a browser (and waits) when it has no valid login.
    static func geminiNeedsLogin(_ output: String) -> Bool {
        let text = output.lowercased()
        return text.contains("manual authorization is required") || text.contains("opening authentication page") || text.contains("please set an auth method")
            || text.contains("waiting for auth") || text.contains("login required")
    }

    /// `gemini -o json` → `{"response": "...", "stats": {"models": {name: {"tokens": {...}}}}, "error": {"message": "..."}}`.
    static func geminiAnswer(_ stdout: String) -> (text: String?, error: String?, usage: [String: Any]?) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(jsonBody(stdout).utf8)) as? [String: Any] else { return (nil, nil, nil) }
        let error = ((obj["error"] as? [String: Any])?["message"] as? String) ?? (obj["error"] as? String)
        var input = 0, output = 0, cached = 0
        for case let model as [String: Any] in ((obj["stats"] as? [String: Any])?["models"] as? [String: Any])?.values ?? [String: Any]().values {
            let tokens = model["tokens"] as? [String: Any] ?? [:]
            input += (tokens["prompt"] as? NSNumber)?.intValue ?? 0
            output += ((tokens["candidates"] as? NSNumber)?.intValue ?? 0) + ((tokens["thoughts"] as? NSNumber)?.intValue ?? 0)
            cached += (tokens["cached"] as? NSNumber)?.intValue ?? 0
        }
        let usage: [String: Any]? = input + output > 0 ? ["input_tokens": input, "output_tokens": output, "cached_input_tokens": cached] : nil
        return (obj["response"] as? String, error, usage)
    }

    /// Last `agent_message` of a `codex exec --json` run.
    private func codexMessage(from output: String) -> String {
        var message = ""
        var failure: String?
        for line in output.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let item = obj["item"] as? [String: Any], (item["type"] as? String) == "agent_message", let text = item["text"] as? String {
                message = text
            }
            if (obj["type"] as? String) == "turn.completed" { record(obj["usage"] as? [String: Any]) }
            if (obj["type"] as? String) == "turn.failed" || (obj["type"] as? String) == "error" {
                failure = ((obj["error"] as? [String: Any])?["message"] as? String) ?? (obj["message"] as? String)
            }
        }
        return message.isEmpty ? "⚠️ " + (failure ?? L("Codex no devolvió respuesta")) : message
    }

    private func makeProcess(_ args: [String]) -> (Process, Pipe, Pipe) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = args
        process.environment = environment
        process.currentDirectoryURL = workingDirectory
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        return (process, out, err)
    }

    private func run(_ args: [String], timeout: TimeInterval = 180) async throws -> String {
        let result = await Shell.run(binaryPath, args, cwd: workingDirectory.path, env: environment, timeout: timeout)
        if result.timedOut { throw AgentEngineError.failed(L("%@ tardó demasiado en responder", provider.title)) }
        if result.stdout.isEmpty && result.status != 0 {
            throw AgentEngineError.failed(L("%@ falló (%@): %@", provider.title, "\(result.status)", String(result.stderr.suffix(300))))
        }
        return result.stdout
    }

    private func stream(_ args: [String], onLine: (String) -> Void) async throws {
        let (process, out, err) = makeProcess(args)
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        try await withTaskCancellationHandler {
            for try await line in out.fileHandleForReading.bytes.lines { onLine(line) }
        } onCancel: {
            process.terminate()
        }
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(decoding: err.fileHandleForReading.availableData, as: UTF8.self)
            if !message.isEmpty { throw AgentEngineError.failed(L("%@ falló: %@", provider.title, String(message.suffix(300)))) }
        }
    }
}

public enum AIEngine {
    /// Providers that can work right now on this machine.
    public static func available(env: [String: String], store: JSONStore, config: AIConfig) -> [AIProvider] {
        AIProvider.allCases.filter { provider in
            if let binary = provider.binary { return LoginEnvironment.which(binary, env: env) != nil }
            return AIKeyProvider.key(config: config, store: store) != nil
        }
    }

    public static func backend(config: AIConfig, store: JSONStore, env: [String: String], purpose: String = "copilot") throws -> AIBackend {
        let instructions = OpenAIClient(config: config, apiKey: "").instructions
        switch config.provider {
        case .openAI:
            guard let key = AIKeyProvider.key(config: config, store: store) else { throw AIError.missingKey }
            var client = OpenAIClient(config: config, apiKey: key)
            client.purpose = purpose
            return client
        case .claudeCode, .codex, .gemini:
            let name = config.provider.binary ?? ""
            guard let path = LoginEnvironment.which(name, env: env) else { throw AgentEngineError.notInstalled(name) }
            let model = config.provider == .claudeCode ? config.claudeModel : config.provider == .codex ? config.codexModel : config.geminiModel
            var backend = AgentCLIBackend(provider: config.provider, binaryPath: path,
                                          model: model,
                                          instructions: instructions, environment: env,
                                          workingDirectory: store.directory.appendingPathComponent("agent-cwd", isDirectory: true))
            backend.purpose = purpose
            return backend
        }
    }
}
