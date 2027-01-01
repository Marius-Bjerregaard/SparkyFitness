// Dev builds show "DevSparkyFitness" (or EXPO_DEV_APP_NAME) under the app icon, so the dev and the
// production app can sit side by side on one phone. Only the name people see
// changes: the project, slug and bundle ids keep their values, because the
// Xcode project and several plugins are named after them.
//
// iOS: CFBundleDisplayName. Android: the `app_name` string, which is the
// launcher label. The widgets, watch app and complication get the same name
// from their own `displayName` in targets/*/expo-target.config.js.
import {
  AndroidConfig,
  ConfigPlugin,
  withInfoPlist,
  withStringsXml,
} from 'expo/config-plugins';

// eslint-disable-next-line @typescript-eslint/no-require-imports
const { DEV_APP_NAME } = require('../app.identifiers.js') as {
  DEV_APP_NAME: string;
};

const withDevAppName: ConfigPlugin = (config) => {
  config = withInfoPlist(config, (innerConfig) => {
    innerConfig.modResults.CFBundleDisplayName = DEV_APP_NAME;
    return innerConfig;
  });
  return withStringsXml(config, (innerConfig) => {
    innerConfig.modResults = AndroidConfig.Strings.setStringItem(
      [
        AndroidConfig.Resources.buildResourceItem({
          name: 'app_name',
          value: DEV_APP_NAME,
        }),
      ],
      innerConfig.modResults
    );
    return innerConfig;
  });
};

export default withDevAppName;
