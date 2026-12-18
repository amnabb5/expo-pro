#!/usr/bin/env python3
"""
SplatScan dataset validator - run this on Windows after unzipping a capture.

Checks the same invariants as the in-app validator, independently, before you
spend time in Spirula Studio:

    python validate_dataset.py path\\to\\export

Validates: transforms.json <-> images/ pairing, NaN/Inf in poses, depth file
count and scale, COLMAP sparse/0 text files, pointcloud.ply header, camera
scale sanity. Prints PASS/FAIL per check and exits non-zero on failure.

Flags:
    --poses    cross-check images.txt against transforms.json (conversion math)
    --sample   skip video.mp4 check (synthetic sample datasets have no video)
"""
import json
import math
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from colmap_math import quat_from_matrix, arkit_c2w_to_colmap_w2c  # noqa: E402


def check(results, name, ok, detail):
    results.append((name, bool(ok), detail))
    print(f"  [{'PASS' if ok else 'FAIL'}] {name}: {detail}")


def quat_norm(q):
    return math.sqrt(sum(x * x for x in q))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    root = sys.argv[1]
    do_pose_check = "--poses" in sys.argv
    is_sample = "--sample" in sys.argv

    print(f"Validating dataset at: {root}\n")
    results = []

    # ---- transforms.json ----
    tpath = os.path.join(root, "transforms.json")
    if not os.path.isfile(tpath):
        print("transforms.json MISSING - is this the export folder?")
        return 2
    with open(tpath, "r", encoding="utf-8") as f:
        tj = json.load(f)
    check(results, "transforms.json parses", True, f"{len(tj.get('frames', []))} frames")

    frames = tj.get("frames", [])
    images_dir = os.path.join(root, "images")
    image_files = sorted(
        f for f in os.listdir(images_dir) if f.lower().endswith((".jpg", ".jpeg", ".png"))
    ) if os.path.isdir(images_dir) else []
    check(results, "images/ folder", len(image_files) > 0, f"{len(image_files)} images")

    missing = 0
    nan_poses = 0
    for fr in frames:
        p = fr.get("file_path", "")
        full = os.path.join(root, p)
        if not os.path.isfile(full):
            missing += 1
        m = fr.get("transform_matrix")
        if not m or len(m) != 4 or any(len(r) != 4 for r in m):
            nan_poses += 1
            continue
        flat = [v for row in m for v in row]
        if any(math.isnan(v) or math.isinf(v) for v in flat):
            nan_poses += 1
    check(results, "every frame has an image file", missing == 0, f"{missing} missing")
    check(results, "poses finite (no NaN/Inf)", nan_poses == 0, f"{nan_poses} bad poses")
    check(
        results,
        "image count == frame count",
        len(image_files) == len(frames),
        f"{len(image_files)} vs {len(frames)}",
    )

    # ---- intrinsics sanity ----
    fx, fy, cx, cy = tj.get("fl_x", 0), tj.get("fl_y", 0), tj.get("cx", 0), tj.get("cy", 0)
    w, h = tj.get("w", 0), tj.get("h", 0)
    check(
        results,
        "intrinsics sane",
        fx > 0 and fy > 0 and 0 < cx < w and 0 < cy < h,
        f"fx={fx:.1f} fy={fy:.1f} c=({cx:.1f},{cy:.1f}) {w}x{h}",
    )

    # ---- depth ----
    depths_dir = os.path.join(root, "depths")
    depth_files = sorted(os.listdir(depths_dir)) if os.path.isdir(depths_dir) else []
    n_depth_refs = sum(1 for fr in frames if fr.get("depth_file_path"))
    scale = tj.get("depth_unit_scale_factor", None)
    check(
        results,
        "depth maps consistent",
        len(depth_files) == n_depth_refs,
        f"{len(depth_files)} PNGs vs {n_depth_refs} refs, scale={scale}",
    )
    if depth_files:
        p = os.path.join(depths_dir, depth_files[0])
        with open(p, "rb") as f:
            sig = f.read(8)
        check(results, "depth PNG signature", sig[:4] == b"\x89PNG", sig[:8].hex())

    # ---- scale sanity ----
    positions = [
        (fr["transform_matrix"][0][3], fr["transform_matrix"][1][3], fr["transform_matrix"][2][3])
        for fr in frames
        if fr.get("transform_matrix")
    ]
    span = 0.0
    minsep = float("inf")
    for i, a in enumerate(positions):
        for b in positions:
            d = math.dist(a, b)
            span = max(span, d)
            if a != b:
                minsep = min(minsep, d)
    check(
        results,
        "camera scale sanity (0.3 m - 200 m span)",
        0.3 <= span < 200.0,
        f"span={span:.2f} m, min sep={minsep:.3f} m",
    )

    # ---- COLMAP ----
    sparse = os.path.join(root, "sparse", "0")
    cams_p = os.path.join(sparse, "cameras.txt")
    imgs_p = os.path.join(sparse, "images.txt")
    pts_p = os.path.join(sparse, "points3D.txt")
    colmap_ok = all(os.path.isfile(p) for p in (cams_p, imgs_p, pts_p))
    check(results, "sparse/0 files present", colmap_ok,
          "cameras.txt, images.txt, points3D.txt")

    if os.path.isfile(imgs_p):
        cam_lines = [l for l in open(imgs_p, encoding="utf-8").read().splitlines()
                     if l.strip() and not l.startswith("#")]
        bad_q = 0
        for l in cam_lines:
            parts = l.split()
            if len(parts) < 8:
                bad_q += 1
                continue
            q = [float(x) for x in parts[1:5]]
            t = [float(x) for x in parts[4 + 1:4 + 4]]
            if abs(quat_norm(q) - 1.0) > 0.01 or any(math.isnan(v) for v in q + t):
                bad_q += 1
        check(
            results,
            "COLMAP images.txt",
            len(cam_lines) == len(frames) and bad_q == 0,
            f"{len(cam_lines)} cameras, {bad_q} invalid quaternion/translation lines",
        )

    if os.path.isfile(pts_p):
        pts_lines = [l for l in open(pts_p, encoding="utf-8").read().splitlines()
                     if l.strip() and not l.startswith("#")]
        nan_p = 0
        for l in pts_lines[:2000]:
            parts = l.split()
            if len(parts) >= 4:
                xyz = [float(x) for x in parts[1:4]]
                if any(math.isnan(v) or math.isinf(v) for v in xyz):
                    nan_p += 1
        check(results, "COLMAP points3D.txt", len(pts_lines) > 100 and nan_p == 0,
              f"{len(pts_lines)} points, {nan_p} NaN")

    # ---- PLY ----
    ply_p = os.path.join(root, "pointcloud.ply")
    if os.path.isfile(ply_p):
        with open(ply_p, "rb") as f:
            head = f.read(600).decode("ascii", errors="replace")
        n_pts = 0
        binary = "binary_little_endian" in head
        for line in head.splitlines():
            if line.startswith("element vertex"):
                n_pts = int(line.split()[-1])
        size = os.path.getsize(ply_p)
        expect = n_pts * 15 if binary else n_pts * 40
        check(results, "pointcloud.ply", n_pts > 100 and size > expect * 0.8,
              f"{n_pts} points ({'binary' if binary else 'ascii'}), {size} bytes")
    else:
        check(results, "pointcloud.ply", False, "missing")

    # ---- optional: verify ARKit->COLMAP conversion matches transforms.json ----
    if do_pose_check and os.path.isfile(imgs_p):
        print("\nCross-checking ARKit -> COLMAP conversion:")
        cam_lines = [l for l in open(imgs_p, encoding="utf-8").read().splitlines()
                     if l.strip() and not l.startswith("#")]
        worst = 0.0
        for i, fr in enumerate(frames[: len(cam_lines)]):
            m = fr["transform_matrix"]
            q, t = arkit_c2w_to_colmap_w2c(m)
            parts = cam_lines[i].split()
            qf = [float(x) for x in parts[1:5]]
            tf = [float(x) for x in parts[5:8]]
            # compare rotation via matrix distance and translation directly
            dq = max(abs(q[i] - qf[i]) for i in range(4))
            dt = max(abs(t[i] - tf[i]) for i in range(3))
            worst = max(worst, dq, dt)
        check(results, "images.txt matches transforms.json conversion", worst < 1e-3,
              f"max deviation {worst:.2e}")

    # ---- extras ----
    for extra in ("metadata.json",):
        p = os.path.join(root, extra)
        check(results, extra, os.path.isfile(p),
              f"{os.path.getsize(p)} bytes" if os.path.isfile(p) else "missing")
    if not is_sample:
        p = os.path.join(root, "video.mp4")
        check(results, "video.mp4", os.path.isfile(p),
              f"{os.path.getsize(p)} bytes" if os.path.isfile(p) else "missing (original recording)")

    print()
    failed = [r for r in results if not r[1]]
    if failed:
        print(f"RESULT: FAIL ({len(failed)} of {len(results)} checks failed)")
        return 1
    print(f"RESULT: PASS ({len(results)} checks)")
    print("Open this folder in Spirula Studio (GUI dataset screen or `spirula train <folder>`).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
