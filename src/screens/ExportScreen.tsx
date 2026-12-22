import React, { useCallback, useEffect, useRef, useState } from "react";
import { Linking, Pressable, ScrollView, Share, StyleSheet, Text, View } from "react-native";
import * as Sharing from "expo-sharing";
import * as Haptics from "expo-haptics";

import {
  AnalyzeResult,
  ValidationReport,
} from "../../modules/splat-scan-capture";
import {
  IconCheck,
  IconGauge,
  IconShare,
  IconWarn,
  IconWifi,
  IconZip,
} from "../components/Icons";
import {
  BackButton,
  Btn,
  Hairline,
  ProgressBar,
  Row,
  Screen,
  SectionLabel,
  Spinner,
  Title,
} from "../components/ui";
import { useExportProgress, useTransferState } from "../lib/native";
import { useNav } from "../Navigator";
import { capture } from "../lib/native";
import { formatBytes } from "../lib/format";
import { colors, spacing } from "../theme";

type Stage = "idle" | "analyze" | "validate" | "zip" | "done" | "failed";

const STAGE_LABEL: Record<Stage, string> = {
  idle: "Not started",
  analyze: "Analyzing - selecting frames by parallax",
  validate: "Validating the dataset",
  zip: "Packing export.zip",
  done: "Ready",
  failed: "Failed",
};

export function ExportScreen({ id }: { id: string }) {
  const nav = useNav();
  const [stage, setStage] = useState<Stage>("idle");
  const [progress, setProgress] = useState(0);
  const [detail, setDetail] = useState("");
  const [result, setResult] = useState<AnalyzeResult | null>(null);
  const [report, setReport] = useState<ValidationReport | null>(null);
  const [zipBytes, setZipBytes] = useState(0);
  const [zipPath, setZipPath] = useState("");
  const [error, setError] = useState("");
  const [transferring, setTransferring] = useState(false);
  const [transferUrl, setTransferUrl] = useState("");
  const [maxImages, setMaxImages] = useState<number>(200);
  const stageRef = useRef<Stage>("idle");

  useExportProgress((p: { task: string; progress: number; detail: string }) => {
    setProgress(p.progress);
    setDetail(p.detail);
  });

  useTransferState((s: { active: boolean; url: string; served: number }) => {
    setTransferring(s.active);
    setTransferUrl(s.url);
  });

  useEffect(() => {
    return () => {
      capture.stopTransferServer().catch(() => {});
    };
  }, []);

  const runAll = useCallback(async () => {
    try {
      setError("");
      stageRef.current = "analyze";
      setStage("analyze");
      setProgress(0);
      const res = await capture.analyzeSession(id, {
        minBaselineM: 0.08,
        minRotationDeg: 4,
        maxImages,
        jpegQuality: 0.95,
        exportDepth: true,
        maxPoints: 350000,
      });
      setResult(res);
      Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);

      stageRef.current = "validate";
      setStage("validate");
      const rep = await capture.validateExport(id);
      setReport(rep);

      stageRef.current = "zip";
      setStage("zip");
      const zip = await capture.buildZip(id);
      setZipBytes(zip.zipBytes as number);
      setZipPath(zip.zipPath as string);

      setStage("done");
      if (rep.pass) {
        Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success);
      } else {
        Haptics.notificationAsync(Haptics.NotificationFeedbackType.Warning);
      }
    } catch (e: any) {
      setStage("failed");
      setError(String(e?.message ?? e));
      Haptics.notificationAsync(Haptics.NotificationFeedbackType.Error);
    }
  }, [id, maxImages]);

  const startTransfer = useCallback(async () => {
    try {
      await capture.startTransferServer(id);
    } catch (e: any) {
      setError(String(e?.message ?? e));
    }
  }, [id]);

  const stopTransfer = useCallback(async () => {
    await capture.stopTransferServer().catch(() => {});
  }, []);

  const shareZip = useCallback(async () => {
    if (!zipPath) return;
    try {
      await Sharing.shareAsync(zipPath, {
        mimeType: "application/zip",
        dialogTitle: "Save or send the capture dataset",
        UTI: "public.zip-archive",
      });
    } catch {
      // user cancelled
    }
  }, [zipPath]);

  const stageIndex = (s: Stage) => ["idle", "analyze", "validate", "zip", "done"].indexOf(s);

  return (
    <Screen>
      <BackButton label="Back" onPress={() => nav.pop()} />
      <View style={styles.header}>
        <Title>Export</Title>
        <Text style={styles.sub}>Nerfstudio layout + COLMAP fallback, for Spirula Studio</Text>
      </View>

      <ScrollView contentContainerStyle={{ paddingBottom: 30 }} showsVerticalScrollIndicator={false}>
        {stage !== "idle" ? (
          <View style={styles.progressWrap}>
            <View style={styles.progressHead}>
              <Text style={styles.progressLabel}>{STAGE_LABEL[stage]}</Text>
              {stage !== "done" && stage !== "failed" ? <Spinner /> : null}
              {stage === "done" ? <IconCheck size={18} color={colors.green} /> : null}
              {stage === "failed" ? <IconWarn size={18} color={colors.red} /> : null}
            </View>
            <ProgressBar
              frac={stage === "done" ? 1 : progress}
              tone={stage === "failed" ? colors.red : colors.accent}
            />
            {detail ? <Text style={styles.detail}>{detail}</Text> : null}
            {error ? <Text style={styles.error}>{error}</Text> : null}
          </View>
        ) : null}

        <SectionLabel>Pipeline</SectionLabel>
        <Row
          title="1. Analyze"
          subtitle={
            result
              ? `${result.keptImages} frames selected, ${result.depthImages} with depth, ${result.points.toLocaleString("en-US")} cloud points`
              : "Select sharp frames by parallax, build images, depths, point cloud"
          }
          icon={<IconGauge size={20} color={stageIndex(stage) >= 1 ? colors.accent : colors.textDim} />}
          chevron={false}
        />
        <Hairline />
        <Row
          title="2. Validate"
          subtitle={
            report
              ? `${report.checks.filter((c) => c.pass).length}/${report.checks.length} checks passed`
              : "Every image has a pose; no NaN; sane scale"
          }
          icon={<IconCheck size={20} color={stageIndex(stage) >= 2 ? colors.accent : colors.textDim} />}
          chevron={false}
        />
        <Hairline />
        <Row
          title="3. Pack export.zip"
          subtitle={zipBytes > 0 ? `${formatBytes(zipBytes)} ready` : "images/, depths/, sparse/0/, transforms.json, pointcloud.ply, video.mp4"}
          icon={<IconZip size={20} color={stageIndex(stage) >= 3 ? colors.accent : colors.textDim} />}
          chevron={false}
        />

        {stage === "idle" ? (
          <View style={styles.actions}>
            <Text style={styles.presetLabel}>Max exported frames (JPEG 95%)</Text>
            <View style={styles.presetRow}>
              {[120, 200, 300].map((n) => (
                <Pressable
                  key={n}
                  onPress={() => setMaxImages(n)}
                  style={[styles.presetBtn, maxImages === n && styles.presetBtnActive]}
                >
                  <Text style={[styles.presetText, maxImages === n && styles.presetTextActive]}>
                    {n}
                  </Text>
                </Pressable>
              ))}
            </View>
            <Btn label="Run export pipeline" onPress={runAll} />
          </View>
        ) : null}

        {stage === "failed" ? (
          <View style={styles.actions}>
            <Btn label="Retry export" onPress={runAll} />
          </View>
        ) : null}

        {report ? (
          <>
            <SectionLabel>Validation report</SectionLabel>
            <View style={styles.reportWrap}>
              {report.checks.map((c) => (
                <View key={c.name} style={styles.checkRow}>
                  {c.pass ? (
                    <IconCheck size={15} color={colors.green} />
                  ) : (
                    <IconWarn size={15} color={colors.red} />
                  )}
                  <View style={{ flex: 1 }}>
                    <Text style={styles.checkName}>{c.name}</Text>
                    <Text style={styles.checkDetail}>{c.detail}</Text>
                  </View>
                </View>
              ))}
            </View>
          </>
        ) : null}

        {stage === "done" ? (
          <>
            <SectionLabel>Get the files to Windows</SectionLabel>
            <Row
              title="Share / Save to Files"
              subtitle="Share sheet - save to iCloud Drive or copy over USB via Files"
              icon={<IconShare size={20} color={colors.textDim} />}
              onPress={shareZip}
            />
            <Hairline />
            <Row
              title={transferring ? "Wi-Fi transfer running" : "Wi-Fi transfer"}
              subtitle={
                transferring
                  ? "Open the address below in your PC browser (same Wi-Fi)"
                  : "Start a small local server and download the zip from any browser"
              }
              icon={<IconWifi size={20} color={transferring ? colors.green : colors.textDim} />}
              chevron={!transferring}
              onPress={transferring ? undefined : startTransfer}
              right={
                transferring ? (
                  <Text style={styles.stopBtn} onPress={stopTransfer}>
                    Stop
                  </Text>
                ) : null
              }
            />
            {transferring ? (
              <View style={styles.urlWrap}>
                <Text style={styles.url}>{transferUrl}</Text>
                <Text style={styles.urlHint}>
                  Keep the app in the foreground until the download finishes. Both devices must be on
                  the same Wi-Fi network.
                </Text>
              </View>
            ) : null}

            <View style={styles.actions}>
              <Btn label="Share zip" onPress={shareZip} />
              {!transferring ? (
                <Btn label="Start Wi-Fi transfer" variant="subtle" onPress={startTransfer} />
              ) : (
                <Btn label="Stop Wi-Fi transfer" variant="destructive" small onPress={stopTransfer} />
              )}
              <Btn label="Done" variant="subtle" small onPress={() => nav.popToRoot()} />
            </View>
          </>
        ) : null}
      </ScrollView>
    </Screen>
  );
}

const styles = StyleSheet.create({
  header: { paddingHorizontal: spacing.lg, paddingTop: spacing.sm, paddingBottom: spacing.xs },
  sub: { color: colors.textDim, fontSize: 13, marginTop: 3 },
  progressWrap: {
    marginHorizontal: spacing.lg,
    marginTop: spacing.md,
    backgroundColor: colors.surface,
    borderRadius: 12,
    padding: 14,
    gap: 9,
  },
  progressHead: { flexDirection: "row", alignItems: "center", gap: 8 },
  progressLabel: { color: colors.text, fontSize: 14, fontWeight: "600", flex: 1 },
  detail: { color: colors.textDim, fontSize: 12, fontVariant: ["tabular-nums"] },
  error: { color: colors.red, fontSize: 13, lineHeight: 18 },
  actions: { paddingHorizontal: spacing.lg, marginTop: spacing.lg, gap: 10 },
  reportWrap: {
    marginHorizontal: spacing.lg,
    backgroundColor: colors.surface,
    borderRadius: 12,
    paddingVertical: 6,
  },
  checkRow: { flexDirection: "row", alignItems: "flex-start", gap: 10, paddingHorizontal: 12, paddingVertical: 8 },
  checkName: { color: colors.text, fontSize: 14, fontWeight: "500" },
  checkDetail: { color: colors.textDim, fontSize: 12, marginTop: 2, lineHeight: 16 },
  urlWrap: {
    marginHorizontal: spacing.lg,
    marginTop: spacing.sm,
    backgroundColor: colors.surface2,
    borderRadius: 12,
    padding: 14,
  },
  url: {
    color: colors.accent,
    fontSize: 19,
    fontWeight: "700",
    fontVariant: ["tabular-nums"],
    textAlign: "center",
  },
  urlHint: { color: colors.textDim, fontSize: 12, textAlign: "center", marginTop: 8, lineHeight: 17 },
  stopBtn: { color: colors.red, fontSize: 15, fontWeight: "600", paddingHorizontal: 6 },
  presetLabel: { color: colors.textDim, fontSize: 12, textTransform: "uppercase", letterSpacing: 0.4 },
  presetRow: { flexDirection: "row", gap: 8 },
  presetBtn: {
    flex: 1,
    backgroundColor: colors.surface,
    borderRadius: 10,
    paddingVertical: 10,
    alignItems: "center",
    borderWidth: 1,
    borderColor: colors.surface2,
  },
  presetBtnActive: {
    backgroundColor: colors.surface2,
    borderColor: colors.accent,
  },
  presetText: { color: colors.textDim, fontSize: 14, fontWeight: "600" },
  presetTextActive: { color: colors.accent },
});
