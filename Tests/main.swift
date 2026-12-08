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
        var streaks: [String: Int] = [:]
        var ready: Set<String> = []
        return NotifyParser.consumeReadyTransitions(prev: &prev, current: current, pendingSIDs: [],
                                                    subSessions: subs, knownSessions: Set(current.keys),
                                                    idleStreaks: &streaks, readySessions: &ready,
                                                    confirmPolls: 1).ready
    }
    /// Full-state consume with explicit hold (badge lifecycle / hold cases).
    func consumeFull(_ prev: inout [String: String], _ current: [String: String],
                     _ pendingSIDs: Set<String>, _ subs: Set<String>, _ known: Set<String>,
                     _ streaks: inout [String: Int], _ ready: inout Set<String>,
                     _ confirmPolls: Int) -> Int {
        return NotifyParser.consumeReadyTransitions(prev: &prev, current: current, pendingSIDs: pendingSIDs,
                                                    subSessions: subs, knownSessions: known,
                                                    idleStreaks: &streaks, readySessions: &ready,
                                                    confirmPolls: confirmPolls).ready
    }

    // Sub-session map extraction
    let subs = NotifyParser.extractSubSessionIDs(from: listPayload([("sub1", "main1"), ("sub2", "main1"), ("main1", nil), ("main2", nil)]))
    expect("submap count", subs?.count ?? -1, 2)
    expect("submap has sub1", subs?.contains("sub1") == nil ? 0 : 1, 1)
    expect("submap lacks main1", subs?.contains("main1") == false ? 1 : 0, 1)
    expect("submap parse fail", NotifyParser.extractSubSessionIDs(from: Data("garbage".utf8)) == nil ? 1 : 0, 1)

    // Transitions: busy -> idle of a MAIN session counts (hold = 1 poll for legacy cases)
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

    // Pending extraction
    let pendingData: Data = {
        let pend: [String: Any] = ["sid_p": ["permissions": [1], "forms": [], "pages": []]]
        return try! JSONSerialization.data(withJSONObject: ["pending": pend])
    }()
    expect("pending sids extracted", NotifyParser.extractPendingSIDs(from: pendingData).count, 1)
    expect("pending sids parse fail -> empty", NotifyParser.extractPendingSIDs(from: Data("nope".utf8)).count, 0)

    // HOLD (выдержка): idle 1-2 polls -> not counted; idle 3 polls -> ✓ (N=3)
    var ph: [String: String] = ["m1": "busy"]
    var sh: [String: Int] = [:]
    var rh: Set<String> = []
    let N = 3
    func holdPoll(_ label: String) -> Int {
        let outcome = NotifyParser.consumeReadyTransitions(prev: &ph, current: ["m1": "idle"],
                                                           pendingSIDs: [], subSessions: [],
                                                           knownSessions: ["m1"], idleStreaks: &sh,
                                                           readySessions: &rh, confirmPolls: N)
        print("  [trace] \(label): ready=\(outcome.ready) trace=\(outcome.debugLog) streaks=\(sh)")
        return outcome.ready
    }
    expect("hold: idle 1 poll -> not counted", holdPoll("poll1"), 0)
    expect("hold: idle 2 polls -> not counted", holdPoll("poll2"), 0)
    expect("hold: idle 3 polls -> counted", holdPoll("poll3"), 1)
    expect("hold: badge added on confirm", rh.contains("m1") ? 1 : 0, 1)

    // USER CASE: short pause between AI steps — idle 2 polls -> busy again -> cancelled
    var pc: [String: String] = ["m2": "busy"]
    var sc: [String: Int] = [:]
    var rc: Set<String> = []
    _ = consumeFull(&pc, ["m2": "idle"], [], [], ["m2"], &sc, &rc, N)   // streak 1
    _ = consumeFull(&pc, ["m2": "idle"], [], [], ["m2"], &sc, &rc, N)   // streak 2
    _ = consumeFull(&pc, ["m2": "busy"], [], [], ["m2"], &sc, &rc, N)   // busy again -> cancelled
    expect("hold: busy again cancels the candidate", sc.count, 0)
    let rc1 = consumeFull(&pc, ["m2": "idle"], [], [], ["m2"], &sc, &rc, N)
    expect("hold: after cancel a single idle poll is not an event", rc1, 0)

    // USER CASE: sub-session with parentID -> NEVER counted (even over the hold)
    var ps: [String: String] = ["sub_x": "busy"]
    let ss: Set<String> = ["sub_x"]
    var sst: [String: Int] = [:]
    var sr: Set<String> = []
    for _ in 0..<(N + 1) {
        expect("sub: idle poll never counts",
               consumeFull(&ps, ["sub_x": "idle"], [], ss, ["sub_x"], &sst, &sr, N), 0)
    }
    expect("sub: no badge appears", sr.count, 0)

    // USER CASE (fail-safe): session missing from the sessions list -> not counted;
    // once the list confirms it (known), a NEW busy->idle cycle counts normally.
    var pk: [String: String] = ["m_unknown": "busy"]
    var sk: [String: Int] = [:]
    var rk: Set<String> = []
    let rk0 = consumeFull(&pk, ["m_unknown": "idle"], [], [], ["m_unknown"], &sk, &rk, N)
    expect("outside map: idle poll does not count", rk0, 0)
    _ = consumeFull(&pk, ["m_unknown": "busy"], [], [], ["m_unknown"], &sk, &rk, N)
    let rk1 = consumeFull(&pk, ["m_unknown": "idle"], [], [], ["m_unknown"], &sk, &rk, N)
    print("  [trace] rk1: ready=\(rk1) streaks=\(sk) prev=\(pk)")
    expect("outside map -> confirmed main: hold poll 1 after busy -> no event", rk1, 0)
    func rkPoll(_ label: String) -> Int {
        print("  [pre] \(label): prev=\(pk) streaks=\(sk) known=[m_unknown]")
        let outcome = NotifyParser.consumeReadyTransitions(prev: &pk, current: ["m_unknown": "idle"],
                                                           pendingSIDs: [], subSessions: [],
                                                           knownSessions: ["m_unknown"], idleStreaks: &sk,
                                                           readySessions: &rk, confirmPolls: N)
        print("  [trace] \(label): ready=\(outcome.ready) trace=\(outcome.debugLog) streaks=\(sk)")
        return outcome.ready
    }
    expect("outside map -> confirmed main: hold poll 2 -> no event", rkPoll("rk2"), 0)
    expect("outside map -> confirmed main: hold poll 3 -> counts", rkPoll("rk3"), 1)

    // USER CASE: pending + idle -> "?" wins, never a "✓"
    var pp: [String: String] = ["m1": "busy"]
    let pend: Set<String> = ["m1"]
    var sp: [String: Int] = [:]
    var rp: Set<String> = []
    _ = consumeFull(&pp, ["m1": "idle"], pend, [], ["m1"], &sp, &rp, N)
    expect("pending: idle with pending -> no check", rp.count, 0)
    _ = consumeFull(&pp, ["m1": "idle"], [], [], ["m1"], &sp, &rp, N)
    expect("pending: cleared while idle -> still no check (no busy cycle)", rp.count, 0)

    // born-after-snapshot (sub): unknown session is never counted; classified sub never counts
    var pb: [String: String] = [:]
    var sb: Set<String> = ["old_main"]          // stale snapshot: does not contain new_sub
    var stb: [String: Int] = [:]
    var rb: Set<String> = []
    _ = consumeFull(&pb, ["new_sub": "busy"], [], sb, ["old_main"], &stb, &rb, 3)
    _ = consumeFull(&pb, ["new_sub": "idle"], [], sb, ["old_main"], &stb, &rb, 3)
    expect("born-after-snapshot sub: no event outside map", rb.count, 0)
    sb = ["old_main", "new_sub"]                // refreshed list classifies it as a sub
    for _ in 0..<3 {
        _ = consumeFull(&pb, ["new_sub": "idle"], [], sb, ["old_main", "new_sub"], &stb, &rb, 3)
    }
    expect("born-after-snapshot sub: classified sub never counts", rb.count, 0)

    // born-after-snapshot (main): the transition that happened while unknown is
    // lost on purpose (fail-safe); a NEW busy->idle cycle after the list confirms
    // the session counts normally.
    var pm: [String: String] = [:]
    var sm: Set<String> = ["old_main"]
    var stm: [String: Int] = [:]
    var rm: Set<String> = []
    _ = consumeFull(&pm, ["m_new": "busy"], [], ["old_main"], ["old_main"], &stm, &rm, 3)
    _ = consumeFull(&pm, ["m_new": "idle"], [], ["old_main"], ["old_main"], &stm, &rm, 3)
    expect("born-after-snapshot main: missed transition is not counted", rm.count, 0)
    sm = ["old_main", "m_new"]                  // refreshed list confirms it as main
    for _ in 0..<3 {
        _ = consumeFull(&pm, ["m_new": "idle"], [], ["old_main"], ["old_main", "m_new"], &stm, &rm, 3)
    }
    expect("born-after-snapshot main: long-idle without busy cycle stays silent", rm.count, 0)
    _ = consumeFull(&pm, ["m_new": "busy"], [], sm, ["old_main", "m_new"], &stm, &rm, 3)
        func bornHold(_ label: String) -> Int {
        let outcome = NotifyParser.consumeReadyTransitions(prev: &pm, current: ["m_new": "idle"],
                                                           pendingSIDs: [], subSessions: ["old_main"],
                                                           knownSessions: sm, idleStreaks: &stm,
                                                           readySessions: &rm, confirmPolls: 3)
        print("  [trace] \(label): ready=\(outcome.ready) trace=\(outcome.debugLog) streaks=\(stm) prev=\(pm)")
        return outcome.ready
    }
    let rmHold1 = bornHold("hold poll 1")
    expect("born-after-snapshot main: new cycle hold poll 1 -> no event", rmHold1, 0)
    let rmHold2 = bornHold("hold poll 2")
    expect("born-after-snapshot main: hold poll 2 -> no event", rmHold2, 0)
    let rmHold3 = bornHold("hold poll 3")
    expect("born-after-snapshot main: hold poll 3 -> counts", rmHold3, 1)

    // USER CASE: badge lifecycle — activity clears a session's badge immediately (hold = 1)
    var pl: [String: String] = [:]
    var sl: [String: Int] = [:]
    var rl: Set<String> = []
    _ = consumeFull(&pl, ["m1": "busy"], [], [], ["m1"], &sl, &rl, 1)
    expect("lifecycle: finish adds badge", consumeFull(&pl, ["m1": "idle"], [], [], ["m1"], &sl, &rl, 1), 1)
    expect("lifecycle: badge set has m1", rl.contains("m1") ? 1 : 0, 1)
    _ = consumeFull(&pl, ["m1": "busy"], [], [], ["m1"], &sl, &rl, 1)
    expect("lifecycle: new activity clears the badge", rl.count, 0)
    _ = consumeFull(&pl, ["m1": "busy"], [], [], ["m1"], &sl, &rl, 1)
    expect("lifecycle: new cycle counts again", consumeFull(&pl, ["m1": "idle"], [], [], ["m1"], &sl, &rl, 1), 1)
    expect("lifecycle: badge set has m1 again", rl.contains("m1") ? 1 : 0, 1)

    // USER CASE: partial activity (1 of 3) shrinks the counter
    var p9: [String: String] = ["a": "idle", "b": "idle", "c": "idle"]
    var rs9: Set<String> = ["a", "b", "c"]
    var sk9: [String: Int] = [:]
    _ = consumeFull(&p9, ["a": "busy", "b": "idle", "c": "idle"], [], ["a", "b", "c"], [], &sk9, &rs9, 1)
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
