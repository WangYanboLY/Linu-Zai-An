import Foundation
import os
import UserNotifications

private let notificationLogger = Logger(subsystem: "local.agentpet.desktop", category: "notifications")

/// Where a click on a notification leads. Older notifications only name a conversation.
struct NotificationTarget {
    var conversation: String?
    var work: String?
    var event: String?
}


/// 通知的标题和正文。只用传进来的文字，不读别处，也不决定要不要通知。
/// 交件：标题是人名，正文是短题。要你补充或决定：标题写明动作，正文写具体问题。
enum NoticeText {
    private enum Need: String {
        case input = "需要你补充"
        case choice = "需要你决定"
    }

    static func make(
        kind: String, reason: String, recipient: String?, work: String?, conversation: String?,
        number: String? = nil, workCount: Int = 1
    ) -> (title: String, body: String) {
        let name = (recipient ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let said = clean(reason, number)
        var topic = shortTopic(clean(work, number))
        if !topic.isEmpty && workCount > 1 { topic += "等 \(workCount) 项" }
        if topic.isEmpty { topic = shortTopic(clean(conversation, number)) }

        let need = action(kind, said)
        if need == nil && (kind == "done" || kind == "ready" || isDelivery(said)) {
            if topic.isEmpty { topic = shortTopic(said) }
            if name.isEmpty { return (topic.isEmpty ? "有新交件" : topic, "") }
            return (name, topic)
        }

        let label = need?.rawValue ?? ""
        let text = gist(said)
        let body = join(topic, text)
        if !name.isEmpty { return (name + label, body) }
        // 没有人名就用短题作标题；正文已含短题时，标题不再重复。
        if !topic.isEmpty, text.isEmpty || body == "\(topic)：\(text)" {
            return (label.isEmpty ? topic : "\(topic)：\(label)", text)
        }
        return (label.isEmpty ? "有新消息" : label, body)
    }

    // MARK: 要你做什么

    private static let choosing = #"还是(?!没|未|缺)|二选一|选[哪择一定]|请选|选\s*[A-Za-z甲乙丙]|哪[个种版款一]|(?:是否|要不要)\s*(?:补|提供|上传|发|给|填|写)|(?:请|需要你|等你|待你)\s*(?:批准|授权|同意|审批|放行|决定|拍板)"#
    private static let lacking = #"缺(?!省|陷|点)|(?:请|需要?你?|等你|待|要你?|能否|可否)\s*(?:补(?!丁|偿|贴)|提供|上传|发(?!布|版)|填|告|给|写)|(?:未|没有?)提供"#
    private static let weighing = #"是否|要不要|可否|能否|同意|批准|授权|审批|放行|或(?!许)"#
    private static let asking = #"[？?]|哪|怎么|如何|多少|什么"#

    /// 缺材料和要决定分开；交件和认不出的种类返回 nil，不硬说要你做什么。
    private static func action(_ kind: String, _ text: String) -> Need? {
        if ["approval", "permission", "authorization"].contains(kind) { return .choice }
        guard ["decision", "question"].contains(kind), !isDelivery(text) else { return nil }
        if has(text, choosing) { return .choice }
        if has(text, lacking) { return .input }
        if has(text, weighing) { return .choice }
        return kind == "decision" ? .choice : .input
    }

    /// 只说交付、等你验收，没有别的要问。
    private static func isDelivery(_ text: String) -> Bool {
        has(text, #"交付|交件|(?:等|待|请)你?来?(?:验收|看|过目|查收|审阅)"#) && !asks(text)
    }

    private static func asks(_ text: String) -> Bool {
        [choosing, lacking, weighing, asking].contains { has(text, $0) }
    }

    // MARK: 具体问题

    private static let lead = #"^(?:正在|还在|仍在)?(?:请(?!求|示|教)|需要你|需你|等你|待你|等待你|麻烦你?)\s*[的来先再]?\s*(?:决定|拍板|补充|回复|回答|输入|处理|反馈)?(?:一下)?\s*[：:]?\s*"#
    private static let bare = #"^(?:选择|选一个|选哪个|二选一|确认|决定|补充|批准|授权|同意|验收|看|看看|处理|回复|请求)(?:一下|即可)?[？?]?$"#
    private static let option = #"^(?:方案|选项)?\s*(?:[A-Da-d](?![A-Za-z])|[甲乙丙丁](?=[稿版案.、:：)）\s])|[1-4一二三四][.、:：)）])"#

    /// 从要你回答的那句或第一个选项取起，后面的一并带上；都没有就从头取。
    private static func gist(_ text: String) -> String {
        let parts = text.split(whereSeparator: { "。！!；;\n".contains($0) })
            .map { withoutLead(String($0)) }
            .filter { has($0, #"[\p{L}\p{N}]"#) && !has($0, bare) }
        let start = parts.firstIndex { asks($0) || has($0, option) } ?? 0
        return cut(parts.dropFirst(start).joined(separator: "；"), 90)
    }

    /// 去掉句首的经过，以及标题里已经说过的“需要你补充”之类。
    private static func withoutLead(_ sentence: String) -> String {
        var clauses = sentence.components(separatedBy: "，").map(trim)
        while clauses.count > 1, has(clauses[0], #"^[和与及、\s]*$|经过|已|完成"#), !asks(clauses[0]) {
            clauses.removeFirst()
        }
        return trim(remove(lead, from: clauses.joined(separator: "，")))
    }

    // MARK: 短题

    private static let finished = "(?:完成|做完|办完|办结|交付|交件|提交|通过验收|验收通过|验收)了?"
    private static let filler = [
        #"[（(【\[]\s*(?:已|待)?(?:完成|交付|交件|验收|通过验收|验收通过|等你看|等你验收)\s*[）)】\]]"#,
        "^经过.*$",
        "^(?:可以|能)(?:看|验收|用).*$",
        #"^(?:正在|还在)?(?:请|等待?|待)\s*你?\s*来?(?:看|过目|验收|查收|审阅|确认|处理|回复).*$"#,
        "^(?:已经?|现已|均已|都已)(?:全部)?" + finished,
        "^(?:全部)?(?:完成|做完|办完)(?!率|度|时|情|量|标|后|人|日|数)了?",
        "(?:已经?|现已|均已|都已)(?:全部)?" + finished + "$",
        "(?:全部)?(?:完成|做完|办完|验收通过|通过验收)了?$",
        #"(?:请|等|待)\s*你?\s*来?(?:看看?|看一眼|过目|验收|查收|审阅|确认)(?:一下)?$"#,
    ]
    private static let vague = #"^(?:新?的?(?:对话|会话|任务|工作|事项|项目|交件|结果|消息|文件|文档)|未命名.*|无标题.*|(?i:untitled.*|done|completed|finished|new (?:chat|conversation|thread|session|task)))$"#

    /// 去掉完成、验收、等你看和经过之类的套话，取第一段有内容的；太泛的不算题目。
    private static func shortTopic(_ text: String) -> String {
        for part in text.split(whereSeparator: { "，。；;！!\n".contains($0) }) {
            let topic = trim(filler.reduce(trim(String(part))) { remove($1, from: $0) })
            if topic.count > 1, has(topic, #"\p{L}"#), !has(topic, vague) { return cut(topic, 24) }
        }
        return ""
    }

    // MARK: 不进通知的内容

    /// 去掉的内容先换成占位符，好连同引出它的“见”“执行”一起清掉。
    private static let gap = "\u{FFFC}"
    /// 从这些词起就是在提问，前面的日志或路径到此为止。
    private static let asked = #"(?:请(?!求|示|教|假)|是否|要不要|能否|可否|需要你|[选用][一哪择定甲乙丙A-Z]|哪|怎么|如何|什么)"#
    /// 日志：行首或句读后，带时间、级别或报错名的一段。
    private static let logs = #"(?m)(?:^|(?<=[；;。！!，,：:]))\s*(?:\[?\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}|\d{2}:\d{2}:\d{2}|Traceback|File "|at \S+\(|\[?(?:ERROR|WARN(?:ING)?|INFO|DEBUG|TRACE|FATAL|CRITICAL)(?![A-Za-z])|\w*(?:[Ee]rror|[Ee]xception|[Ff]atal|[Ww]arning):)[^；。\n]*?(?=[；。\n]|[，,;\s]+"# + asked + #"|$)"#
    /// 路径可以带空格：有扩展名就去到最后一个扩展名，没有就去到提问处或句读。
    private static let paths = #"(?:~/|(?<![A-Za-z0-9])[A-Za-z]:[\\/]|\\\\|(?<![\p{L}\p{N}.])\.{0,2}/(?=[^\s/，。；：？！、](?:[^/，。；：？！、\n]*[^\s/，。；：？！、])?/)|(?<=\p{Han})/(?=[A-Za-z_.][A-Za-z0-9_.\-]+/))(?:(?:(?!还是|或)[^，。；：？！、\n])*\.[A-Za-z][A-Za-z0-9]{0,7}(?![A-Za-z0-9./_\-])|(?:\([^\s()]*\)|[!-'*-\\^-~])*(?:[ \t]+(?:\([^\s()]*\)|[!-'*-\\^-~]){2,})*(?![^\s，。；：？！、）)\]】」”])|(?:(?!还是|或|[ \t]+"# + asked + #")[^，。；：？！、\n])*)"#
    private static let rules: [(pattern: String, with: String)] = [
        (#"(?s)```.*?(?:```|\z)"#, gap),
        (#"\[([^\]\n]*)\]\((?:[^()\n]|\([^()\n]*\))*\)"#, "$1"),
        (#"`|\*\*"#, ""),
        (#"(?m)^\s*(?:#{1,6}|[-*•])\s+"#, ""),
        (logs, ""),
        (#"(?m)^[^\p{Han}\n]{80,}$"#, ""),
        // 链接和邮箱；file 链接当路径去掉
        (#"(?i)(?<![a-z0-9])file:/+"#, "/"),
        (#"(?i)(?<![a-z0-9])(?:[a-z][a-z0-9+.\-]*://|www\.|mailto:)(?:\([^\s，。；、：？！）】」()]*\)|[^\s，。；、：？！）】」)]|\)(?=[a-z0-9/?#&=%_~\-]))*"#, gap),
        (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+"#, gap),
        // 路径要先于命令，免得命令只带走半截
        (paths, gap),
        (#"(?<![\p{L}\p{N}.])/[A-Za-z_.][A-Za-z0-9_.\-]+(?![^\s，。；：？！、）)])"#, gap),
        (#"[^\s/，。；、：？！“”（）()]+(?:/[^\s/，。；、：？！]+)*/[^\s/，。；、：？！]*?(?: [^\s/，。；、：？！]*?)?\.[A-Za-z][A-Za-z0-9]{0,7}(?![A-Za-z0-9])"#, gap),
        // 命令
        (#"(?m)^\s*[$%]\s+\S.*$"#, gap),
        (#"(?<![A-Za-z0-9_./\-])(?:sudo|git|npm|npx|pnpm|yarn|pip3?|python3?|bash|zsh|curl|wget|ssh|scp|docker|brew|swiftc|xcodebuild|chmod|rm|cp|mv)[ \t]+(?:\uFFFC|"[^"\n]*"|'[^'\n]*'|[A-Za-z./~\-][^\s，。；、]*)(?:[ \t]+(?:\uFFFC|-m[ \t]+[^\s，。；、"']+|"[^"\n]*"|'[^'\n]*'|[!-~][^\s，。；、]*))*"#, gap),
        // 编号
        (#"(?<![A-Za-z0-9])(?:dispatch|ref|plan|result):[^\s，。；、]+|[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}|(?:编号|单号|工单)(?:为|是)?[：:\s]*[A-Za-z0-9][A-Za-z0-9_\-]*|#\d+"#, gap),
        (#"(?<![A-Za-z0-9\-])(?!(?:SHA|AES|RSA|ISO)-)[A-Z]{2,}(?:-[A-Z0-9]{2,})+(?![A-Za-z0-9\-])"#, gap),
        (#"(?<![A-Za-z0-9])(?=[a-f]*[0-9])(?=[0-9]*[a-f])[0-9a-f]{7,40}(?![A-Za-z0-9])|(?<![0-9.])[0-9]{8,}(?![0-9])"#, gap),
        // 选项本身被去掉的，整句不再照抄，只留下“要选”这件事
        (#"(?m)(?:^|(?<=[。！!；;]))[^。！!；;\n]*(?:\uFFFC[ \t里中下这个版]*(?:还是|或)|(?:还是|或者?)[ \t存放用选看到在写传发改按走]*\uFFFC)[^。！!；;\n]*"#, "选哪个"),
        (#"(?:详见|参见|(?<!意)见|位于|放在|在|到|(?:路径|链接|地址|文件|编号|单号|命令)(?:为|是)?|执行|运行)?[：:\s]*\uFFFC(?:\s*\uFFFC)*"#, " "),
        (#"[（(【\[「“]\s*[）)】\]」”]"#, ""),
        (#"[ \t]+"#, " "),
    ]

    private static func clean(_ raw: String?, _ number: String?) -> String {
        var text = String((raw ?? "").prefix(4000))
        let own = number ?? ""
        if own.count > 2, own.contains(where: { !$0.isNumber }) {
            let pattern = "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: own) + "(?![A-Za-z0-9])"
            text = text.replacingOccurrences(of: pattern, with: gap, options: .regularExpression)
        }
        return rules.reduce(text) {
            $0.replacingOccurrences(of: $1.pattern, with: $1.with, options: .regularExpression)
        }
    }

    // MARK: 小工具

    /// 两段拼成一句；一段已含另一段时只留长的。
    private static func join(_ topic: String, _ text: String) -> String {
        if topic.isEmpty || text.contains(topic) { return text }
        return text.isEmpty || topic.contains(text) ? topic : "\(topic)：\(text)"
    }

    private static func has(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func remove(_ pattern: String, from text: String) -> String {
        text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    }

    private static func trim(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "，,。；;：:、-—–|·/").union(.whitespacesAndNewlines))
    }

    private static func cut(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }
}

/// Sends every notification, and opens the work or conversation of the one that is clicked.
@MainActor
final class LocalNotifier: NSObject, UNUserNotificationCenterDelegate {
    private struct Message {
        let target: NotificationTarget
        let title: String
        let body: String
        let silent: Bool
        var completion: (@MainActor (Bool) -> Void)? = nil

        init(title: String, body: String, target: NotificationTarget, silent: Bool) {
            self.title = title
            self.body = body
            self.target = target
            self.silent = silent
        }

        /// "交办 · 做完了，等你看" over the work's title. A long reason moves into the body.
        init(_ event: WorkEvent, work: WorkItem?, conversation: AgentTask?, silent: Bool) {
            let text = NoticeText.make(
                kind: event.kind, reason: event.reason, recipient: event.noticeRecipient,
                work: work?.title, conversation: conversation?.displayTitle,
                number: work?.number, workCount: event.works.count
            )
            title = text.title
            body = text.body
            self.silent = silent
            target = NotificationTarget(conversation: event.conversation, work: work?.id, event: event.id)
        }
    }

    private let center = UNUserNotificationCenter.current()
    private var pending: [Message] = []
    private var onOpen: ((NotificationTarget) -> Void)?

    /// Call before the app has finished launching: a click on a notification may be what started it.
    func prepare(onOpen: @escaping (NotificationTarget) -> Void) {
        self.onOpen = onOpen
        center.delegate = self
    }

    /// Asks for permission only when there is something to show. macOS puts the question to the user once and
    /// answers from System Settings afterwards, so a change made there counts without a restart.
    func notify(_ event: WorkEvent, work: WorkItem?, conversation: AgentTask?, silent: Bool = false) {
        guard !event.id.isEmpty, event.id.utf8.count <= 1024 else { return }
        enqueue(Message(event, work: work, conversation: conversation, silent: silent))
    }

    func assistantNotice(title: String, body: String, target: NotificationTarget, quiet: Bool = false,
                         completion: (@MainActor (Bool) -> Void)? = nil) {
        var message = Message(title: title, body: body, target: target, silent: quiet)
        message.completion = completion
        enqueue(message)
    }

    private func enqueue(_ message: Message) {
        pending.append(message)
        guard pending.count == 1 else { return }
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            if let error {
                notificationLogger.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if granted { self.pending.forEach(self.schedule) }
                else { self.pending.forEach { $0.completion?(false) } }
                self.pending.removeAll()
            }
        }
    }

    private func schedule(_ message: Message) {
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        if !message.silent { content.sound = .default }
        content.userInfo = ["taskID": message.target.conversation, "workID": message.target.work,
                            "eventID": message.target.event].compactMapValues { $0 }
        let completion = message.completion
        center.add(UNNotificationRequest(identifier: "agent-pet.\(UUID().uuidString)", content: content, trigger: nil)) { error in
            Task { @MainActor in completion?(error == nil) }
            if let error {
                notificationLogger.error("Could not schedule local notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.sound == nil ? [.banner] : [.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        func identifier(_ key: String) -> String? {
            (info[key] as? String).flatMap { $0.isEmpty || $0.utf8.count > 1024 ? nil : $0 }
        }
        let target = NotificationTarget(conversation: identifier("taskID"), work: identifier("workID"), event: identifier("eventID"))
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              target.conversation != nil || target.work != nil else {
            completionHandler()
            return
        }
        Task { @MainActor [weak self] in
            self?.onOpen?(target)
            completionHandler()
        }
    }
}
