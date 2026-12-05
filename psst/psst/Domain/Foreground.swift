//
//  Foreground.swift
//  psst
//

import Foundation

// What's in front of you, as ActivityReader read it: the front app, its window title, and in Arc
// or Chrome the tab's title and address.
nonisolated struct ActivitySnapshot: Equatable, Sendable {
    var appName: String
    var bundleID: String?
    var title: String?
    var url: String?
}

// The same, normalized for judging (DESIGN §7.1): notification counters and the browser's or site's
// own name are gone from the title, and the address is just its site. Two readings of the same
// thing ("(3) Inbox" and "(4) Inbox") come out equal, so the screen counts as unchanged, and less
// leaves the Mac when Jev is asked.
nonisolated struct Foreground: Hashable, Sendable {
    var app: String
    var bundleID: String?
    var title: String?       // nil when unknown (no Accessibility) or nothing is left
    var host: String?        // "youtube.com": http(s) pages only, lowercased, without "www."
    var isShortVideo = false // YouTube Shorts: never part of what YouTube was opened for. Only this
                             // flag is kept from the address's path; it never leaves the Mac.
    var isBrowser = false    // a web browser: what matters is the site, never the app

    init(app: String, bundleID: String? = nil, title: String? = nil, host: String? = nil, isShortVideo: Bool = false,
         isBrowser: Bool = false) {
        self.app = app
        self.bundleID = bundleID
        self.title = title
        self.host = host
        self.isShortVideo = isShortVideo
        self.isBrowser = isBrowser || BrowserApps.isBrowser(bundleID)
    }

    init(_ snapshot: ActivitySnapshot) {
        let app = Self.collapsed(snapshot.appName)
        let host = snapshot.url.flatMap(Self.host(of:))
        self.init(app: app, bundleID: snapshot.bundleID,
                  title: snapshot.title.flatMap { Self.title($0, app: app, host: host) }, host: host,
                  isShortVideo: snapshot.url.map(Self.isShortVideo) ?? false)
    }

    // "https://www.youtube.com/shorts/…"
    static func isShortVideo(_ url: String) -> Bool {
        guard let host = host(of: url), host == "youtube.com" || host.hasSuffix(".youtube.com"),
              let path = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines))?.path else { return false }
        return path.lowercased().hasPrefix("/shorts")
    }

    // What you're on, for a nudge: "youtube.com", or the app ("Instagram"). In a browser whose address
    // couldn't be read, the page's title, never the browser.
    var label: String { host ?? (isBrowser ? title ?? app : app) }

    // What "It's for this task" or a block names: the site, or the app. Nothing for a browser whose
    // address couldn't be read: allowing or blocking the whole browser is never what you meant.
    var siteEntry: String? { host ?? (isBrowser ? nil : app.lowercased()) }

    var allowEntry: String { siteEntry ?? app.lowercased() }
}

// The web browsers psst knows (DESIGN §7.1). In one of these the site is what's judged, allowed or
// blocked, and a blocked page's tab is closed rather than the app hidden.
nonisolated enum BrowserApps {
    static let bundleIDs: Set<String> = [
        "company.thebrowser.Browser", "company.thebrowser.dia",           // Arc, Dia
        "com.google.Chrome", "com.google.Chrome.canary", "org.chromium.Chromium",
        "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.kagi.kagimacOS",   // Orion
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "app.zen-browser.zen", "io.gitlab.librewolf-community", "org.torproject.torbrowser",
    ]

    static func isBrowser(_ bundleID: String?) -> Bool {
        bundleID.map(bundleIDs.contains) ?? false
    }
}

// MARK: - Normalizing

nonisolated extension Foreground {
    // The site of a web address: "https://WWW.YouTube.com/watch?v=…" → "youtube.com". Only http(s)
    // pages have one; a new tab, a local file or a browser's own pages don't.
    static func host(of url: String) -> String? {
        guard let components = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = components.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host.isEmpty ? nil : host
    }

    // A window or tab title without what changes from moment to moment or repeats the app or site:
    //   "(3) Floating Point - CS Lecture - YouTube" on youtube.com → "Floating Point - CS Lecture"
    //   "Inbox - Google Chrome - Aidan" in Google Chrome → "Inbox"
    //   "Messenger • 2 new" → "Messenger"
    // What's left of the title is kept as it is: on YouTube, the video's title is the whole signal.
    static func title(_ raw: String, app: String, host: String?) -> String? {
        var title = collapsed(raw)
        title = removingAppSuffix(title, app: app)
        title = removingCounters(title)
        if let host { title = removingSiteSuffix(title, host: host) }
        return title.trimmedNonEmpty
    }

    // Runs of whitespace (newlines included) become one space.
    static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // " - Google Chrome", or " - Google Chrome - Aidan" with a profile: the app in front already says it.
    private static func removingAppSuffix(_ title: String, app: String) -> String {
        guard !app.isEmpty else { return title }
        for separator in separators {
            if let range = title.range(of: separator + app, options: [.caseInsensitive, .backwards]),
               range.lowerBound > title.startIndex {
                let rest = title[range.upperBound...]
                if rest.isEmpty || separators.contains(where: { rest.hasPrefix($0) }) {
                    return String(title[..<range.lowerBound])
                }
            }
        }
        return title
    }

    // "(3) " or "[12+] " in front, a leading unread or unsaved dot, and " • 2 new" anywhere.
    private static func removingCounters(_ title: String) -> String {
        var title = title
        title = title.replacingOccurrences(of: #"^(?:[\(\[]\d[\d,.]*\+?[\)\]]\s*|[•●]\s*)+"#, with: "",
                                           options: .regularExpression)
        title = title.replacingOccurrences(
            of: #"\s*[•·]\s*\d[\d,]*\+?\s+(?:new|unread)(?:\s+(?:messages?|notifications?|items?))?"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        return title.trimmingCharacters(in: .whitespaces)
    }

    // " - YouTube" on youtube.com, " | Netflix" on netflix.com: the site already says it. A title
    // that is only the site's name ("YouTube", the home page) stays.
    private static func removingSiteSuffix(_ title: String, host: String) -> String {
        let site = siteName(host)
        for separator in separators {
            guard let range = title.range(of: separator, options: .backwards), range.lowerBound > title.startIndex
            else { continue }
            let last = title[range.upperBound...].lowercased().filter { $0.isLetter || $0.isNumber }
            if last == site { return String(title[..<range.lowerBound]) }
        }
        return title
    }

    // The name a site goes by: "youtube" for m.youtube.com, "bbc" for bbc.co.uk.
    static func siteName(_ host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return host }
        let secondLevel: Set<String> = ["co", "com", "ac", "org", "net", "gov", "edu"]
        if labels.count >= 3, labels[labels.count - 1].count == 2, secondLevel.contains(labels[labels.count - 2]) {
            return labels[labels.count - 3]
        }
        return labels[labels.count - 2]
    }

    private static let separators = [" - ", " – ", " — ", " | ", " · "]
}
