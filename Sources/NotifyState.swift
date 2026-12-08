//
//  NotifyState.swift
//  OpenChamber widget for Pock
//
//  Pure parsing/transition/zone/sleep/badge-geometry logic, shared between
//  the widget binary and the standalone test.
//

import Foundation
import AppKit
import CoreText

/// Aggregated "waiting for you" state from `/api/sessions/status`.
struct NotifyState: Equatable {
    /// "?" when at least one waiting session has forms or pages,
    /// "!" when only permissions are waiting, nil when nothing is waiting.
    let glyph: String?
    /// Number of distinct waiting sessionIDs.
    let count: Int
}

/// Click zones of the widget row [✓N][?N] [gap] [icon] — pure and testable.
enum WidgetClickZone {
    case resetReady   /// tap on the "✓N" badge: clear finished-session counter only
    case openUI       /// tap anywhere else ("?N", gap, icon, padding): activate the desktop app

    /// Resolve by the horizontal point inside the container.
    /// `readyFrameX` is the ✓ badge frame mapped into container coordinates
    /// (nil when the badge is hidden); ±1pt tolerance around the edges.
    static func resolve(pointX: CGFloat,
                        readyFrameX: (min: CGFloat, max: CGFloat)?,
                        readyHidden: Bool) -> WidgetClickZone {
        guard !readyHidden, let frameX = readyFrameX, frameX.max > frameX.min else { return .openUI }
        if pointX >= frameX.min - 1 && pointX <= frameX.max + 1 {
            return .resetReady
        }
        return .openUI
    }
}

/// Sleep suppression gate (pure, testable).
/// The widget goes fully silent (timers stopped, nothing drawn) whenever the
/// screens are asleep; on wake it does an instant poll and restores its state.
enum SleepGate {
    /// Suppressed when ANY of the conditions holds.
    static func suppressed(screensAsleep: Bool, appOccluded: Bool) -> Bool {
        screensAsleep || appOccluded
    }

    /// Whether a suppression transition actually changes state (idempotency guard:
    /// repeated sleep notifications while already asleep must not re-trigger).
    static func transitionNeeded(currentSuppressed: Bool, targetSuppressed: Bool) -> Bool {
        currentSuppressed != targetSuppressed
    }
}

/// OpenChamber 2.9+: local API requires a Bearer client token (issued by
/// POST /auth/session with the UI password). Auth 401 policy lives here.
enum AuthGate {
    /// 401 policy: re-issue the client token and retry once per poll cycle.
    /// `hadToken` — a token existed on the failed request; `isRetry` — this request
    /// already used a freshly issued token.
    static func shouldRetryAuthAfter401(hadToken: Bool, isRetry: Bool) -> Bool {
        hadToken && !isRetry
    }
}

enum NotifyParser {

    // MARK: - Waiting state (/api/sessions/status)

    /// Parse a `/api/sessions/status` payload.
    ///
    /// Only the `pending` subtree is inspected:
    /// `pending[<sessionID>] = { permissions: [...], forms: [...], pages: [...] }`.
    /// A session counts as waiting when any of the three arrays is non-empty.
    /// Keys of `pending` are sessionIDs, so distinctness is guaranteed by the dictionary.
    static func computeState(from data: Data) -> NotifyState? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pending = root["pending"] as? [String: Any] else {
            return nil
        }
        var hasQuestion = false
        var waiting = 0
        for (_, value) in pending {
            guard let entry = value as? [String: Any] else { continue }
            let permissions = (entry["permissions"] as? [Any])?.count ?? 0
            let forms       = (entry["forms"] as? [Any])?.count ?? 0
            let pages       = (entry["pages"] as? [Any])?.count ?? 0
            if permissions + forms + pages > 0 {
                waiting += 1
                if forms > 0 || pages > 0 {
                    hasQuestion = true
                }
            }
        }
        guard waiting > 0 else { return NotifyState(glyph: nil, count: 0) }
        return NotifyState(glyph: hasQuestion ? "?" : "!", count: waiting)
    }

    /// Extract `sid -> status` ("busy"/"idle") from the `sessions` subtree.
    /// Sessions without a string status are skipped.
    static func extractSessionStatuses(from data: Data) -> [String: String] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sessions = root["sessions"] as? [String: Any] else {
            return [:]
        }
        var result: [String: String] = [:]
        for (sid, value) in sessions {
            if let entry = value as? [String: Any], let status = entry["status"] as? String {
                result[sid] = status
            }
        }
        return result
    }

    // MARK: - Sub-session map (/api/session?limit=N)

    /// Set of sub-session (subagent) IDs: entries with a NON-EMPTY `parentID`.
    /// Documented marker: POST /api/session with parentID creates a child (subagent) session.
    /// Returns nil when the payload cannot be parsed at all (caller keeps the previous map).
    static func extractSubSessionIDs(from data: Data) -> Set<String>? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = root["data"] as? [Any] else {
            return nil
        }
        var subs = Set<String>()
        for item in items {
            guard let entry = item as? [String: Any] else { continue }
            let parent = entry["parentID"]
            if let s = parent as? String, !s.isEmpty {
                if let id = entry["id"] as? String { subs.insert(id) }
            }
        }
        return subs
    }

    // MARK: - busy -> idle transitions

    /// True when the ready badge should be hidden: no event at all, or the last
    /// event is older than `expiry`. Pure helper so tests can cover the timer.
    static func shouldExpireReady(lastEvent: Date?, now: Date, expiry: TimeInterval) -> Bool {
        guard let lastEvent = lastEvent else { return false }
        return now.timeIntervalSince(lastEvent) > expiry
    }

    /// Consume busy -> idle transitions of MAIN sessions (sub-sessions never count).
    /// `prev` is updated in place to become `current` afterwards.
    ///
    /// Anti false-ready rule (per review): a session spotted busy for the first time is
    /// UNCONFIRMED until the sub-session map refreshes past its appearance version.
    /// - If it turns idle while still unconfirmed, the transition is DEFERRED
    ///   (added to `pendingReady`) and resolved on a later poll, right after the
    ///   map classifies it: counted for a main session, dropped for a sub-session.
    /// - A session that vanishes before classification is never counted.
    ///
    /// Badge lifecycle (user request): `readySessions` tracks WHICH sessions are counted.
    /// A session finishing adds it to the set; a session going busy again removes its
    /// badge IMMEDIATELY. The same session finishing again later is a new event.
    ///
    /// `unconfirmedBusy` maps sid -> map version at first sighting (in place).
    /// `pendingReady` holds deferred transitions awaiting map confirmation (in place).
    /// Returns the number of newly finished main sessions since the previous poll.
    static func consumeReadyTransitions(prev: inout [String: String],
                                        current: [String: String],
                                        subSessions: Set<String>,
                                        unconfirmedBusy: inout [String: Int],
                                        pendingReady: inout Set<String>,
                                        readySessions: inout Set<String>,
                                        confirmedVersion: Int) -> Int {
        var ready = 0
        for (sid, status) in current {
            let seenAtVersion = unconfirmedBusy[sid]
            let confirmed = (seenAtVersion == nil) || (seenAtVersion! < confirmedVersion)
            if prev[sid] == "busy", status == "idle" {
                if confirmed {
                    if !subSessions.contains(sid) {
                        ready += 1
                        readySessions.insert(sid)
                    }
                } else {
                    pendingReady.insert(sid)
                }
            }
            /// New activity in a counted session clears its badge right away.
            if status == "busy", readySessions.contains(sid) {
                readySessions.remove(sid)
            }
        }
        /// Drop sessions that disappeared, so the map cannot grow without bound;
        /// a vanished session that reappears later must not produce a false transition.
        for sid in prev.keys where current[sid] == nil {
            prev.removeValue(forKey: sid)
        }
        for (sid, status) in current {
            prev[sid] = status
        }
        /// Resolve deferred transitions now that the map has classified them
        /// (map version moved past the sighting version).
        for sid in pendingReady {
            guard let seenAtVersion = unconfirmedBusy[sid], seenAtVersion < confirmedVersion else { continue }
            if !subSessions.contains(sid) {
                ready += 1
                readySessions.insert(sid)
            }
            unconfirmedBusy.removeValue(forKey: sid)
        }
        pendingReady = pendingReady.filter { unconfirmedBusy[$0] != nil }
        /// Prune unconfirmed entries for sessions that vanished (never counted, per review)
        /// or whose sighting the refreshed map has already classified.
        for sid in unconfirmedBusy.keys where current[sid] == nil || (unconfirmedBusy[sid] ?? 0) < confirmedVersion {
            if !pendingReady.contains(sid) {
                unconfirmedBusy.removeValue(forKey: sid)
            }
        }
        return ready
    }
}

// MARK: - Compact two-tier "✓N" badge (pure geometry)

/// Geometry of the compact two-tier "finished sessions" badge: a GREEN check
/// mark in the TOP tier (the LARGER one, ~60% of the remaining height ≈ 17pt
/// at panel 30), the WHITE counter in the BOTTOM tier (smaller, ~40% ≈ 11pt),
/// a 2pt GAP between the tiers. The block width follows the digit (1–3 chars)
/// but never clips a wider check — the check is centered over the digit.
struct ReadyBadgeLayout: Equatable {
    let checkHeight: CGFloat
    let digitHeight: CGFloat
    let checkFontSize: CGFloat
    let digitFontSize: CGFloat
    let checkWidth: CGFloat
    let digitWidth: CGFloat
    /// Rendered block width: max(check, digit), never content-driven beyond that.
    let badgeWidth: CGFloat
}

enum ReadyBadgeGeometry {
    /// The check is the LARGER tier (user review: make the digit smaller).
    static let checkHeightRatio: CGFloat = 0.6
    static let digitHeightRatio: CGFloat = 0.4
    /// Vertical gap between the check tier and the digit tier (user review).
    static let tierGap: CGFloat = 2

    /// `glyphSize(fontSize, text)` returns the EXACT glyph path size (the same
    /// CoreText .useGlyphPathBounds technique as GlyphView).
    static func layout(countText: String, panelHeight: CGFloat,
                       glyphSize: (CGFloat, String) -> CGSize) -> ReadyBadgeLayout {
        let available = panelHeight - tierGap
        let checkHeight = available * checkHeightRatio
        let digitHeight = available * digitHeightRatio
        let checkFontSize = largestFittingFontSize(text: "✓", fitHeight: checkHeight, glyphSize: glyphSize)
        let digitFontSize = largestFittingFontSize(text: countText, fitHeight: digitHeight, glyphSize: glyphSize)
        let check = glyphSize(checkFontSize, "✓")
        let digit = glyphSize(digitFontSize, countText)
        return ReadyBadgeLayout(checkHeight: checkHeight, digitHeight: digitHeight,
                                checkFontSize: checkFontSize, digitFontSize: digitFontSize,
                                checkWidth: ceil(check.width), digitWidth: ceil(digit.width),
                                badgeWidth: max(ceil(check.width), ceil(digit.width)))
    }

    /// Largest font size (1pt steps down from 44 — GlyphView convention) whose
    /// glyph path height fits `fitHeight`; never below 8pt.
    static func largestFittingFontSize(text: String, fitHeight: CGFloat,
                                       glyphSize: (CGFloat, String) -> CGSize) -> CGFloat {
        var size: CGFloat = 44
        while size >= 8 {
            if glyphSize(size, text).height <= fitHeight { return size }
            size -= 1
        }
        return 8
    }

    /// Exact glyph path size (width + height) of `text` at `fontSize`,
    /// semibold — the same CoreText .useGlyphPathBounds technique as GlyphView.
    static func measureGlyph(_ fontSize: CGFloat, _ text: String) -> CGSize {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).size
    }
}
