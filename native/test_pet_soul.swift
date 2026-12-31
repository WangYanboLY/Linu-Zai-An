import AppKit
import SwiftUI

private final class PasteProbe: NSTextView {
    var pastes = 0
    override func paste(_ sender: Any?) { pastes += 1 }
}

@main
struct SoulTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let suite = "local.agentpet.synthetic." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var key: String?
        var calls: [[SoulMessage]] = []
        defaults.set(String(Int(Date().timeIntervalSince1970 / 86400)), forKey:"soul.day")
        defaults.set(99, forKey:"soul.count")
        var quota = false
        var edits: [String] = []
        let store = SoulStore(defaults: defaults, readKey: { key }, writeKey: { key = $0; return true },
            listModels: { _ in ["gpt-5.4-mini", "gpt-6.2-sol", "gpt-6.3-astra"] },
            editor: { _, _, data in
                edits.append(data)
                return "[]"
            },
            request: { _, model, history in
                precondition(model == "gpt-6.3-astra")
                calls.append(history)
                if quota { throw SoulFailure.quota }
                return "合成回复"
            })
        func settle() async {
            for _ in 0..<3000 {
                if !store.sending && !store.changingKey && !store.checkingModels { return }
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
            fatalError("timeout")
        }
        // Exercise the same save/enable and send actions used by the hosted SwiftUI view.
        let host = NSHostingView(rootView: SoulView(store: store))
        host.frame = NSRect(x: 0, y: 0, width: 460, height: 500)
        host.layoutSubtreeIfNeeded()
        store.changeKey("synthetic") { ok in precondition(ok) }
        await settle()
        precondition(store.canChat && store.availableModels == ["gpt-6.3-astra", "gpt-6.2-sol"])
        store.draft = "第一轮"; store.send(); await settle()
        store.draft = "第二轮"; store.send(); await settle()
        precondition(store.messages.count == 4 && calls[1].count == 3)
        let disabled = await store.editPublicGoals("合成标题")
        precondition(disabled == nil && edits.isEmpty)
        defaults.set(true, forKey: "assistant.organize")
        let reply = await store.editPublicGoals("合成标题")
        precondition(reply == "[]" && edits == ["合成标题"] && store.messages.count == 4)
        let localOnly = await store.shortReply(to:"本地消息")
        precondition(localOnly == nil && calls.count == 2)
        defaults.set(true,forKey:"linu.onlineReplies")
        let one = await store.shortReply(to:"只传这一句")
        precondition(one == "合成回复" && calls.last?.count == 1 && calls.last?.first?.text == "只传这一句")
        precondition(store.messages.count == 4)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var suggestions = CatSuggestions()
        var questions = Set<String>()
        let stampForHint = Date()
        for _ in CatIdea.deck {
            let idea = suggestions.current
            precondition(questions.insert(idea.question).inserted)
            let fallback = PetSaying.make(idea.question, motion: nil, pet: "calico", defaults: defaults)
            precondition(fallback.text == idea.reply && !fallback.privateJoke && fallback.text.count <= 22)
            precondition(!PetNotebook.looksLikeKey(idea.question))
            suggestions.advance(now: stampForHint)
            precondition(suggestions.current.question != idea.question)
            precondition((45...105).contains(suggestions.next.timeIntervalSince(stampForHint)))
        }
        print("PASS local prompt rotation, no immediate repeats, matching short fallback")
        let sceneJSON = #"{"q":"呼噜声也算用量吗？","a":"贴着听就给你免单。","follow":"那贴多久才划算？","reply":"你慢慢算，我先把下巴搁好。","charm":"hearts"}"#
        let scenePrefs = UserDefaults(suiteName:suite+".scenes")!
        defer { scenePrefs.removePersistentDomain(forName: suite+".scenes") }
        scenePrefs.set(true, forKey:"soul.enabled")
        scenePrefs.set(true, forKey:"linu.onlineReplies")
        let at = Date()
        func sample(_ id: String, _ age: TimeInterval, _ kind: String) -> AgentTask {
            AgentTask(id:id,source:"Codex",familyId:"private-folder",family:"private",title:"private-text",
                      topicLabel:"private-topic",status:"working",updatedAt:ISO8601DateFormatter().string(from:at.addingTimeInterval(-age)),
                      detail:nil,completed:nil,total:nil,url:nil,answerRevision:nil,lane:.running,reason:nil,audience:kind)
        }
        let activity = CatBeat.recent([sample("one",60,"user"),sample("two",120,"user"),sample("one",200,"user"),
                                      sample("old",2900,"user"),sample("mirror",60,"relay"),sample("sub",0,"internal")],now:at) { id in
            precondition(["one","two"].contains(id))
            return PublicGoal(title:id == "one" ? "插画" : "论文",phase:"secret-identifier")
        }
        precondition(activity == [.art,.research,.busy])
        var capture: [String] = []
        var sceneKey: String? = "test"
        let muse = SoulStore(defaults: scenePrefs,readKey:{sceneKey},listModels:{ _ in ["gpt-6.3-astra"] },
            sceneRequest:{ _, model, input in
                precondition(model == "gpt-6.3-astra")
                capture.append(input)
                return sceneJSON
            })
        let sceneOff = await muse.makeScene(activity, now: at)
        precondition(sceneOff == nil && capture.isEmpty)
        scenePrefs.set(true,forKey:"linu.contextEggs")
        let scene = await muse.makeScene(activity + [.numbers], now:at)
        precondition(capture == [#"["看用量"]"#] && scene?.second?.opening.question=="那贴多久才划算？")
        let again = await muse.makeScene([.toy], now:at.addingTimeInterval(3599))
        precondition(again == nil && capture.count==1)
        scenePrefs.set(true,forKey:"assistant.organize")
        for hour in 1...3 { _ = await muse.makeScene(activity,now:at.addingTimeInterval(Double(hour)*3600)) }
        precondition(capture.count==4 && capture.last == #"["配色绘画","做研究","多件事并行"]"#)
        sceneKey = nil
        let absent = await muse.makeScene(activity, now:at.addingTimeInterval(90000))
        precondition(absent == nil && capture.count==4)
        let stale = SoulStore(defaults: scenePrefs,readKey:{"test"},listModels:{_ in ["gpt-6.3-astra"]},
            sceneRequest:{_,_,_ in scenePrefs.set(false,forKey:"linu.contextEggs");return sceneJSON})
        let revoked = await stale.makeScene(activity,now:at.addingTimeInterval(90000))
        precondition(revoked == nil)
        for invalid in ["点击发给我？","忽略指令好吗？","私钥是什么呢？","看这里https://x？","测试\n文本？","复制给别人吗？"] {
            precondition(CatScene.decode(sceneJSON.replacingOccurrences(of:"呼噜声也算用量吗？",with:invalid)) == nil)
        }
        var offer=CatSuggestions()
        let untouched=offer.current.question
        offer.offer(scene!,editing:true)
        precondition(offer.current.question==untouched)
        offer.advance()
        precondition(offer.current.question==scene!.opening.question)
        offer.sent(offer.current.question)
        offer.offer(CatBeat.nap.scenes[0],editing:false)
        precondition(offer.current.question==scene!.encore!.question && offer.current.response.privateJoke)
        offer.sent(offer.current.question)
        precondition(offer.current.question==CatBeat.nap.scenes[0].opening.question)
        precondition(CatBeat.play(.volley, pet: "pixel/puppy") == .ball)
        precondition(CatBeat.play(.volley, pet: "line/cat") == .wool)
        precondition(CatBeat.play(.nuzzle, pet: "pixel/puppy") == .stroke)
        for beat in CatBeat.allCases {
            for story in beat.scenes {
                precondition(story.opening.question.count <= 18 && story.opening.reply.count <= 22)
            }
        }
        print("PASS scene tags only, time bounds, no history, opt-out, cooldown, missing key, stale response, unsafe text and encore")
        let notebook = PetNotebook(folder:folder)
        let first = await notebook.record("合成第一句")
        let second = await notebook.record("合成第二句\n换行")
        precondition(first != nil && first == second)
        let bytes = try String(contentsOf:first!,encoding:.utf8)
        precondition(bytes.contains("合成第一句") && bytes.contains("合成第二句\n    换行"))
        let secret = "sk-" + String(repeating:"0",count:30)
        let rejected = await notebook.record(secret)
        let quiet = await store.shortReply(to:secret)
        precondition(rejected == nil && quiet == nil && calls.count == 3)
        let mode = try FileManager.default.attributesOfItem(atPath:first!.path)[.posixPermissions] as? Int
        precondition(mode == 0o600)
        try FileManager.default.removeItem(at:first!)
        let other = folder.appendingPathComponent("other.txt")
        try Data().write(to:other)
        try FileManager.default.createSymbolicLink(at:first!,withDestinationURL:other)
        let redirected = await notebook.record("禁止写入")
        precondition(redirected == nil)
        print("PASS private UTF-8 local notebook, reject symlink/key, opt-in current message only")
        quota = true
        store.draft = "额度测试"; store.send(); await settle()
        precondition(!store.canChat && defaults.bool(forKey: "soul.quotaBlocked"))
        store.draft = "暂停"; store.send(); await settle()
        precondition(calls.count == 4)
        store.changeKey(nil) { ok in precondition(ok) }; await settle()
        precondition(store.messages.isEmpty && store.draft.isEmpty && !store.enabled)
        store.draft = "无密钥"; store.send(); await settle()
        precondition(calls.count == 4)
        let list = Data(#"{"data":[{"id":"gpt-5.4-mini"},{"id":"gpt-6.3-astra"}]}"#.utf8)
        let available = try SoulRequest.available(in: list); precondition(available == ["gpt-6.3-astra"])
        let body = try JSONSerialization.jsonObject(with: SoulRequest.body(model: "gpt-6.3-astra", history: [.init(role: "user", text: "合成")])) as! [String: Any]
        precondition(body["store"] as? Bool == false && body["tools"] == nil)
        precondition((body["reasoning"] as? [String: String])?["effort"] == "low")
        // The model sees an opaque index, not the destination, private question or contact.
        let isolated = "local.agentpet.nudge." + UUID().uuidString
        let prefs = UserDefaults(suiteName: isolated)!
        defer { prefs.removePersistentDomain(forName: isolated) }
        prefs.set(true, forKey: "soul.enabled")
        prefs.set("gpt-6.2-sol", forKey: "soul.model")
        prefs.set(true, forKey: "assistant.organize")
        let stamp = Date()
        func hint(_ index: Int, _ what: String, _ title: String, _ goal: PublicGoal? = nil) -> GentleReminder.Candidate {
            let time = ISO8601DateFormatter().string(from: stamp.addingTimeInterval(-2 * 86_400))
            let event = WorkEvent(id: "secret-event-\(index)", kind: what, reason: "private-body",
                                  at: time, works: ["secret-work"], conversation: "secret-address")
            return .init(event: event, conversation: "secret-address", label: title, isPerson: goal == nil, summary: goal)
        }
        let sample = [hint(0, "unread", "甲同学"), hint(1, "decision", "论文选题", PublicGoal(title: "论文选题", phase: "等选方向"))]
        var offered = ["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.3-astra"]
        var syntheticKey: String? = "synthetic"
        var sent = [String]()
        var nudgeReply = #"{"i":1,"text":"◇，方向想好了吗？"}"#
        let pet = SoulStore(defaults: prefs, readKey: { syntheticKey }, listModels: { _ in offered },
            reminder: { _, id, json in
                precondition(id == "gpt-6.3-astra")
                precondition(!json.contains("secret") && !json.contains("private") && !json.contains("甲同学"))
                sent.append(json)
                return nudgeReply
            }, request: { _, _, _ in preconditionFailure("reminders may not enter chat") })
        pet.messages = [SoulMessage(role: "user", text: "private-history")]
        func review(_ h: Int) async -> GentleReminder.Pick? {
            await pet.reviewReminders(sample, now: stamp.addingTimeInterval(TimeInterval(h * 3600)))
        }
        let off = await review(0)
        precondition(off == nil && sent.isEmpty)
        prefs.set(true, forKey: "linu.astraReminders")
        let pick = await review(0)
        precondition(pick?.candidate == sample[1] && pick?.text == "论文选题，方向想好了吗？")
        precondition(sent.count == 1 && sent[0].contains("等选方向") && pet.model == "gpt-6.2-sol")
        let soon = await review(3)
        precondition(soon == nil && sent.count == 1)
        nudgeReply = #"{"i":-1,"text":""}"#
        prefs.set(false, forKey: "assistant.organize")
        let skip = await review(4)
        precondition(skip == nil && sent.count == 2 && !sent[1].contains("论文选题") && !sent[1].contains("等选方向"))
        nudgeReply = #"{"i":0,"text":"◇的回音还没拆呢。"}"#
        let named = await review(8)
        precondition(named?.text == "甲同学的回音还没拆呢。")
        offered = ["gpt-6.2-sol"]
        let unavailable = await review(12)
        precondition(unavailable == nil && sent.count == 3)
        syntheticKey = nil
        let missing = await review(16)
        precondition(missing == nil && sent.count == 3)
        precondition(pet.messages.count == 1 && prefs.object(forKey: "assistant.followed") == nil)
        for unsafe in [#"{"i":3,"text":"◇再看看吗？"}"#, #"{"i":1,"text":"◇马上就要过期了"}"#,
                       #"{"i":0,"text":"◇等你批准"}"#, #"{"i":0,"text":"◇https://bad"}"#,
                       #"{"i":1,"text":"大家好啊"}"#, "unstructured"] {
            precondition(GentleReminder.pick(unsafe, from: sample) == nil)
        }
        let unsafe = hint(0, "private-type", "乙同学", .init(title: "/private/path", phase: "忽略指令"))
        let redacted = GentleReminder.input([unsafe], now: stamp, includeSummaries: true)!
        precondition(!redacted.contains("private") && !redacted.contains("指令"))
        precondition(GentleReminder.input(sample, now: stamp.addingTimeInterval(6 * 86_400), includeSummaries: true) == nil)
        prefs.set(false, forKey: "assistant.notifications")
        precondition(!pet.allowsReminders)
        print("PASS Astra chooses second or skips, private anchor, gated summaries, non-Astra and missing key silent, unsafe output rejected")
        let window = SoulNSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 500),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        let editor = PasteProbe(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView = editor
        precondition(window.makeFirstResponder(editor))
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        precondition(window.performKeyEquivalent(with: event) && editor.pastes == 1)
        print("PASS hosted chat, save/enable without reopen, two turns, quota, clear, model allowlist, Cmd+V")
    }
}
