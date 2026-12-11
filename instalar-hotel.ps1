<#
  instalar-hotel.ps1 - Instalador do pack PortalHabbo (Polaris + Octane + Octane CMS + catálogo Hubbly)
  Para Windows 10/11, hotel local em http://localhost:8080. Não precisa de Laragon:
  o MariaDB é instalado direto como serviço do Windows.

  Como usar (PowerShell como administrador - o do Windows ou o 7), direto da internet:
      irm https://raw.githubusercontent.com/PortalHabbo/Pack-Octane-Polaris-HubblyCatalog/refs/heads/main/instalar-hotel.ps1 | iex

  Ou baixando o arquivo:
      Set-ExecutionPolicy -Scope Process Bypass
      .\instalar-hotel.ps1

  Depois de criar sua conta no site (com parâmetros, use o scriptblock):
      & ([scriptblock]::Create((irm https://raw.githubusercontent.com/PortalHabbo/Pack-Octane-Polaris-HubblyCatalog/refs/heads/main/instalar-hotel.ps1))) -SetAdmin SeuNick

  Pode rodar de novo quando quiser: o que já foi feito é pulado.
  As senhas geradas ficam em C:\Hotel\credenciais.json (só administradores leem).

  Catálogo: se a pasta C:\Hotel\Catalogo não existir, ele baixa o pack Hubbly do
  Google Drive sozinho. Para usar outro pack: -CatalogUrl <link> ou -CatalogDir <pasta>.

  Já tem MariaDB/MySQL instalado (Laragon, XAMPP...)? Use:
      .\instalar-hotel.ps1 -MariaDbBin 'C:\caminho\bin' -DbRootPassword 'senha'
#>
[CmdletBinding()]
param(
    [string]$HotelDir       = 'C:\Hotel',
    [string]$CmsDir         = 'C:\Hotel\Octane-CMS',
    [string]$CatalogDir     = 'C:\Hotel\Catalogo',
    [string]$CatalogSql     = '',
    [string]$CatalogUrl     = 'https://drive.google.com/file/d/1om_CL12xKQIhJJbDaS7oy8bbIC1pZCuu/view',   # pack Hubbly no Google Drive
    [string]$PolarisJar     = '',
    [string]$MariaDbSeries  = '11.8',
    [string]$MariaDbBin     = '',
    [string]$DbRootPassword = '',
    [string]$DbName         = 'habbo',
    [string]$DbUser         = 'hotel',
    [int]   $CmsPort        = 8080,
    [string]$SetAdmin       = '',
    [switch]$SkipPrereqs
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
# PowerShell 5 (Windows PowerShell) às vezes não usa TLS 1.2 sozinho, e GitHub/MariaDB exigem
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
$env:COREPACK_ENABLE_DOWNLOAD_PROMPT = '0'

$PackRepo  = 'https://github.com/PortalHabbo/Pack-Octane-Polaris-HubblyCatalog.git'
$ScriptUrl = 'https://raw.githubusercontent.com/PortalHabbo/Pack-Octane-Polaris-HubblyCatalog/refs/heads/main/instalar-hotel.ps1'
if ($PSCommandPath) { $RunCmd = ".\$(Split-Path $PSCommandPath -Leaf)" }
else                { $RunCmd = "& ([scriptblock]::Create((irm $ScriptUrl)))" }
$Site      = "http://localhost:$CmsPort"
$PublicDir = Join-Path $CmsDir 'public'
$HotelFiles = Join-Path $PublicDir 'hotel-files'
$ClientDir = Join-Path $PublicDir 'client\nitro'
$TotalSteps = 10
$script:StepNo = 0

# ---------------------------------------------------------------- utilidades
function Step([string]$t) { $script:StepNo++; Write-Host ''; Write-Host "[$script:StepNo/$TotalSteps] $t" -ForegroundColor Cyan }
function Ok([string]$t)   { Write-Host "  OK  $t" -ForegroundColor Green }
function Info([string]$t) { Write-Host "  ..  $t" -ForegroundColor Gray }
function Warn([string]$t) { Write-Host "  !!  $t" -ForegroundColor Yellow }
function Fail([string]$t) { throw $t }

function Fwd([string]$p) { return ($p -replace '\\', '/') }

function Refresh-Path {
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
}

function Run([string]$exe, [string[]]$arguments, [string]$dir = $null) {
    if ($dir) { Push-Location $dir }
    try {
        & $exe @arguments
        if ($LASTEXITCODE -ne 0) { Fail "Falhou: $exe $($arguments -join ' ') (código $LASTEXITCODE)" }
    } finally { if ($dir) { Pop-Location } }
}

function Test-Port([int]$port) {
    $c = New-Object Net.Sockets.TcpClient
    try { $iar = $c.BeginConnect('127.0.0.1', $port, $null, $null); $ok = $iar.AsyncWaitHandle.WaitOne(500); return ($ok -and $c.Connected) }
    catch { return $false } finally { $c.Close() }
}

function New-Secret([int]$bytes = 32) {
    $b = New-Object byte[] $bytes
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
    return [Convert]::ToBase64String($b)
}

function Copy-Tree([string]$from, [string]$to, [string[]]$exclude = @()) {
    $rc = @($from, $to, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP')
    if ($exclude.Count -gt 0) { $rc += '/XF'; $rc += $exclude }
    & robocopy @rc | Out-Null
    if ($LASTEXITCODE -ge 8) { Fail "Falha ao copiar $from para $to" }
    $global:LASTEXITCODE = 0
}

# Troca "chave=valor" num arquivo .ini/.properties ou .env (adiciona se não existir)
function Set-KeyValue([string]$file, [string]$key, [string]$value) {
    $text = [IO.File]::ReadAllText($file)
    $pattern = '(?m)^[ \t]*' + [regex]::Escape($key) + '[ \t]*=.*$'
    if ([regex]::IsMatch($text, $pattern)) {
        $text = [regex]::Replace($text, $pattern, [Text.RegularExpressions.MatchEvaluator]{ param($m) "$key=$value" })
    } else {
        if (-not $text.EndsWith("`n")) { $text += "`r`n" }
        $text += "$key=$value`r`n"
    }
    [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding($false)))
}

function Get-KeyValue([string]$file, [string]$key) {
    $m = [regex]::Match([IO.File]::ReadAllText($file), '(?m)^[ \t]*' + [regex]::Escape($key) + '[ \t]*=(.*)$')
    if ($m.Success) { return $m.Groups[1].Value.Trim() } else { return '' }
}

# Troca o valor de uma chave num .jsonc sem perder os comentários
function Set-JsoncValue([string]$file, [string]$key, [string]$rawJson) {
    $text = [IO.File]::ReadAllText($file)
    $pattern = '("' + [regex]::Escape($key) + '"\s*:\s*)(\[[\s\S]*?\]|"(?:[^"\\]|\\.)*"|true|false|null|-?\d+(?:\.\d+)?)'
    if (-not [regex]::IsMatch($text, $pattern)) { Warn "Chave $key não encontrada em $(Split-Path $file -Leaf)"; return }
    $text = [regex]::Replace($text, $pattern, [Text.RegularExpressions.MatchEvaluator]{ param($m) $m.Groups[1].Value + $rawJson }, 'None')
    [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding($false)))
}
function J([string]$s) { return '"' + ($s -replace '\\', '\\' -replace '"', '\"') + '"' }

# ---------------------------------------------------------------- banner
$Banner = @'
 __   __   __  ___                      __   __   __  
|__) /  \ |__)  |   /\  |    |__|  /\  |__) |__) /  \ 
|    \__/ |  \  |  /~~\ |___ |  | /~~\ |__) |__) \__/
'@
function Show-Banner {
    try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
    $width = 0
    try { $width = $Host.UI.RawUI.WindowSize.Width } catch {}
    $lines = $Banner -split "`r?`n"
    $artWidth = ($lines | Measure-Object -Property Length -Maximum).Maximum
    Write-Host ''
    if ($width -ge ($artWidth + 2)) {
        foreach ($l in $lines) { Write-Host (' ' + $l) -ForegroundColor Yellow }
    } else {
        Write-Host '  P O R T A L H A B B O . M E' -ForegroundColor Yellow
        Write-Host "  (aumente a janela para $($artWidth + 2) colunas para ver o logo completo)" -ForegroundColor DarkGray
    }
    Write-Host ''
    Write-Host '  Instalador do hotel - Polaris + Octane + Octane CMS' -ForegroundColor White
}

# ---------------------------------------------------------------- MariaDB
$StateFile = Join-Path $HotelDir 'credenciais.json'
function Load-State {
    if (Test-Path $StateFile) { return (Get-Content $StateFile -Raw | ConvertFrom-Json) }
    return [pscustomobject]@{ root_password = $null; db_user = $null; db_password = $null }
}
function Save-State($st) {
    New-Item -ItemType Directory -Force -Path $HotelDir | Out-Null
    [IO.File]::WriteAllText($StateFile, ($st | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    & icacls $StateFile /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' | Out-Null
}
function New-Password([int]$len = 24) { return ((New-Secret 48) -replace '[^A-Za-z0-9]', '').Substring(0, $len) }

function Find-MariaDb {
    if ($MariaDbBin) { return $MariaDbBin }
    $dir = Get-ChildItem 'C:\Program Files' -Directory -Filter 'MariaDB *' -ErrorAction SilentlyContinue |
           Sort-Object Name -Descending | Select-Object -First 1
    if ($dir -and (Test-Path (Join-Path $dir.FullName 'bin\mariadb.exe'))) { return (Join-Path $dir.FullName 'bin') }
    return ''
}

function Db-Args([string]$user, [string]$pass, [string]$db) {
    $a = @("-u$user", '-hlocalhost', '-P3306', '--default-character-set=utf8mb4')
    if ($pass) { $a += "-p$pass" }
    if ($db) { $a += $db }
    return $a
}

# SQL como usuário do hotel, no banco do hotel
function Sql([string]$query) {
    $a = (Db-Args $script:DbUser $script:DbPassword $DbName) + @('-N', '-B', '-e', $query)
    $out = & $script:MariaDb @a
    if ($LASTEXITCODE -ne 0) { Fail "Erro no SQL: $query" }
    return $out
}
# SQL como root (só para criar o banco e o usuário)
function Sql-Root([string]$query) {
    $a = (Db-Args 'root' $script:RootPassword '') + @('-N', '-B', '-e', $query)
    $out = & $script:MariaDb @a
    if ($LASTEXITCODE -ne 0) { Fail 'Não consegui entrar como root no MariaDB. Se ele já existia antes, rode com -DbRootPassword <senha>.' }
    return $out
}

function Table-Exists([string]$table) {
    $r = Sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$DbName' AND table_name='$table';"
    return ([int]$r -gt 0)
}

function Use-DbState {
    $st = Load-State
    $bin = Find-MariaDb
    if (-not $bin) { Fail 'MariaDB não encontrado. Rode o instalador completo primeiro ou use -MariaDbBin.' }
    $script:MariaDb = Join-Path $bin 'mariadb.exe'
    $script:DbUser = if ($st.db_user) { $st.db_user } else { $DbUser }
    $script:DbPassword = $st.db_password
}

# ================================================================ modo -SetAdmin
if ($SetAdmin) {
    Use-DbState
    $nick = $SetAdmin -replace "'", "''"
    Sql "UPDATE users SET ``rank`` = 7 WHERE username = '$nick';" | Out-Null
    $n = Sql "SELECT COUNT(*) FROM users WHERE username = '$nick' AND ``rank`` = 7;"
    if ([int]$n -gt 0) { Ok "$SetAdmin agora é administrador. Saia e entre de novo no site." } else { Warn "Usuário $SetAdmin não encontrado. Crie a conta em $Site primeiro." }
    return
}

# ================================================================ início
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Fail 'Abra o PowerShell como administrador e rode o script de novo.'
}

New-Item -ItemType Directory -Force -Path $HotelDir | Out-Null
$LogFile = Join-Path $HotelDir 'instalacao.log'
Start-Transcript -Path $LogFile -Append | Out-Null

try {
Show-Banner
try { Start-Process 'https://portalhabbo.me' } catch {}
Write-Host "  Hotel: $HotelDir   Site: $CmsDir   Log: $LogFile" -ForegroundColor DarkGray

# ---------------------------------------------------------------- 1. programas
Step 'Conferindo os programas (Git, Node.js, Java 25, Corepack)'
Refresh-Path
if (-not $SkipPrereqs) {
    $hasWinget = [bool](Get-Command winget -ErrorAction SilentlyContinue)
    function Install-Pkg([string]$id, [string]$name) {
        if (-not $hasWinget) { Fail "$name não encontrado e o winget não está disponível. Instale o $name manualmente (veja a Parte 1)." }
        Info "Instalando $name pelo winget..."
        & winget install --id $id -e --silent --accept-package-agreements --accept-source-agreements | Out-Host
        Refresh-Path
    }

    if (-not (Get-Command git -ErrorAction SilentlyContinue))  { Install-Pkg 'Git.Git' 'Git' }
    if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Install-Pkg 'OpenJS.NodeJS.LTS' 'Node.js' }

    $javaMajor = 0
    if (Get-Command java -ErrorAction SilentlyContinue) {
        $v = (cmd /c 'java -version 2>&1') -join ' '
        if ($v -match 'version "(\d+)') { $javaMajor = [int]$Matches[1] }
    }
    if ($javaMajor -lt 25) {
        if ($javaMajor -gt 0) { Warn "Java $javaMajor encontrado; o Polaris precisa do 25. Se der erro, desinstale o Java antigo." }
        Install-Pkg 'EclipseAdoptium.Temurin.25.JDK' 'Java 25 (Temurin)'
        $jdk = Get-ChildItem 'C:\Program Files\Eclipse Adoptium' -Directory -Filter 'jdk-25*' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($jdk) { $env:Path = (Join-Path $jdk.FullName 'bin') + ';' + $env:Path }
    }

    $nodeMajor = [int]((& node -v) -replace '^v(\d+).*', '$1')
    if ($nodeMajor -lt 22) { Fail "Node $nodeMajor encontrado; o Octane precisa do 22.12 ou mais novo." }

    if (-not (Get-Command corepack -ErrorAction SilentlyContinue)) { Run 'npm.cmd' @('install', '-g', 'corepack') ; Refresh-Path }
    Run 'corepack.cmd' @('enable')
}
foreach ($c in 'git', 'node', 'java') { if (-not (Get-Command $c -ErrorAction SilentlyContinue)) { Fail "$c não encontrado. Feche e abra o PowerShell e rode de novo." } }
Ok ("Java: " + ((cmd /c 'java -version 2>&1') | Select-Object -First 1))
Ok ("Node: " + (& node -v))

# ---------------------------------------------------------------- 2. banco
Step "Banco de dados (MariaDB $MariaDbSeries como serviço do Windows)"
$state = Load-State
$bin = Find-MariaDb
if (-not $bin) {
    if (Test-Port 3306) { Fail 'Já tem outro MySQL/MariaDB usando a porta 3306 (Laragon, XAMPP?). Feche ele, ou rode com -MariaDbBin <pasta bin> -DbRootPassword <senha>.' }
    Info "Baixando o MariaDB $MariaDbSeries (MSI)..."
    $api = Invoke-RestMethod "https://downloads.mariadb.org/rest-api/mariadb/$MariaDbSeries/latest/"
    $rel = $api.releases.PSObject.Properties | Select-Object -First 1
    $msi = $rel.Value.files | Where-Object { $_.os -eq 'Windows' -and $_.cpu -eq 'x86_64' -and $_.package_type -eq 'MSI Package' } | Select-Object -First 1
    if (-not $msi) { Fail "Não achei o MSI do MariaDB $MariaDbSeries para Windows." }
    $msiFile = Join-Path $env:TEMP $msi.file_name
    Invoke-WebRequest ($msi.file_download_url -replace '^http:', 'https:') -OutFile $msiFile -UseBasicParsing
    if ((Get-FileHash $msiFile -Algorithm SHA256).Hash -ne $msi.checksum.sha256sum.ToUpper()) { Fail 'O download do MariaDB veio corrompido (SHA256 não confere). Rode de novo.' }

    $state.root_password = New-Password
    Save-State $state
    Info "Instalando o MariaDB $($rel.Name) (serviço MariaDB, porta 3306)..."
    $msiLog = Join-Path $HotelDir 'mariadb-msi.log'
    $p = Start-Process msiexec.exe -Wait -PassThru -ArgumentList @('/i', "`"$msiFile`"", '/qn', '/norestart',
            'SERVICENAME=MariaDB', 'PORT=3306', "PASSWORD=$($state.root_password)", 'UTF8=1', '/l*v', "`"$msiLog`"")
    if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) { Fail "A instalação do MariaDB falhou (código $($p.ExitCode)). Veja $msiLog" }
    $bin = Find-MariaDb
    if (-not $bin) { Fail 'O MariaDB foi instalado mas não achei a pasta bin em C:\Program Files.' }
    Ok "MariaDB $($rel.Name) instalado"
}
$script:MariaDb = Join-Path $bin 'mariadb.exe'
$MariaDump = Join-Path $bin 'mariadb-dump.exe'

$svc = Get-Service -Name 'MariaDB' -ErrorAction SilentlyContinue
if ($svc) {
    if ($svc.StartType -ne 'Automatic') { Set-Service -Name 'MariaDB' -StartupType Automatic }
    if ($svc.Status -ne 'Running') { Start-Service -Name 'MariaDB' }
}
for ($i = 0; $i -lt 30 -and -not (Test-Port 3306); $i++) { Start-Sleep -Seconds 1 }
if (-not (Test-Port 3306)) { Fail 'O MariaDB não está respondendo na porta 3306.' }

$script:RootPassword = if ($DbRootPassword) { $DbRootPassword } elseif ($state.root_password) { $state.root_password } else { '' }
if (-not $state.db_password) { $state.db_user = $DbUser; $state.db_password = New-Password; Save-State $state }
$script:DbUser = $state.db_user
$script:DbPassword = $state.db_password

$u = $script:DbUser; $pw = $script:DbPassword
Sql-Root @"
CREATE DATABASE IF NOT EXISTS ``$DbName`` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '$u'@'localhost' IDENTIFIED BY '$pw';
CREATE USER IF NOT EXISTS '$u'@'127.0.0.1' IDENTIFIED BY '$pw';
CREATE USER IF NOT EXISTS '$u'@'::1' IDENTIFIED BY '$pw';
ALTER USER '$u'@'localhost' IDENTIFIED BY '$pw';
ALTER USER '$u'@'127.0.0.1' IDENTIFIED BY '$pw';
ALTER USER '$u'@'::1' IDENTIFIED BY '$pw';
GRANT ALL PRIVILEGES ON ``$DbName``.* TO '$u'@'localhost', '$u'@'127.0.0.1', '$u'@'::1';
GRANT PROCESS ON *.* TO '$u'@'localhost', '$u'@'127.0.0.1', '$u'@'::1';
FLUSH PRIVILEGES;
"@ | Out-Null
Ok "Banco $DbName e usuário $u prontos (senhas em $StateFile)"

# ---------------------------------------------------------------- 3. downloads
Step 'Baixando os projetos'
function Clone([string]$url, [string]$dest) {
    if ((Test-Path (Join-Path $dest '.git')) -or (Test-Path (Join-Path $dest 'package.json'))) { Info "$(Split-Path $dest -Leaf) já existe, pulando"; return }
    if ((Test-Path $dest) -and (Get-ChildItem $dest -Force | Select-Object -First 1)) { Fail "A pasta $dest já existe e não está vazia. Apague ou mova ela." }
    Run 'git' @('clone', '--depth', '1', $url, $dest)
}
Clone 'https://github.com/duckietm/Octane.git'           (Join-Path $HotelDir 'Octane')
Clone 'https://github.com/duckietm/Octane-Renderer.git'  (Join-Path $HotelDir 'Octane-Renderer')
Clone 'https://github.com/billsonnn/nitro-converter.git' (Join-Path $HotelDir 'nitro-converter')
Clone 'https://github.com/duckietm/Octane-CMS.git'       $CmsDir

$PolarisRepo = Join-Path $HotelDir 'Polaris-Emulator'
if (-not (Test-Path (Join-Path $PolarisRepo '.git'))) {
    Run 'git' @('clone', '--filter=blob:none', '--sparse', 'https://github.com/duckietm/Polaris-Emulator.git', $PolarisRepo)
    Run 'git' @('sparse-checkout', 'set', 'Assets', 'config example') $PolarisRepo
} else { Info 'Polaris-Emulator (Assets e config) já existe, pulando' }

$PolarisDir = Join-Path $HotelDir 'Polaris'
New-Item -ItemType Directory -Force -Path $PolarisDir | Out-Null
$jar = Get-ChildItem $PolarisDir -Filter '*.jar' -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($PolarisJar) {
    Copy-Item $PolarisJar $PolarisDir -Force
    $jar = Get-Item (Join-Path $PolarisDir (Split-Path $PolarisJar -Leaf))
} elseif (-not $jar) {
    Info 'Baixando a última versão compilada do Polaris (Releases)...'
    $rel = Invoke-RestMethod 'https://api.github.com/repos/duckietm/Polaris-Emulator/releases/latest' -Headers @{ 'User-Agent' = 'PortalHabbo-Installer' }
    $asset = $rel.assets | Where-Object { $_.name -like '*.jar' } | Select-Object -First 1
    if (-not $asset) { $asset = $rel.assets | Where-Object { $_.name -like '*.zip' } | Select-Object -First 1 }
    if (-not $asset) { Fail 'Não achei o jar na página de Releases. Baixe manualmente e rode com -PolarisJar <arquivo>.' }
    $tmp = Join-Path $env:TEMP $asset.name
    Invoke-WebRequest $asset.browser_download_url -OutFile $tmp -UseBasicParsing
    if ($asset.name -like '*.zip') { Expand-Archive $tmp -DestinationPath $PolarisDir -Force } else { Copy-Item $tmp $PolarisDir -Force }
    $jar = Get-ChildItem $PolarisDir -Filter '*.jar' -File -Recurse | Sort-Object Length -Descending | Select-Object -First 1
    Ok "Polaris $($rel.tag_name)"
}
if (-not $jar) { Fail "Nenhum .jar em $PolarisDir" }
Ok "Emulador: $($jar.Name)"

# ---------------------------------------------------------------- 4. config.ini
Step 'Configurando o Polaris (config.ini)'
$ini = Join-Path $jar.DirectoryName 'config.ini'
if (-not (Test-Path $ini)) { Copy-Item (Join-Path $PolarisRepo 'config example\config.ini.example') $ini }
Set-KeyValue $ini 'db.hostname' 'localhost'
Set-KeyValue $ini 'db.port' '3306'
Set-KeyValue $ini 'db.database' $DbName
Set-KeyValue $ini 'db.username' $script:DbUser
Set-KeyValue $ini 'db.password' $script:DbPassword
Set-KeyValue $ini 'db.migrations.backup.executable' (Fwd $MariaDump)
if (-not (Get-KeyValue $ini 'rcon.secret')) { Set-KeyValue $ini 'rcon.secret' ((New-Secret 24) -replace '[^A-Za-z0-9]', '') }
Ok $ini

function Start-Polaris {
    $out = Join-Path $jar.DirectoryName 'primeira-execucao.log'
    $err = Join-Path $jar.DirectoryName 'primeira-execucao-erros.log'
    return Start-Process java -ArgumentList @('-jar', "`"$($jar.FullName)`"") -WorkingDirectory $jar.DirectoryName -RedirectStandardOutput $out -RedirectStandardError $err -NoNewWindow -PassThru
}
function Wait-Polaris($proc, [int]$seconds) {
    $limit = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $limit) {
        if ($proc.HasExited) {
            $log = Join-Path $jar.DirectoryName 'primeira-execucao.log'
            Get-Content $log -Tail 25 -ErrorAction SilentlyContinue | Out-Host
            Fail "O Polaris fechou sozinho. Veja $log"
        }
        if (Test-Port 3000) { return }
        Start-Sleep -Seconds 3
    }
    Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    Fail 'O Polaris demorou demais para ligar (porta 3000).'
}

# ---------------------------------------------------------------- 5. primeira execução
Step 'Primeira execução do Polaris (cria as tabelas)'
if (Table-Exists 'emulator_settings') {
    Info 'Tabelas já existem, pulando'
} else {
    if (Test-Port 3000) { Fail 'Já tem algo usando a porta 3000. Feche o emulador que estiver aberto.' }
    Info 'Aguardando o emulador carregar (pode levar alguns minutos)...'
    $p = Start-Polaris
    Wait-Polaris $p 900
    Stop-Process -Id $p.Id -Force
    Start-Sleep -Seconds 2
    Ok 'Banco criado pelo Polaris'
}

# ---------------------------------------------------------------- 6. catálogo
Step 'Importando o catálogo (Hubbly)'

function Read-Head([string]$file, [int]$n) {
    $fs = [IO.File]::OpenRead($file)
    try { $buf = New-Object byte[] $n; $r = $fs.Read($buf, 0, $n); return $buf[0..([Math]::Max(0, $r - 1))] } finally { $fs.Dispose() }
}

# Baixa um arquivo do Google Drive (passa pela tela de "não foi possível verificar vírus" dos arquivos grandes)
function Get-DriveFile([string]$link, [string]$outFile) {
    $id = $null
    if ($link -match '/d/([A-Za-z0-9_-]{10,})') { $id = $Matches[1] }
    elseif ($link -match '[?&]id=([A-Za-z0-9_-]{10,})') { $id = $Matches[1] }
    elseif ($link -match '^[A-Za-z0-9_-]{20,}$') { $id = $link }

    if (-not $id) {
        Invoke-WebRequest $link -OutFile $outFile -UseBasicParsing
    } else {
        $url = "https://drive.usercontent.google.com/download?id=$id&export=download&confirm=t"
        Invoke-WebRequest $url -OutFile $outFile -SessionVariable drive -UseBasicParsing
        $head = [Text.Encoding]::ASCII.GetString((Read-Head $outFile 200))
        if ($head -match '<(!DOCTYPE|html)') {
            # página de confirmação: reenvia o formulário com os campos escondidos (confirm, uuid...)
            $html = Get-Content $outFile -Raw
            $action = if ($html -match '<form[^>]+action="([^"]+)"') { [Net.WebUtility]::HtmlDecode($Matches[1]) } else { 'https://drive.usercontent.google.com/download' }
            $fields = [regex]::Matches($html, '<input[^>]+name="([^"]+)"[^>]+value="([^"]*)"') |
                      ForEach-Object { $_.Groups[1].Value + '=' + [Uri]::EscapeDataString([Net.WebUtility]::HtmlDecode($_.Groups[2].Value)) }
            if (-not $fields) { Fail 'O Google Drive não liberou o download. Confira se o arquivo está como "Qualquer pessoa com o link" e se a cota de downloads do dia não acabou.' }
            Invoke-WebRequest ($action + '?' + ($fields -join '&')) -OutFile $outFile -WebSession $drive -UseBasicParsing
        }
    }
    $head = [Text.Encoding]::ASCII.GetString((Read-Head $outFile 200))
    if ($head -match '<(!DOCTYPE|html)') { Fail 'O link do catálogo devolveu uma página, não o arquivo. Confira o compartilhamento do Google Drive (Qualquer pessoa com o link).' }
}

if (-not (Test-Path $CatalogDir)) {
    if (-not $CatalogUrl) { Fail "Pasta do catálogo não encontrada: $CatalogDir. Extraia o pack Hubbly nela, use -CatalogDir ou informe -CatalogUrl." }
    $dlDir = Join-Path $HotelDir 'downloads'
    New-Item -ItemType Directory -Force -Path $dlDir | Out-Null
    $pack = Join-Path $dlDir 'catalogo-hubbly.zip'
    if (Test-Path $pack) {
        # confere se o zip está inteiro (abre o índice do zip); se estiver corrompido, baixa de novo
        $zipOk = $false
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $z = [IO.Compression.ZipFile]::OpenRead($pack)
            $zipOk = ($z.Entries.Count -gt 0)
            $z.Dispose()
        } catch { $zipOk = $false }
        if ($zipOk) {
            Info ("Usando o pack que já está em downloads ({0:N0} MB)" -f ((Get-Item $pack).Length / 1MB))
        } else {
            Warn 'O zip em downloads está incompleto ou corrompido. Vou baixar de novo.'
            Remove-Item $pack -Force
        }
    }
    if (-not (Test-Path $pack)) {
        Info 'Baixando o catálogo (pode demorar, o pack é grande)...'
        $part = "$pack.part"
        Get-DriveFile $CatalogUrl $part
        Move-Item $part $pack -Force
        Ok ("Catálogo baixado: {0:N0} MB" -f ((Get-Item $pack).Length / 1MB))
    }

    # extrai numa pasta temporária no mesmo disco e depois só renomeia (não copia 2 GB de novo)
    $tmpDir = Join-Path $HotelDir '_catalogo_extraindo'
    if (Test-Path $tmpDir) { Remove-Item $tmpDir -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
    Info 'Extraindo (alguns minutos)...'
    $magic = Read-Head $pack 2
    if ($magic[0] -eq 0x50 -and $magic[1] -eq 0x4B) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($pack, $tmpDir)
    } else {
        & tar.exe -xf $pack -C $tmpDir   # .7z e .rar funcionam no tar do Windows 11
        if ($LASTEXITCODE -ne 0) { Fail 'Não consegui extrair o catálogo. Use um .zip no Google Drive.' }
    }
    # se o pack vier dentro de uma pasta só, usa o conteúdo dela
    $src = $tmpDir
    $items = @(Get-ChildItem $tmpDir -Force)
    if ($items.Count -eq 1 -and $items[0].PSIsContainer) { $src = $items[0].FullName }
    Move-Item $src $CatalogDir
    if (Test-Path $tmpDir) { Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
    Remove-Item $pack -Force -ErrorAction SilentlyContinue
    Ok "Catálogo extraído em $CatalogDir"
}
$marker = Join-Path $HotelDir '.catalogo-importado'
if (Test-Path $marker) {
    Info 'Catálogo já importado, pulando'
} else {
    if (-not $CatalogSql) {
        $sqlFile = Get-ChildItem $CatalogDir -Filter '*.sql' -File -Recurse | Sort-Object Length -Descending | Select-Object -First 1
        if (-not $sqlFile) { Fail "Nenhum arquivo .sql em $CatalogDir. Use -CatalogSql <arquivo>." }
        $CatalogSql = $sqlFile.FullName
    }
    Info "Importando $(Split-Path $CatalogSql -Leaf) ..."
    Sql-Root 'SET GLOBAL max_allowed_packet = 1073741824;' | Out-Null
    $impArgs = @("-u$($script:DbUser)", '-hlocalhost', '-P3306', '--default-character-set=utf8mb4', '--max-allowed-packet=1G',
                 '"--init-command=SET SESSION sql_mode = CONCAT(@@sql_mode, '',NO_AUTO_VALUE_ON_ZERO'')"')
    if ($script:DbPassword) { $impArgs += "-p$($script:DbPassword)" }
    $impArgs += $DbName
    $impErr = Join-Path $HotelDir 'importacao-catalogo-erros.log'
    $imp = Start-Process $script:MariaDb -ArgumentList $impArgs -RedirectStandardInput $CatalogSql -RedirectStandardError $impErr -NoNewWindow -Wait -PassThru
    if ($imp.ExitCode -ne 0) {
        Get-Content $impErr -Tail 15 -ErrorAction SilentlyContinue | Out-Host
        Fail "Erro ao importar o SQL do catálogo. Veja $impErr"
    }
    New-Item -ItemType File -Path $marker -Force | Out-Null
    Ok 'Catálogo importado'
}

Info 'Ajustando as tabelas que o SQL do catálogo deixa desatualizadas...'
Sql @"
ALTER TABLE catalog_items ADD COLUMN IF NOT EXISTS rent_days INT NOT NULL DEFAULT 0;
ALTER TABLE catalog_items ADD COLUMN IF NOT EXISTS habbicon_id INT NOT NULL DEFAULT 0;
ALTER TABLE catalog_pages ADD COLUMN IF NOT EXISTS catalog_mode ENUM('NORMAL','BUILDER','BOTH') NOT NULL DEFAULT 'NORMAL';
ALTER TABLE catalog_pages MODIFY COLUMN IF EXISTS catalog_mode ENUM('NORMAL','BUILDER','BOTH') NOT NULL DEFAULT 'NORMAL';
ALTER TABLE pet_breeds ADD COLUMN IF NOT EXISTS club_only ENUM('0','1') NOT NULL DEFAULT '0';
ALTER TABLE pet_breeds MODIFY COLUMN IF EXISTS club_only ENUM('0','1') NOT NULL DEFAULT '0';
ALTER TABLE pet_commands_data ADD COLUMN IF NOT EXISTS cost_happiness INT(11) NOT NULL DEFAULT 0;
ALTER TABLE pet_commands_data MODIFY COLUMN IF EXISTS cost_happiness INT(11) NOT NULL DEFAULT 0;
"@ | Out-Null
$dog0 = [int](Sql 'SELECT COUNT(*) FROM pet_actions WHERE pet_type = 0;')
$dog689 = [int](Sql 'SELECT COUNT(*) FROM pet_actions WHERE pet_type = 689;')
if ($dog0 -eq 0 -and $dog689 -gt 0) {
    Sql "SET SESSION sql_mode = CONCAT(@@sql_mode, ',NO_AUTO_VALUE_ON_ZERO'); UPDATE pet_actions SET pet_type = 0 WHERE pet_type = 689;" | Out-Null
    Ok 'Cachorro (pet 0) corrigido'
}
Ok 'Tabelas ajustadas'

# ---------------------------------------------------------------- 7. hotel-files
Step 'Montando a pasta hotel-files'
New-Item -ItemType Directory -Force -Path $HotelFiles, (Join-Path $HotelFiles 'config') | Out-Null
Copy-Tree $CatalogDir $HotelFiles @('*.sql')
foreach ($f in 'furniture', 'figure', 'pet', 'icons') {
    if (-not (Test-Path (Join-Path $HotelFiles $f))) { Warn "A pasta $f não veio do catálogo. Confira se o pack está extraído direto em $CatalogDir." }
}
Copy-Tree (Join-Path $PolarisRepo 'Assets\badgeparts') (Join-Path $HotelFiles 'badgeparts')
Copy-Tree (Join-Path $PolarisRepo 'Assets\images')     (Join-Path $HotelFiles 'images')

# Arquivos extras do pack PortalHabbo (GitHub): a pasta hotel-files do repo vai por cima da do hotel
$PackDir = Join-Path $HotelDir 'Pack-PortalHabbo'
try {
    if (Test-Path (Join-Path $PackDir '.git')) {
        Run 'git' @('pull', '--ff-only', '-q') $PackDir
    } else {
        Run 'git' @('clone', '--depth', '1', '-q', $PackRepo, $PackDir)
    }
    if (Test-Path (Join-Path $PackDir 'hotel-files')) { Copy-Tree (Join-Path $PackDir 'hotel-files') $HotelFiles }
    # arquivos .json soltos na raiz do repo também vão para a raiz da hotel-files
    Get-ChildItem $PackDir -Filter '*.json' -File | ForEach-Object { Copy-Item $_.FullName $HotelFiles -Force }
    Ok 'Arquivos extras do pack PortalHabbo copiados'
} catch {
    Warn "Não consegui baixar os extras do GitHub ($PackRepo). Seguindo sem eles."
}
$uiTexts = Join-Path $HotelFiles 'config\UITexts.jsonc'
if (-not (Test-Path $uiTexts)) { Copy-Item (Join-Path $HotelDir 'Octane\public\configuration\UITexts_en.jsonc.example') $uiTexts }

# Procura o JSON na raiz da hotel-files e, se não achar, nas subpastas. Devolve o caminho relativo (com /).
function Find-Json([string]$pattern, [string]$label, [switch]$Optional) {
    $f = Get-ChildItem $HotelFiles -Filter $pattern -File | Select-Object -First 1
    if (-not $f) {
        $f = Get-ChildItem $HotelFiles -Filter $pattern -File -Recurse -ErrorAction SilentlyContinue |
             Where-Object { $_.FullName -notmatch '\\(bundled|furniture|figure|pet|icons|node_modules)\\' } |
             Sort-Object { $_.FullName.Length } | Select-Object -First 1
    }
    if (-not $f) {
        if ($Optional) { return $null }
        Fail "Não achei o $label ($pattern) em $HotelFiles."
    }
    return (Fwd $f.FullName.Substring($HotelFiles.Length).TrimStart('\'))
}
$FurniJson   = Find-Json '*Furni*.json'      'furnidata'
$ProductJson = Find-Json '*Product*.json'    'productdata'
$FigDataJson = Find-Json '*FigureData*.json' 'figuredata'
$FigMapJson  = Find-Json '*FigureMap*.json'  'figuremap'
$ActionsJson = Find-Json '*Actions*.json'    'HabboAvatarActions' -Optional
if (-not $ActionsJson) {
    # o pack não traz; o Octane CMS tem o mesmo arquivo (formato Nitro) no gerador de avatares
    $cmsActions = Join-Path $CmsDir 'src\lib\server\imager\data\actions.json'
    if (-not (Test-Path $cmsActions)) { Fail "Não achei o HabboAvatarActions.json no pack nem no CMS ($cmsActions)." }
    Copy-Item $cmsActions (Join-Path $HotelFiles 'HabboAvatarActions.json') -Force
    $ActionsJson = 'HabboAvatarActions.json'
    Info 'HabboAvatarActions.json copiado do Octane CMS (o pack não traz)'
}
Ok "furnidata: $FurniJson | productdata: $ProductJson | figuredata: $FigDataJson | figuremap: $FigMapJson | actions: $ActionsJson"

$furniPath = Fwd (Join-Path $HotelFiles $FurniJson)
$badgePath = Fwd (Join-Path $HotelFiles 'badgeparts')
Sql "UPDATE emulator_settings SET value='$furniPath' WHERE ``key``='items.furnidata.path';" | Out-Null
Sql "UPDATE emulator_settings SET value='$badgePath' WHERE ``key``='imager.location.badgeparts';" | Out-Null
if (Table-Exists 'hotelview_landing_settings') {
    # hotel view: só preenche o que estiver vazio ou apontando para c_images (não mexe no que você personalizou)
    $hv = '/hotel-files/images/reception'
    Sql @"
INSERT IGNORE INTO hotelview_landing_settings (id) VALUES (1);
UPDATE hotelview_landing_settings SET
  background_url = IF(background_url = '' OR background_url LIKE '%c_images%', '$hv/stretch_blue.png', background_url),
  left_url       = IF(left_url       = '' OR left_url       LIKE '%c_images%', '$hv/ts.png',           left_url),
  right_url      = IF(right_url      = '' OR right_url      LIKE '%c_images%', '$hv/US_right.png',     right_url),
  drape_url      = IF(drape_url      = '' OR drape_url      LIKE '%c_images%', '$hv/drape.png',        drape_url)
WHERE id = 1;
"@ | Out-Null
}
Ok 'Caminhos do furnidata, dos emblemas e do hotel view gravados no banco'

# Textos em português e efeitos (nitro-converter)
$conv = Join-Path $HotelDir 'nitro-converter'
if ((Test-Path (Join-Path $HotelFiles 'ExternalTexts.json')) -and (Test-Path (Join-Path $HotelFiles 'EffectMap.json'))) {
    Info 'ExternalTexts e EffectMap já existem, pulando o conversor'
} else {
    Info 'Convertendo textos do Habbo BR e efeitos (demora alguns minutos)...'
    $cfg = Get-Content (Join-Path $conv 'configuration.json.example') -Raw | ConvertFrom-Json
    $cfg.'external.variables.url' = 'https://www.habbo.com.br/gamedata/external_variables/1'
    $cfg.'convert.figure' = '0'; $cfg.'convert.furniture' = '0'; $cfg.'convert.pet' = '0'; $cfg.'convert.effect' = '1'
    [IO.File]::WriteAllText((Join-Path $conv 'configuration.json'), ($cfg | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
    Run 'npm.cmd' @('install', '--no-audit', '--no-fund') $conv
    Run 'npm.cmd' @('run', 'build') $conv
    Run 'node' @('dist/Main.js') $conv
    Copy-Item (Join-Path $conv 'assets\gamedata\ExternalTexts.json') $HotelFiles -Force
    Copy-Item (Join-Path $conv 'assets\gamedata\EffectMap.json') $HotelFiles -Force
    Copy-Tree (Join-Path $conv 'assets\bundled\effect') (Join-Path $HotelFiles 'bundled\effect')
}
Ok 'hotel-files pronta'

# ---------------------------------------------------------------- 8. client
Step 'Configurando e compilando o client Octane'
$oct = Join-Path $HotelDir 'Octane'
Run 'node' @('install.mjs', '--non-interactive', '--json-mode=jsonc', '--renderer-dir=Octane-Renderer', '--secure=off', '--skip-build',
             '--socket-url=ws://localhost:2096', '--api-base-url=http://localhost:2096',
             "--asset-url=$Site/hotel-files", "--image-library-url=$Site/hotel-files/", "--url-prefix=$Site") $oct

$cfgDir = Join-Path $oct 'public\configuration'
$clientMode = [ordered]@{
    distObfuscationEnabled = $false; secureAssetsEnabled = $false; secureApiEnabled = $false
    apiBaseUrl = 'http://localhost:2096'; plainConfigBaseUrl = ''; plainGamedataBaseUrl = ''
}
[IO.File]::WriteAllText((Join-Path $cfgDir 'client-mode.json'), ($clientMode | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))

$server = Join-Path $cfgDir 'config\server.jsonc'
Set-JsoncValue $server 'asset.url'                 (J "$Site/hotel-files")
Set-JsoncValue $server 'image.library.url'         (J "$Site/hotel-files/")
Set-JsoncValue $server 'url.prefix'                (J $Site)
Set-JsoncValue $server 'furnidata.url'             (J "`${gamedata.url}/$FurniJson`?t=%timestamp%")
Set-JsoncValue $server 'productdata.url'           (J "`${gamedata.url}/$ProductJson`?t=%timestamp%")
Set-JsoncValue $server 'furni.asset.url'           (J '${asset.url}/furniture/%libname%.nitro')
Set-JsoncValue $server 'furni.asset.icon.url'      (J '${asset.url}/icons/%libname%%param%_icon.png')
Set-JsoncValue $server 'pet.asset.url'             (J '${asset.url}/pet/%libname%.nitro')
Set-JsoncValue $server 'external.texts.url'        '["${gamedata.url}/ExternalTexts.json", "${gamedata.url}/config/UITexts.jsonc"]'
Set-JsoncValue $server 'preload.assets.urls'       '[]'
Set-JsoncValue $server 'badge.asset.grouparts.url' (J '${asset.url}/badgeparts/badgepart_%part%.png')
Set-JsoncValue $server 'habbopages.url'            (J '/client/nitro/habbopages/')
# tela de login/recepção: as imagens vêm em images/reception (Assets do Polaris), não em c_images/reception
$srvText = [IO.File]::ReadAllText($server).Replace('${asset.url}/c_images/reception/', '${images.url}/reception/')
[IO.File]::WriteAllText($server, $srvText, (New-Object Text.UTF8Encoding($false)))

$hotel = Join-Path $cfgDir 'config\hotel.jsonc'
Set-JsoncValue $hotel 'avatar.actions.url'      (J "`${gamedata.url}/$ActionsJson`?t=%timestamp%")
Set-JsoncValue $hotel 'avatar.figuredata.url'   (J "`${gamedata.url}/$FigDataJson`?t=%timestamp%")
Set-JsoncValue $hotel 'avatar.figuremap.url'    (J "`${gamedata.url}/$FigMapJson`?t=%timestamp%")
Set-JsoncValue $hotel 'avatar.effectmap.url'    (J '${gamedata.url}/EffectMap.json?t=%timestamp%')
Set-JsoncValue $hotel 'avatar.asset.url'        (J '${asset.url}/figure/%libname%.nitro')
Set-JsoncValue $hotel 'avatar.asset.effect.url' (J '${asset.url}/bundled/effect/%libname%.nitro')
Set-JsoncValue $hotel 'cursed_dragon_adoption.button.enabled' 'false'
# moeda sazonal 105 não tem ícone nos Assets; só entra na carteira se o ícone existir
if (Test-Path (Join-Path $HotelFiles 'images\wallet\105.png')) {
    Set-JsoncValue $hotel 'system.currency.types' '[-1, 0, 5, 105, 1001]'
} else {
    Set-JsoncValue $hotel 'system.currency.types' '[-1, 0, 5, 1001]'
}

Set-JsoncValue (Join-Path $cfgDir 'config\features.jsonc') 'habbicons.asset.root' (J '/client/nitro/habbicons')

# pets do catálogo Hubbly (tipos customizados) - vem do repositório do pack
$petsJson = Join-Path $HotelDir 'Pack-PortalHabbo\client-config\pets.json'
if (Test-Path $petsJson) {
    Copy-Item $petsJson (Join-Path $cfgDir 'pets.json') -Force
    Ok 'pets.json do catálogo Hubbly aplicado'
} else {
    Warn 'pets.json do pack não encontrado; os pets customizados podem aparecer errados.'
}

Run 'yarn.cmd' @('build') $oct
New-Item -ItemType Directory -Force -Path $ClientDir | Out-Null
& robocopy (Join-Path $oct 'dist') $ClientDir /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { Fail 'Falha ao copiar o dist do client.' }
$global:LASTEXITCODE = 0
Ok "Client em $ClientDir"

# ---------------------------------------------------------------- 9. CMS
Step 'Instalando o Octane CMS'
$theme = Join-Path $CmsDir 'tools\theme.ts'
$t = [IO.File]::ReadAllText($theme)
if ($t -notmatch 'normalizePath') {
    $t = $t -replace "(import type \{ Plugin \} from 'vite';)", "`$1`r`nimport { normalizePath } from 'vite';"
    $t = $t.Replace('return existsSync(own) ? own : join(base, relative);', 'return normalizePath(existsSync(own) ? own : join(base, relative));')
    [IO.File]::WriteAllText($theme, $t, (New-Object Text.UTF8Encoding($false)))
    Ok 'Correção do build no Windows aplicada (tools/theme.ts)'
}

$envFile = Join-Path $CmsDir '.env'
if (-not (Test-Path $envFile)) { Copy-Item (Join-Path $CmsDir '.env.example') $envFile }
Set-KeyValue $envFile 'ORIGIN' $Site
Set-KeyValue $envFile 'HOST' '127.0.0.1'
Set-KeyValue $envFile 'PORT' "$CmsPort"
Set-KeyValue $envFile 'DB_HOST' 'localhost'
Set-KeyValue $envFile 'DB_PORT' '3306'
Set-KeyValue $envFile 'DB_DATABASE' $DbName
Set-KeyValue $envFile 'DB_USERNAME' $script:DbUser
Set-KeyValue $envFile 'DB_PASSWORD' $script:DbPassword
Set-KeyValue $envFile 'PUBLIC_DIR' (Fwd $PublicDir)
if (-not (Get-KeyValue $envFile 'APP_KEY')) { Set-KeyValue $envFile 'APP_KEY' ('base64:' + (New-Secret 32)) }

Run 'npm.cmd' @('install', '--no-audit', '--no-fund') $CmsDir
Run 'npm.cmd' @('run', 'build') $CmsDir
Ok "CMS compilado em $CmsDir"

# ---------------------------------------------------------------- 10. atalho
Step 'Criando o atalho para ligar o hotel'
$starter = Join-Path $HotelDir 'iniciar-hotel.bat'
$batLines = @(
    '@echo off'
    'title PortalHabbo - Iniciar hotel'
    'echo.'
    'echo   PortalHabbo - ligando o hotel (Polaris + Octane CMS)'
    'echo.'
    ''
    'rem ---- MariaDB (servico do Windows)'
    'call :porta 3306 || net start MariaDB >nul 2>&1'
    'call :porta 3306 || timeout /t 3 /nobreak >nul'
    'call :porta 3306 || (echo [ERRO] O MariaDB nao esta rodando. Ligue o servico MariaDB ou abra este arquivo como administrador. & pause & exit /b 1)'
    'echo   [OK] MariaDB'
    ''
    'rem ---- Polaris'
    'call :porta 3000 && goto cms'
    'echo   ..   Ligando o Polaris (aguarde ele carregar)...'
    ('start "Polaris" /D "{0}" cmd /k java -jar "{1}"' -f $jar.DirectoryName, $jar.Name)
    ':espera_polaris'
    'timeout /t 2 /nobreak >nul'
    'call :porta 3000 || goto espera_polaris'
    ':cms'
    'echo   [OK] Polaris'
    ''
    'rem ---- Octane CMS'
    ('call :porta {0} && goto abrir' -f $CmsPort)
    'echo   ..   Ligando o Octane CMS...'
    ('start "Octane CMS" /D "{0}" cmd /k node --env-file=.env build' -f $CmsDir)
    ':espera_cms'
    'timeout /t 1 /nobreak >nul'
    ('call :porta {0} || goto espera_cms' -f $CmsPort)
    ':abrir'
    'echo   [OK] Octane CMS'
    ('start "" {0}' -f $Site)
    'exit /b 0'
    ''
    'rem ---- retorna sucesso se a porta %1 estiver escutando'
    ':porta'
    'netstat -an | findstr /r /c:":%1 .*LISTENING" >nul'
    'exit /b %errorlevel%'
)
[IO.File]::WriteAllText($starter, (($batLines -join "`r`n") + "`r`n"), (New-Object Text.ASCIIEncoding))
Remove-Item (Join-Path $HotelDir 'iniciar-hotel.ps1') -ErrorAction SilentlyContinue

# atalho na área de trabalho
try {
    $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Iniciar Hotel.lnk'
    $ws = New-Object -ComObject WScript.Shell
    $sc = $ws.CreateShortcut($lnk)
    $sc.TargetPath = $starter
    $sc.WorkingDirectory = $HotelDir
    $sc.IconLocation = 'shell32.dll,137'
    $sc.Save()
    Ok "Atalho 'Iniciar Hotel' criado na área de trabalho"
} catch { Warn 'Não consegui criar o atalho na área de trabalho.' }
Ok $starter

Write-Host ''
Write-Host '  Instalação concluída!' -ForegroundColor Green
Write-Host "  1. Para ligar o hotel:  atalho 'Iniciar Hotel' na área de trabalho ($starter)"
Write-Host "  2. Crie sua conta em    $Site  (sempre localhost, nunca 127.0.0.1)"
Write-Host "  3. Vire administrador:  $RunCmd -SetAdmin SeuNick"
Write-Host ''
}
finally { Stop-Transcript | Out-Null }
