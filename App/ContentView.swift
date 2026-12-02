import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var session: Session
    @EnvironmentObject var link: GlassesLink
    @EnvironmentObject var keepAlive: KeepAlive
    @EnvironmentObject var weather: WeatherService
    @AppStorage("clock24") private var clock24 = false
    @AppStorage("imperial") private var imperial = false
    @AppStorage("pcAddress") private var pcAddress = ""
    @AppStorage("pcCode") private var pcCode = ""
    @EnvironmentObject var pcLink: PCLink

    var body: some View {
        NavigationStack {
            List {
                Section("Glasses") {
                    row("Status", session.status)
                    row("Left arm", link.armState[.left] ?? "?")
                    row("Right arm", link.armState[.right] ?? "?")
                    row("Battery", session.battery.map { "\($0)%" } ?? "--")
                    row("Keep-alive", keepAlive.state)
                    row("R1 ring", session.ringStatus)
                }
                Section("On the lens") {
                    ForEach(Array(session.lines.enumerated()), id: \.offset) { _, line in
                        Text(line.isEmpty ? " " : line).font(.system(.body, design: .monospaced))
                    }
                }
                Section {
                    row("Link", pcLink.state)
                    TextField("PC address (e.g. 100.81.58.12)", text: $pcAddress)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("6-digit code shown on the PC", text: $pcCode)
                        .keyboardType(.numberPad)
                    Button("Connect to the PC") {
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        pcLink.start()
                    }
                } header: {
                    Text("PC")
                } footer: {
                    Text(
                        "Run any PC app with --relay and it takes over the glasses through "
                            + "this phone. Use the PC's Tailscale address to reach it from anywhere.")
                }
                Section("Settings") {
                    Toggle("24-hour clock", isOn: $clock24)
                    Toggle("Fahrenheit and mph", isOn: $imperial)
                        .onChange(of: imperial) { _, _ in weather.refresh() }
                    Button("Forget the glasses and search again") { session.forgetGlasses() }
                }
                Section {
                    Button("Copy the log") {
                        UIPasteboard.general.string = session.logLines.joined(separator: "\n")
                    }
                    ForEach(Array(session.logLines.suffix(80).reversed().enumerated()), id: \.offset) {
                        _, line in
                        Text(line).font(.caption.monospaced())
                    }
                } header: {
                    Text("Log (newest first)")
                } footer: {
                    Text(
                        "Keep this app in the app switcher: swiping it away stops the HUD. "
                            + "Turn off Bluetooth for Even's app, and close the PC app, first.")
                }
            }
            .navigationTitle("G2 Relay")
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }
}
