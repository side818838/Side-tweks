# ============================================================
#  VENICE TWEAK PANEL - ENGINE
#  Motor transaccional: cada cambio guarda su estado previo.
# ============================================================
$script:Root      = $PSScriptRoot
$script:DataDir   = Join-Path $env:ProgramData 'VeniceTweaks'
if (-not (Test-Path $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }
$script:BackupDir = Join-Path $script:DataDir 'backups'
$script:LogFile   = Join-Path $script:DataDir 'log.txt'
$script:Tweaks    = [ordered]@{}
$script:UndoOps   = $null
$script:RebootQueue = New-Object System.Collections.ArrayList

if (-not (Test-Path $BackupDir)) { New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null }

function Write-Log {
    param([string]$Msg, [string]$Level = 'INFO')
    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Msg
    Add-Content -LiteralPath $script:LogFile -Value $line -ErrorAction SilentlyContinue
}

function Add-Tweak {
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Cat,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Desc,
        [Parameter(Mandatory)][ValidateSet('Bajo','Medio','Alto','Extremo')][string]$Risk,
        [Parameter(Mandatory)][scriptblock]$Apply,
        [scriptblock]$Revert,
        [scriptblock]$Test,
        [switch]$NeedsReboot
    )
    if ($script:Tweaks.Contains($Id)) {
        Write-Log "Tweak duplicado ignorado: $Id" 'WARN'
        return
    }
    $script:Tweaks[$Id] = [pscustomobject]@{
        Id = $Id; Cat = $Cat; Name = $Name; Desc = $Desc; Risk = $Risk
        Apply = $Apply; Revert = $Revert; Test = $Test
        NeedsReboot = [bool]$NeedsReboot
        Weight = switch ($Risk) { 'Bajo' {1} 'Medio' {2} 'Alto' {3} 'Extremo' {4} }
    }
}

function Start-Recording { $script:UndoOps = New-Object System.Collections.ArrayList }
function Stop-Recording([string]$Id) {
    $path = Join-Path $script:BackupDir "$Id.json"
    @{ id = $Id; date = (Get-Date).ToString('o'); ops = @($script:UndoOps) } |
        ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path -Encoding UTF8
    $script:UndoOps = $null
}
function Get-Backup([string]$Id) {
    $p = Join-Path $script:BackupDir "$Id.json"
    if (Test-Path $p) { try { Get-Content -LiteralPath $p -Raw | ConvertFrom-Json } catch { $null } } else { $null }
}

function Reg {
    param([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord')
    if (-not (Test-Path $Path)) {
        New-Item -Path $Path -Force | Out-Null
        [void]$script:UndoOps.Add(@{ k = 'key'; path = $Path })
    }
    $key = Get-Item -LiteralPath $Path
    $existing = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    if ($null -ne $existing) {
        [void]$script:UndoOps.Add(@{ k = 'val'; path = $Path; name = $Name; existed = $true
            kind = $key.GetValueKind($Name).ToString(); value = (ConvertTo-SafeValue $existing) })
    } else {
        [void]$script:UndoOps.Add(@{ k = 'val'; path = $Path; name = $Name; existed = $false })
    }
    switch ($Type) {
        'DWord'  { Set-ItemProperty -LiteralPath $Path -Name $Name -Value ([int]$Value) -Type DWord }
        'QWord'  { Set-ItemProperty -LiteralPath $Path -Name $Name -Value ([int64]$Value) -Type QWord }
        'String' { Set-ItemProperty -LiteralPath $Path -Name $Name -Value ([string]$Value) -Type String }
        'Expand' { Set-ItemProperty -LiteralPath $Path -Name $Name -Value ([string]$Value) -Type ExpandString }
        'Binary' { Set-ItemProperty -LiteralPath $Path -Name $Name -Value ([byte[]]$Value) -Type Binary }
    }
}
function ConvertTo-SafeValue($v) {
    if ($v -is [byte[]]) { return @{ b64 = [Convert]::ToBase64String($v) } }
    return $v
}
function RegGet {
    param([string]$Path, [string]$Name)
    try {
        $k = Get-Item -LiteralPath $Path -ErrorAction Stop
        $k.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    } catch { $null }
}
function Svc {
    param([string]$Name, [string]$Mode = 'Disabled')
    $s = Get-CimInstance Win32_Service -Filter "Name='$Name'" -ErrorAction SilentlyContinue
    if (-not $s) { throw "Servicio no existe: $Name" }
    [void]$script:UndoOps.Add(@{ k = 'svc'; name = $Name; mode = $s.StartMode; running = ($s.State -eq 'Running') })
    if ($s.State -eq 'Running') { Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue }
    Set-Service -Name $Name -StartupType $Mode -ErrorAction SilentlyContinue
}
function Task {
    param([string]$Path, [string]$Mode = 'Disable')
    $out = & schtasks.exe /Query /TN $Path /FO LIST 2>$null
    $state = (($out | Select-String 'Estado|Status') -split ':')[-1].Trim()
    [void]$script:UndoOps.Add(@{ k = 'task'; path = $Path; state = $state })
    & schtasks.exe /Change /TN $Path /$(if ($Mode -eq 'Disable') { 'DISABLE' } else { 'ENABLE' }) 2>$null | Out-Null
}
function Appx {
    param([string]$Pattern)
    $pkgs = Get-AppxPackage -AllUsers -Name $Pattern -ErrorAction SilentlyContinue
    foreach ($p in $pkgs) {
        [void]$script:UndoOps.Add(@{ k = 'appx'; full = $p.PackageFullName })
        Remove-AppxPackage -Package $p.PackageFullName -AllUsers -ErrorAction SilentlyContinue
    }
    Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like $Pattern } |
        ForEach-Object { Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction SilentlyContinue | Out-Null }
}
function RegBool { param([string]$Path, [string]$Name) (RegGet $Path $Name) -eq 0 }

function Test-Tweak($t) {
    if (-not $t.Test) { return (Test-Path (Join-Path $script:BackupDir "$($t.Id).json")) }
    try { return [bool](& $t.Test) } catch { return $false }
}

function Apply-Tweak($t) {
    if (Test-Tweak $t) { return @{ ok = $true; msg = 'Ya estaba aplicado' } }
    Start-Recording
    try {
        & $t.Apply | Out-Null
        Stop-Recording $t.Id
        Write-Log "APLICADO $($t.Id) - $($t.Name)"
        if ($t.NeedsReboot -and -not $script:RebootQueue.Contains($t.Id)) { [void]$script:RebootQueue.Add($t.Id) }
        return @{ ok = $true; msg = 'Aplicado' }
    } catch {
        Write-Log "ERROR aplicando $($t.Id): $_" 'ERROR'
        return @{ ok = $false; msg = "$_" }
    }
}

function Revert-Tweak($t) {
    $b = Get-Backup $t.Id
    try {
        if ($b -and $b.ops) {
            $ops = @($b.ops)
            [array]::Reverse($ops)
            foreach ($op in $ops) {
                switch ($op.k) {
                    'val' {
                        if ($op.existed) {
                            $val = if ($op.value -is [pscustomobject] -and $op.value.b64) { [Convert]::FromBase64String($op.value.b64) } else { $op.value }
                            Set-ItemProperty -LiteralPath $op.path -Name $op.name -Value $val -Type $op.kind -ErrorAction SilentlyContinue
                        } else {
                            Remove-ItemProperty -LiteralPath $op.path -Name $op.name -ErrorAction SilentlyContinue
                        }
                    }
                    'key'  { if ((Get-Item -LiteralPath $op.path -ErrorAction SilentlyContinue).Property.Count -eq 0) {
                                 Remove-Item -LiteralPath $op.path -Recurse -Force -ErrorAction SilentlyContinue } }
                    'svc'  { if ($op.running) { Start-Service -Name $op.name -ErrorAction SilentlyContinue }
                             Set-Service -Name $op.name -StartupType $op.mode -ErrorAction SilentlyContinue }
                    'task' { $m = if ($op.state -match 'Deshabilitad|Disabled') { 'DISABLE' } else { 'ENABLE' }
                             & schtasks.exe /Change /TN $op.path /$m 2>$null | Out-Null }
                    'appx' { Add-AppxPackage -Register (Get-ChildItem "$env:ProgramFiles\WindowsApps\$($op.full)\AppxManifest.xml" -ErrorAction SilentlyContinue).FullName -ErrorAction SilentlyContinue }
                }
            }
        } elseif ($t.Revert) {
            Start-Recording; & $t.Revert | Out-Null; $script:UndoOps = $null
        } else {
            return @{ ok = $false; msg = 'Sin backup ni reverso definido' }
        }
        Remove-Item (Join-Path $script:BackupDir "$($t.Id).json") -Force -ErrorAction SilentlyContinue
        [void]$script:RebootQueue.Remove($t.Id)
        Write-Log "REVERTIDO $($t.Id) - $($t.Name)"
        return @{ ok = $true; msg = 'Revertido' }
    } catch {
        Write-Log "ERROR revirtiendo $($t.Id): $_" 'ERROR'
        return @{ ok = $false; msg = "$_" }
    }
}

function Get-Score {
    $tot = 0; $got = 0
    foreach ($t in $script:Tweaks.Values) {
        $tot += $t.Weight
        if (Test-Tweak $t) { $got += $t.Weight }
    }
    if ($tot -eq 0) { return 0 }
    [math]::Round(($got / $tot) * 100, 1)
}

function New-RestorePoint {
    try {
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
        Checkpoint-Computer -Description 'Venice Panel - pre tweaks' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        Write-Log 'Punto de restauracion creado'
        return $true
    } catch { Write-Log "Restore point fallo: $_" 'WARN'; return $false }
}

function Get-SysInfo {
    $os  = Get-CimInstance Win32_OperatingSystem
    $cs  = Get-CimInstance Win32_ComputerSystem
    $cpu = Get-CimInstance Win32_Processor
    $gpu = Get-CimInstance Win32_VideoController | Select-Object -First 1
    $disk = Get-CimInstance Win32_DiskDrive | Select-Object -First 1
    $ramStick = Get-CimInstance Win32_PhysicalMemory | Select-Object -First 1
    [pscustomobject]@{
        OS        = "$($os.Caption) build $($os.BuildNumber).$($os.Version)"
        Uptime    = ((Get-Date) - $os.LastBootUpTime).ToString('dd\d\ hh\h\ mm\m')
        CPU       = "$($cpu.Name) @ $($cpu.MaxClockSpeed) MHz | $($cpu.NumberOfCores)C/$($cpu.NumberOfLogicalProcessors)T"
        GPU       = "$($gpu.Name) | $([math]::Round($gpu.AdapterRAM/1MB)) MB | driver $($gpu.DriverVersion)"
        RAM       = "$([math]::Round($cs.TotalPhysicalMemory/1GB,1)) GB @ $($ramStick.Speed) MHz | libre $([math]::Round($os.FreePhysicalMemory/1MB,1)) GB"
        Disk      = "$($disk.Model) | $([math]::Round($disk.Size/1GB)) GB"
        Board     = "$($cs.Manufacturer) $($cs.Model)"
        Net       = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' } | Select-Object -First 1).IPAddress
    }
}
