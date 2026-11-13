import Foundation
import Network

final class NtripConnectionTester {
    private struct Endpoint {
        let host: String
        let port: UInt16
        let useTLS: Bool
    }

    private struct Options {
        let timeoutMs: Int
        let sendGga: Bool
        let ggaSentence: String?
        let latitude: Double
        let longitude: Double
        let altitude: Double
    }

    private let queue = DispatchQueue(label: "net.letsdev.litesurvey.ntriptester")
    private var connection: NWConnection?
    private var timeoutWorkItem: DispatchWorkItem?
    private var completion: (([String: Any], Bool) -> Void)?

    private var requestData = Data()
    private var pendingGgaData: Data?
    private var headersBuffer = Data()
    private var headersParsed = false
    private var requestSent = false
    private var didComplete = false
    private var bytesReceived = 0
    private var acceptedWorkItem: DispatchWorkItem?

    /// How long to wait for correction bytes once the caster has accepted the request.
    /// The login is what the test is about; a caster that accepts but stays silent
    /// (e.g. a VRS mount point without a usable rover position) still counts as reachable.
    private static let streamGraceMs = 3000

    func testConnection(
        config: NtripAccount,
        options: [String: Any]?,
        completion: @escaping ([String: Any], Bool) -> Void
    ) {
        self.completion = completion

        let normalizedAddress = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedMountpoint = config.mountpoint.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalizedAddress.isEmpty else {
            finish(stage: "config", message: "NTRIP server address is missing", ok: false)
            return
        }

        guard config.port > 0 && config.port <= 65535 else {
            finish(stage: "config", message: "NTRIP server port is invalid", ok: false)
            return
        }

        guard !normalizedMountpoint.isEmpty else {
            finish(stage: "config", message: "NTRIP mountpoint is missing", ok: false)
            return
        }

        guard let endpoint = parseEndpoint(address: normalizedAddress, fallbackPort: config.port) else {
            finish(stage: "config", message: "NTRIP server address could not be parsed", ok: false)
            return
        }

        let normalizedOptions = normalizeOptions(options)
        requestData = buildRequestData(config: config)

        if normalizedOptions.sendGga {
            let ggaSentence = normalizedOptions.ggaSentence?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sentence = (ggaSentence?.isEmpty == false)
                ? ggaSentence!
                : buildGgaSentence(
                    latitude: normalizedOptions.latitude,
                    longitude: normalizedOptions.longitude,
                    altitude: normalizedOptions.altitude
                )
            pendingGgaData = Data(ensureLineTermination(sentence).utf8)
        }

        let parameters = endpoint.useTLS ? NWParameters.tls : NWParameters.tcp
        let host = NWEndpoint.Host(endpoint.host)
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else {
            finish(stage: "config", message: "NTRIP server port is invalid", ok: false)
            return
        }

        let connection = NWConnection(host: host, port: port, using: parameters)
        self.connection = connection

        scheduleTimeout(timeoutMs: normalizedOptions.timeoutMs)

        connection.stateUpdateHandler = { [weak self] state in
            self?.handleConnectionState(state)
        }
        connection.start(queue: queue)
    }

    private func normalizeOptions(_ rawOptions: [String: Any]?) -> Options {
        let timeoutMs = max(1000, (rawOptions?["timeoutMs"] as? NSNumber)?.intValue ?? 8000)
        let sendGga = (rawOptions?["sendGga"] as? Bool) ?? false
        let ggaSentence = rawOptions?["ggaSentence"] as? String
        let latitude = (rawOptions?["latitude"] as? NSNumber)?.doubleValue ?? 48.13743
        let longitude = (rawOptions?["longitude"] as? NSNumber)?.doubleValue ?? 11.57549
        let altitude = (rawOptions?["altitude"] as? NSNumber)?.doubleValue ?? 520.0

        return Options(
            timeoutMs: timeoutMs,
            sendGga: sendGga,
            ggaSentence: ggaSentence,
            latitude: latitude,
            longitude: longitude,
            altitude: altitude
        )
    }

    private func parseEndpoint(address: String, fallbackPort: Int) -> Endpoint? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let addressWithScheme = trimmed.contains("://") ? trimmed : "ntrip://\(trimmed)"
        guard let components = URLComponents(string: addressWithScheme), let host = components.host, !host.isEmpty else {
            return nil
        }

        let port = components.port ?? fallbackPort
        guard port > 0 && port <= 65535 else {
            return nil
        }

        let scheme = components.scheme?.lowercased() ?? ""
        let useTLS = scheme == "https" || scheme == "tls" || scheme == "ntrips"

        return Endpoint(
            host: host,
            port: UInt16(port),
            useTLS: useTLS
        )
    }

    private func buildRequestData(config: NtripAccount) -> Data {
        let mountpoint = normalizedMountpoint(config.mountpoint)
        var requestLines = [
            "GET \(mountpoint) HTTP/1.0",
            "User-Agent: NTRIP GIS2go/1.0",
            "Accept: */*",
            "Ntrip-Version: Ntrip/2.0"
        ]

        let username = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = config.password
        if !username.isEmpty || !password.isEmpty {
            let credentials = "\(username):\(password)"
            let token = Data(credentials.utf8).base64EncodedString()
            requestLines.append("Authorization: Basic \(token)")
        }

        requestLines.append("")
        requestLines.append("")

        return Data(requestLines.joined(separator: "\r\n").utf8)
    }

    private func normalizedMountpoint(_ mountpoint: String) -> String {
        let trimmed = mountpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
    }

    private func handleConnectionState(_ state: NWConnection.State) {
        switch state {
        case .ready:
            sendRequestIfNeeded()
        case .failed(let error):
            finish(stage: "socket", message: "NTRIP socket failed: \(error.localizedDescription)", ok: false)
        case .waiting:
            break
        case .cancelled:
            if !didComplete {
                finish(stage: "socket", message: "NTRIP socket was cancelled", ok: false)
            }
        default:
            break
        }
    }

    private func sendRequestIfNeeded() {
        guard !requestSent, let connection else {
            return
        }

        requestSent = true
        connection.send(content: requestData, completion: .contentProcessed { [weak self] error in
            guard let self else {
                return
            }

            if let error {
                self.finish(stage: "socket", message: "Failed to send NTRIP request: \(error.localizedDescription)", ok: false)
                return
            }

            self.receiveNextChunk()
        })
    }

    private func receiveNextChunk() {
        guard let connection else {
            finish(stage: "socket", message: "NTRIP socket is not available", ok: false)
            return
        }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else {
                return
            }

            if let error {
                self.finish(stage: "socket", message: "Failed while reading NTRIP response: \(error.localizedDescription)", ok: false)
                return
            }

            if let data, !data.isEmpty {
                self.processReceivedData(data)
                if self.didComplete {
                    return
                }
            }

            if isComplete {
                self.finish(
                    stage: self.headersParsed ? "stream" : "socket",
                    message: self.headersParsed
                        ? "NTRIP connection closed before correction bytes were received"
                        : "NTRIP socket closed before a complete response was received",
                    ok: false
                )
                return
            }

            self.receiveNextChunk()
        }
    }

    private func processReceivedData(_ data: Data) {
        if headersParsed {
            bytesReceived += data.count
            finish(
                stage: "stream",
                message: "NTRIP connection succeeded",
                ok: true,
                extra: ["bytesReceived": bytesReceived]
            )
            return
        }

        headersBuffer.append(data)

        // NTRIP 1.0 casters answer with a single status line ("ICY 200 OK\r\n") and start the
        // binary stream right after it; only HTTP-style answers end their header with an empty line.
        let isIcyResponse = headersBuffer.starts(with: Data("ICY".utf8))
        let separator = Data((isIcyResponse ? "\r\n" : "\r\n\r\n").utf8)
        guard let separatorRange = headersBuffer.range(of: separator) else {
            return
        }

        let headerData = headersBuffer.subdata(in: headersBuffer.startIndex..<separatorRange.lowerBound)
        var bodyStartIndex = separatorRange.upperBound
        if isIcyResponse {
            // Some casters still send the empty line; it is not part of the stream.
            let extraLineBreak = Data("\r\n".utf8)
            if headersBuffer.count >= bodyStartIndex + extraLineBreak.count,
               headersBuffer.subdata(in: bodyStartIndex..<(bodyStartIndex + extraLineBreak.count)) == extraLineBreak {
                bodyStartIndex += extraLineBreak.count
            }
        }
        let bodyData = headersBuffer.count > bodyStartIndex
            ? headersBuffer.subdata(in: bodyStartIndex..<headersBuffer.endIndex)
            : Data()

        let headerText = String(data: headerData, encoding: .utf8)
            ?? String(data: headerData, encoding: .ascii)
            ?? ""

        headersParsed = true

        let evaluation = evaluateHeaderResponse(headerText, bodyData: bodyData)
        guard evaluation.ok else {
            finish(stage: evaluation.stage, message: evaluation.message, ok: false)
            return
        }

        if let pendingGgaData {
            sendGga(pendingGgaData)
            self.pendingGgaData = nil
        }

        if !bodyData.isEmpty {
            bytesReceived += bodyData.count
            finish(
                stage: "stream",
                message: evaluation.message,
                ok: true,
                extra: ["bytesReceived": bytesReceived]
            )
            return
        }

        // Accepted by the caster. Give the stream a moment to start, then report success either way.
        let workItem = DispatchWorkItem { [weak self] in
            self?.finish(
                stage: "accepted",
                message: "NTRIP caster accepted the request",
                ok: true,
                extra: ["bytesReceived": 0]
            )
        }
        acceptedWorkItem = workItem
        queue.asyncAfter(deadline: .now() + .milliseconds(NtripConnectionTester.streamGraceMs), execute: workItem)
    }

    private func evaluateHeaderResponse(_ headerText: String, bodyData: Data) -> (ok: Bool, stage: String, message: String) {
        let lines = headerText.components(separatedBy: "\r\n")
        let statusLine = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let upperStatusLine = statusLine.uppercased()
        let bodyPreview = String(data: bodyData.prefix(256), encoding: .utf8)?.uppercased() ?? ""

        if upperStatusLine.contains("SOURCETABLE") || bodyPreview.contains("SOURCETABLE") {
            return (false, "mountpoint", "NTRIP caster returned a sourcetable instead of the requested mountpoint stream")
        }

        if upperStatusLine.hasPrefix("ICY 200") || upperStatusLine.contains(" 200 ") {
            return (true, "stream", "NTRIP connection succeeded")
        }

        if upperStatusLine.contains("401") || upperStatusLine.contains("403") {
            return (false, "auth", "NTRIP authentication failed")
        }

        if upperStatusLine.contains("404") {
            return (false, "mountpoint", "NTRIP mountpoint was not found")
        }

        if !statusLine.isEmpty {
            return (false, classifyFailureStage(statusLine), "NTRIP connection failed: \(statusLine)")
        }

        return (false, "unknown", "NTRIP response could not be interpreted")
    }

    private func classifyFailureStage(_ statusLine: String) -> String {
        let uppercased = statusLine.uppercased()
        if uppercased.contains("401") || uppercased.contains("403") {
            return "auth"
        }
        if uppercased.contains("404") || uppercased.contains("SOURCETABLE") {
            return "mountpoint"
        }
        return "unknown"
    }

    private func sendGga(_ ggaData: Data) {
        guard let connection else {
            finish(stage: "gga", message: "NTRIP GGA could not be sent because the socket is unavailable", ok: false)
            return
        }

        connection.send(content: ggaData, completion: .contentProcessed { [weak self] error in
            if let error {
                self?.finish(stage: "gga", message: "Failed to send synthetic GGA: \(error.localizedDescription)", ok: false)
            }
        })
    }

    private func scheduleTimeout(timeoutMs: Int) {
        let workItem = DispatchWorkItem { [weak self] in
            self?.finish(stage: "timeout", message: "Timed out while waiting for NTRIP response", ok: false)
        }
        timeoutWorkItem = workItem
        queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs), execute: workItem)
    }

    private func finish(
        stage: String,
        message: String,
        ok: Bool,
        extra: [String: Any] = [:]
    ) {
        guard !didComplete else {
            return
        }

        didComplete = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        acceptedWorkItem?.cancel()
        acceptedWorkItem = nil
        connection?.cancel()

        var result: [String: Any] = [
            "ok": ok,
            "stage": stage,
            "message": message
        ]

        for (key, value) in extra {
            result[key] = value
        }

        completion?(result, ok)
        completion = nil
    }

    private func buildGgaSentence(latitude: Double, longitude: Double, altitude: Double) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HHmmss"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let utcTime = formatter.string(from: Date()) + ".00"

        let lat = formatCoordinate(latitude, isLatitude: true)
        let lon = formatCoordinate(longitude, isLatitude: false)
        let payload = String(
            format: "GPGGA,%@,%@,%@,%@,%@,1,12,1.0,%.1f,M,0.0,M,,",
            utcTime,
            lat.value,
            lat.direction,
            lon.value,
            lon.direction,
            altitude
        )
        let checksum = payload.utf8.reduce(0, { $0 ^ $1 })

        return String(format: "$%@*%02X", payload, checksum)
    }

    private func formatCoordinate(_ coordinate: Double, isLatitude: Bool) -> (value: String, direction: String) {
        let absolute = abs(coordinate)
        let degrees = Int(absolute)
        let minutes = (absolute - Double(degrees)) * 60.0
        let direction: String

        if isLatitude {
            direction = coordinate >= 0 ? "N" : "S"
            return (String(format: "%02d%07.4f", degrees, minutes), direction)
        }

        direction = coordinate >= 0 ? "E" : "W"
        return (String(format: "%03d%07.4f", degrees, minutes), direction)
    }

    private func ensureLineTermination(_ sentence: String) -> String {
        sentence.hasSuffix("\r\n") ? sentence : sentence + "\r\n"
    }
}
