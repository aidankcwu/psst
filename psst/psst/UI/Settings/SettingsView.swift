//
//  SettingsView.swift
//  psst
//

import AppKit
import Combine
import SwiftUI

// Every setting reads and writes the store directly, so a change you said out loud
// ("give me 10 min grace") shows up here even while the window is open.
struct SettingsView: View {
    let store: AppStore
    let typesafeKey: StoredSecret
    @State private var anthropicKey = Keychain.read("anthropic") ?? ""
    @State private var workspaceID = Keychain.read("anthropic-workspace") ?? ""
    @State private var typesafeDraft: String
    @State private var hasAccessibility = ActivityReader.hasAccessibility
    @State private var automation: [Browser: AutomationPermission] = [:]

    // The browsers psst can read tabs from, if they're on this Mac.
    private let browsers = Browser.allCases.filter(\.isInstalled)

    init(store: AppStore, typesafeKey: StoredSecret) {
        self.store = store
        self.typesafeKey = typesafeKey
        _typesafeDraft = State(initialValue: typesafeKey.value ?? "")
    }

    var body: some View {
        let settings = store.state.settings
        let range = UserSettings.minutesRange

        Form {
            Section {
                Toggle("Floating button", isOn: store.setting(\.showsFloatingButton))
            } header: {
                Text("Showing psst")
            } footer: {
                Text("A psst button above every window, for when the menu bar is too full to show psst. Drag it to any edge or corner; click it for your list.")
            }
            Section("Nudges") {
                Toggle("Speak reminders", isOn: store.setting(\.speakReminders))
                Stepper("Grace after estimate: \(settings.graceMinutes) min", value: store.setting(\.graceMinutes), in: range)
                Stepper("Minimum gap between nudges: \(settings.gapMinutes) min", value: store.setting(\.gapMinutes), in: range)
                Stepper("Away after no input for: \(settings.idleMinutes) min", value: store.setting(\.idleMinutes), in: range)
                Stepper("Off task before nudging: \(settings.driftMinutes) min", value: store.setting(\.driftMinutes), in: range)
            }
            Section {
                Stepper("New day starts at \(Self.hour(settings.dayStartHour))", value: store.setting(\.dayStartHour),
                        in: UserSettings.dayStartHourRange)
            } header: {
                Text("Days")
            } footer: {
                Text("Until then it's still the day before, so \"tomorrow\" said after midnight means the day after you sleep.")
            }
            focus(settings)
            jev(settings)
            permissions
            Section("AI") {
                SecureField("Anthropic API key", text: $anthropicKey)
                    .onChange(of: anthropicKey) { save(anthropicKey, as: "anthropic") }
                TextField("Workspace ID (optional)", text: $workspaceID)
                    .onChange(of: workspaceID) { save(workspaceID, as: "anthropic-workspace") }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onAppear(perform: refreshPermissions)
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            refreshPermissions()   // picks up changes made in System Settings
        }
    }

    // MARK: - Focus

    private func focus(_ settings: UserSettings) -> some View {
        Section {
            Picker("Default focus", selection: store.setting(\.defaultFocusMode)) {
                Text("Relaxed").tag(FocusPolicy.Mode.relaxed)
                Text("Strict").tag(FocusPolicy.Mode.strict)
            }
            Stepper("Shield a strict task after \(settings.strictGraceSeconds) s off it",
                    value: store.setting(\.strictGraceSeconds), in: UserSettings.strictGraceRange, step: 5)
            KeywordField(title: "Off task", keywords: store.setting(\.offTaskKeywords))
            KeywordField(title: "Always fine", prompt: "e.g. xcode, canvas, overleaf.com",
                         keywords: store.setting(\.fineKeywords))
            // "Block this site for tasks like this", from a pop-up or the shield.
            ForEach(store.state.similarBlocks) { block in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(block.site) is blocked for tasks like")
                        Text(block.examples.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { store.removeSimilarBlock(block.id) }
                }
            }
        } header: {
            Text("Focus")
        } footer: {
            Text("""
                Relaxed tasks nudge you after a while off task; strict tasks cover the screen. A task can \
                change its own mode in its details. Lists are comma-separated: words match app names, window \
                titles and sites; anything with a dot (x.com) matches only that site. "Always fine" doesn't \
                apply to strict tasks.
                """)
        }
    }

    // MARK: - Jev

    private func jev(_ settings: UserSettings) -> some View {
        let hasKey = typesafeKey.value != nil
        return Section {
            SecureField("TypeSafe API key", text: $typesafeDraft)
                .onSubmit { typesafeKey.save(typesafeDraft) }
                // Saved once you pause typing, so a half-typed key is never tried.
                .task(id: typesafeDraft) {
                    guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                    typesafeKey.save(typesafeDraft)
                }
                .onDisappear { typesafeKey.save(typesafeDraft) }
            Toggle("Use Jev", isOn: Binding(get: { hasKey && settings.useJev },
                                            set: { on in store.updateSettings { $0.useJev = on } }))
                .disabled(!hasKey)
        } header: {
            Text("Jev")
        } footer: {
            Text(hasKey ? Self.privacy : "Add a TypeSafe key to judge what your lists don't cover. " + Self.privacy)
        }
    }

    static let privacy = """
        To judge a screen your lists don't decide, psst sends TypeSafe the app's name, the window or tab \
        title, and the site (just its domain, like youtube.com), with the current task's name, description, \
        sub-items and focus. TypeSafe doesn't train on them, but may keep them as its privacy policy allows. \
        With Jev off, only your lists decide, and on a strict task anything they don't allow counts as off task.
        """

    // MARK: - Permissions

    private var permissions: some View {
        Section {
            LabeledContent("Window titles") {
                if hasAccessibility {
                    Text("Allowed").foregroundStyle(.secondary)
                } else {
                    Button("Allow…") { ActivityReader.requestAccessibility() }
                }
            }
            ForEach(browsers, id: \.self) { browser in
                LabeledContent("Tabs in \(browser.name)") { automationStatus(browser) }
            }
        } header: {
            Text("Permissions")
        } footer: {
            Text("psst reads the front window's title (Accessibility) and, in Arc and Chrome, the current tab's address (Automation).")
        }
    }

    @ViewBuilder
    private func automationStatus(_ browser: Browser) -> some View {
        switch automation[browser] ?? .unknown {
        case .allowed:
            Text("Allowed").foregroundStyle(.secondary)
        case .notAsked:
            Button("Allow…") {
                Task { automation[browser] = await BrowserAutomation.requestPermission(for: browser) }
            }
        case .denied:
            Button("Open System Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                    NSWorkspace.shared.open(url)
                }
            }
        case .notRunning:
            Text("Open \(browser.name) to check").foregroundStyle(.secondary)
        case .unknown:
            Text("Unknown").foregroundStyle(.secondary)
        }
    }

    private func refreshPermissions() {
        hasAccessibility = ActivityReader.hasAccessibility
        for browser in browsers {
            let permission = BrowserAutomation.permission(for: browser)
            if automation[browser] != permission { automation[browser] = permission }
        }
    }

    // MARK: -

    // "5:00 AM", in the Mac's own clock style.
    private static func hour(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: .now) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }

    private func save(_ value: String, as account: String) {
        Keychain.save(value.trimmingCharacters(in: .whitespacesAndNewlines), for: account)
    }
}

// A comma-separated keyword list. While you type, the field keeps your text as is, so "a, "
// doesn't lose its comma; the rest of the time it shows what's stored, changes from elsewhere included.
private struct KeywordField: View {
    let title: String
    var prompt: String?
    @Binding var keywords: [String]
    @State private var draft = ""
    @FocusState private var isEditing: Bool

    var body: some View {
        TextField(title, text: $draft, prompt: prompt.map { Text($0) }, axis: .vertical)
            .focused($isEditing)
            .onAppear { draft = stored }
            .onChange(of: keywords) { if !isEditing { draft = stored } }
            .onChange(of: draft) { if isEditing { keywords = UserSettings.keywords(from: draft) } }
            .onChange(of: isEditing) { if !isEditing { draft = stored } }   // tidy it up when you leave
    }

    private var stored: String { keywords.joined(separator: ", ") }
}

extension AppStore {
    // A two-way binding to one setting, for toggles and steppers.
    func setting<Value>(_ keyPath: WritableKeyPath<UserSettings, Value>) -> Binding<Value> {
        Binding(get: { self.state.settings[keyPath: keyPath] },
                set: { value in self.updateSettings { $0[keyPath: keyPath] = value } })
    }
}
