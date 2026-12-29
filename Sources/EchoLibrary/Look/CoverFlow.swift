import SwiftUI

/// Podium's Cover Flow: the album in the middle faces you, the others stand at an angle on both sides.
struct CoverFlow: View {
    let albums: [Album]
    let theme: Theme
    /// False while a panel is open above it.
    let isActive: Bool
    @Binding var position: Int
    var open: () -> Void
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @State private var draggedSteps = 0

    private let angle = 62.0

    var body: some View {
        GeometryReader { area in
            let side = max(90, min((area.size.height - 66) / 1.22, 400))
            let step = side * 0.43
            let reach = Int(area.size.width / 2 / step) + 2
            let visible = max(0, position - reach)..<max(0, min(albums.count, position + reach + 1))
            VStack(spacing: 0) {
                ZStack {
                    ForEach(Array(zip(visible, albums[visible])), id: \.1.id) { index, album in
                        cover(album, distance: index - position, side: side, step: step)
                    }
                }
                .frame(width: area.size.width, height: side * 1.22)
                .clipped()
                .contentShape(Rectangle())
                .gesture(drag(step: step))
                .background(ScrollSteps(isActive: isActive, turn: flip))
                if albums.indices.contains(position) {
                    Text(albums[position].name)
                        .font(.inter(18, isBold: true))
                        .foregroundStyle(theme[.text])
                        .lineLimit(1)
                        .padding(.top, 2)
                    Text(albums[position].artist)
                        .font(.inter(15))
                        .foregroundStyle(theme[.second])
                        .lineLimit(1)
                        .padding(.top, 3)
                }
                Spacer(minLength: 0)
            }
        }
        .background(theme[.background], ignoresSafeAreaEdges: [])
    }

    private func cover(_ album: Album, distance: Int, side: CGFloat, step: CGFloat) -> some View {
        let direction: CGFloat = distance < 0 ? -1 : 1
        return Cover(source: album.cover, pixels: 800, theme: theme)
            .frame(width: side, height: side)
            .rotation3DEffect(.degrees(distance == 0 ? 0 : -direction * angle), axis: (0, 1, 0), anchor: .center, perspective: 0.4)
            .offset(x: distance == 0 ? 0 : direction * (side * 0.5 + step * 0.62 + CGFloat(abs(distance) - 1) * step))
            .zIndex(Double(-abs(distance)))
            .onTapGesture { press(distance) }
            .accessibilityElement()
            .accessibilityLabel("\(album.name), \(album.artist)")
            .accessibilityAction { press(distance) }
            .accessibilityAddTraits(distance == 0 ? [.isButton, .isSelected] : .isButton)
    }

    private func press(_ distance: Int) { if distance == 0 { open() } else { flip(distance) } }

    private func drag(step: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { drag in
                let steps = Int((drag.translation.width / step).rounded())
                if steps != draggedSteps { flip(draggedSteps - steps) }
                draggedSteps = steps
            }
            .onEnded { _ in draggedSteps = 0 }
    }

    private func flip(_ steps: Int) {
        let new = max(0, min(albums.count - 1, position + steps))
        if new != position { withAnimation(isCalm ? nil : .easeOut(duration: 0.22)) { position = new } }
    }
}

/// Turns scrolling with a mouse wheel or a trackpad into single steps.
private struct ScrollSteps: NSViewRepresentable {
    var isActive: Bool
    var turn: (Int) -> Void

    func makeNSView(context: Context) -> WheelView { WheelView() }
    func updateNSView(_ view: WheelView, context: Context) {
        view.isActive = isActive
        view.turn = turn
    }

    final class WheelView: NSView {
        var isActive = true
        var turn: (Int) -> Void = { _ in }
        private var distance: CGFloat = 0
        private var monitor: Any?
        private let pointsPerStep: CGFloat = 38

        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, isActive, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) else {
                    return event
                }
                scroll(event)
                return nil
            }
        }

        private func scroll(_ event: NSEvent) {
            if event.phase == .began { distance = 0 }
            let moved = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
            distance += event.hasPreciseScrollingDeltas ? moved / pointsPerStep : moved
            let steps = Int(distance)
            if steps == 0 { return }
            distance -= CGFloat(steps)
            turn(-steps)
        }
    }
}

/// The sign for Cover Flow: three covers, the outer ones turned away.
struct CoverFlowSign: Shape {
    func path(in area: CGRect) -> Path {
        var path = Path(CGRect(x: area.midX - area.height / 2, y: area.minY, width: area.height, height: area.height))
        for direction in [-1.0, 1.0] {
            let outer = area.midX + direction * area.width / 2
            let inner = area.midX + direction * (area.height / 2 + 2)
            path.addLines([
                CGPoint(x: outer, y: area.minY + 0.5), CGPoint(x: inner, y: area.minY + 3), CGPoint(x: inner, y: area.maxY - 3),
                CGPoint(x: outer, y: area.maxY - 0.5),
            ])
            path.closeSubpath()
        }
        return path
    }
}
