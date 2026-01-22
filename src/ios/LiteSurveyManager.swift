import Combine
import CoreLocation
import LiteSurvey
import UIKit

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
            print("[LiteSurveyManager] externalGnssEnabled changed to \(externalGnssEnabled)")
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
    
    override init() {
        super.init()
        print("[LiteSurveyManager] Initialized")
        liteSurveyInterface = LiteSurveyDeviceInterface(delegate: self)
        
        ensureInitialNtripConfig()
        loadNtripAccount()
    }
    
    // MARK: - Copy initial config from Bundle to Documents (only if missing)
    private func ensureInitialNtripConfig() {
        let filename = "ntrip_config.json"
        guard let docsUrl = getDocumentsDirectory()?.appendingPathComponent(filename) else {
            print("[LiteSurveyManager] Documents directory not found")
            return
        }
        
        if !FileManager.default.fileExists(atPath: docsUrl.path) {
            if let bundleUrl = Bundle.main.url(forResource: "ntrip_config", withExtension: "json") {
                do {
                    try FileManager.default.copyItem(at: bundleUrl, to: docsUrl)
                    print("[LiteSurveyManager] Initial NTRIP config copied from Bundle to Documents")
                } catch {
                    print("[LiteSurveyManager] Failed to copy config from Bundle: \(error)")
                }
            } else {
                print("[LiteSurveyManager] No ntrip_config.json found in Bundle")
            }
        } else {
            print("[LiteSurveyManager] NTRIP config already exists in Documents")
        }
    }
    
    // MARK: - Load NTRIP config
    func loadNtripAccount() {
        let filename = "ntrip_config.json"
        guard let url = getDocumentsDirectory()?.appendingPathComponent(filename) else {
            print("[LiteSurveyManager] Documents directory not found")
            return
        }
        
        guard FileManager.default.fileExists(atPath: url.path) else {
            print("[LiteSurveyManager] No existing NTRIP config found in Documents")
            return
        }
        
        do {
            let data = try Data(contentsOf: url)
            let loadedAccount = try JSONDecoder().decode(NtripAccount.self, from: data)
            self.ntripAccount = loadedAccount
            print("[LiteSurveyManager] NTRIP account loaded from Documents")
        } catch {
            print("[LiteSurveyManager] Failed to load or decode NTRIP account: \(error)")
        }
    }
    
    // MARK: - Save NTRIP config
    func saveNtripAccount() {
        let filename = "ntrip_config.json"
        guard let url = getDocumentsDirectory()?.appendingPathComponent(filename) else {
            print("[LiteSurveyManager] Documents directory not found")
            return
        }
        
        do {
            let data = try JSONEncoder().encode(ntripAccount)
            try data.write(to: url)
            print("[LiteSurveyManager] NTRIP account saved at \(url.path)")
        } catch {
            print("[LiteSurveyManager] Failed to save NTRIP account: \(error)")
        }
    }
    
    private func getDocumentsDirectory() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }
    
    // MARK: - External GNSS Handling
    
    func startNtrip() {
        print("[LiteSurveyManager] Starting NTRIP connection to \(ntripAccount.address):\(ntripAccount.port)")
        guard !ntripAccount.address.isEmpty else { return }
        let accountModel = ntripAccountModel(from: ntripAccount)
        liteSurveyInterface?.startNtripConnection(accountModel, transmitNmeaPosition: true)
        DispatchQueue.main.async {
            self.isNtripActive = true
        }
    }
    
    func stopNtrip() {
        print("[LiteSurveyManager] Stopping NTRIP connection")
        liteSurveyInterface?.stopNtripConnection()
        DispatchQueue.main.async {
            self.isNtripActive = false
        }
    }

    // MARK: - Disconnect
    func disconnect() {
        print("[LiteSurveyManager] Disconnecting device")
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
        print("[LiteSurveyManager] Starting device scan")
        if isSimulationMode {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let fakeDevices = [
                    self.createFakeDevice(named: "FakeLiteSurvey-XYZ"),
                    self.createFakeDevice(named: "FakeLiteSurvey-1234")
                ]
                
                if let first = fakeDevices.first {
                    self.lastDeviceInfo = first
                    self.delegate?.deviceDidConnect(first)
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
        print("[LiteSurveyManager] Stopping scan")
        // simulation mode
        stopFakeScan()
        
        // real mode
        status = .idle
        isUsingExternalGNSS = false
        locationDescription = "No location data"
    }

    // MARK: - LiteSurveyDeviceDelegate
    func deviceDidConnect() {
        print("[LiteSurveyManager] Device connected")
        DispatchQueue.main.async {
            self.status = .connected
            self.isUsingExternalGNSS = true
            
            if self.externalGnssEnabled {
                self.startNtrip();
            }
        }
    }

    func deviceDidDisconnect() {
        print("[LiteSurveyManager] Device disconnected")
        DispatchQueue.main.async {
            self.status = .idle
            self.isUsingExternalGNSS = false
            self.selectedDevice = nil
            self.lastDeviceInfo = nil
            self.devices.removeAll()
            self.locationDescription = "No location data"
            
            if self.externalGnssEnabled {
                print("[LiteSurveyManager] External GNSS still enabled → restarting scan for reconnection...")
                self.startScan()
            }
        }
        delegate?.deviceDidDisconnect()
    }

    func didReceiveLocation(_ location: LiteSurveyLocationModel!) {
        print("[LiteSurveyManager] Location update: lat \(location.coordinate.latitude), lon \(location.coordinate.longitude)")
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
        print("[LiteSurveyManager] Received device info: \(deviceInfo.productName)")
        DispatchQueue.main.async {
            self.selectedDevice = deviceInfo
            self.lastDeviceInfo = deviceInfo
            self.delegate?.deviceDidConnect(deviceInfo)
        }
    }

    func ntripConnectionStatusDidChange(_ ntripConnectionStatus: NtripConnectionStatus) {
        print("[LiteSurveyManager] NTRIP connection status changed: \(ntripConnectionStatus.rawValue)")
        DispatchQueue.main.async {
            self.delegate?.ntripConnectionStatusDidChange(ntripConnectionStatus)
        }
    }

    func ntripConnectionDidFailWithError(_ errorMessage: String) {
        print("[LiteSurveyManager] NTRIP connection failed: \(errorMessage)")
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
