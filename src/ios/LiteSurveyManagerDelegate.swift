import LiteSurvey

protocol LiteSurveyManagerDelegate: AnyObject {
    func didConnectDevice(_ device: LiteSurveyDeviceInfoModel!)
    func didDisconnectDevice(_ device: LiteSurveyDeviceInfoModel!)
    func didReceiveLocation(_ location: LiteSurveyLocationModel!)
}
