#if os(iOS)
    import MapKit
    import NOOPLogic
    import SwiftUI

    /// An interactive Map is allocated only after a tap on the receipt.
    struct WorkoutRouteMap: View {
        let record: TrainingRecord
        let units: Units
        var focus: Range<Double>?
        var height: CGFloat = 240
        @Environment(\.runStreetMaps) private var streets
        @State private var geometry: WorkoutRouteGeometry?
        @State private var failure: String?
        @State private var expanded = false
        @State private var preparedID: UUID?

        var body: some View {
            Group {
                if preparedID == record.id, let geometry {
                    Button { expanded = true } label: {
                        RunMapPreview(route: geometry, units: units, focus: focus, streets: streets && record.isOutdoorRun)
                            .id(record.id)
                            .frame(height: height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .privacySensitive()
                    .accessibilityLabel("Open route map")
                    .accessibilityHint("View this route with streets from Apple Maps.")
                    .accessibilityValue(geometry.lines.count == 1 ? "One recorded section" : "\(geometry.lines.count) separate sections")
                    .accessibilityIdentifier("workout.route.preview")
                    .fullScreenCover(isPresented: $expanded) {
                        ExpandedRoute(route: geometry, focus: focus).preferredColorScheme(.dark)
                    }
                } else if preparedID == record.id, let failure {
                    Text(failure).font(.subheadline).foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("workout.route.unavailable")
                } else {
                    ProgressView("Drawing route").font(.caption)
                        .frame(maxWidth: .infinity, minHeight: height)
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

        let selection: [[MKMapPoint]]
        init(route: WorkoutRouteGeometry, focus: Range<Double>?) {
            selection = focus.map(route.segment) ?? []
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
                    ForEach(selection.indices, id: \.self) { i in
                        MapPolyline(points: selection[i])
                            .stroke(NOOPInk.strain, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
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
