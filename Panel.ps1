# ============================================================
#  VENICE TWEAK PANEL - LAUNCHER
# ============================================================
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml
$Root = $PSScriptRoot

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators') -and $PSCommandPath) {
    Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs
    exit
}

. (Join-Path $Root 'engine.ps1')
Get-ChildItem (Join-Path $Root 'tweaks') -Filter '*.ps1' | Sort-Object Name | ForEach-Object { . $_.FullName }

$xaml = Get-Content (Join-Path $Root 'ui.xaml') -Raw
$win  = [Windows.Markup.XamlReader]::Parse($xaml)

$ui = @{}
'CatList','TweakList','SearchBox','RiskFilter','ScoreBar','ScoreTrack','ScoreTxt','ScoreLabel',
'InfoOS','InfoCPU','InfoGPU','InfoRAM','InfoDisk','InfoBoard','InfoNet','InfoUp',
'BtnRestoreAll','BtnSafeCat','BtnQuickCPU','BtnGeek','RebootBadge','StatusBar' | ForEach-Object {
    $ui[$_] = $win.FindName($_)
}

$bg = Join-Path $Root 'IMG_0767.png'
if (Test-Path $bg) {
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit(); $img.UriSource = [Uri]$bg; $img.CacheOption = 'OnLoad'; $img.EndInit()
    $img.Freeze()
    $win.Background = New-Object Windows.Media.ImageBrush($img)
}

$items = New-Object System.Collections.ObjectModel.ObservableCollection[object]
$ui.TweakList.ItemsSource = $items
$riskColors = @{ Bajo = '#3BE38A'; Medio = '#FFC24B'; Alto = '#FF7A45'; Extremo = '#FF4D6D' }
$script:RebootFlag = $false

function New-Row($t) {
    $applied = Test-Tweak $t
    [pscustomobject]@{
        Ref = $t; Name = $t.Name; Desc = $t.Desc; Risk = $t.Risk
        RiskColor = $riskColors[$t.Risk]
        StateColor = if ($applied) { '#3BE38A' } else { '#5A5470' }
        BtnText = if ($applied) { 'Revertir' } else { 'Aplicar' }
        BtnColor = if ($applied) { '#2A2140' } else { '#7C3AED' }
        Reboot = if ($t.NeedsReboot) { 'REINICIO' } else { '' }
        RebootVis = if ($t.NeedsReboot) { 'Visible' } else { 'Collapsed' }
    }
}

function Refresh-List {
    $items.Clear()
    $cat  = if ($ui.CatList.SelectedItem) { $ui.CatList.SelectedItem } else { 'Todas' }
    $q    = $ui.SearchBox.Text.Trim().ToLower()
    $risk = ($ui.RiskFilter.SelectedItem).Content
    foreach ($t in $script:Tweaks.Values) {
        if ($cat -ne 'Todas' -and $t.Cat -ne $cat) { continue }
        if ($risk -ne 'Todos los riesgos' -and $t.Risk -ne $risk) { continue }
        if ($q -and -not ("$($t.Name) $($t.Desc) $($t.Id)".ToLower().Contains($q))) { continue }
        $items.Add((New-Row $t))
    }
    Update-Score
}

function Update-Score {
    $s = Get-Score
    $w = $ui.ScoreTrack.ActualWidth
    if ($w -le 0) { $w = 700 }
    $ui.ScoreBar.Width = [math]::Max(0, ($s / 100) * $w)
    $ui.ScoreTxt.Text = "$s %"
    $ui.ScoreBar.Background = if ($s -ge 66) { '#3BE38A' } elseif ($s -ge 33) { '#FFC24B' } else { '#FF7A45' }
    $ui.ScoreLabel.Text = if ($s -ge 80) { 'OPTIMIZACION ALTA' } elseif ($s -ge 45) { 'OPTIMIZACION MEDIA' } else { 'SIN OPTIMIZAR' }
}

$ui.TweakList.AddHandler([Windows.Controls.Button]::ClickEvent, [Windows.RoutedEventHandler]{
    param($s, $e)
    $row = $s.Tag; if (-not $row) { return }
    $t = $row.Ref
    if ($row.BtnText -eq 'Aplicar') {
        if ($t.Risk -in 'Alto','Extremo') {
            $r = [Windows.MessageBox]::Show("RIESGO $($t.Risk)`n`n$($t.Name)`n`n$($t.Desc)`n`nAplicar?", 'Confirmar', 'YesNo', 'Warning')
            if ($r -ne 'Yes') { return }
        }
        $res = Apply-Tweak $t
        $ui.StatusBar.Text = if ($res.ok) { "OK: $($t.Name)" } else { "Error: $($res.msg)" }
    } else {
        $res = Revert-Tweak $t
        $ui.StatusBar.Text = if ($res.ok) { "Revertido: $($t.Name)" } else { "Error: $($res.msg)" }
    }
    $row.StateColor = if ($row.BtnText -eq 'Aplicar') { '#3BE38A' } else { '#5A5470' }
    $row.BtnText   = if ($row.BtnText -eq 'Aplicar') { 'Revertir' } else { 'Aplicar' }
    $row.BtnColor  = if ($row.BtnText -eq 'Revertir') { '#2A2140' } else { '#7C3AED' }
    if ($script:RebootQueue.Count -gt 0) { $ui.RebootBadge.Visibility = 'Visible'; $ui.RebootBadge.Text = "REINICIO PENDIENTE ($($script:RebootQueue.Count))" }
    Update-Score
})

$ui.CatList.Add_SelectionChanged({ Refresh-List })
$ui.SearchBox.Add_TextChanged({ Refresh-List })
$ui.RiskFilter.Add_SelectionChanged({ Refresh-List })

$ui.BtnSafeCat.Add_Click({
    $cat = $ui.CatList.SelectedItem
    foreach ($t in @($script:Tweaks.Values)) {
        if ($cat -and $t.Cat -ne $cat) { continue }
        if ($t.Risk -in 'Bajo','Medio') { Apply-Tweak $t | Out-Null }
    }
    Refresh-List
})

$ui.BtnRestoreAll.Add_Click({
    if ([Windows.MessageBox]::Show('Revertir TODOS los tweaks aplicados?', 'Restaurar', 'YesNo', 'Question') -ne 'Yes') { return }
    foreach ($t in @($script:Tweaks.Values)) { if (Test-Tweak $t) { Revert-Tweak $t | Out-Null } }
    Refresh-List
})

$ui.BtnQuickCPU.Add_Click({ Start-Process 'https://coderbag.com/product/quickcpu' })
$ui.BtnGeek.Add_Click({ Start-Process 'https://geekuninstaller.com/download' })

$ui.StatusBar.Text = 'Creando punto de restauracion...'
New-RestorePoint | Out-Null
$ui.StatusBar.Text = 'Listo.'

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(2)
$timer.Add_Tick({
    $i = Get-SysInfo
    $ui.InfoOS.Text = $i.OS; $ui.InfoUp.Text = "uptime $($i.Uptime)"
    $ui.InfoCPU.Text = $i.CPU; $ui.InfoGPU.Text = $i.GPU
    $ui.InfoRAM.Text = $i.RAM; $ui.InfoDisk.Text = $i.Disk
    $ui.InfoBoard.Text = $i.Board; $ui.InfoNet.Text = "IP $($i.Net)"
})
$timer.Start()

$cats = $script:Tweaks.Values | Select-Object -ExpandProperty Cat -Unique | Sort-Object
$ui.CatList.ItemsSource = @('Todas') + $cats
$ui.CatList.SelectedIndex = 0
$ui.RiskFilter.SelectedIndex = 0
Refresh-List
[void]$win.ShowDialog()
