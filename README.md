# Slate

A small native Mac app (menu bar + window) for photographers and filmmakers who want every project to start the same way.

Pick a project type, type a name, and Slate builds the dated folder with the same structure every time. When you come back from a shoot, **Ingest card** copies the camera card into that project and checks every file.

![icon](Resources/Slate.iconset/icon_256x256.png)

**Status:** early, built for one person's workflow. Used with real Sony and drone cards, and `./test.sh` covers the copy rules with simulated ones. Still, keep your card until you have checked your files.

## What it does

**New project**
- Types: Photo shoot, Client job (Client + Job), Video project, Long project (month-based), Event or gig (photo + video together).
- Every project is `Media/  Saves/  Exports/`. Inside `Media` you get sub-folders per type (`ARW, Drone, Phone` for photo; `Camera, Drone, Audio, B-roll, Music, Graphics` for video).
- Folder names follow `YYYY-MM-DD Short Name`, e.g. `2026-10-08 Dance Recital`, inside `Photography/<year>/` and `Videography/<year>/`.
- A live preview shows exactly what will be created. "Copy Job Name" gives `2026-10-08_Dance-Recital` to paste into Capture One's Export > Job Name, so exports name themselves per shoot.
- Layouts are editable in the app (one folder per line). Nothing is hard-coded.

**Ingest card**
- Finds mounted cards (cameras, drones and audio recorders), counts photos, videos, audio and metadata, and copies them into the project and Media sub-folder you pick. Audio goes to `Media/Audio`.
- A card with several days on it can be split: tick the days that belong to this project.
- **Keeps the metadata.** Everything on the card is copied. Sidecars (Sony `.XML`, `.XMP`, DJI `.SRT` and so on) stay next to their clip or photo; other camera files keep their folder structure under `_card/`. Only low-res previews and thumbnails are left behind.
- SHA-256 check of every copied file (optional), original capture dates kept, progress and Stop.
- Never overwrites. A same-named file with different content is kept aside in `_conflicts/`. Re-running skips what is already there, so an interrupted import is finished by starting it again.
- A file or folder on the card that can't be read is reported as failed, never left out quietly.
- Keeps the Mac awake while it copies, and asks before quitting halfway.
- If Slate was killed during an import, it says so the next time it opens, with the same project and days already picked.
- Mics with their own storage work too: a DJI Mic transmitter (`DJI_Audio_001` folder) or a small USB recorder goes to `Media/Audio`.
- Checks that there is enough free space before it starts.
- The card is never changed. Optional eject when everything verified.
- Writes a one-line note to `Saves/Ingest Log.txt` so you can see what came from which card.

**Second copy** (optional)
- Pick a folder on another drive in Settings, and every import is copied there too, in the same folders and checked the same way. It is made from the copy on your Mac, so the card is read once and you can start editing while it runs.
- If that drive isn't connected, the import still works and says there is only one copy. Starting the same import again later adds the missing one.
- It covers imported media, not `Saves/` and `Exports/`.

**Safe to format?**
- Reads the whole card and looks for every file in all your projects, by checksum. It answers yes, or names the files that are only on the card. It changes nothing.

**Notifications:** when an import finishes, when a card or mic is plugged in (both can be switched off), and always when something went wrong. Settings shows which macOS permissions Slate has and opens the right page to fix them.

**Capture One** (if installed)
- "Make a Capture One catalog" creates `Saves/<project>.cocatalog`, points its output at the project (so exports land in `Exports/`), sets the Job Name and sets import to "add in place".
- After an ingest it can open that catalog. Importing every new photo is optional and off by default, so you can still pick frames in Capture One's Import window.
- An existing catalog in `Saves/` is opened, never replaced. macOS asks once to let Slate control Capture One.

**DaVinci Resolve Studio** (if installed)
- "Make a DaVinci Resolve project" creates a project named like the folder, inside a year folder in your project library, with renders pointed at `Exports/`.
- After an ingest it can open the project and add the new clips into bins that mirror `Media/`. Clips are referenced where they are; nothing is imported twice.
- It can line up mic recordings in `Media/Audio` with the clips by sound (Resolve's own audio sync), keeping the camera sound. Clips already in a timeline are left alone. "Sync mic" in Recent does the same later.
- "Save .drp" keeps a copy of the project in `Saves/` (never overwrites an earlier one).
- An existing project is opened, never replaced. Needs Studio with *External scripting using: Local* (the free edition does not allow outside scripts).

## Safety

Slate only creates folders and copies files. It has no delete, move or rename of your files anywhere. The one thing it removes is its own half-written `.slate-part` temp copy if a transfer is interrupted. The tests run against a scratch folder and check these rules.

## Download

Grab the zip from the [latest release](../../releases/latest), unzip, and move Slate.app to Applications. Apple Silicon, macOS 14+.
It is not notarized (no paid Apple developer account), so macOS blocks the first launch: try to open it once, then go to
**System Settings → Privacy & Security → Security → Open Anyway** (or run `xattr -cr /Applications/Slate.app`).

## Build

Needs macOS 14+ and the Xcode command line tools. No Xcode project. On macOS 26 and later the buttons and sidebar use Apple's Liquid Glass design; older systems get the standard look.

```
./test.sh              # logic tests, uses a scratch folder only
./build.sh install     # builds and installs ~/Applications/Slate.app
```

Signing is ad-hoc by default. To keep macOS permission grants across rebuilds, create a local code-signing certificate and put its name in a `.sign-id` file (or set `SIGN_ID`).
The first time you ingest, macOS asks to let Slate read removable volumes.

The icon is drawn in code: `swift Tools/make-icon.swift Resources/Slate.iconset && iconutil -c icns Resources/Slate.iconset`.

Settings live in `~/Library/Application Support/Slate/config.json`.

## Not built yet

Notarisation.

MIT licence.
