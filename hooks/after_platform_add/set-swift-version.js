const path = require('path');
const fs = require('fs');

const projectRoot = path.resolve(__dirname, '../../../../');
const buildXcconfigPath = path.join(projectRoot, 'platforms/ios/cordova/build.xcconfig');

const dir = path.dirname(buildXcconfigPath);
if (!fs.existsSync(dir)) {
  fs.mkdirSync(dir, { recursive: true });
}

const content = 'SWIFT_VERSION = 5.0\n';

fs.appendFileSync(buildXcconfigPath, content);

console.log(`build.xcconfig was updated in ${buildXcconfigPath}`);
