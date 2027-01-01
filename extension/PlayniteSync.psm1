#requires -Version 5.1
. (Join-Path $PSScriptRoot 'SyncCore.ps1')

$script:SyncInProgress = $false

function Get-SyncDataPath {
    if ([string]::IsNullOrWhiteSpace($CurrentExtensionDataPath)) {
        throw 'Playnite extension data path is unavailable.'
    }
    $null = New-Item -ItemType Directory -Path $CurrentExtensionDataPath -Force -ErrorAction Stop
    return $CurrentExtensionDataPath
}

function Get-SyncConfig {
    param([string]$DataPath)
    $path = Join-Path $DataPath 'config.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        [ordered]@{
            RemotePath = ''
            RclonePath = 'rclone.exe'
            AutoSync = $true
            TimeoutSeconds = 45
        } | ConvertTo-Json | Set-Content -LiteralPath $path -Encoding UTF8 -ErrorAction Stop
    }
    $config = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($config.AutoSync -isnot [bool] -or $config.RemotePath -isnot [string] -or
        $config.RclonePath -isnot [string] -or $config.TimeoutSeconds -isnot [int] -or
        $config.TimeoutSeconds -lt 5 -or $config.TimeoutSeconds -gt 120) {
        throw 'Invalid config.json; check the documented fields and types.'
    }
    return $config
}

function Write-SyncLog {
    param([string]$DataPath, [string]$Message)
    try {
        $log = Join-Path $DataPath 'sync.log'
        if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 1MB) {
            Move-Item -LiteralPath $log -Destination (Join-Path $DataPath 'sync.previous.log') -Force -ErrorAction Stop
        }
        Add-Content -LiteralPath $log -Encoding UTF8 -Value ('{0:o} {1}' -f [DateTime]::UtcNow, $Message) -ErrorAction Stop
    } catch { Write-Warning 'Playnite Sync could not write its log.' }
}

function Invoke-PlayniteSync {
    param([bool]$Manual)
    if ($script:SyncInProgress) { return }
    $script:SyncInProgress = $true
    $dataPath = $null
    $temporary = $null
    $lock = $null
    $stage = 'initialization'
    try {
        $dataPath = Get-SyncDataPath
        $config = Get-SyncConfig $dataPath
        if (-not $Manual -and -not $config.AutoSync) { return }
        if ([string]::IsNullOrWhiteSpace($config.RemotePath)) {
            if ($Manual) { $PlayniteApi.Dialogs.ShowMessage("Set RemotePath in config.json first. Use Extensions > Playnite Sync: Open configuration folder.") }
            return
        }
        $stage = 'configuration'
        Assert-SyncRemotePath $config.RemotePath
        $exe = Resolve-SyncRclone $config.RclonePath

        $stage = 'lock'
        # FileShare.None also excludes a second Playnite process using this data path.
        $lock = [IO.File]::Open((Join-Path $dataPath 'sync.lock'), [IO.FileMode]::OpenOrCreate,
            [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)

        $stage = 'CSV export'
        $temporary = Join-Path $dataPath ('snapshot-' + [Guid]::NewGuid().ToString('N') + '.tmp')
        $count = Export-SyncCsv @($PlayniteApi.Database.Games) $temporary
        $snapshot = Join-Path $dataPath 'library.csv'
        if (Test-Path -LiteralPath $snapshot) {
            [IO.File]::Replace($temporary, $snapshot, [NullString]::Value)
        } else { [IO.File]::Move($temporary, $snapshot) }
        $temporary = $null

        $stage = 'rclone copy and MD5 verification'
        Sync-Snapshot $exe $snapshot $config.RemotePath $config.TimeoutSeconds
        Write-SyncLog $dataPath "SUCCESS: $count entries; remote MD5 verified (unchanged content is skipped by rclone)."
        if ($Manual) { $PlayniteApi.Dialogs.ShowMessage("Playnite Sync: $count entries verified on Google Drive.") }
    } catch {
        # Only known, deliberately sanitized errors are logged; no game names,
        # remote paths, credentials, command lines or rclone diagnostic output.
        $message = "FAILED at $stage ($($_.Exception.GetType().Name))."
        if ($_.Exception.Message -match '^rclone (copyto|md5sum) failed \(exit code \d+\)\.$|^rclone exceeded the operation timeout\.$|^Remote MD5 mismatch\.$|^Expected exactly one usable remote MD5 checksum\.$|^Empty library; export refused\.$') {
            $message += ' ' + $_.Exception.Message
        }
        if ($dataPath) { Write-SyncLog $dataPath $message }
        else { Write-Warning $message }
        if ($Manual) { $PlayniteApi.Dialogs.ShowMessage("Playnite Sync: $message See sync.log in the extension data folder.") }
    } finally {
        if ($temporary -and (Test-Path -LiteralPath $temporary)) {
            Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
        }
        if ($null -ne $lock) { $lock.Dispose() }
        $script:SyncInProgress = $false
    }
}

# Playnite passes one event argument after all library integrations finish.
function OnLibraryUpdated {
    param($eventArgs)
    Invoke-PlayniteSync $false
}

function Invoke-SyncMenu {
    param($scriptMainMenuItemActionArgs)
    Invoke-PlayniteSync $true
}

function Open-SyncConfiguration {
    param($scriptMainMenuItemActionArgs)
    try {
        $dataPath = Get-SyncDataPath
        if (-not (Test-Path -LiteralPath (Join-Path $dataPath 'config.json'))) {
            $null = Get-SyncConfig $dataPath
        }
        Invoke-Item -LiteralPath $dataPath -ErrorAction Stop
    } catch {
        $PlayniteApi.Dialogs.ShowMessage('Unable to open configuration folder. Check the extension data path and config.json.')
    }
}

function GetMainMenuItems {
    param($getMainMenuItemsArgs)
    $sync = New-Object Playnite.SDK.Plugins.ScriptMainMenuItem
    $sync.Description = 'Playnite Sync: Sync library to Google Drive'
    $sync.FunctionName = 'Invoke-SyncMenu'
    $sync.MenuSection = '@'
    $configure = New-Object Playnite.SDK.Plugins.ScriptMainMenuItem
    $configure.Description = 'Playnite Sync: Open configuration folder'
    $configure.FunctionName = 'Open-SyncConfiguration'
    $configure.MenuSection = '@'
    return @($sync, $configure)
}

Export-ModuleMember -Function OnLibraryUpdated, GetMainMenuItems, Invoke-SyncMenu, Open-SyncConfiguration
