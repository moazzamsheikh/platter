import SwiftUI
import AppKit

/// Layout constants. Everything on the deck is measured in units of the plinth width W.
enum Deck {
    static let plinthRatio: CGFloat = 0.78
    static let padding: CGFloat = 18                 // room for the drop shadow
    static let recordCenter = CGPoint(x: 0.40, y: 0.39)
    static let recordRadius: CGFloat = 0.33
    static let pivot = CGPoint(x: 0.86, y: 0.13)
    static let armLength: CGFloat = 0.50
    static let armStart = 25.6                       // degrees: stylus on the outer groove
    static let armEnd = 45.2                         // degrees: stylus near the label

    static func infoHeight(_ W: CGFloat) -> CGFloat { max(64, W * 0.2) }
    static func infoGap(_ W: CGFloat) -> CGFloat { W * 0.035 }

    static func windowSize(width W: CGFloat, showInfo: Bool) -> CGSize {
        var h = W * plinthRatio
        if showInfo { h += infoGap(W) + infoHeight(W) }
        return CGSize(width: W + padding * 2, height: h + padding * 2)
    }
}

// MARK: - Root

struct DeckView: View {
    @ObservedObject var model: NowPlayingModel
    @ObservedObject var settings: Settings
    var onDragChanged: () -> Void = {}
    var onDragEnded: () -> Void = {}

    var body: some View {
        let W = settings.size.width
        VStack(spacing: Deck.infoGap(W)) {
            TurntableView(model: model, style: settings.style, W: W)
            if settings.showInfo {
                InfoCard(model: model, W: W)
                    .frame(width: W, height: Deck.infoHeight(W))
            }
        }
        .padding(Deck.padding)
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { _ in onDragChanged() }
                .onEnded { _ in onDragEnded() }
        )
    }
}

// MARK: - Turntable

struct TurntableView: View {
    @ObservedObject var model: NowPlayingModel
    let style: DeckStyle
    let W: CGFloat

    private func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * W, y: p.y * W) }

    var body: some View {
        let H = W * Deck.plinthRatio
        let R = Deck.recordRadius * W
        let center = pt(Deck.recordCenter)

        ZStack(alignment: .topLeading) {
            PlinthView(style: style, W: W)

            // Platter rim
            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.22)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: R * 2.07, height: R * 2.07)
                .shadow(color: .black.opacity(0.5), radius: W * 0.015, y: W * 0.008)
                .position(center)

            // Spinning record: only this part redraws every frame.
            TimelineView(.animation(paused: !model.animating)) { ctx in
                RecordView(artwork: model.artwork, R: R)
                    .rotationEffect(.degrees(model.spin.angle(at: ctx.date)))
            }
            .frame(width: R * 2, height: R * 2)
            .position(center)

            // Static light reflection on the vinyl
            RecordSheen(R: R)
                .frame(width: R * 2, height: R * 2)
                .position(center)
                .allowsHitTesting(false)

            // Spindle
            Circle()
                .fill(RadialGradient(colors: [Color(white: 0.95), Color(white: 0.55)],
                                     center: .topLeading, startRadius: 0, endRadius: R * 0.04))
                .frame(width: R * 0.05, height: R * 0.05)
                .position(center)

            ArmRest(W: W).position(x: Deck.pivot.x * W, y: 0.60 * W)

            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                TonearmView(W: W, H: H)
                    .rotationEffect(.degrees(armAngle(at: ctx.date)),
                                    anchor: UnitPoint(x: Deck.pivot.x, y: Deck.pivot.y / Deck.plinthRatio))
                    .animation(.spring(duration: 1.1, bounce: 0.15), value: model.isPlaying)
            }
            .frame(width: W, height: H)
            .allowsHitTesting(false)

            StartStopButton(isPlaying: model.isPlaying, W: W) { model.playPause() }
                .position(x: 0.095 * W, y: 0.70 * W)

            PowerLED(on: model.isPlaying, W: W)
                .position(x: 0.165 * W, y: 0.70 * W)

            PitchSlider(W: W)
                .position(x: 0.945 * W, y: 0.55 * W)

            Text("PLATTER")
                .font(.system(size: max(7, W * 0.024), weight: .heavy, design: .rounded))
                .tracking(W * 0.006)
                .foregroundStyle(style.engraving)
                .position(x: 0.83 * W, y: 0.745 * W)
        }
        .frame(width: W, height: H)
    }

    private func armAngle(at date: Date) -> Double {
        guard model.isPlaying else { return 0 }
        return Deck.armStart + (Deck.armEnd - Deck.armStart) * model.progress(at: date)
    }
}

// MARK: - Plinth

extension DeckStyle {
    var plinthColors: [Color] {
        switch self {
        case .walnut: [Color(red: 0.47, green: 0.29, blue: 0.17), Color(red: 0.29, green: 0.17, blue: 0.09)]
        case .black: [Color(white: 0.19), Color(white: 0.08)]
        case .white: [Color(white: 0.96), Color(white: 0.80)]
        }
    }

    var engraving: Color {
        switch self {
        case .walnut: Color(red: 0.95, green: 0.82, blue: 0.62).opacity(0.55)
        case .black: Color.white.opacity(0.35)
        case .white: Color.black.opacity(0.35)
        }
    }
}

struct PlinthView: View {
    let style: DeckStyle
    let W: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: W * 0.045, style: .continuous)
        shape
            .fill(LinearGradient(colors: style.plinthColors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                if style == .walnut { WoodGrain().clipShape(shape) }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.28), .clear, .black.opacity(0.35)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: max(1, W * 0.004))
            )
            .shadow(color: .black.opacity(0.45), radius: W * 0.035, y: W * 0.02)
    }
}

struct WoodGrain: View {
    var body: some View {
        Canvas { ctx, size in
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func rand() -> CGFloat {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return CGFloat(seed >> 33) / CGFloat(UInt32.max >> 1)
            }
            let lines = 46
            for i in 0..<lines {
                let y0 = size.height * CGFloat(i) / CGFloat(lines) + rand() * 6
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y0))
                let amp = 2 + rand() * 6
                let phase = rand() * .pi * 2
                stride(from: 0, through: size.width, by: 8).forEach { x in
                    p.addLine(to: CGPoint(x: x, y: y0 + sin(x / size.width * .pi * 2.2 + phase) * amp))
                }
                let dark = i % 3 == 0
                ctx.stroke(p, with: .color(dark ? .black.opacity(0.10) : .white.opacity(0.04)),
                           lineWidth: dark ? 1.4 : 0.8)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Record

struct RecordView: View {
    let artwork: NSImage?
    let R: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(white: 0.12), Color(white: 0.04)],
                                         center: .center, startRadius: 0, endRadius: R))
            Grooves(R: R)
            LabelView(artwork: artwork, r: R * 0.36)
        }
        .frame(width: R * 2, height: R * 2)
        .compositingGroup()
    }
}

struct Grooves: View {
    let R: CGFloat

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            func ring(_ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
            let line = max(0.5, R * 0.0045)
            var r = R * 0.40
            var i = 0
            while r < R * 0.955 {
                if i % 11 == 10 {
                    // Gap between tracks
                    ctx.stroke(ring(r), with: .color(.black.opacity(0.6)), lineWidth: line * 3)
                } else {
                    ctx.stroke(ring(r), with: .color(.white.opacity(i % 2 == 0 ? 0.05 : 0.025)), lineWidth: line)
                }
                r += R * 0.0118
                i += 1
            }
            // Smooth run-out area and outer lip
            ctx.stroke(ring(R * 0.985), with: .color(.white.opacity(0.10)), lineWidth: R * 0.02)
            ctx.stroke(ring(R * 0.375), with: .color(.white.opacity(0.06)), lineWidth: R * 0.03)
        }
    }
}

struct LabelView: View {
    let artwork: NSImage?
    let r: CGFloat

    var body: some View {
        ZStack {
            if let artwork {
                // Already cropped to a circle (see NSImage.circularLabel), so no per-frame clipping.
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
            } else {
                // Default label when nothing is playing
                ZStack {
                    Circle().fill(LinearGradient(colors: [Color(red: 0.95, green: 0.45, blue: 0.20),
                                                          Color(red: 0.80, green: 0.18, blue: 0.22)],
                                                 startPoint: .top, endPoint: .bottom))
                    Circle().stroke(Color.white.opacity(0.35), lineWidth: max(0.5, r * 0.02))
                        .padding(r * 0.12)
                    VStack(spacing: r * 0.05) {
                        Text("PLATTER")
                            .font(.system(size: r * 0.22, weight: .black, design: .rounded))
                        Spacer().frame(height: r * 0.35)
                        Text("33⅓ RPM")
                            .font(.system(size: r * 0.13, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                }
            }
        }
        .frame(width: r * 2, height: r * 2)
        .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: max(0.5, r * 0.03)))
    }
}

struct RingShape: Shape {
    var innerRatio: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path(ellipseIn: rect)
        let inset = rect.width * (1 - innerRatio) / 2
        p.addEllipse(in: rect.insetBy(dx: inset, dy: inset))
        return p
    }
}

struct RecordSheen: View {
    let R: CGFloat

    var body: some View {
        let stops: [Gradient.Stop] = [
            .init(color: .white.opacity(0.00), location: 0.00),
            .init(color: .white.opacity(0.13), location: 0.07),
            .init(color: .white.opacity(0.00), location: 0.17),
            .init(color: .white.opacity(0.00), location: 0.50),
            .init(color: .white.opacity(0.09), location: 0.57),
            .init(color: .white.opacity(0.00), location: 0.67),
            .init(color: .white.opacity(0.00), location: 1.00),
        ]
        Circle()
            .fill(AngularGradient(gradient: Gradient(stops: stops), center: .center, angle: .degrees(-35)))
            .mask(RingShape(innerRatio: 0.37).fill(style: FillStyle(eoFill: true)))
    }
}

// MARK: - Tonearm & controls

struct TonearmView: View {
    let W: CGFloat
    let H: CGFloat

    var body: some View {
        Canvas { ctx, _ in
            let p = CGPoint(x: Deck.pivot.x * W, y: Deck.pivot.y * W)
            let L = Deck.armLength * W
            let metal = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Color(white: 0.95), Color(white: 0.60), Color(white: 0.85)]),
                startPoint: CGPoint(x: p.x - W * 0.01, y: 0), endPoint: CGPoint(x: p.x + W * 0.01, y: 0))

            // Base
            let baseR = W * 0.055
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - baseR, y: p.y - baseR, width: baseR * 2, height: baseR * 2)),
                     with: .linearGradient(Gradient(colors: [Color(white: 0.75), Color(white: 0.30)]),
                                           startPoint: CGPoint(x: p.x - baseR, y: p.y - baseR),
                                           endPoint: CGPoint(x: p.x + baseR, y: p.y + baseR)))

            // Counterweight
            let cw = CGRect(x: p.x - W * 0.028, y: p.y - W * 0.115, width: W * 0.056, height: W * 0.07)
            ctx.fill(Path(roundedRect: cw, cornerRadius: W * 0.01), with: .color(Color(white: 0.18)))
            ctx.stroke(Path(roundedRect: cw, cornerRadius: W * 0.01), with: .color(.white.opacity(0.25)), lineWidth: 0.8)

            // Arm tube with a slight S-bend toward the headshell
            var tube = Path()
            tube.move(to: CGPoint(x: p.x, y: p.y - W * 0.05))
            tube.addLine(to: CGPoint(x: p.x, y: p.y + L * 0.72))
            tube.addQuadCurve(to: CGPoint(x: p.x - W * 0.012, y: p.y + L * 0.90),
                              control: CGPoint(x: p.x, y: p.y + L * 0.82))
            ctx.stroke(tube, with: metal, style: StrokeStyle(lineWidth: max(1.5, W * 0.011), lineCap: .round))

            // Headshell + cartridge
            var shell = ctx
            shell.translateBy(x: p.x - W * 0.004, y: p.y + L * 0.95)
            shell.rotate(by: .degrees(18))
            let hs = CGRect(x: -W * 0.022, y: -W * 0.035, width: W * 0.044, height: W * 0.07)
            shell.fill(Path(roundedRect: hs, cornerRadius: W * 0.008), with: .color(Color(white: 0.12)))
            shell.stroke(Path(roundedRect: hs, cornerRadius: W * 0.008), with: .color(.white.opacity(0.3)), lineWidth: 0.8)
            // Finger lift
            var lift = Path()
            lift.move(to: CGPoint(x: W * 0.022, y: -W * 0.02))
            lift.addLine(to: CGPoint(x: W * 0.045, y: -W * 0.03))
            shell.stroke(lift, with: .color(Color(white: 0.8)), style: StrokeStyle(lineWidth: max(1, W * 0.005), lineCap: .round))

            // Pivot cap
            let capR = W * 0.024
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - capR, y: p.y - capR, width: capR * 2, height: capR * 2)), with: metal)
        }
        .frame(width: W, height: H)
        .shadow(color: .black.opacity(0.45), radius: W * 0.01, x: W * 0.008, y: W * 0.012)
    }
}

struct ArmRest: View {
    let W: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: W * 0.006)
            .fill(Color(white: 0.15))
            .frame(width: W * 0.035, height: W * 0.022)
            .shadow(color: .black.opacity(0.4), radius: 1, y: 1)
    }
}

struct StartStopButton: View {
    let isPlaying: Bool
    let W: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Color(white: 0.85), Color(white: 0.45)],
                                         startPoint: .top, endPoint: .bottom))
                Circle()
                    .fill(Color(white: isPlaying ? 0.55 : 0.68))
                    .padding(W * 0.006)
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: W * 0.026, weight: .bold))
                    .foregroundStyle(Color(white: 0.2))
            }
            .frame(width: W * 0.07, height: W * 0.07)
            .shadow(color: .black.opacity(0.45), radius: W * 0.006, y: W * 0.004)
        }
        .buttonStyle(.plain)
        .help(isPlaying ? "Pause" : "Play")
    }
}

struct PowerLED: View {
    let on: Bool
    let W: CGFloat
    var body: some View {
        Circle()
            .fill(on ? Color(red: 1, green: 0.28, blue: 0.2) : Color(white: 0.28))
            .frame(width: W * 0.016, height: W * 0.016)
            .shadow(color: on ? Color(red: 1, green: 0.3, blue: 0.2).opacity(0.9) : .clear, radius: W * 0.01)
    }
}

struct PitchSlider: View {
    let W: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: W * 0.005)
                .fill(Color.black.opacity(0.45))
                .frame(width: W * 0.008, height: W * 0.22)
            RoundedRectangle(cornerRadius: W * 0.004)
                .fill(LinearGradient(colors: [Color(white: 0.9), Color(white: 0.5)], startPoint: .top, endPoint: .bottom))
                .frame(width: W * 0.032, height: W * 0.018)
                .shadow(color: .black.opacity(0.4), radius: 1, y: 1)
        }
    }
}

// MARK: - Info card

struct InfoCard: View {
    @ObservedObject var model: NowPlayingModel
    let W: CGFloat

    var body: some View {
        let s = model.snapshot
        let titleSize = max(12, W * 0.042)
        HStack(spacing: W * 0.03) {
            VStack(alignment: .leading, spacing: W * 0.008) {
                Text(title)
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: max(10, W * 0.033)))
                    .foregroundStyle(.white.opacity(0.65))
                if s != nil {
                    TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                        ProgressRow(position: model.position(at: ctx.date),
                                    duration: s?.duration ?? 0, W: W)
                    }
                    .padding(.top, W * 0.008)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            if s != nil {
                HStack(spacing: W * 0.01) {
                    ControlButton(symbol: "backward.fill", W: W) { model.previous() }
                    ControlButton(symbol: model.isPlaying ? "pause.fill" : "play.fill", W: W, prominent: true) { model.playPause() }
                    ControlButton(symbol: "forward.fill", W: W) { model.next() }
                }
            }
        }
        .padding(.horizontal, W * 0.045)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: W * 0.04, style: .continuous)
                .fill(Color.black.opacity(0.62))
                .overlay(RoundedRectangle(cornerRadius: W * 0.04, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: W * 0.02, y: W * 0.01)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.openPlayer() }
    }

    private var title: String {
        if let s = model.snapshot { return s.title.isEmpty ? "Unknown track" : s.title }
        if let src = model.needsAutomationPermission { return "Allow access to \(src.displayName)" }
        return "Nothing playing"
    }

    private var subtitle: String {
        if let s = model.snapshot { return [s.artist, s.album].filter { !$0.isEmpty }.joined(separator: " — ") }
        if model.needsAutomationPermission != nil { return "System Settings › Privacy & Security › Automation" }
        return "Play something in Spotify or Apple Music"
    }
}

struct ProgressRow: View {
    let position: Double
    let duration: Double
    let W: CGFloat

    var body: some View {
        let font = Font.system(size: max(9, W * 0.027), weight: .medium).monospacedDigit()
        HStack(spacing: W * 0.02) {
            Text(Self.format(position)).font(font)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(Color.white.opacity(0.85))
                        .frame(width: duration > 0 ? g.size.width * min(1, position / duration) : 0)
                }
            }
            .frame(height: max(3, W * 0.009))
            Text(Self.format(duration)).font(font)
        }
        .foregroundStyle(.white.opacity(0.6))
    }

    static func format(_ t: Double) -> String {
        guard t.isFinite, t > 0 else { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct ControlButton: View {
    let symbol: String
    let W: CGFloat
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: max(10, W * (prominent ? 0.04 : 0.03)), weight: .semibold))
                .foregroundStyle(.white.opacity(prominent ? 0.95 : 0.75))
                .frame(width: max(24, W * 0.075), height: max(24, W * 0.075))
                .background(Circle().fill(Color.white.opacity(prominent ? 0.16 : 0.0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}
