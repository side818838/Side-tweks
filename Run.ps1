# Venice Tweaks - lanzador remoto
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$repo = 'https://github.com/USUARIO/venice-tweaks/archive/refs/heads/main.zip'
$dest = Join-Path $env:ProgramData 'VeniceTweaks'
$raw  = 'https://raw.githubusercontent.com/USUARIO/venice-tweaks/main/run.ps1'

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
if (-not $admin) {
    Start-Process powershell -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-Command',"irm '$raw' | iex") -Verb RunAs
    return
}

Write-Host 'Descargando Venice Tweaks...' -ForegroundColor Magenta
New-Item -ItemType Directory -Path $dest -Force | Out-Null
$zip = Join-Path $env:TEMP 'venice.zip'
Invoke-WebRequest $repo -OutFile $zip -UseBasicParsing
$tmp = Join-Path $env:TEMP "vt_$(Get-Random)"
Expand-Archive $zip -DestinationPath $tmp -Force
$src = Get-ChildItem $tmp -Directory | Select-Object -First 1
Copy-Item "$($src.FullName)\*" $dest -Recurse -Force
Get-ChildItem $dest -Recurse -File | Unblock-File
Remove-Item $zip, $tmp -Recurse -Force -ErrorAction SilentlyContinue

& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dest 'Panel.ps1')
