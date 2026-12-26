import ApplicationServices
import Foundation

// 接入（由主实现合并）：在 ClaudeDesktopAX.scan() 的 `for window in windows.prefix(8)`
// 循环体最开头、findSidebar 之前，对每个窗口调用
//     ClaudeProjectThreadAX.scan(window: window)
// 传入该窗口的 AXUIElement。必须早于 isCodeWindow(window) 的 continue，
// 否则 /epitaxy/ 窗口会先被跳过。辅助功能授权由 scan() 已有检查负责。
// 返回 nil 表示该窗口不是 Project 子线程；status 为 nil 表示只有链接、没有状态证据。

/// A strictly validated link to one thread of a Claude Project.
struct ClaudeProjectLink: Equatable {
    let projectID: String
    let threadID: String

    var url: String { "https://claude.ai/epitaxy/project/\(projectID)?thread=\(threadID)" }

    init?(_ raw: String) {
        guard let parts = URLComponents(string: raw),
              parts.scheme?.lowercased() == "https", parts.host == "claude.ai",
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let prefix = "/epitaxy/project/"
        let path = parts.percentEncodedPath
        guard path.hasPrefix(prefix) else { return nil }
        let project = String(path.dropFirst(prefix.count))
        let threads = (parts.percentEncodedQueryItems ?? []).filter {
            ($0.name.removingPercentEncoding ?? $0.name) == "thread"
        }
        guard Self.isID(project, prefix: "chan_"),
              threads.count == 1, let thread = threads[0].value,
              Self.isID(thread, prefix: "cmsg_") else { return nil }
        projectID = project
        threadID = thread
    }

    private static func isID(_ text: String, prefix: String) -> Bool {
        guard text.hasPrefix(prefix) else { return false }
        let body = text.dropFirst(prefix.count).utf8
        return !body.isEmpty && body.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }
}

struct ClaudeProjectThread: Equatable {
    let link: ClaudeProjectLink
    let title: String?
    /// "working", "waiting", or nil when this thread shows no state evidence.
    let status: String?
}

/// Every property is read on demand, so a node the reader does not ask about
/// is never fetched from the app.
protocol ClaudeProjectNode {
    var role: String { get }
    var subrole: String? { get }
    /// Accessible name (description, else title). Never the text content.
    var label: String? { get }
    /// Text content. The reader asks for this only on the single text node
    /// that makes up a role=status element, never on message text.
    var statusText: String? { get }
    var isEnabled: Bool { get }
    var children: [ClaudeProjectNode] { get }
}

enum ClaudeProjectThreadReader {
    struct Limits {
        var locateNodes = 2500
        var locateDepth = 45
        var signalNodes = 4000
        var signalDepth = 45
        var titleNodes = 200
    }

    private static let regionName = "thread messages"
    private static let panelName = "threads"
    private static let containerRoles: Set<String> = [
        "AXGroup", "AXScrollArea", "AXList", "AXSplitGroup", "AXTabGroup"
    ]
    private static let listRoles: Set<String> = ["AXList", "AXOutline", "AXTable"]
    /// Text and controls whose insides are never visited.
    private static let opaqueRoles: Set<String> = [
        "AXStaticText", "AXHeading", "AXLink", "AXTextArea", "AXTextField",
        "AXButton", "AXPopUpButton", "AXMenuButton", "AXImage"
    ]
    private static let statusSubroles: Set<String> = ["AXApplicationStatus", "AXApplicationAlert"]
    private static let workingLabels: Set<String> = ["claude is working"]
    private static let waitingLabels: Set<String> = [
        "awaiting input", "awaiting permission", "awaiting approval",
        "waiting for permission", "waiting for your permission",
        "waiting for approval", "waiting for your approval", "permission required"
    ]
    private static let allowLabels: Set<String> = [
        "allow", "allow once", "always allow", "allow always", "allow for this session"
    ]
    private static let denyLabels: Set<String> = ["deny", "don't allow", "reject"]
    /// Exact names only: a real title may well begin with one of these words.
    private static let headerControls: Set<String> = [
        "threads", "close", "close panel", "close thread", "close threads", "back",
        "back to threads", "more", "more options", "expand", "collapse", "minimize",
        "maximize", "new thread", "copy link", "resolve", "reopen", "search", "filter",
        "settings", "stop"
    ]

    /// `shouldStop` lets a caller impose a deadline; stopping counts as
    /// exceeding a limit, so no state is reported.
    static func read(pageURL: String, root: ClaudeProjectNode, limits: Limits = Limits(),
                     shouldStop: () -> Bool = { false }) -> ClaudeProjectThread? {
        guard let link = ClaudeProjectLink(pageURL) else { return nil }
        guard let place = locate(root, limits: limits, shouldStop: shouldStop) else {
            return ClaudeProjectThread(link: link, title: nil, status: nil)
        }
        let status = signal(in: place.region, limits: limits, shouldStop: shouldStop)
        let title = title(before: place, limits: limits, shouldStop: shouldStop)
        return ClaudeProjectThread(link: link, title: title, status: status)
    }

    // MARK: Locating the region

    private struct Place {
        let region: ClaudeProjectNode
        /// Siblings before each step, from the region outwards to the Threads
        /// panel. Nil when no enclosing container is named Threads.
        let preceding: [[ClaudeProjectNode]]?
    }

    private struct Entry {
        let node: ClaudeProjectNode
        let parent: Int
        let index: Int
        let depth: Int
        var isPanel = false
        var children: [ClaudeProjectNode] = []
    }

    /// Breadth first, so a panel is reached before the depths of the main
    /// conversation. Two regions at one level are ambiguous and match nothing.
    private static func locate(_ root: ClaudeProjectNode, limits: Limits,
                               shouldStop: () -> Bool) -> Place? {
        var queue = [Entry(node: root, parent: -1, index: 0, depth: 0)]
        var found: Int?
        var next = 0
        while next < queue.count {
            let current = next
            next += 1
            let depth = queue[current].depth
            if let found, depth > queue[found].depth { break }
            guard current < limits.locateNodes, !shouldStop() else { return nil }
            let node = queue[current].node
            let role = node.role
            guard !opaqueRoles.contains(role) else { continue }
            if containerRoles.contains(role) {
                guard node.subrole != "AXDocumentArticle" else { continue }
                let name = normalized(node.label)
                if name == regionName {
                    guard found == nil else { return nil }
                    found = current
                    continue
                }
                queue[current].isPanel = name == panelName
            }
            // The region is never a list item; lists are other threads' rows
            // or message content.
            guard found == nil, !listRoles.contains(role), depth < limits.locateDepth else { continue }
            let children = node.children
            queue[current].children = children
            for (index, child) in children.enumerated() {
                queue.append(Entry(node: child, parent: current, index: index, depth: depth + 1))
            }
        }
        guard let found else { return nil }
        var preceding: [[ClaudeProjectNode]] = []
        var step = found
        while queue[step].parent >= 0 {
            let parent = queue[step].parent
            preceding.append(Array(queue[parent].children.prefix(queue[step].index)))
            if queue[parent].isPanel { return Place(region: queue[found].node, preceding: preceding) }
            step = parent
        }
        return Place(region: queue[found].node, preceding: nil)
    }

    // MARK: State

    private static func signal(in region: ClaudeProjectNode, limits: Limits,
                               shouldStop: () -> Bool) -> String? {
        var stack: [(node: ClaudeProjectNode, depth: Int, inStatus: Bool)] =
            region.children.map { ($0, 1, false) }
        var visited = 0
        var working = false, waiting = false, allow = false, deny = false

        func note(_ name: String?) {
            guard let name else { return }
            if workingLabels.contains(name) { working = true }
            if waitingLabels.contains(name) { waiting = true }
        }

        while let (node, depth, inStatus) = stack.popLast() {
            visited += 1
            guard visited <= limits.signalNodes, depth <= limits.signalDepth,
                  !shouldStop() else { return nil }
            let role = node.role
            if role == "AXButton" {
                guard let name = normalized(node.label) else { continue }
                let isStop = name == "stop"
                let isAllow = allowLabels.contains(name), isDeny = denyLabels.contains(name)
                // An already answered request can leave its buttons disabled.
                guard isStop || isAllow || isDeny, node.isEnabled else { continue }
                working = working || isStop
                allow = allow || isAllow
                deny = deny || isDeny
                continue
            }
            // Alt text can come from a message, so an image counts only when
            // it belongs to a status element.
            if role == "AXImage" {
                if inStatus { note(normalized(node.label)) }
                continue
            }
            guard !opaqueRoles.contains(role) else { continue }
            var isStatus = false
            if role == "AXGroup" {
                let subrole = node.subrole
                isStatus = subrole.map(statusSubroles.contains) ?? false
                if subrole != "AXDocumentArticle" { note(normalized(node.label)) }
            } else if role == "AXProgressIndicator" || role == "AXBusyIndicator" {
                note(normalized(node.label))
            }
            let children = node.children
            if isStatus { note(normalized(soleText(children))) }
            for child in children { stack.append((child, depth + 1, inStatus || isStatus)) }
        }
        if waiting || (allow && deny) { return "waiting" }
        return working ? "working" : nil
    }

    /// The text of a status element holding exactly one text node. Anything
    /// richer could be streamed message content and is left unread.
    private static func soleText(_ children: [ClaudeProjectNode]) -> String? {
        var level = children
        for _ in 0..<3 {
            guard level.count == 1 else { return nil }
            let role = level[0].role
            if role == "AXStaticText" { return level[0].statusText }
            guard role == "AXGroup" else { return nil }
            level = level[0].children
        }
        return nil
    }

    // MARK: Title

    private static func title(before place: Place, limits: Limits,
                              shouldStop: () -> Bool) -> String? {
        guard let preceding = place.preceding else { return nil }
        var budget = limits.titleNodes
        func last(in node: ClaudeProjectNode, depth: Int) -> String? {
            guard budget > 0, depth <= 12, !shouldStop() else { return nil }
            budget -= 1
            let role = node.role
            if role == "AXButton" {
                guard let label = node.label?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let name = normalized(label), !headerControls.contains(name) else { return nil }
                return String(label.prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !opaqueRoles.contains(role), !listRoles.contains(role) else { return nil }
            for child in node.children.reversed() {
                if let title = last(in: child, depth: depth + 1) { return title }
            }
            return nil
        }
        for siblings in preceding {
            for sibling in siblings.reversed() {
                if let title = last(in: sibling, depth: 0) { return title }
            }
        }
        return nil
    }

    private static func normalized(_ label: String?) -> String? {
        guard let label else { return nil }
        let name = label.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines
                .union(CharacterSet(charactersIn: ".\u{2026}")))
        return name.isEmpty ? nil : name
    }
}

/// Reads attributes only: no actions, no focus changes, no window activation.
enum ClaudeProjectThreadAX {
    /// Wall-clock bound for one window, in addition to the node limits.
    private static let maximumSeconds: TimeInterval = 2

    static func scan(window: AXUIElement) -> ClaudeProjectThread? {
        guard let area = projectWebArea(in: window), let raw = Node.url(of: area),
              let link = ClaudeProjectLink(raw) else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + maximumSeconds
        let result = ClaudeProjectThreadReader.read(
            pageURL: raw, root: Node(element: area),
            shouldStop: { ProcessInfo.processInfo.systemUptime > deadline })
        // The user may have switched threads during the scan; the signals
        // could then belong to either one.
        guard Node.url(of: area).flatMap(ClaudeProjectLink.init) == link else { return nil }
        return result
    }

    private static func projectWebArea(in window: AXUIElement) -> AXUIElement? {
        var budget = 30
        func find(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            guard depth <= 12, budget > 0 else { return nil }
            budget -= 1
            if Node.string(element, kAXRoleAttribute) == "AXWebArea" {
                return Node.url(of: element).flatMap(ClaudeProjectLink.init) == nil ? nil : element
            }
            for child in Node.elements(element) {
                if let found = find(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return find(window, depth: 0)
    }

    private struct Node: ClaudeProjectNode {
        let element: AXUIElement

        var role: String { Self.string(element, kAXRoleAttribute) ?? "" }
        var subrole: String? { Self.string(element, kAXSubroleAttribute) }
        var label: String? {
            if let text = Self.string(element, kAXDescriptionAttribute), !text.isEmpty { return text }
            return Self.string(element, kAXTitleAttribute)
        }
        var statusText: String? { Self.string(element, kAXValueAttribute) }
        var isEnabled: Bool {
            (Self.value(element, kAXEnabledAttribute) as? NSNumber)?.boolValue ?? true
        }
        var children: [ClaudeProjectNode] { Self.elements(element).map(Node.init) }

        static func elements(_ element: AXUIElement) -> [AXUIElement] {
            value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }

        static func string(_ element: AXUIElement, _ attribute: String) -> String? {
            value(element, attribute) as? String
        }

        static func url(of element: AXUIElement) -> String? {
            for attribute in ["AXURL", "AXDocument"] {
                guard let raw = value(element, attribute) else { continue }
                if let url = raw as? URL { return url.absoluteString }
                if let text = raw as? String { return text }
            }
            return nil
        }

        static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else {
                return nil
            }
            return result
        }
    }
}
