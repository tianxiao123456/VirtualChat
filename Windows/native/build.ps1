param([string]$Out)
$ErrorActionPreference='Stop'
$archive=Join-Path $Out 'rnnoise-0.1.tar.gz'
[IO.File]::WriteAllBytes($archive,[Convert]::FromBase64String([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'rnnoise-0.1.tar.gz.b64'))))
if((Get-FileHash $archive).Hash -ne '488f6d6eb5f021f18e14fd194150b264bd1798b24f3ac8d54a778ab95aebff61'){throw 'Invalid RNNoise archive'}
tar.exe -xzf $archive -C $Out
if($LASTEXITCODE){throw 'RNNoise extraction failed'}
$rn=Join-Path $Out 'rnnoise-0.1'
$sources=@((Join-Path $PSScriptRoot 'call_input_dsp.c'))+@('denoise','rnn','rnn_data','pitch','kiss_fft','celt_lpc'|ForEach-Object{Join-Path $rn "src/$_.c"})
$dll=Join-Path $Out 'vc_input_dsp.dll'
$flags=@('-O2','-shared','-I',"$rn/include",'-I',"$rn/src",'-o',$dll)
if($env:ZIG_EXE){ & $env:ZIG_EXE cc -target x86_64-windows-gnu @flags @sources }
elseif(Get-Command zig -ErrorAction SilentlyContinue){ zig cc -target x86_64-windows-gnu @flags @sources }
elseif(Get-Command gcc -ErrorAction SilentlyContinue){ gcc -static-libgcc @flags @sources }
else{throw 'Set ZIG_EXE to zig.exe, or install x64 MinGW gcc.'}
if($LASTEXITCODE -or !(Test-Path $dll)){throw 'RNNoise compile failed'}
