import SwiftUI

/// Spotify's mark as a flat, single-color glyph, to sit beside SF Symbols.
struct SpotifyMark: View {
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            Circle()
            ForEach(0..<3, id: \.self) { i in
                Wave(index: i)
                    .stroke(Color.black, style: StrokeStyle(lineWidth: size * [0.088, 0.074, 0.060][i], lineCap: .round))
                    .blendMode(.destinationOut)
            }
        }
        .compositingGroup()
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private struct Wave: Shape {
        let index: Int
        func path(in r: CGRect) -> Path {
            // start, control, end in a 24-point box
            let w: [[CGFloat]] = [[5.4, 8.3, 12.6, 6.1, 18.8, 9.7], [6.0, 12.1, 12.0, 10.2, 17.5, 13.3], [6.6, 15.6, 11.6, 14.1, 16.2, 16.6]]
            let p = w[index].map { $0 / 24 * r.width }
            return Path {
                $0.move(to: CGPoint(x: p[0], y: p[1]))
                $0.addQuadCurve(to: CGPoint(x: p[4], y: p[5]), control: CGPoint(x: p[2], y: p[3]))
            }
        }
    }
}
