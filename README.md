# mRaft

![mRaft — macOS native port](assets/mraft-banner.png)

[Русская версия](README.ru.md) · [Download the graphical builder](https://github.com/TsiFroviK/mRaft/releases/latest/download/mRaft-Builder-universal.dmg)

mRaft builds a native macOS version of Raft for Apple silicon or Intel from your own Windows installation. The game runs on Unity Mono and renders with Metal. The builder supports **Raft 1.1.01**, Steam build `22312909`, and Unity `2021.3.45f2` (revision `88f88f591b2e`). The game files, music, icon and translated shaders stay on your computer.

## Performance

The owner of a **2020 MacBook Air M1** compared Windows Raft running in CrossOver with DXMT against the native arm64 port running on Metal. The table shows the FPS ranges the tester observed.

| Recorded resolution | CrossOver + DXMT (FPS) | Native mRaft (FPS) |
| --- | ---: | ---: |
| 2880 × 1800 | — | 31–33.5 |
| 2560 × 1600 | 21–25 | 42.5–43 |
| 1680 × 1050 | 35–36 | — |
| 1650 × 1050 | — | 70–72.5 |
| 1440 × 900 | 39–41 | 77–83 |
| 1280 × 800 | 44–45.5 | 86–90 |
| 1152 × 720 | 47–49.5 | 100–110 |

The resolutions are transcribed from the test notes. The two 1050-line readings list different widths.

<details>
<summary>Graphics settings</summary>

| Setting | Value |
| --- | --- |
| Fullscreen mode selected in the menu | Exclusive fullscreen |
| Resolution | Varied by row |
| Overall, water and texture quality | Good |
| Shadow type | Soft |
| Shadow quality | Fast |
| Shadow cascades | 4 |
| Shadow distance | 100 |
| Real-time reflections | Good |
| VSync | Off |
| Anti-aliasing | On |
| Ambient occlusion | On |
| Frame rate limit | 144 FPS |
| Field of view | 50 |

</details>

![mRaft 2560 x 1600 Macbook Air 2020 (M1, 8GB).](assets/mraft-performance-m1.png)

*mRaft 2560 x 1600 Macbook Air 2020 (M1, 8GB).*

## Requirements

- **A Mac with Apple's Command Line Tools.** The builder opens Apple's installer if the tools are missing. You can also run `xcode-select --install` yourself. Once the installation finishes, run the builder again.
- **Steam with Raft in your library.** Open Raft's library page once on the Mac so Steam downloads its metadata.
- **The complete Windows game folder**, including `Raft.exe`, `UnityPlayer.dll` and `Raft_Data`. The builder verifies the files against checksums for the supported Steam build. [Get the Windows game files on a Mac](#get-the-windows-game-files-on-a-mac)
- **FMOD for Unity 2.02.15.** Sign in to FMOD, choose **FMOD for Unity → Older → 2.02.15 (Unity Verified)** and download the Windows/Mac/Linux/Mobile/HTML5 package. Both builders find `fmodstudio20215.unitypackage` automatically if you put it in your Mac's Downloads folder. [FMOD downloads](https://www.fmod.com/download)

The builder downloads the matching Unity Mac Mono support module and Mono assemblies, Steamworks.NET, PlayFab Party, LZ4 and the shader translation tools. It can reuse a matching local Unity installation. The `--editor` option also accepts Unity's official ARM64 editor package for this revision, from which it extracts the architecture-independent managed assemblies. [Unity 2021.3.45f2 archive](https://unity.com/releases/editor/whats-new/2021.3.45f2)

## Get the Windows game files on a Mac

If Raft 1.1.01, Steam build `22312909`, is already installed on a Windows PC, open **Manage → Browse local files** in its Steam library and copy the entire Raft folder to a location your Mac can read.

You can also download the same Windows files in Steam on your Mac. Allow about 7.24 GiB for the depot, plus space for the build. [Raft depot and manifest on SteamDB](https://steamdb.info/depot/648801/)

1. Sign in to Steam on the Mac with an account that has access to Raft. In Terminal, open Steam's Console tab.

   ```sh
   open 'steam://open/console'
   ```

2. Enter this command in the **Steam Console**. It selects the Windows depot and the manifest required by mRaft.

   ```text
   download_depot 648800 648801 4830832075480360897
   ```

3. Wait for **Depot download complete**. Steam prints the full path, typically ending in `steamapps/content/app_648800/depot_648801`. Select the folder containing `Raft.exe` in mRaft Builder or pass that path to `build.sh --source`.

## Graphical builder

1. Download the disk image and open `mRaft-Builder-universal.dmg`. Drag **mRaft Builder.app** into **Applications**, then open it from there. [Download the graphical builder](https://github.com/TsiFroviK/mRaft/releases/latest/download/mRaft-Builder-universal.dmg)
2. Select the Windows game folder that contains `Raft.exe`. The builder selects the architecture of the current Mac. Expand **Advanced options** (**Дополнительные параметры**) to choose another architecture or set the FMOD package path.
3. Click **Build** (**Собрать**). The window shows live output from the same shell script used by the command-line builder. When the build finishes, open Raft in your Steam library and click **Play**.

To compile the graphical builder from this repository, run `sh build-gui.sh` on macOS. It creates `dist/mRaft Builder.app` with a universal executable for Apple silicon and Intel. The app bundles the build script and its tools.

The installed builder checks GitHub Releases when it opens. You can also choose **mRaft Builder → Проверить обновления…**. Choose **Обновить** to install and reopen the builder, **Позже** to defer, or **Не напоминать** to skip this version. The updater verifies the downloaded DMG against the release's SHA-256 digest and checks the app before replacing the installed copy. Install the builder into a writable Applications folder before updating.

The release uses an ad-hoc signature. If Gatekeeper asks you to approve the builder, you can approve that app in **System Settings → Privacy & Security**. [Apple's instructions](https://support.apple.com/en-us/102445)

## Command-line builder

From the root of this repository, run the following command on the Mac. Replace the example path with your copy of the Windows game folder.

```sh
sh build.sh --source "/Volumes/Games/Raft"
```

You can select a target architecture, another Steam library and an FMOD package explicitly.

```sh
sh build.sh --source "/Volumes/Games/Raft" \
  --arch x86_64 --library "/Volumes/SteamLibrary" \
  --fmod "$HOME/Downloads/fmodstudio20215.unitypackage"
```

Pass the folder that contains `steamapps` to `--library`. To build a standalone app, use `--output "/path/to/existing/folder/Raft.app"`. Run `sh build.sh --help` for the full list of options.

The builder stages the new app on the destination volume, verifies its architecture and code signature, and moves the finished app into place. For a second build, choose a new destination or move the existing `Raft.app` first. The builder removes its temporary files and downloaded dependencies when it exits.

For unattended builds, set `FMOD_UNITY_PACKAGE` to the path of your downloaded package. You can also set `FMOD_DOWNLOAD_URL` to a temporary package URL obtained after signing in to FMOD. The builder verifies the download against the original package's SHA-256 checksum.

To package a release of the graphical builder, update its version in `gui/Info.plist` and run `sh build-dmg.sh vX.Y.Z` from a fresh checkout. Publish `dist/mRaft-Builder-universal.dmg` under the matching stable release tag so installed builders can find it.

## Steam integration

By default, the builder installs `steamapps/common/Raft/Raft.app` and registers it under Raft's original **Steam AppID 648800**. If Steam is running, the builder restarts it to update the installation manifest, the library's list of games and the local macOS launch entry. Close any other running Steam games before building.

If a Steam cache update removes the launch entry, you can register the existing app again. Substitute your Steam library path if you installed Raft elsewhere.

```sh
python3 tools/steam/library.py register \
  --steam-library "$HOME/Library/Application Support/Steam" --restart-steam
```

Use `unregister` with the same arguments to remove the local registration. Steam handles access to Raft through the license on your account. The local cache update is adapted from MaciPEAK. [MaciPEAK](https://github.com/TsiFroviK/MaciPEAK)

## How the port is built

The script extracts Unity's official macOS player for the selected architecture, copies the game objects and streamed assets, selects Metal, installs the macOS Mono system assemblies and adapts the game's save paths. It generates `Raft.icns` from the icon embedded in the supplied `Raft.exe`.

The graphics stage reads Unity's `Shader` and `ComputeShader` objects, translates DirectX bytecode (DXBC) through SPIR-V into Metal Shading Language, and reconstructs Unity's GPU programs and resource bindings. The builder also prepares the Steamworks.NET assemblies and native Steam, PlayFab and FMOD libraries for macOS. Third-party license notices accompany the relevant tools under `tools/`. [Risk2Mac](https://github.com/TsiFroviK/Risk2Mac)

## Verification on the MacBook Air M1

- **Steam, saves and audio.** Clicking **Play** on Raft's original Steam library page launched the local app. Shift+Tab opened and closed the Steam overlay. The game created a world, then loaded it from the save selection screen after a restart. FMOD initialized CoreAudio and loaded five sound banks.
- **Intel build.** The x86_64 app ran under Rosetta on the same M1, rendered the main menu and opened the saved world through **Load World**. Intel and AMD graphics drivers still need testing on a physical Intel Mac.
- **Ocean rendering.** The Windows and M1 versions loaded the same save for a comparison of the waves above the surface and the underside of the raft. When the player entered the water, both versions switched to swimming and enabled underwater post-processing.
- **Shaders.** The converter processed 8,672 distinct DirectX programs. The M1 compiled 8,356 distinct Metal programs in the initial pass and all 371 revised terrain programs. The GPU also created 42 compute pipelines.
- **All 38 landmarks.** One 640 × 400 view per location was rendered from a matching camera on a Radeon RX 6900 XT under Direct3D 11 and an M1 under Metal. Both runs waited for the landmarks to load and daylight to stabilize, then used the same static reflection map. The mean absolute RGB difference was **0.47 out of 255** over the full frame and **1.04 out of 255** on geometry visible in both images. Median silhouette intersection over union was **99.99%**. The lowest value was 98.81% on a moving raft. Varuna Point had the largest mean difference on visible geometry at 3.13 out of 255. Coverage was one viewpoint per landmark. Individual interiors, other weather conditions and a full campaign playthrough still need validation.
- **Dynamic reflections.** The M1 generated 8 × 8 and 16 × 16 dynamic reflection maps. The hidden, silent Windows run used a static map even with dynamic reflections selected. A comparison of dynamic reflections against a normal Windows game window is still pending.

### Metal HUD and frame presentation

In an earlier native launch test, Apple's Metal Performance HUD measured **66.00 FPS in the main menu** and **63.92 and 68.98 FPS on the raft** in two measurements. The game launched from Steam in a 1280 × 800 window with VSync off and an in-game frame rate limit of 144 FPS.

A separate test at a 240 FPS cap compared Unity's two presentation modes using the same save and graphics settings. Changing `UNITY_DISPLAYLINK_BLIT` from `1` to `0` raised the HUD averages from 59.63 to 75.94 FPS in the menu and from 57.56 to 64.53 FPS in the saved world. The mRaft launcher sets `UNITY_DISPLAYLINK_BLIT=0` by default. Set `UNITY_DISPLAYLINK_BLIT=1` in the launch environment to test Unity's standard mode.
