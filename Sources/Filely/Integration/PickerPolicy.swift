import Foundation

/// Value-only decisions shared by live Accessibility integration and offline tests.
enum PickerPolicy {
    enum TransitionObservation: Equatable {
        case samePicker, unavailable, changed, cancelled
    }

    enum TransitionDecision: Equatable {
        case proceed, retry, stopChanged, stopCancelled, timedOut
    }

    /// A temporarily missing AX subtree is not evidence that the picker closed.
    /// Only the original picker becoming available can permit the next action.
    static func transitionDecision(_ observation: TransitionObservation, retryCount: Int, elapsed: TimeInterval,
                                   maximumRetries: Int = 8, timeout: TimeInterval = 3) -> TransitionDecision {
        if observation == .cancelled { return .stopCancelled }
        if observation == .changed { return .stopChanged }
        guard elapsed >= 0, elapsed < timeout, retryCount <= maximumRetries else { return .timedOut }
        if observation == .samePicker { return .proceed }
        return retryCount < maximumRetries ? .retry : .timedOut
    }

    static func canClassifyWindowAsPicker(hasNestedPanel: Bool, hasWebContent: Bool) -> Bool {
        !hasNestedPanel && !hasWebContent
    }

    enum ComposeScopeDecision: Equatable {
        case focused, single, unavailable, ambiguous
    }

    enum DraftNodeKind { case draft, branch, leaf }

    /// A named composer is one draft even if another named group and a body sit
    /// inside it. A plain labeled editor can be its own draft in other layouts.
    static func scanDrafts<Node: Hashable>(roots: [Node], kind: (Node) -> DraftNodeKind,
                                           children: (Node) -> [Node], withinBudget: () -> Bool)
        -> (drafts: [Node], complete: Bool) {
        var pending = Array(roots.reversed()), index = 0
        var seen = Set<Node>(), drafts = [Node]()
        while index < pending.count {
            guard seen.count < 1000, withinBudget() else { return (drafts, false) }
            let node = pending[index]
            index += 1
            guard seen.insert(node).inserted else { continue }
            switch kind(node) {
            case .draft:
                drafts.append(node)
                if drafts.count > 1 { return (drafts, true) }
            case .branch: pending.append(contentsOf: children(node).reversed())
            case .leaf: continue
            }
        }
        return (drafts, true)
    }

    static func composeScope(hasFocusedCompose: Bool, visibleComposeCount: Int) -> ComposeScopeDecision {
        if hasFocusedCompose { return .focused }
        if visibleComposeCount == 1 { return .single }
        return visibleComposeCount > 1 ? .ambiguous : .unavailable
    }

    static func isGmailPageURL(_ value: String) -> Bool {
        guard let url = URL(string: value) else { return false }
        return url.scheme?.lowercased() == "https" && url.host?.lowercased() == "mail.google.com"
    }

    static func canUseGmailContext(currentPageURL: String, hasMatchingRecentContext: Bool) -> Bool {
        isGmailPageURL(currentPageURL) || (currentPageURL.isEmpty && hasMatchingRecentContext)
    }

    static func canKeepContext(cachedWindowID: UInt, currentWindowID: UInt,
                               cachedPageURL: String, currentPageURL: String,
                               cachedWindowTitle: String, currentWindowTitle: String,
                               age: TimeInterval) -> Bool {
        guard cachedWindowID == currentWindowID, age >= 0, age < 45 else { return false }
        if !currentPageURL.isEmpty && currentPageURL != cachedPageURL { return false }
        if !currentWindowTitle.isEmpty && currentWindowTitle != cachedWindowTitle { return false }
        return true
    }

    static func isOpenPickerCandidate(role: String, buttonTitles: Set<String>, containsFileList: Bool) -> Bool {
        let names = Set(buttonTitles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return ["AXSheet", "AXWindow"].contains(role) && containsFileList && names.contains("cancel") &&
            !names.contains("save") && !names.isDisjoint(with: ["open", "choose", "upload", "select"])
    }

    static func isIdentifiedOpenPanel(role: String, identifier: String, hasDefault: Bool, hasCancel: Bool) -> Bool {
        ["AXSheet", "AXWindow"].contains(role) && identifier == "open-panel" && hasDefault && hasCancel
    }

    static func isMessageEditor(role: String, labels: [String]) -> Bool {
        ["AXTextArea", "AXTextField"].contains(role) &&
            labels.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "message body" }
    }

    static func unquotedBody(_ body: String) -> String {
        let lineBreak = body.range(of: #"(?im)^\s*(?:on [^\n]{2,450} wrote:|[- ]{2,}(?:original message|forwarded message)[- ]{2,})\s*$"#,
                                   options: .regularExpression)
        return lineBreak.map { String(body[..<$0.lowerBound]) } ?? body
    }

    enum BodyNode<Node> { case quoted, text(String), children([Node]) }

    static func authoredBody<Node: Hashable>(aggregate: String, children: [Node],
                                             inspect: (Node) -> BodyNode<Node>, withinBudget: () -> Bool) -> String {
        var visited = Set<Node>(), stack = Array(children.reversed()), pieces = [String]()
        var foundQuote = false
        while !stack.isEmpty, visited.count < 350, withinBudget() {
            let node = stack.removeLast()
            guard visited.insert(node).inserted else { continue }
            switch inspect(node) {
            case .quoted: foundQuote = true
            case .text(let text): if !text.isEmpty { pieces.append(text) }
            case .children(let childNodes): stack.append(contentsOf: childNodes.reversed())
            }
        }
        let text = foundQuote || aggregate.isEmpty || !stack.isEmpty ? pieces.joined(separator: "\n") : aggregate
        return unquotedBody(text)
    }

    static func isEditorToolbar(hasAttachFiles: Bool, editorCount: Int, matchesBody: Bool) -> Bool {
        hasAttachFiles && editorCount == 1 && matchesBody
    }

    static func canBridgeHiddenDraft(pickerOpen: Bool, observedAmbiguity: Bool, ageAtOpen: TimeInterval) -> Bool {
        pickerOpen && !observedAmbiguity && ageAtOpen >= 0 && ageAtOpen <= 5
    }

    static func isModernGoToField(fieldIdentifier: String, ancestorIdentifiers: [String], belongsToPicker: Bool) -> Bool {
        belongsToPicker && fieldIdentifier == "PathTextField" && ancestorIdentifiers.contains("GoToWindow")
    }

    static func canDispatchPickerKey(isTargetForeground: Bool, samePickerPresent: Bool, focusBelongsToPicker: Bool) -> Bool {
        isTargetForeground && samePickerPresent && focusBelongsToPicker
    }

    static func composeText(subject: String?, body: String?) -> String? {
        let subject = (subject ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var pieces = [String]()
        if !subject.isEmpty, subject.lowercased() != "new message" { pieces.append("Subject: \(subject)") }
        if !body.isEmpty, body != subject { pieces.append(body) }
        let text = pieces.joined(separator: "\n")
        return text.isEmpty ? nil : String(text.prefix(14_000))
    }
}
