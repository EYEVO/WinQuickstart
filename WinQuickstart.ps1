[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Test-IsAdministrator {
    $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Ensure-RunAsAdministrator {
    if (Test-IsAdministrator) {
        return
    }

    $scriptPath = $PSCommandPath
    if (-not $scriptPath) {
        throw "Unable to determine script path for elevation."
    }

    $args = @(
        "-NoProfile"
        "-ExecutionPolicy", "Bypass"
        "-File", "`"$scriptPath`""
    )

    Start-Process -FilePath "powershell.exe" -ArgumentList $args -Verb RunAs | Out-Null
    exit
}

Ensure-RunAsAdministrator

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:RootPath = Split-Path -Path $PSCommandPath -Parent
$script:ConfigPath = Join-Path $script:RootPath "config\apps.json"
$script:LogFolder = Join-Path $script:RootPath "logs"
$script:LogFile = Join-Path $script:LogFolder ("winquickstart-{0}.log" -f (Get-Date -Format "yyyyMMdd-HHmmss"))
$script:EnableLogging = $false
$script:StatusTextBox = $null
$script:InstallButton = $null
$script:TweakButton = $null
$script:CommonButton = $null
$script:ClearButton = $null
$script:AppCheckBoxes = New-Object System.Collections.Generic.List[System.Windows.Forms.CheckBox]
$script:TweakCheckBoxes = @{}

if ($script:EnableLogging -and -not (Test-Path -Path $script:LogFolder)) {
    New-Item -Path $script:LogFolder -ItemType Directory -Force | Out-Null
}

function Write-AppLog {
    param(
        [Parameter(Mandatory)]
        [string]$Message,
        [ValidateSet("INFO", "WARN", "ERROR")]
        [string]$Level = "INFO"
    )

    if (-not $script:EnableLogging) {
        return
    }

    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Level, $Message
    Add-Content -Path $script:LogFile -Value $line
}

function Update-Status {
    param(
        [Parameter(Mandatory)]
        [string]$Message
    )

    $timestamp = Get-Date -Format "HH:mm:ss"
    $line = "[{0}] {1}" -f $timestamp, $Message
    if ($script:StatusTextBox) {
        $script:StatusTextBox.AppendText("$line`r`n")
        $script:StatusTextBox.SelectionStart = $script:StatusTextBox.TextLength
        $script:StatusTextBox.ScrollToCaret()
        [System.Windows.Forms.Application]::DoEvents()
    }
    Write-AppLog -Message $Message
}

function Set-UiBusyState {
    param(
        [Parameter(Mandatory)]
        [bool]$IsBusy
    )

    $script:InstallButton.Enabled = -not $IsBusy
    $script:TweakButton.Enabled = -not $IsBusy
    $script:CommonButton.Enabled = -not $IsBusy
    $script:ClearButton.Enabled = -not $IsBusy
}

function Test-WinGetAvailable {
    try {
        $null = Get-Command winget -ErrorAction Stop
        return $true
    }
    catch {
        return $false
    }
}

function Test-AppInstalled {
    param(
        [Parameter(Mandatory)]
        [string]$PackageId
    )

    try {
        $output = & winget list --id $PackageId --exact --accept-source-agreements 2>$null
        if ($LASTEXITCODE -ne 0) {
            return $false
        }

        if ($null -eq $output) {
            return $false
        }

        $text = ($output | Out-String)
        return $text -match [regex]::Escape($PackageId)
    }
    catch {
        Write-AppLog -Message "Unable to verify if $PackageId is installed. $($_.Exception.Message)" -Level "WARN"
        return $false
    }
}

function Install-OneApp {
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$App
    )

    $name = [string]$App.name
    $id = [string]$App.id

    if (Test-AppInstalled -PackageId $id) {
        Update-Status -Message "$name is already installed. Skipping."
        return
    }

    Update-Status -Message "Installing $name..."
    try {
        $arguments = @(
            "install"
            "--id", $id
            "--exact"
            "--silent"
            "--accept-source-agreements"
            "--accept-package-agreements"
        )

        $process = Start-Process -FilePath "winget" -ArgumentList $arguments -NoNewWindow -Wait -PassThru
        if ($process.ExitCode -eq 0) {
            Update-Status -Message "$name installed successfully."
        }
        else {
            Update-Status -Message "$name failed to install (exit code $($process.ExitCode))."
            Write-AppLog -Message "Install failed for $name ($id), exit code $($process.ExitCode)." -Level "ERROR"
        }
    }
    catch {
        Update-Status -Message "$name failed to install."
        Write-AppLog -Message "Install exception for $name ($id): $($_.Exception.Message)" -Level "ERROR"
    }
}

function Install-SelectedApps {
    param(
        [Parameter(Mandatory)]
        [System.Collections.Generic.List[System.Windows.Forms.CheckBox]]$CheckBoxes
    )

    if (-not (Test-WinGetAvailable)) {
        [System.Windows.Forms.MessageBox]::Show(
            "WinGet was not found. Install App Installer from Microsoft Store and try again.",
            "WinGet Not Available",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
        Update-Status -Message "WinGet not available."
        return
    }

    $selected = @($CheckBoxes | Where-Object { $_.Checked })
    if ($selected.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show(
            "Select at least one app first.",
            "No Apps Selected",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
        return
    }

    Set-UiBusyState -IsBusy $true
    try {
        Update-Status -Message "Starting install for $($selected.Count) app(s)..."
        foreach ($checkBox in $selected) {
            Install-OneApp -App ([pscustomobject]$checkBox.Tag)
        }
        Update-Status -Message "App install flow finished."
    }
    finally {
        Set-UiBusyState -IsBusy $false
    }
}

function Apply-SelectedTweaks {
    param(
        [Parameter(Mandatory)]
        [hashtable]$Tweaks
    )

    $selectedKeys = @($Tweaks.Keys | Where-Object { $Tweaks[$_].Checked })
    if ($selectedKeys.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show(
            "Select at least one tweak first.",
            "No Tweaks Selected",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
        return
    }

    Set-UiBusyState -IsBusy $true
    $refreshExplorer = $false
    try {
        Update-Status -Message "Applying $($selectedKeys.Count) tweak(s)..."
        foreach ($key in $selectedKeys) {
            try {
                switch ($key) {
                    "OldContextMenu" {
                        $path = "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32"
                        New-Item -Path $path -Force | Out-Null
                        Set-Item -Path $path -Value "" -Force
                        Update-Status -Message "Enabled old Windows 10 style context menu."
                        $refreshExplorer = $true
                    }
                    "DisableMouseAcceleration" {
                        $path = "HKCU:\Control Panel\Mouse"
                        Set-ItemProperty -Path $path -Name "MouseSpeed" -Value "0"
                        Set-ItemProperty -Path $path -Name "MouseThreshold1" -Value "0"
                        Set-ItemProperty -Path $path -Name "MouseThreshold2" -Value "0"
                        Update-Status -Message "Mouse acceleration disabled."
                    }
                    "DisableStickyKeysShortcut" {
                        $path = "HKCU:\Control Panel\Accessibility\StickyKeys"
                        Set-ItemProperty -Path $path -Name "Flags" -Value "506"
                        Update-Status -Message "Sticky Keys shortcut disabled."
                    }
                    "DisableFastStartup" {
                        $path = "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power"
                        Set-ItemProperty -Path $path -Name "HiberbootEnabled" -Value 0
                        Update-Status -Message "Fast startup disabled."
                    }
                    "ShowFileExtensions" {
                        $path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
                        Set-ItemProperty -Path $path -Name "HideFileExt" -Value 0
                        Update-Status -Message "File extensions are now visible."
                        $refreshExplorer = $true
                    }
                    "ShowHiddenFiles" {
                        $path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
                        Set-ItemProperty -Path $path -Name "Hidden" -Value 1
                        Update-Status -Message "Hidden files, folders and drives are now visible."
                        $refreshExplorer = $true
                    }
                    default {
                        Update-Status -Message "Unknown tweak key: $key"
                        Write-AppLog -Message "Unknown tweak key encountered: $key" -Level "WARN"
                    }
                }
            }
            catch {
                Update-Status -Message "Failed to apply tweak: $($Tweaks[$key].Text)"
                Write-AppLog -Message "Tweak failed for key $key. $($_.Exception.Message)" -Level "ERROR"
            }
        }

        if ($refreshExplorer) {
            try {
                Stop-Process -Name "explorer" -Force -ErrorAction SilentlyContinue
                Start-Process -FilePath "explorer.exe" | Out-Null
                Update-Status -Message "Explorer restarted to apply UI changes."
            }
            catch {
                Write-AppLog -Message "Could not restart explorer automatically. $($_.Exception.Message)" -Level "WARN"
            }
        }
        Update-Status -Message "Tweak flow finished."
    }
    finally {
        Set-UiBusyState -IsBusy $false
    }
}

function Load-AppConfig {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $defaultJson = @'
{
  "categories": [
    {
      "name": "Browsers",
      "apps": [
        { "name": "Google Chrome", "id": "Google.Chrome", "common": true },
        { "name": "Mozilla Firefox", "id": "Mozilla.Firefox", "common": true },
        { "name": "Brave", "id": "Brave.Brave", "common": false }
      ]
    },
    {
      "name": "Communication",
      "apps": [
        { "name": "Discord", "id": "Discord.Discord", "common": true },
        { "name": "Telegram Desktop", "id": "Telegram.TelegramDesktop", "common": false },
        { "name": "WhatsApp", "id": "WhatsApp.WhatsApp", "common": true }
      ]
    },
    {
      "name": "Media",
      "apps": [
        { "name": "Spotify", "id": "Spotify.Spotify", "common": true },
        { "name": "OBS Studio", "id": "OBSProject.OBSStudio", "common": false },
        { "name": "VLC Media Player", "id": "VideoLAN.VLC", "common": true }
      ]
    },
    {
      "name": "Utilities",
      "apps": [
        { "name": "7-Zip", "id": "7zip.7zip", "common": true },
        { "name": "Notepad++", "id": "Notepad++.Notepad++", "common": true },
        { "name": "PowerToys", "id": "Microsoft.PowerToys", "common": true },
        { "name": "Git", "id": "Git.Git", "common": true },
        { "name": "Visual Studio Code", "id": "Microsoft.VisualStudioCode", "common": true },
        { "name": "Foxit PDF Reader", "id": "Foxit.FoxitReader", "common": true },
        { "name": "Adobe Acrobat Reader (64-bit)", "id": "Adobe.Acrobat.Reader.64-bit", "common": false },
        { "name": "ShareX", "id": "ShareX.ShareX", "common": true },
        { "name": "Greenshot", "id": "Greenshot.Greenshot", "common": false }
      ]
    },
    {
      "name": "Games / Launchers",
      "apps": [
        { "name": "Steam", "id": "Valve.Steam", "common": true },
        { "name": "Epic Games Launcher", "id": "EpicGames.EpicGamesLauncher", "common": true },
        { "name": "EA App", "id": "ElectronicArts.EADesktop", "common": false },
        { "name": "Ubisoft Connect", "id": "Ubisoft.Connect", "common": false },
        { "name": "Battle.net", "id": "Blizzard.BattleNet", "common": false }
      ]
    }
  ]
}
'@

    if (Test-Path -Path $Path) {
        $json = Get-Content -Path $Path -Raw
    }
    else {
        $json = $defaultJson
    }

    $convertFromJson = Get-Command ConvertFrom-Json -ErrorAction Stop
    if ($convertFromJson.Parameters.ContainsKey("Depth")) {
        $config = $json | ConvertFrom-Json -Depth 10
    }
    else {
        $config = $json | ConvertFrom-Json
    }

    if (-not $config.categories) {
        throw "Invalid config: missing 'categories'."
    }
    return $config
}

function Add-AppCategoriesToUi {
    param(
        [Parameter(Mandatory)]
        [System.Windows.Forms.FlowLayoutPanel]$Container,
        [Parameter(Mandatory)]
        [object]$Categories
    )

    foreach ($category in $Categories) {
        $group = New-Object System.Windows.Forms.GroupBox
        $group.Text = [string]$category.name
        $group.Width = 400
        $group.Height = 130
        $group.Padding = New-Object System.Windows.Forms.Padding(10)

        $flow = New-Object System.Windows.Forms.FlowLayoutPanel
        $flow.Dock = [System.Windows.Forms.DockStyle]::Fill
        $flow.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
        $flow.WrapContents = $false
        $flow.AutoScroll = $true

        foreach ($app in $category.apps) {
            $checkbox = New-Object System.Windows.Forms.CheckBox
            $checkbox.Text = [string]$app.name
            $checkbox.AutoSize = $true
            $checkbox.Tag = [pscustomobject]@{
                name     = [string]$app.name
                id       = [string]$app.id
                category = [string]$category.name
                common   = [bool]$app.common
            }
            $null = $script:AppCheckBoxes.Add($checkbox)
            [void]$flow.Controls.Add($checkbox)
        }

        [void]$group.Controls.Add($flow)
        [void]$Container.Controls.Add($group)
    }
}

function New-TweaksGroup {
    $group = New-Object System.Windows.Forms.GroupBox
    $group.Text = "Windows Tweaks"
    $group.Width = 380
    $group.Height = 230
    $group.Location = New-Object System.Drawing.Point(470, 15)

    $titleSystem = New-Object System.Windows.Forms.Label
    $titleSystem.Text = "System"
    $titleSystem.AutoSize = $true
    $titleSystem.Location = New-Object System.Drawing.Point(15, 30)
    [void]$group.Controls.Add($titleSystem)

    $systemTweaks = @(
        @{ Key = "OldContextMenu"; Text = "Restore old Windows 10 style context menu"; Y = 50 }
        @{ Key = "DisableMouseAcceleration"; Text = "Turn off mouse acceleration"; Y = 72 }
        @{ Key = "DisableStickyKeysShortcut"; Text = "Disable Sticky Keys keyboard shortcut"; Y = 94 }
        @{ Key = "DisableFastStartup"; Text = "Disable fast startup"; Y = 116 }
    )

    foreach ($item in $systemTweaks) {
        $cb = New-Object System.Windows.Forms.CheckBox
        $cb.Text = $item.Text
        $cb.AutoSize = $true
        $cb.Location = New-Object System.Drawing.Point(20, $item.Y)
        $script:TweakCheckBoxes[$item.Key] = $cb
        [void]$group.Controls.Add($cb)
    }

    $titleExplorer = New-Object System.Windows.Forms.Label
    $titleExplorer.Text = "File Explorer"
    $titleExplorer.AutoSize = $true
    $titleExplorer.Location = New-Object System.Drawing.Point(15, 148)
    [void]$group.Controls.Add($titleExplorer)

    $explorerTweaks = @(
        @{ Key = "ShowFileExtensions"; Text = "Show file extensions for known file types"; Y = 168 }
        @{ Key = "ShowHiddenFiles"; Text = "Show hidden files, folders and drives"; Y = 190 }
    )

    foreach ($item in $explorerTweaks) {
        $cb = New-Object System.Windows.Forms.CheckBox
        $cb.Text = $item.Text
        $cb.AutoSize = $true
        $cb.Location = New-Object System.Drawing.Point(20, $item.Y)
        $script:TweakCheckBoxes[$item.Key] = $cb
        [void]$group.Controls.Add($cb)
    }

    return $group
}

function New-MainForm {
    $config = Load-AppConfig -Path $script:ConfigPath

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "WinQuickstart"
    $form.Size = New-Object System.Drawing.Size(880, 640)
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.MaximizeBox = $false

    $appsLabel = New-Object System.Windows.Forms.Label
    $appsLabel.Text = "Apps"
    $appsLabel.AutoSize = $true
    $appsLabel.Location = New-Object System.Drawing.Point(15, 15)
    [void]$form.Controls.Add($appsLabel)

    $appPanel = New-Object System.Windows.Forms.FlowLayoutPanel
    $appPanel.Location = New-Object System.Drawing.Point(15, 35)
    $appPanel.Size = New-Object System.Drawing.Size(440, 520)
    $appPanel.AutoScroll = $true
    $appPanel.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $appPanel.WrapContents = $false
    Add-AppCategoriesToUi -Container $appPanel -Categories $config.categories
    [void]$form.Controls.Add($appPanel)

    $tweaksGroup = New-TweaksGroup
    [void]$form.Controls.Add($tweaksGroup)

    $script:CommonButton = New-Object System.Windows.Forms.Button
    $script:CommonButton.Text = "Select Common Apps"
    $script:CommonButton.Size = New-Object System.Drawing.Size(170, 30)
    $script:CommonButton.Location = New-Object System.Drawing.Point(470, 260)
    $script:CommonButton.Add_Click({
        foreach ($checkBox in $script:AppCheckBoxes) {
            $isCommon = [bool]$checkBox.Tag.common
            $checkBox.Checked = $isCommon
        }
        Update-Status -Message "Common apps selected."
    })
    [void]$form.Controls.Add($script:CommonButton)

    $script:ClearButton = New-Object System.Windows.Forms.Button
    $script:ClearButton.Text = "Clear App Selection"
    $script:ClearButton.Size = New-Object System.Drawing.Size(170, 30)
    $script:ClearButton.Location = New-Object System.Drawing.Point(650, 260)
    $script:ClearButton.Add_Click({
        foreach ($checkBox in $script:AppCheckBoxes) {
            $checkBox.Checked = $false
        }
        Update-Status -Message "App selection cleared."
    })
    [void]$form.Controls.Add($script:ClearButton)

    $script:InstallButton = New-Object System.Windows.Forms.Button
    $script:InstallButton.Text = "Install Selected Apps"
    $script:InstallButton.Size = New-Object System.Drawing.Size(350, 34)
    $script:InstallButton.Location = New-Object System.Drawing.Point(470, 302)
    $script:InstallButton.Add_Click({
        Install-SelectedApps -CheckBoxes $script:AppCheckBoxes
    })
    [void]$form.Controls.Add($script:InstallButton)

    $script:TweakButton = New-Object System.Windows.Forms.Button
    $script:TweakButton.Text = "Apply Selected Tweaks"
    $script:TweakButton.Size = New-Object System.Drawing.Size(350, 34)
    $script:TweakButton.Location = New-Object System.Drawing.Point(470, 344)
    $script:TweakButton.Add_Click({
        Apply-SelectedTweaks -Tweaks $script:TweakCheckBoxes
    })
    [void]$form.Controls.Add($script:TweakButton)

    $statusLabel = New-Object System.Windows.Forms.Label
    $statusLabel.Text = "Status"
    $statusLabel.AutoSize = $true
    $statusLabel.Location = New-Object System.Drawing.Point(470, 390)
    [void]$form.Controls.Add($statusLabel)

    $script:StatusTextBox = New-Object System.Windows.Forms.TextBox
    $script:StatusTextBox.Multiline = $true
    $script:StatusTextBox.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $script:StatusTextBox.ReadOnly = $true
    $script:StatusTextBox.Size = New-Object System.Drawing.Size(350, 165)
    $script:StatusTextBox.Location = New-Object System.Drawing.Point(470, 410)
    [void]$form.Controls.Add($script:StatusTextBox)

    $hasWinget = Test-WinGetAvailable
    if (-not $hasWinget) {
        $script:InstallButton.Enabled = $false
        Update-Status -Message "WinGet not found. Install App Installer from Microsoft Store."
    }
    else {
        Update-Status -Message "Ready. Select apps or tweaks and run."
    }
    if ($script:EnableLogging) {
        Update-Status -Message "Log file: $script:LogFile"
    }
    else {
        Update-Status -Message "Logging is disabled."
    }

    return $form
}

try {
    $mainForm = New-MainForm
    [void]$mainForm.ShowDialog()
}
catch {
    $message = "Fatal error: $($_.Exception.Message)"
    Write-AppLog -Message $message -Level "ERROR"
    [System.Windows.Forms.MessageBox]::Show(
        $message,
        "WinQuickstart Error",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
    throw
}
