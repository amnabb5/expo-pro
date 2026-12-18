import React, {
  createContext,
  useCallback,
  useContext,
  useMemo,
  useRef,
  useState,
} from "react";
import { Animated, Easing, StyleSheet, View } from "react-native";

import { colors } from "./theme";

/**
 * Hand-rolled iOS-style stack navigator:
 *  - push: slide in from the right, underlying screens stay mounted + dim
 *  - present: slide up (used for the capture screen, cover-vertical style)
 *  - pop: slide back out
 * No external navigation dependency; behavior matches UIKit defaults closely.
 */
export type RouteName = "home" | "capture" | "review" | "export" | "diagnostics";

export type RouteParams = {
  review?: { id: string };
  export?: { id: string };
};

type Route = { key: number; name: RouteName; params?: RouteParams };

type NavContextValue = {
  push: (name: RouteName, params?: RouteParams, kind?: "push" | "present") => void;
  pop: () => void;
  popToRoot: () => void;
  replaceTop: (name: RouteName, params?: RouteParams, kind?: "push" | "present") => void;
  isTop: (key: number) => boolean;
};

const NavContext = createContext<NavContextValue>({
  push: () => {},
  pop: () => {},
  popToRoot: () => {},
  replaceTop: () => {},
  isTop: () => true,
});

export function useNav(): NavContextValue {
  return useContext(NavContext);
}

export function Navigator({
  render,
}: {
  render: (name: RouteName, params?: RouteParams) => React.ReactNode;
}) {
  const [stack, setStack] = useState<Route[]>([{ key: 0, name: "home" }]);
  const keyRef = useRef(1);
  const anims = useRef(new Map<number, Animated.Value>()).current;

  const animateIn = useCallback(
    (key: number, kind: "push" | "present") => {
      const v = anims.get(key);
      if (!v) return;
      v.setValue(kind === "push" ? 1 : 1);
      Animated.timing(v, {
        toValue: 0,
        duration: 320,
        easing: Easing.out(Easing.cubic),
        useNativeDriver: true,
      }).start();
    },
    [anims]
  );

  const push = useCallback(
    (name: RouteName, params?: RouteParams, kind: "push" | "present" = "push") => {
      const key = keyRef.current++;
      setStack((s) => {
        const v = new Animated.Value(kind === "push" ? 1 : 1);
        anims.set(key, v);
        requestAnimationFrame(() => animateIn(key, kind));
        return [...s, { key, name, params }];
      });
    },
    [anims, animateIn]
  );

  const pop = useCallback(() => {
    setStack((s) => {
      if (s.length <= 1) return s;
      const top = s[s.length - 1];
      const kind = top.name === "capture" ? "present" : "push";
      const v = anims.get(top.key) ?? new Animated.Value(0);
      anims.set(top.key, v);
      v.stopAnimation();
      Animated.timing(v, {
        toValue: 1,
        duration: 280,
        easing: Easing.in(Easing.cubic),
        useNativeDriver: true,
      }).start(() => {
        setStack((cur) => cur.filter((r) => r.key !== top.key));
        anims.delete(top.key);
      });
      return s;
    });
  }, [anims]);

  const popToRoot = useCallback(() => {
    setStack((s) => (s.length > 1 ? [s[0]] : s));
  }, []);

  const replaceTop = useCallback(
    (name: RouteName, params?: RouteParams, kind: "push" | "present" = "push") => {
      setStack((s) => {
        if (s.length <= 1) return s;
        const top = s[s.length - 1];
        const v = anims.get(top.key);
        if (v) { v.stopAnimation(); anims.delete(top.key); }
        const key = keyRef.current++;
        const nv = new Animated.Value(kind === "push" ? 1 : 1);
        anims.set(key, nv);
        requestAnimationFrame(() => animateIn(key, kind));
        return [...s.slice(0, -1), { key, name, params }];
      });
    },
    [anims, animateIn]
  );

  const isTop = useCallback(
    (key: number) => stack.length > 0 && stack[stack.length - 1].key === key,
    [stack]
  );

  const ctx = useMemo(
    () => ({ push, pop, popToRoot, replaceTop, isTop }),
    [push, pop, popToRoot, replaceTop, isTop]
  );

  return (
    <NavContext.Provider value={ctx}>
      <View style={styles.root}>
        {stack.map((route, index) => {
          const v = anims.get(route.key);
          const kind: "push" | "present" = route.name === "capture" ? "present" : "push";
          const isTopRoute = index === stack.length - 1;
          const next = !isTopRoute ? anims.get(stack[index + 1].key) : undefined;
          const translateX = v?.interpolate({ inputRange: [0, 1], outputRange: [0, 400] }) ?? 0;
          const translateY = v?.interpolate({ inputRange: [0, 1], outputRange: [0, 900] }) ?? 0;
          const dim = next
            ? next.interpolate({ inputRange: [0, 1], outputRange: [0.45, 0] })
            : 0.45;
          return (
            <View key={route.key} style={StyleSheet.absoluteFill}>
              <Animated.View
                style={[
                  StyleSheet.absoluteFill,
                  kind === "push"
                    ? { transform: [{ translateX }] }
                    : { transform: [{ translateY }] },
                ]}
              >
                {render(route.name, route.params)}
              </Animated.View>
              {!isTopRoute ? (
                <Animated.View
                  pointerEvents="none"
                  style={[StyleSheet.absoluteFill, { backgroundColor: "#000", opacity: dim }]}
                />
              ) : null}
            </View>
          );
        })}
      </View>
    </NavContext.Provider>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: colors.bg },
});
