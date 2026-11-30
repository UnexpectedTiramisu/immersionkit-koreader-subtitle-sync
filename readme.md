# KOReader Subtitle Sync

A KOReader plugin to read subtitles and look up words on your e-reader while watching media. It works with the [ImmersionKit Subtitle Server](https://github.com/UnexpectedTiramisu/immersionkit-subtitle-server) to keep subtitles in sync with playback.

The plugin provides playback controls and pauses the video when you open the dictionary. It can also resume playback when the dictionary closes.

New subtitle documents open automatically, and downloaded subtitles stay cached for the session. Subtitle documents are excluded from KOReader's reading statistics.

## Install

Download this repository, extract the zip file, rename the folder to _subtitlesync.koplugin_ and move it into the KOReader _plugins_ folder. Make sure the plugin is enabled in _Plugin Management_, then restart KOReader.

## Usage

1. Set up the [Subtitle Server](https://github.com/UnexpectedTiramisu/immersionkit-subtitle-server) and its browser extension on the computer you use for playback.
2. From KOReader's file browser, open _Network_ > _Subtitle Sync_ > _Configure server_. Enter the server's hostname or IP address and port (default: `12035`).
3. Select _Enter Subtitle Sync_ from the main menu, or launch the plugin through SimpleUI if you use it. A welcome document opens until subtitles are available.
4. Start watching media. Use the on-screen controls to play or pause, move between subtitles, or show and hide subtitles in the video.

Enable _Resume after dictionary closes_ in the Subtitle Sync settings if you want playback to continue automatically after a lookup. This is off by default.

**Note**: The plugin modifies KOReader's dictionary behaviour and may interfere with other dictionary plugins or patches.

Part of [ImmersionKit](https://github.com/UnexpectedTiramisu/immersionkit).
