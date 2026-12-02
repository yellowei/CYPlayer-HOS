import { appTasks } from '@ohos/hvigor-ohos-plugin';

// Signing is machine-local (task 1.1) — nothing certificate-shaped is tracked;
// see the header of build-profile.json5 and docs/integration.md «签名配置».
//
// Mechanism: the project hvigorfile's exported `config` object is loaded into the
// project node (hvigor core: `parseConfig(node, hvigorfile.default.config)`), and
// hvigor-ohos-plugin reads `ohos.overrides.signingConfig` out of it
// (AbstractProjectPlugin.initGlobalData -> projectOhosConfigManager ->
// SignUtil.getSigningConfig).  There the override's material wins over whatever
// build-profile.json5 says, and it is used wholesale when a product names no
// signingConfig — which is this project's case, so the profile stays clean and no
// tracked file has to be rewritten to sign a build.
//
// Nothing set -> `config` is undefined -> hvigor skips signing.  That is the right
// default: a HAR does not need it, and every machine without keys still builds.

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
// Fixed, not configurable: the hvigorfile schema's enum has exactly one value
// (hvigor-ohos-plugin res/schemas/hvigorfile-configuration/project-schema.json).
material.signAlg = 'SHA256withECDSA';

if (missing.length > 0 && missing.length < FIELDS.length) {
  // Half-configured is a mistake worth hearing about: silently building unsigned
  // produces a HAP that installs nowhere, and the failure looks like a device bug.
  throw new Error(
    `CYP_SIGN_* is incomplete — missing ${missing.join(', ')}. ` +
    `Set all of CYP_SIGN_STORE_FILE, CYP_SIGN_STORE_PASSWORD, CYP_SIGN_KEY_ALIAS, ` +
    `CYP_SIGN_KEY_PASSWORD, CYP_SIGN_PROFILE, CYP_SIGN_CERT_PATH (or none of them).`
  );
}

// Shape is not free-form: `config.ohos` is validated against that same schema, which
// allows only {material, type} inside signingConfig (no `name` — hvigor merges the
// profile's name over the override) and pins signAlg to the single enum value.
const signingConfig = missing.length === 0
  ? { type: 'HarmonyOS', material }
  : undefined;

export default {
  system: appTasks,
  plugins: [],
  config: signingConfig ? { ohos: { overrides: { signingConfig } } } : undefined,
}
