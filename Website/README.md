# backglow.jandeboer.de

Static landing and docs page in German (`/`) and English (`/en/`), like the app. Every page links to its counterpart and declares it with `hreflang`; keep both versions in step when editing. No build step, no scripts, no cookies, no external resources.

| German | English |
| --- | --- |
| `/` | `/en/` |
| `/docs/` | `/en/docs/` |
| `/datenschutz/` | `/en/privacy/` |
| `/impressum/` | `/en/legal/` |

- `public/`: the site. Screenshots in `public/assets/screens/<language>/` come from `Backglow.app --screenshots <folder> -AppleLanguages "(en)"` (dark variants, converted to 1600 px JPEG), so they show the demo image and no private screen content. `assets/icon.png` is an `ictool` render of `AppBundle/Backglow.icon`.
- `artwork/`: Blender sources for the two lighting states in `public/assets/backglow.webp` and `public/assets/backglow-off.webp`. Only the WebP files ship with the page.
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

The optional artwork workflow uses Blender 5.3 with Cycles and the WebP encoder `cwebp`. From the repository root, run these commands in a shell. Use a fresh output directory to keep any hand-edited scenes.

```sh
export DEST="$(mktemp -d)"
blender -b --factory-startup --python-exit-code 1 -P Website/artwork/lake.py
blender -b --factory-startup --python-exit-code 1 -P Website/artwork/desk.py
cwebp -q 90 -m 6 -sharp_yuv "$DEST/Backglow.png" -o Website/public/assets/backglow.webp
cwebp -q 90 -m 6 -sharp_yuv "$DEST/Backglow-off.png" -o Website/public/assets/backglow-off.webp
```

`Afterglow.blend` contains the procedural lake, terrain and sky. The second script packs its rendered PNG into `Backglow.blend` and samples its edges in linear light. It adjusts saturation and brightness for the illustration. The 56 area lights approximate groups of LEDs, without modeling a particular strip or calibration. Frame 1 powers them on and frame 2 powers them off. The display, room lighting and camera stay fixed. To change the landscape, render it first and rerun the desk script to resample the colors.

Keep both renders at 2:1. The camera places the monitor axis at two thirds of the image width. The mobile layout crops the left third so the display sits in the middle. Adjust the panel angle on the `Panel tilt` object to rotate the screen and LEDs together. If the aspect ratio or resolution changes, update the HTML dimensions, Open Graph metadata and mobile crop in both languages.

## Privacy

The privacy policy relies on nginx and Traefik keeping no access logs, as set in `deploy/`. When the app's privacy-relevant behavior changes (network access, telemetry, what is stored), update `public/datenschutz/` before releasing.
