#if os(iOS)
import SwiftUI
import MapKit
import NOOPLogic

extension EnvironmentValues {
    @Entry public var runStreetMaps: Bool = false
}

/// A single, transient MapKit image per visible receipt. The GPS drawing and
/// text need neither tiles nor a network. Never create maps in a scrolling list.
struct RunMapPreview: View {
    let route: WorkoutRouteGeometry
    let units: Units
    let focus: Range<Double>?
    let streets: Bool
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @State private var paper: Paper?

    private struct Request: Equatable {
        var size: CGSize
        var streets: Bool
    }

    var body: some View {
        GeometryReader { proxy in
            let request = Request(size: proxy.size, streets: streets)
            let page = streets && paper?.size == proxy.size ? paper : nil
            let selected = focus.map(route.segment) ?? []
            ZStack(alignment: .topTrailing) {
                if let page {
                    Image(uiImage: page.image)
                        .resizable()
                        .saturation(0.12)
                        .accessibilityHidden(true)
                } else {
                    Color(white: 0.062)
                }
                Canvas { context, size in
                    let local = route.fit(in: CGRect(origin: .zero, size: size).insetBy(dx: 29, dy: 25), units: units)
                    func project(_ point: MKMapPoint) -> CGPoint { page?.point(point) ?? local.point(point) }
                    func trail(_ lines: [[MKMapPoint]], color: Color, width: CGFloat) {
                        var path = Path()
                        for line in lines {
                            guard let first = line.first else { continue }
                            path.move(to: project(first))
                            for point in line.dropFirst() { path.addLine(to: project(point)) }
                        }
                        for (stroke, w) in [(Color.black.opacity(0.72), width + 2.2), (color, width)] {
                            context.stroke(path, with: .color(stroke),
                                           style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
                        }
                    }
                    func dot(_ point: MKMapPoint, color: Color) {
                        let pos = project(point)
                        let mark = Path(ellipseIn: CGRect(x: pos.x - 5.5, y: pos.y - 5.5, width: 11, height: 11))
                        context.stroke(mark, with: .color(.black), lineWidth: 3)
                        context.fill(mark, with: .color(.black))
                        context.stroke(mark, with: .color(color), lineWidth: 2.5)
                    }
                    trail(route.lines, color: selected.isEmpty ? .white : .white.opacity(0.48), width: 3.2)
                    if let first = selected.first?.first, let last = selected.last?.last {
                        trail(selected, color: NOOPInk.strain, width: 5)
                        dot(first, color: .white)
                        dot(last, color: NOOPInk.strain)
                    } else {
                        dot(route.start, color: .white)
                        let end = project(route.finish)
                        let square = Path(CGRect(x: end.x - 3.1, y: end.y - 3.1, width: 6.2, height: 6.2))
                        context.stroke(square, with: .color(.black), lineWidth: 2)
                        context.fill(square, with: .color(.white))
                    }
                }
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background(.black.opacity(0.72), in: Circle())
                    .padding(12).accessibilityHidden(true)
            }
            .clipped()
            .opacity(phase == .active ? 1 : 0)
            .task(id: request) {
                paper = nil
                guard request.streets, request.size.width > 72, request.size.height > 72 else { return }
                let loaded = await map(size: request.size)
                if !Task.isCancelled { paper = loaded }
            }
        }
    }

    /// Flat north-up maps are affine in projected map points. Capture the
    /// transformation once so tapping a split makes no new MapKit requests.
    private struct Paper {
        let image: UIImage
        let size: CGSize
        let origin: MKMapPoint
        let offset: CGPoint
        let factor: CGPoint

        func point(_ p: MKMapPoint) -> CGPoint {
            CGPoint(x: offset.x + (p.x - origin.x) * factor.x, y: offset.y + (p.y - origin.y) * factor.y)
        }
    }

    private func map(size: CGSize) async -> Paper? {
        let rect = route.cameraRect
        guard !rect.spans180thMeridian, rect.minX >= 0, rect.maxX <= MKMapRect.world.width,
              rect.minY >= 0, rect.maxY <= MKMapRect.world.height else { return nil }
        let options = MKMapSnapshotter.Options()
        let style = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        style.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = style
        options.traitCollection = UITraitCollection { traits in
            traits.displayScale = min(2, scale)
            traits.userInterfaceStyle = .dark
        }
        options.size = size
        options.mapRect = rect
        let job = MKMapSnapshotter(options: options)
        let snapshot = await withTaskCancellationHandler {
            try? await job.start()
        } onCancel: {
            job.cancel()
        }
        guard !Task.isCancelled, let snapshot else { return nil }
        let a = snapshot.point(for: rect.origin.coordinate)
        let b = snapshot.point(for: MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate)
        let factor = CGPoint(x: (b.x - a.x) / rect.width, y: (b.y - a.y) / rect.height)
        guard factor.x > 0, factor.y > 0, factor.x.isFinite, factor.y.isFinite else { return nil }
        return Paper(image: snapshot.image, size: size, origin: rect.origin, offset: a, factor: factor)
    }
}
#endif
