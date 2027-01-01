import SwiftUI
import ChameleonKit

// Ports the two Sailfish Canvas plots that the iOS app was missing:
// LfScanPage.qml's amplitude waveform (mean/threshold lines, auto-range,
// pan/zoom) and LogicPage.qml's per-channel digital trace (time grid,
// pinch/button zoom-pan-fit). Both are pure-rendering SwiftUI `Canvas`
// views; the caller owns the zoom/pan state, same split as the QML pages
// (page properties + a dumb onPaint).

// MARK: - LF sniff amplitude waveform (LfScanPage.qml's waveCanvas)

/// Renders `allSamples[startIdx..<startIdx+windowSize]` (or the auto-ranged
/// region when `autoRange` is on), downsampled to the view's pixel width.
/// Mean/threshold are computed from the *whole* buffer, matching the
/// Sailfish page's "use global mean/threshold for line positions" comment --
/// only the visible window changes, never the lines.
struct LfWaveformPlot: View {
    let allSamples: [UInt8]
    let startIdx: Int
    let windowSize: Int
    let autoRange: Bool

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let total = allSamples.count
            guard w >= 4, h >= 4, total >= 2 else { return }

            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.067)))

            let globalMean = Double(allSamples.reduce(0) { $0 + Int($1) }) / Double(total)
            let globalThresh = globalMean / 2

            var s0 = max(0, min(startIdx, total))
            var s1 = min(total, s0 + max(0, windowSize))

            if autoRange {
                var firstBelow = -1, lastBelow = -1
                for i in 0..<total where Double(allSamples[i]) < globalThresh {
                    if firstBelow < 0 { firstBelow = i }
                    lastBelow = i
                }
                if firstBelow >= 0, lastBelow > firstBelow {
                    let padding = Int(Double(lastBelow - firstBelow) * 0.15)
                    s0 = max(0, firstBelow - padding)
                    s1 = min(total, lastBelow + padding)
                }
            }

            let windowLen = s1 - s0
            guard windowLen >= 2 else { return }
            let step = max(1, Int((Double(windowLen) / Double(w)).rounded(.up)))
            var samples: [Double] = []
            samples.reserveCapacity(Int(w) + 1)
            var i = s0
            while i < s1 {
                let j = min(i + step, s1)
                var sum = 0
                for k in i..<j { sum += Int(allSamples[k]) }
                samples.append(Double(sum) / Double(j - i))
                i += step
            }
            let n = samples.count
            guard n >= 2 else { return }

            var mn = 255.0, mx = 0.0
            for v in samples { mn = min(mn, v); mx = max(mx, v) }
            let range = max(1.0, mx - mn)

            let pad: CGFloat = 4
            let plotH = h - pad * 2
            func y(_ v: Double) -> CGFloat { pad + plotH - CGFloat((v - mn) / range) * plotH }

            let meanColor = Color(red: 1, green: 0.4, blue: 0)
            let threshColor = Color(red: 1, green: 0.667, blue: 0)

            let meanY = y(globalMean)
            if meanY >= 0, meanY <= h {
                var p = Path(); p.move(to: CGPoint(x: 0, y: meanY)); p.addLine(to: CGPoint(x: w, y: meanY))
                ctx.stroke(p, with: .color(meanColor), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
            let threshY = y(globalThresh)
            if threshY >= 0, threshY <= h {
                var p = Path(); p.move(to: CGPoint(x: 0, y: threshY)); p.addLine(to: CGPoint(x: w, y: threshY))
                ctx.stroke(p, with: .color(threshColor), style: StrokeStyle(lineWidth: 1, dash: [3, 6]))
            }

            var wave = Path()
            for s in 0..<n {
                let x = CGFloat(Double(s) / Double(n - 1)) * w
                let yy = y(samples[s])
                if s == 0 { wave.move(to: CGPoint(x: x, y: yy)) } else { wave.addLine(to: CGPoint(x: x, y: yy)) }
            }
            ctx.stroke(wave, with: .color(Phreak.cyan), lineWidth: 1)

            let font = Font.system(size: 11, weight: .bold, design: .monospaced)
            if meanY >= 0, meanY <= h {
                ctx.draw(Text("mean").font(font).foregroundColor(meanColor),
                         at: CGPoint(x: 4, y: meanY > 14 ? meanY - 7 : meanY + 9), anchor: .leading)
            }
            if threshY >= 0, threshY <= h {
                ctx.draw(Text("thr").font(font).foregroundColor(threshColor),
                         at: CGPoint(x: 4, y: threshY > 14 ? threshY - 7 : threshY + 9), anchor: .leading)
            }

            if !autoRange, windowSize < total {
                let pct = Int((Double(s0) / Double(total) * 100).rounded())
                let wPct = Int((Double(windowLen) / Double(total) * 100).rounded())
                ctx.draw(Text("\(pct)% +\(wPct)%  \(windowLen)smp")
                            .font(.system(size: 9, design: .monospaced)).foregroundColor(.gray),
                         at: CGPoint(x: 4, y: h - 8), anchor: .leading)
            }
        }
        .frame(height: 240)
        .background(Color(white: 0.067))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

/// Owns the zoom/pan/auto-range state and control row for `LfWaveformPlot`,
/// mirroring LfScanPage.qml's "Plot waveform / Auto range / Zoom in" and
/// "Pan left / Zoom out / Pan right" button rows.
struct LfWaveformSection: View {
    let samples: [UInt8]

    @State private var showPlot = true
    @State private var autoRange = false
    @State private var startIdx = 0
    @State private var windowSize = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(showPlot ? "Hide plot" : "Plot waveform") { showPlot.toggle() }
                Button(autoRange ? "Full range" : "Auto range") {
                    autoRange.toggle()
                    if !autoRange { startIdx = 0; windowSize = samples.count }
                }
                .disabled(!showPlot || samples.isEmpty)
                Button("Zoom in") {
                    let total = samples.count
                    let newWindow = max(200, windowSize / 2)
                    let center = startIdx + windowSize / 2
                    startIdx = max(0, center - newWindow / 2)
                    windowSize = newWindow
                    if startIdx + windowSize > total { startIdx = max(0, total - windowSize) }
                }
                .disabled(!showPlot || windowSize <= 200)
            }
            .buttonStyle(.bordered)
            .font(.caption)

            if showPlot, windowSize < samples.count {
                HStack(spacing: 8) {
                    Button("◀ Pan left") { startIdx = max(0, startIdx - windowSize / 4) }
                    Button("Zoom out") {
                        let total = samples.count
                        windowSize = min(total, windowSize * 2)
                        if startIdx + windowSize > total { startIdx = max(0, total - windowSize) }
                    }
                    Button("Pan right ▶") {
                        let total = samples.count
                        let maxStart = max(0, total - windowSize)
                        startIdx = min(maxStart, startIdx + windowSize / 4)
                    }
                }
                .buttonStyle(.bordered)
                .font(.caption)
            }

            if showPlot {
                LfWaveformPlot(allSamples: samples, startIdx: startIdx, windowSize: windowSize, autoRange: autoRange)
            }
        }
        .onAppear { resetWindow() }
        .onChange(of: samples) { _ in resetWindow() }
    }

    private func resetWindow() {
        startIdx = 0
        windowSize = samples.count
        autoRange = false
    }
}

// MARK: - Logic analyser digital trace (LogicPage.qml's plot Canvas)

/// Unwraps the firmware's free-running 32-bit tick counter (which wraps on
/// overflow) into monotonic tick offsets from the first event, matching
/// LogicPage.qml's unwrap(). Shared with the VCD exporter so both take the
/// same view of "time since arm".
func unwrapLogicTicks(_ events: [LogicEvent]) -> [Double] {
    var out: [Double] = []
    out.reserveCapacity(events.count)
    var base: UInt64 = 0
    var prev: UInt32 = 0
    for e in events {
        base += UInt64(e.ts &- prev)
        prev = e.ts
        out.append(Double(base))
    }
    return out
}

/// Pure-rendering per-channel square-wave trace. `viewStart`/`viewEnd` are
/// tick offsets (same units as `unwrapLogicTicks`); the caller drives them
/// with fit()/zoom()/pan(), below.
struct LogicTracePlot: View {
    let events: [LogicEvent]
    let stamps: [Double]
    let tickHz: UInt32
    let initLevels: UInt8
    let chCount: Int
    let channelLabel: (Int) -> String
    let viewStart: Double
    let viewEnd: Double

    private let rowH: CGFloat = 40
    private let axisH: CGFloat = 16
    private let labelW: CGFloat = 52
    private let rowPad: CGFloat = 6

    var body: some View {
        Canvas { ctx, size in
            guard !events.isEmpty, stamps.count == events.count else { return }
            let gx = labelW, gw = max(1, size.width - gx)
            let vs = viewStart, span = max(1.0, viewEnd - viewStart)
            let plotH = CGFloat(chCount) * rowH
            let grid = Color.white.opacity(0.15)
            let txt = Color.white.opacity(0.6)

            // Time grid + axis labels ("nice" step, 5ish gridlines across the view).
            var stepUs = niceStep(tickHz > 0 ? span / Double(tickHz) * 1e6 / 5 : span / 5)
            if tickHz > 0 { stepUs *= Double(tickHz) / 1e6 }
            let step = max(stepUs, 1e-9)
            var g = (vs / step).rounded(.up) * step
            while g <= vs + span {
                let gxp = gx + CGFloat((g - vs) / span) * gw
                var gridLine = Path()
                gridLine.move(to: CGPoint(x: gxp, y: 0))
                gridLine.addLine(to: CGPoint(x: gxp, y: plotH))
                ctx.stroke(gridLine, with: .color(grid), lineWidth: 1)
                ctx.draw(Text(fmt(g)).font(.system(size: 9)).foregroundColor(txt),
                         at: CGPoint(x: gxp, y: plotH + axisH / 2),
                         anchor: gxp > size.width - 30 ? .trailing : .center)
                g += step
            }

            for ch in 0..<chCount {
                let top = CGFloat(ch) * rowH + rowPad
                let bot = CGFloat(ch + 1) * rowH - rowPad
                let col = ch % 2 == 0 ? Phreak.violet : Color.white.opacity(0.75)

                ctx.draw(Text(channelLabel(ch)).font(.system(size: 9, weight: .medium)).foregroundColor(col),
                         at: CGPoint(x: 2, y: (top + bot) / 2), anchor: .leading)

                var sep = Path()
                sep.move(to: CGPoint(x: 0, y: CGFloat(ch + 1) * rowH))
                sep.addLine(to: CGPoint(x: size.width, y: CGFloat(ch + 1) * rowH))
                ctx.stroke(sep, with: .color(grid), lineWidth: 1)

                var ref = Path()
                ref.move(to: CGPoint(x: gx, y: bot))
                ref.addLine(to: CGPoint(x: size.width, y: bot))
                ctx.stroke(ref, with: .color(grid), lineWidth: 1)

                var lvl = (initLevels >> ch) & 1 != 0
                func y(_ l: Bool) -> CGFloat { l ? top : bot }

                var started = false
                var trace = Path()
                for k in 0..<events.count {
                    guard Int(events[k].channel) == ch else { continue }
                    if stamps[k] < vs { lvl = events[k].level; continue }
                    let x = gx + CGFloat((stamps[k] - vs) / span) * gw
                    if !started { trace.move(to: CGPoint(x: gx, y: y(lvl))); started = true }
                    if x > size.width { break }
                    trace.addLine(to: CGPoint(x: x, y: y(lvl)))
                    lvl = events[k].level
                    trace.addLine(to: CGPoint(x: x, y: y(lvl)))
                }
                if !started { trace.move(to: CGPoint(x: gx, y: y(lvl))) }
                trace.addLine(to: CGPoint(x: size.width, y: y(lvl)))
                ctx.stroke(trace, with: .color(col), lineWidth: 3)
            }
        }
        .frame(height: CGFloat(chCount) * rowH + axisH)
        .background(Color(white: 0.067))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func niceStep(_ x: Double) -> Double {
        guard x.isFinite, x > 0 else { return 1 }
        let p = pow(10, (log(x) / log(10)).rounded(.down))
        let f = x / p
        return (f < 1.5 ? 1 : f < 3.5 ? 2 : f < 7.5 ? 5 : 10) * p
    }

    private func fmt(_ ticks: Double) -> String {
        guard tickHz > 0 else { return "\(Int(ticks.rounded()))" }
        let us = ticks / Double(tickHz) * 1e6
        if abs(us) >= 1000 {
            let ms = us / 1000
            return us.truncatingRemainder(dividingBy: 1000) == 0
                ? String(format: "%.0fms", ms) : String(format: "%.2fms", ms)
        }
        return "\((us * 10).rounded() / 10)µs"
    }
}

/// Owns viewStart/viewEnd and the fit()/zoom()/pan() math LogicPage.qml
/// keeps as page-level functions, plus the "◀ − Fit + ▶" button row and a
/// pinch-to-zoom gesture over the plot.
struct LogicWaveformSection: View {
    let events: [LogicEvent]
    let tickHz: UInt32
    let initLevels: UInt8
    let channelLabel: (Int) -> String

    @State private var viewStart: Double = 0
    @State private var viewEnd: Double = 1
    @State private var pinchBase: CGFloat = 1

    private var stamps: [Double] { unwrapLogicTicks(events) }
    private var chCount: Int { max(1, (events.map { Int($0.channel) }.max() ?? 0) + 1) }

    var body: some View {
        let t = stamps
        VStack(alignment: .leading, spacing: 8) {
            LogicTracePlot(events: events, stamps: t, tickHz: tickHz, initLevels: initLevels,
                           chCount: chCount, channelLabel: channelLabel,
                           viewStart: viewStart, viewEnd: viewEnd)
                .gesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            guard pinchBase > 0 else { return }
                            zoom(Double(scale / pinchBase), 0.5)
                            pinchBase = scale
                        }
                        .onEnded { _ in pinchBase = 1 }
                )
            HStack(spacing: 8) {
                Button("◀") { pan(-0.5) }
                Button("−") { zoom(0.5, 0.5) }
                Button("Fit") { fit() }
                Button("+") { zoom(2, 0.5) }
                Button("▶") { pan(0.5) }
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity)
        }
        .onAppear { fit() }
        .onChange(of: events) { _ in fit() }
    }

    // Fit the view to the active part of the capture (first to last edge).
    private func fit() {
        let t = stamps
        guard let a = t.first, let b = t.last else { viewStart = 0; viewEnd = 1; return }
        let m = max(1.0, (b - a) * 0.03)
        viewStart = max(0, a - m)
        viewEnd = b + m
    }

    // Zoom by factor f about fraction c of the view; pan by fraction of the view.
    private func zoom(_ f: Double, _ c: Double) {
        let span = viewEnd - viewStart
        let ns = max(4.0, span / f)
        let anchor = viewStart + span * c
        viewStart = max(0, anchor - ns * c)
        viewEnd = viewStart + ns
    }

    private func pan(_ frac: Double) {
        let span = viewEnd - viewStart
        var d = span * frac
        if viewStart + d < 0 { d = -viewStart }
        viewStart += d
        viewEnd += d
    }
}
