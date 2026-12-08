//
//  NotifyWidget.swift
//  OpenChamber widget for Pock (Touch Bar)
//
//  Layout: [✓N][?N] [gap 6pt] [OpenChamber icon]
//  - "✓N" (steady, no blinking): main sessions that FINISHED since the last
//    poll/click. Sub-sessions (subagents, parentID set) never count.
//  - "?N" / "!N" (blinking ~0.6s): sessions waiting for the user right now.
//  - A 6pt gap separates the glyph group from the OpenChamber icon.
//  Click zones: ✓ badge = reset counter only; anything else = activate the
//  desktop OpenChamber app.
//  Nothing is rendered while neither state is present (zero width, timers stopped),
//  and the whole widget goes fully silent (timers + drawing) while the screens sleep.
//

import Foundation
import AppKit
import PockKit
import os
import CoreText

/// Draws a single-line glyph with the LARGEST font whose exact glyph path
/// still fits `fitHeight` (no clipping). Uses CoreText glyph path bounds,
/// not line-height estimates.
final class GlyphView: NSView {

    /// Filled by refit(): font whose glyph path fits the height, and the exact glyph size.
    private(set) var fittedFont: NSFont?
    private(set) var glyphSize: CGSize = .zero
    private var weight: NSFont.Weight
    private let fitHeight: CGFloat

    var text: String = "" {
        didSet {
            guard oldValue != text else { return }
            refit()
            needsDisplay = true
            invalidateIntrinsicContentSize()
        }
    }

    init(text: String, weight: NSFont.Weight, fitHeight: CGFloat) {
        self.text = text
        self.weight = weight
        self.fitHeight = fitHeight
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        refit()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Pick the largest font size whose exact glyph path height fits `fitHeight`.
    private func refit() {
        guard !text.isEmpty else {
            fittedFont = nil
            glyphSize = .zero
            return
        }
        var size: CGFloat = 44
        var found: NSFont?
        var bounds = CGSize.zero
        while size >= 8 {
            let font = NSFont.systemFont(ofSize: size, weight: weight)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            if b.height <= fitHeight {
                found = font
                bounds = b.size
                break
            }
            size -= 1
        }
        fittedFont = found
        glyphSize = bounds
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(glyphSize.width), height: NSView.noIntrinsicMetric)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let font = fittedFont, !text.isEmpty,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        /// Center the exact glyph path in the frame — fills the height, never clipped.
        ctx.textPosition = CGPoint(x: (bounds.width - b.width) / 2 - b.minX,
                                   y: (bounds.height - b.height) / 2 - b.minY)
        CTLineDraw(line, ctx)
    }
}

/// Compact two-tier "finished sessions" badge: a GREEN check mark (systemGreen)
/// in the top tier (the larger one, ~17pt at panel 30), a 2pt gap, the WHITE
/// counter below (~11pt). The width follows the digit; the check is centered
/// over it. Geometry comes from the pure ReadyBadgeGeometry; drawing uses
/// CTLine like GlyphView.
final class ReadyBadgeView: NSView {

    private(set) var layout: ReadyBadgeLayout?
    private let panelHeight: CGFloat

    var countText: String = "" {
        didSet {
            guard oldValue != countText else { return }
            refit()
            needsDisplay = true
            invalidateIntrinsicContentSize()
        }
    }

    init(panelHeight: CGFloat) {
        self.panelHeight = panelHeight
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        refit()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func refit() {
        guard !countText.isEmpty else {
            layout = nil
            return
        }
        layout = ReadyBadgeGeometry.layout(countText: countText, panelHeight: panelHeight,
                                           glyphSize: { ReadyBadgeGeometry.measureGlyph($0, $1) })
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(layout?.badgeWidth ?? 0), height: NSView.noIntrinsicMetric)
    }

    /// Draws one glyph centered horizontally in the badge and vertically in
    /// its tier (tierY = tier bottom in this view's bottom-up coordinates).
    private func drawGlyph(_ text: String, fontSize: CGFloat, color: NSColor,
                           tierY: CGFloat, tierHeight: CGFloat, ctx: CGContext) {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let width = layout?.badgeWidth ?? bounds.width
        ctx.textPosition = CGPoint(x: (width - b.width) / 2 - b.minX,
                                   y: tierY + (tierHeight - b.height) / 2 - b.minY)
        CTLineDraw(line, ctx)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let layout = layout, let ctx = NSGraphicsContext.current?.cgContext else { return }
        /// Top tier (~60% of the remaining height): green check, centered over
        /// the digit; sits ABOVE the 2pt gap.
        drawGlyph("✓", fontSize: layout.checkFontSize, color: NSColor.systemGreen,
                  tierY: layout.digitHeight + ReadyBadgeGeometry.tierGap,
                  tierHeight: layout.checkHeight, ctx: ctx)
        /// Bottom tier (~40%): white digit, same labelColor as other digits.
        drawGlyph(countText, fontSize: layout.digitFontSize, color: NSColor.labelColor,
                  tierY: 0, tierHeight: layout.digitHeight, ctx: ctx)
    }
}

final class NotifyWidget: NSObject, PKWidget {

    /// Deprecated by PockKit, still required by the protocol.
    /// The real identifier is the bundle's CFBundleIdentifier (local.pock.openchamber).
    static var identifier: String = "local.pock.openchamber"

    private static let widgetLog = OSLog(subsystem: "local.pock.openchamber", category: "poll")

    var customizationLabel: String = "OpenChamber"
    var view: NSView!

    // MARK: - UI

    private let panelHeight: CGFloat = 30          /// Touch Bar panel height.
    private let iconSide: CGFloat = 27             /// Icon side, just under the glyph height.
    private let iconGap: CGFloat = 6               /// Gap between the glyph group and the icon.
    private let container = NSView(frame: NSRect(x: 0, y: 0, width: 0, height: 30))
    private let rowStack = NSStackView(frame: .zero)
    private let readyView: ReadyBadgeView         /// compact badge: green ✓ over white N.
    private let waitingView: GlyphView             /// "?N" / "!N" — waiting for the user.
    private let iconGapView = NSView(frame: .zero) /// Fixed 6pt spacer before the icon.
    private let iconView = NSImageView(frame: .zero)
    private var hasIcon = false
    private var widthConstraint: NSLayoutConstraint!

    // MARK: - State

    private let urlSession: URLSession
    private var pollTimer: Timer?
    private var blinkTimer: Timer?
    private var blinkOn = true
    /// Normal cadence; doubles on failures up to 60s, resets on success.
    private var pollInterval: TimeInterval = 10
    private var inFlight = false
    /// Port resolved from ~/.config/openchamber/settings.json; cleared on request failure.
    private var cachedPort: Int?

    /// Ready ("session finished") state: WHICH sessions are counted, not just a number.
    /// A session's badge is removed as soon as it goes busy again (new activity);
    /// the whole badge hides when the set empties, on click, or after 5 minutes
    /// without new events.
    private var readySessions: Set<String> = []
    private var lastReadyAt: Date?
    /// sid -> last seen status; busy -> idle of a MAIN session is a ready event.
    private var prevStatuses: [String: String] = [:]
    /// Sub-session (subagent) IDs from the latest sessions list (parentID set);
    /// refreshed every ~60s (immediately when an unknown busy session appears).
    private var subSessions: Set<String> = []
    /// ALL session IDs from the latest sessions list — the "known sessions" set.
    /// Fail-safe (user request): a session NOT in this list is never counted,
    /// even if the list is truncated by the limit.
    private var knownSessions: Set<String> = []
    /// Hold (выдержка) counters: sid -> consecutive idle polls. A transition
    /// busy -> idle counts only after `readyConfirmPolls` polls.
    private var idleStreaks: [String: Int] = [:]
    private var listInFlight = false
    private var lastListFetch: Date?
    /// Last known waiting state, so the UI can be re-rendered after click-reset.
    private var lastWaitingGlyph: String?
    private var lastWaitingCount = 0
    /// Sleep suppression: when true, NO timers run and NOTHING is drawn.
    /// Counters and last states stay in memory and are restored on wake.
    private var suppressed = false
    /// OpenChamber 2.9+: local API requires a Bearer client token. The token is
    /// issued by POST /auth/session with the UI password from settings.json and
    /// lives ONLY in process memory (never logged, never written anywhere).
    private var clientToken = ""
    private var authBusy = false
    private var retriedAuthThisCycle = false

    /// Ready badge disappears after 5 minutes without new events (user preference).
    private static let readyExpiry: TimeInterval = 5 * 60
    /// Sessions-list refresh cadence (sub-session map).
    private static let listRefreshInterval: TimeInterval = 60

    private static let settingsPath = NSHomeDirectory() + "/.config/openchamber/settings.json"

    override required init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 8
        cfg.httpMaximumConnectionsPerHost = 1
        urlSession = URLSession(configuration: cfg)
        readyView = ReadyBadgeView(panelHeight: panelHeight)
        waitingView = GlyphView(text: "?", weight: .semibold, fitHeight: panelHeight - 1)
        super.init()
        setupUI()
        let click = NSClickGestureRecognizer(target: self, action: #selector(handleRowClick(_:)))
        click.allowedTouchTypes = .direct
        container.addGestureRecognizer(click)
        setupSleepObservers()
        /// If Pock rebuilds the touch bar WHILE the screens are asleep (it does),
        /// a fresh widget instance must start fully silent — not blinking in the dark.
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            suppressed = true
            logEvent("[OpenChamber] screens already asleep at init — starting silent (state restored on wake)")
        }
        schedulePoll(after: 1)
        logEvent("[OpenChamber] NotifyWidget initialized")
        if let f = waitingView.fittedFont, waitingView.glyphSize.height > 0 {
            logEvent("[OpenChamber] glyph fit: font \(Int(f.pointSize))pt, glyph \(waitingView.glyphSize.width)x\(waitingView.glyphSize.height)pt (panel \(Int(panelHeight))pt)")
        } else {
            logEvent("[OpenChamber] glyph fit FAILED, falling back to hidden glyph")
        }
    }

    deinit {
        pollTimer?.invalidate()
        blinkTimer?.invalidate()
        urlSession.invalidateAndCancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Sleep awareness

    private func setupSleepObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(self, selector: #selector(screensDidSleepNote),
                             name: NSWorkspace.screensDidSleepNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(screensDidWakeNote),
                             name: NSWorkspace.screensDidWakeNotification, object: nil)
        /// Occlusion is OBSERVED and logged only: Pock is a menu-bar app whose
        /// windows are usually not visible (verified: occlusion rawValue 8192 at init),
        /// so treating occlusion as sleep would silence the widget forever.
        /// Screen sleep fully covers the lid-closed case.
        NotificationCenter.default.addObserver(self, selector: #selector(occlusionChangedNote),
                                               name: NSApplication.didChangeOcclusionStateNotification, object: nil)
        logEvent("[OpenChamber] occlusion at init: \(NSApplication.shared.occlusionState.rawValue) (rawValue, 1 = visible)")
    }

    @objc private func screensDidSleepNote() {
        setSuppressed(true, reason: "screens did sleep")
    }

    @objc private func screensDidWakeNote() {
        setSuppressed(false, reason: "screens did wake")
    }

    @objc private func occlusionChangedNote() {
        logEvent("[OpenChamber] occlusion changed (observed, no suppression): \(NSApplication.shared.occlusionState.rawValue)", type: .debug)
    }

    /// Enter/exit full silence. Idempotent: repeated notifications are ignored.
    /// Content (waiting glyph, ready badges) stays in memory and is restored on wake.
    private func setSuppressed(_ on: Bool, reason: String) {
        guard SleepGate.transitionNeeded(currentSuppressed: suppressed, targetSuppressed: on) else {
            logEvent("[OpenChamber] \(reason): already \(suppressed ? "suppressed" : "awake"), no change", type: .debug)
            return
        }
        suppressed = on
        if on {
            logEvent("[OpenChamber] sleep (\(reason)): stopping timers, hiding content — will restore on wake (waiting=\(lastWaitingGlyph ?? "-"), ready=\(readySessions.count))")
            pollTimer?.invalidate()
            pollTimer = nil
            blinkTimer?.invalidate()
            blinkTimer = nil
            collapse()
        } else {
            pollInterval = 10
            logEvent("[OpenChamber] wake (\(reason)): instant poll, restoring state (waiting=\(lastWaitingGlyph ?? "-"), ready=\(readySessions.count))")
            refreshUI()
            schedulePoll(after: 0.5)
        }
    }

    // MARK: - UI setup

    private func setupUI() {
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(equalToConstant: panelHeight).isActive = true
        widthConstraint = container.widthAnchor.constraint(equalToConstant: 0)
        /// Not strictly required: avoids "Unable to simultaneously satisfy" spam
        /// while the widget is collapsed to zero width.
        widthConstraint.priority = NSLayoutConstraint.Priority(999)
        widthConstraint.isActive = true

        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 2
        rowStack.translatesAutoresizingMaskIntoConstraints = false

        readyView.isHidden = true
        waitingView.isHidden = true
        rowStack.addArrangedSubview(readyView)
        rowStack.addArrangedSubview(waitingView)

        /// Fixed gap between the glyph group and the OpenChamber icon (user request).
        iconGapView.translatesAutoresizingMaskIntoConstraints = false
        iconGapView.isHidden = true
        rowStack.addArrangedSubview(iconGapView)

        /// Real OpenChamber icon (rendered from the app's own favicon.svg as a
        /// black+alpha template). Falls back silently if the resource is missing.
        if let icon = Bundle(for: NotifyWidget.self).image(forResource: "oc-icon-template") {
            icon.isTemplate = true
            iconView.image = icon
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconView.isHidden = true
            rowStack.addArrangedSubview(iconView)
            hasIcon = true
        }

        container.addSubview(rowStack)
        NSLayoutConstraint.activate([
            rowStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 2),
            rowStack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -2),
            rowStack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            rowStack.heightAnchor.constraint(equalToConstant: panelHeight),
            readyView.heightAnchor.constraint(equalToConstant: panelHeight),
            waitingView.heightAnchor.constraint(equalToConstant: panelHeight),
            iconGapView.widthAnchor.constraint(equalToConstant: iconGap),
        ])
        if hasIcon {
            NSLayoutConstraint.activate([
                iconView.widthAnchor.constraint(equalToConstant: iconSide),
                iconView.heightAnchor.constraint(equalToConstant: iconSide),
            ])
        }

        view = container
    }

    /// Blink applies to the waiting glyph AND the icon together.
    /// The ready badge ("✓N") never blinks.
    private func setBlinkAlpha(_ alpha: CGFloat) {
        waitingView.alphaValue = alpha
        if hasIcon { iconView.alphaValue = alpha }
    }

    // MARK: - UI refresh

    private func refreshUI() {
        assert(Thread.isMainThread)
        /// Sleep: force full silence no matter what data says (timers stay stopped).
        guard !suppressed else {
            collapse()
            return
        }
        let showWaiting = lastWaitingGlyph != nil
        let readyCount = readySessions.count
        let showReady = readyCount > 0
        let showAnything = showReady || showWaiting

        /// Compact two-tier badge: the digit below (1–3 chars), the green
        /// check drawn above it by ReadyBadgeView itself.
        let readyText = readyCount > 9 ? "9+" : (showReady ? "\(readyCount)" : "")
        readyView.countText = readyText
        readyView.isHidden = !showReady

        let waitingText: String
        if let glyph = lastWaitingGlyph, !glyph.isEmpty {
            waitingText = lastWaitingCount > 1 ? "\(glyph)\(lastWaitingCount)" : glyph
        } else {
            waitingText = ""
        }
        waitingView.text = waitingText
        waitingView.isHidden = !showWaiting

        if hasIcon {
            iconView.isHidden = !showAnything
            iconGapView.isHidden = !showAnything
        }

        let glyphW = showWaiting ? ceil(waitingView.glyphSize.width) : 0
        let readyW = showReady ? ceil(readyView.layout?.badgeWidth ?? 0) : 0
        let visibleCount = (showReady ? 1 : 0) + (showWaiting ? 1 : 0) + ((hasIcon && showAnything) ? 2 : 0) /// icon + its gap
        let spacingTotal = visibleCount > 1 ? CGFloat(visibleCount - 1) * rowStack.spacing : 0
        let iconW = (hasIcon && showAnything) ? iconSide : 0
        let gapW = (hasIcon && showAnything) ? iconGap : 0
        widthConstraint.constant = showAnything ? 2 + readyW + glyphW + iconW + gapW + spacingTotal + 2 : 0

        if showWaiting {
            if blinkTimer == nil {
                blinkOn = true
                setBlinkAlpha(1.0)
                blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                    guard let self = self else { return }
                    self.blinkOn.toggle()
                    self.setBlinkAlpha(self.blinkOn ? 1.0 : 0.25)
                }
            }
        } else {
            blinkTimer?.invalidate()
            blinkTimer = nil
            setBlinkAlpha(1.0)
        }

        /// Log computed frames on the next layout pass: proves nothing is clipped (.debug — no console noise).
        DispatchQueue.main.async {
            self.logEvent("[OpenChamber] layout: container=\(self.container.frame) ready=\(self.readyView.frame) waiting=\(self.waitingView.frame) gap=\(self.iconGapView.frame) icon=\(self.iconView.frame) glyphFits=\(self.waitingView.glyphSize.height <= self.panelHeight)", type: .debug)
        }
    }

    private func collapse() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        readyView.isHidden = true
        waitingView.isHidden = true
        if hasIcon {
            iconView.isHidden = true
            iconGapView.isHidden = true
        }
        setBlinkAlpha(1.0)
        widthConstraint.constant = 0
    }

    // MARK: - Unified log

    /// Per-review: high-frequency logs (poll/layout) go to .debug to keep the console quiet.
    private func logEvent(_ message: String, type: OSLogType = .default) {
        os_log("%{public}@", log: Self.widgetLog, type: type, message)
    }

    // MARK: - Polling

    private func schedulePoll(after interval: TimeInterval? = nil) {
        /// Sleep: never schedule timers while suppressed.
        guard !suppressed else { return }
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval ?? pollInterval, repeats: false) { [weak self] _ in
            self?.poll()
        }
    }

    private func poll() {
        guard !inFlight else { return }
        inFlight = true
        retriedAuthThisCycle = false
        guard let port = currentPort() else {
            inFlight = false
            backoff()
            schedulePoll()
            return
        }
        ensureToken(port: port, force: false) { [weak self] _ in
            guard let self = self else { return }
            self.performPoll(port: port, isRetry: false)
        }
    }

    /// One data request cycle (token is attached when available).
    private func performPoll(port: Int, isRetry: Bool) {
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/sessions/status") else {
            inFlight = false
            backoff()
            schedulePoll()
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        if !clientToken.isEmpty {
            request.setValue("Bearer \(clientToken)", forHTTPHeaderField: "Authorization")
        }
        urlSession.dataTask(with: request) { data, response, error in
            /// Hop to the main queue first: Timer.scheduledTimer needs a run loop,
            /// which URLSession's background queue does not have, and the shared
            /// state must stay single-threaded. The completion is one-shot, so a
            /// strong capture is safe here.
            DispatchQueue.main.async {
                self.inFlight = false
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if error == nil, status == 200, let data = data {
                    self.pollInterval = 10
                    self.cachedPort = port
                    let state = NotifyParser.computeState(from: data)
                    if state == nil {
                        self.logEvent("[OpenChamber] failed to parse status payload")
                    }
                    self.lastWaitingGlyph = state?.glyph
                    self.lastWaitingCount = state?.count ?? 0
                    self.expireReadyIfNeeded()
                    let before = self.readySessions.count
                    let newReady = self.consumeTransitions(from: data)
                    let after = self.readySessions.count
                    if newReady > 0 {
                        self.lastReadyAt = Date()
                        self.logEvent("[OpenChamber] session ready: +\(newReady) (total \(after))")
                    } else if after != before {
                        self.logEvent("[OpenChamber] ready counter updated: \(before) -> \(after) (activity in a counted session)", type: .debug)
                    }
                    self.refreshUI()
                    self.logEvent("[OpenChamber] poll ok (waiting=\(state?.count ?? -1) ready=\(after))", type: .debug)
                    self.refreshSubSessions(port: port)
                } else if status == 401 {
                    /// 401: re-issue the client token and retry ONCE per poll cycle.
                    let hadToken = !self.clientToken.isEmpty
                    if AuthGate.shouldRetryAuthAfter401(hadToken: hadToken, isRetry: isRetry) {
                        self.clientToken = ""
                        self.logEvent("[OpenChamber] 401 — re-issuing client token, retrying once", type: .debug)
                        self.ensureToken(port: port, force: true) { [weak self] _ in
                            guard let retrySelf = self else { return }
                            retrySelf.performPoll(port: port, isRetry: true)
                        }
                        return
                    }
                    /// Unauthorized even after a fresh token: show nothing, keep the normal cadence.
                    self.pollInterval = 10
                    self.lastWaitingGlyph = nil
                    self.lastWaitingCount = 0
                    self.expireReadyIfNeeded()
                    self.refreshUI()
                    self.logEvent("[OpenChamber] unauthorized (401), staying silent")
                } else {
                    /// Network failure: force a settings.json re-read next time, back off.
                    self.cachedPort = nil
                    self.backoff()
                    self.logEvent("[OpenChamber] poll failed (status=\(status)), next attempt in \(Int(self.pollInterval))s")
                }
                self.schedulePoll()
            }
        }.resume()
    }

    /// Counts busy -> idle transitions of MAIN sessions into "✓" events with a
    /// hold (выдержка, user request): readyConfirmPolls consecutive idle polls
    /// (~30s by default, tunable via UserDefaults "readyConfirmPolls").
    /// Fail-safe (per review): an unknown busy session forces an out-of-band
    /// sub-session map refresh; sessions missing from the sessions list, sub-
    /// sessions and sessions with pending items are never counted.
    private var readyConfirmPolls: Int {
        let v = UserDefaults.standard.integer(forKey: "readyConfirmPolls")
        return v >= 1 ? v : 3
    }

    private func consumeTransitions(from data: Data) -> Int {
        let statuses = NotifyParser.extractSessionStatuses(from: data)
        guard !statuses.isEmpty else { return 0 }
        var spottedNewBusy = false
        for (sid, st) in statuses where st == "busy" && prevStatuses[sid] == nil {
            spottedNewBusy = true
            break
        }
        if spottedNewBusy {
            lastListFetch = nil
            logEvent("[OpenChamber] new busy session spotted, forcing sub-session map refresh", type: .debug)
        }
        let pendingSIDs = NotifyParser.extractPendingSIDs(from: data)
        let outcome = NotifyParser.consumeReadyTransitions(prev: &prevStatuses,
                                                           current: statuses,
                                                           pendingSIDs: pendingSIDs,
                                                           subSessions: subSessions,
                                                           knownSessions: knownSessions,
                                                           idleStreaks: &idleStreaks,
                                                           readySessions: &readySessions,
                                                           confirmPolls: readyConfirmPolls)
        if !outcome.debugLog.isEmpty {
            logEvent("[OpenChamber] ready candidates: \(outcome.debugLog)", type: .debug)
        }
        return outcome.ready
    }

    private func expireReadyIfNeeded() {
        guard !readySessions.isEmpty else { return }
        if NotifyParser.shouldExpireReady(lastEvent: lastReadyAt, now: Date(), expiry: Self.readyExpiry) {
            let age = lastReadyAt.map { Int(Date().timeIntervalSince($0)) } ?? -1
            logEvent("[OpenChamber] ready counter expired (last event \(age)s ago) — hiding \(readySessions.count) badge(s)")
            readySessions = []
            lastReadyAt = nil
        }
    }

    // MARK: - Sub-session map

    /// Refreshes the sub-session (subagent) ID set at most once per minute
    /// (or immediately when an unknown busy session appears).
    /// The map is kept from the previous refresh on failure.
    private func refreshSubSessions(port: Int) {
        guard !listInFlight else { return }
        if let last = lastListFetch, Date().timeIntervalSince(last) < Self.listRefreshInterval {
            return
        }
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/session?limit=500") else { return }
        listInFlight = true
        lastListFetch = Date()
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        if !clientToken.isEmpty {
            request.setValue("Bearer \(clientToken)", forHTTPHeaderField: "Authorization")
        }
        urlSession.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.listInFlight = false
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if error == nil, status == 200, let data = data,
                   let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let items = root["data"] as? [[String: Any]],
                   let subs = NotifyParser.extractSubSessionIDs(from: data) {
                    self.subSessions = subs
                    self.knownSessions = Set(items.compactMap { $0["id"] as? String })
                    self.logEvent("[OpenChamber] sub-session map updated: \(subs.count) subs, \(self.knownSessions.count) known sessions")
                } else {
                    self.logEvent("[OpenChamber] sessions-list refresh failed (status=\(status)), keeping previous map")
                }
            }
        }.resume()
    }

    // MARK: - Auth (client token)

    /// Reads ONLY the desktopUiPassword key; the value never leaves the process
    /// (used solely as the /auth/session credential).
    private func readUiPassword() -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: Self.settingsPath)),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pw = root["desktopUiPassword"] as? String, !pw.isEmpty else {
            return nil
        }
        return pw
    }

    /// Issues a client token via POST /auth/session (OpenChamber 2.9+ auth).
    /// `force` — re-issue even when a token is cached (after a 401).
    private func ensureToken(port: Int, force: Bool, _ done: @escaping (Bool) -> Void) {
        if !force, !clientToken.isEmpty { return done(true) }
        if authBusy { return done(false) }
        guard let password = readUiPassword() else {
            clientToken = ""
            logEvent("[OpenChamber] no desktopUiPassword in settings — cannot authorize local API")
            return done(false)
        }
        authBusy = true
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/auth/session")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let body: [String: Any] = [
            "password": password,
            "trustDevice": true,
            "issueClientToken": true,
            "clientLabel": "OpenChamber Pock widget",
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        urlSession.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.authBusy = false
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if error == nil, status == 200, let data = data,
                   let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let token = root["clientToken"] as? String, !token.isEmpty {
                    self.clientToken = token
                    self.logEvent("[OpenChamber] client token issued", type: .debug)
                    done(true)
                } else {
                    self.logEvent("[OpenChamber] /auth/session failed (status=\(status)) — staying silent")
                    done(false)
                }
            }
        }.resume()
    }

    private func backoff() {
        pollInterval = min(pollInterval * 2, 60)
    }

    // MARK: - Port resolution

    /// Reads ONLY the desktopLocalPort key; never inspects or logs other content.
    private func currentPort() -> Int? {
        if let port = cachedPort { return port }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: Self.settingsPath)),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        if let port = root["desktopLocalPort"] as? Int { return port }
        if let port = root["desktopLocalPort"] as? NSNumber { return port.intValue }
        if let str = root["desktopLocalPort"] as? String, let port = Int(str) { return port }
        return nil
    }

    // MARK: - Actions

    /// Single tap handler for the whole row; the zone is resolved by the ACTUAL
    /// frame of the "✓N" badge: ✓ = reset counter only, everything else ("?N",
    /// gap, icon, padding) = activate the desktop OpenChamber app.
    @objc private func handleRowClick(_ gesture: NSClickGestureRecognizer) {
        let point = gesture.location(in: container)
        var readyFrameX: (min: CGFloat, max: CGFloat)?
        if readyView.window != nil {
            let frame = container.convert(readyView.bounds, from: readyView)
            readyFrameX = (min: frame.minX, max: frame.maxX)
        }
        switch WidgetClickZone.resolve(pointX: point.x,
                                       readyFrameX: readyFrameX,
                                       readyHidden: readyView.isHidden || readySessions.isEmpty) {
        case .resetReady:
            resetReadyCounter()
        case .openUI:
            openChamberApp()
        }
    }

    /// Clears the finished-session badges immediately.
    private func resetReadyCounter() {
        if !readySessions.isEmpty {
            logEvent("[OpenChamber] ready counter reset by click (had \(readySessions.count))")
            readySessions = []
            lastReadyAt = nil
            refreshUI()
        } else {
            logEvent("[OpenChamber] click on ready zone: nothing to reset", type: .debug)
        }
    }

    /// Activates the DESKTOP OpenChamber app: brings it to front when running,
    /// launches it when not. Never opens a browser, never touches the counter.
    private func openChamberApp() {
        logEvent("[OpenChamber] click: activating desktop OpenChamber app", type: .debug)
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/OpenChamber.app"),
                                           configuration: config) { _, error in
            if let error = error {
                NSLog("[OpenChamber] failed to activate OpenChamber.app: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Render/testing hooks

extension NotifyWidget {

    /// Force a state without polling (used only by the screenshot harness).
    func debugSetState(waitingGlyph: String?, waitingCount: Int, readySessions ready: Set<String>) {
        lastWaitingGlyph = waitingGlyph
        lastWaitingCount = waitingCount
        readySessions = ready
        if !ready.isEmpty { lastReadyAt = Date() }
        refreshUI()
    }

    /// Swap the template icon for a pre-colored (non-template) one so that an
    /// offscreen render keeps the Touch Bar look (system tinting does not run
    /// in a manual bitmap context). Adds the icon to the row if the widget was
    /// created without the bundled resource (screenshot harness case).
    func debugSetIcon(_ image: NSImage) {
        if !hasIcon {
            iconGapView.isHidden = false
            rowStack.addArrangedSubview(iconGapView)
            iconView.isHidden = false
            rowStack.addArrangedSubview(iconView)
            NSLayoutConstraint.activate([
                iconView.widthAnchor.constraint(equalToConstant: iconSide),
                iconView.heightAnchor.constraint(equalToConstant: iconSide),
            ])
            hasIcon = true
        }
        iconView.image = image
        iconView.image?.isTemplate = false
        refreshUI()
    }
}
