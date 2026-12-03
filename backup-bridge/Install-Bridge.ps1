[CmdletBinding()]
param(
    [string]$InstallRoot=(Join-Path $env:LOCALAPPDATA 'AI Studio Backup Bridge'),
    [string]$RepositoryBase,
    [string]$MainData,
    [string]$MainCodex,
    [string]$PhotoData,
    [string]$PhotoCodex,
    [string]$MainProjects,
    [string]$PhotoProjects,
    [string]$BBExecutable,
    [string]$CodexExecutable,
    [string]$Duplicati,
    [string]$RecoveryKit,
    [string]$WorkRoot,
    [int[]]$Ports=@(38886,38887,39886,39887),
    [switch]$InstallDuplicati,
    [string]$DuplicatiZip
)

. "$PSScriptRoot\Snapshot.Common.ps1"
$root = Get-LocalPath $InstallRoot
if (Test-PathInside $root (Split-Path -Parent $PSScriptRoot)) {
    throw 'Install outside the Git checkout.'
}
[IO.Directory]::CreateDirectory($root) | Out-Null
$state = Join-Path $root 'state'
if (!(Test-Path -LiteralPath $state)) { New-PrivateDirectory $state }
$settingsPath = Join-Path $root 'bridge.local.json'
$settings = if (Test-Path -LiteralPath $settingsPath) {
    Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
}
$options = [ordered]@{
    MainData='mainData'; MainCodex='mainCodex'; PhotoData='photoData'; PhotoCodex='photoCodex'
    MainProjects='mainProjects'; PhotoProjects='photoProjects'; BBExecutable='bbExecutable'
    CodexExecutable='codexExecutable'; Duplicati='duplicati'; RecoveryKit='recoveryKit'; WorkRoot='workRoot'; Ports='ports'
}
if ($settings -and $settings.format -ne 1) { throw 'Existing settings have an unsupported format.' }
if (!$settings) {
    if (!$RepositoryBase) { throw 'Set RepositoryBase to a local backup directory outside cloud sync.' }
    $repoBase = Get-LocalPath $RepositoryBase
    if (!$MainData) { $MainData = $env:BB_DATA_DIR }
    if (!$MainData) {
        foreach ($candidate in @((Join-Path $env:SystemDrive 'BB\data'), 'D:\BB\data', "$env:USERPROFILE\.bb")) {
            if (Test-Path -LiteralPath $candidate -PathType Container -ErrorAction SilentlyContinue) {
                $MainData = $candidate
                break
            }
        }
    }
    if (!$MainData) { throw 'BB data was not detected. Supply -MainData.' }
    $main = Split-Path -Parent $MainData
    $photo = Join-Path ([IO.Path]::GetPathRoot($MainData)) 'BB-Photo'
    if (!$MainCodex) { $MainCodex = $env:CODEX_HOME }
    $defaults = @{
        mainData=$MainData; mainCodex=(Join-Path $main 'codex'); mainProjects=(Join-Path $main 'projects')
        photoData=(Join-Path $photo 'data'); photoCodex=(Join-Path $photo 'codex'); photoProjects=(Join-Path $photo 'Photos')
        bbExecutable=(Join-Path $main 'app\bb.exe'); codexExecutable='codex'
        workRoot=(Join-Path $root 'work'); ports=$Ports; recoveryKit=''
        duplicati=(Join-Path $env:ProgramFiles 'Duplicati 2\Duplicati.CommandLine.exe')
    }
    if ($MainCodex) { $defaults.mainCodex = $MainCodex }
    if ($PhotoData) {
        $photo = Split-Path -Parent $PhotoData
        if (!$PhotoCodex) { $defaults.photoCodex = Join-Path $photo 'codex' }
        if (!$PhotoProjects) { $defaults.photoProjects = Join-Path $photo 'Photos' }
    }
    $machine = $env:COMPUTERNAME -replace '[^A-Za-z0-9_-]', '_'
    $profile = [guid]::NewGuid().ToString('N').Substring(0,12)
    $settings = [pscustomobject]$defaults
    $settings | Add-Member NoteProperty format 1
    $settings | Add-Member NoteProperty stateRoot $state
    $settings | Add-Member NoteProperty repository (Join-Path $repoBase "BB-$machine-$profile")
} elseif ($RepositoryBase) {
    Write-Host 'Existing machine repository preserved. Use another installation directory for a new backup profile.'
}
foreach ($option in $options.Keys) {
    if ($PSBoundParameters.ContainsKey($option)) { $settings.($options[$option]) = $PSBoundParameters[$option] }
}
if ($InstallDuplicati -or $DuplicatiZip) {
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'The pinned Duplicati package targets Windows x64.' }
    $version = '2.4.1.2'
    $tag = 'v2.4.1.2_stable_2026-11-30'
    $name = 'duplicati-2.4.1.2_stable_2026-11-30-win-x64-gui'
    $expectedHash = '4F0F9932BA6D2638C548B9DCB4AC7AB2FD14D244955391AEBF168F5F3F88E641'
    $toolsRoot = Join-Path $root 'tools'
    [IO.Directory]::CreateDirectory($toolsRoot) | Out-Null
    $target = Join-Path $toolsRoot $name
    $exe = Join-Path $target 'Duplicati.CommandLine.exe'
    if (!(Test-Path -LiteralPath $exe -PathType Leaf)) {
        if (!$DuplicatiZip) {
            $DuplicatiZip = Join-Path $toolsRoot ('duplicati-' + [guid]::NewGuid().ToString('N') + '.zip')
            Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/duplicati/duplicati/releases/download/$tag/$name.zip" -OutFile $DuplicatiZip
        }
        $zip = Get-LocalPath $DuplicatiZip
        if ((Get-Hash $zip) -ne $expectedHash) { throw 'Official Duplicati ZIP SHA-256 mismatch.' }
        $temp = Join-Path $toolsRoot ('unpack-' + [guid]::NewGuid().ToString('N'))
        Expand-Archive -LiteralPath $zip -DestinationPath $temp
        $unpacked = Join-Path $temp $name
        $binary = Join-Path $unpacked 'Duplicati.CommandLine.exe'
        if ((Get-Item -LiteralPath $binary).VersionInfo.FileVersion -ne $version) { throw 'Unexpected Duplicati version.' }
        [IO.Directory]::Move($unpacked, $target)
        [IO.Directory]::Delete($temp)
    }
    $settings.duplicati = $exe
}
foreach ($file in @('Bridge.ps1','BBSnapshot.ps1','Snapshot.Common.ps1','README.ru.md')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination (Join-Path $root $file) -Force
}
$tempConfig = Join-Path $root ('bridge-' + [guid]::NewGuid().ToString('N') + '.json')
$settings | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tempConfig -Encoding UTF8
& (Join-Path $root 'Bridge.ps1') -Action Check -ConfigPath $tempConfig
if (Test-Path -LiteralPath $settingsPath) { [IO.File]::Replace($tempConfig, $settingsPath, [NullString]::Value) }
else { [IO.File]::Move($tempConfig, $settingsPath) }

$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut((Join-Path $root 'AI Studio Backup Bridge.lnk'))
$shortcut.TargetPath = (Join-Path $PSHOME 'powershell.exe')
$shortcut.Arguments = '-NoProfile -File "' + (Join-Path $root 'Bridge.ps1') + '"'
$shortcut.WorkingDirectory = $root
$shortcut.Save()
if (!(Test-Path -LiteralPath $settings.duplicati -PathType Leaf)) {
    Write-Warning 'Duplicati not detected. Run this script again with -InstallDuplicati or -DuplicatiZip.'
}
if (!$settings.recoveryKit) { Write-Warning 'Supply -RecoveryKit for the USB menu action.' }
Write-Host "Bridge and Windows shortcut: $root"
