import SwiftUI

@main
struct G2RelayApp: App {
    @StateObject private var session = Session()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(session)
                .environmentObject(session.link)
                .environmentObject(session.keepAlive)
                .environmentObject(session.weather)
                .environmentObject(session.pc)
        }
    }
}
