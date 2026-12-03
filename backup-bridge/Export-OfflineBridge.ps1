[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Destination,
    [Parameter(Mandatory)][string]$DuplicatiZip,
    [Parameter(Mandatory)][string]$RecoveryKit
)

. "$PSScriptRoot\Snapshot.Common.ps1"
$target = Get-LocalPath $Destination
$kit = Get-LocalPath $RecoveryKit
$zip = Get-LocalPath $DuplicatiZip
if ((Test-Path -LiteralPath $target) -or (Test-PathInside $target (Split-Path -Parent $PSScriptRoot)) -or
    (Test-PathInside $target $kit)) { throw 'Choose a new destination outside both source folders.' }
Assert-OfficialDuplicatiZip $zip
& (Join-Path $kit 'Setup-Backup.ps1') -VerifyOnly

$parent = [IO.Path]::GetDirectoryName($target)
[IO.Directory]::CreateDirectory($parent) | Out-Null
$temporary = Join-Path $parent ('offline-bridge-partial-' + [guid]::NewGuid().ToString('N'))
$bridgeDir = Join-Path $temporary 'Bridge'
$kitDir = Join-Path $temporary 'Recovery-Kit'
[IO.Directory]::CreateDirectory($bridgeDir) | Out-Null
[IO.Directory]::CreateDirectory($kitDir) | Out-Null
foreach ($name in @('Bridge.ps1','BBSnapshot.ps1','Snapshot.Common.ps1','Usb-Bridge.ps1','Install-Bridge.ps1','README.ru.md','Verification.ru.md')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $bridgeDir
}
foreach ($name in @('Install-Offline.ps1','Install-Offline.cmd','TRANSFER.ru.md')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $temporary
}
Copy-Item -LiteralPath $zip -Destination (Join-Path $temporary 'Duplicati-2.4.1.2-win-x64.zip')
Copy-Item -LiteralPath (Join-Path $kit 'KIT-SHA256SUMS.txt') -Destination $kitDir
foreach ($line in Get-Content -LiteralPath (Join-Path $kit 'KIT-SHA256SUMS.txt') -Encoding UTF8) {
    if ($line -notmatch '^[A-Fa-f0-9]{64}  ([^:]+)$') { throw 'Invalid Recovery Kit manifest.' }
    $relative = $Matches[1]
    $source = Get-LocalPath (Join-Path $kit $relative)
    $destinationFile = Get-LocalPath (Join-Path $kitDir $relative)
    if (!(Test-PathInside $source $kit) -or !(Test-PathInside $destinationFile $kitDir)) {
        throw 'Unexpected Recovery Kit file path.'
    }
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destinationFile)) | Out-Null
    [IO.File]::Copy($source,$destinationFile,$false)
}
& (Join-Path $kitDir 'Setup-Backup.ps1') -VerifyOnly
$manifest = Join-Path $temporary 'OFFLINE-SHA256.txt'
Get-TreeFiles $temporary -RejectExcluded | Sort-Object FullName | ForEach-Object {
    "$(Get-Hash $_.FullName)  $($_.FullName.Substring($temporary.Length+1))"
} | Set-Content -LiteralPath $manifest -Encoding UTF8
[IO.Directory]::Move($temporary,$target)
Write-Host "Offline bundle: $target"
Write-Host "Manifest SHA-256: $(Get-Hash (Join-Path $target 'OFFLINE-SHA256.txt'))"
