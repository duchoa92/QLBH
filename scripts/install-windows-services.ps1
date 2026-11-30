<#
.SYNOPSIS
    Cai MOT LAN toan bo tac vu nen cua QLBH tren Windows (can quyen Administrator; thuong chay qua cai-tro-giup-windows.bat):
      1. Tro giup cho trang Cai dat (doi IP, khoi dong lai, tat may)
      2. Lich chay nen schedule:run moi phut (sao luu tu dong, nhac viec, don dep, canh chung camera)
      3. Laragon tu mo khi dang nhap Windows
      4. Nen tang camera (nhan dien khuon mat + dem luot khach) o che do cho
    Tac vu nao co hoat dong hay khong van do Cai dat tren web quyet dinh: sao luu chi chay khi bat "Tu dong sao luu";
    camera chi chay khi bat "Nhan dien khuon mat" + "Camera cua chay nen" va co camera, tat thi tu dung.
#>
param(
    [string] $LaragonRoot = 'C:\laragon',
    [switch] $SkipCamera
)
$ErrorActionPreference = 'Stop'
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
# Cua so cmd mac dinh khong hien duoc tieng Viet co dau (thanh dau ?): in ra khong dau cho de doc.
function Strip([string]$t) {
    $n = $t.Normalize([Text.NormalizationForm]::FormD)
    $sb = New-Object Text.StringBuilder
    foreach ($c in $n.ToCharArray()) { if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne 'NonSpacingMark') { [void]$sb.Append($c) } }
    return $sb.ToString().Replace([string][char]0x0111, 'd').Replace([string][char]0x0110, 'D')
}
function Run([scriptblock]$block) {
    & $block *>&1 | ForEach-Object { Write-Host ('    ' + (Strip ([string]$_))) }
}
function Step($t) { Write-Host "`n==> $t" -ForegroundColor Cyan }
function Ok($t) { Write-Host "    OK  $t" -ForegroundColor Green }
function Warn($t) { Write-Host "    !   $t" -ForegroundColor Yellow }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw 'Hay chay bang quyen Administrator (bam dup cai-tro-giup-windows.bat).' }

$php = $null
$cmd = Get-Command php -ErrorAction SilentlyContinue
if ($cmd) { $php = $cmd.Source }
else {
    $found = Get-ChildItem (Join-Path $LaragonRoot 'bin\php') -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending |
        ForEach-Object { Join-Path $_.FullName 'php.exe' } | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($found) { $php = $found }
}

Step '1/4 Tro giup cho trang Cai dat (doi IP, khoi dong lai, tat may)'
try { Run { & (Join-Path $PSScriptRoot 'install-windows-helper.ps1') -LaragonRoot $LaragonRoot } } catch { Warn (Strip $_.Exception.Message) }

Step '2/4 Lich chay nen (sao luu tu dong, nhac viec, canh chung camera)'
try {
    if ($php) { Run { & (Join-Path $PSScriptRoot 'install-windows-scheduler.ps1') -PhpPath $php } }
    else { Warn 'Khong tim thay php.exe, bo qua lich chay nen.' }
} catch { Warn (Strip $_.Exception.Message) }

Step '3/4 Tu mo Laragon khi dang nhap Windows'
try {
    $laragonExe = Join-Path $LaragonRoot 'laragon.exe'
    if (Test-Path $laragonExe) {
        $action = New-ScheduledTaskAction -Execute $laragonExe -WorkingDirectory $LaragonRoot
        $trigger = New-ScheduledTaskTrigger -AtLogOn
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
        Register-ScheduledTask -TaskName 'QLBH Laragon Autostart' -Action $action -Trigger $trigger -Settings $settings -RunLevel Highest -Force | Out-Null
        Ok 'Laragon se tu mo khi dang nhap Windows.'
        Warn "Trong Laragon > Menu > Preferences > General, tick 'Start All automatically' de Apache + MySQL tu chay theo."
    } else { Warn "Khong thay $laragonExe, bo qua." }
} catch { Warn (Strip $_.Exception.Message) }

Step '4/4 Nen tang camera (nhan dien khuon mat + dem luot khach)'
if ($SkipCamera) { Warn 'Bo qua theo yeu cau.' }
else {
    $installer = Join-Path $projectRoot 'deploy\camera-platform\install-windows.ps1'
    $venvPython = Join-Path $projectRoot 'camera-intelligence\.venv\Scripts\python.exe'
    $mediaMtx = Join-Path $projectRoot 'deploy\camera-platform\runtime\mediamtx.exe'
    if ((Test-Path $venvPython) -and (Test-Path $mediaMtx)) {
        Ok 'Nen tang camera da cai san. Tu chay/dung theo Cai dat tren web.'
    } elseif (Test-Path $installer) {
        try {
            Run { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer -Standby }
            if ($LASTEXITCODE -ne 0) { throw "Ma thoat $LASTEXITCODE" }
            Ok 'Da cai nen tang camera o che do cho: chi chay khi bat nhan dien + camera cua trong Cai dat.'
        } catch { Warn "Chua cai xong nen tang camera: $($_.Exception.Message). Chay lai file .bat de thu lai (can Internet va Python 64-bit 3.10-3.14)." }
    } else { Warn 'Khong thay deploy\camera-platform\install-windows.ps1.' }
}

Step 'Bat Laragon (Apache + MySQL) neu chua chay'
function Test-Web { return [bool](Get-NetTCPConnection -LocalPort 80 -State Listen -ErrorAction SilentlyContinue) }
if (Test-Web) { Ok 'Apache dang chay.' }
else {
    $laragonExe = Join-Path $LaragonRoot 'laragon.exe'
    $running = [bool](Get-Process -Name laragon -ErrorAction SilentlyContinue)
    if (-not (Test-Path $laragonExe)) { Warn "Khong thay ${laragonExe}: hay cai Laragon hoac bam Start Apache o noi khac." }
    else {
        if (-not $running) {
            # Neu Laragon co tuy chon "Start All automatically" dang tat thi bat len (chi sua khoa da co san, luu ban sao truoc).
            $ini = Join-Path $LaragonRoot 'usr\laragon.ini'
            try {
                if (Test-Path $ini) {
                    $text = [IO.File]::ReadAllText($ini)
                    if ($text -match '(?mi)^\s*AutoStart\s*=\s*0\s*$') {
                        Copy-Item $ini ($ini + '.qlbh.bak') -Force
                        [IO.File]::WriteAllText($ini, ([regex]::Replace($text, '(?mi)^(\s*AutoStart\s*=\s*)0(\s*)$', '${1}1${2}')), (New-Object Text.UTF8Encoding($false)))
                        Ok 'Da bat "Start All automatically" trong Laragon.'
                    }
                }
            } catch { Warn ('Khong sua duoc laragon.ini: ' + $_.Exception.Message) }
            Start-Process -FilePath $laragonExe -WorkingDirectory $LaragonRoot
            Ok 'Da mo Laragon.'
        } else { Warn 'Laragon dang mo nhung Apache chua chay.' }
        Write-Host '    Dang cho Apache khoi dong (toi da 60 giay)...'
        for ($i = 0; $i -lt 30 -and -not (Test-Web); $i++) { Start-Sleep -Seconds 2 }
        if (Test-Web) { Ok 'Apache da chay.' }
        else { Warn 'Apache chua chay: trong cua so Laragon bam "Start All" (chi mot lan), roi vao dia chi o duoi.' }
    }
}

Step 'Dia chi truy cap'
$cfg = Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object { $_.IPv4DefaultGateway -and $_.IPv4Address -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1
$ip = if ($cfg) { $cfg.IPv4Address[0].IPAddress } else { $null }
$port80 = [bool](Get-NetTCPConnection -LocalPort 80 -State Listen -ErrorAction SilentlyContinue)
$port443 = [bool](Get-NetTCPConnection -LocalPort 443 -State Listen -ErrorAction SilentlyContinue)
Write-Host '    Tren may chu nay      : http://localhost' -ForegroundColor Green
if ($ip) {
    Write-Host "    Dien thoai / may khac : http://$ip   (cung mang Wi-Fi/LAN)" -ForegroundColor Green
    if ($port443) { Write-Host "    Ban HTTPS (can cho camera dien thoai): https://$ip" -ForegroundColor Green }
}
if (-not (Test-Path (Join-Path $LaragonRoot 'etc\apache2\sites-enabled\00-0-qlbh.conf'))) {
    Warn 'Chua co cau hinh Apache cho IP may chu (IP co the vao nham trang Laragon). Bam dup sua-loi-truy-cap-windows.bat de tao.'
}
$url = if ($ip -and $port80) { "http://$ip" } elseif ($ip -and $port443) { "https://$ip" } elseif ($port80) { 'http://localhost' } else { $null }
if ($url) {
    try { Start-Process $url; Ok "Da mo trang $url tren trinh duyet." } catch { Warn "Khong tu mo duoc trinh duyet, hay mo tay: $url" }
} else { Warn 'Apache chua chay: mo Laragon, bam Start All, roi vao dia chi o tren.' }

Write-Host "`nXong. Moi thu tu chay theo Cai dat tren web, khong can cai them gi." -ForegroundColor Green
