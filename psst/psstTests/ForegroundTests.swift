//
//  ForegroundTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// Normalizing what ActivityReader reads (DESIGN §7.1).
struct ForegroundTests {
    func normalized(_ app: String, _ title: String?, url: String? = nil, bundleID: String? = nil) -> Foreground {
        Foreground(ActivitySnapshot(appName: app, bundleID: bundleID, title: title, url: url))
    }

    // MARK: - Sites

    @Test func addressesBecomeTheirSite() {
        #expect(Foreground.host(of: "https://www.youtube.com/watch?v=abc&t=10") == "youtube.com")
        #expect(Foreground.host(of: "https://WWW.Reddit.com/r/swift/") == "reddit.com")
        #expect(Foreground.host(of: "https://mail.google.com/mail/u/0/#inbox") == "mail.google.com")
        #expect(Foreground.host(of: "http://localhost:3000/dashboard") == "localhost")
        #expect(Foreground.host(of: " https://arxiv.org./abs/1 ") == "arxiv.org")
    }

    @Test func onlyWebPagesHaveASite() {
        #expect(Foreground.host(of: "chrome://newtab/") == nil)
        #expect(Foreground.host(of: "arc://settings") == nil)
        #expect(Foreground.host(of: "file:///Users/aidan/notes.pdf") == nil)
        #expect(Foreground.host(of: "about:blank") == nil)
        #expect(Foreground.host(of: "not a url") == nil)
        #expect(Foreground.host(of: "") == nil)
    }

    @Test func siteNames() {
        #expect(Foreground.siteName("m.youtube.com") == "youtube")
        #expect(Foreground.siteName("youtube.com") == "youtube")
        #expect(Foreground.siteName("bbc.co.uk") == "bbc")
        #expect(Foreground.siteName("localhost") == "localhost")
    }

    // MARK: - Titles

    // The §11 lecture: the video's title is what counts, so it's kept; YouTube's counter and name go.
    @Test func youTubeKeepsTheVideoTitle() {
        let lecture = normalized("Google Chrome", "(3) Floating Point Representation - CS Lecture - YouTube",
                                 url: "https://www.youtube.com/watch?v=abc")
        #expect(lecture == Foreground(app: "Google Chrome", title: "Floating Point Representation - CS Lecture",
                                      host: "youtube.com"))
        #expect(lecture.label == "youtube.com")

        // The home page is only the site's name, and stays that.
        #expect(normalized("Arc", "YouTube", url: "https://www.youtube.com/").title == "YouTube")
    }

    @Test func theBrowsersOwnNameGoes() {
        // Read from the window (Accessibility) when the tab can't be: Chrome adds its name, and the profile.
        #expect(normalized("Google Chrome", "COMP 215 - Assignment 5 - Google Chrome - Aidan").title
                == "COMP 215 - Assignment 5")
        #expect(normalized("Google Chrome", "Inbox – Google Chrome").title == "Inbox")
        #expect(normalized("Arc", "Spaces · Notes - Arc").title == "Spaces · Notes")
        // Only the app in front's own name: "Arc" in a Chrome title is part of the title.
        #expect(normalized("Google Chrome", "Noah's Arc - Arc").title == "Noah's Arc - Arc")
        #expect(normalized("Arc", "Arcade games").title == "Arcade games")
    }

    @Test func theSitesOwnNameGoes() {
        #expect(normalized("Arc", "Stranger Things | Netflix", url: "https://www.netflix.com/watch/1").title
                == "Stranger Things")
        #expect(normalized("Google Chrome", "Noah's Ark - Wikipedia", url: "https://en.wikipedia.org/wiki/Noah").title
                == "Noah's Ark")
        #expect(normalized("Google Chrome", "aidankcwu/psst · GitHub", url: "https://github.com/aidankcwu/psst").title
                == "aidankcwu/psst")
        // Another site's name stays.
        #expect(normalized("Google Chrome", "Inbox (3) - student@rice.edu - Gmail", url: "https://mail.google.com/").title
                == "Inbox (3) - student@rice.edu - Gmail")
    }

    @Test func notificationCountersGo() {
        #expect(normalized("Arc", "(3) Instagram").title == "Instagram")
        #expect(normalized("Arc", "(1,204) Facebook").title == "Facebook")
        #expect(normalized("Slack", "[12+] general - Startup").title == "general - Startup")
        #expect(normalized("Messenger", "Messenger • 2 new").title == "Messenger")
        #expect(normalized("Discord", "Discord · 14 unread messages").title == "Discord")
        #expect(normalized("Code", "● FocusMonitor.swift — psst").title == "FocusMonitor.swift — psst")
        // So a counter ticking up isn't a new screen.
        #expect(normalized("Arc", "(3) Inbox") == normalized("Arc", "(4) Inbox"))
    }

    @Test func ordinaryTitlesStayAsTheyAre() {
        #expect(normalized("Xcode", "psst — FocusMonitor.swift").title == "psst — FocusMonitor.swift")
        #expect(normalized("Preview", "COMP 222 Midterm (2).pdf").title == "COMP 222 Midterm (2).pdf")
        #expect(normalized("Notes", "  Startup\n ideas  ").title == "Startup ideas")
    }

    @Test func blankOrMissingTitlesAreNil() {
        #expect(normalized("Finder", nil).title == nil)
        #expect(normalized("Finder", "   ").title == nil)
        #expect(normalized("Arc", "(3) ").title == nil)
    }

    @Test func whatItsCalledAndWhatItsAllowedAs() {
        let app = normalized("Instagram", "Home")
        #expect(app.label == "Instagram")
        #expect(app.allowEntry == "instagram")
        let site = normalized("Arc", "Attention Is All You Need", url: "https://arxiv.org/abs/1706.03762")
        #expect(site.label == "arxiv.org")
        #expect(site.allowEntry == "arxiv.org")
    }
}
