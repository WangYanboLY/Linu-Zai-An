import SwiftUI

/// Positions use points along the desk from the centre of the pet's face. Positive Y is up.
/// A single clock drives paws, ball and trailing wool. The two original hit targets never move.
struct ToyRun: Equatable {
    let distance: Double
    let turn: Double
    let kind: PetTrick.Kind
    enum Gait {
        case cat, fetch, bound, hop, hurry, waddle, flutter, slide, drift, amble, nose, sprout

        static func of(_ key: String) -> Gait? {
            let pair = key.split(separator: "/")
            guard pair.count == 2, ["pixel", "line", "pencil"].contains(pair[0]) else { return nil }
            switch pair[1] {
            case "cream", "tabby", "black", "calico", "cat": return .cat
            case "puppy": return .fetch
            case "dog", "shiba", "fox", "redpanda": return .bound
            case "bunny", "frog", "sheep", "lamb": return .hop
            case "hamster", "mouse", "hedgehog": return .hurry
            case "duck", "penguin": return .waddle
            case "chick": return .flutter
            case "seal": return .slide
            case "ghost", "jellyfish", "octopus", "unicorn": return .drift
            case "panda", "bear", "koala", "capybara": return .amble
            case "cow", "pig", "dino": return .nose
            case "mushroom": return .sprout
            default: return nil
            }
        }

        var strideLength: Double {
            switch self {
            case .hurry: return 31
            case .flutter, .waddle: return 42
            case .nose, .amble: return 54
            case .fetch, .bound: return 64
            case .slide, .drift: return 115
            default: return 78
            }
        }

        var travel: Double {
            switch self {
            case .fetch: return 172
            case .bound: return 136
            case .hop: return 124
            case .hurry, .slide: return 108
            case .waddle, .drift: return 92
            case .nose, .flutter: return 70
            case .amble: return 56
            case .sprout: return 38
            case .cat: return 156
            }
        }
    }

    let gait: Gait
    let drawn: Bool
    var roundToy: Bool { gait == .cat || gait == .fetch }

    var duration: Double {
        switch gait {
        case .cat: return kind == .tap ? 4.45 : (kind == .catchToy ? 5.15 : 4.85)
        case .fetch: return 4.2
        case .hurry, .flutter: return 3.15
        case .drift, .amble: return 4.75
        case .sprout: return 3.2
        default: return 3.95
        }
    }
    var sign: Double { turn > distance ? 1 : -1 }
    var crosses: Bool { distance * sign < 0 }

    static func plan(key: String, kind: PetTrick.Kind, pet: CGRect, card: CGRect, visible: CGRect,
                     obstacle: CGRect?) -> ToyRun? {
        guard let gait = Gait.of(key), PetTrick.toys.contains(kind) else { return nil }
        let drawn = !key.hasPrefix("pixel/")
        let origin = pet.minX + (drawn ? 58 : 52)
        let distance = card.midX - origin
        let side = distance < 0 ? -1.0 : 1.0
        var lo = visible.minX, hi = visible.maxX
        if let obstacle, obstacle.maxY > pet.minY && obstacle.minY < pet.maxY {
            if obstacle.maxX <= pet.minX { lo = max(lo,obstacle.maxX + 2) }
            if obstacle.minX >= pet.maxX { hi = min(hi,obstacle.minX - 2) }
        }
        func room(_ direction: Double) -> Double { direction > 0 ? hi - origin : origin - lo }
        // In a corner scoop the ball across the front paws and chase it inwards.
        let direction = room(side) >= abs(distance) + 106 ? side : -side
        let extent = room(direction) - 32
        let ideal = gait == .cat && kind != .volley ? (kind == .tap ? 114.0 : 172.0) : gait.travel
        let turn = direction * min(extent, direction == side ? abs(distance) + ideal : ideal + 8)
        guard extent >= 37, abs(turn-distance) >= min(62,ideal) else { return nil }
        return ToyRun(distance: distance, turn: turn, kind: kind, gait: gait, drawn: drawn)
    }

    struct Frame {
        var body = 0.0, lift = 0.0, crouch = 0.0, face = 0.0
        var tail = 0.0, stride = 0.0, running = 0.0, glance = 0.0, ears = 0.0
        var reach = 0.0, paw = 0.0, pawHeight = 0.0
        var ball = 0.0, bounce = 0.0, spin = 0.0, tension = 0.0
        var blink = false, grin = false
        var impact = 0.0, sway = 0.0
    }

    func sample(_ seconds: Double) -> Frame {
        let t = min(1,max(0,seconds/duration))
        func u(_ a:Double,_ b:Double) -> Double { min(1,max(0,(t-a)/(b-a))) }
        func s(_ a:Double,_ b:Double) -> Double { let f=u(a,b); return f*f*(3-2*f) }
        func arc(_ a:Double,_ b:Double) -> Double { let f=u(a,b); return 4*f*(1-f) }
        func coast(_ a:Double,_ b:Double) -> Double { let f=u(a,b); return f*(2-f) }
        let ahead = sign, toward = distance < 0 ? -1.0 : 1.0
        let load = s(0.045,0.13)-s(0.145,0.20)
        let ready = s(0.086,0.186)
        let run = s(0.245,0.495), home = s(0.714,0.923)
        let press = s(0.455,0.494)-s(0.541,0.594)
        let pounce = arc(0.371,0.495)
        let play = s(0.012,0.091)-s(0.91,0.993)
        let launch = (crosses || drawn) ? 38.0 : (roundToy ? 57.0 : 43.0)
        let strike = distance - toward * launch
        let catchPoint = turn - ahead * (drawn ? 37.0 : (roundToy ? 50.0 : 43.0))
        let hard = gait == .fetch || kind == .catchToy
        let h = hard ? 30.0 : (kind == .tap ? 3.0 : 10.0)
        var f=Frame()
        f.ball = distance + (turn-distance)*coast(0.187,0.49)
        // Stop under the pads, hook towards the chest, then bat back to the start.
        f.ball -= ahead*12*s(0.523,0.576)
        f.ball += (distance-turn+ahead*12)*coast(0.59,0.87)
        f.spin = (f.ball-distance)/15
        f.tension = min(1,abs(f.ball-distance)/37)
        f.bounce = h*(arc(0.187,0.306) + 0.35*arc(0.306,0.378) + 0.09*arc(0.378,0.414))
        f.bounce += (hard ? 21 : 6)*(arc(0.59,0.70)+0.25*arc(0.70,0.762))
        f.body = strike*ready - toward*5*load + (catchPoint-strike)*run
        f.body += ahead*(4*arc(0.49,0.55) - 11*s(0.55,0.625))
        f.body += (-catchPoint+ahead*11)*home - ahead*4*arc(0.91,0.965)
        f.crouch = load + 0.45*arc(0.213,0.264) + 0.56*arc(0.345,0.38)
        f.crouch += 1.2*press + 0.65*arc(0.885,0.946)
        let sprint = s(0.239,0.31)-s(0.454,0.51)
        let trot = s(0.69,0.754)-s(0.879,0.928)
        f.running = sprint+trot
        // Phase is based on distance travelled, so a shorter run takes fewer steps.
        f.stride = (abs(catchPoint-strike)*run/gait.strideLength + abs(catchPoint-ahead*11)*home/gait.strideLength)*2*Double.pi
        f.lift = 6*arc(0.133,0.204)+7*arc(0.258,0.351)+(hard ? 22 : 17)*pounce
        f.lift += 7*arc(0.59,0.666)+trot*abs(sin(f.stride))*7
        f.face = toward*(s(0.022,0.109)-s(0.18,0.26))
        f.face += ahead*(s(0.18,0.26)-s(0.528,0.656)) - ahead*(s(0.596,0.71)-s(0.835,0.917))
        f.glance = min(1,max(-1,(f.ball-f.body)/40))*play
        f.ears = arc(0.025,0.075)+load+0.67*pounce+press+0.8*arc(0.926,0.97)
        f.tail = (0.68*sin(12*Double.pi*t)+0.32*sin(23*Double.pi*t))*play
        f.blink = (0.492...0.525).contains(t)
        f.grin = (0.919...0.987).contains(t)
        let swat=s(0.113,0.186)-s(0.201,0.25)
        let pin=s(0.39,0.487)-s(0.598,0.65)
        f.reach = swat+pin
        f.paw = swat > 0 ? distance-toward*(12-14*s(0.183,0.211)) :
            turn-ahead*12*s(0.523,0.576)+ahead*(5-26*s(0.57,0.613))
        f.pawHeight = swat > 0 ? 19+12*arc(0.115,0.188) : 26+15*arc(0.397,0.49)-11*s(0.563,0.596)
        f.impact = arc(0.188,0.231) + arc(0.49,0.54) + arc(0.59,0.628)
        // The stride follows distance, not time. Preserve contact on the launch,
        // catch and return beats while giving each kind of animal its own gait.
        let beat = sin(f.stride)
        let steps = f.running * abs(beat)
        let beat2 = steps * steps
        let settle = arc(0.59,0.666)
        let warmup = arc(0.133,0.204)
        let inFlight = arc(0.255,0.494) + arc(0.706,0.914)
        switch gait {
        case .cat:
            break
        case .fetch, .bound:
            let spring: Double = gait == .fetch ? 20 : 15
            f.lift = 4*warmup + 8*steps + spring*pounce + 6*settle
            f.ears = min(1, f.lift/14 + 0.35*steps)
            f.tail = play * sin(t * 24 * .pi)
            f.crouch += 0.48 * (f.running - steps)
            f.grin = f.grin || (0.311...0.406).contains(t)
        case .hop, .sprout:
            let leap: Double = gait == .hop ? 19 : 10
            f.lift = leap * (arc(0.259,0.35) + arc(0.372,0.492) + arc(0.715,0.807) + arc(0.819,0.918))
            f.crouch += arc(0.344,0.376) + arc(0.802,0.827)
            f.ears = sin(12 * .pi * t) * min(1,f.lift / 7)
            f.grin = f.grin || f.lift > 15
        case .hurry:
            f.lift = 4*steps + 8*pounce + 3*settle
            f.crouch += 0.75*arc(0.04,0.105)
        case .waddle:
            f.lift = 5*beat2 + 9*pounce
            f.sway = f.running * beat
        case .flutter:
            f.lift = 6*steps + 13*pounce
            f.crouch += arc(0.51,0.553) + arc(0.577,0.617)
        case .slide:
            f.lift = 9*warmup + 4*settle
            f.crouch += 0.7*inFlight
            f.sway = inFlight * beat
        case .drift:
            f.lift = 16*inFlight + 5*warmup + 7*settle
            f.sway = play * sin(6 * .pi * t)
        case .amble, .nose:
            f.lift = (gait == .amble ? 4 : 6)*steps
            f.crouch += arc(0.168,0.215) + arc(0.555,0.615)
            f.sway = f.running * beat
        }
        if !roundToy {
            // A sprig, fish or bottle should not spin like a wheel.
            let hop: Double
            switch gait {
            case .drift: hop = 27
            case .bound, .hop, .hurry: hop = 19
            case .waddle: hop = 12
            case .nose, .amble, .slide: hop = 3
            default: hop = 8
            }
            f.bounce = hop * (arc(0.187,0.368) + 0.23*arc(0.368,0.49))
            f.bounce += hop * (0.76*arc(0.59,0.763) + 0.22*arc(0.763,0.87))
            f.spin = 0.23 * ahead * (arc(0.187,0.49) - arc(0.59,0.87))
        }
        // When the ball rolls back under the nose, hop over it instead of
        // letting the count sweep across the eyes. No extra travel at rest.
        if roundToy {
            let close = max(0,1-pow((f.ball-f.body)/48,2))
            let passing = s(0.59,0.623) - s(0.882,0.913)
            let outward = crosses ? s(0.187,0.21) - s(0.355,0.4) : 0
            let lift = (passing + outward) * close
            f.lift = max(f.lift, lift * (27 + 0.6*f.bounce))
            f.bounce *= 1 - 0.58*lift
        }
        return f
    }

    /// The 44 x 48 desk object is centred 21.5 pt above the play baseline.
    func toyOrigin(_ f:Frame) -> CGPoint {
        let x = f.ball, y = -21.5 - f.bounce
        return drawn ? CGPoint(x:x,y:y) : CGPoint(x:x.rounded(),y:(y+0.5).rounded() - 0.5)
    }

    func badgeOrigin(_ f:Frame, count:Int) -> CGPoint {
        let origin = toyOrigin(f)
        let travel = min(1, max(f.reach, f.tension))
        let amount = max(0, 13 - Double(max(0, String(count).count - 1)) * 3)
        let clearPaw = min(1,max(0, (f.body - f.ball) / 32))
        let dx = -(amount + 7) * travel * clearPaw
        let dy = -(roundToy ? 4.0 : 5.0) * travel
        return CGPoint(x:origin.x + dx.rounded(), y:origin.y + dy.rounded())
    }
}

struct ChaseScene: View {
    let plan: ToyRun
    let theme: PanelTheme
    let pet: Pet
    let ground: CGPoint
    let time: Double
    let count: Int

    var body: some View {
        let f = plan.sample(time)
        let origin = plan.toyOrigin(f)
        let toy = CGPoint(x:ground.x + origin.x, y:ground.y + origin.y)
        ZStack(alignment:.topLeading) {
            Color.clear
            if case .pixel(let skin) = pet.art {
                let sprite = RunningSprite(skin:skin, pose:f, gait:plan.gait)
                Canvas { pen, _ in
                    pen.translateBy(x:ground.x, y:ground.y)
                    sprite.draw(&pen, foreground:false)
                    if plan.roundToy {
                        RollingToy.draw(&pen,look:.of(theme),id:pet.id,pose:f,origin:origin)
                        sprite.draw(&pen, foreground:true)
                    }
                }
                if !plan.roundToy {
                    DeskToken(theme:theme,count:nil,hovering:false,pinned:false,airborne:true)
                        .position(toy)
                }
            } else {
                // Use the artist's existing rest, blink and leap pictures, never a
                // synthetic limb pasted over their pen strokes or pencil grain.
                let lifted = f.grin || (f.lift > 5 && f.reach < 0.04)
                let tilt = f.face * (f.crouch * 4 + 2) + 5 * f.sway + 2 * f.running * sin(f.stride)
                PetFigure(pet:pet,scale:1.14,pose:PetPose(bent:f.crouch > 0.35, eyesClosed:f.blink, happy:lifted))
                    .stickerEdge()
                    .rotationEffect(.degrees(tilt),anchor:.bottom)
                    .position(x:ground.x+f.body,y:ground.y-53-f.lift+3*f.crouch)
                DeskToken(theme:theme,count:nil,hovering:false,pinned:false,airborne:true)
                    .rotationEffect(.radians(f.spin))
                    .position(toy)
            }
            // The badge follows the same centre, including bounce, but never spins.
            // Bring it clear of the pouncing paw on the toy's outside edge.
            let label = plan.badgeOrigin(f, count:count)
            DeskToken(theme:theme,count:count,hovering:false,pinned:false,badgeOnly:true)
                .position(x:ground.x+label.x, y:ground.y+label.y)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The tail and the legs are articulated on the same 3.5 pt grid as the standing sprite.
/// Reuse the original face, markings and eye drawings instead of scaling the entire image.
private struct RunningSprite {
    let skin: PetSkin
    let pose: ToyRun.Frame
    let gait: ToyRun.Gait
    let ink = PetSkin.ink
    var fur: Color { skin.cells[18*32+12] ?? .white }
    var pawColor: Color { skin.cells[20*32+6] ?? fur }

    struct Grid {
        var pixels = [Int:Color]()
        mutating func put(_ x:Int,_ y:Int,_ color:Color) { pixels[y*128 + x+64] = color }
        func paint(_ ctx:inout GraphicsContext, rim:Bool) {
            var paths = [Color:Path](), edge = Path()
            for (key,color) in pixels {
                let y = (key+64*128)/128-64
                let x = key-y*128-64
                let rect = CGRect(x:Double(x)*3.5,y:Double(y)*3.5,width:3.5,height:3.5)
                edge.addRect(rect.insetBy(dx:-1,dy:-1))
                paths[color,default:Path()].addRect(rect)
            }
            let style = FillStyle(antialiased:false)
            if rim { ctx.fill(edge, with:.color(PixelPet.edgeColor),style:style) }
            for (color,path) in paths { ctx.fill(path,with:.color(color),style:style) }
        }
    }

    func draw(_ pen:inout GraphicsContext, foreground:Bool) {
        if gait == .fetch || gait == .cat {
            drawBallPlayer(&pen, foreground:foreground)
        } else if !foreground {
            drawCompanion(&pen)
        }
    }

    /// The puppy and cats have matching short paws. Keep the front view for
    /// the whole stride, including the two existing paws, ears and tail.
    private func drawBallPlayer(_ pen:inout GraphicsContext, foreground:Bool) {
        let dog = gait == .fetch
        let f = pose
        let reach = f.reach
        let batting = reach > 0.07
        let side = f.paw < f.body ? -1 : 1
        let step = sin(f.stride) * f.running
        let tuck = Int((min(1, f.crouch) * 2).rounded())
        let look = f.blink || f.grin ? 0 : Int(f.glance.rounded())
        let eye = dog ? 10 : (skin.id == "black" ? 7 : 8)
        let width = skin.id == "black" ? 3 : 2
        var g = Grid()
        var layer = pen
        let x = (f.body / 3.5).rounded(), y = (f.lift / 3.5).rounded()
        layer.translateBy(x:x*3.5, y:-y*3.5)
        if foreground {
            guard batting else { return }
            // The lifted paw passes in front of the wool. No extra arm or joint.
            let target = min(13.5, max(8, abs(f.paw / 3.5 - x)))
            let high = min(dog ? 6 : 7, max(3, f.pawHeight / 3.5 - y))
            let cx = side * Int((7 + reach * (target - 7)).rounded())
            let cy = -Int((2 + reach * (high - 2) + 4 * reach * (1 - reach)).rounded())
            for r in 0..<4 {
                for c in 0..<6 {
                    if (r == 0 || r == 3) && (c == 0 || c == 5) { continue }
                    let pad = (1...2).contains(r) && (2...3).contains(c)
                    g.put(cx + c - 3, cy + r - 2, pad ? pawColor : ink)
                }
            }
            g.paint(&layer, rim:false)
            return
        }

        // Fold whole scan lines at the brow and chin. Markings never turn or stretch.
        let chin = dog ? 17 : 15
        func level(_ row:Int) -> Int {
            row - 23 + (row < 8 && tuck > 0 ? 1 : 0) + (row < chin && tuck == 2 ? 1 : 0)
        }
        let facial = f.blink ? skin.asleep : (f.grin ? skin.smiling : skin.awake)
        let ear = f.ears > 0.55
        let tailRow = skin.id == "tabby" ? 8 : (skin.id == "black" ? 11 : 15)
        let flick = Int((1.45 * f.tail).rounded())
        for block in facial {
            let r = block.row
            if (r == 8 && tuck > 0) || (r == chin && tuck == 2) { continue }
            for c in block.columns {
                var px = c - 14, py = level(r)
                var color = block.color
                if r >= 19 {
                    let foot = c < 14 ? -1 : 1
                    let raised = batting && side == foot
                    let skip = Int((max(0, step * Double(foot)) * 2).rounded())
                    let dx = Int((1.6 * step).rounded()) * foot
                    if r >= 21 {
                        if raised || r + skip >= 23 { continue }
                        px += dx
                    } else if c < 10 || c >= 18 {
                        // Keep the underside closed as each paw lifts in turn.
                        color = ink
                        if !raised && abs(2 * (px - 7 * foot - dx) + 1) == 1 { color = pawColor }
                    }
                } else if dog && c >= 28 && r >= 11 {
                    // The little white-tipped tail wags from the root.
                    if r <= 15 { px += flick }
                } else if dog && (7...14).contains(r) && (c < 6 || (22...27).contains(c)) {
                    // The outer edge of each floppy ear lifts first on the jump.
                    let outer = 6 - min(c, 27 - c)
                    py -= Int((Double(outer) * f.ears / 3).rounded())
                } else if !dog && c >= 28 && r < tailRow {
                    px += flick
                } else if r < 2 && ear && (c < 14) == (f.glance <= 0) {
                    if r == 1 { continue }
                    py += 1
                } else if look != 0 && (9...12).contains(r) {
                    let start = c < 14 ? eye : 28 - eye - width
                    if (start..<(start + width)).contains(c) {
                        let adjacent = c < 14 ? start - 1 : start + width
                        color = skin.cells[r * 32 + adjacent] ?? fur
                    }
                }
                g.put(px, py, color)
            }
        }
        if look != 0 {
            for start in [eye, 28 - eye - width] {
                for r in 9...12 {
                    for c in start..<(start + width) {
                        if let color = skin.cells[r * 32 + c] {
                            g.put(c - 14 + look, level(r), color)
                        }
                    }
                }
            }
        }
        g.paint(&layer, rim:true)
    }

    /// All other play poses are cut from that animal's own 32 × 23 drawing.
    /// Only move the pixels belonging to a particular ear, foot, wing or tail.
    private func drawCompanion(_ pen:inout GraphicsContext) {
        let f = pose
        let blocks = f.blink ? skin.asleep : (f.grin ? skin.smiling : skin.awake)
        let bend = f.crouch > 0.45
        let stride = f.running * sin(f.stride)
        let flick = Int(f.tail.rounded())
        let flap = Int((2*f.ears).rounded())
        let sway = Int(f.sway.rounded())
        var g = Grid()
        for block in blocks {
            let r = block.row
            if bend && r == skin.bend { continue }
            for c in block.columns {
                var x = c - 14, y = r - 23 + (bend && r < skin.bend ? 1 : 0)
                let side = c < 14 ? -1 : 1
                // Keep accessories attached to their owners: bamboo and ribbons
                // are part of the source drawing, not another stepping foot.
                let walking = gait != .drift && gait != .sprout && gait != .hop
                if r >= 21 && walking && c < 26 {
                    if skin.id != "bear" || c < 12 || c > 16 {
                        let lead = stride * Double(side)
                        if lead > 0.52 && r == 22 { continue }
                        x += Int(lead.rounded())
                    }
                }
                switch skin.id {
                case "bunny":
                    if r < 6 { x -= Int((Double(flap) * Double(6-r) / 6).rounded()) }
                case "fox", "shiba":
                    if r <= 6 && c >= 25 { x += flick }
                case "chick", "penguin":
                    if (12...16).contains(r) && (c < 4 || c >= 24) {
                        y -= Int((abs(stride) * Double(max(0,abs(2*c-27)-19)) / 4).rounded())
                    }
                    if skin.id == "chick", r < 4 { x += flick }
                case "octopus":
                    if r >= 20 {
                        let lobe = (c / 7) % 2 == 0 ? 1 : -1
                        x += lobe * sway
                        if lobe * flick > 0 && r == 22 { continue }
                    }
                case "ghost":
                    if r >= 17 { x += sway }
                case "capybara":
                    if r < 8 && (10...17).contains(c) { x += sway }
                case "dino", "unicorn":
                    if c >= 28 && r < 10 { x += flick }
                case "koala", "pig", "cow", "bear", "hamster":
                    if r < 5 { x += flick }
                case "panda":
                    if r < 9 && c >= 27 { x += sway }
                case "sheep":
                    if r > 19 { x += side * (f.lift > 8 ? 1 : 0) }
                case "frog":
                    if r > 20 { x -= side * (f.lift > 8 ? 1 : 0) }
                case "mushroom":
                    if r < 11 { x += flick }
                default: break
                }
                g.put(x,y,block.color)
            }
        }
        var layer = pen
        layer.translateBy(x:(f.body/3.5).rounded()*3.5, y:-(f.lift/3.5).rounded()*3.5)
        g.paint(&layer,rim:true)
    }
}

private enum RollingToy {
    /// Rotate the wool *inside* its rim in 2 pt cells. The free end stays on the desk.
    static func draw(_ ctx:inout GraphicsContext,look:PixelLook,id:String,pose f:ToyRun.Frame,origin:CGPoint) {
        let seedY: Double = ["tabby":23.0,"calico":23.0,"black":23.0,"puppy":29.0][id] ?? 25.0
        let seedX: Double = (id == "cream" || id == "tabby") ? 20.0 : 22.0
        let cx = origin.x + seedX - 22.0
        let cy = origin.y + seedY - 24 + ((30.5 - seedY) * f.tension).rounded()
        let centre = CGPoint(x:cx, y:cy)
        ctx.withCGContext { pen in
            pen.setShouldAntialias(false)
            pen.translateBy(x:centre.x,y:centre.y)
            let edge = PixelLook.color(0xF6F1E3), ink = PixelLook.color(0x1C1B17)
            func cell(_ x:Double,_ y:Double) -> CGRect { CGRect(x:x-1,y:y-1,width:2,height:2) }
            var wool = [(CGRect,CGColor)]()
            if abs(f.spin) < 0.02 {
                wool = look.blocks.map { ($0.rect.offsetBy(dx:-seedX,dy:-seedY),$0.normal) }
            } else {
                let angle = -f.spin
                let co = cos(angle), si = sin(angle)
                var material = [Int: CGColor]()
                for block in look.blocks {
                    let u = Int(block.rect.midX-seedX), v = Int(block.rect.midY-seedY)
                    if u*u+v*v < 205 { material[v*64+u] = block.normal }
                }
                if id != "puppy" {
                    let length = 14+f.tension*48
                    let direction = f.spin < 0 ? 1.0 : -1.0
                    let dye = PixelLook.color(["cream":0xF391A9,"black":0xF6B745,"tabby":0x73C5BB][id] ?? 0xF28D67)
                    for i in 0...Int(length) {
                        let z=Double(i)/length
                        let x=(direction*Double(i)).rounded()
                        let y=(13 + f.bounce*z + 3.4*sin(z*10+f.spin*0.45)*z+2*cos(z*5)).rounded()
                        wool.append((cell(x,y).insetBy(dx:-1,dy:-1),ink))
                    }
                    for i in 0...Int(length) {
                        let z=Double(i)/length
                        let x=(direction*Double(i)).rounded()
                        let y=(13 + f.bounce*z + 3.4*sin(z*10+f.spin*0.45)*z+2*cos(z*5)).rounded()
                        wool.append((cell(x,y),dye))
                    }
                }
                for y in stride(from:-14,through:14,by:2) {
                    for x in stride(from:-15,through:15,by:2) where x*x+y*y <= 236 {
                        let u=Double(x)*co-Double(y)*si, v=Double(x)*si+Double(y)*co
                        let p=Int(((u-1)/2).rounded())*2+1
                        let q=Int((v/2).rounded())*2
                        let color = x*x+y*y > 185 ? ink : (material[q*64+p] ?? ink)
                        wool.append((cell(Double(x),Double(y)),color))
                    }
                }
            }
            pen.setFillColor(edge)
            pen.fill(wool.map { $0.0.insetBy(dx:-1,dy:-1) })
            for (rect,c) in wool { pen.setFillColor(c);pen.fill(rect) }
            if f.impact > 0 {
                pen.setFillColor(PixelLook.color(0xEDC775))
                for k in [-1.0,1.0] {
                    for j in 0..<3 {
                        let d=(f.impact*5+Double(j)*2).rounded()
                        pen.fill(CGRect(x:k*(15+d)-1,y:-11-d,width:3,height:3))
                    }
                }
            }
        }
    }
}
