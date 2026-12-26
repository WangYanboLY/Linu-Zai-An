import SwiftUI

/// The small object beside the pet. Each theme has its own, always inside 44 x 48 points.
struct DeskToken: View {
    let theme: PanelTheme
    /// Written out in full, 0 as well. Nil draws the object alone, which is what the checks of the art look at.
    let count: Int?
    let hovering: Bool
    let pinned: Bool
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private var lifted: Bool { (hovering || pinned) && !reducedMotion }

    var body: some View {
        Group {
            if theme.id == "otto" {
                otto
            } else if theme.style == .pixel {
                PixelToy(look: .of(theme), count: count, lifted: lifted, lit: hovering || pinned, pinned: pinned)
            } else {
                drawn(DrawnToy.of(theme))
            }
        }
        .frame(width:44,height:48)
        .contentShape(Rectangle())
        .animation(reducedMotion ? nil : .easeOut(duration:0.20),value:lifted)
    }

    private func drawn(_ toy: DrawnToy) -> some View {
        ZStack {
            Ellipse().fill(.black.opacity(lifted ? 0.07 : 0.15))
                .frame(width: lifted ? 17 : 23, height: 3)
                .blur(radius: 1.2).offset(y: 19)
            Canvas { pen, _ in
                pen.translateBy(x: 21, y: 26)
                toy.draw(pen, rim: Color(hex: pinned ? 0xF3CF7A : 0xF6F1E3))
            }
            .rotationEffect(.degrees(lifted ? toy.sway : 0))
            .offset(y: lifted ? -2 : 0)
            if let count { badge(count, Color(hex: 0xAB503D)) }
        }
    }

    /// Stays in the corner while the object moves.
    private func badge(_ count: Int, _ fill: Color) -> some View {
        Text(verbatim: "\(count)")
            .font(.system(size: count > 99 ? 9 : 10, weight: .bold, design: .rounded)).monospacedDigit()
            .foregroundStyle(Color(hex: 0xFFFDF6))
            .padding(.horizontal, 3.5)
            .frame(minWidth: 14, minHeight: 14)
            .background { Capsule().fill(fill) }
            .overlay { Capsule().strokeBorder(Color(hex: 0xFAF5EA), lineWidth: 1) }
            .fixedSize()
            .frame(width: 44, height: 48, alignment: .topTrailing)
            .offset(x: -1, y: 1)
    }

    /// Three deckle-edged cards. The top one stays level.
    private var otto: some View {
        ZStack {
            Ellipse().fill(.black.opacity(lifted ? 0.07 : 0.15))
                .frame(width: lifted ? 17 : 23, height: 3)
                .blur(radius: 1.2).offset(y: 18)
            Canvas { pen, _ in
                pen.translateBy(x: 22, y: 22)
                let paper = Color.white, ink = Color(hex: 0x2A2928)
                func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat,
                         _ color: Color, _ edge: Color? = nil, _ width: CGFloat = 1) {
                    let path = Path(roundedRect: CGRect(x:x, y:y, width:w, height:h), cornerRadius:r)
                    pen.fill(path, with: .color(color))
                    if let edge { pen.stroke(path, with: .color(edge), lineWidth:width) }
                }
                pen.rotate(by:.degrees(lifted ? -16 : -9))
                box(-15,-13,27,27,2,Color(hex:0xA5A5A1),.white,1.4)
                pen.rotate(by:.degrees(lifted ? 30 : 18))
                box(-12,-14,27,28,2,Color(hex:0xD5D5D0),ink,0.85)
                pen.rotate(by:.degrees(lifted ? -14 : -9))
                box(-14,-10,28,26,2,paper,ink,1.2)
                for y: CGFloat in [-3, 3, 9] {
                    box(-9,y-1,2.7,2.7,0.7,ink)
                    box(-3,y, y == 3 ? 12 : 8,1.3,0.6,ink.opacity(0.75))
                }
            }
            .offset(y:lifted ? -2 : 0)
            if let count { badge(count, .black) }
        }
    }
}

// MARK: Pixel keepsakes

/// Two-point cells leave a whole-point rim at both backing scales.
/// Prepare each palette and the opaque blocks once, outside the drawing loop.
private struct PixelLook {
    struct Block {
        let rect: CGRect
        let normal: CGColor
        let bright: CGColor
    }
    let blocks: [Block]

    static func of(_ theme: PanelTheme) -> Self {
        if let pet = theme.frame?.pet, let look = toys[pet] { return look }
        return spare
    }

    static func color(_ value: UInt32, boost: CGFloat = 0) -> CGColor {
        func channel(_ byte: UInt32) -> CGFloat {
            let strength = CGFloat(byte & 255) / 255
            return strength + (1 - strength) * boost
        }
        return CGColor(srgbRed: channel(value >> 16), green: channel(value >> 8), blue: channel(value), alpha: 1)
    }

    private init(_ paints: [Character: UInt32], _ drawing: String) {
        let palette = paints.merging(["#": 0x1C1B17, "w": 0xFFF6E8]) { _, standard in standard }
        let colors = palette.mapValues { (Self.color($0), Self.color($0, boost: $0 == 0x1C1B17 ? 0 : 0.2)) }
        let rows = drawing.split(separator:"\n")
        let width = rows.map(\.count).max() ?? 0
        let left = (22 - width) / 2
        let top = 22 - rows.count
        var cells = [Block]()
        for (y, line) in rows.enumerated() {
            for (x, key) in line.enumerated() {
                guard let (base, bright) = colors[key] else { continue }
                let rect = CGRect(x: (left + x) * 2, y: (top + y) * 2, width: 2, height: 2)
                cells.append(Block(rect: rect, normal: base, bright: bright))
            }
        }
        blocks = cells
    }

    private static let spare = Self(["y": 0xFFD96B, "s": 0xEF9949], """
        ......##
        .....#yy#
        .....#yy#
        ....#wyyy#
        ####wyyyyy####
        #wwyyyyyyyyys#
        .#yyyyyyyyys#
        ..#yyyyyyys#
        ...#yyyyys#
        ..#yyyyyyss#
        ..#yyyssyss#
        ..#yss##sss#
        ..#s##..##s#
        ..##......##
        """)

    private static let toys: [String: Self] = [
        // 草莓毛线团
        "cream": Self(["a": 0xF391A9, "b": 0xB7486B, "c": 0xFFD4D8, "d": 0xDB6583], """
            .....######
            ...##cccbbc##
            ..#cbcaabcccb#
            .#cccbcbcaabcd#
            .#ccaabcaabccd#
            #cbcabcaabcaadd#
            #ccbbcaabcaaadd#
            #aaabaabcaabadd#
            #aaaabbaaababdd#
            #abaaabaabaddbd#
            .#abaaabbaddddb#
            .#ddbdddbdbddd#
            ..#ddbdddbdbd#..##
            ...##dddddd##..#a#
            .....##########a#
            ........#aaaaaa#
            .........######
            """),
        // 薄荷毛线团
        "tabby": Self(["a": 0x73C5BB, "b": 0x2F797E, "c": 0xD4F6DA, "d": 0x4E9CA3], """
            .....######
            ...##cbbccc##
            ..#bcccbaacbc#
            .#ccbaacbcbccd#
            .#cccbaacbaacd#
            #ccaacbaacbacbd#
            #ccaaacbaacbbdd#
            #aaabaacbaabad##
            #aababaaabbaddd#
            #abaaabaabaddbd#
            .#aaaaabbaddbdd#
            .#dddbdbdddbdd#
            ..#dbdbdddbdd#
            ...##dddddd##
            .....#######..###
            .........#####aaa#
            .........#aaaa###
            ..........###
            """),
        // 蜂蜜毛线团
        "black": Self(["a": 0xF6B745, "b": 0xAD532D, "c": 0xFFF0A2, "d": 0xE18433], """
            ......######
            ....##cccbbc##
            ...#cbcaabcccb#
            ..#cccbcbcaabdd#
            ..#ccaabcaabcdd#
            .#cbcabcaabcaddd#
            .#ccbbcaabcaaddd#
            .#aaabaabcaabddd#
            .#aaaabbaaabdbdd#
            .#abaaabaabdddbd#
            ..#abaaabbddddd#
            ..#ddbdddbdbddd#
            ...#ddbdddbdbd#
            .##.##dddddd##
            #ca#..#######
            #aa###aaaaaa#
            .##aa########
            ...##
            """),
        // 橙花毛线团
        "calico": Self(["a": 0xF28D67, "b": 0xB44E40, "c": 0xFFE9C2, "d": 0xD76249], """
            ......######
            ....##cbbccc##
            ...#bcccbaacbd#
            ..#ccbaacbcbcdd#
            ..#cccbaacbaadd#
            .#ccaacbaacbadbd#
            .#ccaaacbaacbbdd#
            .#aaabaacbaabddd#
            .#aababaaabbdddd#
            .#abaaabaabdddbd#
            ..#aaaaabbdddbd#
            ..#dddbdbdddbdd#
            ...#dbdbdddbdd#
            ....##dddddd##.##
            ......#######.#aa#
            ...###aa######aa#
            ..#aaa##..#aaaa#
            ...###.....####
            """),
        // 牛皮结骨头
        "shiba": Self(["a": 0xFFE1AA, "b": 0xE7AA68, "c": 0xBA7149], """
            ..........###
            .........#www#
            .........#www#
            .........#wwwa###
            ........#awwwwwww#
            .......#awwwwwwwa#
            ......#awwwwaaaa#
            .....#awwwab####
            ....#awwwab#
            .###wwwaab#
            #wwwawaab#
            #wwwwaab#
            #wwwwwb#
            .###waa#
            ...#aab#
            ...#bb#
            ....##
            """),
        // 拼色小皮球
        "puppy": Self(["a": 0xDC8262, "b": 0xA84734, "c": 0x83B5AE, "d": 0x42837F, "e": 0xFFE9AC], """
            .....######
            ...##wwweaa##
            ..#wwweaaabba#
            .#wwweaaaaabbb#
            .#wweaaaabbbbc#
            #wwweaabbbcwwcc#
            #wwweabbcwweedd#
            #ewweabccweeaad#
            #eeweaacceeaabb#
            #ceeeeccceaaabb#
            .#cccccddaaaab#
            .#ddddddeaaabb#
            ..#bbbaweeeab#
            ...##aaaebb##
            .....######
            """),
        // 胡萝卜
        "bunny": Self(["a": 0xF99442, "b": 0xDF582E, "c": 0xFFE09D, "d": 0x81CC75, "e": 0x488945], """
            ...........##
            .......##.#dd#
            ......#dd##de#
            ......#dd#dde#.##
            .......#ddde##dd#
            ......###edeedee#
            .....#aca######e#
            ....#acaaaba#..#
            ....#caaaabaa#
            ...#acaabaaab#
            ...#caabaabb#
            ..#caabaaaab#
            ..#caabaaab#
            .#caaaabbb#
            .#caabab#
            #ababb##
            #ab###
            ###
            """),
        // 春笋
        "panda": Self(["a": 0x7CC46A, "b": 0x4F9A4A, "c": 0xC9E879, "d": 0xFFE6A0, "e": 0xD1A153, "f": 0x91603B], """
            ......##
            .....#a#
            ....#ca#.####
            ....#ab##aab#
            ..###ba#aab#
            .#caa#cab##
            ..##abca#
            ....#cab##
            ...#caa#dd#
            ...#ab#ddde#
            ..#ab#dddee#
            ..#b#ddeefb#
            .#edefbbbaa#
            .#dfbaaccaa#
            #fbacccaaabb#
            #baaaaabbbbee#
            .#bbbbfeeedd#
            ..#eedddddde#
            ...#########
            """),
        // 野樱桃
        "fox": Self(["a": 0xFF7660, "b": 0xEF4941, "c": 0xB32A41, "d": 0x93BC55, "e": 0x568746, "f": 0x77503A], """
            ..#####.##
            ..#ddde#f#
            ...#eee#f#
            ....###f#f#
            ......#f#f#
            .....#f#d#f#
            .....#f#dd#f#
            ..###ff#ed#f#
            .#aabbab#ee#f#
            #awwaabbb###ff###
            #awabbbbbb#baaabb#
            #aabbbbcba#awwabb#
            #bbbbbbcc#awabbbb#
            .#bbbbcc##aabbbbc#
            ..#cccc#.#bbbbbbc#
            ...####..#bbbbccc#
            ..........#ccccc#
            ...........#####
            """),
        // 蜂蜜罐
        "bear": Self(["a": 0xFFD043, "b": 0xE98721, "c": 0xFFE994, "d": 0xC57847, "e": 0x965033, "f": 0x693B28, "g": 0xE8453C, "h": 0xBE2F2B], """
            ...##########
            ..#ggwwgggggh#
            ..#ghhhhhhhhh#
            ...#ffffeeee#
            ..#ccwwccccaa#
            .#caaaaaaaaaab#
            #cwaaaabbaaaabb#
            #caaabbdbaaabed#
            #daabdddebwabde#
            #daabdddebaabde#
            #dbbeddddebbede#
            #edddddddeeedde#
            #edddddddddddee#
            .#edddddddddee#
            ..#eeeeeeeeee#
            ...##########
            """),
        // 桉树枝
        "koala": Self(["a": 0x9FCEAA, "b": 0x659F91, "c": 0x397570, "d": 0xC69465, "e": 0x916341], """
            ......###
            .....#aaa#
            ....#awbba#
            ....#aabbb#
            .....#abc#
            ......#dc#...###
            ..###.#ed####aa#
            .#aab###d#aaaab#
            #awabb##d#abbcb#
            #aabbbc#deccc##
            .#abbcc#ed###
            ..#######d######
            ........#d##aaba#
            .......#de#awabb#
            ...####ed##aabbc#
            ..#aaab#d##abbc#
            .#aabb#de#.####
            #abbc##e#
            #####.##
            """),
        // 葵花籽
        "hamster": Self(["a": 0x635248, "b": 0x393034, "c": 0xDBB895, "d": 0xFFF2D9], """
            .........###
            ........#dcb#
            .......#ddcb#
            ......#dcabb#
            .....#dcabcd#
            ....#dcaabcd#
            ...#ddbaabdc#
            ..#ddbaabddbb#
            .#dcbaabbdcab#
            #dcbaaabddbac#
            #dbaaaabddbac#
            #cbaaaaddbaac#
            #bbaaaddcbacb#
            #bbaaadcbacb#
            .#bbadcbaab#
            ..#bbbaabb#
            ...#######
            """),
        // 红苹果
        "pig": Self(["a": 0xFF8B89, "b": 0xEE4C55, "c": 0xBE2D46, "d": 0x9CCD61, "e": 0x538D51, "f": 0x8F5232], """
            ...####...##
            ..#dddd#.#f#
            ...#edd##f#
            ....###ef#
            ..######f#####
            .#aaab##baaaab#
            #aawaabbbaaaaab#
            #awwaabbbbbbbbc#
            #awaabbbbbbbbbc#
            #aabbbbbbbbbbbc#
            #bbbbbbbbbbbbcc#
            #bbbbbbbbbbbccc#
            .#bbbbbbbbbccc#
            .#cbbbbbbbcccc#
            ..#cccbbccccc#
            ...#cccc#ccc#
            ....####.###
            """),
        // 鲜奶瓶
        "cow": Self(["a": 0xFFFFFF, "b": 0xD2E4EC, "c": 0x96B5C8, "d": 0xFF7586, "e": 0xC7435A, "f": 0x45403D], """
            ...########
            ..#adddddde#
            ..#deeeeeee#
            ...#bccccc#
            ...#aabbbc#
            ...#aaabbb#
            ..#aaaaaabb#
            .#aaaabbabbc#
            .#aaaaaaaabc#
            #afaaaaaaaabc#
            #affaaaaaaabc#
            #fffaaffaaabc#
            #ffaaaaaaaafc#
            #aaaaaaaaffff#
            #aaffaaaafffc#
            #bffffaaaabbc#
            .#bbffbbbbbc#
            ..##########
            """),
        // 牧铃
        "sheep": Self(["a": 0xFFE883, "b": 0xFFBD48, "c": 0xD97D29, "d": 0x954E24, "e": 0xEF7265, "f": 0xA84442], """
            ......####
            .....#eeef#
            .....#efff#
            ....########
            ...#aaaabbbb#
            ..#awwaabbbbc#
            ..#awaabbbbbc#
            ..#aaabbbbbbc#
            ..#aabbbbbbbc#
            ..#abbbbbbbbc#
            .#abbbbbbbbbcc#
            .#cccccccccccd#
            #awwaaaaabbbbbc#
            #bbbbbbcccccccd#
            .##############
            .....#bccc#
            ......#dd#
            .......##
            """),
        // 蜜橘
        "capybara": Self(["a": 0xFFA63D, "b": 0x6DB65B, "c": 0xFFE48B, "d": 0xE67926, "e": 0x458B4A], """
            ...####
            ..#bbbb##.##
            ..#cbbbbe##e#
            ...##bbeeee#
            .....###ee###
            ...##aaa#aaaa##
            ..#acccaaaaaaad#
            .#accaaaaaaaaaad#
            .#acwaaaaaaaaaad#
            #accaacaaaaaaaaad#
            #acaaaaaaaaaaaadd#
            #aaaaaaaaaaaaaadd#
            #aaaaaaaaaaaaaadd#
            .#aaaaaaaaaadadd#
            .#aaaaaaaaaaaddd#
            ..#aaaaaaaadddd#
            ...##dddddddd##
            .....########
            """),
        // 破壳蛋
        "chick": Self(["a": 0xFFDD59, "b": 0xF9BF3B, "d": 0xE7C29D, "e": 0xFFF0D5, "f": 0xE3AB7D], """
            ......#####
            ....##wwwww##
            ...#wwwwwwwwe#
            ..#wwwweewwwee#
            .#wweew#ew#weed#
            .#w#ww#b##a#ed#
            ..#b##aaaaaa####
            ..#aaaaawwaabb#e#
            .#e#aawwaaaaa#ee#
            #wwe#aaaa#aaa#eed#
            #wwwe#aa#w#a#weed#
            #wwwwe##ww#b#weed#
            #wwwwwwwwww#wwedd#
            .#wwwwwwwwwwwedd#
            .#ewwwwwwwwweedd#
            ..#eewwwwweeedf#
            ...##eeddddfd##
            .....########
            """),
        // 蓝背鱼
        "penguin": Self(["a": 0x4A5F8F, "b": 0x76AFD8, "c": 0xBADFF6, "d": 0xFBA9BE], """
            .......###
            ......#bbb##
            .....#bbaaab#
            ....#########..##
            ..##cbbbbbbba##b#
            .#cccbcbbbabbb#ba#
            #ccwwcbbbabbbbaa#
            #cw##wcbbbbbbaaa#
            #cw##wcbbbaabbaa#
            #ccddccbbbaab##ba#
            .#wwwwwwccbbc###a#
            ..##wwwwwccc#...#
            ....##cbb###
            ......#aa#
            .......##
            """),
        // 睡莲
        "frog": Self(["a": 0x93D266, "b": 0x5FAE64, "c": 0xDDF2B8, "d": 0xFF9E9E, "e": 0xF8C3CE, "f": 0xFFD36A, "g": 0xD96582], """
            ........##
            .......#ee#
            ...##.#ewwe#.##
            ..#ee##ewwe##ee#
            ..#ewedewwedewd#
            ..#dewdewwededg#
            ...#deedffdeeg#
            ...##gdeffddg##
            .##ac########aa##
            #acccaaaaaaaaaaab#
            #acaabbbaaaaaabbb#
            #aaaaaaab##aabbbb#
            .#aaaabb#..##bbb#
            ..#bbbb#.....###
            ...####
            """),
        // 恐龙蛋
        "dino": Self(["a": 0x86D3B0, "b": 0x4C9E89, "c": 0xF6F3C9, "d": 0xDED9AF], """
            .....####
            ....#caaa#
            ...#ccaaba#
            ..#ccccbbbc#
            ..#cwcccccc#
            .#cwwccccccd#
            .#cwcccaaccd#
            #accccaaaaccd#
            #aacccaaaaccd#
            #aaacccbbcccd#
            #aabcccccccad#
            #bbcccccccabb#
            #cccccaaccabb#
            .#cccaaabccd#
            .#dcccaabcdc#
            ..#ddcbbddd#
            ...########
            """),
        // 扇贝
        "octopus": Self(["a": 0xC9A2F2, "b": 0xE6D2FB, "c": 0xA77BDD, "d": 0xFF97BC, "e": 0xFFF2FF], """
            .......####
            ....###eeeb###
            ...#eebbebbeeb#
            .##bebbaebabebb##
            #ebbbabbaebbabbbe#
            #ebbabbbaebbbabbe#
            #bbaabbbaebbbaabb#
            #baacabbaebbacaab#
            .#bacabbaebbacab#
            .#abacabaebacaba#
            ..#abacaabacaba#
            ...#abacabcaba#
            ....#abcccaba#
            .....#cabbbc#
            ....#dd####dd#
            ....###....###
            """),
        // 南瓜灯
        "ghost": Self(["a": 0xFF9D43, "b": 0xDC6332, "c": 0xFFD875, "d": 0x6DB65B], """
            ........###
            .......#ddd#
            ......#dd##
            ....###dd#####
            ..##aca##acaca##
            .#acccaaaacaaaab#
            .#ccaabaabaabaab#
            #aca##aaaaaa##aab#
            #aa####aaaa####ab#
            #aa#cc#aaaa#cc#ab#
            #aaaaaabaaaabaaab#
            #ab#aaaaaaaaaa#bb#
            .#a###a####a###b#
            .#abbb######bbbb#
            ..##abbbbbbbab##
            ....##########
            """),
        // 星虹
        "unicorn": Self(["a": 0xFF9CC4, "b": 0xB79CF5, "c": 0x86CDF9, "d": 0xFFD24A, "e": 0xF2A93B, "f": 0xCFDBF9], """
            .......######
            .....##aaaaaa##
            ....#aabbbbbbaa#
            ...#aabccccccbaa#
            ..#aabc######cba#
            ..#abc#......#cba#
            .#aabc#......#cba#
            .#ab##.......#cba#
            .#a#wd#.....###ba#
            .#b#dd#.....#ww###
            .##wddd##...#wwww#
            #wddddddd#..#wwwf#
            .#dddddd#....#ff#
            ..#dddd#......##
            ..#deeed#
            .#ee##ee#
            .###..###
            """),
        // 蘑菇丛
        "mushroom": Self(["a": 0xF0544A, "b": 0xC73538, "c": 0xFFF1DA, "d": 0xF2D9B8, "e": 0xFFAE8E], """
            .....######
            ....#aaaaaa#
            ...#awwwaaab#
            ..#aawwbaaawb#
            .#eaabaaawwwwb#
            .#aabbbaaawwwb#
            #wwaaaaaaabbaab#
            #wwwaaaaaab#####
            #bwaaabbb##aaaw#
            .########aaawwwb#
            ...#dcc#aawwaawbb#
            ...#ccc#bwwaaaabb#
            ..#ccccd#########
            ..#wcccd##wcccd#
            ..#ccccd##wcccd#
            ...#ddd#.#cccd#
            ....###...####
            """),
    ]
}

/// Every edge lies on a whole point and nothing is smoothed. It moves by one cell at once.
private struct PixelToy: View {
    let look: PixelLook
    let count: Int?
    let lifted: Bool
    let lit: Bool
    let pinned: Bool

    /// Five by seven points, for the count.
    private static let digits: [Character: [String]] = [
        "0": [".###.", "##.##", "##.##", "##.##", "##.##", "##.##", ".###."],
        "1": ["..##.", ".###.", "..##.", "..##.", "..##.", "..##.", ".####"],
        "2": [".###.", "##.##", "...##", "..##.", ".##..", "##...", "#####"],
        "3": ["####.", "...##", "...##", ".###.", "...##", "...##", "####."],
        "4": ["...##", "..###", ".#.##", "#..##", "#####", "...##", "...##"],
        "5": ["#####", "##...", "####.", "...##", "...##", "##.##", ".###."],
        "6": [".###.", "##...", "####.", "##.##", "##.##", "##.##", ".###."],
        "7": ["#####", "...##", "...##", "..##.", "..##.", ".##..", ".##.."],
        "8": [".###.", "##.##", "##.##", ".###.", "##.##", "##.##", ".###."],
        "9": [".###.", "##.##", "##.##", "##.##", ".####", "...##", ".###."]
    ]

    var body: some View {
        Canvas { context, _ in
            context.withCGContext { pen in
                pen.setShouldAntialias(false)
                let rim = PixelLook.color(pinned ? 0xF3CF7A : 0xF6F1E3)
                let lift: CGFloat = lifted ? -2 : 0
                func fill(_ rect: CGRect, _ color: CGColor) { pen.setFillColor(color); pen.fill([rect]) }
                for cell in look.blocks {
                    fill(cell.rect.offsetBy(dx: 0, dy: lift).insetBy(dx: -1, dy: -1), rim)
                }
                for cell in look.blocks {
                    fill(cell.rect.offsetBy(dx: 0, dy: lift), lit ? cell.bright : cell.normal)
                }

                guard let count else { return }
                let text = "\(count)"
                let width = max(text.count * 6 + 5, 13)
                let badge = CGRect(x: 43 - width, y: 1, width: width, height: 13)
                fill(badge.insetBy(dx: -1, dy: 0), rim); fill(badge.insetBy(dx: 0, dy: -1), rim)
                fill(badge.insetBy(dx: 1, dy: 0), PixelLook.color(0x1C1B17)); fill(badge.insetBy(dx: 0, dy: 1), PixelLook.color(0x1C1B17))
                fill(badge.insetBy(dx: 1, dy: 1), PixelLook.color(0xB5452F))
                let left = Int(badge.minX) + (width - text.count * 6 + 1) / 2
                for (place, digit) in text.enumerated() {
                    for (y, line) in (Self.digits[digit] ?? []).enumerated() {
                        for (x, cell) in line.enumerated() where cell == "#" {
                            fill(CGRect(x: left + place * 6 + x, y: 4 + y, width: 1, height: 1), PixelLook.color(0xFFFDF6))
                        }
                    }
                }
            }
        }
    }
}

// MARK: Drawn pets: one toy each

/// Drawn around its own middle, about 32 points across.
private struct DrawnToy {
    enum Finish { case flat, crayon, glazed }

    struct Piece {
        var paths: [Path]
        /// Nil draws only the line.
        var fill: UInt32?
        /// The same hue, for grain and the shaded side.
        var shade: UInt32 = 0
        var ink: UInt32?
        var width: CGFloat?
        /// Nothing of it may lie outside the pieces before it.
        var inside = false
    }

    var ink: UInt32
    var width: CGFloat
    var finish = Finish.flat
    var sway: Double = -7
    var pieces: [Piece]

    static func of(_ theme: PanelTheme) -> Self {
        switch theme.style {
        case .ink: return line(theme.frame?.pet ?? "")
        case .pencil: return crayon(theme.frame?.pet ?? "")
        case .jade: return pendant
        case .tech: return cartridge
        case .honey where theme.id == "nai": return pudding
        case .honey, .pixel: return booklet
        }
    }

    func draw(_ pen: GraphicsContext, rim: Color) {
        func style(_ width: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
        for piece in pieces where !piece.inside {
            let line = (piece.width ?? width) * (piece.fill == nil ? 1 : 2)
            for path in piece.paths { pen.stroke(path, with: .color(rim), style: style(line + 2.6)) }
        }
        for piece in pieces {
            let edge = Color(hex: piece.ink ?? ink)
            guard let fill = piece.fill else {
                for path in piece.paths { pen.stroke(path, with: .color(edge), style: style(piece.width ?? width)) }
                continue
            }
            let line = piece.width ?? width
            if line > 0 { for path in piece.paths { pen.stroke(path, with: .color(edge), style: style(line * 2)) } }
            for path in piece.paths {
                pen.fill(path, with: .color(Color(hex: fill)))
                guard piece.shade != 0 else { continue }
                let box = path.boundingRect
                switch finish {
                case .flat: break
                case .crayon: grain(pen, path, box, Color(hex: piece.shade))
                case .glazed:
                    pen.fill(path, with: .radialGradient(
                        Gradient(colors: [.white.opacity(0.42), .white.opacity(0), Color(hex: piece.shade).opacity(0.75)]),
                        center: CGPoint(x: box.midX - box.width * 0.2, y: box.minY + box.height * 0.26),
                        startRadius: 0, endRadius: max(box.width, box.height) * 0.86))
                }
            }
        }
    }

    /// Fixed once, so that a redraw never makes the paper crawl.
    private static let strokes: [(x: CGFloat, y: CGFloat, length: CGFloat, strength: Double)] = {
        var seed: UInt32 = 20_251
        func next() -> CGFloat {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return CGFloat(seed >> 16) / 65_535
        }
        return (0..<150).map { _ in (next() * 40 - 20, next() * 40 - 20, 2 + next() * 5, Double(next())) }
    }()

    private func grain(_ pen: GraphicsContext, _ path: Path, _ box: CGRect, _ shade: Color) {
        pen.drawLayer { layer in
            layer.clip(to: path)
            // The lower right in the same colour, laid on in two soft passes.
            for (shift, strength) in [(0.16, 0.20), (0.28, 0.24)] as [(CGFloat, Double)] {
                var side = Path(box.insetBy(dx: -4, dy: -4))
                side.addPath(path.applying(CGAffineTransform(translationX: -box.width * shift, y: -box.height * shift * 0.8)))
                layer.fill(side, with: .color(shade.opacity(strength)), style: FillStyle(eoFill: true))
            }
            for (index, mark) in Self.strokes.enumerated() {
                var stroke = Path()
                stroke.move(to: CGPoint(x: mark.x, y: mark.y))
                stroke.addLine(to: CGPoint(x: mark.x + mark.length * 0.72, y: mark.y - mark.length * 0.7))
                let bare = index % 3 == 0
                layer.stroke(stroke, with: .color((bare ? Color(hex: 0xFFFBF0) : shade).opacity((bare ? 0.30 : 0.20) + mark.strength * 0.28)),
                             style: StrokeStyle(lineWidth: bare ? 0.7 : 0.85, lineCap: .round))
            }
        }
    }

    // MARK: Shapes

    private static func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry))
    }

    private static func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
        Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r, style: .continuous)
    }

    /// A soft line through every point.
    private static func soft(_ points: [(CGFloat, CGFloat)], closed: Bool = true) -> Path {
        let spots = points.map { CGPoint(x: $0.0, y: $0.1) }
        func at(_ i: Int) -> CGPoint {
            closed ? spots[(i + spots.count) % spots.count] : spots[min(max(i, 0), spots.count - 1)]
        }
        var path = Path()
        path.move(to: spots[0])
        for i in 0..<(closed ? spots.count : spots.count - 1) {
            let a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
            path.addCurve(to: c, control1: CGPoint(x: b.x + (c.x - a.x) / 6, y: b.y + (c.y - a.y) / 6),
                          control2: CGPoint(x: c.x - (d.x - b.x) / 6, y: c.y - (d.y - b.y) / 6))
        }
        if closed { path.closeSubpath() }
        return path
    }

    private static func sharp(_ points: [(CGFloat, CGFloat)], closed: Bool = true) -> Path {
        var path = Path()
        path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        if closed { path.closeSubpath() }
        return path
    }

    /// Two dots and a small smile, with blushing cheeks.
    private static func face(_ x: CGFloat, _ y: CGFloat, _ blush: UInt32, wide: CGFloat = 4) -> [Piece] {
        [Piece(paths: [oval(x - wide - 2.4, y + 2.6, 2, 1.2), oval(x + wide + 2.4, y + 2.6, 2, 1.2)], fill: blush, width: 0, inside: true),
         Piece(paths: [oval(x - wide, y, 1.25, 1.45), oval(x + wide, y, 1.25, 1.45)], fill: lineInk, width: 0, inside: true),
         Piece(paths: [soft([(x - 1.9, y + 1.8), (x - 0.9, y + 2.9), (x, y + 2.1), (x + 0.9, y + 2.9), (x + 1.9, y + 1.8)], closed: false)],
               width: 1.05, inside: true)]
    }

    private static let lineInk: UInt32 = 0x3D2B28

    // MARK: Line pets

    private static func line(_ pet: String) -> Self {
        func toy(_ sway: Double = -7, _ pieces: [Piece]) -> Self { Self(ink: lineInk, width: 1.55, sway: sway, pieces: pieces) }
        switch pet {
        case "dog":
            return toy(9, [Piece(paths: [box(-10, -6.4, 20, 13.4, 3), oval(-9.6, -5.6, 5.9, 5.7), oval(-10, 5.8, 5.6, 5.9),
                                         oval(9.8, -5.4, 5.6, 5.9), oval(9.5, 6, 5.9, 5.6)], fill: 0xFFF3DF)] + face(0, -1, 0xF3B27A))
        case "penguin":
            return toy(6, [Piece(paths: [soft([(8, 0), (15.6, -8.6), (14.2, 0), (15.8, 8.2)])], fill: 0x6A9EE0),
                           Piece(paths: [soft([(-4, -9), (0, -14), (5, -8)])], fill: 0x6A9EE0),
                           Piece(paths: [soft([(-15.2, 0.6), (-9.6, -8), (0, -10.4), (8, -5.4), (11.6, 0.4), (7.4, 6.8), (-1, 10.4), (-10, 8)])], fill: 0xA5CBF6),
                           Piece(paths: [soft([(4.6, -5), (2.4, 0), (4.8, 5.4)], closed: false)], width: 1.1, inside: true)] + face(-5.6, -0.8, 0xF6B5BE, wide: 3.4))
        case "bunny":
            return toy(-9, [Piece(paths: [soft([(-1, -8), (-8.4, -12.4), (-7, -16.4), (-1.6, -14), (0, -17.4), (3, -14), (7.6, -16), (8.4, -12), (2, -8)])], fill: 0x8CCB93),
                            Piece(paths: [soft([(-9.4, -5), (-5, -9.4), (0, -8.6), (5, -9.4), (9.4, -5), (7.8, 4), (3.4, 12.6), (0, 15.2), (-3.4, 12.6), (-7.8, 4)])], fill: 0xFFA868),
                            Piece(paths: [soft([(-6.6, 5), (-4, 5.8), (-2.6, 5.4)], closed: false), soft([(5, 8), (3, 8.8), (1.6, 8.4)], closed: false)], width: 1.05, inside: true)]
                       + face(0, -3.4, 0xEE7C92, wide: 3.4))
        case "bear":
            return toy(-6, [Piece(paths: [soft([(-10, -8), (10, -8), (13.6, 0), (12.4, 9.4), (6, 14), (-6, 14), (-12.4, 9.4), (-13.6, 0)])], fill: 0xE9A85B),
                            Piece(paths: [soft([(-10.6, -7), (10.6, -7), (12.6, -1.6), (8.8, 0.2), (6.4, -2.6), (3.2, 0.8), (0.4, -2.8), (-4, -2.2), (-7.4, 1.8), (-12, -1.4)])],
                                  fill: 0xFFD968, width: 0, inside: true),
                            Piece(paths: [box(-10.6, -13.4, 21.2, 6.4, 3)], fill: 0xFFE9BF)] + face(0, 5, 0xF08D6A))
        case "duck":
            let petals = (0..<5).map { i -> Path in
                let turn = Double(i) * 72 - 90
                return oval(9 * cos(turn * .pi / 180), 9 * sin(turn * .pi / 180), 6.7, 6.7)
            }
            return toy(14, [Piece(paths: petals, fill: 0xFFFDF4), Piece(paths: [oval(0, 0, 8, 7.8)], fill: 0xFFD257, width: 1.2)] + face(0, -1, 0xF29745, wide: 3))
        case "jellyfish":
            return toy(-6, [Piece(paths: [soft([(-5.6, 8), (5.6, 8), (8.6, 13.6), (0, 14.6), (-8.6, 13.6)])], fill: 0xB79BE6),
                            Piece(paths: [soft([(-4, 10.6), (-11.4, 5), (-15.6, -2.6), (-12, -7.4), (-9.6, -11.8), (-4.6, -12), (0, -14.8), (4.6, -12), (9.6, -11.8), (12, -7.4), (15.6, -2.6), (11.4, 5), (4, 10.6)])], fill: 0xE2CDF8),
                            Piece(paths: [soft([(-8.8, -10.6), (-7, -6), (-6.8, -4.6)], closed: false), sharp([(0, -13.4), (0, -5.4)], closed: false),
                                          soft([(8.8, -10.6), (7, -6), (6.8, -4.6)], closed: false)], ink: 0x9673CE, width: 1.2, inside: true)] + face(0, 0.6, 0xEE86B0))
        case "mouse":
            return toy(-7, [Piece(paths: [soft([(-14.6, -0.6), (-6, -7.6), (6, -12.6), (12, -11.4), (14.6, -3), (14.4, 9.4), (10, 11.8), (-10, 11.8), (-14.6, 9)])], fill: 0xFFD968),
                            Piece(paths: [soft([(-14, 0.2), (0, 0.6), (14, 0)], closed: false)], width: 1.1, inside: true),
                            Piece(paths: [oval(6.6, -5.8, 2.8, 2.4), oval(-3.4, -4, 1.7, 1.4), oval(11.4, 9, 1.8, 1.7)], fill: 0xEFAF45, width: 0.8, inside: true)]
                       + face(-1, 4.4, 0xD58391))
        case "lamb":
            return toy(8, [Piece(paths: [soft([(-3, -12), (-2.4, -16.6), (0, -17.6), (2.4, -16.6), (3, -12)])], fill: 0xE7B187),
                           Piece(paths: [box(-7.4, -12.6, 14.8, 5.4, 2.4)], fill: 0xCB8B63),
                           Piece(paths: [soft([(-7, -6.4), (7, -6.4), (10.2, -1), (10.2, 11), (6.6, 14.8), (-6.6, 14.8), (-10.2, 11), (-10.2, -1)])], fill: 0xFFFDF6),
                           Piece(paths: [soft([(-9.8, 6.6), (-4, 8), (3, 6.4), (9.8, 7.4), (9.4, 11), (6.4, 14.2), (-6.4, 14.2), (-9.4, 11)])], fill: 0xF6DDC2, width: 0, inside: true)]
                       + face(0, 0.2, 0xEBA58C, wide: 3.6))
        default:
            return toy(15, [Piece(paths: [soft([(2, 10.2), (8.3, 13.8), (13.8, 11.4), (17, 12.1)], closed: false)]),
                            Piece(paths: [oval(0, 0, 13.6, 13.4)], fill: 0xF4A48D),
                            Piece(paths: [soft([(-12.8, -0.7), (-6.5, -5.2), (3.3, -12.5)], closed: false), soft([(-10.4, -7), (-7, -10), (-3.9, -12.3)], closed: false),
                                          soft([(-2.9, -7.5), (4, -5.9), (12.9, 0.4)], closed: false), soft([(1.4,-11.0),(6.4,-9.2),(11.4,-5.6)], closed: false)], ink: 0xB65D4B, width: 1.15, inside: true)] + face(-1, 3.4, 0xE0705C))
        }
    }

    // MARK: Crayon pets

    private static func crayon(_ pet: String) -> Self {
        func toy(_ ink: UInt32, _ sway: Double = -6, _ pieces: [Piece]) -> Self {
            Self(ink: ink, width: 1.05, finish: .crayon, sway: sway, pieces: pieces)
        }
        switch pet {
        case "cat":
            // Loose end facing the kitten. The mint from the headphones repeats in the wool.
            let tail = soft([(-3, 8), (0.5, 11.8), (7.3, 12), (12, 9.4), (16, 10.3)], closed: false)
            let strands = [
                soft([(-14.2, -5), (-9, -2.5), (-0.5, 4.4), (2.6, 10.6)], closed: false),
                soft([(-11.8, -9.8), (-5.5, -6.8), (1.3, -0.9), (6.7, 7.9)], closed: false),
                soft([(-7.8,-13.1), (-1.9,-10.2), (5,-4.5), (9.7,2.1)], closed: false),
                soft([(-14.7, 1.4), (-9.3, 4.7), (-3.5, 10.6)], closed: false),
                soft([(1.5, -14.1), (0.9, -12.5),(-0.5,-9.5)], closed: false),
                soft([(6.2, -11.3),(5.2,-9),(3.5,-6.3)], closed: false),
                soft([(9.2, -6.7),(8.9,-5.7),(7.2,-2.5)], closed: false)]
            return toy(0x684939, 9, [
                Piece(paths: [tail], width: 3.5),
                Piece(paths: [tail], ink: 0x8CC3AF, width: 1.6, inside: true),
                Piece(paths: [oval(-2.3, -1.6, 13.45, 13.3)], fill: 0xAFE0CB, shade: 0x529780),
                Piece(paths: strands, ink: 0x4F877A, width: 1.35, inside: true),
                Piece(paths: [soft([(-11.2,-7.5),(-6.5,-5.0),(-3,-2)],closed:false),
                              soft([(-8.0,-11.0),(-4.6,-9.5),(-0.8,-6.9)],closed:false)],
                      ink: 0xEFF8D9, width: 1.45, inside:true)])
        case "shiba":
            return toy(0x6B4A35, 7, [
                Piece(paths: [soft([(0, -14), (4.6, -11.6), (13.8, 6.4), (12, 12.4), (0, 13.6), (-12, 12.4), (-13.8, 6.4), (-4.6, -11.6)])], fill: 0xFFF6E3, shade: 0xDDB98A),
                Piece(paths: [soft([(-6.4, 3.4), (6.4, 3.4), (7, 13.2), (0, 13.8), (-7, 13.2)])], fill: 0x5E6B52, shade: 0x36432F),
                Piece(paths: [oval(0, -3.8, 2.5, 2.3)], fill: 0xE8846B, shade: 0xB9513D, width: 0, inside: true)])
        case "penguin":
            return toy(0x46506D, 6, [
                Piece(paths: [oval(0, -12.6, 4.6, 4.4)], fill: 0xFBF5E9, shade: 0xB7BFD2),
                Piece(paths: [soft([(-13, 6.6), (-12, -3), (-6.6, -9.4), (0, -10.6), (6.6, -9.4), (12, -3), (13, 6.6)])], fill: 0x8FA3CC, shade: 0x55689A),
                Piece(paths: [soft([(-11.8, -1.6), (0, -4), (11.8, -1.6), (12.2, 2), (0, -0.2), (-12.2, 2)])], fill: 0xF6D489, shade: 0xD19A44, width: 0, inside: true),
                Piece(paths: [box(-14.6, 5.4, 29.2, 8, 3.6)], fill: 0xFBF5E9, shade: 0xB7BFD2),
                Piece(paths: [-9, -4.5, 0, 4.5, 9].map { x in sharp([(x, 7.2), (x, 11.6)], closed: false) }, ink: 0x8E9BBB, width: 1, inside: true)])
        case "hamster":
            return toy(0x5D473E, 12, [
                Piece(paths: [soft([(0, -16), (5, -9), (10, 0.6), (9.4, 9), (4.6, 14), (0, 15), (-4.6, 14), (-9.4, 9), (-10, 0.6), (-5, -9)])], fill: 0xFBF0DC, shade: 0xCDB08C),
                Piece(paths: [soft([(0, -14.6), (1.9, -4), (1.9, 6), (0, 13.8), (-1.9, 6), (-1.9, -4)]),
                              soft([(-3.6, -9.6), (-4.4, 0), (-5, 11.4), (-7.6, 5), (-7.4, -1.4)]),
                              soft([(3.6, -9.6), (4.4, 0), (5, 11.4), (7.6, 5), (7.4, -1.4)])], fill: 0x7A5E52, shade: 0x46332C, width: 0, inside: true)])
        case "duck":
            return toy(0x7A5630, -7, [
                Piece(paths: [soft([(-9, -11), (4.4, -11), (4.8, 0), (7, 3.4), (13, 5.4), (14.8, 10), (13.6, 12.6), (-8.6, 12.6), (-9.6, 4)])], fill: 0xFFDF72, shade: 0xD99E35),
                Piece(paths: [box(-10.6, -14, 16.6, 5.6, 2.4)], fill: 0xFFF3CB, shade: 0xD9B25F),
                Piece(paths: [box(-10.4, 11, 25.4, 3.6, 1.6)], fill: 0xD8873F, shade: 0x9C5925),
                Piece(paths: [oval(-2, -1.6, 2, 1.8)], fill: 0xF0A24E, shade: 0xD8873F, width: 0, inside: true)])
        case "seal":
            return toy(0x3E5D74, 5, [
                Piece(paths: [soft([(-7.6, 3), (-3.4, -7), (0, -14.4), (3.4, -7), (7.6, 3)])], fill: 0xFBF6EA, shade: 0xA9C4D0),
                Piece(paths: [soft([(-16, -1), (-9, 3), (0, 1.2), (9, 3), (16, -1), (13, 7), (8.6, 12.4), (-8.6, 12.4), (-13, 7)])], fill: 0x9CCBDD, shade: 0x5289AD),
                Piece(paths: [soft([(0, -13), (0, -4), (0, 0.8)], closed: false), soft([(-13.4, 2), (-4, 7), (0, 1.8), (4, 7), (13.4, 2)], closed: false)], ink: 0x5F8AA2, width: 0.95, inside: true)])
        case "redpanda":
            return toy(0x6E3B2B, -8, [
                Piece(paths: [soft([(0.4, -7), (0, -11.6), (2, -15.4)], closed: false)], width: 2),
                Piece(paths: [soft([(2, -11.4), (5.4, -15.6), (11.4, -15), (8.6, -10.8)])], fill: 0x9FB36D, shade: 0x64793B),
                Piece(paths: [soft([(0, -7.6), (6, -9.8), (12.6, -6), (13.6, 1.6), (10, 9.8), (4.4, 13.8), (0, 12.4), (-4.4, 13.8), (-10, 9.8), (-13.6, 1.6), (-12.6, -6), (-6, -9.8)])], fill: 0xEE8A62, shade: 0xB34A2D),
                Piece(paths: [soft([(-9.6, 0.6), (-9, -4), (-6, -6.2), (-7, -2)])], fill: 0xFFD9BE, width: 0, inside: true)])
        case "hedgehog":
            return toy(0x5C4032, 9, [
                Piece(paths: [soft([(0, -10), (0.6, -13), (3, -15.4)], closed: false)], width: 2.4),
                Piece(paths: [soft([(-10, -1), (10, -1), (9.4, 6), (4, 12), (0, 15.4), (-4, 12), (-9.4, 6)])], fill: 0xE2B27E, shade: 0xA8703F),
                Piece(paths: [soft([(-13.4, 0), (-11.8, -6.4), (-5.6, -10.6), (0, -11.4), (5.6, -10.6), (11.8, -6.4), (13.4, 0), (7, 2), (0, 2.6), (-7, 2)])], fill: 0xA87A60, shade: 0x6A4433),
                Piece(paths: [soft([(-9.6, -7), (-3, -3), (1, 1.6)], closed: false), soft([(-3, -10), (4, -4.4), (8.4, 0.6)], closed: false),
                              soft([(9.6, -7), (3, -3), (-1, 1.6)], closed: false), soft([(3, -10), (-4, -4.4), (-8.4, 0.6)], closed: false)], ink: 0x6A4433, width: 0.9, inside: true)])
        case "capybara":
            return toy(0x6B4A35, -5, [
                Piece(paths: [soft([(1.6, -13), (4.6, -16.8), (9.4, -16), (6.6, -12.6)])], fill: 0x9FB36D, shade: 0x64793B),
                Piece(paths: [oval(0, -5, 9.6, 8.6)], fill: 0xFFB04F, shade: 0xD9772A),
                Piece(paths: [soft([(-14.4, -1.4), (14.4, -1.4), (13, 6), (11.4, 13.4), (-11.4, 13.4), (-13, 6)])], fill: 0xE4BE8F, shade: 0xA97A4C),
                Piece(paths: [soft([(-13.2, 4.6), (0, 6), (13.2, 4.6), (12.6, 8.4), (0, 9.8), (-12.6, 8.4)])], fill: 0xB5835A, shade: 0x7F5534, width: 0, inside: true),
                Piece(paths: [sharp([(-6, -0.4), (-5.4, 12.8)], closed: false), sharp([(6, -0.4), (5.4, 12.8)], closed: false)], ink: 0x9A6E48, width: 0.9, inside: true)])
        default:
            return toy(0x6B4A45, 12, [
                Piece(paths: [soft([(-1, -9), (-9.4, -15), (-10.4, -7.6), (-2, -7)]), soft([(1, -9), (9.4, -15), (10.4, -7.6), (2, -7)])], fill: 0xF2A09A, shade: 0xC4605A),
                Piece(paths: [oval(0, 2.6, 11.8, 11.4)], fill: 0xBFE0D0, shade: 0x6FA593),
                Piece(paths: [soft([(-11.4, 1.6), (0, 4.2), (11.4, 1.6), (11.2, 4.8), (0, 7.4), (-11.2, 4.8)])], fill: 0xFFF4DC, shade: 0xD9BE93, width: 0, inside: true),
                Piece(paths: [oval(0, 9.2, 2.1, 1.9)], fill: 0x6B4A45, width: 0, inside: true),
                Piece(paths: [oval(0, -8.8, 3, 2.7)], fill: 0xF2A09A, shade: 0xC4605A)])
        }
    }

    // MARK: Themes with one object

    /// A little golden flan. The caramel pools on top and runs over one side.
    private static let pudding = Self(ink: 0x663819, width: 1.05, sway: -5, pieces: [
        Piece(paths: [oval(0, 10.4, 17, 4.9)], fill: 0xE1B881),
        Piece(paths: [oval(0, 9.3, 16.9, 4.3)], fill: 0xFFF7DE, width: 0, inside: true),
        Piece(paths: [oval(0, 9.1, 14.9, 3.2)], fill: 0x94512B, width: 0, inside: true),
        Piece(paths: [soft([(-10.4, -9.2), (0, -12), (10.4, -9.2), (12, -1.6), (13.4, 6.7),
                            (11.3, 9.4), (5.6, 10.9), (-3.9, 11.1), (-10.7, 9.8), (-13.2, 7.1), (-12, -1.6)])],
              fill: 0xE69A1B),
        Piece(paths: [soft([(-10.1, -9), (0, -11.4), (10, -8.8), (11.3, -2.3), (12.1, 4.6),
                            (10.1, 7), (4.3, 8.5), (-3.4, 8.9), (-10, 7.8), (-12.6, 5.5), (-11.5, -1.6)])],
              fill: 0xFFD341, width: 0, inside: true),
        Piece(paths: [soft([(-9.5, -3.4), (-10.1, 0.2), (-10.5, 4.3), (-8.1, 6.2), (-6.4, 5.4), (-6.9, -3.8)])],
              fill: 0xFFE478, width: 0, inside: true),
        Piece(paths: [soft([(-9, 1.4), (-9.3, 3.7)], closed: false)], ink: 0xFFF7C7, width: 1.5, inside: true),
        Piece(paths: [soft([(-10.5, -9.6), (-8, -11.9), (-2, -13), (5, -12.7), (9.5, -11.1), (10.5, -9.3),
                            (11.1, -5.3), (9.4, -4.3), (8, -1.1), (7, 1.9), (4.9, 1.9), (3.9, -0.4),
                            (3.4, -3.6), (1.4, -4.8), (-1.8, -4.2), (-4, -1.9), (-5.8, -2.1), (-6.8, -4.8),
                            (-8.6, -6.1), (-10.8, -5.7)])],
              fill: 0x632F1C, ink: 0x4D281B, width: 0.8),
        Piece(paths: [oval(0, -9.7, 9.9, 2.9)], fill: 0x884828, width: 0, inside: true),
        Piece(paths: [soft([(-7.1, -9.6), (-4.9, -10.4), (-2.5, -10.6)], closed: false)],
              ink: 0xD8935F, width: 1.25, inside: true),
        Piece(paths: [oval(0, -10.7, 0.75, 0.55)], fill: 0xE4AF7B, width: 0, inside: true)
    ])

    /// A cloud-headed jade on a cord, with a bead and a tassel.
    private static let pendant = Self(ink: 0x55604A, width: 0.95, finish: .glazed, sway: 9, pieces: [
        Piece(paths: [soft([(-3.6, 9), (3.6, 9), (4.4, 15.4), (0, 16.4), (-4.4, 15.4)])], fill: 0xE8B27C, shade: 0xBD7B45),
        Piece(paths: [sharp([(-1.4, 11.4), (-1.8, 15)], closed: false), sharp([(1.4, 11.4), (1.8, 15)], closed: false)], ink: 0xB97F4B, width: 0.8, inside: true),
        Piece(paths: [oval(0, -13.6, 3.3, 2.9)], fill: 0xE8B27C, shade: 0xBD7B45),
        Piece(paths: [oval(-8, -0.4, 6.9, 6.6), oval(8, -0.4, 6.9, 6.6), oval(0, -5.2, 7.4, 6.8), soft([(-9.6, 3.6), (0, -6), (9.6, 3.6), (4, 8.6), (0, 10.4), (-4, 8.6)])], fill: 0xBBDDBC, shade: 0x74A986),
        Piece(paths: [soft([(-4.6, 0.6), (-8.4, 3.2), (-11.2, 0), (-8.4, -3.6), (-3.6, -4.6), (0, -8.6), (3.6, -4.6), (8.4, -3.6), (11.2, 0), (8.4, 3.2), (4.6, 0.6)], closed: false)],
              ink: 0x6E9C7C, width: 1.15, inside: true),
        Piece(paths: [oval(0, 2, 2.7, 2.6)], fill: 0xF2D488, shade: 0xC29A45, width: 0.8, inside: true)
    ])

    /// A game cartridge with cut corners, lit in the three neon colours.
    private static let cartridge = Self(ink: 0x15111F, width: 1.4, sway: -6, pieces: [
        Piece(paths: [sharp([(-9.4, 9), (9.4, 9), (9.4, 14.4), (-9.4, 14.4)])], fill: 0xF6EE48),
        Piece(paths: [-5.6, -1.9, 1.9, 5.6].map { x in sharp([(x, 10.6), (x, 14.4)], closed: false) }, width: 1.5, inside: true),
        Piece(paths: [sharp([(-13.4, -10), (-9, -14.6), (8, -14.6), (8, -11.4), (13.4, -11.4), (13.4, 7), (10, 10.4), (-13.4, 10.4)])], fill: 0x3C3553),
        Piece(paths: [sharp([(-10, -8), (-7.4, -10.6), (10, -7.8), (10, 2.6), (-10, 2.6)])], fill: 0x63E9EE, width: 0.9, inside: true),
        Piece(paths: [sharp([(2.6, -8.4), (-4.4, -2), (-0.8, -2), (-3, 2), (4.8, -4.2), (1, -4.2)])], fill: 0xFF4F9A, width: 0.8, inside: true),
        Piece(paths: [sharp([(-10, 6.4), (-2, 6.4)], closed: false)], ink: 0xFF7DB4, width: 1.8, inside: true),
        Piece(paths: [sharp([(4.6, 6.4), (5, 6.4)], closed: false), sharp([(9, 6.4), (9.4, 6.4)], closed: false)], ink: 0xF6EE48, width: 2.2, inside: true)
    ])

    /// A sewn cloth booklet with a blank title slip, for pictures the user has added.
    private static let booklet = Self(ink: 0x393B39, width: 1, sway: -5, pieces: [
        Piece(paths: [soft([(-6, 10), (-1.6, 10), (-1.6, 17), (-3.8, 15.2), (-6, 17)])], fill: 0xAC5140, width: 0.7),
        Piece(paths: [box(-11.4, -13.4, 23.4, 27.4, 1.6)], fill: 0xF5EBD7),
        Piece(paths: [box(-12.4, -15.4, 24, 27.6, 1.6)], fill: 0x5F7C83),
        Piece(paths: [box(-9.4, -12.8, 6.2, 14.4, 0.4)], fill: 0xF5EBD7, width: 0.5, inside: true),
        Piece(paths: [box(-8.6, 5, 4.6, 4.6, 0.6)], fill: 0xAC5140, width: 0, inside: true),
        Piece(paths: [sharp([(7.4, -14.8), (7.4, 11.6)], closed: false)] + [-11, -4.6, 1.8, 8.2].map { y in sharp([(7.4, y), (11, y)], closed: false) },
              ink: 0xF5EBD7, width: 1.05, inside: true)
    ])
}

/// A frosted flyleaf and two offset sheets. Text always sits on the unmoving sheet.
struct InkLeaf<Content: View>: View {
    let theme: PanelTheme
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)

    var body: some View {
        let colors = theme.stationery.colors
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background {
                if !opaque { shape.fill(.thinMaterial) }
                shape.fill(colors.card.opacity(opaque ? 1 : 0.79))
                    .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
                shape.strokeBorder(colors.ink.opacity(0.17), lineWidth: 0.7)
            }
            .background {
                shape.fill(colors.desk.opacity(opaque ? 1 : 0.85))
                    .overlay(shape.strokeBorder(colors.ink.opacity(0.2), lineWidth: 0.65))
                    .padding(.horizontal, 10).offset(y: 9)
                shape.fill(colors.paper.opacity(opaque ? 1 : 0.9))
                    .overlay(shape.strokeBorder(colors.ink.opacity(0.18), lineWidth: 0.65))
                    .padding(.horizontal, 5).offset(y: 4.5)
            }
            .padding(.horizontal, 4).padding(.top, 2).padding(.bottom, 12)
            .foregroundStyle(colors.ink)
            .environment(\.panelTheme, theme.stationery)
            .environment(\.colorScheme, .light)
            .environment(\.deskReading, true)
    }
}
