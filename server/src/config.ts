import path from "node:path";

export type Config = {
  host: string;
  port: number;
  gatewayPrefix: string;
  dataDir: string;
  publicOrigin: string;
  trustProxy: boolean | string | string[];
  cookieSecure: boolean;
  maxUploadBytes: number;
  maxMessageBytes: number;
  maxStorageBytes: number;
  sessionDays: number;
  webSessionDays: number;
  rateLimitMax: number;
  staticDir?: string;
};

function integer(name: string, fallback: number): number {
  const value = process.env[name];
  if (value == null || value === "") return fallback;
  const parsed = Number(value);
  if (!Number.isSafeInteger(parsed) || parsed < 1) {
    throw new Error(`${name} must be a positive integer`);
  }
  return parsed;
}

function trustProxySetting(value: string | undefined): boolean | string {
  if (value == null || value === "" || value === "0" || value === "false") {
    return false;
  }
  if (value === "1" || value === "true") return "loopback";
  return value;
}

function gatewayPrefixSetting(value: string | undefined): string {
  const prefix = (value ?? "").trim().replace(/\/+$/, "");
  if (prefix && !/^\/app\/[a-zA-Z0-9_-]+(?:\/[a-zA-Z0-9_-]+)*$/.test(prefix)) {
    throw new Error("GATEWAY_PREFIX must be empty or start with /app/");
  }
  return prefix;
}

export function loadConfig(overrides: Partial<Config> = {}): Config {
  const dataDir = path.resolve(
    overrides.dataDir ?? process.env.DATA_DIR ?? path.resolve(process.cwd(), "data"),
  );
  return {
    host: overrides.host ?? process.env.HOST ?? "127.0.0.1",
    port: overrides.port ?? integer("PORT", 2501),
    gatewayPrefix: gatewayPrefixSetting(
      overrides.gatewayPrefix ?? process.env.GATEWAY_PREFIX,
    ),
    dataDir,
    publicOrigin:
      overrides.publicOrigin ?? process.env.PUBLIC_ORIGIN ?? "http://127.0.0.1:2501",
    trustProxy:
      overrides.trustProxy ??
      trustProxySetting(process.env.TRUST_PROXY),
    cookieSecure:
      overrides.cookieSecure ??
      (process.env.COOKIE_SECURE === "1" || process.env.COOKIE_SECURE === "true"),
    maxUploadBytes: overrides.maxUploadBytes ?? integer("MAX_UPLOAD_BYTES", 50 * 1024 * 1024),
    maxMessageBytes:
      overrides.maxMessageBytes ?? integer("MAX_MESSAGE_BYTES", 200 * 1024 * 1024),
    maxStorageBytes:
      overrides.maxStorageBytes ?? integer("MAX_STORAGE_BYTES", 10 * 1024 * 1024 * 1024),
    sessionDays: overrides.sessionDays ?? integer("SESSION_DAYS", 30),
    webSessionDays:
      overrides.webSessionDays ?? integer("WEB_SESSION_DAYS", 36_500),
    rateLimitMax: overrides.rateLimitMax ?? integer("RATE_LIMIT_MAX", 120),
    staticDir:
      overrides.staticDir ??
      (process.env.STATIC_DIR ? path.resolve(process.env.STATIC_DIR) : undefined),
  };
}

