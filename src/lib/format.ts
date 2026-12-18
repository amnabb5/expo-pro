export function formatBytes(bytes: number): string {
  if (!bytes || bytes <= 0) return "0 MB";
  const units = ["B", "KB", "MB", "GB", "TB"];
  let v = bytes;
  let u = 0;
  while (v >= 1024 && u < units.length - 1) {
    v /= 1024;
    u++;
  }
  return `${v >= 100 || u === 0 ? Math.round(v) : v.toFixed(1)} ${units[u]}`;
}

export function formatDuration(ms: number): string {
  if (!ms || ms <= 0) return "0:00";
  const s = Math.floor(ms / 1000);
  const m = Math.floor(s / 60);
  const r = s % 60;
  return `${m}:${String(r).padStart(2, "0")}`;
}

export function formatDate(epochMs: number): string {
  if (!epochMs) return "";
  const d = new Date(epochMs);
  return d.toLocaleDateString("en-US", { month: "short", day: "numeric" }) +
    " " + d.toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" });
}

export function trackingLabel(t: string): string {
  switch (t) {
    case "normal": return "Tracking normal";
    case "initializing": return "Initializing";
    case "excessive-motion": return "Excessive motion";
    case "insufficient-features": return "Low texture";
    case "relocalizing": return "Relocalizing";
    case "not-available": return "Tracking lost";
    case "limited": return "Tracking limited";
    default: return t;
  }
}

export function thermalLabel(t: string): string {
  switch (t) {
    case "nominal": return "Cool";
    case "fair": return "Warm";
    case "serious": return "Hot";
    case "critical": return "Critical";
    default: return t;
  }
}
