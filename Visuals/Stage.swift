import SwiftUI

struct Scene {
    enum Style { case arrival, leaving, failure(String) }
    var style: Style
    var start: Date
    var end: Date
    var arrivals: [Kind: Date] = [:]   // when each device came (or went)
    var fromRight = true
    var pointer: CGPoint?     // where the mouse is, in view coordinates
    var place = ""
    var calm = false          // Reduce Motion is on
}

func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double { min(max((t - a) / (b - a), 0), 1) }
func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
func spring(_ x: Double) -> Double { x <= 0 ? 0 : x >= 1 ? 1 : 1 + 2.4 * pow(x - 1, 3) + 1.4 * pow(x - 1, 2) }

/// Draws one moment of the animation. Depends only on `now`, so any frame can be rendered for checking.
struct Stage: View {
    let scene: Scene
    let now: Date

    /// Blue coming in, orange going out, red when a switch fails.
    private var tint: Color {
        switch scene.style {
        case .arrival: return Color(red: 0.25, green: 0.72, blue: 1)
        case .leaving: return Color(red: 1, green: 0.58, blue: 0.22)
        case .failure: return Color(red: 1, green: 0.33, blue: 0.33)
        }
    }
    private var t: Double { now.timeIntervalSince(scene.start) }
    // Never start fully transparent; see App.show.
    private var fade: Double { ramp(scene.end.timeIntervalSince(now), 0, 0.3) * (0.05 + 0.95 * ramp(t, 0, 0.12)) }
    private var isLeaving: Bool { if case .leaving = scene.style { return true } else { return false } }
    private var trailSide: Double { isLeaving ? -side : side }   // always behind the card
    private var side: Double { scene.fromRight ? 1 : -1 }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                if case .arrival = scene.style {
                    if !scene.calm { edgeGlow(size); trail(size) }
                    rings
                }
                if case .leaving = scene.style, !scene.calm { edgeGlow(size); trail(size) }
                card
                    .rotationEffect(.degrees(scene.calm ? 0 : tilt))
                    .offset(x: scene.calm ? 0 : offset(size))
                    .position(x: size.width / 2, y: size.height * 0.42)
                    .opacity(fade)
            }
        }
    }

    private func offset(_ size: CGSize) -> Double {
        if case .failure = scene.style { return sin(t * 38) * 14 * (1 - ramp(t, 0, 0.5)) }
        if case .leaving = scene.style {
            // Lean back a little, then shoot off toward the other Mac.
            return side * ((size.width / 2 + 260) * pow(ramp(t, 0.75, 1.1), 3) - 26 * sin(ramp(t, 0.5, 0.85) * .pi))
        }
        return side * (size.width / 2 + 240) * (1 - spring(ramp(t, 0, 0.55)))
    }
    private var tilt: Double {
        if case .failure = scene.style { return 0 }
        if case .leaving = scene.style { return side * 7 * ramp(t, 0.7, 0.95) }
        return side * 7 * (1 - easeOut(ramp(t, 0.1, 0.6)))
    }

    /// The side of the screen lights up where the devices came in.
    private func edgeGlow(_ size: CGSize) -> some View {
        LinearGradient(colors: [tint.opacity(0.75), tint.opacity(0)],
                       startPoint: scene.fromRight ? .trailing : .leading, endPoint: scene.fromRight ? .leading : .trailing)
            .frame(width: 150, height: size.height)
            .position(x: scene.fromRight ? size.width - 75 : 75, y: size.height / 2)
            .opacity(isLeaving ? ramp(t, 0.85, 1.05) * (1 - ramp(t, 1.1, 1.5)) : 1 - ramp(t, 0.1, 0.8))
    }

    private func trail(_ size: CGSize) -> some View {
        ForEach(0..<5, id: \.self) { i in
            Capsule()
                .fill(LinearGradient(colors: [tint.opacity(0.8), tint.opacity(0)],
                                     startPoint: trailSide > 0 ? .leading : .trailing, endPoint: trailSide > 0 ? .trailing : .leading))
                .frame(width: 170 + Double(i * 37 % 90), height: 3)
                .position(x: size.width / 2 + offset(size) + trailSide * (290 + Double(i * 53 % 80)),
                          y: size.height * 0.42 + Double(i - 2) * 24)
        }
        .opacity(isLeaving ? ramp(t, 0.8, 0.9) : 1 - ramp(t, 0.25, 0.5))
    }

    /// Rings around the pointer, so you can find it on the new screen.
    @ViewBuilder private var rings: some View {
        if let p = scene.pointer, let since = scene.arrivals[.mouse].map({ now.timeIntervalSince($0) }), since >= 0 {
            ForEach(0..<3, id: \.self) { i in
                let x = ramp(since, 0.2 + Double(i) * 0.22, 1.1 + Double(i) * 0.22)
                Circle().stroke(tint, lineWidth: 5 * (1 - x) + 1)
                    .frame(width: scene.calm ? 70 : 20 + 170 * easeOut(x), height: scene.calm ? 70 : 20 + 170 * easeOut(x))
                    .opacity(x > 0 ? 1 - x : 0)
                    .position(p)
            }
        }
    }

    private var title: String {
        let arrivals = scene.arrivals.filter { $0.value <= now }
        switch scene.style {
        case .failure(let message): return message
        case .leaving:
            return arrivals.count == 2 ? "Mouse and keyboard moved" : arrivals[.mouse] != nil ? "Mouse moved" : "Keyboard moved"
        case .arrival:
            if arrivals.count == 2 { return "Mouse and keyboard are here" }
            return arrivals[.mouse] != nil ? "Mouse is here" : "Keyboard is here"
        }
    }

    private var card: some View {
        VStack(spacing: 14) {
            HStack(spacing: 26) {
                icon(.keyboard, "keyboard.fill")
                icon(.mouse, "computermouse.fill")
            }
            VStack(spacing: 4) {
                Text(title).font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundColor(.white)
                Text(scene.place).font(.system(size: 13, weight: .medium)).foregroundColor(tint)
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 34).padding(.vertical, 24)
        .frame(minWidth: 330)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color(white: 0.09).opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(tint.opacity(0.55), lineWidth: 1.5))
        .shadow(color: tint.opacity(0.35), radius: 28)
    }

    /// Dim until that device has really connected, then it pops and lights up.
    private func icon(_ kind: Kind, _ symbol: String) -> some View {
        let since = scene.arrivals[kind].map { now.timeIntervalSince($0) } ?? -1
        let lit = ramp(since, 0.25, 0.45)
        let bump = scene.calm ? 0 : sin(ramp(since, 0.25, 0.65) * .pi) * 0.22
        return ZStack {
            Circle().fill(tint.opacity(0.10 + 0.22 * lit)).frame(width: 78, height: 78)
            Image(systemName: symbol).font(.system(size: 34)).foregroundColor(lit > 0 ? tint : .white).opacity(0.3 + 0.7 * lit)
            if lit > 0 && isLeaving {
                Image(systemName: scene.fromRight ? "arrow.right.circle.fill" : "arrow.left.circle.fill").font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Color.black, tint).scaleEffect(lit).offset(x: 29, y: 27)
            } else if lit > 0 {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Color.black, Color.green).scaleEffect(lit).offset(x: 29, y: 27)
            }
        }
        .scaleEffect(1 + bump)
    }
}
