# =============================================================
# PANÓPTICO v3.1 - Lanzador e interfaz de usuario
# Compatible: Windows PowerShell 5.1 y PowerShell 7.x
# =============================================================
# Regla de uso desde la 3.1: todo lo que cambia servicios, borra archivos
# o cierra procesos de trabajo SIMULA por defecto. Para aplicar: -Ejecutar.
#   hiber1 / hiber2 / hiber3      -> ver plan;  hiber1 -Ejecutar  -> aplicar
#   reversahiber                  -> ver plan;  reversahiber -Ejecutar
#   reversahiber -Fabrica         -> incluye servicios apagados en sesiones antiguas
#   purga / purgap                -> ver plan;  purga -Ejecutar
# ram1, ram2 y ram3 se ejecutan directo (ram3 pide confirmación).
# =============================================================

# [PROTECCIÓN] Reviso la doble carga ANTES de importar: Import-Module -Force reinicia el módulo.
if ($global:PanopticoEnv -and $global:PanopticoEnv.Loaded) {
    Write-Warning "Panóptico ya está cargado. Para recargar tras editar: `$global:PanopticoEnv = `$null; . `$PROFILE"
    return
}

# [INIT] Núcleo
$corePath = Join-Path $PSScriptRoot 'Panoptico_Core.psm1'
if (-not (Test-Path -LiteralPath $corePath)) {
    Write-Warning "Panoptico: no encuentro el núcleo en $corePath"
    return
}
Import-Module $corePath -Force

# [INIT] Configuración
try {
    $Config = Initialize-PanopticoConfig -Path (Join-Path $PSScriptRoot 'config.json')
}
catch {
    Write-Error "Panoptico: falló la carga de configuración. $($_.Exception.Message)"
    return
}

$global:PanopticoEnv = @{
    IsAdmin = $(try { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { $false })
    Version = '3.1.0'
    Loaded  = $true
}

function Test-PanAdmin {
    if (-not $global:PanopticoEnv.IsAdmin) {
        Write-Warning 'Requiere PowerShell como Administrador.'
        return $false
    }
    return $true
}

function Write-PanAvisoSimulacion {
    param([string]$Comando)
    Write-Host "`n   SIMULACIÓN: no se cambió nada. Para aplicar: $Comando -Ejecutar" -ForegroundColor Yellow
}

# =============================================================
# MEMORIA
# =============================================================

function Write-PanMemoria {
    param($Res)
    if ($null -ne $Res.LibreAntesMB -and $null -ne $Res.LibreDespuesMB) {
        Write-Host "   -> Memoria libre: $($Res.LibreAntesMB) MB → $($Res.LibreDespuesMB) MB" -ForegroundColor Green
    }
}

function ram1 {
    Write-Host "`n[RAM-1] Cierre de procesos de fondo (Ram1_Targets)..." -ForegroundColor Cyan
    $res = Invoke-MemoryOptimization -Level 1
    if ($res.Killed) { Write-Host "   Cerrados: $($res.Killed -join ', ')" -ForegroundColor DarkGray }
    else { Write-Host "   Ninguno de la lista estaba corriendo." -ForegroundColor DarkGray }
    Write-Host "   -> Working set de procesos cerrados: $($res.FreedMB) MB" -ForegroundColor Green
    Write-PanMemoria $res
}

function ram2 {
    if (-not (Test-PanAdmin)) { return }
    Write-Host "`n[RAM-2] Recorte de working set (sin cerrar apps)..." -ForegroundColor Cyan
    $res = Invoke-MemoryOptimization -Level 2
    Write-Host "   Procesos recortados: $($res.Recortados)" -ForegroundColor DarkGray
    Write-Host "   -> Working set movido a espera/paginación: $($res.FreedMB) MB" -ForegroundColor Green
    Write-PanMemoria $res
    # Aviso honesto: la cifra no es memoria ganada; las apps la recargan del disco al usarse.
    Write-Host "   Nota: las apps recargan esas páginas al usarse. Útil antes de una carga pesada, no como rutina." -ForegroundColor DarkGray
}

function ram3 {
    if (-not (Test-PanAdmin)) { return }
    Write-Host "`n[RAM-3] Modo profundo: cierre de apps + recorte..." -ForegroundColor Magenta

    $objetivos = @(Get-Ram3Objetivos)
    if ($objetivos.Count -gt 0) {
        Write-Host "`n[!] Se cerrarán (la lista VIP queda fuera):" -ForegroundColor Yellow
        foreach ($o in $objetivos) {
            Write-Host ("    - {0,-18} {1,3} proceso(s)  {2,8} MB" -f $o.Nombre, $o.Procesos, $o.MB) -ForegroundColor Yellow
        }
        $confirm = Read-Host "`n¿Autoriza el cierre? Se pierde lo no guardado en esas apps (s/N)"
        if ($confirm -notmatch '^[sS]') {
            Write-Host "   Cancelado. Para recortar sin cerrar nada use 'ram2'." -ForegroundColor DarkGray
            return
        }
    }
    else {
        Write-Host "   Ninguna app de Ram3_Aggressive está abierta; solo recorto." -ForegroundColor DarkGray
    }

    $res = Invoke-MemoryOptimization -Level 3
    if ($res.Killed) { Write-Host "   Cerrados: $($res.Killed -join ', ')" -ForegroundColor DarkGray }
    Write-Host "   Procesos recortados: $($res.Recortados)" -ForegroundColor DarkGray
    Write-Host "   -> Reducción de working set: $($res.FreedMB) MB" -ForegroundColor Green
    Write-PanMemoria $res
}

# =============================================================
# SERVICIOS
# =============================================================

function Invoke-HibernationPhase {
    param($PhaseName, $TargetList, [switch]$Ejecutar, [string]$Comando)

    if ($Ejecutar -and -not (Test-PanAdmin)) { return }
    $modo = if ($Ejecutar) { 'EJECUCIÓN' } else { 'SIMULACIÓN' }
    Write-Host "`n[HIBER] Fase: $PhaseName ($modo)" -ForegroundColor Yellow

    foreach ($item in @($TargetList)) {
        if (-not $item) { continue }
        $res = Invoke-ServiceAction -Target $item -Action Hibernate -Ejecutar:$Ejecutar
        switch ($res.Status) {
            'Success'   { Write-Host "   [✓] $($item.Name): $($res.Message)" -ForegroundColor Green }
            'Simulated' { Write-Host "   [~] $($item.Name): $($res.Message)" -ForegroundColor Cyan }
            'Skipped'   { Write-Host "   [-] $($item.Name): $($res.Message)" -ForegroundColor DarkGray }
            default     { Write-Host "   [x] $($item.Name): $($res.Message)" -ForegroundColor Red }
        }
    }
    if (-not $Ejecutar) { Write-PanAvisoSimulacion $Comando }
}

function hiber1 { param([switch]$Ejecutar) Invoke-HibernationPhase 'Telemetría' $Config.Hibernation.Level1_Telemetry -Ejecutar:$Ejecutar -Comando 'hiber1' }
function hiber2 { param([switch]$Ejecutar) Invoke-HibernationPhase 'Auxiliar (OEM)' $Config.Hibernation.Level2_Auxiliary -Ejecutar:$Ejecutar -Comando 'hiber2' }
function hiber3 { param([switch]$Ejecutar) Invoke-HibernationPhase 'Deep Work' $Config.Hibernation.Level3_DeepWork -Ejecutar:$Ejecutar -Comando 'hiber3' }

function reversahiber {
    param(
        [switch]$Ejecutar,
        [switch]$Fabrica,
        [string[]]$Nombre
    )

    if ($Ejecutar -and -not (Test-PanAdmin)) { return }
    $modo = if ($Ejecutar) { 'EJECUCIÓN' } else { 'SIMULACIÓN' }
    Write-Host "`n[REVERSA] Restauración de servicios ($modo)" -ForegroundColor Cyan

    $plan = @(Restore-PanopticoSnapshot -Ejecutar:$Ejecutar -Fabrica:$Fabrica -Nombre $Nombre)

    if ($plan.Count -eq 0) {
        Write-Host '   [i] No hay nada que restaurar.' -ForegroundColor DarkGray
        if (-not $Fabrica) {
            Write-Host "   Si hay servicios apagados por versiones anteriores, pruebe: reversahiber -Fabrica" -ForegroundColor DarkGray
        }
        return
    }

    foreach ($p in $plan) {
        $color = switch ($p.Status) { 'Success' { 'Green' } 'Simulated' { 'Cyan' } default { 'Red' } }
        $marca = switch ($p.Status) { 'Success' { '[✓]' } 'Simulated' { '[~]' } default { '[x]' } }
        Write-Host ("   {0} {1,-28} {2,-9} {3}" -f $marca, $p.Nombre, $p.Origen, $p.Message) -ForegroundColor $color
    }

    if (-not $Ejecutar) {
        $sufijo = ''
        if ($Fabrica) { $sufijo += ' -Fabrica' }
        if ($Nombre) { $sufijo += " -Nombre $($Nombre -join ',')" }
        Write-PanAvisoSimulacion "reversahiber$sufijo"
    }
    else {
        $ok = @($plan | Where-Object Status -eq 'Success').Count
        Write-Host "`n   Restaurados: $ok de $($plan.Count). Registro: panoptico_cambios.csv" -ForegroundColor Cyan
    }
}

function panestado {
    # Solo lectura: lo que Panóptico gestiona, cómo está hoy y cómo viene de fábrica.
    Write-Host "`n[ESTADO] Servicios gestionados por Panóptico" -ForegroundColor Cyan
    # Paso la tabla a texto: un Format-Table dentro de una función a veces no se pinta si la consola ya mostró otra cosa.
    Get-PanopticoServicios | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
    Write-Host "   Actual 'disabled' sin Snapshot = apagado por una versión anterior. Se recupera con: reversahiber -Fabrica" -ForegroundColor DarkGray
}

# =============================================================
# MONITOR
# =============================================================

function top {
    Clear-Host

    Write-Host "╔════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║" -NoNewline -ForegroundColor Cyan
    Write-Host "  PANÓPTICO v$($global:PanopticoEnv.Version) - MONITOR DE RECURSOS EN TIEMPO REAL     " -NoNewline -ForegroundColor White -BackgroundColor DarkBlue
    Write-Host "║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    $os = Get-CimInstance Win32_OperatingSystem
    $freeGB = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
    $totalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    $usedGB = [math]::Round($totalGB - $freeGB, 2)
    $freePercent = [math]::Round(($freeGB / $totalGB) * 100, 1)

    $barLength = 10
    $filledBars = [math]::Floor(($usedGB / $totalGB) * $barLength)
    $emptyBars = $barLength - $filledBars
    $ramBar = ("#" * $filledBars) + ("-" * $emptyBars)

    Write-Host "`n┌─ MEMORIA RAM ─────────────────────────────────────────────┐" -ForegroundColor Yellow
    Write-Host "│ TOTAL    : " -NoNewline -ForegroundColor Gray
    Write-Host "$totalGB GB" -ForegroundColor White
    Write-Host "│ EN USO   : " -NoNewline -ForegroundColor Gray
    Write-Host "$usedGB GB" -ForegroundColor White
    Write-Host "│ LIBRE    : " -NoNewline -ForegroundColor Gray
    Write-Host "$freeGB GB ($freePercent%)" -ForegroundColor Green
    Write-Host "│ VISUAL   : [" -NoNewline -ForegroundColor Gray
    Write-Host "$ramBar" -NoNewline -ForegroundColor $(if ($freePercent -lt 20) { "Red" } elseif ($freePercent -lt 40) { "Yellow" } else { "Green" })
    Write-Host "]" -ForegroundColor Gray
    Write-Host "└───────────────────────────────────────────────────────────┘" -ForegroundColor Yellow

    Write-Host "`n┌─ TOP 5 PROCESOS ──────────────────────────────────────────┐" -ForegroundColor Cyan
    Write-Host "│ " -NoNewline -ForegroundColor Cyan
    Write-Host "PROCESO" -NoNewline -ForegroundColor White
    Write-Host "                 " -NoNewline
    Write-Host "RAM (MB)" -NoNewline -ForegroundColor White
    Write-Host "                          │" -ForegroundColor Cyan
    Write-Host "├───────────────────────────────────────────────────────────┤" -ForegroundColor Cyan

    $topProcs = Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 5
    foreach ($proc in $topProcs) {
        $name = $proc.ProcessName.PadRight(30).Substring(0, 30)
        $ramMB = [math]::Round($proc.WorkingSet64 / 1MB, 1)
        Write-Host "│ " -NoNewline -ForegroundColor Cyan
        Write-Host "$name" -NoNewline -ForegroundColor Gray
        Write-Host "$ramMB".PadLeft(8) -NoNewline -ForegroundColor White
        Write-Host "                    │" -ForegroundColor Cyan
    }
    Write-Host "└───────────────────────────────────────────────────────────┘" -ForegroundColor Cyan

    Write-Host "`n┌─ GPU ─────────────────────────────────────────────────────┐" -ForegroundColor Yellow
    $gpuDetected = $false

    if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
        try {
            $nvsmiRaw = & nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu,name --format=csv,noheader,nounits 2>&1
            $validLines = $nvsmiRaw | Where-Object {
                $_ -is [string] -and
                $_ -notmatch '^(ERROR|Failed|Unable|\s*$)' -and
                $_ -match '^\d+\s*,.*\d+\s*,.*\d+\s*,.*\d+'
            }
            foreach ($line in $validLines) {
                $parts = $line -split ',' | ForEach-Object { $_.Trim() }
                if ($parts.Count -ge 5) {
                    $u = $parts[0] -as [int]
                    $mU = $parts[1] -as [int]
                    $mT = $parts[2] -as [int]
                    $t = $parts[3] -as [int]
                    $name = $parts[4..($parts.Count - 1)] -join ','
                    if ($null -ne $mT -and $mT -gt 0) {
                        $pct = [math]::Round(($mU / $mT) * 100, 1)
                        $tempColor = if ($t -gt 75) { "Red" } elseif ($t -gt 65) { "Yellow" } else { "Green" }
                        Write-Host "│ MODELO    : " -NoNewline -ForegroundColor Gray
                        Write-Host "$name" -ForegroundColor Cyan
                        if ($null -ne $u -and $u -ge 0) {
                            Write-Host "│ NÚCLEO    : " -NoNewline -ForegroundColor Gray
                            $coreColor = if ($u -gt 80) { "Red" } elseif ($u -gt 50) { "Yellow" } else { "Green" }
                            Write-Host "$u%" -ForegroundColor $coreColor
                        }
                        Write-Host "│ VRAM      : " -NoNewline -ForegroundColor Gray
                        Write-Host "$mU / $mT MB ($pct%)" -ForegroundColor White
                        Write-Host "│ TEMP      : " -NoNewline -ForegroundColor Gray
                        if ($t -gt 0) { Write-Host "$t°C" -ForegroundColor $tempColor }
                        else { Write-Host "N/A" -ForegroundColor DarkGray }
                        $gpuDetected = $true
                    }
                }
            }
        }
        catch { }
    }

    if (-not $gpuDetected) {
        try {
            $gpu = Get-CimInstance Win32_VideoController -ErrorAction Stop |
            Where-Object { $_.Name -notmatch "Remote|Virtual|Basic" } |
            Select-Object -First 1
            if ($gpu) {
                $vramGB = if ($gpu.AdapterRAM -gt 0) { [math]::Round($gpu.AdapterRAM / 1GB, 1) } else { "N/A" }
                Write-Host "│ FABRICANTE: " -NoNewline -ForegroundColor Gray
                Write-Host "$($gpu.Name)" -ForegroundColor Cyan
                Write-Host "│ VRAM      : " -NoNewline -ForegroundColor Gray
                Write-Host "$vramGB GB" -ForegroundColor White
                Write-Host "│ DRIVER    : " -NoNewline -ForegroundColor Gray
                Write-Host "$($gpu.DriverVersion)" -ForegroundColor DarkGray
                $gpuDetected = $true
            }
        }
        catch { }
    }

    if (-not $gpuDetected) {
        Write-Host "│ ESTADO    : " -NoNewline -ForegroundColor Gray
        Write-Host "GPU no detectada o drivers incompatibles" -ForegroundColor Red
    }
    Write-Host "└───────────────────────────────────────────────────────────┘" -ForegroundColor Yellow
}

function pan {
    Clear-Host
    Write-Host "╔═══════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║" -NoNewline -ForegroundColor Cyan
    Write-Host "  PANÓPTICO v$($global:PanopticoEnv.Version) - ESTACIÓN DE CONTROL                   " -NoNewline -ForegroundColor White -BackgroundColor DarkBlue
    Write-Host "║" -ForegroundColor Cyan
    Write-Host "╚═══════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    Write-Host "`n┌─ MEMORIA ─────────────────────────────────────────────────┐" -ForegroundColor Yellow
    Write-Host "│ ram1          │ Cierra procesos de fondo                  │" -ForegroundColor Gray
    Write-Host "│ ram2          │ Recorta working set (Admin)               │" -ForegroundColor Gray
    Write-Host "│ ram3          │ Cierra apps + recorta (Admin, confirma)   │" -ForegroundColor Gray
    Write-Host "└───────────────────────────────────────────────────────────┘" -ForegroundColor Yellow

    Write-Host "`n┌─ SERVICIOS (simulan; aplicar con -Ejecutar) ──────────────┐" -ForegroundColor Cyan
    Write-Host "│ hiber1        │ Telemetría                                │" -ForegroundColor Gray
    Write-Host "│ hiber2        │ Auxiliares OEM                            │" -ForegroundColor Gray
    Write-Host "│ hiber3        │ Modo enfoque                              │" -ForegroundColor Gray
    Write-Host "│ reversahiber  │ Restaura (-Fabrica: sesiones antiguas)    │" -ForegroundColor Gray
    Write-Host "│ panestado     │ Estado actual vs fábrica (solo lectura)   │" -ForegroundColor Gray
    Write-Host "└───────────────────────────────────────────────────────────┘" -ForegroundColor Cyan

    Write-Host "`n┌─ MONITOREO ───────────────────────────────────────────────┐" -ForegroundColor Magenta
    Write-Host "│ top           │ Monitor de recursos                       │" -ForegroundColor Gray
    Write-Host "│ focalizar     │ Apps VIP (no se cierran ni recortan)      │" -ForegroundColor Gray
    Write-Host "└───────────────────────────────────────────────────────────┘" -ForegroundColor Magenta

    Write-Host "`n┌─ LIMPIEZA (simulan; aplicar con -Ejecutar) ───────────────┐" -ForegroundColor DarkYellow
    Write-Host "│ purga         │ DNS, temporales >1 día, WER, logs Ollama  │" -ForegroundColor Gray
    Write-Host "│ purgap        │ Kernels Jupyter, runtime, pip, conda      │" -ForegroundColor Gray
    Write-Host "└───────────────────────────────────────────────────────────┘" -ForegroundColor DarkYellow

    Write-Host "`n┌─ ATAJOS ──────────────────────────────────────────────────┐" -ForegroundColor Green
    Write-Host "│ e             │ Abrir Explorador aquí                     │" -ForegroundColor Gray
    Write-Host "│ ex            │ Salir de la terminal                      │" -ForegroundColor Gray
    Write-Host "│ lab           │ Jupyter Lab con registro de sesión        │" -ForegroundColor Gray
    Write-Host "└───────────────────────────────────────────────────────────┘" -ForegroundColor Green
    Write-Host ""
}

function focalizar {
    while ($true) {
        Clear-Host
        Write-Host "`n[FOCALIZAR] APPS VIP" -ForegroundColor Cyan
        Write-Host "----------------------------------------------" -ForegroundColor DarkGray

        $vips = @($Config.Focalizar.VipProcesses | Where-Object { $_ })
        if ($vips.Count -gt 0) {
            Write-Host "Protegidas: no se cierran en ram1/ram3 ni se recortan en ram2/ram3:"
            $i = 1
            foreach ($vip in $vips) {
                Write-Host "   [$i] $vip" -ForegroundColor Yellow
                $i++
            }
        }
        else {
            Write-Host "   (Lista vacía)" -ForegroundColor Red
        }

        Write-Host "`n[OPCIONES]" -ForegroundColor White
        Write-Host " A - Agregar proceso" -ForegroundColor Green
        Write-Host " R - Remover proceso" -ForegroundColor Red
        Write-Host " X - Volver" -ForegroundColor Gray

        $choice = Read-Host "`nSeleccione una opción"
        switch ($choice.ToUpper()) {
            "A" {
                $newProc = (Read-Host "Nombre del proceso (sin .exe)").Trim()
                if (-not [string]::IsNullOrWhiteSpace($newProc)) {
                    if ($vips -contains $newProc) {
                        Write-Warning "El proceso ya está en la lista."
                    }
                    else {
                        # @() siempre: con un solo elemento PowerShell lo vuelve texto y "+=" concatenaría letras.
                        $Config.Focalizar.VipProcesses = @($vips) + $newProc
                        if (Save-PanopticoConfig) { Write-Host "   [+] Agregado: $newProc" -ForegroundColor Green }
                    }
                }
            }
            "R" {
                $remProc = (Read-Host "Nombre del proceso a remover").Trim()
                if ($vips -contains $remProc) {
                    $Config.Focalizar.VipProcesses = @($vips | Where-Object { $_ -ne $remProc })
                    if (Save-PanopticoConfig) { Write-Host "   [-] Removido: $remProc" -ForegroundColor Green }
                }
                else {
                    Write-Warning "Proceso no encontrado en la lista."
                }
            }
            "X" { return }
            default { }
        }
        Start-Sleep -Milliseconds 700
    }
}

# =============================================================
# LIMPIEZA
# =============================================================

function Get-PanTamanoMB {
    param($Archivos)
    $suma = ($Archivos | Measure-Object -Property Length -Sum).Sum
    if (-not $suma) { return 0 }
    return [math]::Round($suma / 1MB, 1)
}

function purga {
    param(
        [switch]$Ejecutar,
        [int]$Dias = 1
    )

    Write-Host "`n╔════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║" -NoNewline -ForegroundColor Cyan
    Write-Host "  PURGA SISTEMA OPERATIVO                                   " -NoNewline -ForegroundColor White -BackgroundColor DarkCyan
    Write-Host "║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    # Solo toco lo que tiene más de $Dias día(s): un instalador en curso (Office, Windows Update)
    # usa %TEMP% y borrarle archivos a mitad lo rompe.
    $limite = (Get-Date).AddDays(-$Dias)

    Write-Host "`n [→] Caché DNS" -ForegroundColor Yellow
    if ($Ejecutar) {
        ipconfig /flushdns > $null 2>&1
        Write-Host "     ✓ Vaciada" -ForegroundColor Green
    }
    else {
        Write-Host "     ~ Se vaciaría" -ForegroundColor Cyan
    }

    Write-Host " [→] Temporales con más de $Dias día(s)" -ForegroundColor Yellow
    $rutas = @($env:TEMP)
    if ($env:SystemRoot) { $rutas += (Join-Path $env:SystemRoot 'Temp') }
    foreach ($ruta in $rutas) {
        if (-not $ruta -or -not (Test-Path -LiteralPath $ruta)) { continue }
        $archivos = @(Get-ChildItem -LiteralPath $ruta -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt $limite })
        $mb = Get-PanTamanoMB $archivos

        if (-not $Ejecutar) {
            Write-Host "     ~ $ruta : $($archivos.Count) archivos, $mb MB" -ForegroundColor Cyan
            continue
        }

        $borrados = 0; $enUso = 0; $bytes = 0
        foreach ($a in $archivos) {
            try {
                Remove-Item -LiteralPath $a.FullName -Force -ErrorAction Stop
                $borrados++; $bytes += $a.Length
            }
            catch { $enUso++ }
        }
        # Carpetas vacías y antiguas, de la más profunda a la más alta.
        Get-ChildItem -LiteralPath $ruta -Recurse -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $limite } |
        Sort-Object { $_.FullName.Length } -Descending |
        ForEach-Object {
            if (-not (Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue)) {
                Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
            }
        }
        Write-Host "     ✓ $ruta : $borrados borrados ($([math]::Round($bytes / 1MB, 1)) MB), $enUso en uso" -ForegroundColor Green
    }

    # Revisar: Ollama en Windows deja sus logs en %LOCALAPPDATA%\Ollama (no en %TEMP%).
    # Conservo app.log, server.log y los 3 rotados más recientes.
    Write-Host " [→] Logs de Ollama" -ForegroundColor Yellow
    $dirOllama = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Ollama' } else { $null }
    if ($dirOllama -and (Test-Path -LiteralPath $dirOllama)) {
        $viejos = @(Get-ChildItem -LiteralPath $dirOllama -Filter '*.log' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notin @('app.log', 'server.log') } |
            Sort-Object LastWriteTime -Descending |
            Select-Object -Skip 3)
        if ($viejos.Count -eq 0) {
            Write-Host "     - Nada que rotar" -ForegroundColor DarkGray
        }
        elseif ($Ejecutar) {
            $viejos | Remove-Item -Force -ErrorAction SilentlyContinue
            Write-Host "     ✓ $($viejos.Count) logs antiguos" -ForegroundColor Green
        }
        else {
            Write-Host "     ~ $($viejos.Count) logs antiguos ($(Get-PanTamanoMB $viejos) MB)" -ForegroundColor Cyan
        }
    }
    else {
        Write-Host "     - Carpeta no encontrada" -ForegroundColor DarkGray
    }

    Write-Host " [→] Reportes archivados de Windows (WER)" -ForegroundColor Yellow
    $werPath = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\WER\ReportArchive' } else { $null }
    if ($werPath -and (Test-Path -LiteralPath $werPath)) {
        $items = @(Get-ChildItem -LiteralPath $werPath -Force -ErrorAction SilentlyContinue)
        if ($Ejecutar) {
            $items | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "     ✓ $($items.Count) reportes" -ForegroundColor Green
        }
        else {
            Write-Host "     ~ $($items.Count) reportes" -ForegroundColor Cyan
        }
    }
    else {
        Write-Host "     - Sin reportes" -ForegroundColor DarkGray
    }

    if ($Ejecutar) { Write-Host "`n✓ Sistema purgado" -ForegroundColor Cyan }
    else { Write-PanAvisoSimulacion 'purga' }
}

function purgap {
    param([switch]$Ejecutar)

    Write-Host "`n╔════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║" -NoNewline -ForegroundColor Cyan
    Write-Host "  PURGA ENTORNO TRABAJO PROFUNDO                            " -NoNewline -ForegroundColor White -BackgroundColor DarkMagenta
    Write-Host "║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    Write-Host "`n [→] Kernels Jupyter" -ForegroundColor Yellow
    $kernels = @(Get-CimInstance Win32_Process -Filter "Name='python.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like "*ipykernel*" })
    if ($kernels.Count -eq 0) {
        Write-Host "     - Sin kernels activos" -ForegroundColor DarkGray
    }
    elseif ($Ejecutar) {
        $kernels | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Write-Host "     ✓ $($kernels.Count) kernels cerrados" -ForegroundColor Green
    }
    else {
        Write-Host "     ~ Se cerrarían $($kernels.Count) kernels (se pierden sus variables en memoria)" -ForegroundColor Cyan
    }

    Write-Host " [→] Jupyter runtime (>24 h)" -ForegroundColor Yellow
    $jPath = if ($env:APPDATA) { Join-Path $env:APPDATA 'jupyter\runtime' } else { $null }
    if ($jPath -and (Test-Path -LiteralPath $jPath)) {
        $garbage = @(Get-ChildItem -LiteralPath $jPath -Filter *.json -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt (Get-Date).AddHours(-24) })
        if ($garbage.Count -eq 0) {
            Write-Host "     - Nada antiguo" -ForegroundColor DarkGray
        }
        elseif ($Ejecutar) {
            $garbage | Remove-Item -Force -ErrorAction SilentlyContinue
            Write-Host "     ✓ $($garbage.Count) archivos" -ForegroundColor Green
        }
        else {
            Write-Host "     ~ $($garbage.Count) archivos" -ForegroundColor Cyan
        }
    }
    else {
        Write-Host "     - Carpeta no encontrada" -ForegroundColor DarkGray
    }

    # python -m pip: uso el pip del Python activo y no un pip.exe suelto de otro entorno.
    Write-Host " [→] Caché pip" -ForegroundColor Yellow
    if (Get-Command python -ErrorAction SilentlyContinue) {
        if ($Ejecutar) {
            & python -m pip cache purge 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) { Write-Host "     ✓ Purgada" -ForegroundColor Green }
            else { Write-Host "     x pip devolvió código $LASTEXITCODE" -ForegroundColor Red }
        }
        else {
            $dir = & python -m pip cache dir 2>$null
            Write-Host "     ~ Se purgaría: $dir" -ForegroundColor Cyan
        }
    }
    else {
        Write-Host "     - python no está en PATH" -ForegroundColor DarkGray
    }

    # conda en un Job: el Job es otro proceso sin el hook de conda, así que le paso la ruta al .exe.
    Write-Host " [→] Conda clean" -ForegroundColor Yellow
    $condaExe = Resolve-PanopticoRuta $Config.Paths.CondaHookApp (Join-Path $HOME 'anaconda3\Scripts\conda.exe')
    if (Test-Path -LiteralPath $condaExe) {
        if ($Ejecutar) {
            $job = Start-Job -ScriptBlock { param($exe) & $exe clean --index-cache --tarballs -y } -ArgumentList $condaExe
            Write-Host "     ✓ Job $($job.Id) iniciado. Resultado: Receive-Job -Id $($job.Id) -Wait" -ForegroundColor Green
        }
        else {
            Write-Host "     ~ Se ejecutaría: conda clean --index-cache --tarballs -y" -ForegroundColor Cyan
        }
    }
    else {
        Write-Host "     - conda.exe no encontrado en $condaExe" -ForegroundColor DarkGray
    }

    if ($Ejecutar) { Write-Host "`n✓ Entorno limpiado" -ForegroundColor Cyan }
    else { Write-PanAvisoSimulacion 'purgap' }
}

# =============================================================
# JUPYTER Y ATAJOS
# =============================================================

function lab {
    if (-not (Get-Command jupyter -ErrorAction SilentlyContinue)) {
        Write-Host "`nJupyter Lab no está instalado o no está en PATH." -ForegroundColor Yellow
        Write-Host "Instalar con: " -NoNewline -ForegroundColor Gray
        Write-Host "conda install -c conda-forge jupyterlab" -ForegroundColor Cyan
        return
    }

    $logPath = Join-Path $HOME 'Documents\.session_logs.txt'
    $startTime = Get-Date

    Write-Host "`n╔════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║" -NoNewline -ForegroundColor Cyan
    Write-Host "  INICIANDO JUPYTER LAB                                     " -NoNewline -ForegroundColor White -BackgroundColor DarkBlue
    Write-Host "║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    Add-Content -Path $logPath -Value "[$(Get-Date -Format 'yyyy-MM-dd HH:mm')] Jupyter Lab - Inicio" -Encoding UTF8

    try {
        & jupyter lab
    }
    catch {
        Write-Host "Error al iniciar Jupyter Lab: $_" -ForegroundColor Red
        return
    }

    $duration = (Get-Date) - $startTime
    $hours = [math]::Floor($duration.TotalHours)
    $minutes = $duration.Minutes
    Add-Content -Path $logPath -Value "[$(Get-Date -Format 'yyyy-MM-dd HH:mm')] Jupyter Lab - Fin (Duración: ${hours}h ${minutes}m)" -Encoding UTF8
    Write-Host "`nSesión registrada en: $logPath" -ForegroundColor Green
}

function e { explorer . }
function ex { exit }

Write-Host "`n>>> PANÓPTICO $($global:PanopticoEnv.Version) CARGADO. Escribe 'pan' para el menú." -ForegroundColor Green
if ($global:PanopticoEnv.IsAdmin) { Write-Host "    [MODO ADMINISTRADOR]" -ForegroundColor Red }
