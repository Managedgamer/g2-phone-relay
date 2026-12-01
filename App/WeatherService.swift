// Weather for the HUD's bottom line from Open-Meteo (free, no key), using the
// phone's own location. Only the rounded coordinates are sent. A port of
// apps/weather.py, trimmed to the current conditions.

import CoreLocation
import Foundation

final class WeatherService: ObservableObject {
    @Published private(set) var line = "Weather: waiting for location"
    var log: (String) -> Void = { print($0) }

    private var lastFetch = Date.distantPast
    private var lastLocation: CLLocation?
    private var imperial: Bool { UserDefaults.standard.bool(forKey: "imperial") }

    static let codes: [Int: String] = [
        0: "Clear", 1: "Mostly clear", 2: "Partly cloudy", 3: "Cloudy", 45: "Fog", 48: "Fog",
        51: "Drizzle", 53: "Drizzle", 55: "Drizzle", 56: "Freezing drizzle", 57: "Freezing drizzle",
        61: "Light rain", 63: "Rain", 65: "Heavy rain", 66: "Freezing rain", 67: "Freezing rain",
        71: "Light snow", 73: "Snow", 75: "Heavy snow", 77: "Snow grains", 80: "Showers",
        81: "Showers", 82: "Heavy showers", 85: "Snow showers", 86: "Snow showers",
        95: "Thunderstorm", 96: "Thunderstorm", 99: "Thunderstorm",
    ]

    /// Called with every location update; fetches at most every 15 minutes.
    func update(for location: CLLocation) {
        lastLocation = location
        guard Date().timeIntervalSince(lastFetch) > 15 * 60 else { return }
        fetch()
    }

    func refresh() {
        lastFetch = .distantPast
        if let lastLocation { update(for: lastLocation) }
    }

    private func fetch() {
        guard let location = lastLocation else { return }
        lastFetch = Date()
        var parts = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        parts.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.2f", location.coordinate.latitude)),
            URLQueryItem(
                name: "longitude", value: String(format: "%.2f", location.coordinate.longitude)),
            URLQueryItem(
                name: "current", value: "temperature_2m,apparent_temperature,weather_code,wind_speed_10m"),
            URLQueryItem(name: "temperature_unit", value: imperial ? "fahrenheit" : "celsius"),
            URLQueryItem(name: "wind_speed_unit", value: imperial ? "mph" : "kmh"),
        ]
        let windUnit = imperial ? "mph" : "km/h"
        URLSession.shared.dataTask(with: parts.url!) { [weak self] data, _, error in
            let text: String
            if let data, let reply = try? JSONDecoder().decode(Reply.self, from: data) {
                let now = reply.current
                var pieces = ["\(Self.codes[now.weather_code] ?? "Weather") \(Int(now.temperature_2m.rounded()))°"]
                if let feels = now.apparent_temperature, abs(feels - now.temperature_2m) >= 2 {
                    pieces.append("feels \(Int(feels.rounded()))°")
                }
                if let wind = now.wind_speed_10m { pieces.append("wind \(Int(wind.rounded())) \(windUnit)") }
                text = pieces.joined(separator: "   ")
            } else {
                text = "Weather: no connection"
                DispatchQueue.main.async { self?.log("Weather failed: \(error?.localizedDescription ?? "bad reply")") }
            }
            DispatchQueue.main.async { self?.line = text }
        }.resume()
    }

    private struct Reply: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let apparent_temperature: Double?
            let weather_code: Int
            let wind_speed_10m: Double?
        }
        let current: Current
    }
}
