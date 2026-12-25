import Foundation

/// Values shared across the iOS app; keep in step with Android's BandConstants.kt.
enum NavilConstants {
    /// Must match `package` in band-app/src/manifest.json.
    static let bandPackage = "com.bandnav.nav10"
    /// Names used by earlier builds. Removed only once the current one is confirmed on the band.
    static let oldBandPackages = ["com.bandnav.band", "com.bandnav.band2"]
    /// Same as END_COMMAND in band-app/src/pages/index/index.ux.
    static let bandEndCommand = "bandnav-end"
    /// Must match `versionName` in band-app/src/manifest.json; the build checks it.
    static let bandAppVersion = "1.5.0"
    static let bandAppInstalledKey = "band_app_installed_version"
    static let rpkResourceName = "navil"
    /// Must match the id the watchface was packed with (watchface/navil-json.face).
    static let watchfaceId = "920260001"

    static let mapRefreshMeters = 25.0
    static let mapRefreshHeadingDegrees = 15.0
    static let mapRefreshInterval: TimeInterval = 12

    /// From taking the position to the finished picture on the band; an estimate until measured.
    static let mapDelaySeconds = 2.0
    static let planRefreshInterval: TimeInterval = 15
    static let overviewRefreshInterval: TimeInterval = 60
    static let overviewRefreshMeters = 200.0
    /// The overview takes seconds to send, so not when a turn is this close.
    static let overviewQuietMeters = 200.0

    static let streamIntervalNanoseconds: UInt64 = 1_500_000_000
}
