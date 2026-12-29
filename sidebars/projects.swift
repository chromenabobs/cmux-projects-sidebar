// projects.swift — one row per project, not a tab tree.
//
// Two sources, deliberately split:
//
//   w.agents            cmux's own view of every coding-agent session in the
//                       workspace (Claude Code, Codex, Gemini, OpenCode...): status working / needs_input / idle / ended,
//                       sinceEpoch (when that state began), children (subagents).
//                       This is liveness, and it needs no hook of ours.
//   w.progress          pushed by bin/cmux-status.sh: WHY a session needs you.
//                       cmux labels a finished turn and a blocked permission
//                       prompt the same (needs_input); our hooks know which.
//                         label = "PERMISSION 17%"   (KIND, then context %)
//                         value = (transition_epoch - 1780000000) / 1e8
//
// IMPORTANT — two hard-won constraints on this file:
//
//  1. Every colour is written as a LITERAL at its use site. Helper functions
//     do not see top-level `let` constants, and a modifier handed an
//     unresolved value is silently skipped along with the view it decorates.
//  2. The timestamp travels through progress.value as a number, never as text
//     in the label. The interpreter's string->int support is unverified, and a
//     timer that silently returns 0 is worse than no timer.
//
// Value helpers (returning String/Int/Bool) are fine. View helpers are avoided
// on purpose — inline is more verbose but far more predictable.

// ---------------------------------------------------------------- cmux's view
//
// Only agents with a process count. After cmux restarts it restores the old
// session records without their processes: idle, no pid, forever. Those
// ghosts used to read as DONE all day.

func hasRecords(_ w) -> Bool {
    return w.agents != nil && w.agents.count > 0
}

func liveCount(_ w) -> Int {
    if w.agents == nil { return 0 }
    return w.agents.filter { $0.pid != nil }.count
}

// A session cmux remembers but is not running: it can be resumed.
func isGhost(_ w) -> Bool {
    return hasRecords(w) && liveCount(w) == 0
}

func agentCount(_ w, _ s: String) -> Int {
    if w.agents == nil { return 0 }
    return w.agents.filter { $0.pid != nil && "\($0.status)" == s }.count
}

// working > needs_input > idle > ended; "none" when cmux reports no live agent.
func liveness(_ w) -> String {
    if liveCount(w) == 0 { return "none" }
    if agentCount(w, "working") > 0 { return "working" }
    if agentCount(w, "needs_input") > 0 { return "needs_input" }
    if agentCount(w, "idle") > 0 { return "idle" }
    return "ended"
}

// Epoch the working agent's current state began, 0 when unknown.
func workingSince(_ w) -> Int {
    if w.agents == nil { return 0 }
    let ws = w.agents.filter { $0.pid != nil && "\($0.status)" == "working" }
    if ws.count == 0 { return 0 }
    if ws.first.sinceEpoch == nil { return 0 }
    return ws.first.sinceEpoch
}

// Epoch a session that is not working last did something, 0 when unknown.
func restingSince(_ w) -> Int {
    if w.agents == nil { return 0 }
    let rs = w.agents.filter { $0.pid != nil && ("\($0.status)" == "idle" || "\($0.status)" == "needs_input") }
    if rs.count == 0 { return 0 }
    if rs.first.sinceEpoch != nil { return rs.first.sinceEpoch }
    if rs.first.lastActivityAt != nil { return rs.first.lastActivityAt }
    return 0
}

// Subagents still running under the working agent.
func subagents(_ w) -> Int {
    if w.agents == nil { return 0 }
    let ws = w.agents.filter { $0.pid != nil && "\($0.status)" == "working" }
    if ws.count == 0 { return 0 }
    if ws.first.children == nil { return 0 }
    return ws.first.children.filter { $0.running == true }.count
}

// ---------------------------------------------------------------- our view

func kindOf(_ w) -> String {
    if w.progress == nil { return "" }
    let l = "\(w.progress.label)"
    if l.hasPrefix("RUNNING") { return "RUNNING" }
    if l.hasPrefix("PERMISSION") { return "PERMISSION" }
    if l.hasPrefix("QUESTION") { return "QUESTION" }
    if l.hasPrefix("DONE") { return "DONE" }
    return ""
}

// Seconds since the kind last CHANGED. -1 when nothing has been pushed.
func kindElapsed(_ w) -> Int {
    if w.progress == nil { return -1 }
    let t = Int(w.progress.value * 100000000) + 1780000000
    if t <= 1780000000 { return -1 }
    return max(0, clock.epoch - t)
}

// Epoch the kind last changed, 0 when nothing has been pushed.
func kindEpoch(_ w) -> Int {
    if w.progress == nil { return 0 }
    let t = Int(w.progress.value * 100000000) + 1780000000
    if t <= 1780000000 { return 0 }
    return t
}

// ---------------------------------------------------------------- state

// RUNNING | PERMISSION | QUESTION | WAITING | DONE | IDLE
func stateOf(_ w) -> String {
    // A remembered session with no process is idle, whatever our label says.
    if isGhost(w) { return "IDLE" }
    let a = liveness(w)
    let k = kindOf(w)
    // A pending permission or question outranks cmux's "working": cmux may
    // not flip to needs_input for a question, and PostToolUse clears the kind
    // the moment it is answered.
    if a != "ended" && k == "PERMISSION" { return "PERMISSION" }
    if a != "ended" && k == "QUESTION" { return "QUESTION" }
    if a == "working" {
        // cmux can miss the end of a turn and report "working" for good (seen
        // after a SubagentStop that arrived once the turn was over). Our Stop
        // hook is the later word when it is newer than cmux's working start;
        // a turn that really starts again moves that start past it.
        if k == "DONE" && kindEpoch(w) >= workingSince(w) { return "DONE" }
        return "RUNNING"
    }
    if a == "ended" { return "IDLE" }

    if a == "needs_input" { return k == "DONE" ? "DONE" : "WAITING" }
    if a == "idle" { return "DONE" }
    // cmux has no record for this workspace: trust our label alone.
    if k == "RUNNING" { return "RUNNING" }
    if k == "DONE" { return "DONE" }
    return "IDLE"
}

func needsYou(_ w) -> Bool {
    let s = stateOf(w)
    return s == "PERMISSION" || s == "QUESTION" || s == "WAITING"
}

func elapsedOf(_ w) -> Int {
    if stateOf(w) == "RUNNING" {
        let t = workingSince(w)
        if t > 0 { return max(0, clock.epoch - t) }
    }
    let e = kindElapsed(w)
    if e >= 0 { return e }
    let r = restingSince(w)
    if r > 0 { return max(0, clock.epoch - r) }
    return -1
}

func ago(_ s: Int) -> String {
    if s < 0 { return "" }
    if s < 60 { return "\(s)s" }
    if s < 600 { return "\(s / 60)m\(s % 60)s" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h" }
    return "\(s / 86400)d"
}

func stateText(_ w) -> String {
    let s = stateOf(w)
    if s == "RUNNING" { return "RUNNING" }
    if s == "PERMISSION" { return "PERMISSION" }
    if s == "QUESTION" { return "QUESTION" }
    if s == "WAITING" { return "NEEDS YOU" }
    if s == "DONE" { return "DONE" }
    return ""
}

// The colour IS the staleness signal: something waiting on you for four
// minutes must not look like something that just asked.
func stateColor(_ w) -> String {
    let s = stateOf(w)
    let e = elapsedOf(w)
    if s == "RUNNING" { return "#7aa2f7" }
    if s == "PERMISSION" {
        if e < 30 { return "#ff9e64" }
        return "#f7768e"
    }
    if s == "QUESTION" || s == "WAITING" {
        if e < 30 { return "#e0af68" }
        if e < 120 { return "#ff9e64" }
        return "#f7768e"
    }
    if s == "DONE" {
        if e < 120 { return "#9ece6a" }
        if e < 900 { return "#e0af68" }
        return "#565f89"
    }
    return "#565f89"
}

func spinnerFrame() -> String {
    let frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    return frames[clock.second % 10]
}

// A project blocked on you for over two minutes blinks slowly.
func rowOpacity(_ w) -> Double {
    if needsYou(w) && elapsedOf(w) >= 120 && clock.second % 2 == 0 {
        return 0.5
    }
    return 1.0
}


// ---------------------------------------------------------------- label tokens
//
// The label is "KIND 17% k:PROJ-42 r7 @<surface>:<K>:<ctx> ...". Tokens are found
// by prefix or suffix, never by position, and read as text: no numeric
// conversion, so nothing here can silently return 0.

func labelTokens(_ w) -> [String] {
    if w.progress == nil { return [] }
    return "\(w.progress.label)".split(separator: " ").map { "\($0)" }
}

func ctxToken(_ w) -> String {
    let t = labelTokens(w).filter { $0.hasSuffix("%") }
    return t.count > 0 ? t.first : ""
}

// "k:ENG-123" or "k:#42": the ticket the session is on, as its tracker writes it.
func ticketToken(_ w) -> String {
    let t = labelTokens(w).filter { $0.hasPrefix("k:") }
    if t.count == 0 { return "" }
    return "\(t.first)".replacingOccurrences(of: "k:", with: "")
}

// "r7" -> "7%": the account's 5-hour rate limit.
func rateToken(_ w) -> String {
    let t = labelTokens(w).filter { $0.hasPrefix("r") }
    if t.count == 0 { return "" }
    let n = t.first.split(separator: "r")
    if n.count == 0 { return "" }
    return "\(n.first)%"
}

func ctxLevel(_ tok: String) -> String {
    if tok == "" { return "none" }
    if tok.count >= 4 { return "hi" }                       // "100%"
    if tok.count == 3 {                                     // "NN%"
        if tok.hasPrefix("8") || tok.hasPrefix("9") { return "hi" }
        if tok.hasPrefix("75") || tok.hasPrefix("76") || tok.hasPrefix("77")
            || tok.hasPrefix("78") || tok.hasPrefix("79") { return "hi" }
        if tok.hasPrefix("5") || tok.hasPrefix("6") || tok.hasPrefix("7") { return "mid" }
        return "lo"
    }
    return "lo"                                             // "N%"
}

func ctxColor(_ tok: String) -> String {
    let l = ctxLevel(tok)
    if l == "hi" { return "#f7768e" }
    if l == "mid" { return "#e0af68" }
    return "#9ece6a"
}

// Same 70 / 90 thresholds as the terminal status line.
func rateColor(_ tok: String) -> String {
    if tok.count >= 4 { return "#f7768e" }
    if tok.count == 3 && tok.hasPrefix("9") { return "#f7768e" }
    if tok.count == 3 && (tok.hasPrefix("7") || tok.hasPrefix("8")) { return "#e0af68" }
    return "#565f89"
}

// Past 80% the session compacts soon: wrap it up or start fresh.
func compactsSoon(_ w) -> Bool {
    let t = ctxToken(w)
    if t.count >= 4 { return true }
    return t.count == 3 && (t.hasPrefix("8") || t.hasPrefix("9"))
}

// The text after a token's prefix ("c1793430000" -> "1793430000").
func tokenValue(_ w, _ prefix: String) -> String {
    let t = labelTokens(w).filter { $0.hasPrefix(prefix) }
    if t.count == 0 { return "" }
    // The "|" marks the start: a title may contain the prefix too ("first: ...").
    let v = ("|" + "\(t.first)").replacingOccurrences(of: "|" + prefix, with: "")
    return v
}

// ---------------------------------------------------------------- ticket

func ticketStatus(_ w) -> String { return tokenValue(w, "s:") }

func ticketTitle(_ w) -> String {
    return tokenValue(w, "t:").replacingOccurrences(of: "_", with: " ")
}

func ticketColor(_ w) -> String {
    let s = ticketStatus(w)
    if s == "I" { return "#7dcfff" }
    if s == "R" { return "#bb9af7" }
    if s == "D" { return "#9ece6a" }
    if s == "B" { return "#f7768e" }
    return "#7f88b0"
}

// ---------------------------------------------------------------- prompt cache
//
// A finished session's cache lasts an hour from its last request. Replying
// while it is warm is cheap; after, the whole context is rebuilt.

// Seconds until the cache goes cold; -1 unknown, 0 cold.
func cacheLeft(_ w) -> Int {
    let v = tokenValue(w, "c")
    if v == "" { return -1 }
    let t = Int(v)
    if t <= 0 { return 0 }
    return max(0, t - clock.epoch)
}

func cacheText(_ w) -> String {
    let s = cacheLeft(w)
    if s < 0 { return "" }
    if s == 0 { return "cold" }
    return "warm \(s / 60 + 1)m"
}

func cacheColor(_ w) -> String {
    let s = cacheLeft(w)
    if s == 0 { return "#565f89" }
    if s <= 300 { return "#e0af68" }
    return "#73daca"
}

// ---------------------------------------------------------------- git
//
// From our hook, scoped to the session's own folder: cmux's w.dirty is
// repo-wide, and several projects can share one repo (a monorepo).

// Seconds since the oldest uncommitted change; -1 unknown, 0 clean.
func uncommittedFor(_ w) -> Int {
    let v = tokenValue(w, "g")
    if v == "" { return -1 }
    let t = Int(v)
    if t <= 0 { return 0 }
    return max(1, clock.epoch - t)
}

func isDirty(_ w) -> Bool {
    let u = uncommittedFor(w)
    if u < 0 { return w.dirty == true }
    return u > 0
}

func gitColor(_ w) -> String {
    let u = uncommittedFor(w)
    if u >= 259200 { return "#f7768e" }          // three days
    if u >= 86400 { return "#e0af68" }           // a day
    return "#7f88b0"
}

func isMainBranch(_ w) -> Bool {
    let b = "\(w.branch)"
    return b == "main" || b == "master" || b == ""
}

func showGit(_ w) -> Bool {
    return isDirty(w) || !isMainBranch(w) || w.pr != nil
}

// ---------------------------------------------------------------- resume
//
// A session cmux remembers but is not running. The tab's shell is still
// there, so resuming is typing the agent's own resume command into it, with
// the session id cmux recorded. Unknown agents get no button.

func ghostTab(_ w) -> String {
    if w.agents == nil { return "" }
    let g = w.agents.filter { $0.pid == nil && resumeFor("\($0.kind)", "\($0.id)") != "" }
    if g.count == 0 { return "" }
    return "\(g.first.panelId)"
}

func ghostResume(_ w) -> String {
    if w.agents == nil { return "" }
    let g = w.agents.filter { $0.pid == nil && resumeFor("\($0.kind)", "\($0.id)") != "" }
    if g.count == 0 { return "" }
    return resumeFor("\(g.first.kind)", "\(g.first.id)") + "\n"
}

// Each agent's native resume command, as cmux itself uses them.
func resumeFor(_ kind: String, _ id: String) -> String {
    if id == "" { return "" }
    if kind == "claude" { return "claude --resume \(id)" }
    if kind == "codex" { return "codex resume \(id)" }
    if kind == "gemini" { return "gemini --resume \(id)" }
    if kind == "opencode" { return "opencode --session \(id)" }
    if kind == "amp" { return "amp threads continue \(id)" }
    if kind == "cursor" { return "cursor-agent --resume \(id)" }
    if kind == "copilot" { return "copilot --resume \(id)" }
    if kind == "factory" { return "droid --resume \(id)" }
    if kind == "grok" { return "grok -r \(id)" }
    if kind == "pi" { return "pi --session \(id)" }
    if kind == "omp" { return "omp --session \(id)" }
    if kind == "kiro" { return "kiro-cli chat --resume-id \(id)" }
    if kind == "kimi" { return "kimi --resume \(id)" }
    if kind == "qoder" { return "qodercli --resume \(id)" }
    if kind == "codebuddy" { return "codebuddy --resume \(id)" }
    return ""
}

// The agent on a row, for any agent that is not Claude Code: "Codex",
// "Gemini". Empty for Claude, so a Claude-only setup looks as before.
func agentName(_ w) -> String {
    if w.agents == nil { return "" }
    let live = w.agents.filter { $0.pid != nil }
    if live.count == 0 { return "" }
    if "\(live.first.kind)" == "claude" { return "" }
    return "\(live.first.name)"
}

// ---------------------------------------------------------------- tabs
//
// cmux's agent records carry the tab they live in (panelId == tab id); our
// label carries each tab's kind as "@<tab id>:<K>:<ctx>".

func tabAgent(_ w, _ tid: String) -> String {
    if w.agents == nil { return "" }
    let m = w.agents.filter { $0.pid != nil && "\($0.panelId)" == tid }
    if m.count == 0 { return "" }
    return "\(m.first.status)"
}

func tabSince(_ w, _ tid: String) -> Int {
    if w.agents == nil { return 0 }
    let m = w.agents.filter { $0.pid != nil && "\($0.panelId)" == tid }
    if m.count == 0 { return 0 }
    if m.first.sinceEpoch != nil { return m.first.sinceEpoch }
    if m.first.lastActivityAt != nil { return m.first.lastActivityAt }
    return 0
}

func tabPart(_ w, _ tid: String, _ i: Int) -> String {
    let t = labelTokens(w).filter { $0.hasPrefix("@" + tid) }
    if t.count == 0 { return "" }
    let parts = t.first.split(separator: ":")
    if parts.count > i { return "\(parts[i])" }
    return ""
}

// RUNNING | PERMISSION | QUESTION | WAITING | DONE, or "" for a tab with no
// live agent (a shell, a browser, a markdown file).
func tabState(_ w, _ tid: String) -> String {
    let a = tabAgent(w, tid)
    if a == "" || a == "ended" { return "" }
    let k = tabPart(w, tid, 1)
    if k == "P" { return "PERMISSION" }
    if k == "Q" { return "QUESTION" }
    if a == "working" {
        // Same stale-"working" guard as stateOf, per tab: our done is newer.
        if k == "D" && tabKindEpoch(w, tid) > 0 && tabKindEpoch(w, tid) >= tabSince(w, tid) { return "DONE" }
        return "RUNNING"
    }
    if a == "needs_input" { return k == "D" ? "DONE" : "WAITING" }
    return "DONE"
}

// When our hooks last changed this tab's kind ("@<tab>:<K>:<ctx>:<epoch>").
func tabKindEpoch(_ w, _ tid: String) -> Int {
    let v = tabPart(w, tid, 3)
    if v == "" { return 0 }
    return Int(v)
}

// Seconds the tab has been in its state: our timestamp for a finished tab,
// cmux's for a running one. -1 when unknown.
func tabElapsed(_ w, _ tid: String) -> Int {
    if tabState(w, tid) == "DONE" && tabKindEpoch(w, tid) > 0 { return max(0, clock.epoch - tabKindEpoch(w, tid)) }
    if tabSince(w, tid) > 0 { return max(0, clock.epoch - tabSince(w, tid)) }
    return -1
}

func tabColor(_ s: String) -> String {
    if s == "RUNNING" { return "#7aa2f7" }
    if s == "PERMISSION" { return "#f7768e" }
    if s == "QUESTION" || s == "WAITING" { return "#ff9e64" }
    return "#9ece6a"
}

func tabWord(_ s: String) -> String {
    if s == "WAITING" { return "NEEDS YOU" }
    return s
}

func agentTabs(_ w) -> Int {
    if w.tabs == nil { return 0 }
    return w.tabs.filter { tabState(w, "\($0.id)") != "" }.count
}

// A tab title that is a path is cmux's default, not a session name.
func isPathTitle(_ t: String) -> Bool {
    return t.hasPrefix("~") || t.hasPrefix("/") || t.hasPrefix("…") || t.hasPrefix(".")
}

// ---------------------------------------------------------------- summary line

// The last thing you asked. Field names differ between cmux builds, so try
// each; a name this interpreter does not know reads as nil. Text that opens
// with "<" is a system notification relayed into the session, not a prompt.
func promptText(_ w) -> String {
    var p = ""
    if w.latestPrompt != nil && "\(w.latestPrompt)" != "" { p = "\(w.latestPrompt)" }
    else if w.latestSubmittedMessage != nil && "\(w.latestSubmittedMessage)" != "" { p = "\(w.latestSubmittedMessage)" }
    else if w.latestMessage != nil && "\(w.latestMessage)" != "" { p = "\(w.latestMessage)" }
    if p.hasPrefix("<") { return "" }
    return p
}

// Agents name their tab after what the session is doing; prefer that, then
// the last prompt.
func summaryText(_ w) -> String {
    if w.tabs != nil {
        let named = w.tabs.filter { tabState(w, "\($0.id)") != "" && !isPathTitle("\($0.title)") && "\($0.title)" != "\(w.title)" }
        if named.count > 0 { return "\(named.first.title)" }
    }
    return promptText(w)
}

// ---------------------------------------------------------------- the card

func card(_ w) -> some View {
    VStack(alignment: .leading, spacing: 5) {

        // title + state glyph + timer
        HStack(spacing: 6) {
            stateOf(w) == "RUNNING"
                ? AnyView(
                    Text(spinnerFrame())
                        .font(.system(size: 14)).bold()
                        .foregroundColor("#7aa2f7")
                        .frame(width: 16)
                  )
                : stateOf(w) == "PERMISSION"
                ? AnyView(
                    Image(systemName: "hand.raised.fill")
                        .imageScale(.small)
                        .foregroundColor(stateColor(w))
                        .frame(width: 16)
                  )
                : stateOf(w) == "QUESTION"
                ? AnyView(
                    Image(systemName: "questionmark.circle.fill")
                        .imageScale(.small)
                        .foregroundColor(stateColor(w))
                        .frame(width: 16)
                  )
                : AnyView(
                    Circle()
                        .fill(stateColor(w))
                        .frame(width: 8, height: 8)
                        .frame(width: 16)
                  )
            Text(w.title)
                .font(.system(size: 14)).bold()
                .foregroundColor(w.selected ? "#ffffff" : "#a9b1d6")
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if w.pinned {
                Image(systemName: "pin.fill")
                    .imageScale(.small)
                    .foregroundColor("#e0af68")
                    .rotationEffect(.degrees(45))
            }
            Spacer(minLength: 4)
            Text(ago(elapsedOf(w)))
                .font(.system(size: 12, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(stateColor(w))
                .fixedSize()
        }

        // state, cache, subagents, context, live port
        HStack(spacing: 7) {
            Text(stateText(w))
                .font(.system(size: 10)).bold()
                .foregroundColor(stateColor(w))
                .padding(4)
                .background("#11121a")
                .cornerRadius(5)
                .fixedSize()
            if agentName(w) != "" {
                Text(agentName(w))
                    .font(.system(size: 10))
                    .foregroundColor("#7f88b0")
                    .fixedSize()
            }
            if stateOf(w) != "RUNNING" && cacheText(w) != "" {
                Text(cacheText(w))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(cacheColor(w))
                    .fixedSize()
            }
            if compactsSoon(w) {
                Text("compacts soon")
                    .font(.system(size: 10)).bold()
                    .foregroundColor("#e0af68")
                    .fixedSize()
            }
            if subagents(w) > 0 {
                Text("+\(subagents(w)) agent\(subagents(w) == 1 ? "" : "s")")
                    .font(.system(size: 10))
                    .foregroundColor("#7aa2f7")
                    .fixedSize()
            }
            if ctxToken(w) != "" && agentTabs(w) < 2 {
                Text("ctx \(ctxToken(w))")
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(ctxColor(ctxToken(w)))
                    .fixedSize()
            }
            if w.portCount > 0 {
                Text(":\(w.ports.first)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor("#9ece6a")
                    .fixedSize()
            }
            Spacer(minLength: 0)
        }

        // The ticket this session claimed, coloured by its tracker's status.
        if ticketToken(w) != "" {
            HStack(spacing: 5) {
                Text(ticketToken(w))
                    .font(.system(size: 11, design: .monospaced)).bold()
                    .foregroundColor(ticketColor(w))
                    .fixedSize()
                if ticketTitle(w) != "" {
                    Text(ticketTitle(w))
                        .font(.system(size: 11))
                        .foregroundColor("#7f88b0")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
        }

        // Branch when it is not main, uncommitted work and how old it is, a PR.
        if showGit(w) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                    .imageScale(.small)
                    .foregroundColor("#565f89")
                Text("\(w.branch)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(isMainBranch(w) ? "#565f89" : "#a9b1d6")
                    .lineLimit(1)
                    .truncationMode(.middle)
                if isDirty(w) {
                    Circle()
                        .fill(gitColor(w))
                        .frame(width: 6, height: 6)
                    Text(uncommittedFor(w) > 0 ? "uncommitted \(ago(uncommittedFor(w)))" : "uncommitted")
                        .font(.system(size: 10))
                        .foregroundColor(gitColor(w))
                        .fixedSize()
                }
                if w.pr != nil {
                    Text("PR #\(w.pr.number)")
                        .font(.system(size: 10)).bold()
                        .foregroundColor("\(w.pr.status)" == "merged" ? "#bb9af7" : ("\(w.pr.status)" == "closed" ? "#565f89" : "#9ece6a"))
                        .padding(3)
                        .background("#11121a")
                        .cornerRadius(4)
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
        }

        // Several sessions in this workspace: one line per tab, each with its
        // own state, timer and context. Click one to jump to that tab.
        if agentTabs(w) >= 2 {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(w.tabs.filter { tabState(w, "\($0.id)") != "" }) { t in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(tabColor(tabState(w, "\(t.id)")))
                            .frame(width: 6, height: 6)
                            .frame(width: 10)
                        Text("\(t.title)")
                            .font(.system(size: 11))
                            .foregroundColor(t.focused ? "#c0caf5" : "#7f88b0")
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                        Spacer(minLength: 4)
                        if tabPart(w, "\(t.id)", 2) != "" {
                            Text("\(tabPart(w, "\(t.id)", 2))%")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(ctxColor("\(tabPart(w, "\(t.id)", 2))%"))
                                .fixedSize()
                        }
                        Text(tabState(w, "\(t.id)") == "RUNNING" || tabState(w, "\(t.id)") == "DONE"
                                ? ago(tabElapsed(w, "\(t.id)"))
                                : tabWord(tabState(w, "\(t.id)")))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(tabColor(tabState(w, "\(t.id)")))
                            .fixedSize()
                    }
                    .padding(2)
                    .onTapGesture { cmux("surface.focus", surface_id: t.id) }
                }
            }
            .padding(5)
            .background("#16161e")
            .cornerRadius(5)
        } else if summaryText(w) != "" {
            Text(summaryText(w))
                .font(.system(size: 11))
                .foregroundColor("#6b7394")
                .lineLimit(2)
                .truncationMode(.tail)
        }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(w.selected ? "#2b3355" : "#1e2030")
    .cornerRadius(8)
    .overlay {
        w.selected
            ? AnyView(RoundedRectangle(cornerRadius: 8).stroke("#7aa2f7", lineWidth: 2))
            : AnyView(RoundedRectangle(cornerRadius: 8).stroke("#3b4261", lineWidth: 1))
    }
    // Transparent gap OUTSIDE the card: Reorderable controls the spacing
    // between its own rows, so the air has to be part of each row.
    .padding(6)
    .opacity(rowOpacity(w))
    .onTapGesture { cmux("workspace.select", workspace_id: w.id) }
    .contextMenu {
        Button("Move to Top") { cmux("workspace.action", action: "move_top", workspace_id: w.id) }
        Button("Move Up") { cmux("workspace.action", action: "move_up", workspace_id: w.id) }
        Button("Move Down") { cmux("workspace.action", action: "move_down", workspace_id: w.id) }
        Button(w.pinned ? "Unpin" : "Pin") { cmux("workspace.action", action: w.pinned ? "unpin" : "pin", workspace_id: w.id) }
        Button("Mark as Read") { cmux("workspace.action", action: "mark_read", workspace_id: w.id) }
        Button("New Tab") { cmux("surface.create", workspace_id: w.id, focus: true) }
    }
}

// An idle workspace: one slim line, in its manual order.
func slim(_ w) -> some View {
    HStack(spacing: 6) {
        Circle()
            .fill(isGhost(w) ? "#3b4261" : "#2a2e44")
            .frame(width: 6, height: 6)
            .frame(width: 16)
        Text(w.title)
            .font(.system(size: 12))
            .foregroundColor(w.selected ? "#ffffff" : "#7f88b0")
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(1)
        if w.pinned {
            Image(systemName: "pin.fill")
                .imageScale(.small)
                .foregroundColor("#e0af68")
                .rotationEffect(.degrees(45))
        }
        Spacer(minLength: 4)
        if isGhost(w) && ghostTab(w) != "" {
            Button(action: {
                cmux("surface.send_text", workspace_id: w.id, surface_id: ghostTab(w), text: ghostResume(w))
                cmux("surface.focus", surface_id: ghostTab(w))
            }) {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise")
                        .imageScale(.small)
                    Text("resume")
                        .font(.system(size: 10))
                }
                .foregroundColor("#7aa2f7")
                .padding(3)
                .background("#1e2030")
                .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        if w.portCount > 0 {
            Text(":\(w.ports.first)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor("#9ece6a")
                .fixedSize()
        }
    }
    .padding(6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(w.selected ? "#2b3355" : "#00000000")
    .cornerRadius(6)
    .padding(2)
    .onTapGesture { cmux("workspace.select", workspace_id: w.id) }
    .contextMenu {
        Button("Move to Top") { cmux("workspace.action", action: "move_top", workspace_id: w.id) }
        Button(w.pinned ? "Unpin" : "Pin") { cmux("workspace.action", action: w.pinned ? "unpin" : "pin", workspace_id: w.id) }
        Button("New Tab") { cmux("surface.create", workspace_id: w.id, focus: true) }
    }
}

let needing = workspaces.filter { needsYou($0) }
let running = workspaces.filter { stateOf($0) == "RUNNING" }.count
let idle = workspaces.filter { stateOf($0) == "IDLE" }
let activeCount = workspaces.count - needing.count - idle.count
// Account-wide, so any session's reading will do; a running one is freshest.
let rateFrom = workspaces.filter { stateOf($0) == "RUNNING" && rateToken($0) != "" }
let rateAny = workspaces.filter { rateToken($0) != "" }
let rate = rateFrom.count > 0 ? rateToken(rateFrom.first) : (rateAny.count > 0 ? rateToken(rateAny.first) : "")

// ---------------------------------------------------------------- view

VStack(alignment: .leading, spacing: 0) {
    HStack(spacing: 6) {
        Text("Projects")
            .font(.system(size: 15)).bold()
            .foregroundColor("#c0caf5")
        Spacer()
        if rate != "" {
            Text("5h \(rate)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(rateColor(rate))
                .fixedSize()
        }
        if needing.count > 0 {
            Text("\(needing.count) need you")
                .font(.system(size: 11)).bold()
                .foregroundColor("#ff9e64")
                .fixedSize()
        } else if running > 0 {
            Text("\(running) running")
                .font(.system(size: 11))
                .foregroundColor("#7aa2f7")
                .fixedSize()
        }
    }
    .padding(8)

    ScrollView {
        VStack(alignment: .leading, spacing: 0) {

            // Whatever is blocked on you comes first, whatever its place in
            // the manual order.
            if needing.count > 0 {
                Text("NEEDS YOU")
                    .font(.system(size: 9)).bold()
                    .foregroundColor("#ff9e64")
                    .padding(6)
                ForEach(needing) { w in card(w) }
            }

            // The rest of the live projects, in your order (drag to reorder).
            // Rows shown in another section render empty here, so the drag
            // order still covers every workspace.
            if activeCount > 0 {
                Text("ACTIVE")
                    .font(.system(size: 9)).bold()
                    .foregroundColor("#565f89")
                    .padding(6)
            }
            Reorderable(workspaces, move: "workspace.reorder") { w in
                if !needsYou(w) && stateOf(w) != "IDLE" {
                    card(w)
                }
            }

            if idle.count > 0 {
                Text("IDLE · \(idle.count)")
                    .font(.system(size: 9)).bold()
                    .foregroundColor("#565f89")
                    .padding(6)
                ForEach(idle) { w in slim(w) }
            }
        }
        .padding(5)
    }
}
