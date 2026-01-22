import LiteSurvey

protocol LiteSurveyManagerDelegate: AnyObject {
    func deviceDidConnect(_ device: LiteSurveyDeviceInfoModel?)
    func deviceDidDisconnect()
    func didReceiveLocation(_ location: LiteSurveyLocationModel!)
    func ntripConnectionStatusDidChange(_ status: NtripConnectionStatus)
    func ntripConnectionDidFail(_ errorMessage: String)
}
