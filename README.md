# G2 Relay (iPhone)

A small iPhone app that holds the Bluetooth link to Even Realities G2 glasses and
shows an always-on HUD: time, date, glasses battery and local weather. It talks
to the glasses directly, so Even's app must have its Bluetooth switched off.

Status: first version, December 2026. Linking to the PC (maps, family map) comes next.

## How it's built (no Mac needed)

- Every push runs `.github/workflows/build.yml` on a free GitHub macOS runner:
  - `swift test` checks every message against the bytes of the working PC app;
  - XcodeGen makes the Xcode project from `project.yml`;
  - `xcodebuild` makes an unsigned `G2Relay.ipa`, uploaded as the `G2Relay-ipa` artifact;
  - on `main`, the build is also published as a GitHub release with a SideStore source.
- **Updates on the phone (SideStore):** add this source in SideStore once:
  `https://github.com/Managedgamer/g2-phone-relay/releases/latest/download/source.json`.
  Each new build then shows "Update" in SideStore, and SideStore re-signs the app on the
  phone every 7 days (LocalDevVPN on).
- Or install the `.ipa` with Sideloadly on Windows and a free Apple ID. The install
  lasts 7 days, then has to be refreshed.

## Layout

- `Sources/G2Protocol/`: protobuf, framing (header, CRC-16, fragments) and message builders.
- `App/GlassesLink.swift`: CoreBluetooth; both arms, flow-controlled writes, reconnects.
- `App/Session.swift`: login, heartbeats every 5 s, the HUD page, events.
- `App/KeepAlive.swift`: continuous location, which keeps the app running when locked.
- `App/WeatherService.swift`: Open-Meteo weather for the phone's location.

## Notes

- Without heartbeats the glasses close the page after about 15 s, so the app must
  keep running: leave it in the app switcher, and allow location.
- Service 0x80 is dangerous. Only auth (4), pipe role (5), heartbeat (14) and time
  (128) are ever sent.
