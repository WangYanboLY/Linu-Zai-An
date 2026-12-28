import Foundation

// 账本事件对外发布前的统一过滤。
// 普通内部验收只留在原始账本和步骤历史。待看、勾选、排序、悬停、未读数、完成横幅和跳转
// 都从这里的结果取，就都碰不到它。证据不足或互相矛盾的事件，一律照常对外。
// 只在内存里计算：不改账本和读态，不淘汰旧账，不发通知。

// MARK: - 原始数据

/// 新版事件写明的用途，由宿主从原始写法对应过来。
enum EventPurpose: Equatable {
    /// 普通内部验收
    case internalAcceptance
    /// 请用户决定、答复或办理
    case userRequest
    /// 请用户验收
    case acceptanceRequest
    /// 向用户交件
    case delivery
    /// 写了用途，但认不出；不要当成没写
    case unrecognized
}

/// 账本里的一条原始事件。
struct LedgerEvent: Equatable, Identifiable {
    var id: String
    /// 完成是 done，其余照原文。
    var kind: String
    /// 旧版没有这一项，给 nil。
    var purpose: EventPurpose?
    /// 全部来源，照原样给，不要先去重。
    var sources: [String] = []
    /// 所属工作项的原始 id。
    var workID: String?
    /// 分组和通知用的工作键。
    var workKey: String?
    /// 事件自己的会话和副会话。工作项有会话不代表事件有，不要抄过来。
    var conversationID: String?
    var sideConversationID: String?
    /// 可展示的交付：文件、链接或成果正文。
    var deliverables: [String] = []
    /// 要用户决定、答复或验收的事由。
    var request: String?
    /// 上面有哪一项读不出来，就给 true。读不出不等于没有。
    var isDamaged = false
    var at: Date?
    /// 标题和署名只供显示，从不用来判断。
    var title = ""
    var signature = ""

    /// 在等用户。只认写明的请求，不从完成、待验、署名或缺证推出来。
    var awaitsUser: Bool {
        purpose == .userRequest || purpose == .acceptanceRequest || hasText(request)
    }
}

/// 一条原始工作项。照原样给，不要先合并去重。
struct LedgerWork: Equatable {
    var id: String
    var number: String?
    /// 办完是 done，其余照原文。
    var state: String?
    /// 只是工作项的会话，不能证明事件也有，这里不看。
    var conversationID: String?
}

// MARK: - 分流

/// 同一次快照里的事件，分成对外的和只留账本的。
struct LedgerFrame: Equatable {
    /// 照常对外的，先后不变。
    let published: [LedgerEvent]
    /// 只留原始账本和步骤历史的普通内部验收，先后不变。
    let ledgerOnly: [LedgerEvent]

    /// events 是账本里的全部事件，works 是同一帧的全部原始工作项。
    init(events: [LedgerEvent], works: [LedgerWork]) {
        let worksByID = Dictionary(grouping: works, by: \.id)
        published = events.filter { !$0.isInternalReceipt(worksByID) }
        ledgerOnly = events.filter { $0.isInternalReceipt(worksByID) }
    }
}

private extension LedgerEvent {
    /// 证据齐全，足以断定只是普通内部验收。
    func isInternalReceipt(_ works: [String: [LedgerWork]]) -> Bool {
        // 新旧两版都要：确已完成，写明是哪一步，没有自己的会话、交付和请求，也没有并进别的来源。
        guard kind == "done", !isDamaged, sources.count <= 1, let workID, hasText(workID),
              !hasText(conversationID), !hasText(sideConversationID),
              !hasText(request), !deliverables.contains(where: hasText)
        else { return false }

        // 新版写明了用途，照用途办。
        if let purpose { return purpose == .internalAcceptance }

        // 旧版没写，要同一帧的工作项作证，少一样都不滤。
        guard let found = works[workID], found.count == 1, found[0].state == "done",
              let number = found[0].number, hasText(number)
        else { return false }
        return sources == ["dispatch:" + number]
    }
}

/// 有内容，不是缺项、空串或只有空白。
private func hasText(_ text: String?) -> Bool {
    text?.contains { !$0.isWhitespace } ?? false
}

// MARK: - 排序和计数

/// 对外能看到的全部内容。只能由 LedgerFrame.publish 产生，各处都从这里取，不再读原始账本。
struct PublishedEvents: Equatable {
    /// 待看：等用户的在前，其余新的在前。只列前几条的，在这里截取，不要先截账本。
    let toSee: [LedgerEvent]
    /// 已读历史，新的在前。
    let seen: [LedgerEvent]
    /// 该弹完成横幅的事件号。没有号的记不住弹没弹过，不弹。
    let bannerIDs: [String]

    fileprivate init(toSee: [LedgerEvent], seen: [LedgerEvent], announced: Set<String>) {
        self.toSee = toSee
        self.seen = seen
        bannerIDs = toSee.filter { $0.kind == "done" && hasText($0.id) && !announced.contains($0.id) }.map(\.id)
    }

    var unreadCount: Int { toSee.count }

    /// 等用户决定、答复或验收的件数。
    var awaitingCount: Int { toSee.filter(\.awaitsUser).count }

    /// 有待看的各组，照组里最靠前的一条排先后。
    var groupKeys: [String] {
        var keys: Set<String> = []
        return toSee.compactMap(\.workKey).filter { hasText($0) && keys.insert($0).inserted }
    }

    func unreadCount(in workKey: String) -> Int {
        toSee.filter { $0.workKey == workKey }.count
    }

    /// 能不能勾选。没有号的记不住勾没勾过，不给勾。
    func canCheck(_ id: String) -> Bool {
        hasText(id) && toSee.contains { $0.id == id }
    }

    /// 悬停或点开时按事件号取；取不到就不显示。
    func event(_ id: String) -> LedgerEvent? {
        hasText(id) ? (toSee + seen).first { $0.id == id } : nil
    }
}

extension LedgerFrame {
    /// 发布这一帧。read 是已读或已勾的事件号，announced 是弹过横幅的事件号，都只看不改。
    func publish(read: Set<String>, announced: Set<String>) -> PublishedEvents {
        // 同号的几条只列一条：有等用户的取它，否则取最新的。没有号的各算各的。
        let recent = published.enumerated().sorted(by: isNewer)
        var listed: Set<String> = []
        let distinct = (recent.filter { $0.element.awaitsUser } + recent.filter { !$0.element.awaitsUser })
            .filter { !hasText($0.element.id) || listed.insert($0.element.id).inserted }
        return PublishedEvents(
            toSee: distinct.map { $0.element }.filter { !read.contains($0.id) },
            seen: distinct.sorted(by: isNewer).map { $0.element }.filter { read.contains($0.id) },
            announced: announced
        )
    }
}

/// 新的在前；没写时间的靠后，分不出先后的照账本原序。
private func isNewer(
    _ one: (offset: Int, element: LedgerEvent), _ other: (offset: Int, element: LedgerEvent)
) -> Bool {
    let (left, right) = (one.element.at ?? .distantPast, other.element.at ?? .distantPast)
    return left == right ? one.offset < other.offset : left > right
}

// MARK: - 通知跳转

/// 点开通知以后去哪里。
enum NoticeJump: Equatable {
    /// 首帧还没到。留着这条通知，数据到了再问一次。
    case wait
    /// 到这条事件
    case event(String)
    /// 到这个工作键的整组
    case group(String)
    /// 是内部回执，或没有可去的地方：不跳
    case stay
}

/// 系统通知里带的事件号和工作键。标题和署名不收：它们证明不了有答复。
struct EventNotice: Equatable {
    var eventID: String?
    var workKey: String?

    /// frame 给 nil 表示首帧还没到，不要用空帧代替。
    func jump(in frame: LedgerFrame?) -> NoticeJump {
        guard let frame else { return .wait }
        if let eventID, hasText(eventID) {
            if frame.published.contains(where: { $0.id == eventID }) { return .event(eventID) }
            if frame.ledgerOnly.contains(where: { $0.id == eventID }) { return .stay }
        }
        // 账本里没有这个号，说不准是什么，照旧到整组。只认事件号，不因同组有内部回执就挡。
        if let workKey, hasText(workKey) { return .group(workKey) }
        return .stay
    }
}
