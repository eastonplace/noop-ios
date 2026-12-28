#if os(iOS)
    import CoreLocation
    import Foundation

    /// Created on the main actor so delegate callbacks arrive on the same run loop.
    /// Converting CLLocations to plain measurements keeps the persistence boundary Sendable.
    @MainActor final class TrainingLocation: NSObject, @preconcurrency CLLocationManagerDelegate {
        private let manager = CLLocationManager()
        private var enabled = false
        var onPoint: ((TrainingPoint) -> Void)?
        var onMessage: ((String) -> Void)?

        func start(sport: String) {
            manager.delegate = self
            manager.activityType = .fitness
            manager.desiredAccuracy = kCLLocationAccuracyBest
            manager.distanceFilter = sport == "Cycling" ? 5 : 3
            manager.pausesLocationUpdatesAutomatically = false
            manager.showsBackgroundLocationIndicator = true
            let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
            manager.allowsBackgroundLocationUpdates = modes.contains("location")
            enabled = true
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                locationManagerDidChangeAuthorization(manager)
            }
        }

        func stop() {
            enabled = false
            manager.stopUpdatingLocation()
            manager.delegate = nil
            onPoint = nil
            onMessage = nil
        }

        func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
            guard enabled else { return }
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                onMessage?(
                    manager.accuracyAuthorization == .reducedAccuracy
                        ? "Enable precise location to record your route."
                        : "Waiting for a GPS fix…")
                manager.startUpdatingLocation()
            case .denied, .restricted:
                manager.stopUpdatingLocation()
                onMessage?("Route unavailable. Allow location in Settings to record GPS.")
            default: onMessage?("Waiting for location access…")
            }
        }

        func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
            guard enabled else { return }
            for location in locations {
                onPoint?(
                    TrainingPoint(
                        date: location.timestamp, latitude: location.coordinate.latitude,
                        longitude: location.coordinate.longitude, altitude: location.altitude,
                        accuracy: location.horizontalAccuracy, verticalAccuracy: location.verticalAccuracy))
            }
        }

        func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
            if enabled { onMessage?("GPS signal unavailable. Recording continues.") }
        }
    }
#endif
