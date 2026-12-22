import { requireNativeModule, requireNativeViewManager } from "expo-modules-core";

/**
 * SplatScanCapture - native module contract.
 *
 * All heavy data (camera frames, depth maps, point clouds) lives in files on
 * disk, written natively. Nothing but small control values and progress
 * events cross the JS bridge.
 */

export interface SessionInfo {
  id: string;
  name: string;
  createdAt: number; // epoch ms
  durationMs: number;
  frameCount: number;
  depthCount: number;
  videoFrames: number;
  droppedVideoFrames: number;
  keptImages: number; // 0 until analyzed
  pointCount: number; // 0 until analyzed
  sizeBytes: number;
  zipBytes: number; // 0 until zipped
  status: "raw" | "analyzed" | "validated" | "zipped" | "failed";
  endReason: "manual" | "interrupted" | "thermal" | "low-storage" | "";
  deviceModel: string;
}

export interface PathSample {
  x: number;
  y: number;
  z: number;
}

export interface CaptureEvent {
  frameCount: number;
  depthCount: number;
  videoFrames: number;
  droppedVideoFrames: number;
  fps: number;
  depthFps: number;
  tracking: string; // normal | initializing | excessive-motion | insufficient-features | relocalizing | not-available
  thermal: string; // nominal | fair | serious | critical
  freeBytes: number;
  brightness: number; // 0..1
  sharpness: number; // 0..1 relative
  elapsedMs: number;
  path: PathSample[]; // incremental samples since last event
  warning: string | null; // transient, human readable
}

export type CaptureMode = "wide" | "ultrawide";

export interface StartOptions {
  mode?: CaptureMode;
  depthStride?: number; // keep every Nth depth frame, default 1
  recordUltraWideSideVideo?: boolean; // experimental Mode A side recording
}

export interface AnalyzeOptions {
  minBaselineM?: number;
  minRotationDeg?: number;
  maxImages?: number;
  jpegQuality?: number;
  exportDepth?: boolean;
  maxPoints?: number;
}

export interface AnalyzeResult {
  keptImages: number;
  depthImages: number;
  points: number;
  coverageSpanM: number;
  imageW: number;
  imageH: number;
  warnings: string[];
}

export interface ValidationCheck {
  name: string;
  pass: boolean;
  detail: string;
}

export interface ValidationReport {
  pass: boolean;
  checks: ValidationCheck[];
  warnings: string[];
}

export interface DiagnosticReport {
  arkitSupported: boolean;
  sceneDepthSupported: boolean;
  cameraPermission: boolean;
  arFrames: number;
  arFps: number;
  depthFps: number;
  imageW: number;
  imageH: number;
  depthW: number;
  depthH: number;
  fx: number;
  fy: number;
  cx: number;
  cy: number;
  ultraWidePresent: boolean;
  ultraWideConcurrent: boolean;
  ultraWide4K: boolean;
  ultraWideError: string;
  sessionClassUsed: string;
  recommendedMode: "B";
  notes: string[];
}

export interface ExportProgress {
  task: string; // select | images | depth | cloud | colmap | validate | zip | transfer
  progress: number; // 0..1
  detail: string;
}

export interface TransferState {
  active: boolean;
  url: string;
  served: number;
}

interface SplatScanCaptureNative {
  requestPermissions(): Promise<{ camera: boolean }>;
  preparePreview(mode?: CaptureMode): Promise<void>;
  getStorageInfo(): Promise<{ freeBytes: number; totalBytes: number }>;
  listSessions(): Promise<SessionInfo[]>;
  startCapture(options: StartOptions): Promise<SessionInfo>;
  stopCapture(): Promise<SessionInfo>;
  stopPreview(): Promise<void>;
  analyzeSession(id: string, options: AnalyzeOptions): Promise<AnalyzeResult>;
  validateExport(id: string): Promise<ValidationReport>;
  buildZip(id: string): Promise<{ zipPath: string; zipBytes: number }>;
  startTransferServer(id: string): Promise<TransferState>;
  stopTransferServer(): Promise<void>;
  renameSession(id: string, name: string): Promise<SessionInfo>;
  deleteSession(id: string): Promise<void>;
  runHardwareDiagnostic(): Promise<DiagnosticReport>;
  getDeviceFacts(): Promise<{
    model: string;
    iosVersion: string;
    sceneDepth: boolean;
    hasUltraWide: boolean;
  }>;
  /** provided by expo-modules-core NativeModule wrapper */
  addListener(eventName: string, listener: (event: any) => void): { remove: () => void };
}

const native = requireNativeModule("SplatScanCapture");

/** Native camera preview view (ARKit 1x + LiDAR, or 0.5x Ultra-Wide + IMU). */
export const SplatScanPreviewView: React.ComponentType<{
  style?: any;
  mode?: CaptureMode;
}> = requireNativeViewManager("SplatScanCapture");

export default native as SplatScanCaptureNative;
