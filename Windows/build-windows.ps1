$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
if (-not $IsWindows -and $env:OS -ne 'Windows_NT') { throw 'WinUI 3 build must run on Windows.' }
dotnet run --project tests/VirtualChat.Core.Smoke
if ($LASTEXITCODE -ne 0) { throw 'Portable tests failed.' }
dotnet publish src/VirtualChat.Windows/VirtualChat.Windows.csproj -c Release -r win-x64 --self-contained true -p:Platform=x64 -o artifacts/win-x64
if ($LASTEXITCODE -ne 0) { throw 'WinUI build failed.' }
