/**
 * SplatScan design system - native iOS dark, one restrained accent.
 * System font (SF Pro on iOS). No gradients, no glass, no card grids.
 */
export const colors = {
  bg: "#000000",
  surface: "#121214",
  surface2: "#1B1B1E",
  hairline: "#2A2A2E",
  hairlineStrong: "#3A3A40",
  text: "#F2F2F5",
  textDim: "#98989D",
  textFaint: "#636366",
  accent: "#FF9F0A", // iOS dark-mode orange, used sparingly
  red: "#FF453A",
  green: "#30D158",
  yellow: "#FFD60A",
};

export const spacing = {
  xs: 4,
  sm: 8,
  md: 12,
  lg: 16,
  xl: 20,
  xxl: 28,
};

export const type = {
  largeTitle: { fontSize: 34, fontWeight: "700" as const, color: colors.text },
  title: { fontSize: 22, fontWeight: "600" as const, color: colors.text },
  headline: { fontSize: 17, fontWeight: "600" as const, color: colors.text },
  body: { fontSize: 15, color: colors.text },
  callout: { fontSize: 14, color: colors.text },
  caption: { fontSize: 13, color: colors.textDim },
  micro: { fontSize: 11, color: colors.textDim, letterSpacing: 0.6 },
  hud: { fontSize: 12, color: colors.text, fontVariant: ["tabular-nums"] as const },
};

export const radius = { sm: 8, md: 12, lg: 16 };
