var exec = require('cordova/exec');

var LiteSurvey = {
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

  /** Accessories currently connected at system level (ExternalAccessory). */
  getConnectedAccessories: function (success, error) {
    exec(success, error, 'LiteSurveyPlugin', 'getConnectedAccessories', []);
  },

  setNtripConfig: function(config, success, error) {
    exec(success, error, "LiteSurveyPlugin", "setNtripConfig", [config]);
  },

  registerEventListener: function(callback) {
    exec(callback, null, "LiteSurveyPlugin", "registerEventListener", []);
  }
};

module.exports = LiteSurvey;
