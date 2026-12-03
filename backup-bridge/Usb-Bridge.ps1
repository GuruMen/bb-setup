function Get-UsbVolumes {
    $usbLetters = @{}
    try {
        foreach ($disk in Get-Disk -ErrorAction Stop | Where-Object BusType -eq USB) {
            foreach ($partition in Get-Partition -DiskNumber $disk.Number -ErrorAction Stop) {
                if ($partition.DriveLetter) { $usbLetters[[string]$partition.DriveLetter] = $true }
            }
        }
    } catch {
        Write-Verbose 'Storage discovery unavailable. Using Windows removable-drive information.'
    }
    foreach ($drive in [IO.DriveInfo]::GetDrives()) {
        try {
            if (!$drive.IsReady -or ($drive.DriveType -ne 'Removable' -and !$usbLetters.ContainsKey($drive.Name[0].ToString()))) {
                continue
            }
            [pscustomobject]@{ Root=$drive.Name; Label=$drive.VolumeLabel; FileSystem=$drive.DriveFormat; FreeBytes=$drive.AvailableFreeSpace }
        } catch [IO.IOException] {
            Write-Verbose 'A removable volume was disconnected during discovery.'
        }
    }
}

function Select-UsbVolume {
    $volumes = @(Get-UsbVolumes | Sort-Object Root)
    if (!$volumes.Count) {
        Write-Host 'Подключённые USB-тома с буквами дисков не обнаружены.'
        return
    }
    for ($i=0; $i -lt $volumes.Count; $i++) {
        $volume = $volumes[$i]
        $label = if ($volume.Label) { $volume.Label } else { '(без имени)' }
        Write-Host ('{0}. {1}  {2}  {3}  свободно {4:N2} ГиБ' -f ($i+1),$volume.Root,$label,$volume.FileSystem,($volume.FreeBytes/1GB))
    }
    $number = 0
    $answer = Read-Host 'Введите номер диска или 0 для возврата'
    if (!([int]::TryParse($answer,[ref]$number)) -or $number -lt 1 -or $number -gt $volumes.Count) { return }
    $volume = $volumes[$number-1]
    $current = @(Get-UsbVolumes | Where-Object Root -eq $volume.Root)
    if ($current.Count -ne 1 -or $current[0].Label -ne $volume.Label -or $current[0].FileSystem -ne $volume.FileSystem) {
        throw 'Накопитель изменился. Выберите его ещё раз.'
    }
    return $current[0]
}

function Get-UsbArchivePath([string]$Volume, [string]$RelativePath) {
    if ($RelativePath -notmatch '^AI-Studio-Recovery\\USB-[0-9a-f]{32}\\BB-recovery-[0-9]{8}-[0-9]{6}-[0-9a-f]{8}\\BB-recovery\.7z$') {
        throw 'Некорректный путь в локальной записи об архиве.'
    }
    return (Get-LocalPath (Join-Path $Volume $RelativePath))
}

function Save-UsbReceipt([string]$StateRoot, [string]$Volume, [string]$Archive) {
    $relative = $Archive.Substring($Volume.TrimEnd('\').Length+1)
    if ((Get-UsbArchivePath $Volume $relative) -ne $Archive) { throw 'Путь архива не соответствует выбранному тому.' }
    $checksum = (Get-Content -LiteralPath (Get-LocalPath "$Archive.sha256") -Raw -Encoding ASCII).Trim()
    if ($checksum -notmatch '^([a-fA-F0-9]{64})  BB-recovery\.7z$') { throw 'Некорректная контрольная сумма Recovery Kit.' }
    $hash = $Matches[1]
    $receiptDir = Get-LocalPath (Join-Path $StateRoot 'usb-receipts')
    if (!(Test-Path -LiteralPath $receiptDir)) { New-PrivateDirectory $receiptDir }
    $receipt = Join-Path $receiptDir (([guid]::NewGuid().ToString('N'))+'.json')
    [pscustomobject]@{ version=1; path=$relative; bytes=(Get-Item -LiteralPath $Archive).Length; sha256=$hash
        createdUtc=[DateTime]::UtcNow.ToString('o') } | ConvertTo-Json |
        Set-Content -LiteralPath $receipt -Encoding UTF8
    Write-Host 'Контрольная сумма сохранена на этом компьютере. Извлеките USB, подключите снова и выберите пункт 5.'
}

function Confirm-UsbReceipt([string]$Volume, $Receipt) {
    if ($Receipt.version -ne 1 -or $Receipt.sha256 -notmatch '^[a-fA-F0-9]{64}$') {
        throw 'Некорректная локальная запись об архиве.'
    }
    $archive = Get-UsbArchivePath $Volume $Receipt.path
    $file = Get-Item -LiteralPath $archive
    if ($file.Length -ne $Receipt.bytes -or (Get-Hash $archive) -ne $Receipt.sha256) {
        throw 'Размер или SHA-256 архива на USB отличается от локальной записи.'
    }
    $sidecar = (Get-Content -LiteralPath (Get-LocalPath "$archive.sha256") -Raw -Encoding ASCII).Trim()
    if ($sidecar -ne "$($Receipt.sha256)  BB-recovery.7z") {
        throw 'Файл .sha256 на USB не совпадает с локальной записью.'
    }
    Write-Host "Архив и файл SHA-256 на USB проверены: $archive"
}

function Select-UsbReceipt([string]$StateRoot, [string]$Volume) {
    $directory = Get-LocalPath (Join-Path $StateRoot 'usb-receipts')
    $receipts = @(
        if (Test-Path -LiteralPath $directory -PathType Container) {
            foreach ($entry in Get-ChildItem -LiteralPath $directory -File -Filter '*.json' | Sort-Object LastWriteTimeUtc -Descending) {
                $receipt = Get-Content -LiteralPath (Get-LocalPath $entry.FullName) -Raw -Encoding UTF8 | ConvertFrom-Json
                if (Test-Path -LiteralPath (Get-UsbArchivePath $Volume $receipt.path) -PathType Leaf) { $receipt }
            }
        }
    )
    if (!$receipts.Count) { throw 'На этом диске не найден архив, записанный через меню этого компьютера.' }
    for ($i=0; $i -lt $receipts.Count; $i++) {
        Write-Host ('{0}. {1}  {2}' -f ($i+1),$receipts[$i].createdUtc,(Split-Path -Leaf (Split-Path -Parent $receipts[$i].path)))
    }
    $choice = 0
    if ([int]::TryParse((Read-Host 'Введите номер архива или 0 для возврата'),[ref]$choice) -and $choice -ge 1 -and $choice -le $receipts.Count) {
        return $receipts[$choice-1]
    }
}
