<# : cs16-admin.bat - double-click: saves the admin password and the F3 menu bind in CS 1.6's autoexec.cfg
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -Command "$f='%~f0'; iex (Get-Content -LiteralPath $f -Raw -Encoding UTF8)"
exit /b
#>
# PowerShell from here on (the lines above are for cmd). Safe to run again at any time, e.g. after a new password.
# For friend admins on Windows with CS 1.6 from Steam: finds cstrike\, asks for the AMX Mod X password, and writes
#   setinfo _pw "<password>"
#   bind "F3" "amxmodmenu"
# into autoexec.cfg, replacing older _pw and F3 lines and keeping the rest (backup in autoexec.cfg.bak).
# The password never leaves this computer. Messages in pt-BR, ASCII only (cmd and PowerShell 5.1 both read it). CRLF.
$ErrorActionPreference = 'Stop'

function Pause-Exit($code) { Read-Host "`nPressione Enter para fechar" | Out-Null; exit $code }
function Fail($msg) { Write-Host "`nERRO: $msg" -ForegroundColor Red; Write-Host 'Mande um print desta janela para o Davi (sem a senha).'; Pause-Exit 1 }
function Step($msg) { Write-Host "`n>> $msg" -ForegroundColor Cyan }

Write-Host 'Admin do CS 1.6 (cs.davi.dev.br): senha salva e menu no F3' -ForegroundColor Yellow

# 1. Find cstrike\: the Steam folder from the registry, then every library in libraryfolders.vdf.
Step 'Procurando o Counter-Strike 1.6...'
$roots = @()
foreach ($k in 'HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam') {
  $p = Get-ItemProperty -Path $k -ErrorAction SilentlyContinue
  if ($p.SteamPath) { $roots += $p.SteamPath }
  if ($p.InstallPath) { $roots += $p.InstallPath }
}
foreach ($r in @($roots)) {
  $vdf = Join-Path $r 'steamapps\libraryfolders.vdf'
  if (Test-Path -LiteralPath $vdf) {
    foreach ($m in [regex]::Matches((Get-Content -LiteralPath $vdf -Raw), '"path"\s+"([^"]+)"')) { $roots += $m.Groups[1].Value -replace '\\\\', '\' }
  }
}
$dir = $null
foreach ($r in $roots) {
  $c = Join-Path $r 'steamapps\common\Half-Life\cstrike'
  if (Test-Path -LiteralPath (Join-Path $c 'liblist.gam')) { $dir = (Resolve-Path -LiteralPath $c).Path; break }
}
while (-not $dir) {
  Write-Host 'Nao achei a pasta do jogo sozinho.' -ForegroundColor Yellow
  Write-Host 'Na Steam: botao direito em Counter-Strike > Gerenciar > Procurar arquivos locais. Abra a pasta cstrike,'
  Write-Host 'clique na barra de endereco do Explorador, copie o caminho e cole aqui.'
  $c = (Read-Host 'Caminho da pasta cstrike').Trim().Trim('"')
  if ($c -and (Test-Path -LiteralPath (Join-Path $c 'liblist.gam'))) { $dir = (Resolve-Path -LiteralPath $c).Path }
  elseif ($c -and (Test-Path -LiteralPath (Join-Path $c 'cstrike\liblist.gam'))) { $dir = (Resolve-Path -LiteralPath (Join-Path $c 'cstrike')).Path }
  else { Write-Host 'Essa pasta nao e a cstrike. Tente de novo.' -ForegroundColor Red }
}
Write-Host "Achei: $dir" -ForegroundColor Green
$cfg = Join-Path $dir 'autoexec.cfg'

# 2. Can we write there? Steam usually lets the user; if not, start again as Administrator (Windows asks "Yes/No").
try { [IO.File]::WriteAllText((Join-Path $dir '.cs16-admin-test'), ''); Remove-Item -LiteralPath (Join-Path $dir '.cs16-admin-test') }
catch {
  $me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
  if ($me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { Fail "Sem permissao para gravar em $dir" }
  try { Start-Process -FilePath $f -Verb RunAs } catch { Fail 'Clique em "Sim" quando o Windows pedir permissao. Rode o arquivo de novo.' }
  exit
}

# 3. The game rewrites its config files when it closes: it must be closed now.
while (Get-Process -Name hl, cstrike -ErrorAction SilentlyContinue) {
  Write-Host "`nO CS esta aberto. Feche o jogo e aperte Enter." -ForegroundColor Yellow
  Read-Host | Out-Null
}

# 4. Ask for the password once, hidden. Only printable ASCII without " (it goes inside quotes in the cfg).
Step 'Sua senha de admin (a que o Davi te passou). Ela nao aparece enquanto voce digita.'
while ($true) {
  $s = Read-Host 'Senha' -AsSecureString
  $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
  try { $pw = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
  if (-not $pw) { Write-Host 'A senha esta vazia. Tente de novo.' -ForegroundColor Red; continue }
  if ($pw -notmatch '^[\x21\x23-\x7e]+$') { Write-Host 'A senha tem espaco, aspas ou acento. Confira com o Davi e tente de novo.' -ForegroundColor Red; continue }
  break
}

# 5. Rewrite autoexec.cfg: drop older _pw and F3 lines, keep the rest, add ours at the end.
#    ANSI in and out (what the game reads; no BOM), CRLF.
Step 'Gravando o autoexec.cfg...'
$enc = [Text.Encoding]::Default
$lines = @()
if (Test-Path -LiteralPath $cfg) {
  Copy-Item -LiteralPath $cfg -Destination "$cfg.bak" -Force
  $lines = @([IO.File]::ReadAllLines($cfg, $enc) | Where-Object {
    $_ -notmatch '^\s*setinfo\s+"?_pw\b' -and $_ -notmatch '^\s*bind\s+"?F3"?\s'
  })
  while ($lines.Count -and -not $lines[-1].Trim()) { $lines = @($lines | Select-Object -First ($lines.Count - 1)) }
}
$lines += "setinfo _pw `"$pw`""
$lines += 'bind "F3" "amxmodmenu"'
try { [IO.File]::WriteAllText($cfg, (($lines -join "`r`n") + "`r`n"), $enc) } catch { Fail "Nao consegui gravar $cfg ($($_.Exception.Message))" }
$pw = $null

Write-Host "`nPronto! Arquivo: $cfg" -ForegroundColor Green
Write-Host '----------------------------------------'
foreach ($l in [IO.File]::ReadAllLines($cfg, $enc)) { Write-Host ($l -replace '^(\s*setinfo\s+"?_pw"?\s+).*$', '$1"***"') }
Write-Host '----------------------------------------'
Write-Host "`nPara testar:"
Write-Host '  1. Abra o CS. No console (tecla ~), digite setinfo: o _pw tem que aparecer na lista.'
Write-Host '  2. Entre no servidor pela Steam: connect cs.davi.dev.br'
Write-Host '  3. Aperte F3: abre o menu de admin. No console, amx_who mostra seu nome com as flags.'
Write-Host "`nNao passe sua senha para ninguem. Senha nova? Rode este arquivo de novo." -ForegroundColor Yellow
Pause-Exit 0
