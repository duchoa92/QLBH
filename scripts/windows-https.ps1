<#
.SYNOPSIS
    Tạo chứng chỉ HTTPS nội bộ (CA riêng + chứng chỉ cho IP máy) và vhost Apache của Laragon, để camera điện thoại hoạt động.
    Chạy bằng PowerShell "Run as administrator":  powershell -ExecutionPolicy Bypass -File scripts\windows-https.ps1

    Sau khi chạy: Laragon > Menu > Apache > SSL > Enabled, rồi Stop All / Start All.
    Điện thoại tải chứng chỉ gốc ở  http://<IP>/certs/rootCA.crt  và cài đặt (xem docs\HUONG-DAN-CAI-DAT.html).

.NOTES
    Cần openssl.exe (Laragon có sẵn trong bin\apache hoặc bin\git). Chưa kiểm thử trên mọi phiên bản Laragon:
    nếu Apache không nạp được vhost, xem logs trong C:\laragon\bin\apache\...\logs\error.log.
#>
param(
    [string] $LaragonRoot = 'C:\laragon',
    [string] $IpAddress,
    [string] $ProjectRoot = ''
)
$ErrorActionPreference = 'Stop'
if (-not $ProjectRoot) { $ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path }

if (-not $IpAddress) {
    $IpAddress = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' -and $_.PrefixOrigin -ne 'WellKnown' } | Select-Object -First 1).IPAddress
}
if (-not $IpAddress) { throw 'Không xác định được IP máy. Truyền -IpAddress 192.168.x.x.' }

# Chọn bản openssl chạy được (mã -1073741511 = thiếu DLL: bản đó không dùng được nếu không đứng cạnh DLL của nó).
$candidates = @()
$cmd = Get-Command openssl -ErrorAction SilentlyContinue
if ($cmd) { $candidates += $cmd.Source }
$candidates += @(Get-ChildItem (Join-Path $LaragonRoot 'bin') -Recurse -Filter openssl.exe -ErrorAction SilentlyContinue | ForEach-Object FullName)
foreach ($g in 'C:\Program Files\Git\usr\bin\openssl.exe', 'C:\Program Files\Git\mingw64\bin\openssl.exe', 'C:\Program Files (x86)\Git\usr\bin\openssl.exe') { if (Test-Path $g) { $candidates += $g } }
$openssl = $null
$originalPath = $env:PATH
foreach ($c in ($candidates | Select-Object -Unique)) {
    $env:PATH = (Split-Path $c) + ';' + $originalPath
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & $c version *> $null
    $works = ($LASTEXITCODE -eq 0)
    $ErrorActionPreference = $old
    if ($works) { $openssl = $c; break }
}
if (-not $openssl) { $env:PATH = $originalPath; throw 'Khong co ban openssl.exe nao chay duoc (da thu: ' + ($candidates -join '; ') + '). Cai Git for Windows (git-scm.com) roi chay lai.' }
Write-Host "Dung openssl: $openssl"

$sslDir = Join-Path $LaragonRoot 'etc\ssl\qlbh'
New-Item -ItemType Directory -Force -Path $sslDir, (Join-Path $projectRoot 'public\certs') | Out-Null
$ca = Join-Path $sslDir 'rootCA'
$srv = Join-Path $sslDir 'server'

# openssl của Laragon/Git trên Windows thường không tìm thấy openssl.cnf nên "req" lỗi im lặng: tự tạo file cấu hình tối thiểu.
$cnf = Join-Path $sslDir 'openssl-min.cnf'
[IO.File]::WriteAllText($cnf, "[req]`ndistinguished_name=dn`nprompt=no`n[dn]`nCN=QLBH`n", [Text.Encoding]::ASCII)
$env:OPENSSL_CONF = $cnf
function Ossl {
    # openssl in tiến trình ra stderr (bình thường): không để PowerShell coi là lỗi, chỉ tin mã thoát.
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $out = & $openssl @args 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $old
    if ($code -ne 0) { throw "openssl $($args[0]) that bai (ma $code): $out" }
}

if (-not ((Test-Path "$ca.key") -and (Test-Path "$ca.crt"))) {
    Remove-Item "$ca.key", "$ca.crt" -Force -ErrorAction SilentlyContinue
    Ossl genrsa -out "$ca.key" 4096
    Ossl req -x509 -new -nodes -key "$ca.key" -sha256 -days 3650 -subj '/CN=QLBH Local CA' -config $cnf -out "$ca.crt"
}
$san = "IP:$IpAddress,IP:127.0.0.1,DNS:localhost"
Ossl genrsa -out "$srv.key" 2048
Ossl req -new -key "$srv.key" -subj "/CN=$IpAddress" -config $cnf -out "$srv.csr"
"subjectAltName=$san`nbasicConstraints=CA:FALSE`nkeyUsage=digitalSignature,keyEncipherment`nextendedKeyUsage=serverAuth" | Set-Content "$srv.ext" -Encoding ASCII
# iOS chỉ chấp nhận chứng chỉ máy chủ hiệu lực tối đa 825 ngày.
Ossl x509 -req -in "$srv.csr" -CA "$ca.crt" -CAkey "$ca.key" -CAcreateserial -out "$srv.crt" -days 825 -sha256 -extfile "$srv.ext"
Copy-Item "$ca.crt" (Join-Path $projectRoot 'public\certs\rootCA.crt') -Force

$publicDir = (Join-Path $projectRoot 'public') -replace '\\', '/'
$crt = "$srv.crt" -replace '\\', '/'
$key = "$srv.key" -replace '\\', '/'
$sites = Join-Path $LaragonRoot 'etc\apache2\sites-enabled'
New-Item -ItemType Directory -Force -Path $sites | Out-Null
@"
# Cổng 80: vhost đầu tiên (00-) là vhost mặc định, nên truy cập bằng IP nào cũng vào QLBH thay vì trang chào của Laragon.
<VirtualHost *:80>
    ServerName $IpAddress
    DocumentRoot "$publicDir"
    <Directory "$publicDir">
        AllowOverride All
        Require all granted
    </Directory>
</VirtualHost>
<IfModule ssl_module>
<VirtualHost *:443>
    ServerName $IpAddress
    DocumentRoot "$publicDir"
    SSLEngine on
    SSLCertificateFile "$crt"
    SSLCertificateKeyFile "$key"
    <Directory "$publicDir">
        AllowOverride All
        Require all granted
    </Directory>
</VirtualHost>
</IfModule>
"@ | Set-Content (Join-Path $sites '00-0-qlbh.conf') -Encoding ASCII
# Tên 00-0-... xếp TRƯỚC 00-default.conf của Laragon nên là vhost mặc định của cổng 80/443; nếu không, Apache báo 421 Misdirected Request (SNI không khớp Host).
Remove-Item (Join-Path $sites '00-qlbh-ssl.conf') -Force -ErrorAction SilentlyContinue

Write-Host "Đã tạo chứng chỉ cho $IpAddress và vhost Apache."
Write-Host "Tiếp theo: Laragon > Menu > Apache > SSL > Enabled, rồi Stop All / Start All."
Write-Host "Chứng chỉ gốc cho điện thoại: $projectRoot\public\certs\rootCA.crt  (tải qua http://$IpAddress/certs/rootCA.crt)"
