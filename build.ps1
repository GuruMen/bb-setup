$ErrorActionPreference = 'Stop'
$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) {
    throw 'The .NET Framework x64 C# compiler was not found.'
}
$output = Join-Path $PSScriptRoot 'dist'
[void][IO.Directory]::CreateDirectory($output)
$exe = Join-Path $output 'BB-Setup.exe'
& $compiler /nologo /warnaserror+ /codepage:65001 /platform:x64 /optimize+ /target:exe "/out:$exe" (Join-Path $PSScriptRoot 'BB-Setup.cs')
if ($LASTEXITCODE -ne 0) {
    throw "Compilation failed with exit code $LASTEXITCODE."
}
$digest = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
[IO.File]::WriteAllText("$exe.sha256", "$digest  BB-Setup.exe`n")
Get-Item -LiteralPath $exe, "$exe.sha256"
