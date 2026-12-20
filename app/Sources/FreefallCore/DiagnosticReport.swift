import Foundation

/// "Copy a report": what a person can paste into an issue so a "does not
/// work" report arrives with evidence. It never holds a key, the text of a
/// request, or anything seen on screen:
///
/// - facts are settings and states the app already shows (versions, mode,
///   provider and model name, which grants are on, whether a key is saved);
/// - the last task is its state, mode, step count and duration, never its
///   title (the title is the request);
/// - from the brain logs only an allowlist of line shapes is kept (startup,
///   task status, provider and push-to-talk errors, Python tracebacks), each
///   with keys redacted, quoted text blanked and the home folder shortened.
///   A finished task's summary (model text about the screen) is dropped.
///   Every other line is counted, not copied.
public enum DiagnosticReport {
    public struct Facts: Equatable, Sendable {
        public var appVersion: String
        public var macOS: String
        public var macModel: String
        public var mode: String
        public var captureMode: String
        public var provider: String
        public var model: String
        /// "saved", "missing" or "not-needed".
        public var modelKey: String
        public var brain: String
        public var permissions: InputReadiness.Permissions
        public var lastTask: LastTask?
        /// The problem the app showed last (its own words), if any.
        public var lastProblem: String?

        public init(appVersion: String, macOS: String, macModel: String, mode: String, captureMode: String,
                    provider: String, model: String, modelKey: String, brain: String,
                    permissions: InputReadiness.Permissions, lastTask: LastTask? = nil, lastProblem: String? = nil) {
            self.appVersion = appVersion
            self.macOS = macOS
            self.macModel = macModel
            self.mode = mode
            self.captureMode = captureMode
            self.provider = provider
            self.model = model
            self.modelKey = modelKey
            self.brain = brain
            self.permissions = permissions
            self.lastTask = lastTask
            self.lastProblem = lastProblem
        }
    }

    public struct LastTask: Equatable, Sendable {
        public var state: String
        public var mode: String
        public var steps: Int
        public var seconds: Double

        public init(state: String, mode: String, steps: Int, seconds: Double) {
            self.state = state
            self.mode = mode
            self.steps = steps
            self.seconds = seconds
        }
    }

    /// What the user is told before copying.
    public static let contents = "复制应用和 macOS 版本、模式、模型名称、已开启的权限、"
        + "是否保存了密钥、上一个任务的状态，以及大脑日志中的错误行，用于提交 GitHub 问题单。"
        + "不包含密钥、请求文本和屏幕上看到的任何内容。"

    /// Lines kept from each log, newest last.
    public static let logLines = 200
    static let lineLimit = 300

    /// The report as plain text. `logs` are (file name, contents), current
    /// first. `secrets` are the saved keys, removed wherever they appear.
    public static func text(_ f: Facts, logs: [(name: String, text: String)], secrets: [String],
                            home: String = NSHomeDirectory()) -> String {
        func clean(_ s: String) -> String { scrub(s, secrets: secrets, home: home) }
        var out = ["Freefall 报告（不含密钥、请求文本或屏幕内容）", ""]
        out.append("应用：\(f.appVersion)")
        out.append("macOS：\(f.macOS)")
        out.append("Mac：\(f.macModel)")
        out.append("模式：\(modeName(f.mode))，捕获：\(captureName(f.captureMode))")
        out.append("模型：\(clean(f.provider)) / \(clean(f.model))，密钥：\(modelKeyName(f.modelKey))")
        out.append("大脑：\(clean(f.brain))")
        let p = f.permissions
        out.append("屏幕录制：预检 \(onOff(p.screenRecording))，已收到画面 \(yesNo(p.screenFramesSeen))")
        out.append("辅助功能：\(onOff(p.accessibility))")
        out.append("麦克风：\(microphoneName(p.microphone))")
        if let t = f.lastTask {
            out.append(String(format: "上一个任务：%@，%@模式，%d 个步骤，%.1f 秒",
                              taskStateName(t.state), modeName(t.mode), t.steps, t.seconds))
        }
        if let problem = f.lastProblem { out.append("最近的问题：\(clean(problem))") }
        for log in logs {
            let kept = safeLines(log.text, secrets: secrets, home: home)
            out.append("")
            out.append("--- \(log.name)：保留 \(kept.lines.count) 行，省略 \(kept.left) 行 ---")
            out.append(contentsOf: kept.lines)
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// The allowlisted lines of one log (the last `logLines`), and how many
    /// other lines were left out.
    public static func safeLines(_ text: String, secrets: [String], home: String = NSHomeDirectory(),
                                 limit: Int = logLines) -> (lines: [String], left: Int) {
        var kept: [String] = []
        var left = 0
        var inTraceback = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.hasPrefix("Traceback (most recent call last)") {
                inTraceback = true
                kept.append(line)
                continue
            }
            if inTraceback {
                if line.hasPrefix(" ") || line.hasPrefix("\t") {
                    kept.append(scrub(line, secrets: secrets, home: home))  // frames and source lines
                    continue
                }
                inTraceback = false
                kept.append(scrub(line, secrets: secrets, home: home))  // the exception itself
                continue
            }
            if let safe = allowed(line) {
                kept.append(scrub(safe, secrets: secrets, home: home))
            } else {
                left += 1
            }
        }
        if kept.count > limit {
            left += kept.count - limit
            kept = Array(kept.suffix(limit))
        }
        return (kept, left)
    }

    /// The line to keep (maybe shortened), or nil to leave it out.
    static func allowed(_ line: String) -> String? {
        // "task 3 done: <summary>": the summary is the model's words about
        // the screen. Keep the status only. Other statuses keep their message
        // up to its first ": " ("task 3 stopped: Task stopped"): what follows
        // ("Task stopped: <summary>", an error's echoed body) can carry model
        // or instruction text. A colon inside a word (a model spec such as
        // openai:gpt-6-luna) is not a separator.
        if let m = line.firstMatch(of: #/^task (\S+) (\w+)(?:: (.*))?$/#) {
            let head = "task \(m.1) \(m.2)"
            guard m.2 != "done", let message = m.3.map(String.init) else { return head }
            let first = message.range(of: ": ").map { String(message[..<$0.lowerBound]) } ?? message
            let kept = first.trimmingCharacters(in: .whitespaces)
            return kept.isEmpty ? head : "\(head): \(kept)"
        }
        let prefixes = ["brain listening", "freefall ", "provider ", "push to talk:", "refused ", "Could not ",
                        "WARNING", "ERROR", "error:", "warning:"]
        if prefixes.contains(where: { line.hasPrefix($0) }) { return line }
        if line.firstMatch(of: #/^[A-Za-z_][\w.]*(Error|Exception|Warning|Exit|Interrupt)\b/#) != nil { return line }
        return nil
    }

    /// Keys out, quoted text blanked (a typed line or a title in quotes),
    /// the home folder shortened, one line at most `lineLimit` characters.
    /// Traceback `File "..."` paths keep their path.
    public static func scrub(_ line: String, secrets: [String], home: String = NSHomeDirectory()) -> String {
        var t = BrainLaunch.redact(line, secrets: secrets)
        if !home.isEmpty, home != "/" { t = t.replacingOccurrences(of: home, with: "~") }
        let isFrame = t.trimmingCharacters(in: .whitespaces).hasPrefix("File \"")
        if !isFrame { t = blankQuotes(t) }
        return t.count > lineLimit ? String(t.prefix(lineLimit - 1)) + "…" : t
    }

    /// Quoted text blanked, escaped quotes included (`"a \"b\" c"` is one
    /// string), and an unclosed quote blanks to the end of the line, so a
    /// cut-off typed line never leaks its tail.
    static func blankQuotes(_ line: String) -> String {
        var t = line
        t = t.replacingOccurrences(of: #""(?:[^"\\]|\\.?)*(?:"|$)"#, with: "\"…\"", options: .regularExpression)
        t = t.replacingOccurrences(of: #"“[^”]*(?:”|$)"#, with: "“…”", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(^|[\s(\[=:])'(?:[^'\\]|\\.?)*(?:'|$)"#, with: "$1'…'",
                                   options: .regularExpression)
        return t
    }

    static func onOff(_ b: Bool) -> String { b ? "开" : "关" }
    static func yesNo(_ b: Bool) -> String { b ? "是" : "否" }

    static func modelKeyName(_ key: String) -> String {
        switch key {
        case "saved": return "已保存"
        case "missing": return "缺失"
        case "not-needed": return "无需"
        default: return key
        }
    }

    static func modeName(_ raw: String) -> String {
        switch raw {
        case "dry-run": return "预演"
        case "background": return "后台"
        case "drive": return "接管"
        case "guide": return "引导"
        default: return raw
        }
    }

    static func captureName(_ raw: String) -> String {
        switch raw {
        case "screen": return "屏幕"
        case "app": return "应用"
        default: return raw
        }
    }

    static func taskStateName(_ raw: String) -> String {
        switch raw {
        case "active": return "进行中"
        case "queued": return "排队中"
        case "done": return "已完成"
        case "stopped": return "已停止"
        default: return raw
        }
    }

    static func microphoneName(_ state: InputReadiness.Microphone) -> String {
        switch state {
        case .allowed: return "已允许"
        case .notAsked: return "未询问"
        case .denied: return "已拒绝"
        case .restricted: return "受限"
        }
    }
}
