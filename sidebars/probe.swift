// probe.swift — throwaway field dump for cmux's custom-sidebar DSL.
// Purpose: find out which documented workspace/tab fields actually populate
// for Claude Code sessions, so the real sidebar can be designed against
// data that exists. Open with: cmux sidebar open probe

func str(_ v) -> String {
    return "\(v)"
}

func opt(_ v) -> String {
    return v != nil && "\(v)" != "" ? "\(v)" : "—"
}

let sample = "RUNNING t:1788071914 ctx:17"

// Same extraction the real sidebar uses, run against a known-good string.
func probeToken(_ label: String, _ key: String) -> Int {
    for part in label.split(separator: " ") {
        if part.hasPrefix("\(key):") {
            let kv = part.split(separator: ":")
            if kv.count > 1 {
                return Int(kv[1])
            }
        }
    }
    return 0
}

func line(_ k, _ v) -> some View {
    HStack(alignment: .top, spacing: 4) {
        Text(k)
            .font(.system(size: 9, design: .monospaced))
            .foregroundColor("#7AA2F7")
            .frame(width: 78, alignment: .leading)
        Text(v)
            .font(.system(size: 9, design: .monospaced))
            .foregroundColor(.secondary)
        Spacer(minLength: 0)
    }
}

ScrollView {
    VStack(alignment: .leading, spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
            Text("DSL FIELD PROBE")
                .font(.system(size: 11, design: .monospaced)).bold()
                .foregroundColor("#E0AF68")
            line("clock.epoch", "\(clock.epoch)")
            line("clock.time", "\(clock.time)")
            line("workspaces", "\(workspaceCount)  unread=\(unreadTotal)")
            line("selected", "\(selectedTitle)")
        }
        .padding(6)
        .background("#1a1b26")
        .cornerRadius(6)

        // Does the interpreter support the string->int parsing the real
        // sidebar's timer depends on? If "Int" below is not 42, or "token" is
        // not 1788071914, the timer cannot work and the encoding must change.
        VStack(alignment: .leading, spacing: 2) {
            Text("PARSE SELF-TEST")
                .font(.system(size: 11, design: .monospaced)).bold()
                .foregroundColor("#e0af68")
            line("Int(\"42\")", "\(Int("42"))                 want 42")
            line("split count", "\(sample.split(separator: " ").count)                  want 3")
            line("token t:", "\(probeToken(sample, "t"))       want 1788071914")
            line("token ctx:", "\(probeToken(sample, "ctx"))              want 17")
            line("epoch math", "\(clock.epoch - probeToken(sample, "t"))")
        }
        .padding(6)
        .background("#2a2416")
        .cornerRadius(6)

        // The one question the RPC snapshot could not answer: does `progress`
        // reach the DSL when something pushes it with `cmux set-progress`?
        VStack(alignment: .leading, spacing: 2) {
            Text("PROGRESS CHECK")
                .font(.system(size: 11, design: .monospaced)).bold()
                .foregroundColor("#F7768E")
            ForEach(workspaces) { w in
                line("\(w.title)", w.progress != nil ? "v=\(w.progress.value)  label=\(w.progress.label)" : "nil")
            }
        }
        .padding(6)
        .background("#2d1b2e")
        .cornerRadius(6)

        ForEach(workspaces) { w in
            VStack(alignment: .leading, spacing: 1) {
                Text(w.title)
                    .font(.system(size: 12)).bold()
                    .foregroundColor("#9ECE6A")

                line("id", "\(w.id)")
                line("directory", "\(w.directory)")
                line("index/sel/pin", "\(w.index) / \(w.selected) / \(w.pinned)")
                line("unread", "\(w.unread)")
                line("tabCount", "\(w.tabCount)")
                line("ports", "\(w.portCount): \(w.ports)")

                line("description", opt(w.description))
                line("color", opt(w.color))
                line("branch", opt(w.branch))
                line("dirty", opt(w.dirty))
                line("remote", opt(w.remote))

                // --- the fields the real design depends on ---
                line("progress", w.progress != nil ? "v=\(w.progress.value) label=\(w.progress.label)" : "nil")
                line("latestAt", opt(w.latestAt))
                line("age(s)", w.latestAt != nil && "\(w.latestAt)" != "" ? "\(clock.epoch - w.latestAt)" : "n/a")
                line("latestPrompt", opt(w.latestPrompt))
                line("latestMessage", opt(w.latestMessage))
                line("pr", w.pr != nil ? "#\(w.pr.number) \(w.pr.status) \(w.pr.label)" : "nil")

                Text("tabs")
                    .font(.system(size: 9, design: .monospaced)).bold()
                    .foregroundColor("#BB9AF7")
                    .padding(2)
                ForEach(w.tabs.prefix(8)) { t in
                    VStack(alignment: .leading, spacing: 0) {
                        line("  title", "\(t.title)")
                        line("  id", "\(t.id)")
                        line("  focus/pin", "\(t.focused) / \(t.pinned)")
                        line("  directory", opt(t.directory))
                        line("  branch", opt(t.branch))
                        line("  dirty", opt(t.dirty))
                        line("  ports", opt(t.ports))
                    }
                    .padding(3)
                    .background("#16161e")
                    .cornerRadius(4)
                }
            }
            .padding(6)
            .background("#1f2335")
            .cornerRadius(6)
        }
    }
    .padding(6)
}
