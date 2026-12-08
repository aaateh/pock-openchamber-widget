//
//  main.swift — standalone parser/transition/zone/sleep test.
//  Usage: parsertest <file.json> [...]           (status payload cases)
//         parsertest --transitions               (transition/zone/sleep unit cases)
//

import Foundation

var failures = 0
func expect(_ name: String, _ actual: Int, _ expected: Int) {
    let ok = actual == expected
    if !ok { failures += 1 }
    print("\(ok ? "PASS" : "FAIL") \(name): got \(actual), expected \(expected)")
}

func runTransitionCases() {
    func statusPayload(_ entries: [String: String]) -> Data {
        let sessions = entries.mapValues { ["status": $0] as Any }
        return try! JSONSerialization.data(withJSONObject: ["sessions": sessions])
    }
    func listPayload(_ entries: [(String, String?)]) -> Data {
        let items: [[String: Any]] = entries.map { parent in
            var e: [String: Any] = ["id": parent.0]
            if let p = parent.1 { e["parentID"] = p }
            return e
        }
        return try! JSONSerialization.data(withJSONObject: ["data": items])
    }
    // Convenience wrapper: fresh (empty) sets, version 0 — legacy cases.
    func consume(_ prev: inout [String: String], _ current: [String: String], _ subs: Set<String>) -> Int {
        var empty: [String: Int] = [:]
        var pending: Set<String> = []
        var ready: Set<String> = []
        return NotifyParser.consumeReadyTransitions(prev: &prev, current: current, subSessions: subs,
                                                    unconfirmedBusy: &empty, pendingReady: &pending,
                                                    readySessions: &ready, confirmedVersion: 0)
    }
    /// Full-state consume for badge lifecycle cases.
    func consumeFull(_ prev: inout [String: String], _ current: [String: String],
                     _ subs: Set<String>, _ unconfirmed: inout [String: Int],
                     _ pending: inout Set<String>, _ ready: inout Set<String>,
                     _ version: Int) -> Int {
        return NotifyParser.consumeReadyTransitions(prev: &prev, current: current, subSessions: subs,
                                                    unconfirmedBusy: &unconfirmed, pendingReady: &pending,
                                                    readySessions: &ready, confirmedVersion: version)
    }
    /// Mirror of NotifyWidget.consumeTransitions: register a newly spotted busy session
    /// as unconfirmed at the current map version.
    func spotBusy(_ unconfirmed: inout [String: Int], _ sid: String, _ version: Int) {
        if unconfirmed[sid] == nil { unconfirmed[sid] = version }
    }

    // Sub-session map extraction
    let subs = NotifyParser.extractSubSessionIDs(from: listPayload([("sub1", "main1"), ("sub2", "main1"), ("main1", nil), ("main2", nil)]))
    expect("submap count", subs?.count ?? -1, 2)
    expect("submap has sub1", subs?.contains("sub1") == nil ? 0 : 1, 1)
    expect("submap lacks main1", subs?.contains("main1") == false ? 1 : 0, 1)
    expect("submap parse fail", NotifyParser.extractSubSessionIDs(from: Data("garbage".utf8)) == nil ? 1 : 0, 1)

    // Transitions: busy -> idle of a MAIN session counts
    var prev: [String: String] = [:]
    prev["m1"] = "busy"
    prev["s1"] = "busy"           // sub-session, busy
    let subs2: Set<String> = ["s1"]
    let current = ["m1": "idle", "s1": "idle"]
    expect("main busy->idle counts", consume(&prev, current, subs2), 1)

    // Mixed: two main finish + one sub finishes + one stays busy
    var p: [String: String] = ["m1": "busy", "m2": "busy", "s1": "busy", "m3": "busy"]
    let c: [String: String] = ["m1": "idle", "m2": "idle", "s1": "idle", "m3": "busy"]
    expect("mixed: only main transitions", consume(&p, c, ["s1"]), 2)

    // New session appearing idle -> no event; appearing busy -> no event
    var p2: [String: String] = [:]
    expect("new idle session: no event", consume(&p2, ["m9": "idle"], []), 0)
    var p3: [String: String] = [:]
    expect("new busy session: no event", consume(&p3, ["m9": "busy"], []), 0)
    expect("busy->idle after first sighting", consume(&p3, ["m9": "idle"], []), 1)

    // Vanished session -> no false event when reappearing
    var p4: [String: String] = ["m1": "busy"]
    _ = consume(&p4, [:], [])
    expect("reappeared idle session: no false event", consume(&p4, ["m1": "idle"], []), 0)

    // prev map stays bounded
    var p5: [String: String] = ["gone1": "idle", "gone2": "busy"]
    _ = consume(&p5, ["m1": "idle"], [])
    expect("prev map pruned", p5.count, 1)

    // Status extraction
    let st = NotifyParser.extractSessionStatuses(from: statusPayload(["a": "busy", "b": "idle"]))
    expect("statuses extracted", st.count, 2)
    expect("statuses parse fail -> empty", NotifyParser.extractSessionStatuses(from: Data("nope".utf8)).count, 0)

    // REVIEW CASE: sub-session born AFTER the map snapshot must not produce a false ready.
    var p6: [String: String] = [:]
    var u6: [String: Int] = [:]
    var pend6: Set<String> = []
    var rs6: Set<String> = []
    var ver6 = 0
    let subsOld: Set<String> = ["known_sub"]
    spotBusy(&u6, "new_sub", ver6)
    expect("born-after-snapshot sub: registered unconfirmed", u6["new_sub"] ?? -1, 0)
    expect("born-after-snapshot sub: busy sighting is no event",
           NotifyParser.consumeReadyTransitions(prev: &p6, current: ["new_sub": "busy"],
                                                subSessions: subsOld, unconfirmedBusy: &u6,
                                                pendingReady: &pend6, readySessions: &rs6, confirmedVersion: ver6), 0)
    expect("born-after-snapshot sub: stale-map finish defers (no event)",
           NotifyParser.consumeReadyTransitions(prev: &p6, current: ["new_sub": "idle"],
                                                subSessions: subsOld, unconfirmedBusy: &u6,
                                                pendingReady: &pend6, readySessions: &rs6, confirmedVersion: ver6), 0)
    expect("born-after-snapshot sub: transition deferred", pend6.contains("new_sub") ? 1 : 0, 1)
    ver6 = 1
    let subsNew: Set<String> = ["known_sub", "new_sub"]
    expect("born-after-snapshot sub: no false ready after classification",
           NotifyParser.consumeReadyTransitions(prev: &p6, current: ["new_sub": "idle"],
                                                subSessions: subsNew, unconfirmedBusy: &u6,
                                                pendingReady: &pend6, readySessions: &rs6, confirmedVersion: ver6), 0)
    expect("born-after-snapshot sub: deferred dropped for sub", pend6.count, 0)
    expect("born-after-snapshot sub: unconfirmed pruned after classification", u6.count, 0)

    // Same story, but the session IS main: counts on the next poll after confirmation
    var p7: [String: String] = [:]
    var u7: [String: Int] = [:]
    var pend7: Set<String> = []
    var rs7: Set<String> = []
    var ver7 = 0
    spotBusy(&u7, "m_new", ver7)
    expect("born-after-snapshot main: busy sighting is no event",
           NotifyParser.consumeReadyTransitions(prev: &p7, current: ["m_new": "busy"],
                                                subSessions: [], unconfirmedBusy: &u7,
                                                pendingReady: &pend7, readySessions: &rs7, confirmedVersion: ver7), 0)
    _ = NotifyParser.consumeReadyTransitions(prev: &p7, current: ["m_new": "idle"],
                                             subSessions: [], unconfirmedBusy: &u7,
                                             pendingReady: &pend7, readySessions: &rs7, confirmedVersion: ver7)
    expect("born-after-snapshot main: stale-map finish defers", pend7.contains("m_new") ? 1 : 0, 1)
    ver7 = 1
    expect("born-after-snapshot main: counts on the next poll after confirmation",
           NotifyParser.consumeReadyTransitions(prev: &p7, current: ["m_new": "idle"],
                                                subSessions: [], unconfirmedBusy: &u7,
                                                pendingReady: &pend7, readySessions: &rs7, confirmedVersion: ver7), 1)
    expect("born-after-snapshot main: pending resolved", pend7.count, 0)

    // Session vanishes BEFORE the map confirms it: nothing is ever counted
    var p8: [String: String] = [:]
    var u8: [String: Int] = [:]
    var pend8: Set<String> = []
    var rs8: Set<String> = []
    let ver8 = 0
    spotBusy(&u8, "x", ver8)
    _ = NotifyParser.consumeReadyTransitions(prev: &p8, current: ["x": "busy"],
                                             subSessions: [], unconfirmedBusy: &u8,
                                             pendingReady: &pend8, readySessions: &rs8, confirmedVersion: ver8)
    _ = NotifyParser.consumeReadyTransitions(prev: &p8, current: [:],
                                             subSessions: [], unconfirmedBusy: &u8,
                                             pendingReady: &pend8, readySessions: &rs8, confirmedVersion: ver8)
    expect("vanished-before-confirm: unconfirmed pruned", u8.count, 0)
    expect("vanished-before-confirm: pending pruned", pend8.count, 0)
    expect("vanished-before-confirm: reappearance idle is no event",
           NotifyParser.consumeReadyTransitions(prev: &p8, current: ["x": "idle"],
                                                subSessions: [], unconfirmedBusy: &u8,
                                                pendingReady: &pend8, readySessions: &rs8, confirmedVersion: ver8), 0)

    // USER CASE: badge lifecycle — activity clears a session's badge immediately
    var pr: [String: String] = [:]
    var ur: [String: Int] = [:]
    var pendr: Set<String> = []
    var rs: Set<String> = []
    _ = consumeFull(&pr, ["m1": "busy"], [], &ur, &pendr, &rs, 0)
    expect("lifecycle: finish adds badge", consumeFull(&pr, ["m1": "idle"], [], &ur, &pendr, &rs, 0), 1)
    expect("lifecycle: badge set has m1", rs.contains("m1") ? 1 : 0, 1)
    _ = consumeFull(&pr, ["m1": "busy"], [], &ur, &pendr, &rs, 0)
    expect("lifecycle: new activity clears the badge", rs.count, 0)
    _ = consumeFull(&pr, ["m1": "busy"], [], &ur, &pendr, &rs, 0)
    expect("lifecycle: new cycle counts again", consumeFull(&pr, ["m1": "idle"], [], &ur, &pendr, &rs, 0), 1)
    expect("lifecycle: badge set has m1 again", rs.contains("m1") ? 1 : 0, 1)

    // USER CASE: partial activity (1 of 3) shrinks the counter
    var p9: [String: String] = ["a": "idle", "b": "idle", "c": "idle"]
    var rs9: Set<String> = ["a", "b", "c"]
    var u9: [String: Int] = [:]
    var pend9: Set<String> = []
    _ = consumeFull(&p9, ["a": "busy", "b": "idle", "c": "idle"], [], &u9, &pend9, &rs9, 0)
    expect("partial activity: 1 of 3 cleared", rs9.count, 2)
    expect("partial activity: remaining are b and c", rs9 == ["b", "c"] ? 1 : 0, 1)

    // USER CASE: expiry — pure timer decision (widget hides when true)
    let now = Date()
    expect("expiry: 6 min after last event -> hide",
           NotifyParser.shouldExpireReady(lastEvent: now.addingTimeInterval(-360), now: now, expiry: 300) ? 1 : 0, 1)
    expect("expiry: 4 min after last event -> keep",
           NotifyParser.shouldExpireReady(lastEvent: now.addingTimeInterval(-240), now: now, expiry: 300) ? 1 : 0, 0)
    expect("expiry: exactly at limit -> keep",
           NotifyParser.shouldExpireReady(lastEvent: now.addingTimeInterval(-300), now: now, expiry: 300) ? 1 : 0, 0)
    expect("expiry: no events at all -> nothing to hide",
           NotifyParser.shouldExpireReady(lastEvent: nil, now: now, expiry: 300) ? 1 : 0, 0)

    // CLICK ZONES: ✓ badge = reset only; everything else = activate the app
    func zone(_ x: CGFloat, _ frame: (min: CGFloat, max: CGFloat)?, hidden: Bool = false) -> Int {
        WidgetClickZone.resolve(pointX: x, readyFrameX: frame, readyHidden: hidden) == .resetReady ? 1 : 0
    }
    expect("zone: inside ✓ frame -> reset", zone(10, (min: 2, max: 21)), 1)
    expect("zone: left edge -1pt tolerance -> reset", zone(1, (min: 2, max: 21)), 1)
    expect("zone: right edge +1pt tolerance -> reset", zone(22, (min: 2, max: 21)), 1)
    expect("zone: waiting glyph area -> open app", zone(30, (min: 2, max: 21)), 0)
    expect("zone: icon area -> open app", zone(50, (min: 2, max: 21)), 0)
    expect("zone: far right -> open app", zone(100, (min: 2, max: 21)), 0)
    expect("zone: 2pt+ outside tolerance -> open app", zone(24, (min: 2, max: 21)), 0)
    expect("zone: hidden badge -> open app even over its frame", zone(10, (min: 2, max: 21), hidden: true), 0)
    expect("zone: hidden badge (nil frame) -> open app", zone(10, nil), 0)
    expect("zone: zero-width frame -> open app", zone(0, (min: 0, max: 0)), 0)

    // SLEEP GATE: state machine over a realistic timeline
    func sup(_ screens: Bool, _ occ: Bool) -> Bool { SleepGate.suppressed(screensAsleep: screens, appOccluded: occ) }
    func needed(_ cur: Bool, _ target: Bool) -> Bool { SleepGate.transitionNeeded(currentSuppressed: cur, targetSuppressed: target) }
    expect("sleep: awake->asleep suppressed", sup(true, false) ? 1 : 0, 1)
    expect("sleep: awake->asleep transition needed", needed(false, sup(true, false)) ? 1 : 0, 1)
    expect("sleep: asleep->awake not suppressed", sup(false, false) ? 1 : 0, 0)
    expect("sleep: asleep->awake transition needed", needed(true, sup(false, false)) ? 1 : 0, 1)
    expect("sleep: with waiting content still suppressed", sup(true, false) ? 1 : 0, 1)
    expect("sleep: no events still suppressed", sup(true, false) ? 1 : 0, 1)
    expect("sleep: repeated notification is idempotent", needed(true, sup(true, false)) ? 1 : 0, 0)
    expect("sleep: occlusion alone suppresses", sup(false, true) ? 1 : 0, 1)
    var cur = false
    var steps = 0
    for ev in [true, false, true, false] {
        let target = sup(ev, false)
        if needed(cur, target) { steps += 1; cur = target }
    }
    expect("sleep: 4-event cycle (sleep wake sleep wake) -> 4 transitions", steps, 4)
    // duplicated notifications inside the same state add nothing
    cur = true // already asleep: further sleep notifications are duplicates
    for ev in [true, true, true] {
        let target = sup(ev, false)
        if needed(cur, target) { steps += 1; cur = target }
    }
    expect("sleep: triple duplicate sleep adds no transitions", steps, 4)

    // AUTH 401 POLICY: re-issue token and retry once per poll cycle
    expect("auth: 401 with token on first attempt -> retry",
           AuthGate.shouldRetryAuthAfter401(hadToken: true, isRetry: false) ? 1 : 0, 1)
    expect("auth: 401 on retry -> stop (stay silent)",
           AuthGate.shouldRetryAuthAfter401(hadToken: true, isRetry: true) ? 1 : 0, 0)
    expect("auth: 401 without any token -> no retry",
           AuthGate.shouldRetryAuthAfter401(hadToken: false, isRetry: false) ? 1 : 0, 0)
    expect("auth: 401 without token on retry -> no retry",
           AuthGate.shouldRetryAuthAfter401(hadToken: false, isRetry: true) ? 1 : 0, 0)

    if failures > 0 { print("TRANSITION TESTS FAILED: \(failures)") } else { print("ALL TRANSITION TESTS PASSED") }
}

/// Compact two-tier "✓N" badge geometry (pure). Independent expectations are
/// recomputed by hand from the deterministic fake glyph metrics.
func runBadgeCases() {
    /// Fake glyph path metrics, SF-like: digit height = size × 0.62, width =
    /// chars × size × 0.6; the ✓ glyph is wider (0.85×size) and shorter (0.48×size).
    func fakeGlyphSize(_ size: CGFloat, _ text: String) -> CGSize {
        if text == "✓" {
            return CGSize(width: size * 0.85, height: size * 0.48)
        }
        return CGSize(width: CGFloat(text.count) * size * 0.6, height: size * 0.62)
    }
    func badge(_ count: String) -> ReadyBadgeLayout {
        ReadyBadgeGeometry.layout(countText: count, panelHeight: 30, glyphSize: fakeGlyphSize)
    }

    // 2pt gap between tiers; tiers split the REST: 28pt × (0.6 / 0.4)
    expect("badge: tier gap is 2pt", Int(ReadyBadgeGeometry.tierGap), 2)
    let b1 = badge("3")
    expect("badge: check tier = (30−2)×0.6 = 16.8", Int(b1.checkHeight * 10), 168)
    expect("badge: digit tier = (30−2)×0.4 = 11.2", Int(b1.digitHeight * 10), 112)
    // Font sizes: largest whose path height fits its tier
    // check: 0.48×s ≤ 16.8 → s = 35; digit: 0.62×s ≤ 11.2 → s = 18
    expect("badge: check font fills 16.8pt tier", Int(b1.checkFontSize), 35)
    expect("badge: digit font fills 11.2pt tier", Int(b1.digitFontSize), 18)
    // Width: max(check ceil(35×0.85) = 30, digit ceil(18×0.6) = 11) → check drives
    expect("badge: 1 digit — wider check drives the width (no clipping)",
           Int(b1.badgeWidth), 30)
    // 2 digits: 2×10.8 → 22 < 30 → the check still drives
    let b2 = badge("33")
    expect("badge: 2 digits — check still drives (30)", Int(b2.badgeWidth), 30)
    // 3 digits: 3×10.8 → 33 > 30 → the digit finally widens the block
    let b3 = badge("333")
    expect("badge: 3 digits widen the block to 33", Int(b3.badgeWidth), 33)
    expect("badge: width never shrinks and grows on the 3-digit counter",
           (b3.badgeWidth > b2.badgeWidth && b2.badgeWidth >= b1.badgeWidth) ? 1 : 0, 1)
    // Real CoreText metrics smoke check: tiers stay within the 30pt panel
    let real = ReadyBadgeGeometry.layout(countText: "12", panelHeight: 30,
                                         glyphSize: { ReadyBadgeGeometry.measureGlyph($0, $1) })
    expect("badge: real metrics — check tier 16.8pt", Int(real.checkHeight * 10), 168)
    expect("badge: real metrics — digit tier 11.2pt", Int(real.digitHeight * 10), 112)
    expect("badge: real metrics — block width fits the panel",
           real.badgeWidth <= 30 && real.badgeWidth > 0 ? 1 : 0, 1)

    if failures > 0 { print("BADGE TESTS FAILED: \(failures)") } else { print("ALL BADGE TESTS PASSED") }
}

let args = CommandLine.arguments
if args.contains("--transitions") {
    runTransitionCases()
    runBadgeCases()
    exit(failures > 0 ? 1 : 0)
}
for path in args.dropFirst() {
    guard let data = FileManager.default.contents(atPath: path) else {
        print("\(path): READ FAIL")
        continue
    }
    guard let state = NotifyParser.computeState(from: data) else {
        print("\(path): PARSE FAIL (no pending subtree / bad JSON)")
        continue
    }
    if let glyph = state.glyph {
        print("\(path): icon=[\(glyph)] count=\(state.count)")
    } else {
        print("\(path): hidden (nothing pending)")
    }
}
