<#
.SYNOPSIS
    Sua loi "doi IP xong khong vao duoc" tren Windows (chay qua sua-loi-truy-cap-windows.bat, can quyen Administrator):
      - Dat mang hien tai la Private va mo lai cong 80/443 (doi IP/mang thuong khien Windows coi la mang Public => dien thoai bi chan)
      - Cap lai chung chi HTTPS + vhost Apache theo IP hien tai (ca cong 80 va 443 deu vao thang QLBH)
      - Sua APP_URL trong .env theo IP moi, xoa cache cau hinh
      - Kiem tra cau hinh Apache va cong 80/443 co dang lang nghe khong
#>
param([string] $LaragonRoot = 'C:\laragon')
$ErrorActionPreference = 'Stop'
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
function Strip([string]$t) {
    $n = $t.Normalize([Text.NormalizationForm]::FormD); $sb = New-Object Text.StringBuilder
    foreach ($c in $n.ToCharArray()) { if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne 'NonSpacingMark') { [void]$sb.Append($c) } }
    return $sb.ToString().Replace([string][char]0x0111, 'd').Replace([string][char]0x0110, 'D')
}
function Run([scriptblock]$b) { & $b *>&1 | ForEach-Object { Write-Host ('    ' + (Strip ([string]$_))) } }
function Step($t) { Write-Host "`n==> $t" -ForegroundColor Cyan }
function Ok($t) { Write-Host "    OK  $t" -ForegroundColor Green }
function Warn($t) { Write-Host "    !   $t" -ForegroundColor Yellow }

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Can quyen Administrator.' }

Step '1/5 IP hien tai cua may'
$cfg = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.IPv4Address -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1
if (-not $cfg) { throw 'Khong thay card mang nao dang ket noi (co gateway). Kiem tra day mang / Wi-Fi.' }
$ip = $cfg.IPv4Address[0].IPAddress
Ok "IP: $ip  (card: $($cfg.InterfaceAlias), gateway $($cfg.IPv4DefaultGateway.NextHop))"

Step '2/5 Tuong lua va loai mang'
try { Set-NetConnectionProfile -InterfaceIndex $cfg.InterfaceIndex -NetworkCategory Private; Ok 'Mang dat la Private.' } catch { Warn (Strip $_.Exception.Message) }
foreach ($port in 80, 443) {
    $name = "QLBH port $port"
    Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    New-NetFirewallRule -DisplayName $name -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow -Profile Private,Domain | Out-Null
    Ok "Da mo cong $port (Private/Domain)."
}

Step '3/5 Chung chi HTTPS + vhost Apache theo IP moi'
# Vhost HTTPS cu do cai tay (ServerName/chung chi gan voi IP cu, nam sau 00-default.conf nen IP moi roi vao trang Laragon):
# luu ban sao roi go ra, de vhost moi cua QLBH (ServerName = IP hien tai, ca cong 80 va 443) thay the.
$sitesDir = Join-Path $LaragonRoot 'etc\apache2\sites-enabled'
$old = Join-Path $sitesDir 'qlbh-mobile-ip.conf'
if (Test-Path $old) {
    $bk = Join-Path $env:ProgramData 'QLBH\backup'
    New-Item -ItemType Directory -Force -Path $bk | Out-Null
    Write-Host '    Noi dung qlbh-mobile-ip.conf cu (de doi chieu):' -ForegroundColor DarkGray
    Get-Content $old | ForEach-Object { Write-Host ('      ' + (Strip $_)) -ForegroundColor DarkGray }
    Copy-Item $old (Join-Path $bk ('qlbh-mobile-ip.conf.' + (Get-Date -Format 'yyyyMMdd-HHmmss'))) -Force
    Remove-Item $old -Force
    Ok 'Da go qlbh-mobile-ip.conf cu (ban sao o ProgramData\QLBH\backup).'
}
try { Run { & (Join-Path $PSScriptRoot 'windows-https.ps1') -LaragonRoot $LaragonRoot -IpAddress $ip } } catch { Warn (Strip $_.Exception.Message) }

Step '4/5 Cap nhat .env (APP_URL) theo IP moi'
$envFile = Join-Path $projectRoot '.env'
if (Test-Path $envFile) {
    $txt = [IO.File]::ReadAllText($envFile)
    $new = [regex]::Replace($txt, '(?m)^(APP_URL=https?://)\d{1,3}(\.\d{1,3}){3}', ('${1}' + $ip))
    if ($new -ne $txt) { [IO.File]::WriteAllText($envFile, $new, (New-Object Text.UTF8Encoding($false))); Ok "APP_URL da doi sang IP $ip." }
    else { Ok 'APP_URL khong dung IP cu (giu nguyen).' }
}
Remove-Item -LiteralPath (Join-Path $projectRoot 'bootstrap\cache\config.php') -Force -ErrorAction SilentlyContinue

Step '5/5 Kiem tra Apache va ket noi'
$ErrorActionPreference = 'Continue'
$httpd = Get-ChildItem (Join-Path $LaragonRoot 'bin\apache') -Recurse -Filter httpd.exe -ErrorAction SilentlyContinue | Select-Object -First 1
if ($httpd) {
    $out = & $httpd.FullName -t 2>&1 | Out-String
    if ($out -match 'Syntax OK') { Ok 'Cau hinh Apache hop le.' } else { Warn 'Cau hinh Apache co loi:'; Write-Host (Strip $out) -ForegroundColor Red }
} else { Warn 'Khong tim thay httpd.exe trong Laragon.' }
$sites = Join-Path $LaragonRoot 'etc\apache2\sites-enabled'
Write-Host ('    Vhost trong sites-enabled: ' + ((Get-ChildItem $sites -ErrorAction SilentlyContinue | ForEach-Object Name) -join ', '))
foreach ($port in 80, 443) {
    $c = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { $pn = (Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue).ProcessName; Ok "Cong $port dang lang nghe (tien trinh: $pn, dia chi $($c.LocalAddress))." }
    else { Warn "Cong $port KHONG co ai lang nghe: Apache chua chay hoac chua bat SSL (Laragon > Menu > Apache > SSL > Enabled)." }
}
foreach ($u in "http://127.0.0.1/", "http://$ip/") {
    try { $r = Invoke-WebRequest -Uri $u -UseBasicParsing -TimeoutSec 8; Ok "$u -> HTTP $($r.StatusCode)  (tieu de: $((([regex]::Match($r.Content,'<title>(.*?)</title>')).Groups[1].Value)))" }
    catch { $code = ''; if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }; Warn ("$u -> loi " + $code + ' ' + (Strip $_.Exception.Message)) }
}

Write-Host "`nBuoc cuoi (lam tay): trong Laragon bam Stop All roi Start All de Apache nap chung chi moi." -ForegroundColor Yellow
Write-Host "Sau do mo tren dien thoai:  https://$ip   (hoac http://$ip)" -ForegroundColor Green
Write-Host "Neu dien thoai bao khong an toan: mo http://$ip/certs/rootCA.crt tren dien thoai, tai va cai chung chi goc (chi lam 1 lan)." -ForegroundColor Green
