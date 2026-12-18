#!/usr/bin/env python3
"""
Generate a small synthetic SplatScan dataset with the exact layout the iOS app
exports. Two uses:

  1. Self-test for tools/validate_dataset.py (run both, then the validator).
  2. Lets you dry-run Spirula Studio's dataset import on Windows BEFORE your
     first real capture: cameras circle a point-cloud object, and every file
     (transforms.json, images/, depths/, sparse/0, pointcloud.ply) is written
     with the same conventions as the app (ARKit/OpenGL poses, PINHOLE
     intrinsics, 16-bit mm depth PNGs, COLMAP conversion via colmap_math).

    python make_sample_dataset.py out_folder
"""
import math
import os
import random
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from colmap_math import arkit_c2w_to_colmap_w2c  # noqa: E402


def rot_y(deg):
    a = math.radians(deg)
    return [
        [math.cos(a), 0.0, math.sin(a)],
        [0.0, 1.0, 0.0],
        [-math.sin(a), 0.0, math.cos(a)],
    ]


def c2w_for(orbit_deg, radius=2.0, height=1.2, look_at=(0, 0.8, 0)):
    """Camera-to-world for a camera on a circle looking at a target
    (ARKit/OpenGL: camera looks -Z, +Y up)."""
    a = math.radians(orbit_deg)
    pos = [radius * math.cos(a), height, radius * math.sin(a)]
    # world -> camera: build camera axes
    fwd = [look_at[0] - pos[0], look_at[1] - pos[1], look_at[2] - pos[2]]
    n = math.sqrt(sum(v * v for v in fwd))
    fwd = [v / n for v in fwd]
    # camera -Z is forward -> camera +Z is backward
    zc = [-fwd[0], -fwd[1], -fwd[2]]
    up_w = [0.0, 1.0, 0.0]
    xc = [
        up_w[1] * zc[2] - up_w[2] * zc[1],
        up_w[2] * zc[0] - up_w[0] * zc[2],
        up_w[0] * zc[1] - up_w[1] * zc[0],
    ]
    n2 = math.sqrt(sum(v * v for v in xc))
    xc = [v / n2 for v in xc]
    yc = [
        zc[1] * xc[2] - zc[2] * xc[1],
        zc[2] * xc[0] - zc[0] * xc[2],
        zc[0] * xc[1] - zc[1] * xc[0],
    ]
    return [
        [xc[0], yc[0], zc[0], pos[0]],
        [xc[1], yc[1], zc[1], pos[1]],
        [xc[2], yc[2], zc[2], pos[2]],
        [0.0, 0.0, 0.0, 1.0],
    ]


def write_jpeg(path, w, h, tint):
    # tiny valid JPEG via pure bytes is overkill; write a minimal PGM-named-as-JPG
    # would fail Spirula's loader. Use Pillow if available, else skip.
    try:
        from PIL import Image
        import random as rnd
        img = Image.new("RGB", (w, h))
        px = img.load()
        rnd.seed(w * h + tint)
        for y in range(h):
            base = int(90 + 60 * math.sin(y / 9.0 + tint))
            for x in range(w):
                v = max(0, min(255, base + rnd.randint(-14, 14) + x))
                px[x, y] = (v, v, (v + tint * 7) % 256)
        img.save(path, "JPEG", quality=90)
        return True
    except Exception:
        return False


def write_depth_png(path, w, h):
    try:
        from PIL import Image
        mm = []
        for y in range(h):
            for x in range(w):
                d = 1.5 + 0.5 * math.sin(x / 17.0) + 0.2 * math.cos(y / 23.0)
                mm.append(int(max(1, d * 1000)))
        img = Image.new("I;16", (w, h))
        img.putdata(mm)
        img.save(path, "PNG")
        return True
    except Exception:
        return False


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "sample_dataset"
    os.makedirs(out, exist_ok=True)
    for sub in ("images", "depths", os.path.join("sparse", "0")):
        os.makedirs(os.path.join(out, sub), exist_ok=True)

    W, H = 640, 480
    FX = FY = 500.0
    CX, CY = W / 2, H / 2
    N = 24
    rng = random.Random(7)

    frames = []
    lines_txt = []
    for i in range(N):
        deg = 360.0 * i / N
        c2w = c2w_for(deg)
        name = f"{i:04d}.jpg"
        frames.append({
            "file_path": f"images/{name}",
            "transform_matrix": c2w,
            "depth_file_path": f"depths/{i:04d}.png",
            "timestamp": round(i * 0.4, 6),
        })
        write_jpeg(os.path.join(out, "images", name), W, H, i)
        write_depth_png(os.path.join(out, "depths", f"{i:04d}.png"), 64, 48)
        q, t = arkit_c2w_to_colmap_w2c(c2w)
        lines_txt.append(
            f"{i+1} {q[0]:.9f} {q[1]:.9f} {q[2]:.9f} {q[3]:.9f} "
            f"{t[0]:.9f} {t[1]:.9f} {t[2]:.9f} 1 {name}"
        )
        lines_txt.append("")

    with open(os.path.join(out, "transforms.json"), "w", encoding="utf-8") as f:
        import json
        json.dump({
            "camera_model": "PINHOLE",
            "w": W, "h": H,
            "fl_x": FX, "fl_y": FY,
            "cx": CX, "cy": CY,
            "depth_unit_scale_factor": 0.001,
            "ply_file_path": "pointcloud.ply",
            "frames": frames,
        }, f, indent=2)

    with open(os.path.join(out, "sparse", "0", "cameras.txt"), "w") as f:
        f.write("# Sample synthetic dataset (SplatScan tools)\n")
        f.write(f"1 PINHOLE {W} {H} {FX} {FY} {CX} {CY}\n")
    with open(os.path.join(out, "sparse", "0", "images.txt"), "w") as f:
        f.write("# Converted from ARKit poses: R_colmap = diag(1,-1,-1) * R_arkit_w2c\n")
        f.write("\n".join(lines_txt) + "\n")

    # synthetic object: sphere of points, colored, binary PLY
    pts = []
    for _ in range(20000):
        u = rng.uniform(0, 2 * math.pi)
        v = rng.uniform(-1, 1)
        r = 0.6 + rng.uniform(-0.02, 0.02)
        x = r * math.sqrt(1 - v * v) * math.cos(u)
        y = 0.8 + r * v
        z = r * math.sqrt(1 - v * v) * math.sin(u)
        pts.append((x, y, z, int(127 + 127 * math.sin(x * 5)) & 0xFF,
                    int(127 + 127 * math.cos(y * 5)) & 0xFF, 160))
    with open(os.path.join(out, "pointcloud.ply"), "wb") as f:
        f.write(b"ply\nformat binary_little_endian 1.0\n")
        f.write(f"element vertex {len(pts)}\n".encode())
        f.write(b"property float x\nproperty float y\nproperty float z\n")
        f.write(b"property uchar red\nproperty uchar green\nproperty uchar blue\n")
        f.write(b"end_header\n")
        for x, y, z, r, g, b in pts:
            f.write(struct.pack("<fffBBB", x, y, z, r, g, b))
    with open(os.path.join(out, "sparse", "0", "points3D.txt"), "w") as f:
        f.write("# Synthetic LiDAR-style seed cloud (SplatScan tools)\n")
        for i, (x, y, z, r, g, b) in enumerate(pts[:15000], 1):
            f.write(f"{i} {x:.6f} {y:.6f} {z:.6f} {r} {g} {b} 0\n")

    with open(os.path.join(out, "metadata.json"), "w", encoding="utf-8") as f:
        import json
        json.dump({
            "app": "SplatScan tools - synthetic sample dataset",
            "target_trainer": "Spirula Studio (github.com/harry7557558/spirula-studio)",
            "note": "Generated by tools/make_sample_dataset.py to dry-run the dataset import path",
        }, f, indent=2)

    print(f"sample dataset written to {out} ({N} cameras)")
    print("Next: python validate_dataset.py", out, "--poses --sample")


if __name__ == "__main__":
    main()
