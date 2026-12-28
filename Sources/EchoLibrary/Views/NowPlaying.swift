import EchoLibraryCore
import SwiftUI

/// The bar at the bottom while a song plays, laid out like Podium's own screen.
struct NowPlaying: View {
    var song: Song
    var player: Player
    var theme: Theme
    private let height: CGFloat = 90

    var body: some View {
        HStack(spacing: 0) {
            Cover(source: song.cover, pixels: 400, theme: theme)
                .frame(width: height, height: height)
            VStack(alignment: .leading, spacing: 4) {
                Text(song.title).font(.inter(15.5, isBold: true)).foregroundStyle(theme[.text])
                Text(song.artist).foregroundStyle(theme[.second])
                Text(song.album).foregroundStyle(theme[.third])
            }
            .font(.inter(14)).lineLimit(1).padding(.leading, 14).padding(.bottom, 4)
            Spacer(minLength: 20)
            VStack(alignment: .trailing, spacing: 9) {
                buttons
                facts
            }
            .padding(.trailing, 16).padding(.bottom, 4)
        }
        .frame(height: height)
        .background(theme.playerFade, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottomTrailing) { positionBar.padding(.leading, height) }
        .overlay(alignment: .top) { Line(theme: theme) }
    }

    private var buttons: some View {
        HStack(spacing: 18) {
            button(SkipSign(isBack: true), "Previous song", width: 20) { player.step(-1) }
            button(PlaySign(isPause: player.isPlaying), player.isPlaying ? "Pause" : "Play", width: 18) { player.toggle() }
            button(SkipSign(isBack: false), "Next song", width: 20) { player.step(1) }
        }
    }

    private func button(_ sign: some Shape, _ name: String, width: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { sign.fill(theme[.text]).frame(width: width, height: 16).padding(5).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(name).help(name)
    }

    private var facts: some View {
        HStack(spacing: 8) {
            Text(player.format)
                .font(.inter(11))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .overlay(Rectangle().strokeBorder(theme[.second]))
            Text(player.quality)
            Text("\(clock(Int(player.time)))/\(clock(Int(player.length)))")
                .monospacedDigit()
                .foregroundStyle(theme[.text])
        }
        .font(.inter(12)).foregroundStyle(theme[.second])
    }

    /// Four points high, but ten points can be clicked.
    private var positionBar: some View {
        GeometryReader { area in
            ZStack(alignment: .bottomLeading) {
                Color.clear.contentShape(Rectangle())
                Rectangle()
                    .fill(theme[theme.gradient == nil ? .line : .scrollMark])
                    .frame(height: 4)
                Rectangle()
                    .fill(theme[.text])
                    .frame(width: area.size.width * (player.length > 0 ? min(1, player.time / player.length) : 0), height: 4)
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { player.seek(to: $0.location.x / area.size.width) })
        }
        .frame(height: 10)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(clock(Int(player.time)))
        .accessibilityAdjustableAction { direction in
            guard player.length > 0 else { return }
            player.seek(to: (player.time + (direction == .increment ? 10 : -10)) / player.length)
        }
    }
}

struct PlaySign: Shape {
    var isPause: Bool
    func path(in area: CGRect) -> Path {
        var path = Path()
        if isPause {
            let bar = CGSize(width: area.width * 0.3, height: area.height)
            let margin = area.width * 0.05
            path.addRect(CGRect(origin: CGPoint(x: area.minX + margin, y: area.minY), size: bar))
            path.addRect(CGRect(origin: CGPoint(x: area.maxX - margin - bar.width, y: area.minY), size: bar))
        } else {
            path.addLines([
                CGPoint(x: area.minX + 2, y: area.minY), CGPoint(x: area.maxX, y: area.midY), CGPoint(x: area.minX + 2, y: area.maxY),
            ])
            path.closeSubpath()
        }
        return path
    }
}

struct SkipSign: Shape {
    var isBack: Bool
    func path(in area: CGRect) -> Path {
        var path = Path()
        let width = area.width / 2 - 1
        for start in [area.minX, area.minX + width] {
            path.addLines([
                CGPoint(x: start, y: area.minY + 2), CGPoint(x: start + width, y: area.midY), CGPoint(x: start, y: area.maxY - 2),
            ])
            path.closeSubpath()
        }
        path.addRect(CGRect(x: area.maxX - 2, y: area.minY + 2, width: 2, height: area.height - 4))
        return isBack ? path.applying(CGAffineTransform(translationX: area.minX + area.maxX, y: 0).scaledBy(x: -1, y: 1)) : path
    }
}
