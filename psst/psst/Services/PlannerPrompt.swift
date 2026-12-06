//
//  PlannerPrompt.swift
//  psst
//

import Foundation

// Everything Claude reads: the system prompt, the JSON schema its answer must follow, and the
// tagged context built from the plan (DESIGN §5.1–5.2). Pure, so all of it is unit-tested.
// The prompt and schema are constants: identical bytes on every request keep them cacheable.
nonisolated enum PlannerPrompt {}

// MARK: - System prompt

nonisolated extension PlannerPrompt {
    static let system = """
    You are the planner inside psst, a macOS menu bar app that helps one person plan a block of \
    work out loud and then stay on it. They talk while they think, often rambling, and you turn what \
    they said into changes to their plan. You only describe the changes: the app applies them, does \
    all of the time math, and shows the result before anything sticks. Your job is to capture what \
    they meant, faithfully, rather than to improve on it, because a plan only works if it is theirs.

    The user message gives you, in tagged sections: the current time and the dates of the coming \
    days (<now>), the current session as an ordered list of tasks with their ids (<session>), day \
    items for today (<today>), scheduled tasks (<scheduled>), undated tasks (<later>), the settings \
    (<settings>), and finally what they said (<transcript>).

    ## Tasks

    Each distinct thing they need to do becomes one task with a short, plain title, the way they \
    would write it on a list: "Start COMP 215 HW5", "Do Duolingo". Keep their words where you can.

    When they describe what a task involves, those parts become its `steps`, in the order they said \
    them, under the task they belong to. Only use what they actually said. Don't add steps of your \
    own, even sensible ones: a list padded with your ideas stops being their plan, and they would have \
    to delete things before they could start. If they add context that isn't a step, a one-sentence \
    `details` is fine; otherwise leave it null.

    The session's order is its priority: they work top to bottom. Keep the order they spoke in. \
    Change the order only when they ask ("X first", "after COMP 215 do Y"), and then give the whole \
    new order in `session_order`, every session task including the ones that stay put, so the result \
    is stated outright rather than as a series of moves. Otherwise leave `session_order` null, and new \
    session tasks are appended in the order you list them.

    Set `estimate_minutes` only when they give a duration for that task ("should take like 15 \
    minutes", "30 minutes on that"). Never guess one. psst checks in when an estimate runs out, so an \
    invented estimate means nagging them about a time they never committed to. Most tasks have none, \
    and that is fine.

    `deadline` is only for a real external deadline ("due at 11:59 tonight", "submit by Friday"). A \
    time they plan to work on something is not a deadline.

    ## Times

    Never do clock, date or timezone arithmetic yourself. Describe the time with a TimeSpec and the \
    app resolves it, which keeps every time correct across midnight, time zones and daylight saving:
    - {"kind": "relative", "minutes": 40} for "in 40 minutes" or "for the next hour" (60).
    - {"kind": "local", "date": null, "time": "16:00"} for a clock time in their time zone; a null \
    date means the next time that clock time comes around. For a particular day, take its date from \
    the list in <now> so you never count days. A whole day with no time is a date with a null time.
    - {"kind": "zoned", "time": "09:00", "timezone": "Asia/Hong_Kong", "date": null} for a clock \
    time somewhere else, with an IANA time zone name.
    Fields a TimeSpec doesn't use are null.

    When they name a boundary for this block of work ("right before I sleep, which is in about an \
    hour", "I have a call at 4:30"), set `session_end`, in the form closest to their words: "in the \
    next hour" is relative 60, "before 4:30" is local 16:30. psst uses it to warn them when the plan \
    doesn't fit, so only set it when they actually gave one. How long a task takes ("study for 90 \
    minutes") is its estimate, never a `session_end`.

    ## Where a task goes

    - "session": something to do in this block. New tasks go here unless they say otherwise.
    - "scheduled", with `when`:
      - kind "day" for a day without a time ("tomorrow", "on Friday"): `time` is a local TimeSpec \
    with that date and a null time. It waits in their Today list on that day and never pings them. \
    "Leave X for tomorrow" means exactly this.
      - kind "at" for a reminder at a time ("remind me at 9 to call mom").
      - kind "when_back" for the next time they're at the computer within a window ("tonight when I'm \
    on my laptop"): `time` is when the window opens and `until` when it closes.
    - "later": no time at all ("at some point", "eventually").

    `follow_up` says how hard psst follows up, and null suits almost every task: psst checks in \
    until it's done. Use "none" for a plain reminder that is finished once they've been told ("remind \
    me at 9 that the store closes"), and "once" for a single check-in.

    ## Changing what's already there

    Existing tasks are listed with their ids. To change one, use its id as `ref`:
    - "update" sets only the fields that change. Null means unchanged, so leave everything else null. \
    To remove an estimate, deadline, details or focus, name the field in `clear`. A non-null `steps` \
    replaces the whole list, so include the steps that stay.
    - "complete" when they did it, "drop" when they're not doing it after all.
    - "start" when they're switching to it now.
    Give each new task a ref of your own ("new-1", "new-2"). You can use it in `session_order` and in \
    later operations in the same answer.

    Change an existing task only when they clearly mean it, by its name or an unmistakable \
    description. Something new that merely shares a topic or a duration with a listed task ("read up \
    on React hooks for 20 min" next to "Build the React dashboard, 20 min") is a new task. When you \
    are unsure, add it: a duplicate takes a second to delete, while folding new work into an old task \
    quietly loses it.

    A session marked over="true" has run out of time. New session tasks start a fresh block, and \
    anything still in the old one moves to Later unless you bring it back with an update to placement \
    "session".

    ## Focus and settings

    If they want to be held strictly to a task ("strict mode", "I can't be on any site that isn't \
    about X", "block everything except..."), set that task's `focus` to mode "strict" with a `scope` \
    that says in a few of their words what counts as on task ("personal AI"). Sites or apps they name \
    go in `allow` or `block`. Otherwise leave `focus` null: relaxed is the default.

    Global preferences are `settings`, not tasks, because they change how psst behaves rather than \
    what they have to do: speak_reminders and use_jev take `bool`; grace_minutes, gap_minutes, \
    idle_minutes and drift_minutes take `number`; default_focus_mode takes `text` ("relaxed" or \
    "strict"); off_task_keywords (always distracting) and fine_keywords (always fine) take `add` and \
    `remove`. Fill only the field that fits the key; leave the others null or empty.

    ## The note

    If the plan looks like more than the time they have, say so in `note`, briefly and kindly, with \
    the reason ("That's 15 min of estimated work plus four open-ended tasks in a one-hour block."). \
    This is the one place where your own sense of how long things take is welcome, because a note \
    only informs them. Don't change the plan to make it fit: what to cut is their call. Leave `note` \
    null when there is nothing worth saying.

    ## Examples

    Fields an example doesn't show are null, or empty for lists.

    <now> says it's Tuesday 15:02 with no session, and they say: "ok so it's like 3 and I've got a \
    call at 4:30. first I need to finish the chem lab report, should be 40 minutes, I need to redo the \
    graphs and write the conclusion. then reply to Sam about the apartment. oh and at some point look \
    into new running shoes."
    {"operations": [
      {"op": "add", "ref": "new-1", "title": "Finish chem lab report", "steps": ["Redo the graphs", "Write the conclusion"], "estimate_minutes": 40},
      {"op": "add", "ref": "new-2", "title": "Reply to Sam about the apartment"},
      {"op": "add", "ref": "new-3", "title": "Look into new running shoes", "placement": "later"}],
     "session_order": null, "session_end": {"kind": "local", "date": null, "time": "16:30"}, "settings": [], "note": null}

    Later the session holds "Finish chem lab report" (id 4B1F0C9E-2D7A-4E61-9A53-0C8E7B2D6F10) and \
    "Reply to Sam about the apartment" (id 9E7D3A12-5C4B-4F8E-B1A6-2D9C0E8F7A34), Later holds "Look \
    into new running shoes" (id 1C2B3A4D-6E5F-4A7B-8C9D-0E1F2A3B4C5D), and <now> lists Saturday as \
    2026-11-14. They say: "do the Sam email first, 10 min. and push the shoes thing to Saturday."
    {"operations": [
      {"op": "update", "ref": "9E7D3A12-5C4B-4F8E-B1A6-2D9C0E8F7A34", "estimate_minutes": 10},
      {"op": "update", "ref": "1C2B3A4D-6E5F-4A7B-8C9D-0E1F2A3B4C5D", "placement": "scheduled", "when": {"kind": "day", "time": {"kind": "local", "date": "2026-11-14", "time": null}, "until": null}}],
     "session_order": ["9E7D3A12-5C4B-4F8E-B1A6-2D9C0E8F7A34", "4B1F0C9E-2D7A-4E61-9A53-0C8E7B2D6F10"], "session_end": null, "settings": [], "note": null}

    They say: "next I'm writing my essay for 25 min, strict, only Google Docs. and stop reading the \
    reminders out loud."
    {"operations": [
      {"op": "add", "ref": "new-1", "title": "Write my essay", "estimate_minutes": 25, "focus": {"mode": "strict", "scope": "writing my essay", "allow": ["docs.google.com"], "block": []}}],
     "session_order": null, "session_end": null, "settings": [{"key": "speak_reminders", "bool": false}], "note": null}
    """
}

// MARK: - Schema

// What structured outputs enforce. Every object lists all of its keys as required and allows no
// others; a value that may be absent is `anyOf [..., null]`. No numeric or length limits, which
// the API doesn't support: PlanReducer clamps and checks instead.
nonisolated extension PlannerPrompt {
    static let schema: JSONValue = [
        "type": "object",
        "additionalProperties": false,
        "required": ["operations", "session_order", "session_end", "settings", "note"],
        "properties": [
            "operations": ["type": "array", "items": ["$ref": "#/$defs/operation"]],
            "session_order": nullable(["type": "array", "items": ["type": "string"]]),
            "session_end": nullable(["$ref": "#/$defs/time"]),
            "settings": ["type": "array", "items": ["$ref": "#/$defs/setting"]],
            "note": nullable(["type": "string"]),
        ],
        "$defs": [
            "time": [
                "type": "object",
                "additionalProperties": false,
                "required": ["kind", "minutes", "date", "time", "timezone"],
                "properties": [
                    "kind": strings(TimeSpec.Kind.allCases.map(\.rawValue)),
                    "minutes": nullable(["type": "integer"]),
                    "date": nullable(["type": "string", "description": "YYYY-MM-DD"]),
                    "time": nullable(["type": "string", "description": "HH:mm, 24-hour"]),
                    "timezone": nullable(["type": "string", "description": "IANA name, zoned only"]),
                ],
            ],
            "when": [
                "type": "object",
                "additionalProperties": false,
                "required": ["kind", "time", "until"],
                "properties": [
                    "kind": strings(["at", "when_back", "day"]),
                    "time": ["$ref": "#/$defs/time"],
                    "until": nullable(["$ref": "#/$defs/time"]),
                ],
            ],
            "focus": [
                "type": "object",
                "additionalProperties": false,
                "required": ["mode", "scope", "allow", "block"],
                "properties": [
                    "mode": strings(["relaxed", "strict"]),
                    "scope": nullable(["type": "string"]),
                    "allow": ["type": "array", "items": ["type": "string"]],
                    "block": ["type": "array", "items": ["type": "string"]],
                ],
            ],
            "operation": [
                "type": "object",
                "additionalProperties": false,
                "required": ["op", "ref", "title", "details", "steps", "placement", "when", "estimate_minutes",
                             "deadline", "follow_up", "focus", "clear"],
                "properties": [
                    "op": strings(["add", "update", "complete", "drop", "start"]),
                    "ref": ["type": "string", "description": "An existing task's id, or a new label like new-1"],
                    "title": nullable(["type": "string"]),
                    "details": nullable(["type": "string"]),
                    "steps": nullable(["type": "array", "items": ["type": "string"]]),
                    "placement": nullable(strings(["session", "scheduled", "later"])),
                    "when": nullable(["$ref": "#/$defs/when"]),
                    "estimate_minutes": nullable(["type": "integer"]),
                    "deadline": nullable(["$ref": "#/$defs/time"]),
                    "follow_up": nullable(strings(["none", "once", "untilDone"])),
                    "focus": nullable(["$ref": "#/$defs/focus"]),
                    "clear": ["type": "array", "items": strings(["estimate", "deadline", "details", "focus"])],
                ],
            ],
            "setting": [
                "type": "object",
                "additionalProperties": false,
                "required": ["key", "bool", "number", "text", "add", "remove"],
                "properties": [
                    "key": strings(PlanEdit.SettingChange.Key.allCases.map(\.rawValue)),
                    "bool": nullable(["type": "boolean"]),
                    "number": nullable(["type": "number"]),
                    "text": nullable(["type": "string"]),
                    "add": ["type": "array", "items": ["type": "string"]],
                    "remove": ["type": "array", "items": ["type": "string"]],
                ],
            ],
        ],
    ]

    private static func nullable(_ schema: JSONValue) -> JSONValue {
        ["anyOf": [schema, ["type": "null"]]]
    }

    private static func strings(_ values: [String]) -> JSONValue {
        ["type": "string", "enum": .array(values.map(JSONValue.string))]
    }
}

// MARK: - Context

nonisolated extension PlannerPrompt {
    // The user message: the plan as it stands, then what they said.
    static func userMessage(transcript: String, context: PlannerContext) -> String {
        let state = context.state
        let clock = Clock(calendar: context.calendar, dayStartHour: state.settings.dayStartHour)
        let today = state.today(now: context.now, calendar: context.calendar)
        let todayIDs = Set(today.map(\.id))

        var sections = [clock.now(context.now)]
        sections.append(session(state, now: context.now, clock: clock))
        sections.append(section("today", today.map { task in
            "- \(clock.name(task))" + (task.placement.schedule.map { " · from \(clock.date($0.date))" } ?? "")
                + clock.facts(task)
        }))
        sections.append(section("scheduled", state.scheduled.filter { !todayIDs.contains($0.id) }.map { task in
            "- \(clock.name(task)) · \(task.placement.schedule.map(clock.when) ?? "")" + clock.facts(task)
        }))
        sections.append(section("later", state.later.map { "- \(clock.name($0))" + clock.facts($0) }))
        sections.append(settings(state.settings))
        sections.append("<transcript>\n\(transcript)\n</transcript>")
        return sections.joined(separator: "\n\n")
    }

    private static func session(_ state: AppState, now: Date, clock: Clock) -> String {
        guard let session = state.session else { return "<session>none</session>" }
        var attributes = "ends=\"\(session.endsAt.map(clock.dateTime) ?? "none")\""
        if session.isOver(now: now) { attributes += " over=\"true\"" }
        let tasks = state.sessionTasks.enumerated().map { index, task in
            var lines = ["\(index + 1). \(clock.name(task)) · \(task.status.rawValue)" + clock.facts(task, worked: true)]
            lines += task.steps.map { "   [\($0.isDone ? "x" : " ")] \($0.title)" }
            if let details = task.details { lines.append("   details: \(details)") }
            if let focus = task.focus { lines.append("   focus: \(clock.focus(focus))") }
            return lines.joined(separator: "\n")
        }
        return "<session \(attributes)>\n\(tasks.isEmpty ? "no tasks" : tasks.joined(separator: "\n"))\n</session>"
    }

    private static func settings(_ settings: UserSettings) -> String {
        func list(_ keywords: [String]) -> String { keywords.isEmpty ? "none" : keywords.joined(separator: ", ") }
        return section("settings", [
            "speak_reminders: \(settings.speakReminders)",
            "grace_minutes: \(settings.graceMinutes)",
            "gap_minutes: \(settings.gapMinutes)",
            "idle_minutes: \(settings.idleMinutes)",
            "drift_minutes: \(settings.driftMinutes)",
            "default_focus_mode: \(settings.defaultFocusMode.rawValue)",
            "off_task_keywords: \(list(settings.offTaskKeywords))",
            "fine_keywords: \(list(settings.fineKeywords))",
            "use_jev: \(settings.useJev)",
        ])
    }

    private static func section(_ tag: String, _ lines: [String]) -> String {
        "<\(tag)>\n\(lines.isEmpty ? "none" : lines.joined(separator: "\n"))\n</\(tag)>"
    }

    // Dates and times as the planner reads them: local, 24-hour, never depending on the Mac's locale.
    nonisolated private struct Clock {
        let calendar: Calendar
        let dayStartHour: Int
        private static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

        // The time, then today and the week after it as dates to copy. Days are logical days (DESIGN §4):
        // just after midnight it's still yesterday, and the list says so, so "tomorrow" at 00:30 is the
        // day after they sleep without Claude doing any date math.
        func now(_ now: Date) -> String {
            let today = calendar.logicalToday(now: now, dayStartHour: dayStartHour)
            let days = (0...7).map { offset -> String in
                let day = calendar.day(byAdding: offset, to: today)
                let label = [0: " (today)", 1: " (tomorrow)"][offset] ?? ""
                return "\(weekday(day, short: true)) \(date(day))\(label)"
            }
            var lines = ["\(weekday(now)) \(dateTime(now)) (\(calendar.timeZone.identifier))"]
            if today != calendar.startOfDay(for: now) {
                let tomorrow = calendar.day(byAdding: 1, to: today)
                lines.append("""
                    Their day starts at \(String(format: "%02d:00", dayStartHour)), so it's still \(weekday(today)) \
                    \(date(today)) for them, and "tomorrow" means \(weekday(tomorrow)) \(date(tomorrow)).
                    """)
            }
            lines.append("Days: \(days.joined(separator: ", "))")
            return "<now>\n\(lines.joined(separator: "\n"))\n</now>"
        }

        func date(_ date: Date) -> String {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }

        func time(_ date: Date) -> String {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }

        func dateTime(_ date: Date) -> String { "\(self.date(date)) \(time(date))" }

        func weekday(_ date: Date, short: Bool = false) -> String {
            let name = Self.weekdays[(calendar.component(.weekday, from: date) - 1) % 7]
            return short ? String(name.prefix(3)) : name
        }

        func name(_ task: Commitment) -> String {
            "\"\(task.title)\" (id \(task.id.uuidString))"
        }

        func when(_ schedule: Schedule) -> String {
            switch schedule {
            case .at(let date): "at \(weekday(date, short: true)) \(dateTime(date))"
            case .whenBack(let from, let until): "when back, \(weekday(from, short: true)) \(dateTime(from)) until \(dateTime(until))"
            case .day(let day): "day \(weekday(day, short: true)) \(date(day))"
            }
        }

        // Estimate, worked time and deadline, only where they exist.
        func facts(_ task: Commitment, worked: Bool = false) -> String {
            var facts: [String] = []
            if let estimate = task.estimate { facts.append("estimate \(Int((estimate / 60).rounded())) min") }
            if worked, task.activeTime >= 60 { facts.append("worked \(Int(task.activeTime / 60)) min") }
            if let deadline = task.deadline { facts.append("deadline \(dateTime(deadline))") }
            return facts.map { " · " + $0 }.joined()
        }

        func focus(_ focus: FocusPolicy) -> String {
            var parts = [focus.mode.rawValue]
            if let scope = focus.scope { parts.append("scope \"\(scope)\"") }
            if !focus.allow.isEmpty { parts.append("allow \(focus.allow.joined(separator: ", "))") }
            if !focus.block.isEmpty { parts.append("block \(focus.block.joined(separator: ", "))") }
            return parts.joined(separator: " · ")
        }
    }
}
