# Run after flutter build windows --release on the Windows CI runner.
$ErrorActionPreference = 'Stop'
Set-Location (Resolve-Path (Join-Path $PSScriptRoot '..\..'))

$version = Select-String -Path pubspec.yaml -Pattern '^version:\s+(\d+\.\d+\.\d+)\+(\d+)\s*$'
if (-not $version) { throw 'Missing version and build number in pubspec.yaml' }
$name = $version.Matches[0].Groups[1].Value
$code = $version.Matches[0].Groups[2].Value

$native = 'build\windows\x64\runner\Release\folio_cache.dll'
if (!(Test-Path -LiteralPath $native -PathType Leaf)) { throw 'Missing cache accelerator' }
if ((Get-FileHash $native).Hash -ne (Get-FileHash 'build\folio_native\windows\folio_cache.dll').Hash) {
    throw 'Stale cache accelerator in the Windows bundle'
}
.\tool\package_windows.ps1 -SkipBuild

$iscc = Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'
if (-not (Test-Path -LiteralPath $iscc)) {
    $iscc = (Get-Command ISCC.exe -ErrorAction SilentlyContinue).Source
}
if (-not $iscc -and $env:GITHUB_ACTIONS -eq 'true') {
    choco install innosetup --yes --no-progress
    if ($LASTEXITCODE) { throw 'Inno Setup installation failed' }
    $iscc = Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'
}
if (-not $iscc) { throw 'Inno Setup 6.3 or later is required' }
& $iscc "/DAppVersion=$name" "/DAppBuild=$code" .\tool\windows_installer.iss
if ($LASTEXITCODE) { throw 'Installer build failed' }

$app = 'build\windows\x64\runner\Release\FolioFerry.exe'
$setup = "dist\folioferry-v$name-windows-x64-setup.exe"
foreach ($path in @($app, $setup)) {
    $info = (Get-Item -LiteralPath $path).VersionInfo
    $actual = "$($info.FileMajorPart).$($info.FileMinorPart).$($info.FileBuildPart).$($info.FilePrivatePart)"
    if ($actual -ne "$name.$code") { throw "Unexpected version $actual in $path" }
}
