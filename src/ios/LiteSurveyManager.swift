#if canImport(LiteSurvey)
import Foundation
import LiteSurvey

/// Thin wrapper around the Woncan LiteSurvey SDK.
///
/// Deliberately contains no business logic of its own: it forwards the SDK delegate
/// callbacks to `LiteSurveyManagerDelegate` and adds diagnostics (log forwarding and
/// counters) so the app can analyse connection behaviour from its own log file.
///
/// Only compiled where the SDK is available. The SDK ships a device slice only, so
/// simulator builds get the stub in `LiteSurveyCordovaPlugin.swift` instead.
class LiteSurveyManager: NSObject, LiteSurveyDeviceDelegate {

    private(set) var status: ScanStatus = .idle
    private(set) var isNtripActive = false

    /// Held in memory only. The app hands the access data over on every start; it must
    /// never be written to the Documents directory, which is visible in the Files app.
    var ntripAccount = NtripAccount(address: "", port: 0, mountpoint: "", username: "", password: "")

    private var liteSurveyInterface: LiteSurveyDeviceInterface?
    weak var delegate: LiteSurveyManagerDelegate?

    /// Receives every native log line (level, message) so the plugin can forward it to JS.
    var logHandler: ((String, String) -> Void)?

    // MARK: - Diagnostics counters (reset on every SDK deviceDidConnect)
    private(set) var sdkConnectCount = 0
    private(set) var sdkDisconnectCount = 0
    private(set) var deviceInfoCount = 0
    private(set) var locationCount = 0
    private(set) var nmeaCount = 0
    private(set) var ntripStartCount = 0
    private(set) var ntripStopCount = 0
    private var lastFixStatus: GnssFixStatus = .unknown
    private var lastBatteryLevel: Int = -1
    private var lastSatelliteLogAt: Date?
    private var lastSatelliteEventAt: Date?
    private static let satelliteEventInterval: TimeInterval = 2
    private static let satelliteLogInterval: TimeInterval = 10
    private var sessionStartedAt: Date?
    
    override init() {
        super.init()
        liteSurveyInterface = LiteSurveyDeviceInterface(delegate: self)
        log("debug", "Initialized, SDK interface created")
        removeLegacyNtripConfigFile()
    }

    // MARK: - Logging

    func log(_ level: String, _ message: String) {
        print("[LiteSurveyManager][\(level.uppercased())] \(message)")
        logHandler?(level, message)
    }

    private func elapsedSessionMs() -> Int {
        guard let start = sessionStartedAt else { return -1 }
        return Int(Date().timeIntervalSince(start) * 1000)
    }

    var diagnosticsSnapshot: [String: Any] {
        return [
            "sdkConnectCount": sdkConnectCount,
            "sdkDisconnectCount": sdkDisconnectCount,
            "deviceInfoCount": deviceInfoCount,
            "locationCount": locationCount,
            "nmeaCount": nmeaCount,
            "ntripStartCount": ntripStartCount,
            "ntripStopCount": ntripStopCount,
            "sessionElapsedMs": elapsedSessionMs(),
            "isNtripActive": isNtripActive,
            "status": status.rawValue
        ]
    }
    
    // MARK: - NTRIP account

    /// Plugin versions up to 1.3.2 stored the NTRIP account, including the password, as plain
    /// JSON in the Documents directory. Remove what an earlier version left behind.
    private func removeLegacyNtripConfigFile() {
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ntrip_config.json"),
              FileManager.default.fileExists(atPath: url.path) else {
            return
        }

        do {
            try FileManager.default.removeItem(at: url)
            log("info", "Removed NTRIP config file of an earlier plugin version from the Documents directory")
        } catch {
            log("error", "Failed to remove the NTRIP config file of an earlier plugin version: \(error)")
        }
    }

    /// Caster and mount point only: user name and password never reach a log file.
    private func describe(_ account: NtripAccount) -> String {
        return "\(account.address):\(account.port)/\(account.mountpoint)"
    }
    
    // MARK: - External GNSS Handling
    
    /// Returns false when no request was sent to the SDK (incomplete configuration),
    /// so the caller can report the failure instead of waiting for a status callback.
    @discardableResult
    func startNtrip() -> Bool {
        ntripStartCount += 1
        log("info", "startNtrip #\(ntripStartCount) -> \(describe(ntripAccount)) "
            + "(status=\(status.rawValue), isNtripActive=\(isNtripActive), sessionElapsedMs=\(elapsedSessionMs()))")
        guard !ntripAccount.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            log("warn", "startNtrip ignored: NTRIP address is empty")
            return false
        }
        let accountModel = ntripAccountModel(from: ntripAccount)
        liteSurveyInterface?.startNtripConnection(accountModel, transmitNmeaPosition: true)
        isNtripActive = true
        return true
    }
    
    func stopNtrip() {
        ntripStopCount += 1
        log("info", "stopNtrip #\(ntripStopCount) (status=\(status.rawValue), isNtripActive=\(isNtripActive))")
        liteSurveyInterface?.stopNtripConnection()
        isNtripActive = false
    }

    // MARK: - Disconnect
    func disconnect() {
        log("info", "disconnect requested (status=\(status.rawValue), sessionElapsedMs=\(elapsedSessionMs()))")
        liteSurveyInterface?.disconnect()
    }
    
    private func ntripAccountModel(from account: NtripAccount) -> NtripAccountModel {
        let model = NtripAccountModel()
        model.address = account.address
        model.port = Int32(account.port)
        model.mountpoint = account.mountpoint
        model.username = account.username
        model.password = account.password
        return model
    }
    
    // MARK: - Scan & Connect
    func startScan() {
        log("debug", "startScan requested (status=\(status.rawValue))")
        status = .scanning
        DispatchQueue.main.async {
            self.liteSurveyInterface?.startScan()
        }
    }

    func stopScan() {
        // The SDK has no API to stop a scan; only the local state is reset.
        log("debug", "stopScan requested (status=\(status.rawValue))")
        status = .idle
    }

    // MARK: - LiteSurveyDeviceDelegate
    func deviceDidConnect() {
        sdkConnectCount += 1
        sessionStartedAt = Date()
        deviceInfoCount = 0
        locationCount = 0
        nmeaCount = 0
        lastFixStatus = .unknown
        lastSatelliteLogAt = nil
        lastSatelliteEventAt = nil
        log("info", "SDK deviceDidConnect #\(sdkConnectCount) (previous status=\(status.rawValue))")
        status = .connected
        delegate?.sdkDeviceDidConnect(connectCount: sdkConnectCount)
    }

    func deviceDidDisconnect() {
        sdkDisconnectCount += 1
        log("info", "SDK deviceDidDisconnect #\(sdkDisconnectCount) after \(elapsedSessionMs()) ms "
            + "(status=\(status.rawValue), isNtripActive=\(isNtripActive), locations=\(locationCount), nmea=\(nmeaCount))")
        status = .idle
        delegate?.deviceDidDisconnect(diagnostics: diagnosticsSnapshot)
    }

    func didReceiveLocation(_ location: LiteSurveyLocationModel!) {
        locationCount += 1
        if location.fixStatus != lastFixStatus {
            log("debug", "Fix status changed \(lastFixStatus.rawValue) -> \(location.fixStatus.rawValue) "
                + "at location #\(locationCount), accuracy=\(location.horizontalAccuracy) m, "
                + "satsInUse=\(location.numSatsInUse), diffAge=\(location.diffDataDelaySeconds) s, refStation=\(location.refStationId)")
            lastFixStatus = location.fixStatus
        } else if locationCount == 1 || locationCount % 60 == 0 {
            log("debug", "Location #\(locationCount): fix=\(location.fixStatus.rawValue), accuracy=\(location.horizontalAccuracy) m, "
                + "satsInUse=\(location.numSatsInUse), diffAge=\(location.diffDataDelaySeconds) s")
        }
        delegate?.didReceiveLocation(location)
    }

    func didReceiveDeviceInfo(_ deviceInfo: LiteSurveyDeviceInfoModel!) {
        deviceInfoCount += 1
        // The SDK may deliver the device info several times per session; the first one is the news.
        log(deviceInfoCount == 1 ? "info" : "debug", "SDK didReceiveDeviceInfo #\(deviceInfoCount) in this session: "
            + "product=\(deviceInfo.productName), model=\(deviceInfo.deviceModel), id=\(deviceInfo.deviceId), "
            + "serial=\(deviceInfo.serialNumber), firmware=\(deviceInfo.firmwareVersion), hardware=\(deviceInfo.hardwareVersion)")
        let count = deviceInfoCount
        DispatchQueue.main.async {
            self.delegate?.deviceDidConnect(deviceInfo, deviceInfoCount: count)
        }
    }

    func didReceiveNmeaMessage(_ nmeaMessage: String!) {
        nmeaCount += 1
        if nmeaCount == 1 || nmeaCount % 500 == 0 {
            log("debug", "NMEA message #\(nmeaCount) received (sessionElapsedMs=\(elapsedSessionMs()))")
        }
    }

    func didReceiveSatelliteInfo(_ satelliteInfoList: [SatelliteInfoModel]) {
        // Reported about once per second; a snapshot every few seconds is enough to judge signal quality.
        let now = Date()
        if lastSatelliteEventAt == nil || now.timeIntervalSince(lastSatelliteEventAt!) >= LiteSurveyManager.satelliteEventInterval {
            lastSatelliteEventAt = now
            let satellites: [[String: Any]] = satelliteInfoList.map { satellite in
                let signals: [[String: Any]] = (satellite.signalList as? [SignalInfoModel] ?? []).map {
                    ["id": Int($0.gsvSignalId), "name": $0.signalName, "cn0": Double($0.cn0DbHz)]
                }
                return [
                    "system": LiteSurveyManager.systemName(satellite.system.rawValue),
                    "id": Int(satellite.satelliteId),
                    "used": satellite.usedInFix,
                    "azimuth": Double(satellite.azimuthDegrees),
                    "elevation": Double(satellite.elevationDegrees),
                    "signals": signals
                ]
            }
            DispatchQueue.main.async {
                self.delegate?.didReceiveSatelliteInfo(satellites)
            }
        }
        if let last = lastSatelliteLogAt, now.timeIntervalSince(last) < LiteSurveyManager.satelliteLogInterval {
            return
        }
        lastSatelliteLogAt = now

        let usedCount = satelliteInfoList.filter { $0.usedInFix }.count
        log("debug", "Satellites: \(satelliteInfoList.count) in view, \(usedCount) used in fix "
            + "(fix=\(lastFixStatus.rawValue), sessionElapsedMs=\(elapsedSessionMs()))")

        // One line per constellation: id, '*' if used in fix, azimuth/elevation, C/N0 in dBHz per signal.
        let grouped = Dictionary(grouping: satelliteInfoList, by: { $0.system.rawValue })
        for systemRaw in grouped.keys.sorted() {
            guard let satellites = grouped[systemRaw] else { continue }
            let entries = satellites
                .sorted { $0.satelliteId < $1.satelliteId }
                .map { satellite -> String in
                    let signals = (satellite.signalList as? [SignalInfoModel] ?? [])
                        .map { "\($0.signalName.isEmpty ? "sig\($0.gsvSignalId)" : $0.signalName)=\(String(format: "%.0f", $0.cn0DbHz))" }
                        .joined(separator: ",")
                    return "\(satellite.satelliteId)\(satellite.usedInFix ? "*" : "") "
                        + "az\(String(format: "%.0f", satellite.azimuthDegrees)) "
                        + "el\(String(format: "%.0f", satellite.elevationDegrees)) [\(signals)]"
                }
            let usedInSystem = satellites.filter { $0.usedInFix }.count
            log("debug", "Sat \(LiteSurveyManager.systemName(systemRaw)) \(usedInSystem)/\(satellites.count): "
                + entries.joined(separator: "; "))
        }
    }

    private static func systemName(_ rawValue: UInt) -> String {
        // Order as declared in SatelliteInfoModel.h (GnssSystem).
        switch rawValue {
        case 0: return "GPS"
        case 1: return "GLO"
        case 2: return "GAL"
        case 3: return "QZSS"
        case 4: return "BDS"
        default: return "SYS\(rawValue)"
        }
    }

    func didReceiveBatteryInfo(_ batteryInfo: BatteryInfoModel!) {
        // Reported every few seconds; only changes of the charge level are logged at all.
        let level = Int(batteryInfo.percentageRemaining)
        let changed = level != lastBatteryLevel
        lastBatteryLevel = level
        if changed {
            log("debug", "Battery: \(batteryInfo.percentageRemaining)% charger=\(batteryInfo.chargerConnected) charging=\(batteryInfo.isCharging)")
        }
        let chargerConnected = batteryInfo.chargerConnected
        let isCharging = batteryInfo.isCharging
        DispatchQueue.main.async {
            self.delegate?.didReceiveBatteryInfo(level: level, chargerConnected: chargerConnected, isCharging: isCharging)
        }
    }

    func ntripConnectionStatusDidChange(_ ntripConnectionStatus: NtripConnectionStatus) {
        log("debug", "SDK ntripConnectionStatusDidChange: \(ntripConnectionStatus.rawValue) "
            + "(sessionElapsedMs=\(elapsedSessionMs()), ntripStarts=\(ntripStartCount), ntripStops=\(ntripStopCount))")
        DispatchQueue.main.async {
            self.delegate?.ntripConnectionStatusDidChange(ntripConnectionStatus)
        }
    }

    func ntripConnectionDidFailWithError(_ errorMessage: String) {
        log("error", "SDK ntripConnectionDidFailWithError: \(errorMessage) (sessionElapsedMs=\(elapsedSessionMs()))")
        DispatchQueue.main.async {
            self.delegate?.ntripConnectionDidFail(errorMessage)
        }
    }
}
#endif
