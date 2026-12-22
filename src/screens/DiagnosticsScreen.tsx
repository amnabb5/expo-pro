import React, { useCallback, useState } from "react";
import { ScrollView, StyleSheet, Text, View } from "react-native";

import { DiagnosticReport } from "../../modules/splat-scan-capture";
import { IconCheck, IconDepth, IconPose, IconVideo, IconWarn, IconWifi } from "../components/Icons";
import { BackButton, Btn, Hairline, Row, Screen, SectionLabel, Spinner, Title } from "../components/ui";
import { useNav } from "../Navigator";
import { capture, useDiagnosticProgress } from "../lib/native";
import { colors, spacing } from "../theme";

export function DiagnosticsScreen() {
  const nav = useNav();
  const [running, setRunning] = useState(false);
  const [steps, setSteps] = useState<string[]>([]);
  const [report, setReport] = useState<DiagnosticReport | null>(null);

  useDiagnosticProgress((s: { step: string; detail: string }) => {
    setSteps((prev) => [...prev.slice(-6), `${s.step}: ${s.detail}`]);
  });

  const run = useCallback(async () => {
    setRunning(true);
    setSteps([]);
    setReport(null);
    try {
      const r = await capture.runHardwareDiagnostic();
      setReport(r);
    } catch (e: any) {
      setSteps((prev) => [...prev, `error: ${String(e?.message ?? e)}`]);
    } finally {
      setRunning(false);
    }
  }, []);

  const BoolRow = ({
    title,
    subtitle,
    ok,
    warn,
    icon,
  }: {
    title: string;
    subtitle: string;
    ok: boolean;
    warn?: boolean;
    icon: React.ReactNode;
  }) => (
    <>
      <Row
        title={title}
        subtitle={subtitle}
        icon={icon}
        chevron={false}
        right={
          ok ? (
            <IconCheck size={17} color={colors.green} />
          ) : (
            <IconWarn size={17} color={warn ? colors.yellow : colors.red} />
          )
        }
      />
      <Hairline />
    </>
  );

  return (
    <Screen>
      <BackButton label="Captures" onPress={() => nav.pop()} />
      <View style={styles.header}>
        <Title>Hardware check</Title>
        <Text style={styles.sub}>
          One screen that answers the 0.5x + LiDAR question on this exact device.
        </Text>
      </View>

      <ScrollView contentContainerStyle={{ paddingBottom: 30 }} showsVerticalScrollIndicator={false}>
        {running ? (
          <View style={styles.runWrap}>
            <Spinner />
            <Text style={styles.runText}>Running 3-second ARKit test, then the ultra-wide attempt...</Text>
          </View>
        ) : null}

        {report ? (
          <>
            <SectionLabel>Results</SectionLabel>
            <BoolRow
              title="ARKit world tracking"
              subtitle={
                report.arkitSupported
                  ? `Supported - ${report.arFrames} frames in 3 s (${report.arFps.toFixed(1)} fps), ${report.imageW}x${report.imageH}`
                  : "Not supported on this device"
              }
              ok={report.arkitSupported && report.cameraPermission}
              icon={<IconPose size={20} color={colors.textDim} />}
            />
            <BoolRow
              title="LiDAR sceneDepth"
              subtitle={
                report.sceneDepthSupported && report.depthFps > 0
                  ? `${report.depthFps.toFixed(1)} fps, ${report.depthW}x${report.depthH} depth map`
                  : report.sceneDepthSupported
                    ? "Supported but no depth frames during the test"
                    : "Not available"
              }
              ok={report.sceneDepthSupported && report.depthFps > 0}
              icon={<IconDepth size={20} color={colors.textDim} />}
            />
            <BoolRow
              title="Ultra-wide during ARSession"
              subtitle={
                report.ultraWideConcurrent
                  ? `Streamed while ARKit ran (${report.sessionClassUsed}) - Mode A possible, experimental`
                  : `Not possible - ${report.ultraWideError || "blocked by the system (expected on iPhone 14 Pro)"}`
              }
              ok={report.ultraWideConcurrent}
              warn={true}
              icon={<IconVideo size={20} color={colors.textDim} />}
            />
            <BoolRow
              title="Ultra-wide 4K30 format"
              subtitle={
                report.ultraWidePresent
                  ? report.ultraWide4K
                    ? "A 3840x2160 30 fps format exists (for the record)"
                    : "No 4K30 format"
                  : "No ultra-wide camera"
              }
              ok={report.ultraWide4K}
              warn={true}
              icon={<IconWifi size={20} color={colors.textDim} />}
            />

            <View style={styles.banner}>
              <Text style={styles.bannerTitle}>
                {report.ultraWideConcurrent
                  ? "Mode A available (experimental) - Mode B still recommended"
                  : "Use Mode B: wide camera + LiDAR + ARKit"}
              </Text>
              <Text style={styles.bannerBody}>
                {report.ultraWideConcurrent
                  ? "The app records the training dataset with Mode B; ultra-wide stays an experimental side recording."
                  : "Apple does not support using the ultra-wide camera while an ARSession runs. Everything needed for training (video, depth, poses) shares one ARKit clock in Mode B."}
              </Text>
            </View>

            <SectionLabel>Notes</SectionLabel>
            <View style={styles.notesWrap}>
              {report.notes.map((n, i) => (
                <Text key={i} style={styles.note}>
                  {n}
                </Text>
              ))}
              {report.fx > 0 ? (
                <Text style={styles.note}>
                  Wide camera intrinsics: fx {report.fx.toFixed(1)}, fy {report.fy.toFixed(1)}, c
                  {" (" + report.cx.toFixed(1) + ", " + report.cy.toFixed(1) + ")"}
                </Text>
              ) : null}
            </View>
          </>
        ) : null}

        {steps.length > 0 && !report ? (
          <View style={styles.notesWrap}>
            {steps.map((s, i) => (
              <Text key={i} style={styles.note}>
                {s}
              </Text>
            ))}
          </View>
        ) : null}

        <View style={styles.actions}>
          <Btn label={running ? "Testing..." : "Run hardware check"} onPress={run} disabled={running} />
        </View>
      </ScrollView>
    </Screen>
  );
}

const styles = StyleSheet.create({
  header: { paddingHorizontal: spacing.lg, paddingTop: spacing.sm },
  sub: { color: colors.textDim, fontSize: 13, marginTop: 4, lineHeight: 18 },
  runWrap: {
    marginHorizontal: spacing.lg,
    marginTop: spacing.md,
    backgroundColor: colors.surface,
    borderRadius: 12,
    padding: 14,
    flexDirection: "row",
    alignItems: "center",
    gap: 10,
  },
  runText: { color: colors.textDim, fontSize: 13, flex: 1 },
  banner: {
    marginHorizontal: spacing.lg,
    marginTop: spacing.md,
    backgroundColor: colors.surface,
    borderRadius: 12,
    padding: 14,
    borderLeftWidth: 3,
    borderLeftColor: colors.accent,
  },
  bannerTitle: { color: colors.text, fontSize: 15, fontWeight: "700" },
  bannerBody: { color: colors.textDim, fontSize: 13, marginTop: 6, lineHeight: 18 },
  notesWrap: {
    marginHorizontal: spacing.lg,
    backgroundColor: colors.surface,
    borderRadius: 12,
    padding: 14,
    gap: 6,
  },
  note: { color: colors.textDim, fontSize: 12.5, lineHeight: 18 },
  actions: { paddingHorizontal: spacing.lg, marginTop: spacing.lg },
});
