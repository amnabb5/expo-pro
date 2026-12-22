import React from "react";
import { ScrollView, StyleSheet, Text, View } from "react-native";
import { StatusBar } from "expo-status-bar";
import { SafeAreaProvider } from "react-native-safe-area-context";

import { Navigator, RouteParams, RouteName } from "./src/Navigator";
import { HomeScreen } from "./src/screens/HomeScreen";
import { CaptureScreen } from "./src/screens/CaptureScreen";
import { ReviewScreen } from "./src/screens/ReviewScreen";
import { ExportScreen } from "./src/screens/ExportScreen";
import { DiagnosticsScreen } from "./src/screens/DiagnosticsScreen";

interface ErrorBoundaryState {
  error: Error | null;
}

class ErrorBoundary extends React.Component<
  { children: React.ReactNode },
  ErrorBoundaryState
> {
  state: ErrorBoundaryState = { error: null };

  static getDerivedStateFromError(error: Error): ErrorBoundaryState {
    return { error };
  }

  render() {
    if (this.state.error) {
      return (
        <View style={styles.errorContainer}>
          <Text style={styles.errorTitle}>SplatScan Error</Text>
          <ScrollView>
            <Text style={styles.errorMessage}>
              {this.state.error.message || String(this.state.error)}
            </Text>
            {this.state.error.stack ? (
              <Text style={styles.errorStack}>{this.state.error.stack}</Text>
            ) : null}
          </ScrollView>
        </View>
      );
    }
    return this.props.children;
  }
}

export default function App() {
  return (
    <SafeAreaProvider>
      <ErrorBoundary>
        <StatusBar style="light" />
        <Navigator
          render={(name: RouteName, params?: RouteParams) => {
            switch (name) {
              case "home":
                return <HomeScreen />;
              case "capture":
                return <CaptureScreen />;
              case "review":
                return <ReviewScreen id={params?.review?.id ?? ""} />;
              case "export":
                return <ExportScreen id={params?.export?.id ?? ""} />;
              case "diagnostics":
                return <DiagnosticsScreen />;
              default:
                return <HomeScreen />;
            }
          }}
        />
      </ErrorBoundary>
    </SafeAreaProvider>
  );
}

const styles = StyleSheet.create({
  errorContainer: {
    flex: 1,
    backgroundColor: "#111111",
    paddingTop: 64,
    paddingHorizontal: 20,
    paddingBottom: 32,
  },
  errorTitle: {
    color: "#FF9F0A",
    fontSize: 22,
    fontWeight: "700",
    marginBottom: 12,
  },
  errorMessage: {
    color: "#FFFFFF",
    fontSize: 15,
    marginBottom: 12,
  },
  errorStack: {
    color: "#999999",
    fontSize: 12,
    fontFamily: "Courier",
  },
});
