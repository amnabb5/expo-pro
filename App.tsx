import React from "react";
import { StatusBar } from "expo-status-bar";

import { Navigator, RouteParams, RouteName } from "./src/Navigator";
import { HomeScreen } from "./src/screens/HomeScreen";
import { CaptureScreen } from "./src/screens/CaptureScreen";
import { ReviewScreen } from "./src/screens/ReviewScreen";
import { ExportScreen } from "./src/screens/ExportScreen";
import { DiagnosticsScreen } from "./src/screens/DiagnosticsScreen";

export default function App() {
  return (
    <>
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
    </>
  );
}
