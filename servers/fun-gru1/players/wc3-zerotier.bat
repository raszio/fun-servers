<# : wc3-zerotier.bat - double-click: joins the wc3 ZeroTier network and sets Windows up for Warcraft III LAN
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -Command "$f='%~f0'; iex (Get-Content -LiteralPath $f -Raw -Encoding UTF8)"
exit /b
#>
# PowerShell from here on (the lines above are for cmd). Safe to run again at any time.
# For players on Windows: installs ZeroTier, joins the network, waits for approval, then sets the ZeroTier
# adapter's metric to 1 (WC3 broadcasts only on the lowest-metric adapter), its profile to Private and opens
# TCP/UDP 6112 on Private. Messages in pt-BR, ASCII only (cmd and PowerShell 5.1 both read it). CRLF.
$ErrorActionPreference = 'Stop'
$nwid = '__NETWORK_ID__'  # filled in when the Operator renders a copy (docs/runbooks/zerotier.md); never commit it
if ($nwid -notmatch '^[0-9a-f]{16}$') { Write-Host 'ERRO: arquivo sem o ID da rede. Peca um novo ao Davi.' -ForegroundColor Red; Read-Host | Out-Null; exit 1 }

function Pause-Exit($code) { Read-Host "`nPressione Enter para fechar" | Out-Null; exit $code }
function Fail($msg) { Write-Host "`nERRO: $msg" -ForegroundColor Red; Write-Host 'Mande um print desta janela para o Davi.'; Pause-Exit 1 }
function Step($msg) { Write-Host "`n>> $msg" -ForegroundColor Cyan }

# 1. Administrator: if not, start again as Administrator (Windows asks "Yes/No").
$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  try { Start-Process -FilePath $f -Verb RunAs } catch { Fail 'Clique em "Sim" quando o Windows pedir permissao. Rode o arquivo de novo.' }
  exit
}
Write-Host 'Warcraft III pela rede ZeroTier do GG' -ForegroundColor Yellow

# 2. ZeroTier installed? If not, install it with winget.
function Find-ZT {
  foreach ($exe in 'zerotier-one_x64.exe', 'zerotier-one_x86.exe') {
    $p = Join-Path $env:ProgramData "ZeroTier\One\$exe"
    if (Test-Path $p) { return $p }
  }
}
function ZT { & $zt -q @args }
$zt = Find-ZT
if (-not $zt) {
  Step 'Instalando o ZeroTier (pode levar alguns minutos)...'
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Start-Process 'https://www.zerotier.com/download/'
    Fail 'Instale o ZeroTier pela pagina que abriu e rode este arquivo de novo.'
  }
  winget install --id ZeroTier.ZeroTierOne -e --silent --accept-package-agreements --accept-source-agreements
  $zt = Find-ZT
  if (-not $zt) { Fail 'A instalacao do ZeroTier falhou. Instale por https://www.zerotier.com/download/ e rode este arquivo de novo.' }
}

# 3. Wait for ZeroTier to start.
Step 'Esperando o ZeroTier ligar...'
$info = $null
for ($i = 0; $i -lt 60; $i++) {
  try { $info = ZT -j info 2>$null | Out-String | ConvertFrom-Json } catch { $info = $null }
  if ($info -and $info.online) { break }
  Start-Sleep 2
}
if (-not $info) { Fail 'O ZeroTier nao respondeu. Reinicie o computador e rode este arquivo de novo.' }
if (-not $info.online) { Write-Host 'Aviso: o ZeroTier ainda nao esta online; continuando mesmo assim.' -ForegroundColor Yellow }

# 4. Join the network.
Step 'Entrando na rede wc3...'
ZT join $nwid | Out-Null

function Get-Net {
  try { ZT -j listnetworks 2>$null | Out-String | ConvertFrom-Json | Where-Object { $_.nwid -eq $nwid } } catch { $null }
}
$net = Get-Net
if (-not ($net -and $net.status -eq 'OK' -and $net.assignedAddresses)) {
  try { Set-Clipboard -Value $info.address } catch {}
  Write-Host ''
  Write-Host '  Mande este codigo para o Davi (ja esta copiado, e so colar no WhatsApp):' -ForegroundColor Yellow
  Write-Host ''
  Write-Host "        $($info.address)" -ForegroundColor Green
  Write-Host ''
  Write-Host '  Deixe esta janela aberta: ela continua sozinha quando o Davi aprovar.'
  for ($i = 0; $i -lt 180; $i++) {  # up to 15 minutes
    Start-Sleep 5
    $net = Get-Net
    if ($net -and $net.status -eq 'OK' -and $net.assignedAddresses) { break }
  }
  if (-not ($net -and $net.status -eq 'OK' -and $net.assignedAddresses)) {
    Fail "Ainda nao aprovado (status: $($net.status)). Confirme com o Davi e rode este arquivo de novo."
  }
}
$ip = ($net.assignedAddresses | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+/' } | Select-Object -First 1) -replace '/.*'
Write-Host "Aprovado! Seu IP na rede: $ip" -ForegroundColor Green

# 5. Windows settings for the ZeroTier adapter (found by its IP).
Step 'Ajustando o Windows para o Warcraft III...'
$if = $null
for ($i = 0; $i -lt 30 -and -not $if; $i++) {
  $if = Get-NetIPAddress -IPAddress $ip -AddressFamily IPv4 -ErrorAction SilentlyContinue
  if (-not $if) { Start-Sleep 2 }
}
if (-not $if) { Fail "Nao achei o adaptador do ZeroTier com o IP $ip." }
$idx = $if.InterfaceIndex

# 5a. WC3 broadcasts only on the lowest-metric adapter: make it ZeroTier.
Set-NetIPInterface -InterfaceIndex $idx -AddressFamily IPv4 -InterfaceMetric 1

# 5b. Private network profile (the firewall blocks more on Public). The profile can take a moment to appear.
$done = $false
for ($i = 0; $i -lt 15 -and -not $done; $i++) {
  try { Set-NetConnectionProfile -InterfaceIndex $idx -NetworkCategory Private; $done = $true } catch { Start-Sleep 2 }
}
if (-not $done) { Write-Host 'Aviso: nao consegui marcar a rede como Privada.' -ForegroundColor Yellow }

# 5c. Firewall: let Warcraft III LAN in (TCP and UDP 6112) on Private networks.
foreach ($proto in 'TCP', 'UDP') {
  $name = "Warcraft III LAN ($proto 6112)"
  if (-not (Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName $name -Direction Inbound -Protocol $proto -LocalPort 6112 -Profile Private -Action Allow | Out-Null
  }
}

Write-Host "`nPronto! Abra (ou reabra) o Warcraft III e va em Rede Local (Local Area Network)." -ForegroundColor Green
Write-Host 'Se o Windows perguntar sobre o Warcraft no firewall: clique em Permitir, com "Privada" marcada.'
Pause-Exit 0
