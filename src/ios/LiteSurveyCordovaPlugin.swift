import Foundation
import LiteSurvey
import CoreLocation
import ExternalAccessory

@objc(LiteSurveyPlugin)
class LiteSurveyPlugin: CDVPlugin, LiteSurveyManagerDelegate {

    /// Accessory protocol of Woncan LiteSurvey receivers (see UISupportedExternalAccessoryProtocols in plugin.xml).
    private static let woncanProtocol = "com.woncan.data"

    var manager: LiteSurveyManager?
    var eventCallbackId: String?
    private var activeNtripConnectionTests: [String: NtripConnectionTester] = [:]
    private var accessoryObservers: [NSObjectProtocol] = []
    private var scanRequestCount = 0
    /// Log events produced before JS registered its listener; flushed on registerEventListener.
    private var pendingLogEvents: [[String: Any]] = []
    private static let maxPendingLogEvents = 100

    override func pluginInitialize() {
        super.pluginInitialize()
        manager = LiteSurveyManager()
        manager?.delegate = self
        manager?.logHandler = { [weak self] level, message in
            self?.forwardLog(level: level, message: message, source: "LiteSurveyManager")
        }
        registerAccessoryObservers()
        nativeLog("info", "Plugin initialized, connected accessories: \(describeAccessories(connectedAccessories()))")
    }

    deinit {
        accessoryObservers.forEach { NotificationCenter.default.removeObserver($0) }
        EAAccessoryManager.shared().unregisterForLocalNotifications()
    }

    // MARK: - Passive ExternalAccessory observation (diagnostics only, no SDK logic involved)

    private func registerAccessoryObservers() {
        let manager = EAAccessoryManager.shared()
        manager.registerForLocalNotifications()

        let center = NotificationCenter.default
        accessoryObservers.append(center.addObserver(
            forName: .EAAccessoryDidConnect, object: nil, queue: .main
        ) { [weak self] notification in
            self?.handleAccessoryNotification(notification, type: "accessoryConnected")
        })
        accessoryObservers.append(center.addObserver(
            forName: .EAAccessoryDidDisconnect, object: nil, queue: .main
        ) { [weak self] notification in
            self?.handleAccessoryNotification(notification, type: "accessoryDisconnected")
        })
    }

    private func handleAccessoryNotification(_ notification: Notification, type: String) {
        let accessory = notification.userInfo?[EAAccessoryKey] as? EAAccessory
        let isWoncan = accessory?.protocolStrings.contains(LiteSurveyPlugin.woncanProtocol) ?? false
        var payload: [String: Any] = [
            "isWoncan": isWoncan,
            "connectedAccessories": connectedAccessories().map(describe)
        ]
        if let accessory = accessory {
            payload["accessory"] = describe(accessory)
        }
        nativeLog("debug", "System \(type): \(accessory.map(describeAccessory) ?? "<no accessory in notification>") "
            + "woncan=\(isWoncan), now connected: \(describeAccessories(connectedAccessories()))")
        sendEvent(type: type, payload: payload)
    }

    private func connectedAccessories() -> [EAAccessory] {
        return EAAccessoryManager.shared().connectedAccessories
    }

    private func describe(_ accessory: EAAccessory) -> [String: Any] {
        return [
            "connectionID": accessory.connectionID,
            "name": accessory.name,
            "manufacturer": accessory.manufacturer,
            "modelNumber": accessory.modelNumber,
            "serialNumber": accessory.serialNumber,
            "firmwareRevision": accessory.firmwareRevision,
            "hardwareRevision": accessory.hardwareRevision,
            "protocolStrings": accessory.protocolStrings,
            "isConnected": accessory.isConnected,
            "isWoncan": accessory.protocolStrings.contains(LiteSurveyPlugin.woncanProtocol)
        ]
    }

    private func describeAccessory(_ accessory: EAAccessory) -> String {
        return "\(accessory.name) [\(accessory.manufacturer) \(accessory.modelNumber), sn=\(accessory.serialNumber), "
            + "fw=\(accessory.firmwareRevision), hw=\(accessory.hardwareRevision), id=\(accessory.connectionID), "
            + "protocols=\(accessory.protocolStrings.joined(separator: ",")), connected=\(accessory.isConnected)]"
    }

    private func describeAccessories(_ accessories: [EAAccessory]) -> String {
        if accessories.isEmpty {
            return "none"
        }
        return accessories.map(describeAccessory).joined(separator: "; ")
    }

    // MARK: - Logging

    private func nativeLog(_ level: String, _ message: String) {
        forwardLog(level: level, message: message, source: "LiteSurveyPlugin")
    }

    /// Prints natively and forwards the line to JS as a `log` event so it ends up in the app's log file.
    private func forwardLog(level: String, message: String, source: String) {
        if source == "LiteSurveyPlugin" {
            print("[LiteSurveyPlugin][\(level.uppercased())] \(message)")
        }
        let payload: [String: Any] = [
            "level": level,
            "source": source,
            "message": message,
            "timestamp": Date().timeIntervalSince1970 * 1000
        ]
        // SDK delegate callbacks may arrive on background threads; keep the buffer
        // and the callback id access on the main thread.
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.dispatchLogEvent(payload)
            }
            return
        }
        dispatchLogEvent(payload)
    }

    private func dispatchLogEvent(_ payload: [String: Any]) {
        if eventCallbackId == nil {
            if pendingLogEvents.count >= LiteSurveyPlugin.maxPendingLogEvents {
                pendingLogEvents.removeFirst()
            }
            pendingLogEvents.append(payload)
            return
        }
        sendEvent(type: "log", payload: payload)
    }

    // MARK: - Commands

    @objc(setSimulationMode:)
    func setSimulationMode(_ command: CDVInvokedUrlCommand) {
        let sim = command.arguments[0] as? Bool ?? false
        manager?.isSimulationMode = sim

        let result = CDVPluginResult(status: .ok,
                                     messageAs: "Simulation mode set to \(sim)")
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(startScan:)
    func startScan(_ command: CDVInvokedUrlCommand) {
        scanRequestCount += 1
        let accessories = connectedAccessories()
        let woncanConnected = accessories.contains { $0.protocolStrings.contains(LiteSurveyPlugin.woncanProtocol) }
        nativeLog("debug", "startScan #\(scanRequestCount): woncan accessory known to system=\(woncanConnected), "
            + "connected accessories: \(describeAccessories(accessories))")
        manager?.startScan()
        let result = CDVPluginResult(status: .ok,
                                     messageAs: [
                                        "message": "scan started",
                                        "scanRequestCount": scanRequestCount,
                                        "woncanAccessoryConnected": woncanConnected,
                                        "connectedAccessories": accessories.map(describe)
                                     ] as [String: Any])
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(stopScan:)
    func stopScan(_ command: CDVInvokedUrlCommand) {
        manager?.stopScan()
        let result = CDVPluginResult(status: .ok,
                                     messageAs: ["message": "scan stopped"])
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(getConnectedAccessories:)
    func getConnectedAccessories(_ command: CDVInvokedUrlCommand) {
        let result = CDVPluginResult(status: .ok,
                                     messageAs: connectedAccessories().map(describe))
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(getDiagnostics:)
    func getDiagnostics(_ command: CDVInvokedUrlCommand) {
        var diagnostics = manager?.diagnosticsSnapshot ?? [:]
        diagnostics["scanRequestCount"] = scanRequestCount
        diagnostics["connectedAccessories"] = connectedAccessories().map(describe)
        let result = CDVPluginResult(status: .ok, messageAs: diagnostics)
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(setNtripConfig:)
    func setNtripConfig(command: CDVInvokedUrlCommand) {
        if let dict = command.arguments.first as? [String: Any] {
            let config = ntripAccount(from: dict)
            manager?.ntripAccount = config
            manager?.saveNtripAccount()
            self.commandDelegate.send(CDVPluginResult(status: .ok), callbackId: command.callbackId)
        } else {
            self.commandDelegate.send(CDVPluginResult(status: .error, messageAs: "Invalid config"), callbackId: command.callbackId)
        }
    }

    @objc(getNtripConfig:)
    func getNtripConfig(command: CDVInvokedUrlCommand) {
        manager?.loadNtripAccount()
        guard let config = manager?.ntripAccount else {
            self.commandDelegate.send(CDVPluginResult(status: .error, messageAs: "No config"), callbackId: command.callbackId)
            return
        }
        let dict: [String: Any] = [
            "address": config.address,
            "port": config.port,
            "mountpoint": config.mountpoint,
            "username": config.username,
            "password": config.password
        ]
        self.commandDelegate.send(CDVPluginResult(status: .ok, messageAs: dict), callbackId: command.callbackId)
    }

    @objc(startNtrip:)
    func startNtrip(command: CDVInvokedUrlCommand) {
        guard manager?.startNtrip() == true else {
            self.commandDelegate.send(
                CDVPluginResult(status: .error, messageAs: "NTRIP configuration is incomplete"),
                callbackId: command.callbackId
            )
            return
        }
        self.commandDelegate.send(CDVPluginResult(status: .ok), callbackId: command.callbackId)
    }

    @objc(testNtripConnection:)
    func testNtripConnection(command: CDVInvokedUrlCommand) {
        guard let dict = command.arguments.first as? [String: Any] else {
            self.commandDelegate.send(
                CDVPluginResult(status: .error, messageAs: [
                    "ok": false,
                    "stage": "config",
                    "message": "Invalid config"
                ]),
                callbackId: command.callbackId
            )
            return
        }

        let config = ntripAccount(from: dict)
        let options = command.arguments.count > 1 ? command.arguments[1] as? [String: Any] : nil
        let tester = NtripConnectionTester()
        activeNtripConnectionTests[command.callbackId] = tester

        tester.testConnection(config: config, options: options) { [weak self] result, ok in
            guard let self else { return }

            let pluginResult = CDVPluginResult(
                status: ok ? .ok : .error,
                messageAs: result
            )
            self.commandDelegate.send(pluginResult, callbackId: command.callbackId)
            self.activeNtripConnectionTests.removeValue(forKey: command.callbackId)
        }
    }

    @objc(stopNtrip:)
    func stopNtrip(command: CDVInvokedUrlCommand) {
        manager?.stopNtrip()
        self.commandDelegate.send(CDVPluginResult(status: .ok), callbackId: command.callbackId)
    }

    @objc(disconnect:)
    func disconnect(_ command: CDVInvokedUrlCommand) {
        manager?.disconnect()
        let result = CDVPluginResult(status: .ok,
                                     messageAs: ["message": "disconnect called"])
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(enableSimulation:)
    func enableSimulation(_ command: CDVInvokedUrlCommand) {
        let enabled = command.arguments[0] as? Bool ?? false
        manager?.isSimulationMode = enabled
        let result = CDVPluginResult(status: .ok,
                                     messageAs: "Simulation \(enabled)")
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(registerEventListener:)
    func registerEventListener(_ command: CDVInvokedUrlCommand) {
        self.eventCallbackId = command.callbackId

        // Explicit type: the initializer returns an implicitly unwrapped optional with
        // cordova-ios 7 and a non-optional with cordova-ios 8; this compiles with both.
        let keepAliveResult: CDVPluginResult = CDVPluginResult(status: .noResult)
        keepAliveResult.setKeepCallbackAs(true)
        self.commandDelegate.send(keepAliveResult, callbackId: command.callbackId)

        let buffered = pendingLogEvents
        pendingLogEvents.removeAll()
        buffered.forEach { sendEvent(type: "log", payload: $0) }

        nativeLog("debug", "Event listener registered (\(buffered.count) buffered log events flushed), "
            + "connected accessories: \(describeAccessories(connectedAccessories()))")
    }

    // ===== LiteSurveyManagerDelegate =====

    func sdkDeviceDidConnect(connectCount: Int) {
        sendEvent(type: "sdkDeviceConnected", payload: [
            "connectCount": connectCount,
            "connectedAccessories": connectedAccessories().map(describe)
        ])
    }

    func deviceDidConnect(_ device: LiteSurveyDeviceInfoModel?, deviceInfoCount: Int) {
        sendEvent(type: "deviceConnected", payload: [
            "name": device?.productName as Any,
            "serial": device?.serialNumber as Any,
            "model": device?.deviceModel as Any,
            "deviceId": device?.deviceId as Any,
            "firmwareVersion": device?.firmwareVersion as Any,
            "hardwareVersion": device?.hardwareVersion as Any,
            "deviceInfoCount": deviceInfoCount
        ])
    }

    func deviceDidDisconnect(diagnostics: [String: Any]) {
        var payload = diagnostics
        payload["connectedAccessories"] = connectedAccessories().map(describe)
        sendEvent(type: "deviceDisconnected", payload: payload)
    }

    func didReceiveLocation(_ location: LiteSurveyLocationModel!) {
        sendEvent(type: "locationUpdate", payload: [
            "latitude": location.coordinate.latitude,
            "longitude": location.coordinate.longitude,
            "altitude": location.altitude,
            "accuracy": location.horizontalAccuracy,
            "fixStatusCode": location.fixStatus.rawValue,
            "fixStatus": mapFixStatus(location.fixStatus),
            "numSatsInUse": location.numSatsInUse,
            "numSatsInView": location.numSatsInView,
            "refStationId": location.refStationId,
            "diffAgeSeconds": location.diffDataDelaySeconds,
            "hdop": location.hdop,
            "vdop": location.vdop,
            "pdop": location.pdop,
            "wgs84Altitude": location.wgs84Altitude,
            "geoidalSeparation": location.geoidalSeparationMeters
        ])
    }

    func didReceiveSatelliteInfo(_ satellites: [[String: Any]]) {
        sendEvent(type: "satelliteInfo", payload: ["satellites": satellites])
    }

    func didReceiveBatteryInfo(level: Int, chargerConnected: Bool, isCharging: Bool) {
        sendEvent(type: "batteryInfo", payload: [
            "level": level,
            "chargerConnected": chargerConnected,
            "isCharging": isCharging
        ])
    }

    func ntripConnectionStatusDidChange(_ status: NtripConnectionStatus) {
        sendEvent(type: "ntripStatus", payload: [
            "status": mapNtripStatus(status),
            "statusCode": status.rawValue
        ])
    }

    func ntripConnectionDidFail(_ errorMessage: String) {
        sendEvent(type: "ntripError", payload: [
            "status": "failed",
            "message": errorMessage
        ])
    }

    private func sendEvent(type: String, payload: [String: Any]) {
        guard let callbackId = self.eventCallbackId else { return }
        var eventData = payload
        eventData["type"] = type

        let result: CDVPluginResult = CDVPluginResult(status: .ok,
                                                      messageAs: eventData)
        result.setKeepCallbackAs(true)
        self.commandDelegate.send(result, callbackId: callbackId)
    }

    private func mapFixStatus(_ status: GnssFixStatus) -> String {
        switch status.rawValue {
        case 1: return "single"
        case 2: return "dgnss"
        case 4: return "rtk_fixed"
        case 5: return "rtk_float"
        default: return "unknown"
        }
    }

    private func mapNtripStatus(_ status: NtripConnectionStatus) -> String {
        switch status.rawValue {
        case 0: return "success"
        case 1: return "failed"
        case 2: return "socket_closed"
        default: return "unknown"
        }
    }

    private func ntripAccount(from dict: [String: Any]) -> NtripAccount {
        let port = (dict["port"] as? NSNumber)?.intValue ?? (dict["port"] as? Int ?? 0)

        return NtripAccount(
            address: dict["address"] as? String ?? "",
            port: port,
            mountpoint: dict["mountpoint"] as? String ?? "",
            username: dict["username"] as? String ?? "",
            password: dict["password"] as? String ?? ""
        )
    }
}
