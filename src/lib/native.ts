import { useEffect, useRef } from "react";

import capture, {
  CaptureEvent,
  ExportProgress,
  PathSample,
} from "../../modules/splat-scan-capture";

export { capture };

export type { CaptureEvent, ExportProgress, PathSample };

/** Subscribe to live capture events (2 Hz) while mounted. */
export function useCaptureEvent(handler: (e: CaptureEvent) => void): void {
  const ref = useRef(handler);
  ref.current = handler;
  useEffect(() => {
    const sub = capture.addListener("onCaptureEvent", (e: CaptureEvent) => ref.current(e));
    return () => sub.remove();
  }, []);
}

export function useExportProgress(handler: (p: ExportProgress) => void): void {
  const ref = useRef(handler);
  ref.current = handler;
  useEffect(() => {
    const sub = capture.addListener("onExportProgress", (p: ExportProgress) => ref.current(p));
    return () => sub.remove();
  }, []);
}

export function useTransferState(handler: (s: { active: boolean; url: string; served: number }) => void): void {
  const ref = useRef(handler);
  ref.current = handler;
  useEffect(() => {
    const sub = capture.addListener("onTransferState", (s) => ref.current(s));
    return () => sub.remove();
  }, []);
}

export function useDiagnosticProgress(handler: (s: { step: string; detail: string }) => void): void {
  const ref = useRef(handler);
  ref.current = handler;
  useEffect(() => {
    const sub = capture.addListener("onDiagnosticProgress", (s) => ref.current(s));
    return () => sub.remove();
  }, []);
}
