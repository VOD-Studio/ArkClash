// Hvigor 把 GitHub 的 x.y.z-beta.N 写成 HarmonyOS 包版本 x.y.z.N。
const BETA_BUNDLE_VERSION = /^((?:0|[1-9]\d?)\.(?:0|[1-9]\d?)\.(?:0|[1-9]\d{0,2}))\.([1-9]|[1-8]\d|9[0-8])$/;

export function releaseVersionFromBundle(version: string): string {
  const beta = BETA_BUNDLE_VERSION.exec(version);
  return beta === null ? version : `${beta[1]}-beta.${beta[2]}`;
}
