import { appTasks } from '@ohos/hvigor-ohos-plugin';

// Same machine-local signing mechanism as the player repo (task 1.1 there): the
// CYP_SIGN_* variables hold the material, nothing certificate-shaped is tracked.
// scripts/build.ps1 loads signing.local.json into the environment when present;
// with none set the HAP builds unsigned and will not install.
const env: any = (globalThis as any).process?.env ?? {};

const FIELDS: Array<[string, string]> = [
  ['storeFile', env.CYP_SIGN_STORE_FILE || ''],
  ['storePassword', env.CYP_SIGN_STORE_PASSWORD || ''],
  ['keyAlias', env.CYP_SIGN_KEY_ALIAS || ''],
  ['keyPassword', env.CYP_SIGN_KEY_PASSWORD || ''],
  ['profile', env.CYP_SIGN_PROFILE || ''],
  ['certpath', env.CYP_SIGN_CERT_PATH || ''],
];

const missing = FIELDS.filter(([, v]) => !v).map(([k]) => k);
const material: Record<string, string> = {};
FIELDS.forEach(([k, v]) => { material[k] = v; });
material.signAlg = 'SHA256withECDSA';

if (missing.length > 0 && missing.length < FIELDS.length) {
  throw new Error(`CYP_SIGN_* is incomplete — missing ${missing.join(', ')}.`);
}

const signingConfig = missing.length === 0
  ? { type: 'HarmonyOS', material }
  : undefined;

export default {
  system: appTasks,
  plugins: [],
  config: signingConfig ? { ohos: { overrides: { signingConfig } } } : undefined,
}
