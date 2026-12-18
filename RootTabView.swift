import SwiftUI

struct RootTabView: View {
    @EnvironmentObject private var drivingMode: RoaditDrivingMode
    @EnvironmentObject private var voice: RoaditVoiceService
    @EnvironmentObject private var tracker: DriveTracker

    init() {
        let a = UITabBarAppearance()
        a.configureWithDefaultBackground()
        UITabBar.appearance().standardAppearance = a
        UITabBar.appearance().scrollEdgeAppearance = a
    }

    var body: some View {
        TabView {
            HomeView().tabItem { Label("Home", systemImage: "house.fill") }
            HistoryView().tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
            GarageView().tabItem { Label("Garage", systemImage: "car.fill") }
            StatsView().tabItem { Label("Stats", systemImage: "chart.bar.fill") }
            CameraMapView().tabItem { Label("Cameras", systemImage: "video.fill") }
        }
        .tint(Theme.accent)
        // Roadit AI: opens automatically when a drive starts with Roadit on screen, or from Siri,
        // the Live Activity, a notification, or the Home screen button.
        .fullScreenCover(isPresented: $drivingMode.isAssistantPresented) {
            DrivingAssistantView()
                .environmentObject(voice)
                .environmentObject(tracker)
                .environmentObject(drivingMode)
                .preferredColorScheme(.dark)
        }
        .onOpenURL { url in
            // roadit://assistant            -> open the assistant
            // roadit://assistant?listen=1   -> open and start listening (Live Activity "Talk")
            guard url.scheme == "roadit", url.host == "assistant" else { return }
            let listen = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.contains { $0.name == "listen" && $0.value == "1" } ?? false
            drivingMode.openAssistant(listen: listen)
        }
    }
}
