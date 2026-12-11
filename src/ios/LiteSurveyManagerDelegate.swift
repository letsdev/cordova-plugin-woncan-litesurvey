#if canImport(LiteSurvey)
import LiteSurvey

protocol LiteSurveyManagerDelegate: AnyObject {
    /// Raw SDK `deviceDidConnect` callback, before any device info is available.
    func sdkDeviceDidConnect(connectCount: Int)
    /// SDK `didReceiveDeviceInfo` callback; `deviceInfoCount` counts deliveries within the current session.
    func deviceDidConnect(_ device: LiteSurveyDeviceInfoModel?, deviceInfoCount: Int)
    func deviceDidDisconnect(diagnostics: [String: Any])
    func didReceiveLocation(_ location: LiteSurveyLocationModel!)
    /// Throttled snapshot of all tracked satellites (system, id, used, azimuth, elevation, signals with C/N0).
    func didReceiveSatelliteInfo(_ satellites: [[String: Any]])
    func didReceiveBatteryInfo(level: Int, chargerConnected: Bool, isCharging: Bool)
    func ntripConnectionStatusDidChange(_ status: NtripConnectionStatus)
    func ntripConnectionDidFail(_ errorMessage: String)
}
#endif
