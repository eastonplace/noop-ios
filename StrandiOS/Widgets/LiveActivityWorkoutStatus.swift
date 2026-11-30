#if os(iOS)
/// Cheap workout-presence seam used by the Live Activity controller.
///
/// `StrandiOSApp` already passes the expensive workout projection as an autoclosure. Reading only the
/// optional session's presence here lets the controller react to Start/Finish immediately without forcing
/// calories, zones, and trace reconstruction on every heart-rate callback. The optional explicit argument
/// on `LiveActivityController.update` remains available for tests and future call-site decoupling.
@MainActor
enum LiveActivityWorkoutStatus {
    static var isActive: Bool { AppModel.shared?.activeWorkout != nil }
}
#endif

/// A radio interruption is not the end of a workout. Keep its timer and expose missing HR.
enum WorkoutLiveActivityVisibility {
    static func shouldRemainVisible(enabled: Bool, connected: Bool, workoutIsActive: Bool) -> Bool {
        enabled && (connected || workoutIsActive)
    }
}

/// Picks the visible card without changing the underlying recording session.
enum LiveActivityBannerPolicy {
    enum Mode: Equatable { case hidden, heartRate, workout }

    static func mode(connected: Bool, workoutIsActive: Bool,
                     heartRateEnabled: Bool, workoutEnabled: Bool) -> Mode {
        if workoutIsActive && workoutEnabled { return .workout }
        if connected && heartRateEnabled { return .heartRate }
        return .hidden
    }
}
