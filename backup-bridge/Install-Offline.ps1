[CmdletBinding()]
param(
    [string]$RepositoryBase,
    [string]$LocalKit=(Join-Path $env:LOCALAPPDATA 'AI Studio Recovery Kit'),
    [hashtable]$BridgeOptions=@{},
    [switch]$VerifyOnly
)

. "$PSScriptRoot\Bridge\Snapshot.Common.ps1"
$manifest = Join-Path $PSScriptRoot 'OFFLINE-SHA256.txt'
$files = @{}
foreach ($line in Get-Content -LiteralPath $manifest -Encoding UTF8) {
    if ($line -notmatch '^([A-Fa-f0-9]{64})  ([^:]+)$') { throw 'Invalid offline manifest.' }
    $expected = $Matches[1]
    $relative = $Matches[2]
    $path = Get-LocalPath (Join-Path $PSScriptRoot $relative)
    if (!(Test-PathInside $path $PSScriptRoot) -or (Get-Hash $path) -ne $expected) {
        throw "Offline file verification failed: $relative"
    }
    $files.Add($relative,$expected)
}
foreach ($required in @('Bridge\Install-Bridge.ps1','Duplicati-2.4.1.2-win-x64.zip','Recovery-Kit\KIT-SHA256SUMS.txt')) {
    if (!$files.ContainsKey($required)) { throw "Offline bundle is incomplete: $required" }
}
Write-Host "Verified offline bundle ($($files.Count) files)."
if ($VerifyOnly) { return }
if (!$RepositoryBase) { $RepositoryBase = Read-Host 'Local Duplicati destination folder, outside cloud sync' }
if (!$RepositoryBase) { throw 'Specify a local Duplicati destination.' }
$originalKit = Join-Path $PSScriptRoot 'Recovery-Kit'
$local = Get-LocalPath $LocalKit
if (Test-Path -LiteralPath $local) {
    if ((Get-Hash (Join-Path $local 'KIT-SHA256SUMS.txt')) -ne (Get-Hash (Join-Path $originalKit 'KIT-SHA256SUMS.txt'))) {
        throw 'Existing Recovery Kit differs. Choose a new LocalKit directory.'
    }
} else {
    foreach ($relative in $files.Keys | Where-Object { $_.StartsWith('Recovery-Kit\', [StringComparison]::OrdinalIgnoreCase) }) {
        $source = Get-LocalPath (Join-Path $PSScriptRoot $relative)
        $target = Get-LocalPath (Join-Path $local $relative.Substring('Recovery-Kit\'.Length))
        if (!(Test-PathInside $source $originalKit) -or !(Test-PathInside $target $local)) { throw 'Invalid Recovery Kit file path.' }
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target)) | Out-Null
        [IO.File]::Copy($source,$target,$false)
    }
}
& (Join-Path $local 'Setup-Backup.ps1') -VerifyOnly
& "$PSScriptRoot\Bridge\Install-Bridge.ps1" @BridgeOptions -RepositoryBase $RepositoryBase -RecoveryKit $local -DuplicatiZip "$PSScriptRoot\Duplicati-2.4.1.2-win-x64.zip"
