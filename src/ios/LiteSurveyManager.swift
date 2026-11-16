import Combine
import CoreLocation
import LiteSurvey
import UIKit

/// Thin wrapper around the Woncan LiteSurvey SDK.
///
/// Deliberately contains no business logic of its own: it forwards the SDK delegate
/// callbacks to `LiteSurveyManagerDelegate` and adds diagnostics (log forwarding and
/// counters) so the app can analyse connection behaviour from its own log file.
class LiteSurveyManager: NSObject, ObservableObject, LiteSurveyDeviceDelegate {
    
    @Published var devices: [LiteSurveyDeviceInfoModel] = []
    @Published var selectedDevice: LiteSurveyDeviceInfoModel? = nil
    @Published var status: ScanStatus = .idle
    @Published var locationDescription: String = "No location data"
    @Published var isUsingExternalGNSS: Bool = false
    @Published var isSimulationMode: Bool = false
    @Published var isNtripActive: Bool = false
    @Published var externalGnssEnabled: Bool = false {
        didSet {
            log("info", "externalGnssEnabled changed to \(externalGnssEnabled)")
            if !externalGnssEnabled {
                stopNtrip()
                isUsingExternalGNSS = false
            }
        }
    }

    
    @Published var ntripAccount: NtripAccount = NtripAccount(address: "", port: 0, mountpoint: "", username: "", password: "")
    
    private var liteSurveyInterface: LiteSurveyDeviceInterface?
    private var simulationTimer: Timer?
    weak var delegate: LiteSurveyManagerDelegate?
    private var lastDeviceInfo: LiteSurveyDeviceInfoModel?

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
        log("info", "Initialized, SDK interface created")
        
        ensureInitialNtripConfig()
        loadNtripAccount()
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
    
    // MARK: - Copy initial config from Bundle to Documents (only if missing)
    private func ensureInitialNtripConfig() {
        let filename = "ntrip_config.json"
        guard let docsUrl = getDocumentsDirectory()?.appendingPathComponent(filename) else {
            log("warn", "Documents directory not found")
            return
        }
        
        if !FileManager.default.fileExists(atPath: docsUrl.path) {
            if let bundleUrl = Bundle.main.url(forResource: "ntrip_config", withExtension: "json") {
                do {
                    try FileManager.default.copyItem(at: bundleUrl, to: docsUrl)
                    log("info", "Initial NTRIP config copied from Bundle to Documents")
                } catch {
                    log("error", "Failed to copy config from Bundle: \(error)")
                }
            } else {
                log("debug", "No ntrip_config.json found in Bundle")
            }
        } else {
            log("debug", "NTRIP config already exists in Documents")
        }
    }
    
    // MARK: - Load NTRIP config
    func loadNtripAccount() {
        let filename = "ntrip_config.json"
        guard let url = getDocumentsDirectory()?.appendingPathComponent(filename) else {
            log("warn", "Documents directory not found")
            return
        }
        
        guard FileManager.default.fileExists(atPath: url.path) else {
            log("debug", "No existing NTRIP config found in Documents")
            return
        }
        
        do {
            let data = try Data(contentsOf: url)
            let loadedAccount = try JSONDecoder().decode(NtripAccount.self, from: data)
            self.ntripAccount = loadedAccount
            log("debug", "NTRIP account loaded from Documents: \(describe(loadedAccount))")
        } catch {
            log("error", "Failed to load or decode NTRIP account: \(error)")
        }
    }
    
    // MARK: - Save NTRIP config
    func saveNtripAccount() {
        let filename = "ntrip_config.json"
        guard let url = getDocumentsDirectory()?.appendingPathComponent(filename) else {
            log("warn", "Documents directory not found")
            return
        }
        
        do {
            let data = try JSONEncoder().encode(ntripAccount)
            try data.write(to: url)
            log("debug", "NTRIP account saved: \(describe(ntripAccount))")
        } catch {
            log("error", "Failed to save NTRIP account: \(error)")
        }
    }
    
    private func getDocumentsDirectory() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    /// Account description without the password, safe for log files.
    private func describe(_ account: NtripAccount) -> String {
        return "\(account.address):\(account.port)/\(account.mountpoint) user=\(account.username)"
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
        DispatchQueue.main.async {
            self.isNtripActive = true
        }
        return true
    }
    
    func stopNtrip() {
        ntripStopCount += 1
        log("info", "stopNtrip #\(ntripStopCount) (status=\(status.rawValue), isNtripActive=\(isNtripActive))")
        liteSurveyInterface?.stopNtripConnection()
        DispatchQueue.main.async {
            self.isNtripActive = false
        }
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
        log("info", "startScan requested (status=\(status.rawValue), simulation=\(isSimulationMode))")
        if isSimulationMode {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let fakeDevices = [
                    self.createFakeDevice(named: "FakeLiteSurvey-XYZ"),
                    self.createFakeDevice(named: "FakeLiteSurvey-1234")
                ]
                
                if let first = fakeDevices.first {
                    self.lastDeviceInfo = first
                    self.delegate?.deviceDidConnect(first, deviceInfoCount: 1)
                    self.startFakeLocationUpdates()
                }
            }
        } else {
            DispatchQueue.main.async {
                self.liteSurveyInterface?.startScan()
            }
            status = .scanning
        }
    }
    
    func stopScan() {
        log("info", "stopScan requested (status=\(status.rawValue)) - note: the SDK has no stop API, only local state is reset")
        // Simulation mode only: ending the fake session reports a disconnect. Outside of
        // simulation this must not happen, a cancelled scan never had a session.
        if isSimulationMode || simulationTimer != nil {
            stopFakeScan()
        }
        
        // real mode
        status = .idle
        isUsingExternalGNSS = false
        locationDescription = "No location data"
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
        DispatchQueue.main.async {
            self.status = .connected
            self.isUsingExternalGNSS = true
            
            if self.externalGnssEnabled {
                self.startNtrip();
            }
        }
        delegate?.sdkDeviceDidConnect(connectCount: sdkConnectCount)
    }

    func deviceDidDisconnect() {
        sdkDisconnectCount += 1
        log("info", "SDK deviceDidDisconnect #\(sdkDisconnectCount) after \(elapsedSessionMs()) ms "
            + "(status=\(status.rawValue), isNtripActive=\(isNtripActive), locations=\(locationCount), nmea=\(nmeaCount))")
        DispatchQueue.main.async {
            self.status = .idle
            self.isUsingExternalGNSS = false
            self.selectedDevice = nil
            self.lastDeviceInfo = nil
            self.devices.removeAll()
            self.locationDescription = "No location data"
            
            if self.externalGnssEnabled {
                self.log("info", "External GNSS still enabled -> restarting scan for reconnection")
                self.startScan()
            }
        }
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
        DispatchQueue.main.async {
            self.locationDescription = """
            [\(self.isSimulationMode ? "SIMULATION" : "REAL DEVICE"): \(self.selectedDevice?.productName ?? "Unknown")]
            Lat: \(location.coordinate.latitude)
            Lon: \(location.coordinate.longitude)
            Alt: \(String(format: "%.2f", location.altitude)) m
            Accuracy: ±\(String(format: "%.2f", location.horizontalAccuracy)) m
            """
        }
        delegate?.didReceiveLocation(location)
    }

    func didReceiveDeviceInfo(_ deviceInfo: LiteSurveyDeviceInfoModel!) {
        deviceInfoCount += 1
        log("info", "SDK didReceiveDeviceInfo #\(deviceInfoCount) in this session: "
            + "product=\(deviceInfo.productName), model=\(deviceInfo.deviceModel), id=\(deviceInfo.deviceId), "
            + "serial=\(deviceInfo.serialNumber), firmware=\(deviceInfo.firmwareVersion), hardware=\(deviceInfo.hardwareVersion)")
        DispatchQueue.main.async {
            self.selectedDevice = deviceInfo
            self.lastDeviceInfo = deviceInfo
            self.delegate?.deviceDidConnect(deviceInfo, deviceInfoCount: self.deviceInfoCount)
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
        log("info", "Satellites: \(satelliteInfoList.count) in view, \(usedCount) used in fix "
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
            log("info", "Sat \(LiteSurveyManager.systemName(systemRaw)) \(usedInSystem)/\(satellites.count): "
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
        // Reported every few seconds; only changes of the charge level are worth an INFO line.
        let level = Int(batteryInfo.percentageRemaining)
        let changed = level != lastBatteryLevel
        lastBatteryLevel = level
        log(changed ? "info" : "debug", "Battery: \(batteryInfo.percentageRemaining)% charger=\(batteryInfo.chargerConnected) charging=\(batteryInfo.isCharging)")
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

    // MARK: - Simulation
    private func createFakeDevice(named name: String) -> LiteSurveyDeviceInfoModel {
        let fakeDevice = LiteSurveyDeviceInfoModel()
        fakeDevice.setValue(name, forKey: "productName")
        fakeDevice.setValue("LSG-5840", forKey: "deviceModel")
        fakeDevice.setValue("SIM-\(Int.random(in: 1000...9999))", forKey: "deviceId")
        fakeDevice.setValue("SN-\(Int.random(in: 100000...999999))", forKey: "serialNumber")
        fakeDevice.setValue("1.0.0", forKey: "firmwareVersion")
        fakeDevice.setValue("1.0", forKey: "hardwareVersion")
        return fakeDevice
    }

    private func stopFakeScan() {
        simulationTimer?.invalidate()
        simulationTimer = nil
        deviceDidDisconnect()
    }
    
    private func startFakeLocationUpdates() {
        simulationTimer?.invalidate()
        simulationTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            let fakeCoordinate = CLLocationCoordinate2D(
                latitude: 48.13743 + Double.random(in: -0.0001...0.0001),
                longitude: 11.57549 + Double.random(in: -0.0001...0.0001)
            )
            
            let fakeLocation = LiteSurveyLocationModel(
                coordinate: fakeCoordinate,
                altitude: 520.0 + Double.random(in: -1.0...1.0),
                horizontalAccuracy: 0.3,
                verticalAccuracy: 0.5,
                timestamp: Date()
            )
            
            self.didReceiveLocation(fakeLocation)
        }
    }
}
