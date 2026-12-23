import rawConfig from "../../config.json";

export interface SiteConfig {
  version: string;
  versionUrl?: string;
  discord: string;
  docs: string;
  ios: {
    directInstall: string;
    downloadIpa: string;
    instructions: string;
  };
  android: {
    download: string;
  };
  windows: {
    download: string;
  };
}

export const siteConfig: SiteConfig = rawConfig;

export function getDownloadFilename(ext: string, version?: string): string {
  const cleanVer = (version || siteConfig.version || "2.04").trim();
  const cleanExt = ext.replace(/^\./, "");
  return cleanExt ? `Aetheric-${cleanVer}.${cleanExt}` : `Aetheric-${cleanVer}`;
}

export function isConfiguredUrl(url: string | undefined): url is string {
  return Boolean(url && url.trim() !== "" && !url.trim().startsWith("#"));
}
