# Windows PowerShell 5.1 compatible. This file has no Playnite dependencies.
function Format-SyncReleaseDate {
    param($Date)
    if ($null -eq $Date -or $Date.Year -lt 1) { return '' }
    $value = '{0:D4}' -f [int]$Date.Year
    if ($null -ne $Date.Month -and $Date.Month -gt 0) {
        $value += '-{0:D2}' -f [int]$Date.Month
        if ($null -ne $Date.Day -and $Date.Day -gt 0) {
            $value += '-{0:D2}' -f [int]$Date.Day
        }
    }
    return $value
}

function Export-SyncCsv {
    param([object[]]$Games, [string]$Path)
    # Sorting by the internal ID as a final tie-breaker keeps duplicates stable.
    $rows = @($Games | Sort-Object Name, SourceId, GameId, PluginId, Id | ForEach-Object {
        [pscustomobject][ordered]@{
            Name        = [string]$_.Name
            Source      = [string]$_.Source.Name
            GameId      = [string]$_.GameId
            PluginId    = [string]$_.PluginId
            ReleaseDate = Format-SyncReleaseDate $_.ReleaseDate
            Added       = if ($null -ne $_.Added) {
                $_.Added.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
            } else { '' }
            Hidden      = [bool]$_.Hidden
        }
    })
    if ($rows.Count -eq 0) {
        # Protect an existing inventory against an unexpectedly empty database.
        throw 'Empty library; export refused.'
    }
    $rows | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
    return $rows.Count
}

function Resolve-SyncRclone {
    param([string]$Executable)
    if ([string]::IsNullOrWhiteSpace($Executable)) { throw 'RclonePath is empty.' }
    try {
        $command = Get-Command -Name $Executable -CommandType Application -ErrorAction Stop |
            Select-Object -First 1
    } catch { throw 'RclonePath executable not found; configure a valid rclone.exe path.' }
    if ([IO.Path]::GetExtension($command.Source) -ine '.exe') {
        throw 'RclonePath must resolve to an executable (.exe).'
    }
    return $command.Source
}

function ConvertTo-SyncArgument {
    param([string]$Value)
    # Windows CommandLineToArgvW / CRT quoting: escape quotes and preceding
    # backslashes, and double trailing backslashes before the closing quote.
    $escaped = [regex]::Replace($Value, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    return '"' + $escaped + '"'
}

function Get-SyncTransferStatus {
    param([string]$Diagnostics)
    # rclone's JSON statistics are cumulative and the final record reports
    # completed transfers. Never persist or return the raw diagnostic stream.
    $lastCount = $null
    foreach ($line in ($Diagnostics -split '\r?\n')) {
        if (-not $line.Trim()) { continue }
        try { $record = ConvertFrom-Json -InputObject $line -ErrorAction Stop }
        catch { continue }
        if ($null -ne $record.stats -and
            $null -ne $record.stats.PSObject.Properties['transfers']) {
            $number = $record.stats.transfers
            if ($number -is [int] -or $number -is [long]) {
                if ($number -ge 0) { $lastCount = $number }
            }
        }
    }
    if ($null -eq $lastCount) { return 'UNKNOWN' }
    if ($lastCount -eq 0) { return 'UNCHANGED' }
    return 'TRANSFERRED'
}

function Invoke-SyncRclone {
    param([string]$Executable, [string[]]$Arguments, [int]$TimeoutSeconds = 45, [switch]$TransferStatus)
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $Executable
    $allArgs = @($Arguments) + @('--retries','1','--low-level-retries','2','--contimeout','10s','--timeout','20s')
    $info.Arguments = (($allArgs | ForEach-Object { ConvertTo-SyncArgument $_ }) -join ' ')
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $info
    try {
        if (-not $process.Start()) { throw 'Unable to start rclone.' }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            try { $process.Kill(); $null = $process.WaitForExit(3000) } catch {}
            throw 'rclone exceeded the operation timeout.'
        }
        # Drain both redirected streams to prevent a pipe deadlock.
        if (-not $stdout.Wait(3000) -or -not $stderr.Wait(3000)) {
            throw 'rclone output streams did not close.'
        }
        if ($process.ExitCode -ne 0) {
            # Do not log stdout/stderr: remote paths or diagnostic data can be private.
            throw ('rclone {0} failed (exit code {1}).' -f $Arguments[0], $process.ExitCode)
        }
        if ($TransferStatus) { return (Get-SyncTransferStatus $stderr.Result) }
        return $stdout.Result
    } finally { $process.Dispose() }
}

function Assert-SyncRemotePath {
    param([string]$RemotePath)
    # Require a named remote and a CSV destination, rather than a local path,
    # backend override (:backend:...), or root directory. No shell is invoked.
    if ($RemotePath -notmatch '^[A-Za-z0-9][A-Za-z0-9_. -]+:[^:\r\n]+\.csv$' -or
        $RemotePath -match '(^|/)\.\.(/|$)' -or $RemotePath -match '[\\"]') {
        throw 'RemotePath must be a named rclone remote followed by a CSV file path.'
    }
}

function Sync-Snapshot {
    param([string]$Executable, [string]$LocalPath, [string]$RemotePath, [int]$TimeoutSeconds = 45)
    Assert-SyncRemotePath $RemotePath
    $localHash = (Get-FileHash -LiteralPath $LocalPath -Algorithm MD5 -ErrorAction Stop).Hash
    # --checksum compares content rather than timestamp. A matching destination
    # is not re-uploaded; missing or changed destinations are repaired.
    $outcome = Invoke-SyncRclone $Executable @('copyto','--checksum','--use-json-log','--stats-log-level','NOTICE','--log-level','NOTICE','--stats','1m',$LocalPath,$RemotePath) $TimeoutSeconds -TransferStatus
    $output = Invoke-SyncRclone $Executable @('md5sum',$RemotePath) $TimeoutSeconds
    $lines = @($output -split '\r?\n' | Where-Object { $_.Trim() })
    if ($lines.Count -ne 1 -or $lines[0] -notmatch '^([0-9a-fA-F]{32})\s+.+$') {
        throw 'Expected exactly one usable remote MD5 checksum.'
    }
    if ($Matches[1] -ine $localHash) { throw 'Remote MD5 mismatch.' }
    return $outcome
}
