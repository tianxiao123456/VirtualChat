param([switch]$Package,[switch]$Smoke,[string]$Iscc,[string]$SigningThumbprint,[string]$TimestampUrl)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
if ($env:OS -ne 'Windows_NT') { throw 'Use Windows x64.' }
$stem = 'VirtualChat-2.6.13-preview.3-win-x64'
$out = Join-Path $PSScriptRoot 'artifacts'
$publish = Join-Path $out 'win-x64'
function Set-VirtualChatSignature([string]$file) {
    if (!$SigningThumbprint) { return }
    if ($SigningThumbprint -notmatch '^[a-fA-F0-9]{40}$') { throw 'Specify the certificate thumbprint from the current user certificate store.' }
    $options = @('sign','/sha1',$SigningThumbprint,'/fd','SHA256')
    if ($TimestampUrl) {
        if (([uri]$TimestampUrl).Scheme -ne 'https') { throw 'HTTPS timestamp URL required' }
        $options += @('/tr',$TimestampUrl,'/td','SHA256')
    }
    & signtool.exe @options $file
    if ($LASTEXITCODE -ne 0 -or (Get-AuthenticodeSignature $file).Status -ne 'Valid') { throw "Invalid signature: $file" }
}
function Test-VirtualChat([string]$dir) {
    $p = Start-Process (Join-Path $dir 'VirtualChat.Windows.exe') -ArgumentList '--smoke' -PassThru
    if (!$p.WaitForExit(60000)) { $p.Kill(); throw 'Window smoke timed out' }
    $log = Join-Path $env:TEMP "VirtualChat-$($p.Id).log"
    if (Test-Path $log) { Get-Content $log }
    if ($p.ExitCode -ne 0 -or !(Test-Path $log) -or !(Select-String -Path $log -Pattern '^SMOKE OK$' -Quiet)) {
        throw "Smoke failed: $($p.ExitCode)"
    }
}
dotnet run --project tests/VirtualChat.Core.Smoke -c Release
if ($LASTEXITCODE -ne 0) { throw 'Core tests failed' }
if (Test-Path $publish) { Move-Item $publish (Join-Path $out ('previous-' + [guid]::NewGuid())) }
New-Item -ItemType Directory -Path $out -Force | Out-Null
$icon = Join-Path $out 'VirtualChat.ico'
[IO.File]::WriteAllBytes($icon,[Convert]::FromBase64String([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'app.ico.b64'))))
& (Join-Path $PSScriptRoot "native/build.ps1") -Out $out
dotnet publish src/VirtualChat.Windows/VirtualChat.Windows.csproj -c Release -r win-x64 --self-contained true -p:Platform=x64 "-p:ApplicationIcon=$icon" -o $publish
if ($LASTEXITCODE -ne 0 -or !(Test-Path "$publish/voice_worker.py")) { throw 'WinUI build failed' }
Copy-Item (Join-Path $out "vc_input_dsp.dll") $publish
Copy-Item (Join-Path $PSScriptRoot "native/RNNoise-*.txt") $publish
Set-VirtualChatSignature (Join-Path $publish 'VirtualChat.Windows.exe')
Set-VirtualChatSignature (Join-Path $publish 'vc_input_dsp.dll')
if ($Smoke) { Test-VirtualChat $publish }
if (!$Package) { return }
if (!$Iscc) {
    $Iscc = @("$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe", "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe") |
        Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (!$Iscc) { throw 'Install Inno Setup 6 or pass -Iscc with its full path.' }
$zip = Join-Path $out "$stem-portable.zip"
$setup = Join-Path $out "$stem-Setup.exe"
Add-Type -AssemblyName System.IO.Compression.FileSystem
if (Test-Path $zip) { Move-Item $zip "$zip.$([guid]::NewGuid()).bak" }
[IO.Compression.ZipFile]::CreateFromDirectory($publish,$zip)
& $Iscc /Qp (Join-Path $PSScriptRoot 'setup.iss')
if ($LASTEXITCODE -ne 0) { throw 'Installer compilation failed' }
Set-VirtualChatSignature $setup
if ($Smoke) {
    $trial = Join-Path $env:TEMP ("vc-trial-" + [guid]::NewGuid())
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,$trial)
    Test-VirtualChat $trial
}
Get-FileHash -Algorithm SHA256 -Path $zip,$setup | ForEach-Object {
    "$($_.Hash.ToLowerInvariant())  $([IO.Path]::GetFileName($_.Path))"
} | Set-Content -Encoding ascii (Join-Path $out 'SHA256SUMS.txt')
Get-Content (Join-Path $out 'SHA256SUMS.txt')
