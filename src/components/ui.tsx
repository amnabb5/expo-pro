import React from "react";
import {
  ActivityIndicator,
  Pressable,
  StyleSheet,
  Text,
  View,
  ViewStyle,
} from "react-native";
import { SafeAreaView } from "react-native-safe-area-context";

import { colors, radius, spacing, type } from "../theme";
import { IconChevronLeft, IconChevronRight } from "./Icons";

export function BackButton({
  label = "Back",
  onPress,
}: {
  label?: string;
  onPress: () => void;
}) {
  return (
    <Pressable
      onPress={onPress}
      hitSlop={12}
      style={({ pressed }) => [styles.backBtn, pressed && { opacity: 0.6 }]}
    >
      <IconChevronLeft size={20} color={colors.accent} />
      <Text style={styles.backLabel}>{label}</Text>
    </Pressable>
  );
}

export function Screen({
  children,
  style,
  dark = true,
}: {
  children: React.ReactNode;
  style?: ViewStyle;
  dark?: boolean;
}) {
  return (
    <SafeAreaView
      edges={["top", "bottom"]}
      style={[styles.screen, { backgroundColor: dark ? colors.bg : colors.bg }, style]}
    >
      {children}
    </SafeAreaView>
  );
}

export function LargeTitle({ children }: { children: React.ReactNode }) {
  return <Text style={styles.largeTitle}>{children}</Text>;
}

export function Title({ children, style }: { children: React.ReactNode; style?: ViewStyle }) {
  return <Text style={[styles.title, style]}>{children}</Text>;
}

export function SectionLabel({ children, style }: { children: React.ReactNode; style?: ViewStyle }) {
  return <Text style={[styles.sectionLabel, style]}>{children}</Text>;
}

export function Hairline({ inset = 0 }: { inset?: number }) {
  return <View style={[styles.hairline, { marginLeft: inset }]} />;
}

export function Row({
  title,
  subtitle,
  right,
  onPress,
  onLongPress,
  chevron = true,
  icon,
  destructive,
  style,
}: {
  title: string;
  subtitle?: string;
  right?: React.ReactNode;
  onPress?: () => void;
  onLongPress?: () => void;
  chevron?: boolean;
  icon?: React.ReactNode;
  destructive?: boolean;
  style?: ViewStyle;
}) {
  return (
    <Pressable
      onPress={onPress}
      onLongPress={onLongPress}
      disabled={!onPress && !onLongPress}
      style={({ pressed }) => [styles.row, pressed && { backgroundColor: colors.surface }, style]}
    >
      {icon ? <View style={styles.rowIcon}>{icon}</View> : null}
      <View style={styles.rowText}>
        <Text style={[styles.rowTitle, destructive && { color: colors.red }]} numberOfLines={1}>
          {title}
        </Text>
        {subtitle ? <Text style={styles.rowSubtitle} numberOfLines={1}>{subtitle}</Text> : null}
      </View>
      {right}
      {chevron ? <IconChevronRight size={16} color={colors.textFaint} /> : null}
    </Pressable>
  );
}

export function Btn({
  label,
  onPress,
  variant = "filled",
  disabled,
  icon,
  small,
}: {
  label: string;
  onPress?: () => void;
  variant?: "filled" | "subtle" | "destructive";
  disabled?: boolean;
  icon?: React.ReactNode;
  small?: boolean;
}) {
  const bg =
    variant === "filled" ? colors.text : variant === "destructive" ? "transparent" : colors.surface2;
  const fg =
    variant === "filled" ? "#000000" : variant === "destructive" ? colors.red : colors.text;
  return (
    <Pressable
      onPress={onPress}
      disabled={disabled}
      style={({ pressed }) => [
        styles.btn,
        small && styles.btnSmall,
        { backgroundColor: bg },
        variant === "destructive" && { borderWidth: 1, borderColor: colors.hairlineStrong },
        disabled && { opacity: 0.4 },
        pressed && { opacity: 0.75 },
      ]}
    >
      {icon}
      <Text style={[styles.btnLabel, { color: fg }, small && { fontSize: 14 }]}>{label}</Text>
    </Pressable>
  );
}

export function Chip({
  label,
  tone = "neutral",
}: {
  label: string;
  tone?: "neutral" | "good" | "warn" | "bad" | "accent";
}) {
  const map = {
    neutral: colors.textDim,
    good: colors.green,
    warn: colors.yellow,
    bad: colors.red,
    accent: colors.accent,
  } as const;
  return (
    <View style={styles.chip}>
      <View style={[styles.chipDot, { backgroundColor: map[tone] }]} />
      <Text style={[styles.chipText, { color: map[tone] }]}>{label}</Text>
    </View>
  );
}

export function Stat({
  label,
  value,
}: {
  label: string;
  value: string;
}) {
  return (
    <View style={styles.stat}>
      <Text style={styles.statValue}>{value}</Text>
      <Text style={styles.statLabel}>{label}</Text>
    </View>
  );
}

export function ProgressBar({ frac, tone = colors.accent }: { frac: number; tone?: string }) {
  return (
    <View style={styles.progressTrack}>
      <View style={[styles.progressFill, { backgroundColor: tone, width: `${Math.min(100, Math.max(0, frac * 100))}%` }]} />
    </View>
  );
}

export function Spinner({ color = colors.textDim }: { color?: string }) {
  return <ActivityIndicator color={color} size="small" />;
}

export function EmptyState({
  icon,
  title,
  body,
}: {
  icon: React.ReactNode;
  title: string;
  body: string;
}) {
  return (
    <View style={styles.empty}>
      {icon}
      <Text style={styles.emptyTitle}>{title}</Text>
      <Text style={styles.emptyBody}>{body}</Text>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  largeTitle: { ...type.largeTitle, paddingHorizontal: spacing.lg, marginTop: spacing.md },
  title: { ...type.title, paddingHorizontal: spacing.lg },
  sectionLabel: {
    ...type.micro,
    textTransform: "uppercase",
    paddingHorizontal: spacing.lg,
    marginTop: spacing.xl,
    marginBottom: spacing.sm,
  },
  hairline: { height: StyleSheet.hairlineWidth, backgroundColor: colors.hairline, marginHorizontal: spacing.lg },
  row: {
    flexDirection: "row",
    alignItems: "center",
    paddingHorizontal: spacing.lg,
    paddingVertical: 13,
    minHeight: 52,
  },
  rowIcon: { marginRight: spacing.md },
  rowText: { flex: 1, marginRight: spacing.sm },
  rowTitle: { ...type.body },
  rowSubtitle: { ...type.caption, marginTop: 2 },
  btn: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "center",
    gap: 8,
    borderRadius: radius.md,
    paddingVertical: 14,
    paddingHorizontal: 18,
  },
  btnSmall: { paddingVertical: 9, paddingHorizontal: 14, borderRadius: radius.sm },
  btnLabel: { fontSize: 16, fontWeight: "600" },
  chip: {
    flexDirection: "row",
    alignItems: "center",
    gap: 6,
    backgroundColor: colors.surface,
    borderRadius: 100,
    paddingHorizontal: 9,
    paddingVertical: 4,
  },
  chipDot: { width: 6, height: 6, borderRadius: 3 },
  chipText: { fontSize: 12, fontWeight: "500" },
  stat: { flex: 1, alignItems: "center", paddingVertical: 10 },
  statValue: { ...type.headline, fontVariant: ["tabular-nums"] },
  statLabel: { ...type.micro, marginTop: 3, textTransform: "uppercase" },
  progressTrack: {
    height: 3,
    backgroundColor: colors.surface2,
    borderRadius: 2,
    overflow: "hidden",
  },
  progressFill: { height: 3, borderRadius: 2 },
  empty: {
    flex: 1,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 40,
    gap: 10,
  },
  emptyTitle: { ...type.headline, marginTop: spacing.sm },
  emptyBody: { ...type.caption, textAlign: "center", lineHeight: 19 },
  backBtn: {
    flexDirection: "row",
    alignItems: "center",
    alignSelf: "flex-start",
    gap: 2,
    paddingHorizontal: spacing.md,
    paddingVertical: spacing.xs,
    marginBottom: 2,
  },
  backLabel: { color: colors.accent, fontSize: 17, fontWeight: "500" },
});
