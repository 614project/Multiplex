# Multiplex

Multiplex batches Stable Diffusion txt2img, img2img and inpainting requests across many prompt cells. Each project keeps
shared generation settings, each cell adds its own prompt and optional overrides, and one press of
**Generate** runs every cell (or only the selected ones) against a Stable Diffusion WebUI (A1111) or ComfyUI
server.

It is a Flutter / Material 3 rebuild of the Windows-only
[WebuiMultiflex](https://github.com/614project/WebuiMultiflex). The generation engine is a direct port, and it
runs on Windows, macOS, Linux, Android and iOS. The desktop layout follows the original app. Phones get their
own design.

![Desktop workspace](docs/screenshots/desktop-workspace.png)

## Download

Get the latest build from the [Releases page](https://github.com/614project/Multiplex/releases/latest):

| Platform | File |
| --- | --- |
| Windows 10/11 x64 | `…-windows-x64-setup.exe` (installer) or `…-windows-x64.zip` (portable) |
| macOS 12+ | `…-macos.dmg` (Apple silicon and Intel) |
| Linux x64 | `…-linux-x64.deb` (Debian, Ubuntu) or `…-linux-x64.tar.gz` |
| Android 7.0+ | `…-android.apk` |
| iOS 15+ | `…-ios-unsigned.ipa`, to sideload with AltStore or Sideloadly |

The desktop builds aren't code-signed. Windows SmartScreen asks once (**More info → Run anyway**), and macOS
asks once as well (**System Settings → Privacy & Security → Open Anyway**).

## Features

- Multiple projects, each with its own server, platform, prompts, sampling, checkpoint, LoRAs and Hires.fix.
- Prompt cells with per-cell overrides for steps, CFG, size, seed and negative prompt, and drag-to-reorder.
  Selected cells can be duplicated together (**Duplicate N** on desktop, the copy button in the phone
  selection bar).
- Round-robin repeat: every selected cell is generated once per round until the repeat count is used up.
- A FIFO job queue. Generate and Regenerate keep adding jobs while one is running, and waiting jobs can be
  reordered or removed.
- A two-stage interrupt. The first press stops after the image already requested, and the second
  force-stops the current job. Work left on the server is then cleaned up (queued ComfyUI prompts,
  Agent Scheduler tasks, a timed-out WebUI request).
- **Image to image**: start from a source image, shared by the project or chosen per cell, with
  denoising strength, resize mode and the output size taken from the source. See
  [Image to image](#image-to-image).
- **Inpainting**: paint a mask on a source image to repaint only part of it, with mask blur, masked content
  and "only masked". See [Inpainting](#inpainting).
- **Drag and drop**: drop images on a cell, the cell list or a source image, and drop project files anywhere
  to import them. See [Drag and drop](#drag-and-drop).
- **Generation keeps going in the background**, with a progress notification and a "finished" alert. See
  [Generating in the background](#generating-in-the-background).
- **In-app updates**: new releases are offered at startup and installed from the app. See [Updates](#updates).
- **Backup and restore** of all data (settings, every project with its images, source images and masks) in one
  `.zip`. See [Backup and restore](#backup-and-restore).
- **Project defaults**: the size, steps, CFG scale, sampler and scheduler new projects start with.
- WebUI generation modes: `Standard`, `Polling (Proxy Safe)` and `Agent Scheduler`. ComfyUI uses built-in
  txt2img and img2img workflows, so no workflow JSON is needed.
- Live previews and progress in the header, the project list and the mobile dock.
- Cell detail page with the image history, a representative image, PNG metadata inspection (WebUI infotext
  and ComfyUI prompt graph), and a **Versus** tournament to pick the best of several images.
- Prompt autocomplete from Danbooru tag lists, plus your own CSV.
- JSON import and export of single projects and multi-project bundles, compatible with WebuiMultiflex files.
- Collect: copy each cell's shown image as a PNG with metadata, a PNG without metadata, or a JPEG.
- Material 3 theming with light and dark modes, a choice of seed colors, and wallpaper-based dynamic color
  where the platform supports it.

## Two layouts

Multiplex picks a layout from the window width rather than the platform, so a narrow desktop window gets the
phone layout and a tablet in landscape gets the desktop one.

| Width | Layout |
| --- | --- |
| < 600 dp | Phone: bottom navigation bar and a generation dock |
| 600–840 dp | Phone layout with a navigation rail |
| ≥ 840 dp | Desktop: collapsible project pane and a tabbed workspace |

### Desktop and tablet

- A collapsible project pane with live progress for every project.
- The workspace has **Cells**, **Settings** and **Queue** tabs. Cells can be shown as a list or as large
  icons. With **Settings → Appearance → Auto size** on, large icons fill the window width in the chosen number
  of columns (also adjustable next to the layout switch), and each cell is as tall as its image's aspect
  ratio needs.
- **Stop**, **Generate**, the repeat stepper and the project menu sit together in the header. The stepper
  and menu don't move when a job starts.
- In the cell detail page, click to select an image, Ctrl/⌘-click to add one, and Shift-click to select a
  range. The check button that appears on hover selects images without a keyboard. Arrow keys step through
  images, `Delete` removes the selection, and `Ctrl+A` selects all.
- Keyboard shortcuts: `Ctrl+Enter` generates and `Ctrl+S` saves. In Versus, `←`/`1` and `→`/`2` pick a
  side and `Esc` goes back.

![Cell detail page](docs/screenshots/desktop-cell-detail.png)

### Phone

The phone layout is built for one hand. It doesn't shrink the desktop screens:

- **Cells** is a two-column gallery of image cards (it can switch to one column). The cell name and its
  overrides are shown on the image. Tap a card to open its images (a cell without images opens the editor),
  or long-press to start selecting cells. Pull down to check the server connection again.
- A **generation dock** sits above the navigation bar. When idle it shows the repeat stepper and Generate
  button. While a job runs it becomes a mini player with the live preview, the progress, a button to queue
  another run, and Stop.
- **Setup** holds the project settings as collapsible cards. Each card shows a one-line summary, so you
  don't have to expand everything to check a value.
- The **cell editor** is a bottom sheet. It includes tag suggestion chips and a preview of the exact prompt
  and parameters that will be sent, with where each part comes from (the global addition from Settings or the
  project's override of it, the project prompt and the cell prompt). The desktop cell dialog has the same
  preview.
- The **image viewer** is full screen: swipe between images, pinch to zoom, and use the thumbnail strip.
  Its action bar has Details, Save to gallery, Share, Generate again and Delete. A selection mode supports
  multi-select, Versus, save and share.
- Switch, create and import projects from the title in the app bar.
- **Settings → Appearance → Full screen** hides the status bar so the app uses the whole screen. Swipe down
  from the top edge to see the status bar for a moment.

![Phone layout](docs/screenshots/mobile.png)

## Image to image

Turn on **Image to image** in the project settings (the **Setup** tab on phones). Each cell then starts
from a source image instead of noise:

- The **project source image** is used by every cell that has no image of its own.
- A **cell source image** replaces the project's for that cell. On desktop, set it with the image button in
  the cell header or the cell menu. On phones, set it in the cell editor. You can also open a result in
  the cell's image history and choose **Use as source image** (the icon next to the star). That is the
  quickest way to keep refining a picture, and it turns image to image on if it was off.
- **Denoising strength** decides how far the result may move away from the source: low values stay close,
  high values follow the prompt. Cells can override it.
- **Resize mode** fits the source to the output size, the same way WebUI does: *Just resize*, *Crop and
  resize*, *Resize and fill* or *Just resize (latent upscale)*.
- **Use the source image size** (on by default) makes each cell's output the size of its source, rounded to
  a multiple of 8. Cell size overrides still apply. Turn it off to use the project's width and height.
- Hires.fix is a text-to-image feature and is ignored while image to image is on.
- Cells without any source image are skipped with one warning. The other cells still run.

Picked images are copied into the project's `sources` folder, so moving or deleting the original file doesn't
break the project. Exports embed the source images, so an imported project has them as well. The cell detail
page marks image to image results with an `img2img` chip and shows their denoising strength.

![Image to image settings](docs/screenshots/img2img-desktop.png)

![Image to image on a phone](docs/screenshots/img2img-mobile.png)

## Inpainting

Inpainting repaints only the part of a source image you paint over; the rest stays as it was.

- In the project settings, choose **Paint mask** next to the project source image. For a single cell, use
  **Paint inpainting mask…** in the cell menu, the source button in the cell header, or the cell editor on
  phones. A cell that uses the project's image gets its own copy of the image for its mask, so other cells
  are not affected.
- The editor has a brush and an eraser with an adjustable size, undo and redo, and **Invert**, **Mask
  everything** and **Clear** in its menu. One finger or the left mouse button paints. Two fingers, the right
  or middle mouse button, or a trackpad move the view, and pinching or scrolling zooms. On a keyboard:
  `Ctrl/⌘+Z` undoes, `Ctrl/⌘+Shift+Z` or `Ctrl+Y` redoes, `B` and `E` switch tools, and `[` and `]` change
  the brush size.
- Masked source images show a brush badge. **Remove mask** goes back to repainting the whole image, and
  choosing a different source image drops its mask.
- The **Inpainting** part of the image to image settings applies to every masked image:
  - **Mask blur** softens the mask edge.
  - **Masked content** sets what the masked area starts from: *Original* (the source, good for changing
    details), *Fill*, *Latent noise* or *Latent nothing* (good for replacing or removing things, with a high
    denoising strength).
  - **Inpaint area**: *Whole picture* generates the whole image and keeps the unmasked part. *Only masked*
    generates just the masked area, plus some padding, at full resolution and pastes it back. That is good
    for small details. *Only masked* is WebUI only.

Masks are stored next to the source images and travel with exports. Inpainted results get an `Inpaint` chip
in the image details.

![Mask editor](docs/screenshots/inpaint-mask-editor.png)

![Inpainting settings](docs/screenshots/inpaint-settings.png)

## Drag and drop

On Windows, macOS and Linux you can drag files from your file manager (or another app) onto
Multiplex:

| Drop | On | Result |
| --- | --- | --- |
| An image | A cell | Becomes the cell's source image |
| An image | The project or cell source image panel | Becomes that source image |
| Images | Anywhere else on the project view | A new cell for each image, named after the file and using it as its source |
| Project files (`.json`) | Anywhere | Imported, like **Import projects** |

Dropping a source image turns image to image on. While you drag, the target under the pointer is outlined and
a bar at the bottom says what a drop will do.

## Backup and restore

**Settings → Backup → Back up all data** writes one `.zip` with the app settings, every project (settings,
cells, generated images, source images and masks) and your custom autocomplete tags. On desktops you choose
the folder; on phones the share sheet saves it to Files, a cloud drive or another app.

**Restore from backup** shows what the backup holds and offers two ways to restore it:

- **Add the projects**: the backup's projects are added next to the current ones, and the settings stay as they
  are. A project that is already here is added as a copy named "… (restored)".
- **Replace everything**: the current projects and settings are deleted and replaced by the backup's. Multiplex
  asks once more before doing this.

Restoring waits until no project is generating. A backup is also the way to move everything to another computer
or phone.

## Project defaults

**Settings → Project defaults** sets the width, height, steps, CFG scale, sampler and scheduler that new projects
start with. Existing projects keep their own values; **Apply to …** copies the defaults into the selected
project.

## Updates

Multiplex looks for a new release on GitHub at startup (at most twice a day) and offers it in a banner:

- **Android** downloads the APK and opens the system installer. The first time, Android asks to allow
  Multiplex to install apps.
- **Windows** downloads and starts the installer, which closes Multiplex and updates it in place. Portable
  copies download the zip and show it in its folder, to unpack over the old files.
- **macOS** opens the new disk image; **Linux** opens the `.deb` (or shows the `.tar.gz` of a portable copy).
- **iOS** opens the release page, since sideloaded apps have to be installed with AltStore or Sideloadly.

**Settings → Updates** shows the version, checks on request and turns the startup check off. A release can be
skipped from the banner. Projects and settings stay where they are when updating.

## Generating in the background

Switching to another app doesn't stop a queue:

- **Android** runs a foreground service while generating. Its notification shows the current job and the
  progress, and Multiplex keeps the CPU and Wi-Fi awake until the queue is empty. Android 13 and later ask
  once for permission to show notifications. Some devices still stop optimized apps, so **Settings →
  Background → Battery optimization** opens the system setting where you can allow Multiplex to run
  unrestricted.
- **iOS** gives apps only a few minutes in the background. Multiplex asks for that time and shows the
  progress in a notification. If iOS pauses the app before the queue is done, a notification asks you to
  open it again, and the remaining images then continue.
- **Desktops** keep the computer from going to sleep while generating. When the window loses focus, a
  notification shows the progress (on Windows it is shown once instead of updating).

When a run ends while Multiplex is in the background, a notification says how many images were made and how
many failed. Both behaviors can be turned off under **Settings → Background**.

## Server setup

- **WebUI (A1111 / Forge)**: start it with `--api`. Add `--listen` if the app runs on another device (a phone,
  for example).
- **ComfyUI**: start it with `--listen` if the app runs on another device.
- **Agent Scheduler** mode needs the
  [sd-webui-agent-scheduler](https://github.com/ArtVentureX/sd-webui-agent-scheduler) extension.

How the server address is chosen: the project's API base URL is used if set. Otherwise the global URL
from the app settings is used, and if that is empty too, the platform default (`http://127.0.0.1:7860`
for WebUI, `http://127.0.0.1:8188` for ComfyUI). URLs of the form `http://user:password@host:port` are sent
as HTTP Basic authentication. A URL copied with `/docs`, `/sdapi/v1` or `/agent-scheduler/v1` at the end is
also accepted.

The app allows plain `http://` traffic to LAN servers on Android and iOS. Credentials are never written to
exported JSON.

### API usage

WebUI:
- `POST /sdapi/v1/txt2img`, or `POST /sdapi/v1/img2img` with `init_images`, `denoising_strength` and
  `resize_mode`; inpainting adds `mask`, `mask_blur`, `inpainting_fill`,
  `inpaint_full_res` and `inpaint_full_res_padding`
- `GET /sdapi/v1/progress` and `POST /internal/progress`, for live previews and proxy-safe recovery
- `POST /sdapi/v1/interrupt`
- The Agent Scheduler queue (`/queue/txt2img` or `/queue/img2img`), task and result endpoints
- LoRAs are appended as `<lora:name:weight>`. The checkpoint and CLIP skip are sent in `override_settings`.

ComfyUI:
- `/object_info` lists checkpoints, samplers, schedulers, latent upscale methods and LoRA loaders. The
  metadata is cached per address for 7 days and fetched once per job.
- Generation goes through `/prompt`, then `/history/{id}`, then `/view`. LoRAs are chained through
  `LoraLoader` or `LoraLoaderModelOnly`, and CLIP skip uses `CLIPSetLastLayer`.
- For img2img, each source image is uploaded once per job through `/upload/image` (as
  `multiplex-source-….png`). The workflow then loads it with `LoadImage`, fits it with `ImageScale`
  (`ImagePadForOutpaint` for *Resize and fill*, or `LatentUpscale` after encoding for the latent mode),
  encodes it with `VAEEncode`, and sets the sampler's `denoise`.
- For inpainting, the mask is fitted to the output size the way the source is (the borders that *Resize and
  fill* adds are masked too), blurred, and uploaded once per job and size. The workflow reads it with
  `ImageToMask`, samples only the masked area with `SetLatentNoiseMask` (*Original*) or
  `VAEEncodeForInpaint` (the other masked content options), and pastes the result over the source with
  `ImageCompositeMasked`.

## Prompt composition

- The positive prompt is the global addition from the app settings, then the project prompt, then the cell
  prompt.
- If the project prompt contains `<CELL_PROMPT>`, the cell prompt is inserted there instead of being
  appended.
- The negative prompt is the global addition, then the project negative prompt, then the cell's negative
  override.
- Segments are joined with comma-aware normalization, so duplicated or missing commas are cleaned up.
- The cell editor shows the final prompt and parameters before you generate.

## Migrating from WebuiMultiflex

1. In WebuiMultiflex, choose **Export** (one project) or **Export all** (a bundle).
2. In Multiplex, choose **Import** in the project pane (desktop) or the project switcher (phone).

Both the `WebuiMultiflex.Project` and `WebuiMultiflex.ProjectBundle` formats (PascalCase keys) are read.
Multiplex exports the same shape under the `Multiplex.*` format names. Generated images aren't part of the
JSON, so copy them yourself if you need them. Image to image settings and the embedded `SourceImages` are
Multiplex additions: WebuiMultiflex ignores them and treats such a project as text to image.

Differences from the original:

- Storage is per-project JSON files (`project.json`) instead of SQLite. Writes are atomic (a temporary file is
  written, then renamed) and ordered per project, so an older snapshot never overwrites newer changes.
- Collect writes PNG or JPEG. WebP output was dropped because the Dart image encoder can't write WebP.
- Importing by dropping a JSON file on the window isn't supported yet. Use the Import button.
- The Windows backdrop (Mica) setting is gone. Material 3 seed colors and dynamic color replace it.

## Data layout

The data root is the platform's application support folder, or `MULTIPLEX_DATA_DIR` if that is set:

| Platform | Default location |
| --- | --- |
| Windows | `%APPDATA%\io.github.project614\Multiplex` |
| macOS | `~/Library/Containers/io.github.project614.multiplex/Data/Library/Application Support/io.github.project614.multiplex` |
| Linux | `~/.local/share/io.github.project614.multiplex` |
| Android / iOS | The app's private support directory |

```
<root>/preferences.json
<root>/comfy-metadata-cache.json
<root>/projects/<project-id>/project.json
<root>/projects/<project-id>/cells/<cell-id>/<yyyyMMdd_HHmmssfff>.png
<root>/projects/<project-id>/sources/source-<id>.png              (image to image source images)
<root>/projects/<project-id>/sources/mask-<id>.png                (inpainting masks)
<root>/prompt-autocomplete/{danbooru,extra-quality-tags,custom-tags}.csv
<root>/logs/multiplex.log
```

Image paths are stored relative to the project folder. Imported paths that point outside it are dropped.

## Building

This needs Flutter 3.47 (Dart 3.13) or newer.

```sh
flutter pub get
flutter run                     # the current desktop, or a connected device
flutter build windows --release
flutter build macos --release
flutter build linux --release   # needs clang, cmake, ninja-build, pkg-config and libgtk-3-dev
flutter build apk --release
flutter build ios --release
```

`dynamic_color` is pinned to 1.x. The 2.x line depends on the separate `material_ui` package, whose
`ColorScheme` type doesn't match Flutter's own yet.

Release builds take `--dart-define=MULTIPLEX_VERSION=<version>`, which the settings page shows. The scripts in
`packaging/` turn a release build into the files that are published:

```sh
packaging/linux/package.sh 1.2.0 dist                       # .tar.gz and .deb
packaging/macos/package.sh 1.2.0 dist                       # .dmg
packaging/ios/package.sh 1.2.0 dist                         # unsigned .ipa
pwsh packaging/windows/package.ps1 -Version 1.2.0 -OutputDir dist   # portable .zip and Inno Setup installer
```

The app icon is generated by `tool/icon/generate_icon.py`; its header explains how the platform icons are rendered.

## Releases

`.github/workflows/release.yml` builds every platform, packages it, and publishes a GitHub release with the
files and a `SHA256SUMS.txt`.

- Push a tag, e.g. `git tag v1.2.0 && git push origin v1.2.0`, or run **Release** from the Actions tab. A
  manual run creates the tag `v<version>` on the chosen branch. Leave the version empty to use the one in
  `pubspec.yaml`.
- A version with a suffix, such as `1.2.0-beta.1`, is published as a pre-release.
- Android's version code is `major × 10000 + minor × 100 + patch`, so every release upgrades the previous one.
- CI (`ci.yml`) runs the tests on every push. On pull requests and manual runs it also builds every platform,
  using the same reusable `build.yml`.

### Android signing

Android only installs an update over an existing app when both are signed with the same key, so every release
must be signed with one release key. Create it once and add two repository secrets (**Settings → Secrets and
variables → Actions**):

```sh
keytool -genkeypair -keystore multiplex-release.jks -storetype PKCS12 -alias multiplex \
  -keyalg RSA -keysize 4096 -validity 10000
base64 -w0 multiplex-release.jks   # value for ANDROID_KEYSTORE_BASE64
```

| Secret | Value |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | The keystore file, base64-encoded |
| `ANDROID_KEYSTORE_PASSWORD` | The keystore password |
| `ANDROID_KEY_ALIAS` | Optional: the key alias, if it isn't `multiplex` |
| `ANDROID_KEY_PASSWORD` | Optional: the key password, if it differs from the keystore password |

Keep a backup of the keystore and its password: a release signed with another key can't update installed apps.
The release workflow stops with an error when the secrets are missing or don't open the keystore, and the run
summary shows the certificate fingerprint. Test builds (CI) without the secrets are signed with a temporary key
instead, so they can't update a release install. For local builds, the same values go in
`android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`), which git ignores.

## Tests

```sh
flutter analyze
flutter test
```

The suite covers the pure helpers (prompt composition, URL and path safety, option lists), the API client
(against recorded responses), the generation engine, persistence, PNG metadata, import/export, autocomplete,
and widget tests for both layouts. The engine tests run against an in-process fake server that imitates
WebUI, Agent Scheduler and ComfyUI (`test/support/fake_sd_server.dart`). It can also simulate a proxy dropping
the final txt2img response, and slow or timed-out generations.

### Trying the app without a GPU

The same fake server can run as a real HTTP server, so you can click through the whole app:

```sh
dart run tool/fake_sd_server.dart 7860          # WebUI-style API on port 7860
dart run tool/fake_sd_server.dart 8188 2500 512 # port, milliseconds per image, image size
```

It answers both the WebUI and ComfyUI APIs and returns generated landscape images with real PNG metadata.

## Project structure

```
lib/src/
  models/       settings, project and cell data, preferences, image metadata
  core/         UI-independent helpers (prompt composer, URL/path safety, cancellation, option lists)
  api/          WebUI / Agent Scheduler / ComfyUI client and the built-in ComfyUI workflow
  services/     storage, import/export, PNG metadata reader, autocomplete, image export, logging
  generation/   the job runner (standard, polling, Agent Scheduler and ComfyUI loops, recovery, cleanup)
  state/        AppState, ProjectSession (queue, autosave, server metadata), cell and gallery models
  ui/           theme, shared widgets, desktop shell, mobile shell, cell detail, versus, settings
```

## Troubleshooting

1. If generation fails immediately, check that the selected platform matches the server at the effective
   API URL. The status chip or connection sheet shows which URL is used and whether the server answered.
2. If WebUI answers with 404, it was started without `--api`.
3. If a phone can't connect, start the server with `--listen`, use the computer's LAN IP address (not
   `127.0.0.1`), and on iOS allow local network access.
4. Behind a reverse proxy that cuts long requests, switch the project to `Polling (Proxy Safe)`. A dropped
   final response is then recovered from the progress preview.
5. If ComfyUI lists are empty, open `/object_info` on the server and check that the built-in nodes are
   exposed.
6. If generation stops while an Android phone is locked, set Multiplex to unrestricted under **Settings →
   Background → Battery optimization**.
7. On Linux, notifications need a notification server (every desktop environment has one). Without a D-Bus
   session they are skipped.
8. For anything unexpected, check `logs/multiplex.log` in the data root.

## Credits

The UI font is [Outfit](https://github.com/Outfitio/Outfit-Fonts), under the SIL Open Font License
(`assets/fonts/OFL.txt`). Tag lists for autocomplete are downloaded on first use from
[tagcomplete](https://github.com/dreamscapeai/tagcomplete).
