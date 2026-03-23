# WinQuickstart

## Run

From this folder, run:

```powershell
powershell -ExecutionPolicy Bypass -File .\WinQuickstart.ps1
```

The script asks for Administrator rights automatically if needed.

## What it does

- Lets you pick apps with checkboxes
- Installs selected apps with WinGet
- Skips apps already installed (when detected)
- Applies optional Windows tweaks
- Shows simple install/tweak status in the app

## Quick use

1. Open `WinQuickstart.ps1`.
2. Select apps (or click **Select Common Apps**).
3. Click **Install Selected Apps**.
4. Optional: select tweaks and click **Apply Selected Tweaks**.

## Add more apps

Edit `config/apps.json`.

Each app needs:
- `name` (shown in UI)
- `id` (WinGet package ID)
- `common` (`true` or `false` for **Select Common Apps**)

Example:

```json
{ "name": "Visual Studio Code", "id": "Microsoft.VisualStudioCode", "common": true }
```

Tip:

```powershell
winget search "<app name>"
```

## Notes

- If `config/apps.json` is missing, the script uses a built-in default app list.
- Log writing is disabled by default.
