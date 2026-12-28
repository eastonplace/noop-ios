import AppIntents

struct NOOPShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ReadNOOPDayIntent(), phrases: ["Read my \(.applicationName) summary", "Get \(\.$reading) in \(.applicationName)"],
                    shortTitle: "Daily Reading", systemImageName: "chart.xyaxis.line")
        AppShortcut(intent: OpenNOOPIntent(), phrases: ["Open \(\.$destination) in \(.applicationName)"],
                    shortTitle: "Open in NOOP", systemImageName: "arrow.up.right.square")
        AppShortcut(intent: AskLocalCoachIntent(), phrases: ["Ask \(.applicationName) Coach"],
                    shortTitle: "Ask Coach", systemImageName: "bubble.left.and.text.bubble.right")
        AppShortcut(intent: LocalCoachPlanIntent(), phrases: ["Plan a Lift in \(.applicationName)"],
                    shortTitle: "Plan a Lift", systemImageName: "dumbbell")
        AppShortcut(intent: LocalCoachMorningIntent(), phrases: ["Morning outlook in \(.applicationName)"],
                    shortTitle: "Morning Outlook", systemImageName: "sunrise")
        AppShortcut(intent: LocalCoachEveningIntent(), phrases: ["Evening review in \(.applicationName)"],
                    shortTitle: "Evening Review", systemImageName: "sunset")
        AppShortcut(intent: LocalCoachWeeklyIntent(), phrases: ["Weekly review in \(.applicationName)"],
                    shortTitle: "Weekly Review", systemImageName: "calendar")
        AppShortcut(intent: SyncStrapIntent(),
                    phrases: ["Sync my strap in \(.applicationName)", "Sync my \(.applicationName) strap", "Sync \(.applicationName)"],
                    shortTitle: "Sync WHOOP", systemImageName: "arrow.triangle.2.circlepath")
        AppShortcut(intent: BuzzStrapIntent(),
                    phrases: ["Buzz my strap with \(.applicationName)", "Buzz my \(.applicationName) strap"],
                    shortTitle: "Buzz WHOOP", systemImageName: "waveform")
        AppShortcut(intent: MarkMomentIntent(), phrases: ["Mark a moment in \(.applicationName)"],
                    shortTitle: "Mark a Moment", systemImageName: "bookmark")
    }
}
