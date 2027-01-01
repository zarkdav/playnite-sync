#requires -Version 5.1
param([switch]$Integration)
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'extension/SyncCore.ps1')

function Assert-Equal($Actual, $Expected, $Message) {
    if ($Actual -cne $Expected) {
        throw "$Message (expected: $Expected; got: $Actual)"
    }
}

function Assert-Throws([scriptblock]$Action, [string]$Message) {
    try { & $Action | Out-Null } catch { return }
    throw "Expected error: $Message"
}

$root = Join-Path ([IO.Path]::GetTempPath()) ('PlayniteSync-test-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $root
try {
    $fixture = @(
        [pscustomobject]@{ Name = 'Zeta, "Test"'; Source = $null; SourceId = [Guid]::Empty; GameId = '001'; PluginId = 'fixture'; Id = '2'; ReleaseDate = $null; Added = $null; Hidden = $true },
        [pscustomobject]@{ Name = ('Alpha ' + [char]0xE9); Source = [pscustomobject]@{Name='Example'}; SourceId = [Guid]::Empty; GameId = '002'; PluginId = 'fixture'; Id = '1'; ReleaseDate = [pscustomobject]@{Year=2020;Month=2;Day=$null}; Added = [datetime]'2026-01-01T10:00:00'; Hidden = $false }
    )
    $a = Join-Path $root 'input.csv'
    $b = Join-Path $root 'second.csv'
    Assert-Equal (Export-SyncCsv $fixture $a) 2 'Row count'
    $rows = @(Import-Csv -LiteralPath $a)
    Assert-Equal ($rows[0].PSObject.Properties.Name -join ',') 'Name,Source,GameId,PluginId,ReleaseDate,Added,Hidden' 'CSV schema'
    Assert-Equal $rows[0].Name $fixture[1].Name 'Unicode'
    Assert-Equal $rows[0].GameId '002' 'Leading zero'
    Assert-Equal $rows[0].ReleaseDate '2020-02' 'Partial date'
    Assert-Equal $rows[1].ReleaseDate '' 'Unknown date'
    Assert-Equal $rows[1].Name $fixture[0].Name 'Quoted comma'
    Assert-Equal $rows[1].Source '' 'Missing source'
    Assert-Equal $rows[1].Hidden 'True' 'Hidden game'
    $null = Export-SyncCsv @($fixture[1],$fixture[0]) $b
    Assert-Equal (Get-FileHash $a).Hash (Get-FileHash $b).Hash 'Deterministic ordering'
    Assert-Throws { Export-SyncCsv @() $b } 'Empty library'
    Assert-Throws { Assert-SyncRemotePath 'C:/library.csv' } 'Local path'
    Assert-Throws { Assert-SyncRemotePath ':drive:library.csv' } 'Backend override'
    Assert-Throws { Assert-SyncRemotePath 'example:folder/' } 'Directory target'
    Assert-SyncRemotePath 'example:Folder With Spaces/library.csv'
    Assert-Equal (ConvertTo-SyncArgument 'a b') '"a b"' 'Spaces'
    Assert-Equal (ConvertTo-SyncArgument 'a"b') '"a\"b"' 'Embedded quote'

    # Synthetic rclone JSON records: periodic stats may precede the final record.
    Assert-Equal (Get-SyncTransferStatus '{"stats":{"transfers":0}}') 'UNCHANGED' 'Zero transfers'
    Assert-Equal (Get-SyncTransferStatus "{`"stats`":{`"transfers`":0}}\n{`"stats`":{`"transfers`":1}}".Replace('\n',"`n")) 'TRANSFERRED' 'Final transfer count'
    Assert-Equal (Get-SyncTransferStatus '{"msg":"private example"}') 'UNKNOWN' 'Missing statistics'
    Assert-Equal (Get-SyncTransferStatus '{"stats":{"transfers":"invalid"}}') 'UNKNOWN' 'Invalid statistics'

    if ($Integration) {
        # Isolated temporary local backend, no Google credentials or user data.
        $exe = Resolve-SyncRclone 'rclone.exe'
        $name = 'psfixture' + [Guid]::NewGuid().ToString('N')
        $envName = 'RCLONE_CONFIG_' + $name.ToUpperInvariant() + '_TYPE'
        [Environment]::SetEnvironmentVariable($envName,'local','Process')
        Push-Location $root
        $oldCwd = [Environment]::CurrentDirectory
        [Environment]::CurrentDirectory = $root
        try {
            $remote = $name + ':output/library.csv'
            Assert-Equal (Sync-Snapshot $exe $a $remote) 'TRANSFERRED' 'Initial transfer status'
            $dest = Join-Path $root 'output/library.csv'
            Assert-Equal (Get-FileHash $dest).Hash (Get-FileHash $a).Hash 'First upload'
            $stamp = (Get-Item $dest).LastWriteTimeUtc
            Start-Sleep -Milliseconds 1100
            Assert-Equal (Sync-Snapshot $exe $a $remote) 'UNCHANGED' 'Unchanged transfer status'
            Assert-Equal (Get-Item $dest).LastWriteTimeUtc $stamp 'Unchanged destination'
            Add-Content -LiteralPath $a -Value 'changed'
            Assert-Equal (Sync-Snapshot $exe $a $remote) 'TRANSFERRED' 'Changed transfer status'
            Assert-Equal (Get-FileHash $dest).Hash (Get-FileHash $a).Hash 'Changed upload'
            Remove-Item -LiteralPath $dest
            Assert-Equal (Sync-Snapshot $exe $a $remote) 'TRANSFERRED' 'Missing destination status'
            Assert-Equal (Get-FileHash $dest).Hash (Get-FileHash $a).Hash 'Missing destination repair'
        } finally {
            [Environment]::CurrentDirectory = $oldCwd
            Pop-Location
            [Environment]::SetEnvironmentVariable($envName,$null,'Process')
        }
    }

    # Parse every extension script using the PowerShell runtime running the test.
    Get-ChildItem (Join-Path (Split-Path $PSScriptRoot -Parent) 'extension') -Include *.ps1,*.psm1 -Recurse | ForEach-Object {
        $tokens = $null; $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$tokens,[ref]$errors)
        if ($errors.Count) { throw ($errors | Out-String) }
    }
    # Import the real Playnite module: helpers must be visible to the host.
    $module = Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'extension/PlayniteSync.psm1') -Force -PassThru -DisableNameChecking
    try {
        foreach ($name in @('Get-SyncDataPath','Get-SyncConfig','Sync-Snapshot','Export-SyncCsv','Get-SyncTransferStatus','Format-SyncFailure','OnLibraryUpdated','GetMainMenuItems','Open-SyncConfiguration','Invoke-SyncMenu')) {
            if (-not $module.ExportedFunctions.ContainsKey($name)) { throw "Missing module export: $name" }
        }
        $config = Get-SyncConfig $root
        Assert-Equal $config.AutoSync $true 'Default configuration'
        $configPath = Join-Path $root 'config.json'
        Set-Content -LiteralPath $configPath -Value '{"RemotePath":"fixture:library.csv","RclonePath":"rclone.exe","AutoSync":"private-fixture","TimeoutSeconds":45}'
        try { $null = Get-SyncConfig $root; throw 'Expected config error' }
        catch {
            $formatted = Format-SyncFailure 'configuration' $_
            if ($formatted -notlike '*AutoSync must be a JSON boolean.*' -or $formatted -like '*private-fixture*') {
                throw 'Configuration error was not correctly sanitized.'
            }
        }
        try { throw 'private-fixture' }
        catch {
            $formatted = Format-SyncFailure 'configuration' $_
            if ($formatted -like '*private-fixture*') { throw 'Unexpected exception was disclosed.' }
        }
    } finally { Remove-Module $module }
    'PASS: Playnite Sync tests'
} finally { Remove-Item -LiteralPath $root -Recurse -Force }
