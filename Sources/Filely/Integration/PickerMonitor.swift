import AppKit
import ApplicationServices
import FilelyCore

/// Coordinates use the Accessibility coordinate space: origin at the top left.
struct PickerSession: Equatable {
    let id: String
    let frame: CGRect
    let applicationName: String
    let applicationPID: pid_t
    let context: CapturedContext?

    static func == (lhs: PickerSession, rhs: PickerSession) -> Bool {
        lhs.id == rhs.id && lhs.frame == rhs.frame &&
        lhs.context?.text == rhs.context?.text && lhs.context?.source == rhs.context?.source
    }
}

enum PickerIntegrationError: LocalizedError {
    case accessibilityRequired
    case pickerClosed
    case fileUnavailable
    case navigationUnavailable
    case navigationUnconfirmed
    case selectionUnconfirmed
    case openFailed
    case cancelled
    case targetNotForeground
    case pickerUnavailable

    var errorDescription: String? {
        switch self {
        case .accessibilityRequired:
            return "Allow Filely in Accessibility settings to work with Chrome’s attachment window."
        case .pickerClosed:
            return "The attachment window changed. Open Attach in Chrome and choose the file again."
        case .fileUnavailable:
            return "This file is no longer available. Refresh your folder and try again."
        case .navigationUnavailable:
            return "Chrome’s attachment window didn’t expose its folder field. You can still choose the file in the normal picker."
        case .navigationUnconfirmed:
            return "Filely couldn’t confirm the folder change. Nothing was attached."
        case .selectionUnconfirmed:
            return "Filely couldn’t confirm the selected file. Check it in Chrome’s attachment window and press Open to finish."
        case .openFailed:
            return "Chrome’s attachment window is still open. Check the selection and press Open to finish."
        case .cancelled:
            return "Selection stopped because Filely was paused. Nothing else will be selected."
        case .targetNotForeground:
            return "Bring Chrome’s attachment window to the front, then choose the file again."
        case .pickerUnavailable:
            return "Filely couldn’t verify the attachment window. Reopen Attach in Chrome and try again."
        }
    }
}

/// Polls only the foreground supported application; AX work stays off the UI thread.
/// No context is written to disk or sent to a service.
@MainActor
final class PickerMonitor {
    var onConfirmedAttachment: (([AttachmentTrial.Entry]) -> Bool)?
    var isTrackingAttachments = true {
        didSet { if !isTrackingAttachments { attachmentObserver = AttachmentObserver() } }
    }
    private var attachmentObserver = AttachmentObserver()
    private var unsavedEvents: [AttachmentTrial.Entry] = []

    func suggestionsShown(in pickerID: String, usedPretrained: Bool) {
        guard isTrackingAttachments else { return }
        attachmentObserver.suggestionsShown(in: pickerID, usedPretrained: usedPretrained, now: ProcessInfo.processInfo.systemUptime)
    }

    var onContext: ((CapturedContext?) -> Void)?
    var onPicker: ((PickerSession?) -> Void)?
    var onStatus: ((String) -> Void)?
    var onDiagnostics: ((String) -> Void)?
    private(set) var lastDiagnostics = "Monitor has not started"

    static var isTrusted: Bool { AXIsProcessTrusted() }

    private let worker: PickerWorker
    private let allowedBundleIDs: Set<String>
    private let ownBundleID = Bundle.main.bundleIdentifier
    private var timer: Timer?
    private var pollInFlight = false
    private var selectionInFlight = false
    private var lastSession: PickerSession?
    private var lastContextText: String?
    private var lastStatus = ""
    private var generation = 0
    private var lastChromeDiagnostics = "No Chrome probe yet"

    /// The override is a test seam for a synthetic native Open panel.
    /// Production uses the defaults and requires an identified Gmail page.
    init(allowedBundleIDs: Set<String> = ["com.google.Chrome"], requiresGmailContext: Bool = true) {
        self.allowedBundleIDs = allowedBundleIDs
        self.worker = PickerWorker(requiresGmailContext: requiresGmailContext)
    }

    func start() {
        guard timer == nil else { return }
        generation += 1
        let newTimer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        newTimer.tolerance = 0.15
        timer = newTimer
        RunLoop.main.add(newTimer, forMode: .common)
        reportDiagnostics("Monitor started; trusted=\(Self.isTrusted)")
        poll()
    }

    func stop() {
        generation += 1
        timer?.invalidate()
        timer = nil
        pollInFlight = false
        worker.reset()
        attachmentObserver = AttachmentObserver()
        lastContextText = nil
        lastSession = nil
        onContext?(nil)
        onPicker?(nil)
        reportDiagnostics("Monitor stopped; trusted=\(Self.isTrusted)")
    }

    /// Call only in response to a deliberate user action, such as Enable button.
    func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if !Self.isTrusted {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
        poll()
    }

    func select(fileURL: URL, in session: PickerSession, completion: @escaping (Result<Void, Error>) -> Void) {
        guard !selectionInFlight else { return }
        guard Self.isTrusted else {
            reportDiagnostics("Polling; trusted=false")
            completion(.failure(PickerIntegrationError.accessibilityRequired))
            return
        }
        guard lastSession?.id == session.id,
              let app = NSRunningApplication(processIdentifier: session.applicationPID),
              allowedBundleIDs.contains(app.bundleIdentifier ?? "") else {
            completion(.failure(PickerIntegrationError.pickerClosed))
            return
        }
        selectionInFlight = true
        if isTrackingAttachments { attachmentObserver.suggestionAttempted(in: session.id, name: fileURL.lastPathComponent) }
        app.activate()
        beginSelectionWhenForeground(fileURL: fileURL, session: session, requestGeneration: generation, attempt: 0, completion: completion)
    }

    private func beginSelectionWhenForeground(fileURL: URL, session: PickerSession, requestGeneration: Int,
                                               attempt: Int, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            guard self.generation == requestGeneration, self.lastSession?.id == session.id else {
                self.selectionInFlight = false
                completion(.failure(PickerIntegrationError.cancelled))
                return
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == session.applicationPID else {
                if attempt < 18 {
                    self.beginSelectionWhenForeground(fileURL: fileURL, session: session, requestGeneration: requestGeneration, attempt: attempt + 1, completion: completion)
                } else {
                    self.selectionInFlight = false
                    completion(.failure(PickerIntegrationError.targetNotForeground))
                }
                return
            }
            self.worker.select(fileURL: fileURL, session: session) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.selectionInFlight = false
                    if case .success = result, self.generation == requestGeneration, self.isTrackingAttachments {
                        self.attachmentObserver.suggestionAccepted(in: session.id, name: fileURL.lastPathComponent)
                    }
                    completion(result)
                    self.poll()
                }
            }
        }
    }

    private func poll() {
        guard timer != nil, !pollInFlight, !selectionInFlight else { return }
        guard Self.isTrusted else {
            publish(PickerSnapshot(status: "Accessibility access is needed", context: nil, picker: nil))
            return
        }

        let front = NSWorkspace.shared.frontmostApplication
        var candidate: NSRunningApplication?
        if let front, allowedBundleIDs.contains(front.bundleIdentifier ?? "") {
            candidate = front
        } else if let front, front.bundleIdentifier == ownBundleID, let session = lastSession {
            // Filely’s settings or preview may briefly take focus. Keep the existing
            // picker visible, but never use this exception to start reading a new app.
            candidate = NSRunningApplication(processIdentifier: session.applicationPID)
        }
        guard let candidate, allowedBundleIDs.contains(candidate.bundleIdentifier ?? "") else {
            worker.reset()
            let frontID = front?.bundleIdentifier ?? "none"
            reportDiagnostics("front=\(frontID); no supported foreground app; last Chrome probe: \(lastChromeDiagnostics)")
            publish(PickerSnapshot(status: "Waiting for Chrome to be active", context: nil, picker: nil))
            return
        }
        pollInFlight = true
        let requestGeneration = generation
        worker.sample(pid: candidate.processIdentifier, name: candidate.localizedName ?? "Chrome", trackAttachments: isTrackingAttachments) { [weak self] snapshot in
            DispatchQueue.main.async {
                guard let self, self.generation == requestGeneration else { return }
                self.pollInFlight = false
                guard let snapshot else { return } // A selection already owns the AX worker.
                self.lastChromeDiagnostics = snapshot.diagnostics
                self.reportDiagnostics("front=\(front?.bundleIdentifier ?? "none"); \(snapshot.diagnostics)")
                self.publish(snapshot)
            }
        }
    }

    private func publish(_ snapshot: PickerSnapshot) {
        if isTrackingAttachments {
            if let draft = snapshot.attachmentDraft {
                unsavedEvents += attachmentObserver.observe(pickerID: snapshot.picker?.id, draft: draft,
                                                           selectedNames: snapshot.selectedNames, now: ProcessInfo.processInfo.systemUptime)
            } else {
                attachmentObserver = AttachmentObserver()
            }
            if !unsavedEvents.isEmpty, onConfirmedAttachment?(unsavedEvents) == true { unsavedEvents.removeAll() }
        }
        if snapshot.status != lastStatus {
            lastStatus = snapshot.status
            onStatus?(snapshot.status)
        }
        if snapshot.context?.text != lastContextText {
            lastContextText = snapshot.context?.text
            onContext?(snapshot.context)
        }
        if snapshot.picker != lastSession {
            lastSession = snapshot.picker
            onPicker?(snapshot.picker)
        }
    }

    private func reportDiagnostics(_ detail: String) {
        lastDiagnostics = "\(Date().formatted(date: .omitted, time: .standard)) · \(detail)"
        onDiagnostics?(lastDiagnostics)
    }
}

private struct PickerSnapshot {
    let status: String
    let context: CapturedContext?
    let picker: PickerSession?
    var diagnostics: String = ""
    var attachmentDraft: TrialDraftSnapshot?
    var selectedNames = Set<String>()
}

private struct PageContext {
    let windowID: CFHashCode
    let pageURL: String
    let windowTitle: String
    let context: CapturedContext
}

private final class PickerWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.filely.accessibility", qos: .userInitiated)
    private let requiresGmailContext: Bool
    private var cachedContext: PageContext?
    private var attachmentDraft: TrialDraftSnapshot?
    private var activePickerID: String?
    private var pickerOpenedAt = Date.distantPast
    private var attachmentScopeWindow: CFHashCode?
    private var attachmentPageURL: String?
    private var tracking = false
    private var lastCapture = Date.distantPast
    private var enhancedPIDs = Set<pid_t>()
    private var activePID: pid_t?
    private var selecting = false
    private let operationLock = NSLock()
    private var operationRevision = 0
    private var operationEpoch: Int { operationLock.withLock { operationRevision } }
    private var captureDiagnostics = "Capture not attempted"
    private var captureRequiresCacheInvalidation = false
    private var capturedEditor: AXUIElement?

    init(requiresGmailContext: Bool) { self.requiresGmailContext = requiresGmailContext }

    @discardableResult
    private func advanceOperationEpoch() -> Int {
        operationLock.withLock {
            operationRevision += 1
            return operationRevision
        }
    }

    func reset() {
        // Invalidate immediately, even if the worker is inside a slow AX read.
        // Queueing cancellation behind that read could otherwise allow its next
        // keyboard or Open action to run after the user paused Filely.
        advanceOperationEpoch()
        queue.async {
            self.cachedContext = nil
            self.capturedEditor = nil
            self.attachmentDraft = nil
            self.activePickerID = nil
            self.activePID = nil
            self.lastCapture = .distantPast
        }
    }

    func sample(pid: pid_t, name: String, trackAttachments: Bool, completion: @escaping (PickerSnapshot?) -> Void) {
        queue.async {
            guard !self.selecting else { completion(nil); return }
            self.tracking = trackAttachments && self.requiresGmailContext
            if !self.tracking { self.attachmentDraft = nil }
            completion(self.readSnapshot(pid: pid, name: name))
        }
    }

    private func readSnapshot(pid: pid_t, name: String) -> PickerSnapshot {
        if activePID != pid { cachedContext = nil; attachmentDraft = nil; activePID = pid }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        if !enhancedPIDs.contains(pid) {
            // Chrome exposes its web accessibility tree when an assistive client
            // requests enhanced accessibility. Unsupported apps ignore this.
            _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            enhancedPIDs.insert(pid)
        }
        let windowRead = AX.elementArrayResult(app, "AXWindows")
        let windows = windowRead.elements
        let focused = AX.element(app, "AXFocusedWindow")
        let main = AX.element(app, "AXMainWindow")
        var ordered = [AXUIElement]()
        for item in [focused, main].compactMap({ $0 }) + windows {
            if !ordered.contains(where: { CFEqual($0, item) }) { ordered.append(item) }
        }
        guard !ordered.isEmpty else {
            cachedContext = nil
            return PickerSnapshot(status: "Chrome isn’t exposing any windows", context: nil, picker: nil,
                                  diagnostics: "AXWindows error=\(windowRead.error.rawValue), count=\(windows.count); focusedWindow=\(focused != nil)")
        }
        let active = ordered[0]
        let picker = AX.nativePicker(in: active)
        // If Chrome exposes the sheet as its own focused window, only its
        // actual host can supply the tab and draft. A different open Gmail
        // window can never donate context to another site's chooser.
        var owner = active
        if let picker, CFEqual(active, picker) {
            let candidates = [AX.element(picker, "AXWindow"), AX.element(picker, "AXParent")].compactMap { $0 } + ordered
            if let host = candidates.first(where: {
                !CFEqual($0, picker) && AX.string($0, "AXRole") == "AXWindow" &&
                    (AX.hasAncestor(picker, equalTo: $0) || AX.containsNativePanel(picker, in: $0))
            }) { owner = host }
        }
        let webArea = AX.primaryWebArea(in: owner)
        let windowID = CFHash(owner)
        let windowTitle = AX.string(owner, "AXTitle")
        let webURL = webArea.map { AX.urlString($0, "AXURL") } ?? ""
        let documentURL = AX.urlString(owner, "AXDocument")
        // The host window identifies the actual tab when an extension side
        // panel also supplies a web area. Never borrow Gmail from another tab.
        let pageURL = webURL.isEmpty ? documentURL : webURL
        let diagnostics = "AXWindows error=\(windowRead.error.rawValue), count=\(windows.count); webArea=\(webArea != nil); picker=\(picker != nil); webURL=\(AX.safeOrigin(webURL)); documentURL=\(AX.safeOrigin(documentURL))"
        let isGmail = PickerPolicy.isGmailPageURL(pageURL)
        let changedDraftPage = attachmentScopeWindow != windowID || (!pageURL.isEmpty && pageURL != attachmentPageURL)
        if changedDraftPage { attachmentDraft = nil }
        let pickerID = picker.map { AX.sessionID(pid: pid, picker: $0) }
        let pickerTransition = activePickerID != pickerID
        if pickerTransition { activePickerID = pickerID; pickerOpenedAt = Date() }
        if let cachedContext,
           !PickerPolicy.canKeepContext(cachedWindowID: cachedContext.windowID, currentWindowID: windowID,
                                        cachedPageURL: cachedContext.pageURL, currentPageURL: pageURL,
                                        cachedWindowTitle: cachedContext.windowTitle, currentWindowTitle: windowTitle,
                                        age: Date().timeIntervalSince(cachedContext.context.capturedAt)) {
            self.cachedContext = nil
        }

        if isGmail, let webArea, (Date().timeIntervalSince(lastCapture) > 1.6 || picker != nil && cachedContext == nil || tracking && (pickerTransition || changedDraftPage)) {
            lastCapture = Date()
            let focus = AX.element(app, "AXFocusedUIElement")
            let previousDraft = attachmentDraft
            attachmentScopeWindow = windowID
            attachmentPageURL = pageURL
            if let context = captureContext(webArea: webArea, focused: picker == nil ? focus : nil, windowID: windowID) {
                cachedContext = PageContext(windowID: windowID, pageURL: pageURL, windowTitle: windowTitle, context: context)
            } else {
                // A native modal can remove the editor from Chrome's AX tree. Only
                // bridge a missing editor if this same window/page was just sampled.
                let canBridge = cachedContext.map {
                    PickerPolicy.canBridgeHiddenDraft(pickerOpen: picker != nil, observedAmbiguity: captureRequiresCacheInvalidation,
                        ageAtOpen: max(0, pickerOpenedAt.timeIntervalSince($0.context.capturedAt)))
                } ?? false
                if canBridge { attachmentDraft = previousDraft }
                else { cachedContext = nil; attachmentDraft = nil }
            }
        }

        let recentContext = cachedContext.flatMap { cached -> CapturedContext? in
            guard cached.windowID == windowID,
                  Date().timeIntervalSince(cached.context.capturedAt) < 45 else { return nil }
            return cached.context
        }
        let gmailVerified = PickerPolicy.canUseGmailContext(currentPageURL: pageURL, hasMatchingRecentContext: recentContext != nil)
        guard !requiresGmailContext || gmailVerified else {
            cachedContext = nil
            attachmentDraft = nil
            let status = pageURL.isEmpty ? (webArea == nil ? "Chrome’s web content is not available yet" : "Chrome isn’t exposing the page address") : "This Chrome page isn’t a verified Gmail page"
            return PickerSnapshot(status: status, context: nil, picker: nil, diagnostics: diagnostics + "; Gmail=false")
        }
        let draft = attachmentDraft.flatMap { ProcessInfo.processInfo.systemUptime - $0.capturedAt < 45 ? $0 : nil }
        guard let picker, let frame = AX.frame(picker) else {
            return PickerSnapshot(status: recentContext == nil ? "Open one Gmail draft to get suggestions" : "Gmail context is ready", context: recentContext, picker: nil,
                                  diagnostics: diagnostics + "; Gmail=true; contextCharacters=\(recentContext?.text.count ?? 0); \(captureDiagnostics)", attachmentDraft: draft)
        }
        let session = PickerSession(id: AX.sessionID(pid: pid, picker: picker), frame: frame,
                                    applicationName: name, applicationPID: pid, context: recentContext)
        return PickerSnapshot(status: recentContext == nil ? "The attachment window is ready; message context is unavailable" : "Finding files for this message",
                              context: recentContext, picker: session,
                              diagnostics: diagnostics + "; Gmail=true; contextCharacters=\(recentContext?.text.count ?? 0); \(captureDiagnostics)", attachmentDraft: draft,
                              selectedNames: tracking && draft != nil ? AX.selectedFileNames(in: picker) : [])
    }

    private func captureContext(webArea: AXUIElement, focused: AXUIElement?, windowID: CFHashCode) -> CapturedContext? {
        captureRequiresCacheInvalidation = false
        var focusedCompose: AXUIElement?
        var focusedRoles = [String]()
        if let focused, AX.hasAncestor(focused, equalTo: webArea) {
            var ancestor: AXUIElement? = focused
            for _ in 0..<24 {
                guard let node = ancestor, !CFEqual(node, webArea) else { break }
                focusedRoles.append("\(AX.string(node, "AXRole"))/\(AX.string(node, "AXSubrole"))")
                if AX.isComposeContainer(node) { focusedCompose = node; break }
                if AX.isMessageEditor(node) { focusedCompose = node }
                ancestor = AX.element(node, "AXParent")
            }
        }
        let scan = focusedCompose == nil ? AX.draftSurfaces(in: webArea) : (drafts: [], complete: true)
        let composeContainers = scan.drafts
        if !scan.complete {
            attachmentDraft = nil
            // An incomplete scan cannot prove uniqueness. The brief modal
            // bridge may retain the previous editor only when nothing conflicts.
            if let candidate = composeContainers.first {
                captureRequiresCacheInvalidation = capturedEditor.map { !AX.hasAncestor($0, equalTo: candidate) } ?? true
            }
            captureDiagnostics = "draft scan incomplete; visible draft candidates=\(composeContainers.count)"
            return nil
        }
        let surface: AXUIElement
        switch PickerPolicy.composeScope(hasFocusedCompose: focusedCompose != nil, visibleComposeCount: composeContainers.count) {
        case .focused: surface = focusedCompose!
        case .single: surface = composeContainers[0]
        case .unavailable, .ambiguous:
            captureRequiresCacheInvalidation = composeContainers.count > 1
            attachmentDraft = nil
            captureDiagnostics = "composeScopes=\(composeContainers.count); no unambiguous draft; focusedRoles=\(focusedRoles.joined(separator: ">"))"
            return nil
        }
        // Standalone Gmail compose and inline replies often expose the labeled
        // editor without a Compose dialog. Only use that editor and its own
        // verified attachment toolbar; never use the thread or inbox as a scope.
        let explicitBody = AX.isMessageEditor(surface) ? surface : nil
        let scope = explicitBody.flatMap { AX.draftContainer(for: $0, webArea: webArea) } ?? surface
        let controls = AX.descendants(scope, limit: 850, seconds: 0.55)
        let subjectField = controls.first {
            AX.string($0, "AXRole") == "AXTextField" && AX.controlLabels($0).contains("subject")
        }
        var subject = subjectField.map { AX.string($0, "AXValue") } ?? ""
        if subject.isEmpty {
            // Older Chrome trees may omit the subject field while retaining the
            // recognized Compose dialog's title. Strip its UI prefix once.
            if let label = [AX.string(scope, "AXTitle"), AX.string(scope, "AXDescription")].first(where: { $0.lowercased().hasPrefix("compose:") }) {
                subject = String(label.dropFirst("Compose:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let bodyControl = explicitBody ?? controls.first(where: AX.isMessageEditor)
        if tracking {
            attachmentDraft = bodyControl.flatMap { body in
                guard !CFEqual(scope, body) else { return nil }
                let key = "\(activePID ?? 0)-\(windowID)-\(CFHash(body))"
                return AX.attachmentState(scope: scope, key: key, body: body)
            }
        }
        let body = bodyControl.map(AX.authoredBody) ?? ""
        captureDiagnostics = "draftScope=true; subjectField=\(subjectField != nil); bodyControl=\(bodyControl != nil); focusedRoles=\(focusedRoles.joined(separator: ">"))"
        guard let text = PickerPolicy.composeText(subject: subject, body: body) else {
            captureRequiresCacheInvalidation = bodyControl != nil || subjectField != nil
            return nil
        }
        capturedEditor = bodyControl
        return CapturedContext(text: text, source: "Gmail · draft", capturedAt: Date())
    }

    func select(fileURL: URL, session: PickerSession, completion: @escaping (Result<Void, Error>) -> Void) {
        let epoch = advanceOperationEpoch()
        queue.async {
            guard self.operationEpoch == epoch else { completion(.failure(PickerIntegrationError.cancelled)); return }
            guard !self.selecting else { return }
            self.selecting = true
            let finish: (Result<Void, Error>) -> Void = { result in
                self.selecting = false
                completion(result)
            }
            let path = fileURL.standardizedFileURL.path
            var directory: ObjCBool = false
            guard fileURL.isFileURL, FileManager.default.fileExists(atPath: path, isDirectory: &directory), !directory.boolValue else {
                finish(.failure(PickerIntegrationError.fileUnavailable)); return
            }
            let app = AXUIElementCreateApplication(session.applicationPID)
            AXUIElementSetMessagingTimeout(app, 0.2)
            guard let picker = AX.matchingPicker(app: app, sessionID: session.id, pid: session.applicationPID) else {
                finish(.failure(PickerIntegrationError.pickerClosed)); return
            }
            if AX.goToField(app: app, picker: picker) == nil {
                guard AX.pressPickerKey(5, flags: [.maskCommand, .maskShift], app: app, session: session, retainedPicker: picker,
                                        isOperationCurrent: { self.operationEpoch == epoch }) else {
                    finish(.failure(PickerIntegrationError.targetNotForeground)); return
                }
            }
            self.awaitGoToField(app: app, picker: picker, session: session, path: path, epoch: epoch,
                                startedAt: ProcessInfo.processInfo.systemUptime, attempt: 0, finish: finish)
        }
    }

    private func selectionObservation(app: AXUIElement, picker: AXUIElement, session: PickerSession,
                                      epoch: Int) -> PickerPolicy.TransitionObservation {
        guard operationEpoch == epoch else { return .cancelled }
        guard AX.foregroundPID() == session.applicationPID else { return .changed }
        guard let current = AX.matchingPicker(app: app, sessionID: session.id, pid: session.applicationPID,
                                             retainedPicker: picker) else { return .unavailable }
        if AX.focusBelongsToPicker(app: app, picker: current) { return .samePicker }
        return AX.hasClearlyDifferentFocusedWindow(app: app, picker: current) ? .changed : .unavailable
    }

    private func awaitGoToField(app: AXUIElement, picker: AXUIElement, session: PickerSession, path: String,
                                epoch: Int, startedAt: TimeInterval, attempt: Int, finish: @escaping (Result<Void, Error>) -> Void) {
        queue.asyncAfter(deadline: .now() + 0.18) {
            var observation = self.selectionObservation(app: app, picker: picker, session: session, epoch: epoch)
            let field = observation == .samePicker ? AX.goToField(app: app, picker: picker) : nil
            if observation == .samePicker && field == nil { observation = .unavailable }
            switch PickerPolicy.transitionDecision(observation, retryCount: attempt,
                                                   elapsed: ProcessInfo.processInfo.systemUptime - startedAt) {
            case .retry:
                self.awaitGoToField(app: app, picker: picker, session: session, path: path, epoch: epoch,
                                    startedAt: startedAt, attempt: attempt + 1, finish: finish)
                return
            case .stopCancelled: finish(.failure(PickerIntegrationError.cancelled)); return
            case .stopChanged: finish(.failure(PickerIntegrationError.pickerClosed)); return
            case .timedOut: finish(.failure(PickerIntegrationError.pickerUnavailable)); return
            case .proceed: break
            }
            guard let field else { finish(.failure(PickerIntegrationError.navigationUnavailable)); return }
            guard self.operationEpoch == epoch else { finish(.failure(PickerIntegrationError.cancelled)); return }
            let result = AXUIElementSetAttributeValue(field, "AXValue" as CFString, path as CFString)
            guard result == .success, AX.string(field, "AXValue") == path else {
                finish(.failure(PickerIntegrationError.navigationUnavailable)); return
            }
            // Return is sent only after reading back our exact path from the
            // verified Go To Folder field, never to Gmail's compose view.
            guard AX.pressPickerKey(36, app: app, session: session, retainedPicker: picker, requiredFocusedElement: field,
                                    isOperationCurrent: { self.operationEpoch == epoch }) else {
                finish(.failure(PickerIntegrationError.navigationUnconfirmed)); return
            }
            self.awaitSelection(app: app, picker: picker, session: session, fileURL: URL(fileURLWithPath: path), epoch: epoch,
                                startedAt: ProcessInfo.processInfo.systemUptime, attempt: 0, finish: finish)
        }
    }

    private func awaitSelection(app: AXUIElement, picker: AXUIElement, session: PickerSession, fileURL: URL,
                                epoch: Int, startedAt: TimeInterval, attempt: Int, finish: @escaping (Result<Void, Error>) -> Void) {
        queue.asyncAfter(deadline: .now() + 0.22) {
            var observation = self.selectionObservation(app: app, picker: picker, session: session, epoch: epoch)
            if observation == .samePicker && (AX.goToField(app: app, picker: picker) != nil || !AX.selectedFileMatches(fileURL, in: picker)) {
                observation = .unavailable
            }
            switch PickerPolicy.transitionDecision(observation, retryCount: attempt,
                                                   elapsed: ProcessInfo.processInfo.systemUptime - startedAt) {
            case .retry:
                self.awaitSelection(app: app, picker: picker, session: session, fileURL: fileURL, epoch: epoch,
                                    startedAt: startedAt, attempt: attempt + 1, finish: finish)
                return
            case .stopCancelled: finish(.failure(PickerIntegrationError.cancelled)); return
            case .stopChanged: finish(.failure(PickerIntegrationError.pickerClosed)); return
            case .timedOut: finish(.failure(PickerIntegrationError.selectionUnconfirmed)); return
            case .proceed: break
            }
            // Recheck the same live picker immediately before Open. A temporarily
            // unavailable or replaced panel never inherits the earlier approval.
            guard self.selectionObservation(app: app, picker: picker, session: session, epoch: epoch) == .samePicker,
                  let button = AX.openButton(in: picker), AX.bool(button, "AXEnabled") != false,
                  self.operationEpoch == epoch,
                  AXUIElementPerformAction(button, "AXPress" as CFString) == .success else {
                finish(.failure(PickerIntegrationError.openFailed)); return
            }
            self.awaitDismissal(app: app, picker: picker, session: session, epoch: epoch,
                                startedAt: ProcessInfo.processInfo.systemUptime, absentSamples: 0, attempt: 0, finish: finish)
        }
    }

    private func awaitDismissal(app: AXUIElement, picker: AXUIElement, session: PickerSession, epoch: Int,
                                startedAt: TimeInterval, absentSamples: Int, attempt: Int,
                                finish: @escaping (Result<Void, Error>) -> Void) {
        queue.asyncAfter(deadline: .now() + 0.2) {
            guard self.operationEpoch == epoch else { finish(.failure(PickerIntegrationError.cancelled)); return }
            let missing = AX.matchingPicker(app: app, sessionID: session.id, pid: session.applicationPID, retainedPicker: picker) == nil
            let consecutiveAbsences = missing ? absentSamples + 1 : 0
            if consecutiveAbsences >= 2 {
                // One missing AX sample can be a transition. Two consecutive
                // absences after the accepted Open action confirm dismissal,
                // not network upload completion or email delivery.
                finish(.success(()))
            } else if PickerPolicy.transitionDecision(.unavailable, retryCount: attempt,
                                                       elapsed: ProcessInfo.processInfo.systemUptime - startedAt) == .retry {
                self.awaitDismissal(app: app, picker: picker, session: session, epoch: epoch,
                                    startedAt: startedAt, absentSamples: consecutiveAbsences, attempt: attempt + 1, finish: finish)
            } else {
                finish(.failure(PickerIntegrationError.openFailed))
            }
        }
    }
}

private enum AX {
    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    static func string(_ element: AXUIElement, _ name: String) -> String {
        value(element, name) as? String ?? ""
    }

    static func bool(_ element: AXUIElement, _ name: String) -> Bool? {
        value(element, name) as? Bool
    }

    static func urlString(_ element: AXUIElement, _ name: String) -> String {
        if let url = value(element, name) as? URL { return url.absoluteString }
        return string(element, name)
    }

    static func controlLabels(_ element: AXUIElement) -> [String] {
        ["AXDescription", "AXTitle", "AXPlaceholderValue"].map {
            string(element, $0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    static func element(_ source: AXUIElement, _ name: String) -> AXUIElement? {
        guard let result = value(source, name), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    static func elements(_ source: AXUIElement, _ name: String) -> [AXUIElement] {
        value(source, name) as? [AXUIElement] ?? []
    }

    static func elementArrayResult(_ source: AXUIElement, _ name: String) -> (elements: [AXUIElement], error: AXError) {
        var result: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(source, name as CFString, &result)
        return (result as? [AXUIElement] ?? [], error)
    }

    static func safeOrigin(_ raw: String) -> String {
        guard !raw.isEmpty else { return "missing" }
        guard let url = URL(string: raw), let scheme = url.scheme, let host = url.host else { return "not an absolute URL" }
        return "\(scheme)://\(host)"
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, "AXPosition"), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(element, "AXSize"), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions), dimensions.width > 100, dimensions.height > 100 else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    static func descendants(_ root: AXUIElement, limit: Int, seconds: TimeInterval, skipWeb: Bool = false) -> [AXUIElement] {
        let deadline = Date().addingTimeInterval(seconds)
        var pending = [root]
        var index = 0
        var visited = [CFHashCode: [AXUIElement]]()
        var result = [AXUIElement]()
        while index < pending.count, result.count < limit, Date() < deadline {
            let node = pending[index]
            index += 1
            let hash = CFHash(node)
            guard !(visited[hash] ?? []).contains(where: { CFEqual($0, node) }) else { continue }
            visited[hash, default: []].append(node)
            if skipWeb && string(node, "AXRole") == "AXWebArea" { continue }
            result.append(node)
            pending.append(contentsOf: elements(node, "AXChildren").prefix(180))
            pending.append(contentsOf: elements(node, "AXSheets").prefix(4))
        }
        return result
    }

    static func first(in root: AXUIElement, limit: Int, seconds: TimeInterval, matching predicate: (AXUIElement) -> Bool) -> AXUIElement? {
        let deadline = Date().addingTimeInterval(seconds)
        var pending = [root]
        var index = 0
        var visited = [CFHashCode: [AXUIElement]]()
        while index < pending.count, index < limit, Date() < deadline {
            let node = pending[index]
            index += 1
            let hash = CFHash(node)
            guard !(visited[hash] ?? []).contains(where: { CFEqual($0, node) }) else { continue }
            visited[hash, default: []].append(node)
            if predicate(node) { return node }
            let role = string(node, "AXRole")
            if ["AXToolbar", "AXTabGroup", "AXMenuBar", "AXSheet", "AXWebArea"].contains(role) { continue }
            pending.append(contentsOf: elements(node, "AXChildren").prefix(250))
        }
        return nil
    }

    static func primaryWebArea(in window: AXUIElement) -> AXUIElement? {
        let document = urlString(window, "AXDocument")
        let expectedOrigin = URL(string: document).flatMap { url in
            url.host.map { "\(url.scheme ?? "")://\($0)".lowercased() }
        }
        return first(in: window, limit: 900, seconds: 0.65) { node in
            guard string(node, "AXRole") == "AXWebArea" else { return false }
            let actual = urlString(node, "AXURL")
            if let expectedOrigin, !actual.isEmpty {
                return safeOrigin(actual).lowercased() == expectedOrigin
            }
            return true
        }
    }

    static func isComposeContainer(_ node: AXUIElement) -> Bool {
        let role = string(node, "AXRole")
        let subrole = string(node, "AXSubrole")
        let isDialog = role == "AXDialog" || subrole == "AXApplicationDialog" || subrole == "AXDialog"
        guard role == "AXGroup" || isDialog else { return false }
        // Gmail can expose its compose surface as a named group rather than
        // a dialog. Generic Gmail dialogs (settings, contacts, etc.) do not qualify.
        if [string(node, "AXTitle"), string(node, "AXDescription")].contains(where: { $0.lowercased().hasPrefix("compose:") }) { return true }
        guard isDialog else { return false }
        let controls = descendants(node, limit: 220, seconds: 0.15)
        let hasBody = controls.contains {
            string($0, "AXRole") == "AXTextArea" &&
                [string($0, "AXDescription"), string($0, "AXTitle")].contains(where: { $0.lowercased().contains("message body") })
        }
        let hasSubject = controls.contains {
            string($0, "AXRole") == "AXTextField" &&
                [string($0, "AXDescription"), string($0, "AXTitle")].contains(where: { $0.lowercased() == "subject" })
        }
        return hasBody && hasSubject
    }

    static func isMessageEditor(_ node: AXUIElement) -> Bool {
        let role = string(node, "AXRole")
        guard role == "AXTextArea" || role == "AXTextField" else { return false }
        return PickerPolicy.isMessageEditor(role: role, labels: controlLabels(node))
    }

    static func authoredBody(_ body: AXUIElement) -> String {
        let deadline = Date().addingTimeInterval(0.3)
        return PickerPolicy.authoredBody(aggregate: string(body, "AXValue"), children: elements(body, "AXChildren"),
                                         inspect: { node in
            let role = string(node, "AXRole")
            if role == "AXStaticText" { return .text(string(node, "AXValue")) }
            let classes = value(node, "AXDOMClassList") as? [String] ?? []
            if classes.contains("gmail_quote") || classes.contains("gmail_attr") ||
                role.lowercased() == "axblockquote" ||
                ["blockquote", "block quote"].contains(string(node, "AXRoleDescription").lowercased()) {
                return .quoted
            }
            return .children(elements(node, "AXChildren"))
        }, withinBudget: { Date() < deadline })
    }

    /// Enumerate independent editors without descending into identified composers,
    /// mail rows, quoted text, or nested web documents. Drafts can be siblings of
    /// a large inbox; reading every static text leaf can consume the entire poll.
    static func draftSurfaces(in webArea: AXUIElement) -> (drafts: [AXUIElement], complete: Bool) {
        let deadline = Date().addingTimeInterval(0.8)
        let leaves: Set<String> = ["AXWebArea", "AXStaticText", "AXHeading", "AXLink", "AXButton",
                                   "AXPopUpButton", "AXImage", "AXMenu", "AXTabGroup", "AXToolbar",
                                   "AXComboBox", "AXCheckBox"]
        return PickerPolicy.scanDrafts(roots: elements(webArea, "AXChildren"), kind: { node in
            let role = string(node, "AXRole")
            if leaves.contains(role) { return .leaf }
            if isMessageEditor(node) || (["AXGroup", "AXDialog", "AXWindow"].contains(role) && isComposeContainer(node)) {
                return .draft
            }
            return .branch
        }, children: { elements($0, "AXChildren") }, withinBudget: { Date() < deadline })
    }

    /// A focused body directly identifies draft text. Broaden the scope for the
    /// subject and attachment receipts only inside a local editor/toolbar pair.
    static func draftContainer(for body: AXUIElement, webArea: AXUIElement) -> AXUIElement? {
        var parent = element(body, "AXParent")
        var visited = Set<AXUIElement>()
        for _ in 0..<16 {
            guard let node = parent, !CFEqual(node, webArea), visited.insert(node).inserted else { break }
            let role = string(node, "AXRole")
            guard role != "AXWebArea" && role != "AXApplication" else { break }
            if isComposeContainer(node) { return node }
            // A new body can have many wrapper ancestors. Only a branching
            // ancestor can join it with its attachment or send controls.
            if elements(node, "AXChildren").count > 1 {
                let nodes = draftControls(in: node)
                let bodies = nodes.filter(isMessageEditor)
                let hasPaperclip = nodes.contains { item in
                    guard ["AXButton", "AXPopUpButton", "AXMenuButton"].contains(string(item, "AXRole")) else { return false }
                    return controlLabels(item).contains("attach files")
                }
                if PickerPolicy.isEditorToolbar(hasAttachFiles: hasPaperclip, editorCount: bodies.count,
                                                matchesBody: bodies.first.map { CFEqual($0, body) } ?? false) { return node }
                if bodies.count > 1 { break }
            }
            parent = element(node, "AXParent")
        }
        return nil
    }

    /// Reject incomplete or page-sized containers rather than treating them as
    /// an editor's toolbar. Do not traverse the text or quoted content of a body.
    private static func draftControls(in root: AXUIElement) -> [AXUIElement] {
        var pending = [root], index = 0, controls = [AXUIElement]()
        var seen = Set<AXUIElement>()
        let deadline = Date().addingTimeInterval(0.16)
        let leaves: Set<String> = ["AXTextArea", "AXTextField", "AXButton", "AXPopUpButton", "AXMenuButton",
                                   "AXStaticText", "AXImage", "AXLink", "AXComboBox"]
        while index < pending.count {
            guard index < 220, Date() < deadline else { return [] }
            let node = pending[index]
            index += 1
            guard seen.insert(node).inserted else { continue }
            let role = string(node, "AXRole")
            if role == "AXWebArea" { return [] }
            if leaves.contains(role) { controls.append(node) }
            else { pending.append(contentsOf: elements(node, "AXChildren")) }
        }
        return controls
    }

    static func hasAncestor(_ node: AXUIElement, equalTo ancestor: AXUIElement) -> Bool {
        var current: AXUIElement? = node
        for _ in 0..<40 {
            guard let candidate = current else { return false }
            if CFEqual(candidate, ancestor) { return true }
            if string(candidate, "AXRole") == "AXWebArea" { return false }
            current = element(candidate, "AXParent")
        }
        return false
    }

    static func nativePicker(in window: AXUIElement) -> AXUIElement? {
        let candidates = nativeContainerNodes(in: window).filter {
            ["AXSheet", "AXWindow"].contains(string($0, "AXRole"))
        }.sorted { string($0, "AXRole") == "AXSheet" && string($1, "AXRole") != "AXSheet" }
        for candidate in candidates {
            let role = string(candidate, "AXRole")
            guard role == "AXSheet" || role == "AXWindow" else { continue }
            if role == "AXWindow" {
                let nestedPanel = candidates.contains {
                    !CFEqual($0, candidate) && string($0, "AXRole") == "AXSheet" &&
                        string($0, "AXIdentifier") != "GoToWindow" && hasAncestor($0, equalTo: candidate)
                }
                // A browser host window can contain all the Open panel's controls,
                // but must never become the picker merely because its sheet is
                // temporarily unavailable during a modal transition.
                if nestedPanel { continue }
                let hasWebContent = first(in: candidate, limit: 900, seconds: 0.35) { string($0, "AXRole") == "AXWebArea" } != nil
                guard PickerPolicy.canClassifyWindowAsPicker(hasNestedPanel: nestedPanel, hasWebContent: hasWebContent) else { continue }
            }
            let directDefault = element(candidate, "AXDefaultButton")
            let directCancel = element(candidate, "AXCancelButton")
            let identifier = string(candidate, "AXIdentifier")
            if PickerPolicy.isIdentifiedOpenPanel(role: role, identifier: identifier,
                                                hasDefault: directDefault != nil, hasCancel: directCancel != nil) { return candidate }
            let nodes = nativeContainerNodes(in: candidate)
            let buttons = nodes.filter { string($0, "AXRole") == "AXButton" }
            let buttonIDs = Set(buttons.map { string($0, "AXIdentifier") })
            if PickerPolicy.isIdentifiedOpenPanel(role: role, identifier: identifier,
                                                hasDefault: buttonIDs.contains("OKButton"), hasCancel: buttonIDs.contains("CancelButton")) { return candidate }
            let names = Set(buttons.map { string($0, "AXTitle") })
            let hasFiles = nodes.contains { ["AXBrowser", "AXOutline", "AXTable", "AXCollection", "AXList"].contains(string($0, "AXRole")) }
            guard PickerPolicy.isOpenPickerCandidate(role: role, buttonTitles: names, containsFileList: hasFiles) else { continue }
            return candidate
        }
        return nil
    }

    static func containsNativePanel(_ picker: AXUIElement, in window: AXUIElement) -> Bool {
        nativeContainerNodes(in: window).contains { CFEqual($0, picker) }
    }

    static func sessionID(pid: pid_t, picker: AXUIElement) -> String { "\(pid)-\(CFHash(picker))" }

    static func matchingPicker(app: AXUIElement, sessionID: String, pid: pid_t, retainedPicker: AXUIElement? = nil) -> AXUIElement? {
        var windows = [AXUIElement]()
        for item in [element(app, "AXFocusedWindow"), element(app, "AXMainWindow")].compactMap({ $0 }) + elements(app, "AXWindows") {
            if !windows.contains(where: { CFEqual($0, item) }) { windows.append(item) }
        }
        if let retainedPicker {
            guard self.sessionID(pid: pid, picker: retainedPicker) == sessionID,
                  ["AXSheet", "AXWindow"].contains(string(retainedPicker, "AXRole")) else { return nil }
            // The original element was already classified as an Open panel.
            // During Go To, validate its identity in the live app hierarchy, not
            // the temporarily hidden Open/Cancel buttons or changing file list.
            if let focused = element(app, "AXFocusedUIElement"), hasAncestor(focused, equalTo: retainedPicker) {
                return retainedPicker
            }
            for window in windows.prefix(5) {
                if let same = nativeContainerNodes(in: window).first(where: { CFEqual($0, retainedPicker) }) { return same }
            }
            return nil
        }
        for window in windows.prefix(5) {
            if let picker = nativePicker(in: window), self.sessionID(pid: pid, picker: picker) == sessionID { return picker }
        }
        return nil
    }

    /// Finds panel topology without walking thousands of file rows or Gmail nodes.
    private static func nativeContainerNodes(in root: AXUIElement) -> [AXUIElement] {
        let deadline = Date().addingTimeInterval(0.35)
        let leafRoles: Set<String> = ["AXWebArea", "AXBrowser", "AXOutline", "AXTable", "AXCollection", "AXList", "AXRow", "AXCell",
                                      "AXStaticText", "AXTextField", "AXTextArea", "AXButton", "AXImage", "AXToolbar", "AXTabGroup"]
        var pending = [root]
        var index = 0
        var result = [AXUIElement]()
        var visited = [CFHashCode: [AXUIElement]]()
        while index < pending.count, result.count < 220, Date() < deadline {
            let node = pending[index]
            index += 1
            let hash = CFHash(node)
            guard !(visited[hash] ?? []).contains(where: { CFEqual($0, node) }) else { continue }
            visited[hash, default: []].append(node)
            let role = string(node, "AXRole")
            if role == "AXWebArea" { continue }
            result.append(node)
            guard !leafRoles.contains(role) else { continue }
            pending.append(contentsOf: elements(node, "AXSheets").prefix(8))
            pending.append(contentsOf: elements(node, "AXChildren").prefix(120))
        }
        return result
    }

    static func focusBelongsToPicker(app: AXUIElement, picker: AXUIElement) -> Bool {
        if let focused = element(app, "AXFocusedUIElement"), hasAncestor(focused, equalTo: picker) { return true }
        guard let window = element(app, "AXFocusedWindow") else { return false }
        return CFEqual(window, picker) || hasAncestor(window, equalTo: picker) || hasAncestor(picker, equalTo: window) ||
            nativeContainerNodes(in: window).contains(where: { CFEqual($0, picker) })
    }

    static func hasClearlyDifferentFocusedWindow(app: AXUIElement, picker: AXUIElement) -> Bool {
        guard let window = element(app, "AXFocusedWindow"), string(window, "AXRole") == "AXWindow",
              string(window, "AXIdentifier") != "GoToWindow", string(window, "AXSubrole") != "AXDialog" else { return false }
        if CFEqual(window, picker) || hasAncestor(window, equalTo: picker) || hasAncestor(picker, equalTo: window) { return false }
        // A different standard Chrome window is a real focus change; unknown
        // modal ancestry remains unavailable and is retried without sending keys.
        return string(window, "AXSubrole") == "AXStandardWindow"
    }

    static func foregroundPID() -> pid_t? {
        DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    }

    static func openButton(in picker: AXUIElement) -> AXUIElement? {
        let isOpenPanel = string(picker, "AXIdentifier") == "open-panel"
        return nativeContainerNodes(in: picker).first {
            string($0, "AXRole") == "AXButton" &&
                (isOpenPanel && string($0, "AXIdentifier") == "OKButton" ||
                    ["open", "choose", "upload", "select"].contains(string($0, "AXTitle").lowercased()))
        }
    }

    static func goToField(app: AXUIElement, picker: AXUIElement) -> AXUIElement? {
        guard let focused = element(app, "AXFocusedUIElement"),
              ["AXTextField", "AXComboBox"].contains(string(focused, "AXRole")),
              !string(focused, "AXSubrole").lowercased().contains("search"),
              !string(focused, "AXDescription").lowercased().contains("search") else { return nil }
        var ancestors = [focused]
        var ancestor = focused
        for _ in 0..<18 {
            guard let parent = element(ancestor, "AXParent"),
                  !ancestors.contains(where: { CFEqual($0, parent) }) else { break }
            ancestors.append(parent)
            if CFEqual(parent, picker) || string(parent, "AXRole") == "AXApplication" { break }
            ancestor = parent
        }
        let nodes = descendants(picker, limit: 350, seconds: 0.25, skipWeb: true)
        let belongsToPicker = ancestors.contains(where: { CFEqual($0, picker) }) || nodes.contains(where: { CFEqual($0, focused) })
        guard belongsToPicker else { return nil }
        // macOS 27's Go To sheet has these stable native identifiers and may
        // expose only "Go to:" plus a close button, without a Go button.
        if PickerPolicy.isModernGoToField(fieldIdentifier: string(focused, "AXIdentifier"),
                                          ancestorIdentifiers: ancestors.map { string($0, "AXIdentifier") },
                                          belongsToPicker: belongsToPicker) {
            return focused
        }
        let hasGo = nodes.contains {
            let labels = [string($0, "AXTitle"), string($0, "AXValue"), string($0, "AXDescription")].map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            let label = labels.joined(separator: " ")
            return label.contains("go to the folder") || label.contains("go to folder") ||
                labels.contains("go to:") ||
                (string($0, "AXRole") == "AXButton" && string($0, "AXTitle").lowercased() == "go")
        }
        guard hasGo else { return nil }
        return focused
    }

    /// Only inspect the selected compose subtree. Pasted links and quoted email
    /// lie in the editor and must never be treated as attachment confirmations.
    static func attachmentState(scope: AXUIElement, key: String, body: AXUIElement?) -> TrialDraftSnapshot? {
        guard let body else { return nil }
        let deadline = Date().addingTimeInterval(0.65)
        var pending = [scope]
        var index = 0
        var seen = Set<AXUIElement>()
        var chips: [String:String] = [:]
        var removers = 0
        var uploading = false
        while index < pending.count {
            guard index < 850, Date() < deadline else { return nil }
            let node = pending[index]
            index += 1
            guard !CFEqual(node, body), seen.insert(node).inserted else { continue }
            let role = string(node, "AXRole")
            switch role {
            case "AXLink":
                let rawURL = urlString(node, "AXURL")
                let description = string(node, "AXDescription")
                if let chip = GmailAttachmentLink.parse(url: rawURL.isEmpty ? urlString(node, "AXValue") : rawURL,
                                                        label: description.isEmpty ? string(node, "AXTitle") : description) {
                    chips[chip.id] = chip.name
                }
                continue
            case "AXButton":
                let labels = controlLabels(node)
                if labels.contains("remove attachment") { removers += 1 }
                if labels.contains(where: { $0.contains("cancel upload") }) { uploading = true }
                continue
            case "AXProgressIndicator": uploading = true; continue
            case "AXStaticText", "AXImage", "AXTextField", "AXTextArea", "AXComboBox", "AXPopUpButton": continue
            default: break
            }
            let children = elementArrayResult(node, "AXChildren")
            guard [.success, .attributeUnsupported, .noValue].contains(children.error) else { return nil }
            pending.append(contentsOf: children.elements)
        }
        // Requiring Gmail's Remove controls also rejects stray attachment links
        // outside the editable body. Extra removal controls can precede a link
        // becoming available while a large attachment is still transferring.
        guard removers >= chips.count else { return nil }
        return TrialDraftSnapshot(scope: key, completed: chips, uploading: uploading || removers > chips.count,
                                  capturedAt: ProcessInfo.processInfo.systemUptime)
    }

    static func selectedFileNames(in picker: AXUIElement) -> Set<String> {
        var names = Set<String>()
        let containers = descendants(picker, limit: 200, seconds: 0.12, skipWeb: true)
        var selection = [AXUIElement]()
        for node in containers {
            let role = string(node, "AXRole")
            if ["AXTable", "AXOutline", "AXList", "AXBrowser", "AXColumn", "AXCollection"].contains(role) {
                selection.append(contentsOf: elements(node, "AXSelectedRows"))
                selection.append(contentsOf: elements(node, "AXSelectedChildren"))
            } else if ["AXRow", "AXCell", "AXImage"].contains(role), bool(node, "AXSelected") == true { selection.append(node) }
        }
        for item in Set(selection).prefix(40) {
            for child in descendants(item, limit: 30, seconds: 0.05, skipWeb: true) {
                if let url = URL(string: urlString(child, "AXURL")), url.isFileURL { names.insert(url.lastPathComponent) }
                if ["AXStaticText", "AXTextField", "AXCell", "AXRow", "AXImage"].contains(string(child, "AXRole")) {
                    for attribute in ["AXTitle", "AXValue"] {
                        let value = string(child, attribute)
                        if !value.isEmpty { names.insert(value) }
                    }
                }
            }
        }
        return names
    }

    static func selectedFileMatches(_ file: URL, in picker: AXUIElement) -> Bool {
        let nodes = descendants(picker, limit: 650, seconds: 0.35, skipWeb: true)
        var selected = [AXUIElement]()
        for node in nodes {
            if bool(node, "AXSelected") == true { selected.append(node) }
            selected.append(contentsOf: elements(node, "AXSelectedChildren"))
            selected.append(contentsOf: elements(node, "AXSelectedRows"))
        }
        for node in selected {
            for item in descendants(node, limit: 35, seconds: 0.06, skipWeb: true) {
                if let url = URL(string: urlString(item, "AXURL")), url.isFileURL,
                   url.standardizedFileURL == file.standardizedFileURL { return true }
                if [string(item, "AXValue"), string(item, "AXTitle")].contains(file.lastPathComponent) { return true }
            }
        }
        return false
    }

    static func pressPickerKey(_ key: CGKeyCode, flags: CGEventFlags = [], app: AXUIElement,
                               session: PickerSession, retainedPicker: AXUIElement, requiredFocusedElement: AXUIElement? = nil,
                               isOperationCurrent: () -> Bool) -> Bool {
        guard isOperationCurrent() else { return false }
        guard let picker = matchingPicker(app: app, sessionID: session.id, pid: session.applicationPID,
                                         retainedPicker: retainedPicker) else { return false }
        let focused = element(app, "AXFocusedUIElement")
        if let requiredFocusedElement {
            guard let focused, CFEqual(focused, requiredFocusedElement) else { return false }
        }
        guard PickerPolicy.canDispatchPickerKey(isTargetForeground: foregroundPID() == session.applicationPID,
                                                 samePickerPresent: true, focusBelongsToPicker: focusBelongsToPicker(app: app, picker: picker)) else { return false }
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
        down.flags = flags
        up.flags = flags
        guard isOperationCurrent() else { return false }
        // Native Open panels may be hosted by AppKit's separate panel service.
        // Foreground delivery follows the real focused native control; process-only
        // delivery to Chrome can silently discard both Go To and Return.
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
