# ORION NetControl - instalador automatico para Windows 10/11 (64 bits)
#
# Uso: doble clic en INSTALAR.bat, o desde PowerShell:
#   powershell -ExecutionPolicy Bypass -File .\instalar.ps1             # instala la ultima version publicada
#   powershell -ExecutionPolicy Bypass -File .\instalar.ps1 -Compilar   # fuerza compilar desde el codigo
#
# Que hace:
#   1. Busca la ultima version publicada en GitHub Releases, la descarga y la instala.
#   2. Si no hay ninguna publicada (o usas -Compilar): instala con winget lo necesario
#      (Visual Studio Build Tools C++, Rust, Node.js LTS), compila con construir.ps1 e instala.
#   3. Comprueba WebView2 y abre la app.

param(
    [switch]$Compilar
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest es mucho mas rapido sin barra
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo     = 'sergioparedesv/proyecto-orion-control'
$AppName  = 'ORION NetControl'
$Here     = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$Work     = Join-Path $env:LOCALAPPDATA 'orion-instalador'

function Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Yellow }
function Ok($msg)   { Write-Host "    $msg" -ForegroundColor Green }
function Info($msg) { Write-Host "    $msg" }
function Fail($msg) { Write-Host "`nERROR: $msg" -ForegroundColor Red; exit 1 }

function Test-Cmd($name) { [bool](Get-Command $name -ErrorAction SilentlyContinue) }

function Update-Path {
    # Recarga el PATH para ver lo que se acaba de instalar sin reabrir la consola.
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user    = [Environment]::GetEnvironmentVariable('Path', 'User')
    $cargo   = Join-Path $env:USERPROFILE '.cargo\bin'
    $env:Path = (@($machine, $user, $cargo) | Where-Object { $_ }) -join ';'
}

# ---------------------------------------------------------------- comprobaciones
if (-not [Environment]::Is64BitOperatingSystem) { Fail 'ORION NetControl necesita Windows de 64 bits.' }
New-Item -ItemType Directory -Force -Path $Work | Out-Null

# ---------------------------------------------------------------- WebView2
function Test-WebView2 {
    $id = '{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    $keys = @(
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\$id",
        "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$id",
        "HKCU:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$id"
    )
    foreach ($k in $keys) {
        $v = (Get-ItemProperty -Path $k -Name pv -ErrorAction SilentlyContinue).pv
        if ($v -and $v -ne '0.0.0.0') { return $true }
    }
    return $false
}

function Install-WebView2 {
    if (Test-WebView2) { Ok 'WebView2 ya esta instalado.'; return }
    Step 'Instalando Microsoft Edge WebView2 (necesario para mostrar la ventana)'
    $wv = Join-Path $Work 'MicrosoftEdgeWebview2Setup.exe'
    Invoke-WebRequest 'https://go.microsoft.com/fwlink/p/?LinkId=2124703' -OutFile $wv -UseBasicParsing
    Start-Process $wv -ArgumentList '/silent', '/install' -Wait
    if (Test-WebView2) { Ok 'WebView2 instalado.' } else { Info 'No se pudo confirmar WebView2; si la app no abre, instalalo a mano.' }
}

# ---------------------------------------------------------------- instalar un setup.exe
function Install-Setup($setup) {
    Step "Instalando $AppName"
    Info (Split-Path $setup -Leaf)
    # /S = instalacion silenciosa del instalador NSIS (para el usuario actual, sin administrador)
    $p = Start-Process $setup -ArgumentList '/S' -Wait -PassThru
    if ($p.ExitCode -ne 0) { Fail "El instalador termino con codigo $($p.ExitCode)." }
    Ok 'Instalado. Lo encuentras en el menu Inicio como "ORION NetControl".'

    $exe = Join-Path $env:LOCALAPPDATA "$AppName\orion-netcontrol.exe"
    if (Test-Path $exe) {
        Step 'Abriendo la app'
        Start-Process $exe
    }
}

# ---------------------------------------------------------------- 1. version publicada
function Get-PublishedSetup {
    Step 'Buscando la ultima version publicada en GitHub'
    try {
        $rel = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest" `
            -Headers @{ 'User-Agent' = 'orion-instalador'; 'Accept' = 'application/vnd.github+json' }
    } catch {
        Info 'No hay versiones publicadas todavia (o no hay conexion con GitHub).'
        return $null
    }
    $asset = $rel.assets | Where-Object { $_.name -like '*_x64-setup.exe' } | Select-Object -First 1
    if (-not $asset) { Info "La version $($rel.tag_name) no incluye instalador."; return $null }

    Ok "Version $($rel.tag_name): $($asset.name) ($([math]::Round($asset.size / 1MB, 1)) MB)"
    $dest = Join-Path $Work $asset.name
    Info 'Descargando...'
    Invoke-WebRequest $asset.browser_download_url -OutFile $dest -UseBasicParsing
    return $dest
}

# ---------------------------------------------------------------- 2. compilar
function Install-WithWinget($id, $label, [string[]]$extra = @()) {
    Info "Instalando $label (puede pedir permiso de administrador)..."
    $wargs = @('install', '--id', $id, '-e', '--silent',
               '--accept-package-agreements', '--accept-source-agreements') + $extra
    & winget @wargs | Out-Host
    # winget devuelve codigos distintos de 0 si ya estaba instalado; se verifica despues.
}

function Test-VCTools {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path $vswhere)) { return $false }
    $path = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    return [bool]$path
}

function Install-BuildTools {
    Step 'Instalando herramientas de compilacion (solo la primera vez, 20-40 minutos, ~6 GB)'
    if (-not (Test-Cmd 'winget')) {
        Fail ('No se encontro winget. Instala "Instalador de aplicacion" (App Installer) desde Microsoft Store ' +
              'y vuelve a ejecutar INSTALAR.bat.')
    }

    if (Test-VCTools) { Ok 'Visual Studio Build Tools (C++) ya esta instalado.' }
    else {
        Install-WithWinget 'Microsoft.VisualStudio.2022.BuildTools' 'Visual Studio Build Tools 2022 con C++' @(
            '--override', '--quiet --wait --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended')
        if (-not (Test-VCTools)) {
            Fail ('Visual Studio Build Tools no tiene "Desarrollo para el escritorio con C++". Abre "Visual Studio Installer", ' +
                  'pulsa Modificar, marca esa carga de trabajo y vuelve a ejecutar INSTALAR.bat.')
        }
        Ok 'Visual Studio Build Tools listo.'
    }

    Update-Path
    if (Test-Cmd 'cargo') { Ok 'Rust ya esta instalado.' }
    else {
        Install-WithWinget 'Rustlang.Rustup' 'Rust'
        Update-Path
        if (-not (Test-Cmd 'rustup')) { Fail 'No se pudo instalar Rust. Instalalo desde https://rustup.rs y vuelve a ejecutar.' }
    }
    if (Test-Cmd 'rustup') {
        & rustup default stable-x86_64-pc-windows-msvc | Out-Host
        if ($LASTEXITCODE -ne 0) { Fail 'No se pudo preparar el toolchain de Rust (stable-msvc).' }
    }
    Ok 'Rust listo.'

    if (Test-Cmd 'node') { Ok 'Node.js ya esta instalado.' }
    else {
        Install-WithWinget 'OpenJS.NodeJS.LTS' 'Node.js LTS'
        Update-Path
        if (-not (Test-Cmd 'node')) { Fail 'No se pudo instalar Node.js. Instalalo desde https://nodejs.org y vuelve a ejecutar.' }
    }
    Ok 'Node.js listo.'
}

function Get-BuildFolder {
    # Usa la carpeta Release donde esta este script; si no existe (por ejemplo, si se
    # descargo solo instalar.ps1), baja el repositorio completo de GitHub.
    if (Test-Path (Join-Path $Here 'construir.ps1')) { return $Here }

    Step 'Descargando el codigo fuente desde GitHub'
    $zip = Join-Path $Work 'repo.zip'
    $src = Join-Path $Work 'repo'
    Invoke-WebRequest "https://codeload.github.com/$Repo/zip/refs/heads/main" -OutFile $zip -UseBasicParsing
    if (Test-Path $src) { Remove-Item $src -Recurse -Force }
    Expand-Archive $zip -DestinationPath $src -Force | Out-Null
    $release = Get-ChildItem $src -Directory | ForEach-Object { Join-Path $_.FullName 'Release' } | Select-Object -First 1
    if (-not (Test-Path (Join-Path $release 'construir.ps1'))) { Fail 'El codigo descargado no contiene Release\construir.ps1.' }
    return $release
}

function Build-Setup {
    Install-BuildTools
    $folder = Get-BuildFolder

    # Rutas largas o con espacios/acentos dan problemas al compilar: se copia a una ruta corta.
    $build = 'C:\orion-build'
    if ($folder -match '[^\x20-\x7E]' -or $folder -match '\s' -or $folder.Length -gt 60) {
        Step "Copiando el proyecto a $build (ruta corta para compilar)"
        New-Item -ItemType Directory -Force -Path $build | Out-Null
        Copy-Item (Join-Path $folder '*') $build -Recurse -Force
        $folder = $build
    }

    Step 'Compilando la app (10-20 minutos la primera vez)'
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $folder 'construir.ps1') | Out-Host
    if ($LASTEXITCODE -ne 0) { Fail 'La compilacion fallo. Revisa el mensaje de arriba y la seccion Problemas de INSTRUCCIONES.html.' }

    $setup = Get-ChildItem (Join-Path $folder 'instaladores') -Filter '*_x64-setup.exe' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $setup) { Fail 'La compilacion termino pero no se encontro el instalador *_x64-setup.exe.' }

    if ($folder -ne $Here -and (Test-Path (Join-Path $Here 'construir.ps1'))) {
        # Deja una copia de los instaladores junto a este script para reutilizarlos en otros equipos.
        $out = Join-Path $Here 'instaladores'
        New-Item -ItemType Directory -Force -Path $out | Out-Null
        Copy-Item (Join-Path $folder 'instaladores\*') $out -Force
        Ok "Copia de los instaladores en $out"
    }
    return $setup.FullName
}

# ---------------------------------------------------------------- principal
Write-Host "ORION NetControl - instalador automatico" -ForegroundColor Cyan
Write-Host "Solo mide la red: no toca el juego ni pide cuentas." -ForegroundColor DarkGray

$setup = $null
if (-not $Compilar) { $setup = Get-PublishedSetup }
if (-not $setup) {
    if (-not $Compilar) { Info 'Se compilara la app en este equipo.' }
    $setup = Build-Setup
}

Install-WebView2
Install-Setup $setup

Step 'Listo'
Ok 'Abre ORION NetControl desde el menu Inicio, elige tu region y mira el semaforo.'
