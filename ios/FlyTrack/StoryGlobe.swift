import FlyTrackCore
import SwiftUI

/// Sample bundled Natural Earth polygons once. Individual dots disappear cleanly at the horizon.
@MainActor private let storyLand: [GeoPoint] = {
    var dots = [GeoPoint]()
    for ring in shareLandRings() {
        for lat in stride(from: -89.0, through: 89, by: 1.65) {
            var cuts = [Double]()
            var a = ring[ring.count - 1]
            for b in ring {
                if (a.lat > lat) != (b.lat > lat) {
                    cuts.append(a.lon + (b.lon - a.lon) * (lat - a.lat) / (b.lat - a.lat))
                }
                a = b
            }
            cuts.sort()
            let step = 1.65 / cos(lat * .pi / 180)
            for i in stride(from: 1, to: cuts.count, by: 2) {
                for lon in stride(from: ceil(cuts[i-1] / step) * step, to: cuts[i], by: step) {
                    dots.append(GeoPoint(lat: lat, lon: lon))
                }
            }
        }
    }
    return dots
}()

struct StoryGlobe: View {
    let route: StoryRoute
    let time: Double

    var body: some View {
        let land = storyLand
        Canvas { context, size in
            let r = size.width * 0.46
            let mid = CGPoint(x: size.width / 2, y: size.height / 2)
            let phase = StoryRoute.timing(time)
            let camera = StoryCamera(center: route.center, turn: phase.turn)
            func project(_ p: GeoPoint) -> CGPoint? {
                let q = camera.project(p)
                guard q.depth >= 0 else { return nil }
                return CGPoint(x: mid.x + q.x * r, y: mid.y + q.y * r)
            }
            func disk(_ p: CGPoint, _ radius: CGFloat) -> CGRect {
                CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius)
            }
            let sphere = Path(ellipseIn: disk(mid, r))
            let light = CGPoint(x: mid.x - r * 0.35, y: mid.y - r * 0.5)
            context.fill(sphere, with: .radialGradient(Gradient(colors: [Color(rgb: 0x356D70), Color(rgb: 0x061A2B)]),
                                                       center: light, startRadius: 0, endRadius: r * 1.55))
            var grid = Path()
            for i in stride(from: -180, to: 180, by: 20) {
                for parallel in [false, true] {
                    if parallel && abs(i) > 80 { continue }
                    let limit = parallel ? 180 : 90
                    var visible = false
                    for j in stride(from: -limit, through: limit, by: 4) {
                        let geo = GeoPoint(lat: Double(parallel ? i : j), lon: Double(parallel ? j : i))
                        guard let p = project(geo) else { visible = false; continue }
                        if visible { grid.addLine(to: p) } else { grid.move(to: p) }
                        visible = true
                    }
                }
            }
            context.stroke(grid, with: .color(.white.opacity(0.16)), lineWidth: 0.5)
            var dots = Path()
            for geo in land {
                if let p = project(geo) { dots.addEllipse(in: disk(p, r * 0.009)) }
            }
            context.fill(dots, with: .color(Color(rgb: 0x9ED7BF).opacity(0.83)))
            context.stroke(sphere, with: .color(.white.opacity(0.55)), lineWidth: 0.8)
            let orange = Color(rgb: 0xFF9461)
            func arc(_ fraction: Double) -> Path {
                var line = Path()
                var visible = false
                for i in 0...64 {
                    guard let p = project(route.position(fraction * Double(i) / 64)) else { visible = false; continue }
                    if visible { line.addLine(to: p) } else { line.move(to: p) }
                    visible = true
                }
                return line
            }
            context.stroke(arc(1), with: .color(.white.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            context.stroke(arc(phase.progress), with: .color(orange), lineWidth: 3)
            for airport in [route.start, route.end] {
                if let p = project(airport) {
                    context.fill(Path(ellipseIn: disk(p, 4)), with: .color(.white))
                    context.stroke(Path(ellipseIn: disk(p, 4)), with: .color(orange), lineWidth: 1.8)
                }
            }
            if phase.progress > 0, phase.progress < 1,
               let head = project(route.position(phase.progress)),
               let back = project(route.position(max(0, phase.progress - 0.01))) {
                context.translateBy(x: head.x, y: head.y)
                context.rotate(by: .radians(atan2(head.y - back.y, head.x - back.x)))
                context.draw(Text(Image(systemName: "airplane")).font(.system(size: 18)).foregroundColor(.white), at: .zero)
            }
        }
        .accessibilityHidden(true)
    }
}
