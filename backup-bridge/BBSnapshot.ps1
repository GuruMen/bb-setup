# The cold-copy rules, private ACL and SQLite check come from Recovery Kit.
function Assert-BBStopped($Config) {
    foreach ($port in $Config.ports) {
        $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, [int]$port)
        $probe.ExclusiveAddressUse = $true
        try { $probe.Start() }
        catch { throw "BB local port $port is in use. Close BB, BB Photo and their agents." }
        finally { $probe.Stop() }
    }
    foreach ($root in @($Config.mainData, $Config.photoData, $Config.mainCodex, $Config.photoCodex)) {
        foreach ($db in Get-ChildItem -LiteralPath $root -File -Force) {
            if ($db.Name -notmatch '\.(?:db|sqlite)(?:-wal|-shm|-journal)?$' -or (Test-ExcludedName $db.Name) -and $db.Name -notmatch '-shm$') { continue }
            if ($db.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked database is unsupported.' }
            try { [IO.File]::Open($db.FullName, 'Open', 'Read', 'None').Dispose() }
            catch { throw 'A database is still open. Close BB and Codex, then retry.' }
        }
    }
}

function Get-SnapshotInventory($Config) {
    $inventory = @{}
    $groups = @(
        @{ root = $Config.mainData; path = 'BB\data'; kind = 'data' }
        @{ root = $Config.photoData; path = 'BB-Photo\data'; kind = 'data' }
        @{ root = $Config.mainCodex; path = 'BB\codex'; kind = 'codex' }
        @{ root = $Config.photoCodex; path = 'BB-Photo\codex'; kind = 'codex' }
        @{ root = $Config.mainProjects; path = 'BB\projects'; kind = 'optional' }
        @{ root = $Config.photoProjects; path = 'BB-Photo\Photos'; kind = 'optional' }
    )
    foreach ($group in $groups) {
        if (!$group.root) { continue }
        $root = Get-LocalPath $group.root
        $selected = @()
        $folders = @()
        if ($group.kind -eq 'optional') {
            if (Test-Path -LiteralPath $root -PathType Container) { $selected = @(Get-TreeFiles $root) }
        } elseif ($group.kind -eq 'data') {
            $base = Get-LocalPath (Join-Path $root 'bb.db')
            if (!(Test-Path -LiteralPath $base -PathType Leaf)) { throw "Missing database: $base" }
            $selected = @(Get-Item -LiteralPath $base -Force)
            foreach ($name in @('bb.db-wal','bb.db-journal','AGENTS.md')) {
                $path = Get-LocalPath (Join-Path $root $name)
                if (Test-Path -LiteralPath $path -PathType Leaf) { $selected += Get-Item -LiteralPath $path -Force }
            }
            $folders = @('attachments','thread-storage','skills','plugins\environment-personal-workspace\host-data\workspaces')
        } else {
            $selected = @(Get-ChildItem -LiteralPath $root -File -Force | Where-Object {
                $_.Name -match '^(?:session_index\.jsonl|(?:state|thread_history|goals|memories)_\d+\.sqlite(?:-wal|-journal)?)$' -and
                !($_.Attributes -band [IO.FileAttributes]::ReparsePoint)
            })
            $folders = @('sessions','archived_sessions','generated_images','skills')
        }
        foreach ($name in $folders) {
            $folder = Get-LocalPath (Join-Path $root $name)
            if (Test-Path -LiteralPath $folder -PathType Container) { $selected += @(Get-TreeFiles $folder) }
        }
        $prefixLength = $root.TrimEnd('\').Length + 1
        foreach ($file in $selected) {
            $relative = Join-Path $group.path $file.FullName.Substring($prefixLength)
            $inventory.Add($relative, [pscustomobject]@{ path=$file.FullName; size=$file.Length; stamp=$file.LastWriteTimeUtc.Ticks })
        }
    }
    return $inventory
}

function Invoke-WithBBSnapshot($Config, $Versions, [scriptblock]$Consume) {
    Assert-BBStopped $Config
    $inventory = Get-SnapshotInventory $Config
    $work = Get-LocalPath $Config.workRoot
    $stage = Join-Path $work 'bb-cold-snapshot'
    $drive = New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($work))
    if ($drive.DriveType -ne 'Fixed' -or $drive.DriveFormat -ne 'NTFS') { throw 'Snapshot work root requires a fixed NTFS drive.' }
    $bytes = ($inventory.Values | Measure-Object -Property size -Sum).Sum
    if ($drive.AvailableFreeSpace -lt ($bytes + 256MB)) { throw 'Insufficient space for the private snapshot.' }
    [IO.Directory]::CreateDirectory($work) | Out-Null
    New-PrivateDirectory $stage
    try {
        foreach ($relative in $inventory.Keys) {
            $file = Join-Path $stage $relative
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file)) | Out-Null
            [IO.File]::Copy($inventory[$relative].path, $file, $false)
        }
        Assert-BBStopped $Config
        $after = Get-SnapshotInventory $Config
        if ($after.Count -ne $inventory.Count) { throw 'Snapshot source changed during copying.' }
        foreach ($relative in $inventory.Keys) {
            if (!$after.ContainsKey($relative) -or $after[$relative].size -ne $inventory[$relative].size -or
                $after[$relative].stamp -ne $inventory[$relative].stamp) { throw 'Snapshot source changed during copying.' }
        }
        $databases = @($inventory.Keys | Where-Object { $_ -match '^BB(?:-Photo)?\\(?:data\\bb\.db|codex\\[^\\]+\.sqlite)$' })
        foreach ($db in $databases) { Test-Sqlite (Join-Path $stage $db) }
        # Read-only SQLite can produce shared-memory files on a private copy.
        foreach ($db in $databases) {
            $shm = Join-Path $stage ($db + '-shm')
            if (Test-Path -LiteralPath $shm -PathType Leaf) { [IO.File]::Delete($shm) }
        }
        $files = foreach ($relative in $inventory.Keys | Sort-Object) {
            $path = Join-Path $stage $relative
            [pscustomobject]@{ path=$relative; size=(Get-Item -LiteralPath $path -Force).Length; sha256=(Get-Hash $path) }
        }
        [pscustomobject]@{ format=1; createdUtc=[DateTime]::UtcNow.ToString('o'); versions=$Versions
            sqlite=$databases; files=@($files) } | ConvertTo-Json -Depth 6 |
            Set-Content -LiteralPath (Join-Path $stage 'bridge-manifest.json') -Encoding UTF8
        & $Consume $stage
    } finally {
        $resolved = Get-LocalPath $stage
        if ($resolved -ne $stage -or [IO.Path]::GetDirectoryName($resolved) -ne $work.TrimEnd('\')) {
            throw 'Staging directory changed unexpectedly.'
        }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}

function Test-BBSnapshot([string]$Root) {
    $manifestPath = Join-Path $Root 'bridge-manifest.json'
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($manifest.format -ne 1) { throw 'Unsupported snapshot manifest.' }
    $expected = @{}
    foreach ($file in $manifest.files) { $expected.Add($file.path, $file) }
    $count = 0
    foreach ($file in Get-TreeFiles $Root -RejectExcluded) {
        if ($file.FullName -eq $manifestPath) { continue }
        $relative = $file.FullName.Substring($Root.Length+1)
        $entry = $expected[$relative]
        if (!$entry -or $entry.size -ne $file.Length -or $entry.sha256 -ne (Get-Hash $file.FullName)) {
            throw 'Restored file differs from the manifest.'
        }
        $count++
    }
    if ($count -ne $expected.Count) { throw 'Restored files are missing.' }
    foreach ($db in @('BB\data\bb.db','BB-Photo\data\bb.db')) {
        if ($db -notin $manifest.sqlite) { throw 'Required BB database is missing.' }
    }
    foreach ($db in $manifest.sqlite) {
        if (!$expected.ContainsKey($db)) { throw 'Database is outside the verified manifest.' }
        Test-Sqlite (Join-Path $Root $db)
    }
    return $manifest.versions
}
