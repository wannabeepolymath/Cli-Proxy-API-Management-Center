import AppKit
import SwiftUI

/// Menu bar label, design "C1 · side dots": each provider's logo, its accounts'
/// % left flipping like a cube every 3 s, and a dot column showing which account
/// is on screen. The timers only redraw the label; nothing is ever fetched here.
///
/// The menu bar ignores font modifiers and animation on Text, so every frame is
/// drawn into one template image (macOS tints it for light/dark menu bars).
@MainActor
final class BarAnimator: ObservableObject {
    @Published private(set) var image = NSImage()
    @Published private(set) var accessibility = "Quotas"

    static let flipEvery: TimeInterval = 3
    static let flipDuration: TimeInterval = 0.42

    private var items: [BarItem] = []
    private var shown: [Int] = []  // account index on the front face, per provider
    private var flipStart: [Date?] = []  // set while that provider is mid-flip
    private var ticker: Timer?
    private var frames: Timer?
    private var turn = 0

    init() { image = render() }

    func update(_ newItems: [BarItem]) {
        guard newItems != items else { return }
        items = newItems
        shown = newItems.map { _ in 0 }
        flipStart = newItems.map { _ in nil }
        frames?.invalidate(); frames = nil
        ticker?.invalidate(); ticker = nil
        accessibility = newItems.isEmpty ? "Quotas" : newItems.map { item in
            "\(item.type) " + item.leftPercents.map { "\(Int($0))%" }.joined(separator: ", ")
        }.joined(separator: "; ")
        image = render()

        let flippers = items.indices.filter { items[$0].leftPercents.count > 1 }
        guard !flippers.isEmpty else { return }
        // Every provider flips once per 3 s; they take turns so the bar never jumps at once.
        ticker = Self.schedule(every: Self.flipEvery / Double(flippers.count)) { [weak self] in
            guard let self else { return }
            self.startFlip(flippers[self.turn % flippers.count])
            self.turn += 1
        }
    }

    private func startFlip(_ i: Int) {
        guard i < items.count, flipStart[i] == nil else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            shown[i] = (shown[i] + 1) % items[i].leftPercents.count
            image = render()
            return
        }
        flipStart[i] = Date()
        if frames == nil {
            frames = Self.schedule(every: 1.0 / 30) { [weak self] in self?.frame() }
        }
    }

    private func frame() {
        let now = Date()
        for i in flipStart.indices {
            if let start = flipStart[i], now.timeIntervalSince(start) >= Self.flipDuration {
                flipStart[i] = nil
                shown[i] = (shown[i] + 1) % items[i].leftPercents.count
            }
        }
        image = render(now: now)
        // The 30 fps timer only lives for the length of a flip.
        if flipStart.allSatisfy({ $0 == nil }) { frames?.invalidate(); frames = nil }
    }

    private func progress(_ i: Int, _ now: Date) -> Double {
        guard let start = flipStart[i] else { return 0 }
        let t = min(1, now.timeIntervalSince(start) / Self.flipDuration)
        return 1 - pow(1 - t, 3)  // ease-out
    }

    private func render(now: Date = Date()) -> NSImage {
        let glyphs = items.indices.map { i in
            ProviderGlyph(item: items[i], shown: shown[i], progress: progress(i, now))
        }
        let content = HStack(spacing: 9) {
            if glyphs.isEmpty {
                // Nothing loaded yet this launch; still give the user something to click.
                Text("Quota").font(.system(size: 11, weight: .medium))
            }
            ForEach(glyphs.indices, id: \.self) { glyphs[$0] }
        }
        .foregroundStyle(.black)
        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }

    /// Main-run-loop timer in `.common` mode, so it keeps firing while the menu is open.
    private static func schedule(every interval: TimeInterval, _ tick: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in Task { @MainActor in tick() } }
        timer.tolerance = min(0.1, interval / 4)
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

struct BarIcon: View {
    @ObservedObject var animator: BarAnimator
    var body: some View {
        Image(nsImage: animator.image).accessibilityLabel(animator.accessibility)
    }
}

/// Logo + flipping number + side dots for one provider.
struct ProviderGlyph: View {
    let item: BarItem
    let shown: Int
    let progress: Double

    var body: some View {
        let values = item.leftPercents
        let next = (shown + 1) % values.count
        HStack(spacing: 3) {
            if let logo = Self.logo(item.type) {
                Image(nsImage: logo).resizable().frame(width: 13, height: 13)
            } else {
                Text(item.type.prefix(1).uppercased()).font(.system(size: 10, weight: .bold))
            }
            FlipNumber(
                current: "\(Int(values[shown]))%",
                next: "\(Int(values[next]))%",
                widest: values.map { "\(Int($0))%" }.max { $0.count < $1.count } ?? "100%",
                progress: progress)
            if values.count > 1 {
                SideDots(count: values.count, from: shown, to: next, progress: progress)
            }
        }
    }

    /// Logos are copied into the app's Resources by build.sh, named by provider type.
    static func logo(_ type: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: type, withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 13, height: 13)  // SVGs declare 1em; set a real size
        return image
    }
}

/// Two faces of a cube turning upward: the front face squashes toward the top
/// while the bottom face grows into view (heights follow cos/sin of the angle).
struct FlipNumber: View {
    let current: String
    let next: String
    /// The provider's widest value: reserves just enough width that the bar never
    /// shifts mid-flip, without a gap before the dots.
    let widest: String
    let progress: Double

    var body: some View {
        let angle = progress * .pi / 2
        ZStack(alignment: .leading) {
            Text(widest).hidden()
            VStack(alignment: .leading, spacing: 0) {
                face(current, cos(angle))
                if progress > 0 { face(next, sin(angle)) }
            }
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .frame(height: 18)
    }

    private func face(_ text: String, _ k: Double) -> some View {
        // fixedSize: the number always draws in full; it may never truncate to "9…".
        Text(text)
            .fixedSize()
            .frame(height: 13)
            .scaleEffect(x: 1, y: max(k, 0.001))
            .opacity(0.35 + 0.65 * k)  // the turning-away face dims, like shading on a cube
            .frame(height: 13 * k)
    }
}

/// Vertical dot column; the highlight cross-fades from the shown account to the next.
struct SideDots: View {
    let count: Int
    let from: Int
    let to: Int
    let progress: Double

    var body: some View {
        VStack(spacing: count > 4 ? 1 : 2) {
            ForEach(0..<count, id: \.self) { k in
                Circle().frame(width: 2.5, height: 2.5).opacity(weight(k))
            }
        }
    }

    private func weight(_ k: Int) -> Double {
        let on = k == from ? 1 - progress : (k == to ? progress : 0)
        return 0.28 + 0.72 * on
    }
}
