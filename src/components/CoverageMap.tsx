import React, { useMemo } from "react";
import Svg, { Circle, Line, Polyline } from "react-native-svg";

import { PathSample } from "../../modules/splat-scan-capture";
import { colors } from "../theme";

/**
 * Top-down camera path (X-Z plane, ARKit world Y up so we plot the floor
 * plane). Bounding box fitted to the view; start dot green, current dot
 * accent, walking direction drawn as a polyline.
 */
export function CoverageMap({
  path,
  size = 120,
  stroke = colors.textDim,
  live = false,
}: {
  path: PathSample[];
  size?: number;
  stroke?: string;
  live?: boolean;
}) {
  const { points, pad } = useMemo(() => {
    if (path.length === 0) return { points: [], pad: 0 };
    let minX = Infinity, maxX = -Infinity, minZ = Infinity, maxZ = -Infinity;
    for (const p of path) {
      minX = Math.min(minX, p.x); maxX = Math.max(maxX, p.x);
      minZ = Math.min(minZ, p.z); maxZ = Math.max(maxZ, p.z);
    }
    const spanX = Math.max(maxX - minX, 0.4);
    const spanZ = Math.max(maxZ - minZ, 0.4);
    const pad = Math.max(spanX, spanZ) * 0.12;
    minX -= pad; maxX += pad; minZ -= pad; maxZ += pad;
    const w = maxX - minX;
    const h = maxZ - minZ;
    const inner = size - 16;
    const scale = inner / Math.max(w, h);
    const offX = (size - w * scale) / 2;
    const offZ = (size - h * scale) / 2;
    const pts = path.map((p) => ({
      x: offX + (p.x - minX) * scale,
      y: offZ + (p.z - minZ) * scale,
    }));
    return { points: pts, pad };
  }, [path, size]);

  if (points.length === 0) {
    return (
      <Svg width={size} height={size}>
        <Circle cx={size / 2} cy={size / 2} r={2.5} fill={colors.textFaint} />
      </Svg>
    );
  }

  const poly = points.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(" ");
  const start = points[0];
  const end = points[points.length - 1];

  return (
    <Svg width={size} height={size}>
      <Polyline points={poly} fill="none" stroke={stroke} strokeWidth={1.6} strokeLinecap="round" strokeLinejoin="round" />
      <Circle cx={start.x} cy={start.y} r={3.4} fill={colors.green} />
      {live ? (
        <Circle cx={end.x} cy={end.y} r={3.4} fill={colors.accent} />
      ) : (
        <Circle cx={end.x} cy={end.y} r={3.4} fill={colors.text} />
      )}
      {points.length > 1 && !live ? (
        <Line x1={points[points.length - 2].x} y1={points[points.length - 2].y}
          x2={end.x} y2={end.y} stroke={colors.text} strokeWidth={1.6} />
      ) : null}
    </Svg>
  );
}
