#if os(iOS)
    import MapKit
    import SwiftUI

    /// The receipt draws a local trace. Only an explicit tap creates a street map.
    struct WorkoutRouteMap: View {
        let record: TrainingRecord
        let units: Units
        @State private var geometry: WorkoutRouteGeometry?
        @State private var failure: String?
        @State private var expanded = false
        @State private var preparedID: UUID?

        var body: some View {
            Group {
                if preparedID == record.id, let geometry {
                    Button { expanded = true } label: {
                        RouteDrawing(route: geometry, units: units)
                            .frame(height: 190)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .privacySensitive()
                    .accessibilityLabel("Open route map")
                    .accessibilityValue(geometry.lines.count == 1 ? "One recorded section" : "\(geometry.lines.count) separate sections")
                    .accessibilityIdentifier("workout.route.preview")
                    .fullScreenCover(isPresented: $expanded) {
                        ExpandedRoute(route: geometry).preferredColorScheme(.dark)
                    }
                } else if preparedID == record.id, let failure {
                    Text(failure).font(.subheadline).foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("workout.route.unavailable")
                } else {
                    ProgressView("Drawing route").font(.caption)
                        .frame(maxWidth: .infinity, minHeight: 190)
                }
            }
            .task(id: record.id) {
                guard preparedID != record.id else { return }
                expanded = false
                preparedID = nil
                geometry = nil
                failure = nil
                do {
                    let prepared = try await Self.prepare(record)
                    try Task.checkCancellation()
                    geometry = prepared
                } catch is CancellationError {
                    return
                } catch WorkoutRouteGeometry.Failure.fragmented {
                    failure = "Too many separate GPS sections to display this route."
                } catch TrainingRouteExport.Failure.invalid {
                    failure = "The GPS times don’t match this workout."
                } catch {
                    failure = "Not enough consecutive GPS points to draw a route."
                }
                preparedID = record.id
            }
        }

        nonisolated private static func prepare(_ record: TrainingRecord) async throws -> WorkoutRouteGeometry {
            try WorkoutRouteGeometry(record)
        }
    }

    private struct RouteDrawing: View {
        let route: WorkoutRouteGeometry
        let units: Units
        @Environment(\.dynamicTypeSize) private var type

        var body: some View {
            Canvas(rendersAsynchronously: true) { context, size in
                let frame = CGRect(x: 16, y: 14, width: max(1, size.width - 32), height: max(1, size.height - 48))
                let fit = route.fit(in: frame, units: units)
                let step = fit.scaleWidth
                var grid = Path()
                for x in stride(from: frame.midX.truncatingRemainder(dividingBy: step), to: size.width, by: step) {
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: size.height - 25))
                }
                for y in stride(from: frame.midY.truncatingRemainder(dividingBy: step), to: size.height - 25, by: step) {
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(.white.opacity(0.105)), lineWidth: 0.65)

                var course = Path()
                for line in route.lines {
                    course.move(to: fit.point(line[0]))
                    for fix in line.dropFirst() { course.addLine(to: fit.point(fix)) }
                }
                context.stroke(course, with: .color(.white),
                               style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
                let start = fit.point(route.start)
                let finish = fit.point(route.finish)
                if let ring = context.resolveSymbol(id: 0) { context.draw(ring, at: start) }
                if let square = context.resolveSymbol(id: 1) { context.draw(square, at: finish) }

                if !type.isAccessibilitySize {
                    let y = size.height - 9
                    var bar = Path()
                    bar.move(to: CGPoint(x: 1, y: y - 5))
                    bar.addLine(to: CGPoint(x: 1, y: y))
                    bar.addLine(to: CGPoint(x: step + 1, y: y))
                    bar.addLine(to: CGPoint(x: step + 1, y: y - 5))
                    context.stroke(bar, with: .color(Ink.secondary), lineWidth: 1)
                    context.draw(Text(fit.scaleText).font(.caption2).foregroundColor(Ink.secondary),
                                 at: CGPoint(x: step + 8, y: y - 2), anchor: .leading)
                }
            } symbols: {
                RouteMark(start: true).tag(0)
                RouteMark(start: false).tag(1)
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white).frame(width: 22, height: 22)
            }
            .background(.black)
        }
    }

    /// On a closed course the finish square nests inside the start ring.
    private struct RouteMark: View {
        let start: Bool
        var body: some View {
            if start {
                Circle().fill(.black).strokeBorder(.white, lineWidth: 2.5)
                    .frame(width: 18, height: 18).padding(1.5).background(.black, in: Circle())
            } else {
                Rectangle().fill(.white).frame(width: 8, height: 8)
                    .padding(1.5).background(.black)
            }
        }
    }

    private struct ExpandedRoute: View {
        let route: WorkoutRouteGeometry
        @Environment(\.dismiss) private var dismiss
        @Environment(\.scenePhase) private var phase
        @State private var camera: MapCameraPosition

        init(route: WorkoutRouteGeometry) {
            self.route = route
            _camera = State(initialValue: .rect(route.cameraRect))
        }

        var body: some View {
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: {
                        Text("Done").frame(minWidth: 44, minHeight: 48).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("workout.route.close")
                    Spacer()
                    Button { camera = .rect(route.cameraRect) } label: {
                        Text("Fit route").frame(minHeight: 48).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("workout.route.fit")
                }
                .font(.body.weight(.medium)).buttonStyle(.plain).padding(.horizontal, 20)
                Map(position: $camera) {
                    ForEach(route.lines.indices, id: \.self) { i in
                        MapPolyline(points: route.lines[i])
                            .stroke(.black.opacity(0.75), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                        MapPolyline(points: route.lines[i])
                            .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    }
                    if route.start.x == route.finish.x && route.start.y == route.finish.y {
                        Annotation("Start and finish", coordinate: route.start.coordinate) {
                            ZStack {
                                RouteMark(start: true)
                                RouteMark(start: false)
                            }
                        }.annotationTitles(.hidden)
                    } else {
                        Annotation("Start", coordinate: route.start.coordinate) {
                            RouteMark(start: true)
                        }.annotationTitles(.hidden)
                        Annotation("Finish", coordinate: route.finish.coordinate) {
                            RouteMark(start: false).zIndex(1)
                        }.annotationTitles(.hidden)
                    }
                }
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
                .mapControls {
                    MapScaleView()
                    MapCompass()
                }
                .privacySensitive()
                .opacity(phase == .active ? 1 : 0)
                .accessibilityIdentifier("workout.route.map")
                HStack(spacing: 8) {
                    RouteMark(start: true)
                    Text("Start").padding(.trailing, 12)
                    RouteMark(start: false)
                    Text("Finish")
                }
                .font(.subheadline).padding(.vertical, 14)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Circle marks the start. Square marks the finish.")
            }
            .background(.black)
            .accessibilityAction(.escape) { dismiss() }
        }
    }
#endif
