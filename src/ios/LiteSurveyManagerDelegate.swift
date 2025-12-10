import LiteSurvey

protocol LiteSurveyManagerDelegate: AnyObject {
    func deviceDidConnect(_ device: LiteSurveyDeviceInfoModel?)
    func deviceDidDisconnect()
    func didReceiveLocation(_ location: LiteSurveyLocationModel!)
}
