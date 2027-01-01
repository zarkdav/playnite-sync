# Playnite Sync

A local PowerShell script extension that keeps a private CSV game inventory in Google Drive using rclone. The project is independent of Playnite, Google and rclone.

**Version 0.1.1:** fixes Playnite's script-host function visibility, adds actionable sanitized configuration errors, and reports actual rclone transfer status. No hosted backend, credentials, or example from a real game library are included.

[Privacy policy](https://zarkdav.github.io/playnite-sync/privacy.html) · [Project website](https://zarkdav.github.io/playnite-sync/)

## Features

- Runs after Playnite finishes updating its library integrations (including startup updates when enabled).
- Manual sync and configuration-folder commands in the Extensions menu.
- Stable UTF-8 CSV: Name, Source, GameId, PluginId, ReleaseDate, Added, Hidden. Includes hidden games and duplicate titles from different sources. ReleaseDate preserves year/month/day precision; Added uses ISO 8601.
- Uses `rclone copyto --checksum`: identical content is not transferred; missing or changed remote files are repaired. Independently compares the resulting remote MD5 with the local MD5. Reports `TRANSFERRED` or `UNCHANGED` from rclone's final JSON transfer statistics; if statistics are unavailable, reports verified content without guessing the transfer status.
- Local config and a rotating log (no game titles, credentials, remote paths or raw rclone output). Refuses an empty library rather than overwriting an inventory.
- Single synchronization at a time; no directory-wide sync or remote deletion.

## Prerequisites

- Playnite supporting its PowerShell script extension SDK (Windows PowerShell **5.1**, not PowerShell 7).
- rclone installed and configured with a Google Drive remote. Use OAuth scope `drive.file`; use your own desktop OAuth client if required. Do not copy tokens or OAuth secrets into this repository.
- The configured Drive file must be private. The extension does not alter sharing permissions. Use a single machine to manage the destination.

## Install on Windows

Close Playnite. Clone this repo (or download its ZIP and extract it). Copy the **contents** of the `extension` directory to a new folder under Playnite's Extensions directory.

Example for an installed (non-portable) Playnite, from a normal PowerShell terminal:

```powershell
git clone https://github.com/zarkdav/playnite-sync.git
Set-Location playnite-sync
$target = Join-Path $env:APPDATA 'Playnite\Extensions\PlayniteSync'
New-Item -ItemType Directory -Path $target -Force | Out-Null
Copy-Item -Path .\extension\* -Destination $target -Force
```

For portable Playnite use the Extensions directory under the Playnite install directory instead. Start Playnite. Confirm Playnite Sync is enabled under Add-ons.

### Upgrade an existing installation

Close Playnite completely, then in the existing repository run:

```powershell
git pull --ff-only
$target = Join-Path $env:APPDATA 'Playnite\Extensions\PlayniteSync'
Copy-Item -LiteralPath .\extension\extension.yaml, .\extension\PlayniteSync.psm1, .\extension\SyncCore.ps1 -Destination $target -Force
```

This replaces only the three distributed extension files, not `config.json` or the extension data directory. Restart Playnite, run a manual sync, and look for the result in `sync.log`.

## Configure

In Playnite's Extensions menu choose **Playnite Sync: Open configuration folder**. Open the generated `config.json` in a text editor. Set the destination to your existing named rclone remote and CSV path (example only):

```json
{
  "RemotePath": "my-drive:Playnite/library.csv",
  "RclonePath": "rclone.exe",
  "AutoSync": true,
  "TimeoutSeconds": 45
}
```

Use the full path to rclone.exe if Playnite cannot find it on PATH (escape backslashes in JSON). The remote name and path are local preferences; the extension does not configure rclone or OAuth. Leave RemotePath blank to disable uploads. AutoSync=false disables library-event sync while keeping the manual command available. TimeoutSeconds is per rclone command (5–120 seconds). The configuration is reread for every sync, so edits do not require restarting.

Choose **Playnite Sync: Sync library to Google Drive** to test. Expect a confirmation with the exported row count. The first run may upload even if a previous manually generated CSV exists because the timestamp format and sorting are different. Run again without changing the library; rclone should skip the transfer and verify the checksum. Trigger Playnite's Update Game Library command and check `sync.log` for another success entry. Confirm the file is private in Drive.

## Operation and troubleshooting

The extension uses Playnite's `CurrentExtensionDataPath` for config.json, library.csv and sync.log (plus a rotating previous log and a lock file). Never put these into the extension's source tree. Config changes survive add-on updates. The local CSV is atomically replaced before upload. A failed transfer does not claim success; retry manually or on the next library refresh. A checksum mismatch is reported as failure.

The two bounded rclone commands run synchronously in the script callback; Playnite can wait for them during a library refresh or manual sync, particularly during network errors. Each command has a 45-second default wall-clock timeout. If a timeout occurs, the last remote file may need verification; retry with the next sync. If the file contains fewer games than expected, check the integrations before relying on the export.

No alerts are displayed for automatic sync failures; review sync.log. Configuration errors identify the invalid field or operation without printing its value. Raw exception messages and rclone diagnostic output are not logged. For rclone details, run the equivalent copyto and md5sum commands in a terminal privately. Never post credentials or raw logs in a public issue.

Uninstall by closing Playnite and removing the extension directory. Delete the extension data folder and the Drive file separately if desired; revoke OAuth independently if no longer used.

## Tests

From the repository root, run the following in **Windows PowerShell 5.1**:

```powershell
powershell.exe -NoProfile -File .\tests\Test-Sync.ps1
powershell.exe -NoProfile -File .\tests\Test-Sync.ps1 -Integration
```

The first command tests CSV serialization, deterministic ordering, validation, script parsing, transfer-statistics interpretation, exported helper visibility, and sanitized configuration errors. The second additionally exercises real rclone against an isolated temporary local backend, not Google Drive. The Playnite event hook and menu require an in-application smoke test.

## SDK references

- [PowerShell scripting](https://api.playnite.link/docs/tutorials/extensions/scripting.html)
- [Library update event](https://api.playnite.link/docs/tutorials/extensions/library.html)
- [Event handlers](https://api.playnite.link/docs/tutorials/extensions/events.html)
- [Main menu items](https://api.playnite.link/docs/tutorials/extensions/menus.html)
- [Extension manifest](https://api.playnite.link/docs/tutorials/extensions/extensionsManifest.html)
- [Extension data directory](https://api.playnite.link/docs/tutorials/extensions/dataDirectory.html)
- [rclone copyto](https://rclone.org/commands/rclone_copyto/)
- [rclone md5sum](https://rclone.org/commands/rclone_md5sum/)
