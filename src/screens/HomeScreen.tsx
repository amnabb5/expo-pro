import React, { useCallback, useEffect, useState } from "react";
import {
  Alert,
  FlatList,
  Pressable,
  RefreshControl,
  StyleSheet,
  Text,
  View,
} from "react-native";
import * as Haptics from "expo-haptics";

import { SessionInfo } from "../../modules/splat-scan-capture";
import {
  IconActivity,
  IconFolder,
  IconPlus,
} from "../components/Icons";
import {
  Btn,
  Chip,
  EmptyState,
  Hairline,
  LargeTitle,
  Row,
  SectionLabel,
  Screen,
} from "../components/ui";
import { useNav } from "../Navigator";
import { capture } from "../lib/native";
import { formatBytes, formatDate, formatDuration } from "../lib/format";
import { colors } from "../theme";

export function HomeScreen() {
  const nav = useNav();
  const [sessions, setSessions] = useState<SessionInfo[]>([]);
  const [storage, setStorage] = useState<{ freeBytes: number; totalBytes: number } | null>(null);
  const [refreshing, setRefreshing] = useState(false);

  const refresh = useCallback(async () => {
    try {
      const [list, s] = await Promise.all([
        capture.listSessions(),
        capture.getStorageInfo(),
      ]);
      setSessions(list);
      setStorage(s);
    } catch {
      // native module not ready (dev in Expo Go) - stay quiet
    }
  }, []);

  useEffect(() => {
    refresh();
  }, [refresh]);

  const onNewCapture = useCallback(() => {
    Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);
    nav.push("capture", undefined, "present");
  }, [nav]);

  const onDiagnostics = useCallback(() => {
    nav.push("diagnostics");
  }, [nav]);

  const onDelete = useCallback(
    (s: SessionInfo) => {
      Alert.alert(s.name, "Delete this capture and all its files?", [
        { text: "Cancel", style: "cancel" },
        {
          text: "Delete",
          style: "destructive",
          onPress: async () => {
            Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success);
            await capture.deleteSession(s.id);
            refresh();
          },
        },
      ]);
    },
    [refresh]
  );

  const onRename = useCallback(
    (s: SessionInfo) => {
      (Alert as any).prompt("Rename", undefined, [
        { text: "Cancel", style: "cancel" },
        {
          text: "Save",
          onPress: async (text?: string) => {
            if (text && text.trim()) {
              await capture.renameSession(s.id, text.trim());
              refresh();
            }
          },
        },
      ]);
    },
    [refresh]
  );

  const freePct = storage && storage.totalBytes > 0 ? storage.freeBytes / storage.totalBytes : 0;

  return (
    <Screen>
      <View style={styles.headerRow}>
        <LargeTitle>Captures</LargeTitle>
        <Pressable
          onPress={onNewCapture}
          style={({ pressed }) => [styles.newBtn, pressed && { opacity: 0.6 }]}
          hitSlop={12}
        >
          <IconPlus size={20} color={colors.accent} />
          <Text style={styles.newLabel}>New</Text>
        </Pressable>
      </View>

      <View style={styles.storageWrap}>
        <View style={styles.storageBar}>
          <View
            style={[
              styles.storageFill,
              {
                width: `${Math.max(2, Math.min(100, (1 - freePct) * 100))}%`,
                backgroundColor: freePct < 0.1 ? colors.red : colors.textDim,
              },
            ]}
          />
        </View>
        <Text style={styles.storageText}>
          {storage ? `${formatBytes(storage.freeBytes)} free` : "Checking storage"}
        </Text>
      </View>

      <Row
        title="Hardware check"
        subtitle="Ultra-wide + LiDAR + ARKit concurrency test"
        icon={<IconActivity size={20} color={colors.textDim} />}
        onPress={onDiagnostics}
      />
      <Hairline />

      <View style={{ flex: 1 }}>
        <FlatList
          data={sessions}
          keyExtractor={(s) => s.id}
          refreshControl={
            <RefreshControl refreshing={refreshing} onRefresh={async () => { setRefreshing(true); await refresh(); setRefreshing(false); }} tintColor={colors.textDim} />
          }
          contentContainerStyle={styles.list}
          ItemSeparatorComponent={() => <Hairline />}
          ListEmptyComponent={
            <EmptyState
              icon={<IconFolder size={44} color={colors.textFaint} />}
              title="No captures yet"
              body="Walk around an object or room in a slow arc while recording. SplatScan exports a calibrated dataset for Spirula Studio."
            />
          }
          renderItem={({ item }) => (
            <Row
              title={item.name}
              subtitle={
                item.frameCount > 0
                  ? `${formatDate(item.createdAt)} - ${formatDuration(item.durationMs)} - ${item.frameCount} frames`
                  : formatDate(item.createdAt)
              }
              onPress={() => nav.push("review", { review: { id: item.id } })}
              onLongPress={() => {
                Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
                Alert.alert(item.name, undefined, [
                  { text: "Cancel", style: "cancel" },
                  { text: "Rename", onPress: () => onRename(item) },
                  { text: "Delete", style: "destructive", onPress: () => onDelete(item) },
                ]);
              }}
              right={
                <View style={styles.rightCol}>
                  <Text style={styles.sizeText}>{formatBytes(item.sizeBytes)}</Text>
                  <Chip
                    label={
                      item.status === "analyzed" ? "analyzed"
                      : item.status === "validated" ? "validated"
                      : item.status === "zipped" ? "zipped"
                      : item.endReason === "interrupted" ? "interrupted"
                      : item.endReason === "thermal" ? "overheated"
                      : item.endReason === "low-storage" ? "low storage"
                      : "raw"
                    }
                    tone={
                      item.status === "zipped" || item.status === "validated" ? "good"
                      : item.status === "analyzed" ? "accent"
                      : item.endReason && item.endReason !== "manual" ? "warn"
                      : "neutral"
                    }
                  />
                </View>
              }
            />
          )}
        />
      </View>

      {sessions.length > 0 ? (
        <View style={styles.footer}>
          <Btn label="New capture" onPress={onNewCapture} />
          <Text style={styles.footerHintText}>Long-press a capture to rename or delete it</Text>
        </View>
      ) : null}
    </Screen>
  );
}

const styles = StyleSheet.create({
  headerRow: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    paddingRight: 12,
  },
  newBtn: { flexDirection: "row", alignItems: "center", gap: 4, padding: 8 },
  newLabel: { color: colors.accent, fontSize: 17, fontWeight: "600" },
  storageWrap: { paddingHorizontal: 16, marginTop: 10, marginBottom: 6 },
  storageBar: {
    height: 3,
    backgroundColor: colors.surface2,
    borderRadius: 2,
    overflow: "hidden",
  },
  storageFill: { height: 3, borderRadius: 2 },
  storageText: { color: colors.textDim, fontSize: 12, marginTop: 6 },
  list: { paddingBottom: 24, flexGrow: 1 },
  rightCol: { alignItems: "flex-end", gap: 5, marginRight: 6 },
  sizeText: { color: colors.textDim, fontSize: 12, fontVariant: ["tabular-nums"] },
  footer: { paddingHorizontal: 16, paddingTop: 8, gap: 10 },
  footerHintText: { color: colors.textFaint, fontSize: 12, textAlign: "center" },
});
