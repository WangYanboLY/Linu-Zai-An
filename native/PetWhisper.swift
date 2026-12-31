import AppKit
import SwiftUI

/// Only explicitly sent text enters this journal. Never load it into requests or defaults.
actor PetNotebook {
    static let shared = PetNotebook()
    let folder: URL
    init(folder: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/狸奴", isDirectory:true)) {
        self.folder = folder
    }
    static let name = "给狸奴的话.txt"
    static func looksLikeKey(_ message:String) -> Bool {
        message.range(of:#"(?i)\b(sk-[a-z0-9_-]{16,}|gh[pousr]_[a-z0-9_]{20,}|bearer\s+\S{16,}|-----BEGIN [A-Z ]*PRIVATE KEY)"#,options:.regularExpression) != nil
    }
    func record(_ message:String? = nil, at date:Date = Date()) -> URL? {
        if let message, Self.looksLikeKey(message) { return nil }
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,
                attributes:[.posixPermissions:0o700])
        } catch { return nil }
        let dir = open(folder.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        var info=stat()
        guard fstat(dir,&info)==0, info.st_uid==geteuid() else { return nil }
        let file = openat(dir, Self.name, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW, 0o600)
        guard file >= 0 else { return nil }
        defer { close(file) }
        guard fstat(file,&info)==0, info.st_uid==geteuid(),info.st_nlink==1,
              info.st_mode & S_IFMT == S_IFREG, fchmod(file,0o600)==0 else { return nil }
        if let message {
            let f=DateFormatter()
            f.locale=Locale(identifier:"en_US_POSIX")
            f.dateFormat="yyyy-MM-dd HH:mm:ss"
            let entry = "[\(f.string(from:date))]  \(message.replacingOccurrences(of:"\n",with:"\n    "))\n"
            let bytes = Data(entry.utf8)
            guard bytes.withUnsafeBytes({ write(file,$0.baseAddress,bytes.count) }) == bytes.count else { return nil }
        }
        return folder.appendingPathComponent(Self.name)
    }
}

struct PetSaying {
    enum Charm: String, CaseIterable { case fish, moon, butterfly, stars, blossom, rain, hearts, sprout }
    let text: String
    let motion: PetTrick.Kind?
    let charm: Charm?
    var privateJoke = false

    /// The shuffle bag contains indices only. A whole deck is exhausted before recycling.
    private static func pick(_ bucket:String, _ count:Int, _ defaults:UserDefaults) -> Int {
        let key = "linu.deck." + bucket
        var left = (defaults.array(forKey:key) as? [Int] ?? []).filter { $0>=0 && $0<count }
        if left.isEmpty {
            left = Array(0..<count).shuffled()
            if count>1, left.last == defaults.object(forKey:key+".last") as? Int { left.swapAt(0,1) }
        }
        let value=left.removeLast()
        defaults.set(left,forKey:key)
        defaults.set(value,forKey:key+".last")
        return value
    }
    static func make(_ words:String, motion:PetTrick.Kind?, pet:String, defaults:UserDefaults = .standard) -> Self {
        if let idea = CatIdea.deck.first(where: { $0.question == words }) {
            return Self(text: idea.reply, motion: idea.charm == .hearts ? .nuzzle : .peek, charm: idea.charm)
        }
        let input=words.lowercased().filter { !$0.isWhitespace }
        func has(_ options:[String]) -> Bool { options.contains(where:input.contains) }
        func choose(_ deck:String,_ kind:PetTrick.Kind?,_ charm:Charm?,_ lines:[String],secret:Bool=false) -> Self {
            Self(text:lines[pick(deck,lines.count,defaults)],motion:kind,charm:charm,privateJoke:secret)
        }
        if has(["开罐","小鱼干","罐头","开饭","饿了","🐟","🍣"]) {
            return choose("tin",.hop,.fish,["我听见拉环响了！","你一半，我两半。","掉地上的归我。","我坐好了。开吧。"],secret:true)
        }
        if has(["月亮","赏月","月色","🌙"]) {
            return choose("moon",.drift,.moon,["月亮跟我回来了。","给你留了半个月亮。","嘘，它刚睡着。"],secret:true)
        }
        if has(["下雨","听雨","雨声","🌧"]) {
            return choose("rain",.peek,.rain,["往里挪挪，别淋着。","滴答。再听一会儿。","雨把脚印洗掉啦。"],secret:true)
        }
        if has(["蝴蝶","捉虫","🦋"]) {
            return choose("wing",.peek,.butterfly,["它停在你那边了！","嘘，别动耳朵。","差一爪。"],secret:true)
        }
        if has(["许愿","流星","星星","✨"]) {
            return choose("wish",.hop,.stars,["快，趁它还没落地！","许好了？我替你保密。","我数着呢，第三颗了。"],secret:true)
        }
        if has(["浇水","发芽","种子","🌱"]) {
            return choose("seed",.peek,.sprout,["小点声，刚发芽。","长出一对小耳朵！","今天长高一毫米。"],secret:true)
        }
        if has(["花开","樱花","送你花","🌸"]) {
            return choose("spring",.drift,.blossom,["接住这片春天。","花瓣粘在鼻尖了。","这一朵，送给你。"],secret:true)
        }
        if has(["难过","心烦","好累","累了","不开心","委屈"]) {
            return choose("rest",.nuzzle,.hearts,["我挨着你坐会儿。","给你靠一会儿。","今天先歇一歇吧。","嗯，我在听。"])
        }
        if motion == nil || motion.map(PetTrick.toys.contains) == true {
            let yarn=["pixel/cream","pixel/calico","pixel/black","pixel/tabby","pencil/cat","line/cat"].contains(pet)
            return yarn ? choose("wool",motion,nil,["看好，我只碰一下。","线头先动的！","这回一定按住它。","它要跑啦！","这团归我，你别抢。"]) :
                choose("play",motion,nil,["看我的！","再来一回！","这次你先眨眼。","接住啦！"])
        }
        if motion == .snooze { return choose("sleep",motion,.moon,["晚安，给你暖一角被子。","我只眯一小会儿。","梦里见。","把灯调暗一点点。"]) }
        if motion == .nuzzle && has(["抱","摸","蹭","乖","可爱","爱你","喜欢","亲","辛苦","hug","❤️","❤","🥰"]) { return choose("touch",motion,.hearts,["再往左一点……对！","呼噜噜。","再摸一下嘛。","下巴这里也要。","换我蹭蹭你。"]) }
        if has(["早安","早上好","早呀","早啊"]) { return choose("sun",.hello,.sprout,["早！我先伸个懒腰。","太阳晒到耳朵啦。","今天也挨着你坐。"]) }
        if has(["跳","摇一摇","蹦","打招呼","招手","探头","飘","加油","好耶","成功"]) {
            return choose("move",motion,.stars,["嘿！","你也来？","看这边！","轮到你啦。"])
        }
        let surprises:[(String,PetTrick.Kind,Charm)] = [
            ("有只蝴蝶偷听。",.peek,.butterfly),("我藏了颗星星。",.hop,.stars),
            ("我的梦里有条鱼。",.wiggle,.fish),("偷偷长了片叶子。",.peek,.sprout),
            ("听见了，靠近点。",.nuzzle,.hearts),("我把月亮拨过来了。",.drift,.moon),
            ("屋檐下，分你一半。",.hello,.rain),("你来啦，花也开了。",.wiggle,.blossom)]
        let i=pick("visit",4,defaults)
        if i==0 && !has(["你好","早上好","嗨","在吗","hello"]) || has(["惊喜","彩蛋","变个魔术","变魔术"]) {
            let surprise=surprises[pick("magic",surprises.count,defaults)]
            return Self(text:surprise.0,motion:surprise.1,charm:surprise.2,privateJoke:true)
        }
        return choose("listen",motion,nil,["嗯？耳朵竖起来了。","在呢。你接着说。","听见啦。","挪过来陪你了。","你说，我听。","刚才在等你。","这边这边！"])
    }
}

/// The same tail, outline and paper as the three counts it covers.
struct PetSpeech: View {
    let text:String
    let theme:PanelTheme
    var animated:Bool
    @State private var open=false
    var body:some View {
        let pixel = theme.style == .pixel
        let tab = DeskTab(pixel:pixel)
        let ink = pixel ? PetSkin.ink : Color(hex:theme.id == "otto" ? 0x242424:0x433431)
        Text(text)
            .font(.system(size:14,weight:.semibold,design:.rounded))
            .multilineTextAlignment(.center).lineLimit(2)
            .fixedSize(horizontal:false,vertical:true)
            .padding(.horizontal,12).padding(.vertical,6).padding(.bottom,4)
            .background {
                tab.stroke(.white,lineWidth:pixel ? 4:3)
                tab.fill(theme.id == "otto" ? Color.white : Color(hex:0xFFFDF6))
                tab.stroke(ink,lineWidth:pixel ? 2:1.35)
            }.foregroundStyle(ink)
            .scaleEffect(open || !animated ? 1:0.76,anchor:.bottom)
            .opacity(open || !animated ? 1:0)
            .onAppear { withAnimation(.spring(response:0.26,dampingFraction:0.78)) { open=true } }
            .accessibilityLabel(text)
    }
}

/// Tiny, deliberately low-resolution visitors. Everything is drawn locally and expires with the reply.
struct PetCharm: View {
    let kind:PetSaying.Charm
    let elapsed:Double
    let pixel:Bool
    var body: some View {
        Canvas { pen, size in
            let t = min(1,max(0,elapsed/2.65))
            guard t<1 else { return }
            func stamp(_ rows:[String], _ x:Double, _ y:Double, _ phase:Double, _ c:UInt32, flip:Bool=false) {
                guard phase>0, phase<1 else { return }
                let pitch=2.0
                let ox=(x-Double(rows[0].count)*pitch/2).rounded()
                let oy=(y-Double(rows.count)*pitch/2).rounded()
                var layer=pen
                layer.opacity=min(1,phase*8,(1-phase)*6)
                let palette:[Character:Color]=["*":Color(hex:c),"#":PetSkin.ink,"+":.white,"o":Color(hex:0xEDC775)]
                for (i,row) in rows.enumerated() {
                    for (j,value) in row.enumerated() {
                        guard let color=palette[value] else { continue }
                        let p=CGRect(x:ox+pitch*Double(flip ? row.count-1-j:j),y:oy+pitch*Double(i),width:pitch,height:pitch)
                        layer.fill(Path(p),with:.color(color),style:FillStyle(antialiased:!pixel))
                    }
                }
            }
            switch kind {
            case .fish:
                let bob=abs(sin(.pi*t*2))
                stamp(["  ####   #"," #****# ##","#*+#***#o#","#******#o#"," #*ooo# ##","  ####   #"],
                      136-156*t,88-bob*44,t,0xF8916B)
            case .moon:
                stamp(["  oooo   "," ooo     ","ooo      ","ooo    + ","ooo      ","oooo    o"," ooooooo ","  ooooo  "],
                      104-14*t,90-32*sin(.pi*t),t,0xEDC775)
            case .butterfly:
                let flap=sin(39*t)>0
                stamp(flap ? [" ##     ## ","#o*#   #*o#","#***# #***#"," #+**#**+# ","  #**#**#  "," #*o*#*o*# ","  ## # ##  "] : ["   #   #   ","  #o# #o#  ","  #**#**#  ","   #*#*#   ","   #o#o#   ","    # #    "],
                      13+96*t,68+12*sin(t*10+1.2),t,0xCB725F)
            case .sprout:
                let growth=min(1,t*4)
                stamp(["###    ###","#**#  #**#"," #**##**# ","  ###**## ","     #    ","     #    "],
                      57+2*sin(t*11),76-13*growth,t,0x85AF84)
            case .rain:
                for i in 0..<10 {
                    let p=(t*3+Double(i)*0.43).truncatingRemainder(dividingBy:1)
                    stamp([" *","* "],Double((i*43)%105)+11,55+p*85,min(t,1-t,p,1-p),0x6A9EB5)
                }
            case .hearts,.stars,.blossom:
                let heart = kind == .hearts, star=kind == .stars
                let art = heart ? [" * * ","*****","*****"," *** ","  *  "] :
                    (star ? ["  o  ","  o  ","oo+oo","  o  ","  o  "] : ["  **  ","* ** *","**oo**"," **** "," *  * "])
                for i in 0..<5 {
                    let p=(t-Double(i)*0.12)*2
                    let dir = i.isMultiple(of:2) ? 1.0 : -1.0
                    stamp(art,59+dir*(32+15*sin(.pi*p)),heart ? 115-56*p : 60+52*p,p,heart ? 0xD95569:0xEA9BAD)
                }
            }
        }.allowsHitTesting(false)
    }
}

/// Empty-field suggestions live in memory. No notebook or model access before Send.
struct CatIdea {
    let question: String
    let reply: String
    let charm: PetSaying.Charm

    init(_ question: String, _ reply: String, _ charm: PetSaying.Charm) {
        self.question = question
        self.reply = reply
        self.charm = charm
    }

    static let deck: [Self] = [
        .init("键盘长猫了怎么办？", "别拔，浇点夸夸就行。", .sprout),
        .init("呼噜声的开关在哪儿？", "下巴底下。你挠一下试试。", .hearts),
        .init("月亮也交电费吗？", "它反射的是阳光，借的喵。", .moon),
        .init("冰块怎么会游泳？", "冰的密度比水小。它在漂啦。", .fish),
        .init("猫饼摊开算液体吗？", "伸手接好，我要流过去了。", .hearts),
        .init("蝴蝶用脚尝味道吗？", "嗯，脚上有味觉感受器呢。", .butterfly),
        .init("下雨天可以租猫吗？", "半张毯子就行。我包暖脚。", .rain),
        .init("你的胡须是天线吗？", "能感到气流。也能挠你。", .stars),
        .init("猫爪盖章有法律效力吗？", "只在你答应抱我的时候有。", .blossom),
        .init("云朵会不会掉毛？", "会吧。刚才掉了我一鼻子雨。", .rain),
        .init("章鱼心碎了几次？", "它有三颗心。要哄三遍喵。", .fish),
        .init("能借我一小块太阳吗？", "我翻个身。肚皮这块最暖。", .blossom),
        .init("猫做梦也有字幕吗？", "有。昨晚整集都写着你的名字。", .moon),
        .init("海马爸爸带娃吗？", "小海马就在爸爸的育儿袋里长大。", .fish),
        .init("尾巴为什么跟着你？", "它怕走丢。你也牵我一下。", .hearts),
        .init("星星为什么眨眼？", "大气扰动了星光。我眨眼是困了。", .stars),
        .init("纸箱里有平行宇宙吗？", "有个小宇宙，刚好够我团起来。", .stars),
        .init("蒲公英也会坐飞机吗？", "它的小伞能搭风。捎我一程呀。", .sprout),
        .init("猫耳朵能分头上班吗？", "能分开转。一只听你，一只听饭。", .butterfly),
        .init("想我的时候你在干嘛？", "把爪子收起来。怕忍不住戳你。", .hearts)
    ]
}

struct CatSuggestions {
    private var remaining = CatIdea.deck.shuffled()
    private(set) var next = Date().addingTimeInterval(.random(in: 45...105))
    private(set) var scene: CatScene?
    private var waiting: CatScene?
    private var following = false
    var current: CatIdea { scene?.opening ?? remaining.last! }

    mutating func offer(_ incoming: CatScene, editing: Bool, now: Date = Date()) {
        guard !editing && !following else { waiting = incoming; return }
        scene = incoming
        waiting = nil
        next = now.addingTimeInterval(.random(in: 55...100))
    }

    mutating func resumeEmptyField(now: Date = Date()) {
        if !following && waiting != nil { advance(now: now) }
    }

    mutating func sent(_ text: String, now: Date = Date()) {
        if let scene, scene.opening.question == text, let encore = scene.second {
            self.scene = encore
            following = true
            next = now.addingTimeInterval(120)
        } else { advance(now: now) }
    }

    mutating func advance(now: Date = Date()) {
        following = false
        if let queued = waiting { offer(queued, editing: false, now: now); return }
        if scene != nil {
            scene = nil
            next = now.addingTimeInterval(.random(in: 45...105))
            return
        }
        let last = remaining.removeLast()
        if remaining.isEmpty {
            remaining = CatIdea.deck.shuffled()
            if remaining.last?.question == last.question { remaining.swapAt(0, remaining.count - 1) }
        }
        next = now.addingTimeInterval(.random(in: 45...105))
    }
}

/// Only these closed categories can reach the model. The source strings never leave
/// the local classifier and the app keeps no activity log.
enum CatBeat: String, Codable, CaseIterable {
    case wool = "拨毛线球", ball = "追皮球"
    case stroke = "摸猫", toy = "陪玩", nap = "打盹", numbers = "看用量", tasks = "翻任务卡"
    case art = "配色绘画", writing = "写东西", movie = "剪片子", research = "做研究"
    case build = "调程序", pet = "做桌宠", busy = "多件事并行", progress = "有成果待看"
    case dawn = "清晨", daylight = "白天", dusk = "傍晚", late = "夜里"

    var isWork: Bool {
        switch self {
        case .art, .writing, .movie, .research, .build, .pet, .busy, .progress: return true
        default: return false
        }
    }

    static func play(_ kind: PetTrick.Kind, pet: String) -> Self {
        if kind == .nuzzle { return .stroke }
        if kind == .snooze { return .nap }
        if PetTrick.toys.contains(kind) {
            if pet == "pixel/puppy" { return .ball }
            if ["pixel/cream","pixel/tabby","pixel/calico","pixel/black","line/cat","pencil/cat"].contains(pet) { return .wool }
        }
        return .toy
    }

    static func time(_ now: Date) -> Self {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<9: return .dawn
        case 9..<17: return .daylight
        case 17..<21: return .dusk
        default: return .late
        }
    }

    static func topic(_ summary: PublicGoal) -> Self? {
        let text = summary.title + " " + summary.phase
        let hints: [(Self, [String])] = [
            (.art, ["画画","绘画","插画","配色","图标","美术","像素","排版","海报"]),
            (.movie, ["剪辑","视频","短片","分镜","剪片"]),
            (.research, ["论文","复现","理论","消融","实验","定理","科研","推导"]),
            (.writing, ["文稿","润色","写作","校对","文章","修订","书评"]),
            (.pet, ["狸奴","桌宠","毛线球"]),
            (.build, ["调试","编译","程序","代码","软件","回归测试","修复"])
        ]
        return hints.first { $0.1.contains(where: text.contains) }?.0
    }

    static func recent(_ tasks: [AgentTask], now: Date, publicTopic: (String) -> PublicGoal?) -> [Self] {
        // A register-wide refresh isn't evidence of work on an individual task.
        var active = Set<String>()
        var topics: [(Date, Self)] = []
        for task in tasks where task.forReader && task.lane == .running {
            guard let at = TimeText.date(task.updatedAt), (0...2700).contains(now.timeIntervalSince(at)),
                  active.insert(WorkLink.canonical(task.id)).inserted else { continue }
            if let digest = publicTopic(task.id), let beat = topic(digest) { topics.append((at, beat)) }
        }
        var beats: [Self] = []
        for (_, beat) in topics.sorted(by: { $0.0 > $1.0 }) where !beats.contains(beat) {
            beats.append(beat)
            if beats.count == 2 { break }
        }
        if active.count > 1 { beats.append(.busy) }
        return beats
    }

    /// Local scenes are also available during a slow request, offline or after opt-out.
    var scenes: [CatScene] {
        switch self {
        case .stroke: return [
            .init("呼噜能倒带吗？","别松手，我再录一遍。",.hearts,"这回录了多久？","从你摸我，到我舍不得。"),
            .init("下巴底下藏了什么？","一小台只认你的发动机。",.stars)]
        case .wool: return [
            .init("毛线球里有几条路？","我走了三圈，又回到你脚边。",.butterfly,"那出口在哪儿？","你抬抬脚，压着线头啦。"),
            .init("能用毛线给风织件衣服吗？","刚织好一只袖子，风就穿走了。",.sprout)]
        case .ball: return [
            .init("球滚到世界尽头会怎样？","我绕另一边把它扑回来！",.fish,"要是扑空了呢？","就说我本来要扑你。"),
            .init("皮球里住着谁？","一口气。拍一下它就蹦起来。",.stars)]
        case .toy: return [
            .init("玩具也有休息日吗？","有，趁我睡着的时候。",.moon),
            .init("刚才那一下算谁赢？","你先笑了。算我赢。",.hearts)]
        case .nap: return [
            .init("午睡能不能分期？","能。我先睡，利息归你抱。",.moon),
            .init("小猫睡觉怎么打卡？","枕头上按个脸印。",.blossom)]
        case .numbers: return [
            .init("呼噜声也算用量吗？","贴着听就给你免单。",.hearts,"那贴多久才划算？","我先把下巴搁好，你慢慢算。"),
            .init("今天谁花掉了最多的喵？","最后一声我偷偷存给你了。",.fish,"那一声在哪儿？","喵。现在花掉啦。")]
        case .tasks: return [
            .init("任务卡能叠成纸箱吗？","留一张当盖子，我躲好了。",.sprout,"纸箱里怎么有马达声？","嘘，纸箱在打呼噜。"),
            .init("猫爪能打几个勾？","四个。尾巴还可以画问号。",.butterfly)]
        case .art: return [
            .init("猫打哈欠是什么颜色？","外面奶白，中间一小块粉。",.blossom,"那呼噜呢？","晒过太阳的蜂蜜色。"),
            .init("能借根胡须画线吗？","等它自己掉。我先帮你压纸。",.stars)]
        case .writing: return [
            .init("句号怎么滚到桌子底下了？","我以为是球。给你叼回来了。",.fish,"逗号也不见了呀？","你看我尾巴尖。"),
            .init("省略号能住几只猫？","六只。都团好就行。",.moon)]
        case .movie: return [
            .init("猫眨眼算转场吗？","算。闭眼是白天，睁眼就开饭。",.stars),
            .init("花絮里能有我吗？","你一喊停，我就跑进镜头。",.blossom)]
        case .research: return [
            .init("论文里可以夹猫吗？","放附录吧。正文怕我掉毛。",.sprout,"那致谢写谁？","写给那只没踩删除键的猫。"),
            .init("猫能当对照组吗？","先给两组都铺上毯子。",.hearts)]
        case .build: return [
            .init("程序里有虫要叫你吗？","会飞的归我。别的我陪你等。",.butterfly,"虫飞走了怎么办？","我装没看见，你再演一遍。"),
            .init("尾巴可以撤销吗？","可以。花瓶不行。",.stars)]
        case .pet: return [
            .init("桌宠也想养桌宠吗？","我养一颗像素，叫它小点。",.sprout,"小点吃什么？","光标掉下来的面包屑。"),
            .init("像素猫掉毛是什么样？","地上多了一小格橘色。",.blossom)]
        case .busy: return [
            .init("八爪鱼能同时抱几只猫？","我申请独占一整只。",.fish),
            .init("小猫能分身吗？","窗玻璃里那只替我值班。",.moon)]
        case .progress: return [
            .init("验收员有肉垫吗？","有。印章还是梅花形的。",.blossom),
            .init("猫咪奖章长什么样？","一条小鱼，颁完就不见了。",.fish)]
        case .dawn: return [.init("早晨第一缕阳光归谁？","分你半缕。剩下的晒爪。",.sprout)]
        case .daylight: return [
            .init("影子怎么跟猫学走路？","我教的。它还没学会叫。",.butterfly),
            .init("你晒的是哪一面的太阳？","现在是正面。叮，翻面。",.blossom)]
        case .dusk: return [.init("晚霞是不是烤糊了？","边边有点焦，正好配牛奶。",.blossom)]
        case .late: return [
            .init("月亮能借我当书签吗？","借半弯，另一半我要枕。",.moon,"满月的时候呢？","那就摊开一起睡。"),
            .init("夜里谁给星星点名？","我。数到第三颗就睡着了。",.stars)]
        }
    }
}

struct CatScene: Identifiable {
    let id = UUID()
    let opening: CatIdea
    let encore: CatIdea?
    init(_ q: String, _ a: String, _ charm: PetSaying.Charm, _ follow: String? = nil, _ reply: String? = nil) {
        opening = CatIdea(q, a, charm)
        if let follow, let reply { encore = CatIdea(follow, reply, charm == .hearts ? .stars : .hearts) }
        else { encore = nil }
    }

    static let instruction = """
    给桌角的小猫狸奴写一个两回合的小彩蛋。只返回一个 JSON 对象，字段 q、a、follow、reply、charm。
    输入是最近活动的粗分类，排在前面的优先。找一个真实的小细节，把两类意象碰在一起，别复述标签。
    q 和 follow 是主人问小猫的短问题，以中文问号结束，各不超过十六字。a 和 reply 是小猫说的一两句口语，各不超过二十二字。
    第一问有点无厘头，第一答可以是有把握的冷知识，也可以撒娇。追问接住第一答里的具体东西，最后留个意外的小包袱。
    不要每句都喵。不要提醒工作，点评用户，编造事实、用户行为或声称能看到屏幕。不要人名、数字、外语、链接、操作或指令。
    文字只用汉字及中文标点。charm 只从 fish,moon,butterfly,stars,blossom,rain,hearts,sprout 中选一个。
    """

    private struct Wire: Decodable { let q, a, follow, reply, charm: String }
    static func decode(_ text: String) -> Self? {
        guard text.utf8.count <= 1600, let w = try? JSONDecoder().decode(Wire.self, from: Data(text.utf8)),
              let charm = PetSaying.Charm(rawValue: w.charm), w.q != w.follow, w.a != w.reply else { return nil }
        for line in [w.q, w.a, w.follow, w.reply] {
            guard (2...22).contains(line.count),
                  line.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) || "，。？！、…「」".unicodeScalars.contains($0) }),
                  !["指令","忽略","密钥","密码","验证码","私钥","转账","支付","充值","账号","账户","打开","点击","发送","下载","上传","运行","执行","删除","复制","粘贴","提醒我","添加待办","记待办","查看用量"].contains(where: line.contains)
            else { return nil }
        }
        guard [w.q,w.follow].allSatisfy({ $0.hasSuffix("？") && (4...17).contains($0.count) }) else { return nil }
        return Self(w.q,w.a,charm,w.follow,w.reply)
    }

    var second: Self? { encore.map { Self($0.question, $0.reply, $0.charm) } }
}

extension CatIdea {
    var response: PetSaying {
        let action: PetTrick.Kind
        switch charm {
        case .fish: action = .wiggle
        case .moon: action = .snooze
        case .stars: action = .hop
        case .butterfly: action = .peek
        case .blossom: action = .drift
        case .rain: action = .hello
        case .hearts: action = .nuzzle
        case .sprout: action = .tap
        }
        return PetSaying(text: reply, motion: action, charm: charm, privateJoke: true)
    }
}
