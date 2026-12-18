"""
ARKit -> COLMAP / Nerfstudio coordinate math.

Reference implementation used by tools/validate_dataset.py and mirrored by
the Swift exporter. Conventions (also documented in every metadata.json):

  ARKit camera frame:  +X right, +Y up, -Z forward (OpenGL style).
  COLMAP camera frame: +X right, +Y down, +Z forward (OpenCV style).

  transforms.json (Nerfstudio): camera-to-world, OpenGL convention - the ARKit
  camera-to-world matrix is written unchanged.

  COLMAP images.txt: world-to-camera (qw qx qy qz tx ty tz), OpenCV convention:
      R_colmap = F * R_arkit_w2c
      t_colmap = F * t_arkit_w2c
  with F = diag(1, -1, -1) applied in camera coordinates.
  COLMAP world axes == ARKit world axes (gravity aligned, +Y up).
"""
import math


def quat_from_matrix(m):
    """Rotation matrix (3x3, row-major list of lists) -> (qw, qx, qy, qz).
    Shepperd's method; verified against known rotations."""
    tr = m[0][0] + m[1][1] + m[2][2]
    if tr > 0:
        s = math.sqrt(tr + 1.0) * 2
        qw = 0.25 * s
        qx = (m[2][1] - m[1][2]) / s
        qy = (m[0][2] - m[2][0]) / s
        qz = (m[1][0] - m[0][1]) / s
    elif m[0][0] > m[1][1] and m[0][0] > m[2][2]:
        s = math.sqrt(1.0 + m[0][0] - m[1][1] - m[2][2]) * 2
        qw = (m[2][1] - m[1][2]) / s
        qx = 0.25 * s
        qy = (m[0][1] + m[1][0]) / s
        qz = (m[0][2] + m[2][0]) / s
    elif m[1][1] > m[2][2]:
        s = math.sqrt(1.0 + m[1][1] - m[0][0] - m[2][2]) * 2
        qw = (m[0][2] - m[2][0]) / s
        qx = (m[0][1] + m[1][0]) / s
        qy = 0.25 * s
        qz = (m[1][2] + m[2][1]) / s
    else:
        s = math.sqrt(1.0 + m[2][2] - m[0][0] - m[1][1]) * 2
        qw = (m[1][0] - m[0][1]) / s
        qx = (m[0][2] + m[2][0]) / s
        qy = (m[1][2] + m[2][1]) / s
        qz = 0.25 * s
    n = math.sqrt(qw * qw + qx * qx + qy * qy + qz * qz)
    return (qw / n, qx / n, qy / n, qz / n)


def mat_mul(a, b):
    n, k, m2 = len(a), len(b), len(b[0])
    return [
        [sum(a[i][t] * b[t][j] for t in range(k)) for j in range(m2)]
        for i in range(n)
    ]


def mat_transpose(a):
    return [list(row) for row in zip(*a)]


def invert_rt(m):
    """Invert a rigid 4x4 transform (R rotation, t translation)."""
    R = [[m[i][j] for j in range(3)] for i in range(3)]
    t = [m[i][3] for i in range(3)]
    Rt = mat_transpose(R)
    t_inv = [-sum(Rt[i][j] * t[j] for j in range(3)) for i in range(3)]
    out = [[0.0] * 4 for _ in range(4)]
    for i in range(3):
        for j in range(3):
            out[i][j] = Rt[i][j]
        out[i][3] = t_inv[i]
    out[3][3] = 1.0
    return out


F = [[1.0, 0.0, 0.0], [0.0, -1.0, 0.0], [0.0, 0.0, -1.0]]


def arkit_c2w_to_colmap_w2c(c2w_4x4):
    """ARKit camera-to-world (OpenGL) -> COLMAP world-to-camera (OpenCV).
    Returns ((qw, qx, qy, qz), (tx, ty, tz))."""
    w2c_arkit = invert_rt(c2w_4x4)
    R_a = [[w2c_arkit[i][j] for j in range(3)] for i in range(3)]
    t_a = [w2c_arkit[i][3] for i in range(3)]
    R_c = mat_mul(F, R_a)
    t_c = [sum(F[i][j] * t_a[j] for j in range(3)) for i in range(3)]
    return quat_from_matrix(R_c), tuple(t_c)
