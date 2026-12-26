import { appTasks } from '@ohos/hvigor-ohos-plugin';
import * as fs from 'fs';

// Repository checks build unsigned HAPs. Device builds use the local signing profile.
const SIGNING_FILE = './signing.json';

const buildConfig: Record<string, Object> = {
  system: appTasks,
  plugins: []
};

if (process.env.REMOTE_EVERYTHING_HARMONY_UNSIGNED !== '1' && fs.existsSync(SIGNING_FILE)) {
  buildConfig.config = {
    ohos: {
      overrides: {
        signingConfig: JSON.parse(fs.readFileSync(SIGNING_FILE, 'utf8'))
      }
    }
  };
}

export default buildConfig;
