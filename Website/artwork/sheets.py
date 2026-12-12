"""Pack the Cycles orbit into scroll-stepped WebP contact sheets for the CSS keyframes."""

import json
import sys
from pathlib import Path

import cv2
import numpy as np

root = Path(__file__).resolve().parents[1] / "public"
dest = root / "assets/orbit"
dest.mkdir(parents=True, exist_ok=True)
source = Path(sys.argv[1])
cv2.setNumThreads(3)


def glow(image, lenses):
    """Composite projected LED apertures with a sharp core and wider scattered light."""
    height, width = image.shape[:2]
    light = np.zeros_like(image)
    for color, poly in lenses:
        points = np.float32(poly)
        rgb = np.float32(color)
        rgb = np.power(rgb / max(np.max(rgb), 0.1), 2.45)
        rgb = (0.03 + 0.97 * rgb) * 255
        cv2.fillConvexPoly(light, np.int32(points * 16), rgb[::-1].tolist(), cv2.LINE_AA, shift=4)
    if not light.any():
        return image
    aperture = light.astype(np.float32) / 255
    base = image.astype(np.float32) / 255
    # Keep chroma in the halo even where the very center clips to white.
    fog = cv2.blur(aperture, (3, 3)) * 0.65
    for scale, sigma, intensity in [(2, 4, 1.15), (4, 12, 1.3), (8, 36, 2.5), (16, 105, 5)]:
        smaller = cv2.resize(
            aperture, (width // scale, height // scale), interpolation=cv2.INTER_AREA
        )
        bloom = cv2.GaussianBlur(smaller, (0, 0), sigma / scale)
        fog += cv2.resize(bloom, (width, height)) * intensity
    rgb = base + (1 - base) * (1 - np.exp(-fog)) + aperture * 1.15
    return np.clip(rgb * 255, 0, 255).astype(np.uint8)


def frame(number, lit):
    folder = "off" if not lit and number <= 72 else "frames"
    path = source / folder / f"{number:03}.png"
    image = cv2.imread(str(path))
    if image is None:
        raise FileNotFoundError(path)
    if lit:
        image = glow(image, json.loads(path.with_suffix(".json").read_text()))
    return cv2.resize(image, (1024, 512), interpolation=cv2.INTER_AREA)


if __name__ == "__main__":
    for group in range(12):
        for lit in (True, False):
            suffix = "" if lit else "-off"
            images = [frame(group * 8 + i + 1, lit) for i in range(8)]
            sheet = np.vstack([np.hstack(images[:4]), np.hstack(images[4:])])
            cv2.imwrite(
                str(dest / f"{group:02}{suffix}.webp"), sheet, [cv2.IMWRITE_WEBP_QUALITY, 87]
            )
