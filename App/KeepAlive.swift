// Keeps the app running with the phone locked, using a continuous location
// session (the one way iOS allows; see reports/Free iPhone Bluetooth app options.md).
// Without it, iOS pauses the app, the 5-second heartbeats stop, and the glasses
// close the HUD after ~15 s. The location also feeds the weather line.

import CoreLocation
import Foundation

final class KeepAlive: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var state = "off"
    var onLocation: ((CLLocation) -> Void)?
    var log: (String) -> Void = { print($0) }

    private let manager = CLLocationManager()
    private var backgroundSession: CLBackgroundActivitySession?

    func start() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 100
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .other
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()  // continues in didChangeAuthorization
        default:
            begin()
        }
    }

    private func begin() {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
            if backgroundSession == nil { backgroundSession = CLBackgroundActivitySession() }
            manager.startUpdatingLocation()
            state = "on (keeps the app running when locked)"
            log("Location keep-alive on")
        case .denied, .restricted:
            state = "denied: the HUD will stop when the phone locks"
            log("Location denied: turn it on in Settings > G2 Relay > Location")
        default:
            break
        }
    }

    /// Precise GPS while the PC runs a driving trip: every fix, navigation accuracy.
    /// Otherwise the battery-friendly 100 m setting the keep-alive needs.
    func setPrecise(_ precise: Bool) {
        manager.desiredAccuracy = precise ? kCLLocationAccuracyBestForNavigation : kCLLocationAccuracyHundredMeters
        manager.distanceFilter = precise ? kCLDistanceFilterNone : 100
        manager.activityType = precise ? .automotiveNavigation : .other
        log(precise ? "GPS: precise (navigation)" : "GPS: battery saver")
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        begin()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let last = locations.last { onLocation?(last) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        log("Location error: \(error.localizedDescription)")
    }
}
