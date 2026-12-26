// The app accepts payments but does not issue cards for Google Wallet.
// Avoid resolving the private TapAndPay SDK from the optional issuing module.
const { withProjectBuildGradle, withDangerousMod } = require('expo/config-plugins');
const fs = require('node:fs');
const path = require('node:path');
module.exports = config => withProjectBuildGradle(withDangerousMod(config, ['android', async mod => {
  const file = path.join(mod.modRequest.platformProjectRoot, 'app', 'proguard-rules.pro');
  const rule = '-dontwarn com.stripe.android.pushProvisioning.**';
  if (!fs.readFileSync(file, 'utf8').includes(rule)) fs.appendFileSync(file, '\n' + rule + '\n');
  return mod;
}]), result => {
  const gradle = result.modResults;
  if (!gradle.contents.includes('play-services-tapandpay')) {
    gradle.contents += `
subprojects { sub ->
    if (sub.name == "stripe_stripe-react-native") {
        sub.configurations.configureEach {
            exclude group: "com.google.android.gms", module: "play-services-tapandpay"
        }
    }
}
`;
  }
  return result;
});
