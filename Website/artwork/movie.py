"""Recombine Cycles lighting passes with the Singularity edit for the home page."""

import os
import subprocess
import sys
from pathlib import Path

import cv2
import numpy as np

out = Path(os.environ["DEST"]).resolve()
passes = out / "transport"
fps = 24
width, height = 1920, 960
cv2.setNumThreads(4)


def shot(start, seconds, x):
    # Source is Blender Studio's 2578x1080 SDR distribution, 24 fps.
    cmd = [
        "ffmpeg",
        "-v",
        "error",
        "-ss",
        str(start),
        "-i",
        sys.argv[1],
        "-frames:v",
        str(seconds * fps),
        "-an",
        "-vf",
        f"crop=1920:1080:{x}:0,scale=960:540:in_color_matrix=bt709:flags=lanczos",
        "-pix_fmt",
        "rgb24",
        "-f",
        "rawvideo",
        "-",
    ]
    data = subprocess.check_output(cmd)
    return np.frombuffer(data, np.uint8).reshape(seconds * fps, 540, 960, 3)


def edit():
    # One second of overlap at each cut, including across the loop boundary.
    gold = shot(205, 5, 656)
    sea = shot(318.5, 7, 330)
    for a, b in [(gold, sea), (sea, gold)]:
        yield from a[fps:-fps]
        for j in range(fps):
            mix = 0.5 - 0.5 * np.cos(np.pi * j / fps)
            yield cv2.addWeighted(a[-fps + j], 1 - mix, b[j], mix, 0)


srgb = np.arange(256, dtype=np.float32) / 255
decode = np.where(srgb < 0.04045, srgb / 12.92, ((srgb + 0.055) / 1.055) ** 2.4)


def simulate(frames):
    # Feed the exact screen edit to the app's CPU reference path.
    with (out / "rgb.bin").open("wb") as stream:
        with subprocess.Popen([str(out / "Simulate")], stdin=subprocess.PIPE, stdout=stream) as app:
            for frame in frames:
                app.stdin.write(cv2.cvtColor(frame, cv2.COLOR_RGB2BGRA).tobytes())
            app.stdin.close()
            if app.wait():
                raise RuntimeError("BackglowCore simulation failed")
    rgb = np.fromfile(out / "rgb.bin", np.uint8).reshape(600, 108, 3)
    # Integrate 60 Hz output over each 24 fps exposure on a 120 Hz time grid.
    pwm = np.repeat(rgb, 2, axis=0).reshape(240, 5, 108, 3).mean(1, dtype=np.float32)
    # Average duty cycle, including FastLED.setBrightness(50) in the firmware.
    # Scene exposure uses 0.1632 Cycles units per full-white emitter, baked at 0.032.
    weights = (pwm / 255) * (50 / 255) * (0.1632 / 0.032)
    np.save(out / "weights", weights)
    return weights


def edit_file(frames):
    cmd = [
        "ffmpeg",
        "-v",
        "error",
        "-y",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-s",
        "960x540",
        "-r",
        str(fps),
        "-i",
        "-",
        "-an",
        "-pix_fmt",
        "yuv420p",
        "-c:v",
        "libx264",
        "-crf",
        "13",
        str(out / "Screen.mp4"),
    ]
    subprocess.run(cmd, input=b"".join(frame.tobytes() for frame in frames), check=True)


def transport(names):
    # Matrix of scene-linear contributions per channel and light.
    planes = np.stack([np.load(passes / (n + ".npy")) for n in names])
    return np.ascontiguousarray(planes.transpose(3, 0, 1, 2).reshape(3, len(names), -1))


def bounce(matrix, weights):
    edge = int(np.sqrt(matrix.shape[2] * 2))
    channels = [
        cv2.gemm(w[None], m, 1, None, 0).reshape(edge // 2, edge) for w, m in zip(weights.T, matrix)
    ]
    return cv2.resize(cv2.merge(channels), (width, height), interpolation=cv2.INTER_LINEAR)


def display(linear):
    # Khronos PBR Neutral shoulder and black offset, then sRGB output.
    low = np.minimum(np.minimum(linear[:, :, 0], linear[:, :, 1]), linear[:, :, 2])
    offset = np.where(low < 0.08, low - 6.25 * low * low, 0.04)
    rgb = cv2.subtract(linear, cv2.merge([offset] * 3))
    hot = (rgb[:, :, 0] > 0.76) | (rgb[:, :, 1] > 0.76) | (rgb[:, :, 2] > 0.76)
    peaks = rgb[hot].max(1, keepdims=True)
    mapped = 1 - 0.24**2 / (peaks - 0.52)
    rgb[hot] = mapped + (rgb[hot] * mapped / peaks - mapped) / (1 + 0.15 * (peaks - mapped))
    return encode[np.clip(rgb * 32767, 0, 32767).astype(np.uint16)]


v = np.arange(32768) / 32767
encode = np.rint(255 * np.where(v < 0.0031308, 12.92 * v, 1.055 * v ** (1 / 2.4) - 0.055)).astype(
    np.uint8
)


def main():
    frames = list(edit())
    frames = frames[138:] + frames[:138]  # Start above the islands.
    smooth = simulate(frames)
    if "--prepare" in sys.argv:
        edit_file(frames)
        return
    room = np.load(passes / "room.npy")
    rails = transport([f"led{i}" for i in range(108)])
    panel = transport([f"panel{i}" for i in range(8)])
    corners = np.load(passes / "lcd.npy") * [width, height] - 0.5
    x, y = np.floor(corners.min(0)).astype(int)
    w, h = np.ceil(corners.max(0)).astype(int) - [x - 1, y - 1]
    region = np.s_[y : y + h, x : x + w]
    project = cv2.getPerspectiveTransform(
        np.float32([[0, 540], [960, 540], [960, 0], [0, 0]]) - 0.5, np.float32(corners - [x, y])
    )
    cmd = [
        "ffmpeg",
        "-v",
        "error",
        "-y",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-s",
        f"{width}x{height * 2}",
        "-r",
        str(fps),
        "-i",
        "-",
        "-an",
        "-vf",
        "scale=out_color_matrix=bt709,format=yuv420p",
        "-colorspace",
        "bt709",
        "-color_primaries",
        "bt709",
        "-color_trc",
        "bt709",
        "-c:v",
        "libx264",
        "-crf",
        "22",
        "-preset",
        "medium",
        "-movflags",
        "+faststart",
        str(out / "backglow.mp4"),
    ]
    with subprocess.Popen(cmd, stdin=subprocess.PIPE) as encoder:
        for i, frame in enumerate(frames):
            if i % fps == 0:
                print(i, flush=True)
            lcd = cv2.resize(decode[frame[::-1]], (4, 2), interpolation=cv2.INTER_AREA)
            unlit = room + bounce(panel, lcd.reshape(8, 3))
            screen = cv2.warpPerspective(decode[frame] * 1.35, project, (w, h))
            unlit[region] += screen
            lit = unlit + bounce(rails, smooth[i])
            for view, name in [(lit, "backglow"), (unlit, "backglow-off")]:
                pixels = display(view)
                if i == 0:
                    cv2.imwrite(str(out / ("movie-" + name + ".png")), pixels[:, :, ::-1])
                encoder.stdin.write(pixels.tobytes())
        encoder.stdin.close()
        if encoder.wait():
            raise RuntimeError("Movie encoding failed")


if __name__ == "__main__":
    main()
