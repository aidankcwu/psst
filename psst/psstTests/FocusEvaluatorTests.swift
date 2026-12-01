//
//  FocusEvaluatorTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

let psstBundleID = "io.github.aidankcwu.psst"

func question(_ foreground: Foreground, task: FocusTask = FocusTask(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!,
                                                                     title: "Start COMP 215 HW5"),
              policy: FocusPolicy = FocusPolicy(mode: .relaxed)) -> FocusQuestion {
    FocusQuestion(task: task, policy: policy, foreground: foreground)
}

struct FocusEvaluatorTests {
    let instagram = Foreground(app: "Google Chrome", title: "Instagram", host: "instagram.com")
    let docs = Foreground(app: "Google Chrome", title: "Floating point", host: "docs.python.org")
    let xcode = Foreground(app: "Xcode", bundleID: "com.apple.dt.Xcode", title: "psst — FocusMonitor.swift")

    func evaluate(_ foreground: Foreground, policy: FocusPolicy = FocusPolicy(mode: .relaxed),
                  offTask: [String] = [], fine: [String] = [], cached: FocusVerdict? = nil,
                  canAskJudge: Bool = true) -> FocusEvaluation {
        var settings = UserSettings.defaults
        settings.offTaskKeywords = offTask
        settings.fineKeywords = fine
        return FocusEvaluator.evaluate(question(foreground, policy: policy), settings: settings, ownBundleID: psstBundleID,
                                       cached: { _ in cached }, canAskJudge: canAskJudge)
    }

    // MARK: - Rule order: each rule wins over the ones after it

    @Test func psstItselfIsIgnoredWhateverTheListsSay() {
        let psst = Foreground(app: "psst", bundleID: psstBundleID, title: "Settings")
        #expect(evaluate(psst, policy: FocusPolicy(mode: .strict, block: ["psst"]), offTask: ["psst"]) == .ignore)
    }

    @Test func theAllowListWinsOverBlockingAndOffTaskKeywords() {
        let policy = FocusPolicy(mode: .strict, allow: ["instagram.com"], block: ["instagram"])
        #expect(evaluate(instagram, policy: policy, offTask: ["instagram"]) == .decided(.on, by: .allowed("instagram.com")))
    }

    @Test func blockingWinsOverFineKeywords() {
        let policy = FocusPolicy(mode: .relaxed, block: ["docs.python.org"])
        #expect(evaluate(docs, policy: policy, fine: ["python"]) == .decided(.off, by: .blocked("docs.python.org")))
    }

    @Test func offTaskKeywordsWinOverFineKeywords() {
        #expect(evaluate(instagram, offTask: ["instagram"], fine: ["chrome"]) == .decided(.off, by: .offTaskKeyword("instagram")))
    }

    @Test func fineKeywordsWinOverTheCacheInRelaxedMode() {
        #expect(evaluate(xcode, fine: ["xcode"], cached: .off) == .decided(.on, by: .fineKeyword("xcode")))
    }

    @Test func fineKeywordsDontApplyInStrictMode() {
        let strict = FocusPolicy(mode: .strict)
        #expect(evaluate(xcode, policy: strict, fine: ["xcode"], cached: .off) == .decided(.off, by: .cached))
        #expect(evaluate(xcode, policy: strict, fine: ["xcode"]) == .pending)
    }

    @Test func theCacheWinsOverAskingTheJudge() {
        #expect(evaluate(docs, cached: .unclear) == .decided(.unclear, by: .cached))
        #expect(evaluate(docs, cached: .on, canAskJudge: false) == .decided(.on, by: .cached))
    }

    @Test func otherwiseTheJudgeIsAsked() {
        #expect(evaluate(docs) == .pending)
    }

    // With nobody to ask (no key, Jev off): relaxed is unclear, which never nudges; strict is off.
    @Test func withoutAJudgeRelaxedIsUnclearAndStrictIsOff() {
        #expect(evaluate(docs, canAskJudge: false) == .decided(.unclear, by: .noJudge))
        #expect(evaluate(docs, policy: FocusPolicy(mode: .strict), canAskJudge: false) == .decided(.off, by: .noJudge))
        // The lists still decide first.
        #expect(evaluate(docs, policy: FocusPolicy(mode: .strict, allow: ["python.org"]), canAskJudge: false)
                == .decided(.on, by: .allowed("python.org")))
    }

    @Test func theDefaultsOffTaskListCatchesInstagram() {
        let evaluation = FocusEvaluator.evaluate(question(instagram), settings: .defaults, ownBundleID: psstBundleID,
                                                 cached: { _ in nil }, canAskJudge: true)
        #expect(evaluation == .decided(.off, by: .offTaskKeyword("instagram")))
    }

    // MARK: - Thresholds

    func verdict(on: Double, off: Double, _ mode: FocusPolicy.Mode) -> FocusVerdict {
        FocusEvaluator.verdict(for: FocusJudgement(onTask: on, offTask: off), mode: mode)
    }

    @Test func relaxedIsOffOnlyWhenJevIsQuiteSure() {
        #expect(verdict(on: 0.15, off: 0.85, .relaxed) == .off)
        #expect(verdict(on: 0.1501, off: 0.8499, .relaxed) == .unclear)
        #expect(verdict(on: 0.60, off: 0.40, .relaxed) == .on)
        #expect(verdict(on: 0.5999, off: 0.4001, .relaxed) == .unclear)
        #expect(verdict(on: 0.5, off: 0.5, .relaxed) == .unclear)
        #expect(verdict(on: 0.99, off: 0.01, .relaxed) == .on)
    }

    @Test func strictIsOnOnlyWhenJevIsFairlySure() {
        #expect(verdict(on: 0.60, off: 0.40, .strict) == .on)
        #expect(verdict(on: 0.5999, off: 0.4001, .strict) == .off)
        #expect(verdict(on: 0.5, off: 0.5, .strict) == .off)
        #expect(verdict(on: 0.01, off: 0.99, .strict) == .off)
    }

    @Test func noJudgementFallsBackByMode() {
        #expect(FocusEvaluator.verdict(for: nil, mode: .relaxed) == .unclear)
        #expect(FocusEvaluator.verdict(for: nil, mode: .strict) == .off)
    }

    // MARK: - Keywords

    @Test func aKeywordWithADotIsASite() {
        let netflix = Foreground(app: "Arc", title: "Home", host: "netflix.com")
        let x = Foreground(app: "Arc", title: "Home", host: "x.com")
        let mobileX = Foreground(app: "Arc", title: "Home", host: "mobile.x.com")
        #expect(!FocusEvaluator.matches("x.com", netflix))
        #expect(FocusEvaluator.matches("x.com", x))
        #expect(FocusEvaluator.matches("X.com", mobileX))
        #expect(!FocusEvaluator.matches("x.com", Foreground(app: "Notes", title: "x.com ideas")))
        // An app whose name has a dot matches by its whole name.
        #expect(FocusEvaluator.matches("draw.io", Foreground(app: "draw.io", title: "Diagram")))
        // A pasted address is its site.
        #expect(FocusEvaluator.matches("https://www.netflix.com/browse", netflix))
    }

    @Test func otherKeywordsMatchTheAppTitleOrSite() {
        #expect(FocusEvaluator.matches("instagram", Foreground(app: "Instagram")))
        #expect(FocusEvaluator.matches("reddit", Foreground(app: "Arc", title: "r/swift", host: "reddit.com")))
        #expect(FocusEvaluator.matches("Lecture", Foreground(app: "Arc", title: "Floating point lecture", host: "youtube.com")))
        #expect(!FocusEvaluator.matches("netflix", xcode))
        #expect(!FocusEvaluator.matches("  ", xcode))
    }

    // MARK: - The cache key

    @Test func theSamePageInAnotherBrowserSharesAKey() {
        let chrome = Foreground(app: "Google Chrome", bundleID: "com.google.Chrome", title: "Floating point", host: "youtube.com")
        let arc = Foreground(app: "Arc", bundleID: "company.thebrowser.Browser", title: "Floating Point", host: "youtube.com")
        #expect(FocusCacheKey(question(chrome)) == FocusCacheKey(question(arc)))
    }

    @Test func anotherTitleOnTheSameSiteIsAnotherKey() {
        let lecture = Foreground(app: "Arc", title: "Floating point lecture", host: "youtube.com")
        let music = Foreground(app: "Arc", title: "Lofi beats", host: "youtube.com")
        #expect(FocusCacheKey(question(lecture)) != FocusCacheKey(question(music)))
    }

    @Test func withoutASiteTheAppIsThePlace() {
        let key = FocusCacheKey(question(xcode))
        #expect(key.place == "xcode")
        #expect(key.title == "psst — focusmonitor.swift")
    }

    @Test func thePolicyAndWhatTheJudgeReadsOfTheTaskArePartOfTheKey() {
        let id = UUID()
        let task = FocusTask(id: id, title: "Research personal AI", steps: ["Read 3 papers"])
        let base = FocusCacheKey(question(docs, task: task))
        #expect(base != FocusCacheKey(question(docs, task: task, policy: FocusPolicy(mode: .strict))))
        #expect(base != FocusCacheKey(question(docs, task: task, policy: FocusPolicy(mode: .relaxed, scope: "papers"))))
        #expect(base != FocusCacheKey(question(docs, task: FocusTask(id: id, title: "Research AI", steps: ["Read 3 papers"]))))
        #expect(base != FocusCacheKey(question(docs, task: FocusTask(id: UUID(), title: "Research personal AI",
                                                                     steps: ["Read 3 papers"]))))
    }

    @Test func checkingOffASubItemKeepsTheKey() {
        var task = makeTask("COMP 215")
        task.steps = [Step(id: UUID(), title: "Clone the repo")]
        let before = FocusCacheKey(question(docs, task: FocusTask(task)))
        task.steps[0].isDone = true
        #expect(FocusCacheKey(question(docs, task: FocusTask(task))) == before)
    }

    // MARK: - The effective policy

    @Test func aTaskWithoutFocusFollowsTheDefaultMode() {
        var settings = UserSettings.defaults
        settings.defaultFocusMode = .strict
        let task = makeTask("Essay")
        #expect(FocusPolicy.effective(for: task, settings: settings) == FocusPolicy(mode: .strict))
        var own = task
        own.focus = FocusPolicy(mode: .relaxed, scope: "writing")
        #expect(FocusPolicy.effective(for: own, settings: settings) == FocusPolicy(mode: .relaxed, scope: "writing"))
    }
}

struct LRUCacheTests {
    @Test func theLeastRecentlyUsedEntryGoesFirst() {
        var cache = LRUCache<String, Int>(capacity: 3)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        cache.insert(3, for: "c")
        #expect(cache.value(for: "a") == 1)   // a is now the most recent
        cache.insert(4, for: "d")             // so b goes
        #expect(cache.count == 3)
        #expect(cache.peek("b") == nil)
        #expect(cache.peek("a") == 1)
        #expect(cache.peek("c") == 3)
        #expect(cache.peek("d") == 4)
    }

    @Test func peekingDoesntCountAsUse() {
        var cache = LRUCache<String, Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        _ = cache.peek("a")
        cache.insert(3, for: "c")
        #expect(cache.peek("a") == nil)
        #expect(cache.peek("b") == 2)
    }

    @Test func replacingAnEntryEvictsNothing() {
        var cache = LRUCache<String, Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        cache.insert(10, for: "a")
        #expect(cache.count == 2)
        #expect(cache.peek("a") == 10)
        #expect(cache.peek("b") == 2)
    }

    @Test func aFullFocusCacheStaysAtItsCap() {
        var cache = LRUCache<FocusCacheKey, FocusVerdict>(capacity: FocusMonitor.cacheSize)
        for index in 0..<(FocusMonitor.cacheSize + 25) {
            cache.insert(.on, for: FocusCacheKey(question(Foreground(app: "Arc", title: "Page \(index)", host: "example.com"))))
        }
        #expect(cache.count == 500)
        #expect(cache.peek(FocusCacheKey(question(Foreground(app: "Arc", title: "Page 0", host: "example.com")))) == nil)
        #expect(cache.peek(FocusCacheKey(question(Foreground(app: "Arc", title: "Page 524", host: "example.com")))) == .on)
    }
}
