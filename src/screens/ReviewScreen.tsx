import React, { useCallback, useEffect, useState } from "react";
import { Alert, ScrollView, StyleSheet, Text, View } from "react-native";
import * as FileSystem from "expo-file-system/legacy";
import * as Haptics from "expo-haptics";

import { SessionInfo } from "../../modules/splat-scan-capture";
import { CoverageMap } from "../components/CoverageMap";
import {
  IconDepth,
  IconPencil,
  IconPose,
  IconVideo,
  IconWarn,
} from "../components/Icons";
import {
  BackButton,
  Btn,
  Chip,
  Hairline,
  Row,
  Screen,
  SectionLabel,
  Spinner,
  Stat,
  Title,
} from "../components/ui";
import { useNav } from "../Navigator";
import { capture } from "../lib/native";
import { formatBytes, formatDate, formatDuration } from "../lib/format";
import { colors, spacing } from "../theme";

type MetaFile = {
  end_reason?: string;
  interrupted?: boolean;
  frame_count?: number;
  depth_count?: number;
  video_frames?: number;
  dropped_video_frames?: number;
  mode?: string;
  mode_description?: string;
  device_human?: string;
  ultra_wide_side_video?: {
    attempted?: boolean;
    running?: boolean;
    frames?: number;
    error?: string;
  };
  path_samples?: { x: number; y: number; z: number }[];
};

export function ReviewScreen({ id }: { id: string }) {
  const nav = useNav();
  const [session, setSession] = useState<SessionInfo | null>(null);
  const [meta, setMeta] = useState<MetaFile | null>(null);
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    const list = await capture.listSessions();
    const s: SessionInfo | null = list.find((x: SessionInfo) => x.id === id) ?? null;
    setSession(s);
    try {
      const raw = await FileSystem.readAsStringAsync(
        `${FileSystem.documentDirectory}Captures/Capture_${id}/capture_meta.json`
      );
      setMeta(JSON.parse(raw));
    } catch {
      setMeta(null);
    }
    setLoading(false);
  }, [id]);

  useEffect(() => {
    load();
  }, [load]);

  const onRename = useCallback(() => {
    if (!session) return;
    (Alert as any).prompt("Rename capture", undefined, [
      { text: "Cancel", style: "cancel" },
      {
        text: "Save",
        onPress: async (text?: string) => {
          if (text && text.trim()) {
            await capture.renameSession(session.id, text.trim());
            load();
          }
        },
      },
    ]);
  }, [session, load]);

  const onDelete = useCallback(() => {
    if (!session) return;
    Alert.alert(session.name, "Delete this capture and all its files?", [
      { text: "Cancel", style: "cancel" },
      {
        text: "Delete",
        style: "destructive",
        onPress: async () => {
          await capture.deleteSession(session.id);
          Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success);
          nav.pop();
        },
      },
    ]);
  }, [session, nav]);

  if (loading) {
    return (
      <Screen>
        <BackButton label="Captures" onPress={() => nav.pop()} />
        <View style={styles.center}><Spinner /></View>
      </Screen>
    );
  }

  if (!session) {
    return (
      <Screen>
        <BackButton label="Captures" onPress={() => nav.pop()} />
        <View style={styles.center}>
          <IconWarn size={28} color={colors.red} />
          <Text style={styles.centerTitle}>Capture not found</Text>
          <Btn label="Back to Captures" variant="subtle" small onPress={() => nav.pop()} />
        </View>
      </Screen>
    );
  }

  const reasonNote =
    session.endReason === "interrupted"
      ? "Ended by an interruption (call or app switch). Files are saved and safe."
      : session.endReason === "thermal"
        ? "Stopped automatically because the phone got hot. Files are saved and safe."
        : session.endReason === "low-storage"
          ? "Stopped automatically because storage was low. Files are saved and safe."
          : null;

  const statusTone =
    session.status === "zipped" || session.status === "validated"
      ? "good"
      : session.status === "analyzed"
        ? "accent"
        : "neutral";

  return (
    <Screen>
      <BackButton label="Captures" onPress={() => nav.pop()} />
      <View style={styles.header}>
        <View style={{ flex: 1 }}>
          <Text style={styles.name}>{session.name}</Text>
          <Text style={styles.sub}>
            {formatDate(session.createdAt)} · {session.deviceModel}
          </Text>
        </View>
        <View style={{ flexDirection: "row", gap: 6 }}>
          <Chip label={session.status} tone={statusTone as any} />
        </View>
      </View>

      <ScrollView contentContainerStyle={{ paddingBottom: 30 }} showsVerticalScrollIndicator={false}>
        {reasonNote ? (
          <View style={styles.noteRow}>
            <IconWarn size={14} color={colors.yellow} />
            <Text style={styles.noteText}>{reasonNote}</Text>
          </View>
        ) : null}

        <View style={styles.statRow}>
          <Stat label="Frames" value={String(session.frameCount)} />
          <Stat label="Depth" value={String(session.depthCount)} />
          <Stat label="Duration" value={formatDuration(session.durationMs)} />
          <Stat label="Size" value={formatBytes(session.sizeBytes)} />
        </View>

        <View style={styles.statRow2}>
          <Stat label="Video" value={`${session.videoFrames}${session.droppedVideoFrames > 0 ? ` (-${session.droppedVideoFrames})` : ""}`} />
          <Stat label="Kept images" value={session.keptImages > 0 ? String(session.keptImages) : "-"} />
          <Stat label="Cloud pts" value={session.pointCount > 0 ? session.pointCount.toLocaleString("en-US") : "-"} />
        </View>

        <SectionLabel>Coverage</SectionLabel>
        <View style={styles.mapWrap}>
          <CoverageMap path={meta?.path_samples ?? []} size={220} />
          <Text style={styles.mapHint}>
            Top-down camera path. Circles around the subject in overlapping arcs.
          </Text>
        </View>

        <SectionLabel>Mode</SectionLabel>
        <Row
          title={
            meta?.mode === "UW_IMU"
              ? "0.5x Ultra-Wide + CoreMotion IMU"
              : meta?.mode === "B"
                ? "Mode B - wide camera + LiDAR"
                : "Mode B"
          }
          subtitle={
            meta?.mode_description ?? "ARKit wide camera + LiDAR sceneDepth + poses (single clock)"
          }
          icon={<IconPose size={20} color={colors.textDim} />}
          chevron={false}
        />
        <Hairline />
        <Row
          title="Original video"
          subtitle={`${session.videoFrames} frames written${session.droppedVideoFrames > 0 ? `, ${session.droppedVideoFrames} dropped under load` : ""}`}
          icon={<IconVideo size={20} color={colors.textDim} />}
          chevron={false}
        />
        <Hairline />
        <Row
          title="LiDAR depth"
          subtitle={`${session.depthCount} depth frames (16-bit PNG + confidence at export)`}
          icon={<IconDepth size={20} color={colors.textDim} />}
          chevron={false}
        />
        {meta?.ultra_wide_side_video?.attempted ? (
          <>
            <Hairline />
            <Row
              title="Ultra-wide side video"
              subtitle={
                meta.ultra_wide_side_video.running
                  ? `Recorded ${meta.ultra_wide_side_video.frames} frames (experimental, not in dataset)`
                  : `Not available on this device - ${meta.ultra_wide_side_video.error ?? "blocked"}`
              }
              icon={<IconWarn size={20} color={meta.ultra_wide_side_video.running ? colors.yellow : colors.textFaint} />}
              chevron={false}
            />
          </>
        ) : null}

        <View style={styles.actions}>
          <Btn label="Export for Spirula Studio" onPress={() => nav.push("export", { export: { id } })} />
          <View style={styles.row2}>
            <Btn label="Rename" variant="subtle" small icon={<IconPencil size={16} color={colors.text} />} onPress={onRename} />
            <Btn label="Delete" variant="destructive" small onPress={onDelete} />
          </View>
        </View>
      </ScrollView>
    </Screen>
  );
}

const styles = StyleSheet.create({
  center: { flex: 1, alignItems: "center", justifyContent: "center", gap: 10 },
  centerTitle: { color: colors.text, fontSize: 17, fontWeight: "600" },
  header: {
    flexDirection: "row",
    alignItems: "flex-start",
    paddingHorizontal: spacing.lg,
    paddingTop: spacing.sm,
    paddingBottom: spacing.sm,
    gap: spacing.md,
  },
  name: { color: colors.text, fontSize: 22, fontWeight: "700" },
  sub: { color: colors.textDim, fontSize: 13, marginTop: 3 },
  noteRow: {
    flexDirection: "row",
    alignItems: "center",
    gap: 8,
    marginHorizontal: spacing.lg,
    marginBottom: spacing.sm,
    backgroundColor: colors.surface,
    borderRadius: 10,
    padding: 10,
  },
  noteText: { color: colors.textDim, fontSize: 13, flex: 1, lineHeight: 18 },
  statRow: {
    flexDirection: "row",
    paddingHorizontal: spacing.sm,
    marginTop: spacing.sm,
  },
  statRow2: {
    flexDirection: "row",
    paddingHorizontal: spacing.sm,
  },
  mapWrap: {
    marginHorizontal: spacing.lg,
    backgroundColor: colors.surface,
    borderRadius: 14,
    paddingVertical: 14,
    alignItems: "center",
  },
  mapHint: { color: colors.textFaint, fontSize: 11, marginTop: 8, textAlign: "center", paddingHorizontal: 20 },
  actions: { paddingHorizontal: spacing.lg, marginTop: spacing.xl, gap: 10 },
  row2: { flexDirection: "row", gap: 10 },
});
