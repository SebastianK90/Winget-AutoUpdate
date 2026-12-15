# Example mods

Ready-to-adapt examples for the WAU mods described in
[Sources/Winget-AutoUpdate/mods/README.md](../../Sources/Winget-AutoUpdate/mods/README.md).
This folder is not part of the MSI: copy the file you need into the mods folder of the
installed WAU (`<install location>\mods`, by default `C:\Program Files\Winget-AutoUpdate\mods`)
or into the folder that the `ModsPath` policy points to, then adjust the settings at the top.

| Example                                                                              | Hook                                                | What it does                                                                                                                                                                                                                                                |
| ------------------------------------------------------------------------------------ | --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [OpenWhisperSystems.Signal-preinstall.ps1](OpenWhisperSystems.Signal-preinstall.ps1) | before the update                                   | Asks the signed-in user (also from SYSTEM, via `WTSSendMessage`) to close the app. Yes closes it, No or no answer postpones the update to the next run.                                                                                                     |
| [Notepad++.Notepad++-installed.ps1](Notepad++.Notepad++-installed.ps1)               | after a confirmed update                            | Removes the built-in updater and an optional desktop shortcut again.                                                                                                                                                                                        |
| [Rem0o.FanControl-preinstall.ps1](Rem0o.FanControl-preinstall.ps1)                   | before the update                                   | Tells the signed-in user (via `WTSSendMessage`) that the FanControl service and app must be stopped, then stops both: the Inno installer cannot close the service itself (exit code 5). No, no answer or a service that will not stop postpones the update. |
| [Rem0o.FanControl-installed.ps1](Rem0o.FanControl-installed.ps1)                     | after the update (copy also as `-notinstalled.ps1`) | Starts the FanControl service again, also after a failed update.                                                                                                                                                                                            |
| [\_WAU-notinstalled.ps1](_WAU-notinstalled.ps1)                                      | after any failed update                             | Writes a warning to the Application event log for monitoring.                                                                                                                                                                                               |

To use an example for another app, rename it to `<AppID>-<hook>.ps1` with the exact
WinGet ID, e.g. `Mozilla.Firefox-preinstall.ps1`, and change the process names or paths.

## Things to know

- Mods run with the rights of the update: as **SYSTEM** for machine-wide apps and as the
  user for per-user apps. Keep them short and never wait without a timeout, or WAU waits too.
- Inside a mod, `$app` describes the package being updated (`Name`, `Id`, `Version`,
  `AvailableVersion`); there is no need to call `winget upgrade` again.
- A `-preinstall.ps1` that returns `$false` skips the update for this run. Write messages
  with `Write-ToLog` or `Write-Host`, because pipeline output is mixed into that return value.
- Allowed per-app files: `-preinstall.ps1`, `-upgrade.ps1`/`-install.ps1`, `-installed.ps1`,
  `-notinstalled.ps1` and `-arguments.txt` (only `--locale`, `--architecture` and
  `--skip-dependencies`). Apps with an `-override.txt` or `-custom.txt` are skipped, because
  installer switches can change the install scope behind WinGet's back.
- Test a mod by hand first, e.g. as SYSTEM with `psexec -s -i powershell.exe -File <mod>`;
  outside WAU the scripts fall back to `Write-Host` and `$app` is empty.
