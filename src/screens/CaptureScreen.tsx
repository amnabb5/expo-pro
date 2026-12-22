import React, { useCallback, useEffect, useRef, useState } from "react";
import { Alert, Pressable, StyleSheet, Text, View } from "react-native";
import { activateKeepAwakeAsync, deactivateKeepAwake } from "expo-keep-awake";
import * as Haptics from "expo-haptics";

import {
  CaptureEvent,
  CaptureMode,
  PathSample,
  SplatScanPreviewView,
} from "../../modules/splat-scan-capture";
import { CoverageMap } from "../components/CoverageMap";
import { IconThermal, IconWarn, IconX } from "../components/Icons";
import { Spinner } from "../components/ui";
import { useNav } from "../Navigator";
import { capture, useCaptureEvent } from "../lib/native";
import { formatBytes, formatDuration, thermalLabel, trackingLabel } from "../lib/format";
import { colors, radius, spacing } from "../theme";

export function CaptureScreen() {
  const nav = useNav();
  const [mode, setMode] = useState<CaptureMode>("wide");
  const [ready, setReady] = useState<"loading" | "ok" | "denied" | "error">("loading");
  const [errorMsg, setErrorMsg] = useState("");
  const [recording, setRecording] = useState(false);
  const [stopping, setStopping] = useState(false);
  const [ev, setEv] = useState<CaptureEvent | null>(null);
  const [path, setPath] = useState<PathSample[]>([]);
  const [warning, setWarning] = useState<string | null>(null);
  const warnTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const recordingRef = useRef(false);
  const modeRef = useRef<CaptureMode>("wide");
  modeRef.current = mode;

  useEffect(() => {
    activateKeepAwakeAsync().catch(() => {});
    return () => {
      deactivateKeepAwake();
    };
  }, []);

  useEffect(() => {
    let cancelled = false;
    setReady("loading");
    setErrorMsg("");
    setEv(null);
    setPath([]);
    (async () => {
      try {
        const perms = await capture.requestPermissions();
        if (cancelled) return;
        if (!perms.camera) {
          setReady("denied");
          return;
        }
        await capture.preparePreview(mode);
        if (!cancelled) setReady("ok");
      } catch (e: any) {
        if (!cancelled) {
          setReady("error");
          setErrorMsg(String(e?.message ?? e));
        }
      }
    })();
    return () => {
      cancelled = true;
      if (!recordingRef.current) {
        capture.stopPreview().catch(() => {});
      }
    };
  }, [mode]);

  useCaptureEvent(
    useCallback((e: CaptureEvent) => {
      setEv(e);
      if (e.path.length > 0) {
        setPath((p) => [...p.slice(-800), ...e.path]);
      }
      if (e.warning) {
        setWarning(e.warning);
        if (warnTimer.current) clearTimeout(warnTimer.current);
        warnTimer.current = setTimeout(() => setWarning(null), 4000);
      }
    }, [])
  );

  const onRecord = useCallback(async () => {
    if (recordingRef.current) {
      recordingRef.current = false;
      setStopping(true);
      Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success);
      try {
        const info = await capture.stopCapture();
        nav.replaceTop("review", { review: { id: info.id as string } }, "present");
      } catch (e: any) {
        Alert.alert("Stop failed", String(e?.message ?? e));
      } finally {
        setStopping(false);
        setRecording(false);
      }
      return;
    }
    try {
      Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
      await capture.startCapture({ mode: modeRef.current, depthStride: 1 });
      recordingRef.current = true;
      setRecording(true);
    } catch (e: any) {
      Haptics.notificationAsync(Haptics.NotificationFeedbackType.Error);
      Alert.alert("Cannot start", String(e?.message ?? e));
    }
  }, [nav]);

  const onBack = useCallback(() => {
    if (recordingRef.current) {
      Alert.alert("Recording", "Stop the recording before leaving this screen?", [
        { text: "Keep recording", style: "cancel" },
        {
          text: "Stop & save",
          style: "destructive",
          onPress: () => {
            recordingRef.current = false;
            capture
              .stopCapture()
              .catch(() => {})
              .finally(() => nav.pop());
          },
        },
      ]);
      return;
    }
    nav.pop();
  }, [nav]);

  const fps = ev ? Math.round(ev.fps) : 0;
  const depthFps = ev ? Math.round(ev.depthFps) : 0;
  const thermalTone =
    !ev || ev.thermal === "nominal" ? colors.textDim : ev.thermal === "fair" ? colors.yellow : colors.red;
  const hot = ev ? ev.thermal === "fair" || ev.thermal === "serious" || ev.thermal === "critical" : false;

  return (
    <View style={styles.root}>
      {ready === "ok" ? (
        <SplatScanPreviewView style={StyleSheet.absoluteFill} mode={mode} />
      ) : null}

      {/* scrim for HUD legibility */}
      <View style={styles.topScrim} pointerEvents="none" />

      {/* top HUD */}
      <View style={styles.hudTop} pointerEvents="box-none">
        <View style={styles.hudRow}>
          <Pressable onPress={onBack} style={styles.hudPillBtn} hitSlop={10}>
            <IconX size={18} color={colors.text} />
          </Pressable>
          <Text style={styles.timer}>
            {recording
              ? formatDuration(ev?.elapsedMs ?? 0)
              : ready === "loading"
                ? "Starting camera"
                : "Ready"}
          </Text>
          <View style={[styles.hudPillBtn, { backgroundColor: "transparent" }]}>
            {hot ? <IconThermal size={18} color={thermalTone} /> : null}
          </View>
        </View>
        <Text style={styles.hudLine}>
          {mode === "ultrawide"
            ? `${fps} fps   0.5x 4K   IMU 100 Hz`
            : `${fps} fps   1920x1440   depth ${depthFps} fps`}
        </Text>
        <Text style={styles.hudSub}>
          {[
            mode === "ultrawide" ? "Orientation poses" : ev ? trackingLabel(ev.tracking) : null,
            mode === "wide" && ev && ev.depthFps > 0 ? "LiDAR on" : null,
            mode === "ultrawide" ? "No LiDAR" : null,
            ev ? thermalLabel(ev.thermal) : null,
            ev ? `${formatBytes(ev.freeBytes)} free` : null,
          ]
            .filter(Boolean)
            .join("  ·  ")}
        </Text>
        {!recording ? (
          <View style={styles.modeRow}>
            {(
              [
                { id: "wide", label: "1x LiDAR" },
                { id: "ultrawide", label: "0.5x + IMU" },
              ] as const
            ).map((opt) => (
              <Pressable
                key={opt.id}
                onPress={() => {
                  if (mode !== opt.id) {
                    Haptics.selectionAsync().catch(() => {});
                    setMode(opt.id);
                  }
                }}
                style={[styles.modePill, mode === opt.id && styles.modePillActive]}
              >
                <Text style={[styles.modeText, mode === opt.id && styles.modeTextActive]}>
                  {opt.label}
                </Text>
              </Pressable>
            ))}
          </View>
        ) : null}
      </View>

      {/* permission / error states */}
      {ready !== "ok" ? (
        <View style={styles.center}>
          {ready === "loading" ? <Spinner /> : null}
          {ready === "denied" ? (
            <>
              <IconWarn size={28} color={colors.yellow} />
              <Text style={styles.centerTitle}>Camera access needed</Text>
              <Text style={styles.centerBody}>
                SplatScan uses the camera, LiDAR and ARKit to capture the scene. Enable camera access in
                Settings, then try again.
              </Text>
            </>
          ) : null}
          {ready === "error" ? (
            <>
              <IconWarn size={28} color={colors.red} />
              <Text style={styles.centerTitle}>Capture unavailable</Text>
              <Text style={styles.centerBody}>{errorMsg}</Text>
            </>
          ) : null}
        </View>
      ) : null}

      {/* warning toast */}
      {warning ? (
        <View style={styles.warning}>
          <IconWarn size={14} color={colors.yellow} />
          <Text style={styles.warningText}>{warning}</Text>
        </View>
      ) : null}

      {/* bottom controls */}
      <View style={styles.bottom} pointerEvents="box-none">
        <View style={styles.minimap}>
          <CoverageMap path={path} size={104} live />
        </View>
        <View style={styles.recordCol}>
          <Text style={styles.frames}>{recording && ev ? `${ev.frameCount} frames` : " "}</Text>
          <Pressable
            onPress={onRecord}
            disabled={stopping || ready !== "ok"}
            hitSlop={14}
            style={({ pressed }) => [styles.recordBtn, pressed && { opacity: 0.8 }]}
          >
            <View style={[styles.recordRing, recording && styles.recordRingRec]} />
            <View
              style={[
                styles.recordInner,
                recording && styles.recordInnerRec,
                stopping && { opacity: 0.5 },
              ]}
            />
          </Pressable>
        </View>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: "#000" },
  topScrim: {
    position: "absolute",
    top: 0,
    left: 0,
    right: 0,
    height: 170,
    backgroundColor: "rgba(0,0,0,0.42)",
  },
  hudTop: { paddingHorizontal: spacing.lg, marginTop: spacing.sm },
  hudRow: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
  },
  hudPillBtn: {
    width: 34,
    height: 34,
    borderRadius: 17,
    backgroundColor: "rgba(20,20,22,0.82)",
    alignItems: "center",
    justifyContent: "center",
  },
  timer: {
    color: colors.text,
    fontSize: 17,
    fontWeight: "600",
    fontVariant: ["tabular-nums"],
  },
  hudLine: {
    color: colors.text,
    fontSize: 12,
    fontVariant: ["tabular-nums"],
    textAlign: "center",
    marginTop: spacing.md,
    letterSpacing: 0.4,
  },
  hudSub: {
    color: colors.textDim,
    fontSize: 12,
    textAlign: "center",
    marginTop: 3,
  },
  center: {
    flex: 1,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 40,
    gap: 10,
  },
  centerTitle: { color: colors.text, fontSize: 17, fontWeight: "600", marginTop: spacing.sm },
  centerBody: { color: colors.textDim, fontSize: 14, textAlign: "center", lineHeight: 20 },
  warning: {
    position: "absolute",
    top: 158,
    alignSelf: "center",
    flexDirection: "row",
    alignItems: "center",
    gap: 7,
    backgroundColor: "rgba(20,20,22,0.92)",
    borderRadius: radius.sm,
    paddingHorizontal: 12,
    paddingVertical: 7,
    borderWidth: StyleSheet.hairlineWidth,
    borderColor: colors.hairline,
  },
  warningText: { color: colors.text, fontSize: 13 },
  bottom: {
    position: "absolute",
    left: 0,
    right: 0,
    bottom: 0,
    flexDirection: "row",
    alignItems: "flex-end",
    paddingHorizontal: spacing.lg,
    paddingBottom: 36,
  },
  minimap: {
    backgroundColor: "rgba(14,14,16,0.72)",
    borderRadius: radius.md,
    borderWidth: StyleSheet.hairlineWidth,
    borderColor: colors.hairline,
    padding: 6,
  },
  recordCol: {
    flex: 1,
    alignItems: "center",
    paddingBottom: 2,
  },
  frames: {
    color: colors.textDim,
    fontSize: 12,
    fontVariant: ["tabular-nums"],
    marginBottom: 12,
    height: 14,
  },
  recordBtn: {
    width: 82,
    height: 82,
    alignItems: "center",
    justifyContent: "center",
  },
  recordRing: {
    position: "absolute",
    width: 78,
    height: 78,
    borderRadius: 39,
    borderWidth: 2.5,
    borderColor: "rgba(255,255,255,0.95)",
  },
  recordRingRec: { borderColor: "rgba(255,69,58,0.95)" },
  recordInner: {
    width: 60,
    height: 60,
    borderRadius: 30,
    backgroundColor: "#FFFFFF",
  },
  recordInnerRec: {
    backgroundColor: colors.red,
    borderRadius: 10,
    width: 30,
    height: 30,
  },
  modeRow: {
    flexDirection: "row",
    alignSelf: "center",
    backgroundColor: "rgba(20,20,22,0.82)",
    borderRadius: 100,
    padding: 3,
    marginTop: 10,
    gap: 4,
    borderWidth: StyleSheet.hairlineWidth,
    borderColor: colors.hairline,
  },
  modePill: {
    paddingHorizontal: 14,
    paddingVertical: 5,
    borderRadius: 100,
  },
  modePillActive: {
    backgroundColor: colors.accent,
  },
  modeText: {
    color: colors.textDim,
    fontSize: 12,
    fontWeight: "600",
  },
  modeTextActive: {
    color: "#000",
  },
});
