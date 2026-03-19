import Foundation
import LiteSurvey
import CoreLocation

@objc(LiteSurveyPlugin)
class LiteSurveyPlugin: CDVPlugin, LiteSurveyManagerDelegate {

    var manager: LiteSurveyManager?
    var eventCallbackId: String?
    private var activeNtripConnectionTests: [String: NtripConnectionTester] = [:]

    override func pluginInitialize() {
        super.pluginInitialize()
        print("[LiteSurveyPlugin] Initialized")
        manager = LiteSurveyManager()
        manager?.delegate = self
    }

    @objc(setSimulationMode:)
    func setSimulationMode(_ command: CDVInvokedUrlCommand) {
        let sim = command.arguments[0] as? Bool ?? false
        manager?.isSimulationMode = sim

        let result = CDVPluginResult(status: CDVCommandStatus_OK,
                                     messageAs: "Simulation mode set to \(sim)")
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(startScan:)
    func startScan(_ command: CDVInvokedUrlCommand) {
        manager?.startScan()
        let result = CDVPluginResult(status: CDVCommandStatus_OK,
                                     messageAs: ["message": "scan started"])
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(stopScan:)
    func stopScan(_ command: CDVInvokedUrlCommand) {
        manager?.stopScan()
        let result = CDVPluginResult(status: CDVCommandStatus_OK,
                                     messageAs: ["message": "scan stopped"])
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
        manager?.startNtrip()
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
        let result = CDVPluginResult(status: CDVCommandStatus_OK,
                                     messageAs: ["message": "disconnect called"])
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(enableSimulation:)
    func enableSimulation(_ command: CDVInvokedUrlCommand) {
        let enabled = command.arguments[0] as? Bool ?? false
        manager?.isSimulationMode = enabled
        let result = CDVPluginResult(status: CDVCommandStatus_OK,
                                     messageAs: "Simulation \(enabled)")
        self.commandDelegate.send(result, callbackId: command.callbackId)
    }

    @objc(registerEventListener:)
    func registerEventListener(_ command: CDVInvokedUrlCommand) {
        print("[LiteSurveyPlugin] Event listener registered")
        self.eventCallbackId = command.callbackId

        let keepAliveResult = CDVPluginResult(status: CDVCommandStatus_NO_RESULT)
        keepAliveResult?.setKeepCallbackAs(true)
        self.commandDelegate.send(keepAliveResult, callbackId: command.callbackId)
    }

    // ===== LiteSurveyManagerDelegate =====

    func deviceDidConnect(_ device: LiteSurveyDeviceInfoModel?) {
        print("[LiteSurveyPlugin] deviceDidConnect -> sending event to JS")
        sendEvent(type: "deviceConnected", payload: [
            "name": device?.productName as Any,
            "serial": device?.serialNumber as Any
        ])
    }

    func deviceDidDisconnect() {
        sendEvent(type: "deviceDisconnected", payload: [:])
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

        let result = CDVPluginResult(status: CDVCommandStatus_OK,
                                     messageAs: eventData)
        result?.setKeepCallbackAs(true)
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
