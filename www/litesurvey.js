var exec = require('cordova/exec');

var LiteSurvey = {
  setSimulationMode: function(sim, success, error) {
    exec(success, error, "LiteSurveyPlugin", "setSimulationMode", [sim]);
  },
    
  startScan: function (success, error) {
    exec(success, error, 'LiteSurveyPlugin', 'startScan', []);
  },

  stopScan: function (success, error) {
    exec(success, error, 'LiteSurveyPlugin', 'stopScan', []);
  },

  startNtrip: function (success, error) {
    exec(success, error, 'LiteSurveyPlugin', 'startNtrip', []);
  },

  stopNtrip: function (success, error) {
    exec(success, error, 'LiteSurveyPlugin', 'stopNtrip', []);
  },

  disconnect: function (success, error) {
    exec(success, error, 'LiteSurveyPlugin', 'disconnect', []);
  },

  /** Accessories currently connected at system level (ExternalAccessory), diagnostics only. */
  getConnectedAccessories: function (success, error) {
    exec(success, error, 'LiteSurveyPlugin', 'getConnectedAccessories', []);
  },

  /** Native counters of the current/last GNSS session, diagnostics only. */
  getDiagnostics: function (success, error) {
    exec(success, error, 'LiteSurveyPlugin', 'getDiagnostics', []);
  },
    
  setNtripConfig: function(config, success, error) {
    exec(success, error, "LiteSurveyPlugin", "setNtripConfig", [config]);
  },

  getNtripConfig: function(success, error) {
    exec(success, error, "LiteSurveyPlugin", "getNtripConfig", []);
  },

  testNtripConnection: function(config, options, success, error) {
    exec(success, error, "LiteSurveyPlugin", "testNtripConnection", [config, options || {}]);
  },
    
  enableSimulation: function (enabled, success, error) {
    exec(success, error, 'LiteSurveyPlugin', 'enableSimulation', [enabled]);
  },

  registerEventListener: function(callback) {
    exec(callback, null, "LiteSurveyPlugin", "registerEventListener", []);
  }
};

module.exports = LiteSurvey;
