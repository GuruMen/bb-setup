[CmdletBinding()]
param(
    [ValidateSet('Menu','Check','Backup','Restore','USB','VerifyUSB')][string]$Action='Menu',
    [string]$ConfigPath=(Join-Path $PSScriptRoot 'bridge.local.json'),
    [string]$Destination,
    [string]$Repository,
    [string]$UsbRoot,
    [ValidateRange(0,10000)][int]$Version=0,
    [switch]$LocalOnly
)

. "$PSScriptRoot\Snapshot.Common.ps1"
. "$PSScriptRoot\BBSnapshot.ps1"
. "$PSScriptRoot\Usb-Bridge.ps1"
$config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($config.format -ne 1) { throw 'Unsupported configuration version. Run Install-Bridge.ps1.' }

function Get-BridgeVersions {
    $bb = if (Test-Path -LiteralPath $config.bbExecutable -PathType Leaf) { (Get-Item -LiteralPath $config.bbExecutable).VersionInfo.FileVersion }
    $dup = if (Test-Path -LiteralPath $config.duplicati -PathType Leaf) { (Get-Item -LiteralPath $config.duplicati).VersionInfo.FileVersion }
    $codex = $null
    if (Get-Command $config.codexExecutable -ErrorAction SilentlyContinue) {
        $old = $env:CODEX_HOME
        try {
            $env:CODEX_HOME = Join-Path $config.stateRoot 'codex-version-check'
            [IO.Directory]::CreateDirectory($env:CODEX_HOME) | Out-Null
            $codex = (& $config.codexExecutable --version 2>$null | Select-Object -First 1)
        } finally { $env:CODEX_HOME = $old }
    }
    return [pscustomobject]@{ bb=$bb; codex=$codex; duplicati=$dup }
}

function Test-BridgePaths {
    $sources = @($config.mainData,$config.photoData,$config.mainCodex,$config.photoCodex,$config.mainProjects,$config.photoProjects) |
        Where-Object { $_ } | ForEach-Object { Get-LocalPath $_ }
    for ($a=0; $a -lt $sources.Count; $a++) {
        for ($b=$a+1; $b -lt $sources.Count; $b++) {
            if ((Test-PathInside $sources[$a] $sources[$b]) -or (Test-PathInside $sources[$b] $sources[$a])) {
                throw 'Sources must be separate. Check BB and BB Photo paths.'
            }
        }
    }
    foreach ($path in @($config.stateRoot,$config.workRoot,$config.repository,$Repository,$Destination,$UsbRoot)) {
        if (!$path) { continue }
        $local = Get-LocalPath $path
        foreach ($source in $sources) {
            if ((Test-PathInside $local $source) -or (Test-PathInside $source $local)) {
                throw 'Bridge output overlaps a source directory.'
            }
        }
    }
    $repo = Get-LocalPath $config.repository
    foreach ($path in @((Get-LocalPath $config.workRoot),(Get-LocalPath $config.stateRoot))) {
        if ((Test-PathInside $repo $path) -or (Test-PathInside $path $repo)) {
            throw 'Keep the Duplicati repository separate from state and work directories.'
        }
        $drive = New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($path))
        if ($drive.DriveType -ne 'Fixed' -or $drive.DriveFormat -ne 'NTFS') {
            throw 'State and work require a fixed NTFS drive.'
        }
    }
}

function Invoke-Duplicati([string[]]$Arguments, [Security.SecureString]$Password) {
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
    $savedPhrase = $env:PASSPHRASE
    $savedLevel = $env:DUPLICATI__USAGE_REPORTER_LEVEL
    try {
        $env:PASSPHRASE = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
        $env:DUPLICATI__USAGE_REPORTER_LEVEL = 'None'
        if ($env:PASSPHRASE.Length -lt 16) { throw 'Use a Duplicati passphrase with at least 16 characters.' }
        $temporary = Join-Path $state 'duplicati-temp'
        if (!(Test-Path -LiteralPath $temporary)) { New-PrivateDirectory $temporary }
        # The official CLI accepts PASSPHRASE. Suppress output that could include paths.
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = $null
        & $config.duplicati @Arguments "--tempdir=$temporary" '--disable-module=console-password-input' 2>&1 | Out-Null
        $exitCode = $global:LASTEXITCODE
        if ($null -eq $exitCode) { throw 'Duplicati could not start.' }
        if ($exitCode -ne 0) { throw "Duplicati $($Arguments[0]) exited with code $exitCode." }
    } finally {
        $env:PASSPHRASE = $savedPhrase
        $env:DUPLICATI__USAGE_REPORTER_LEVEL = $savedLevel
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
    }
}

if ($Action -eq 'Menu') {
    while ($true) {
        Write-Host 'AI Studio Backup Bridge'
        Write-Host '1. Проверить компоненты'
        Write-Host '2. Создать локальную копию Duplicati'
        Write-Host '3. Восстановить в новый каталог'
        Write-Host '4. Создать аварийный архив на USB'
        Write-Host '5. Проверить архив после повторного подключения USB'
        Write-Host '0. Выход'
        $choice = Read-Host 'Выберите действие'
        if (!$choice -or $choice -eq '0') { return }
        $selected = @{'1'='Check';'2'='Backup';'3'='Restore';'4'='USB';'5'='VerifyUSB'}[$choice]
        if (!$selected) { continue }
        $call = @{ Action=$selected; ConfigPath=$ConfigPath }
        try {
            if ($selected -eq 'Restore') { $call.Destination = Read-Host 'Новый каталог восстановления' }
            if ($selected -in @('Backup','Restore')) {
                if ((Read-Host 'Подтвердите локальные каталоги вне облачной синхронизации. Введите LOCAL') -cne 'LOCAL') { continue }
                $call.LocalOnly = $true
            }
            if ($selected -in @('USB','VerifyUSB')) {
                $volume = Select-UsbVolume
                if (!$volume) { continue }
                if ($selected -eq 'USB' -and $volume.FileSystem -notin @('NTFS','exFAT')) {
                    throw 'Для нового архива нужен том NTFS или exFAT. Выберите другой диск.'
                }
                $call.UsbRoot = $volume.Root
                $call.LocalOnly = $true
            }
            & $PSCommandPath @call | Out-Host
        } catch { Write-Host $_.Exception.Message -ForegroundColor Red }
    }
}
if ($Action -eq 'VerifyUSB') {
    if (!$UsbRoot -or $UsbRoot -ne [IO.Path]::GetPathRoot($UsbRoot)) { throw 'Выберите корень USB-тома.' }
    $receipt = Select-UsbReceipt (Get-LocalPath $config.stateRoot) (Get-LocalPath $UsbRoot)
    if ($receipt) { Confirm-UsbReceipt $UsbRoot $receipt }
    return
}
Test-BridgePaths
$versions = Get-BridgeVersions
if ($Action -eq 'Check') {
    $versions | Format-List
    foreach ($key in @('mainData','photoData','mainCodex','photoCodex','duplicati','recoveryKit')) {
        $value = $config.$key
        [pscustomobject]@{ Component=$key; Path=$value; Found=($value -and (Test-Path -LiteralPath $value)) }
    }
    return
}
if (!$LocalOnly) { throw 'Select local disks outside cloud sync, then specify -LocalOnly.' }

if ($Action -eq 'USB') {
    if (!$UsbRoot -or !$config.recoveryKit) { throw 'Specify a USB destination and the existing Recovery Kit.' }
    $root = Split-Path -Parent (Split-Path -Parent $config.mainData)
    $layout = @{
        mainData='BB\data'; photoData='BB-Photo\data'; mainCodex='BB\codex'; photoCodex='BB-Photo\codex'
    }
    foreach ($key in $layout.Keys) {
        if ($config.$key -ne (Join-Path $root $layout[$key])) {
            throw 'Recovery Kit uses the standard BB and BB-Photo layout. See its README for this computer.'
        }
    }
    $kit = Get-LocalPath $config.recoveryKit
    $output = $UsbRoot
    $fromVolume = $UsbRoot -eq [IO.Path]::GetPathRoot($UsbRoot)
    if ($fromVolume) {
        $output = Join-Path $UsbRoot ('AI-Studio-Recovery\USB-' + [guid]::NewGuid().ToString('N'))
    }
    & (Join-Path $kit 'Setup-Backup.ps1') -VerifyOnly
    & (Join-Path $kit 'Backup-BB.ps1') -SourceRoot $root -BBExecutable $config.bbExecutable -OutputRoot $output -WorkRoot $config.workRoot -OfflineLocalStorage
    if ($fromVolume) {
        $archives = @(Get-ChildItem -LiteralPath $output -Directory | ForEach-Object {
            $file = Join-Path $_.FullName 'BB-recovery.7z'
            if (Test-Path -LiteralPath $file -PathType Leaf) { $file }
        })
        if ($archives.Count -ne 1) { throw 'В новой папке USB не найден единственный готовый архив.' }
        Save-UsbReceipt $config.stateRoot $UsbRoot $archives[0]
    }
    return
}

if ($versions.duplicati -ne '2.4.1.2') { throw 'Install the supported Duplicati Stable 2.4.1.2.' }
if ($Action -eq 'Backup' -and (!$versions.bb -or !$versions.codex)) { throw 'BB and Codex are required. Run the component check.' }
if ($Action -eq 'Restore' -and !$Destination) { throw 'Specify a new destination directory.' }
if ($Action -eq 'Backup' -and $Repository) { throw 'Backups use the repository assigned to this computer.' }
$state = Get-LocalPath $config.stateRoot
$repoPath = Get-LocalPath $(if ($Repository) { $Repository } else { $config.repository })
if ($Action -eq 'Restore' -and !(Test-Path -LiteralPath $repoPath -PathType Container)) { throw 'Backup repository not found.' }
$repoUrl = ([uri]::new($repoPath.TrimEnd('\') + '\')).AbsoluteUri
[IO.Directory]::CreateDirectory($state) | Out-Null
$lock = [IO.File]::Open((Join-Path $state 'bridge.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
try {
    if ($Action -eq 'Backup') {
        Assert-BBStopped $config
        $password = Read-Host 'Пароль репозитория Duplicati' -AsSecureString
        try {
            Invoke-WithBBSnapshot $config $versions {
                param($snapshot)
                [IO.Directory]::CreateDirectory($repoPath) | Out-Null
                $dbOption = '--dbpath=' + (Join-Path $state 'duplicati-index.sqlite')
                Invoke-Duplicati @('backup',$repoUrl,$snapshot,$dbOption,'--encryption-module=aes') $password
                Invoke-Duplicati @('test',$repoUrl,'1',$dbOption,'--encryption-module=aes') $password
            }
            Write-Host 'Локальная копия Duplicati создана. Проверка репозитория завершилась успешно.'
        } finally { $password.Dispose() }
    } else {
        $target = Get-LocalPath $Destination
        if (Test-Path -LiteralPath $target) { throw 'Restore requires a new destination directory.' }
        if ((Test-PathInside $target $repoPath) -or (Test-PathInside $repoPath $target) -or
            (Test-PathInside $target $state)) { throw 'Restore destination overlaps repository or state.' }
        $parent = [IO.Path]::GetDirectoryName($target)
        $drive = New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($target))
        if ($drive.DriveType -ne 'Fixed' -or $drive.DriveFormat -ne 'NTFS') { throw 'Restore to fixed NTFS.' }
        $id = [guid]::NewGuid().ToString('N')
        $partial = Join-Path $parent "bb-restore-$id"
        $index = Join-Path $state "restore-$id.sqlite"
        $password = Read-Host 'Пароль репозитория Duplicati' -AsSecureString
        try {
            [IO.Directory]::CreateDirectory($parent) | Out-Null
            New-PrivateDirectory $partial
            Invoke-Duplicati @('restore',$repoUrl,'*',"--restore-path=$partial","--dbpath=$index",
                "--version=$Version",'--overwrite=false','--encryption-module=aes') $password
            $restoredVersions = Test-BBSnapshot $partial
            [IO.Directory]::Move($partial,$target)
            Write-Host "Проверенная копия восстановлена в $target. Версия BB в снимке: $($restoredVersions.bb)."
        } catch {
            if (Test-Path -LiteralPath $partial) { Write-Warning "Private incomplete restore: $partial" }
            throw
        } finally { $password.Dispose() }
    }
} finally { $lock.Dispose() }
