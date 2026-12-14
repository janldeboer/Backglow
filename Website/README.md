# backglow.jandeboer.de

Static landing and docs page in German (`/`) and English (`/en/`), like the app. Every page links to its counterpart and declares it with `hreflang`; keep both versions in step when editing. No site build step, cookies or external resources. Only the homepages load local JavaScript for the interactive preview.

| German | English |
| --- | --- |
| `/` | `/en/` |
| `/docs/` | `/en/docs/` |
| `/datenschutz/` | `/en/privacy/` |
| `/impressum/` | `/en/legal/` |

The language link sits in the footer. nginx picks the language on arrival: a visitor coming from another site, a bookmark or a typed address is sent with a 302 to the counterpart if the first language in `Accept-Language` is not the page's language (German for `de`, English for everything else). Navigation within the site sends `Sec-Fetch-Site: same-origin` and is never redirected, so the footer link always works. Requests without `Accept-Language` or `Sec-Fetch-Site`, such as crawlers, get the page they asked for. The site stores nothing in the browser.

- `public/`: the site. Screenshots in `public/assets/screens/<language>/` come from `Backglow.app --screenshots <folder> -AppleLanguages "(en)"` (dark variants, converted to 1600 px JPEG), so they show the demo image and no private screen content. `assets/icon.png` is an `ictool` render of `AppBundle/Backglow.icon`.
- `artwork/`: Blender and BackglowCore sources for the lighting preview. The page serves a local movie, two still images, the studio model and LED track, with rendered views for older devices.
- `deploy/`: nginx config, Compose project `backglow-website` and the Traefik router file.

## Search and AI metadata

Some facts appear more than once and must be kept in step by hand:

- The FAQ on `/` and `/en/` is repeated word for word in the page's `FAQPage` JSON-LD, and the guide's steps are summarized in `HowTo` JSON-LD on `/docs/` and `/en/docs/`. Change the JSON-LD whenever the visible text changes; Google treats mismatches as spam.
- On a new release, update the version and DMG URL in the download buttons, in the `SoftwareApplication` JSON-LD (`softwareVersion`, `downloadUrl`, `releaseNotes`) and in `llms.txt`.
- `llms.txt` is a plain-English summary for AI assistants and crawlers. Keep its key facts true to the app.
- `sitemap.xml` lists every page with its `hreflang` counterparts; bump `lastmod` for pages whose content changed.

Preview locally:

```sh
python3 -m http.server 4341 --bind 127.0.0.1 --directory Website/public
```

## Rendering the lighting preview

The optional workflow uses Blender 5.3 with Cycles, Swift, Python 3 with NumPy and OpenCV, FFmpeg with libx264 and cwebp. Run from the repository root in a fresh output directory. Set FILM to the [Blender Studio SDR release](https://video.blender.org/w/4pSeQCu9XXz9wWMh5gTNMf) (2578 × 1080 at 24 fps, SHA-256 `1fa17c5b96ff5c838867f4f15c002e128588fc6e8818b21b5fbb6d89efc359bf`).

```sh
export DEST="$(mktemp -d)"
blender -b --factory-startup --python-exit-code 1 -P Website/artwork/lake.py
blender -b --factory-startup --python-exit-code 1 -P Website/artwork/desk.py
swiftc -O Sources/BackglowCore/*.swift Website/artwork/Simulate.swift -o "$DEST/Simulate"
python3 Website/artwork/movie.py "$FILM" --prepare
blender -b "$DEST/Backglow.blend" --python-exit-code 1 -P Website/artwork/animate.py
blender -b "$DEST/Backglow.blend" --python-exit-code 1 -P Website/artwork/transport.py
python3 Website/artwork/movie.py "$FILM"
cp "$DEST/backglow.mp4" Website/public/assets/
for name in backglow backglow-off; do
  cwebp -q 90 -sharp_yuv "$DEST/movie-$name.png" -o "Website/public/assets/$name.webp"
done
```

The lake and original desk scripts build the base scene. The animation replaces the original lights and texture. Keep `Screen.mp4` beside `Backglow-WS2812B.blend`. The latter has all 240 frames keyed for direct Cycles rendering. `Rear.png` is an inspection view with the wall removed.

- The simulated 27-inch display has a 10° tilt. The strip follows a 36 × 20 perimeter with corners counted once, starting at top left and going clockwise as seen from the front. That gives 108 WS2812B packages at 60 per metre (1.80 m). The 10 mm ribbon, 5 mm packages and 4 mm diffuse apertures are modeling assumptions.
- The edit is sampled at 960 × 540 and 24 fps by the CPU reference path from BackglowCore, with saturation 1.65, gamma 1.45 and smoothing 0.25. It uses 60 Hz Adalight updates, simulated at 230400 baud. One warm-up pass preserves the spring state across the loop. The average drive accounts for the firmware brightness of 50/255. The optical output and exposure are illustrative and have not been calibrated against a physical strip.
- For the web encode, Cycles bakes the room and each LED separately. The compositor combines the contributions in linear light and approximates display reflections with eight emitting regions. Delete the generated transport directory before changing the geometry or materials.
- The two 1920 × 960 views share one square H.264 frame. CSS reveals one half at a time to keep the switch synchronized. The screen axis is at two thirds of the width, centered after cropping on mobile. Still images support reduced motion and a manual switch to a static preview.

### Live scroll preview

`public/assets/live/start.js` starts the Three.js renderer when WebGL 2 is available and the viewer has not requested reduced motion. The two Three.js r180 modules and their MIT license are in `public/assets/vendor/`. Serve these files, the model and the LED track from the same origin. The preview does not use a CDN, capture the visitor's screen or send any interaction data.

The video is the only clock. An opaque canvas draws the same 3D scene at rest and in motion. The video supplies the LCD, the inset and animated lighting on the surfaces seen by the original Cycles camera. A single render pass at startup records material IDs and depth. The shader checks both before projecting the film onto the geometry and reduces the contribution at grazing angles. This keeps the original highlight on the foot without projecting it through the stand. The desk uses a separate overhead Cycles bake to preserve shadows when objects move across the view. The simulated 60 Hz RGB track runs for the same ten seconds. Linear interpolation and repeat wrapping keep the strip aligned with playback through a pause or loop. The film and LED output pause when the scene leaves the viewport. The camera independently follows the scroll offset with short time-based damping.

`export_live.py` triangulates the evaluated Blender meshes in metres with Z up. `studio.js` decodes the indexed mesh and draws the 108 emitters as instances. `materials.js` approximates wood, metal, contact shadows, wall spill and optical bloom in WebGL. The wall uses the inward view of the slab at the desk edge. It leaves the frame as the camera turns, before the camera crosses its plane. The lower rail lights the stand according to the angle of emission and the receiving surface normal. The live camera descends to the lower rail to show its color changes during the darker shots.

After preparing the film and keyed Blender scene above, rebuild the browser data from the repository root.

```sh
DEST="Website/public/assets/live" blender -b "$DEST/Backglow-WS2812B.blend" --python-exit-code 1 -P Website/artwork/export_live.py
cp "$DEST/rgb.bin" Website/public/assets/live/strip.bin
blender -b "$DEST/Backglow-WS2812B.blend" --python-exit-code 1 -P Website/artwork/table.py
cwebp -q 91 "$DEST/desk.png" -o Website/public/assets/live/desk.webp
```

After installing the new assets, replace the two provisional stills with the corresponding first canvas frames. Capture at 1920 × 960 before the CSS mask, with playback paused at zero and the lights on and off. Encode each WebP at quality 92 with sharp YUV. The stills cover model loading and reduced motion.

In windows at least 600 px wide and 700 px tall with a width-to-height ratio of 9:5 or less, the introduction sits below the monitor. The controls and copy take their natural height and the 2:1 frame fits the remaining space. At 1280 × 800 and 1440 × 900, check that the heading stays level through the full scroll distance in both the live and rendered tours, then moves up with the scene.

Check both homepages at narrow and wide sizes. With playback paused, check the first 10% of travel in both directions. The canvas should stay visible at full opacity, the keyboard should have a single outline, and the reflection on the foot should follow the metal. Scroll slowly past the side, stop at the back for a full loop, pause, toggle lighting, then reverse direction. Around 70% travel, pause on the bright orange shot. The lower rail should toggle without a colored band appearing across the back of the stand. With WebGL disabled the pre-rendered path should load. With reduced motion there should be no extra scroll distance or model download.

### Rendered scroll fallback

Without JavaScript or WebGL the landing pages use a sticky hero and a CSS view timeline. Where supported, the rendered tour shows the first still from the start and native scrolling in either direction selects one of 96 camera positions. Each of the 12 layers shows eight views in a 4 × 2 WebP sheet. The light switch changes sheets without moving the camera. Browsers without scroll timelines or with reduced motion use the original hero without the extra scrolling distance.

To regenerate the sheets after building the keyed Blender file above, run these commands from the repository root. Leave `Screen.mp4` next to the Blender file.

```sh
DEST="$DEST/frames" blender -b "$DEST/Backglow-WS2812B.blend" --python-exit-code 1 -P Website/artwork/orbit.py
UNLIT=1 DEST="$DEST/off" blender -b "$DEST/Backglow-WS2812B.blend" --python-exit-code 1 -P Website/artwork/orbit.py
python3 Website/artwork/sheets.py "$DEST"
```

The orbit starts on the same island view as the posters. It keeps this frame fixed while moving through 130° around the right edge. The wall fades away to open the view. For the close-up the model adds illustrative copper contacts and capacitors. Each 4 mm emitting surface is projected from the actual light transform, with glow added in the compositor. The unlit pass renders separately until the camera clears the lit foot of the stand. Then both states share the same camera plate, with the emitters visible only in the lit version.

### Film credit

[Singularity](https://studio.blender.org/projects/singularity/) · (CC) Blender Foundation | [studio.blender.org](https://studio.blender.org/) · [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The movie and posters include cropped, silent excerpts (03:25–03:30 and 05:18.5–05:25.5) with crossfades, composited into the display. Keep the attribution in both page footers when redistributing the media.

## Privacy

The privacy policy relies on nginx and Traefik keeping no access logs, as set in `deploy/`. When the app's privacy-relevant behavior changes (network access, telemetry, what is stored), update `public/datenschutz/` before releasing.
