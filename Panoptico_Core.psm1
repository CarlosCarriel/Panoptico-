# =============================================================
# PANÓPTICO CORE v3.1 - Motor de optimización
# Compatible: Windows PowerShell 5.1 y PowerShell 7.x
# =============================================================
# Qué cambia respecto a 3.0 (detalle en CAMBIOS_v3.1.csv):
#  - El estado original de cada servicio o tarea se guarda en disco
#    (panoptico_estado.json), no en memoria: sobrevive a cerrar la consola.
#  - Hibernar usa por defecto inicio Manual (demand); Disabled solo si el
#    ítem de config.json lo pide con "Modo": "disabled".
#  - Toda acción sobre servicios y tareas simula salvo que se pase -Ejecutar.
#  - Cada cambio real queda en panoptico_cambios.csv (; y BOM, para Excel).
#  - ram3 respeta la lista VIP y ya no recorta procesos excluidos.
# =============================================================

# [ESTADO] Solo vive aquí lo que es de la sesión; lo persistente va a disco.
$script:State = @{
    Config       = $null
    ConfigPath   = $null
    EstadoPath   = $null
    RegistroPath = $null
    SessionID    = [Guid]::NewGuid().ToString()
}

# Modos que acepta sc.exe config ... start= <modo>
$script:ModosValidos = @('auto', 'delayed-auto', 'demand', 'disabled')

# Excel en configuración regional chilena necesita BOM; en PS 7 hay que pedirlo explícito.
$script:CsvEncoding = if ($PSVersionTable.PSVersion.Major -ge 6) { 'utf8BOM' } else { 'UTF8' }

# [INVOCACIÓN NATIVA] EmptyWorkingSet para ram2/ram3
if (-not ([System.Management.Automation.PSTypeName]'WinAPI.Memory').Type) {
    $signature = @"
using System;
using System.Runtime.InteropServices;
namespace WinAPI {
    public static class Memory {
        [DllImport("psapi.dll", SetLastError=true)]
        public static extern bool EmptyWorkingSet(IntPtr hProcess);
    }
}
"@
    try {
        Add-Type -TypeDefinition $signature -ErrorAction Stop
    }
    catch {
        Write-Warning "PanCore: No se pudo cargar WinAPI.Memory. ram2/ram3 no podrán recortar memoria."
    }
}

# =============================================================
# CONFIGURACIÓN Y RUTAS
# =============================================================

function Resolve-PanopticoRuta {
    param(
        [string]$Valor,
        [string]$PorDefecto
    )
    # Sustituyo $HOME a mano en vez de usar ExpandString: no quiero que un JSON editado pueda ejecutar código.
    if ([string]::IsNullOrWhiteSpace($Valor)) { return $PorDefecto }
    return $Valor.Replace('$HOME', $HOME)
}

function Add-PanopticoDefault {
    param($Objeto, [string]$Propiedad, $Valor)
    # Completo claves nuevas sin romper un config.json de la versión 3.0.
    if ($null -eq $Objeto) { return }
    if (-not $Objeto.PSObject.Properties[$Propiedad]) {
        $Objeto | Add-Member -NotePropertyName $Propiedad -NotePropertyValue $Valor
    }
}

function Initialize-PanopticoConfig {
    param([string]$Path = (Join-Path $PSScriptRoot 'config.json'))

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Configuración no encontrada en $Path"
    }

    try {
        $content = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        $cfg = $content | ConvertFrom-Json
    }
    catch {
        throw "Error al parsear config.json: $($_.Exception.Message)"
    }

    foreach ($section in @('Settings', 'Optimization', 'Hibernation', 'Focalizar')) {
        if (-not $cfg.$section) {
            throw "config.json inválido: falta sección obligatoria '$section'"
        }
    }
    if (-not $cfg.Optimization.Ram1_Targets) {
        throw "config.json inválido: falta 'Optimization.Ram1_Targets'"
    }

    Add-PanopticoDefault $cfg 'Paths' ([pscustomobject]@{})
    Add-PanopticoDefault $cfg 'Security' ([pscustomobject]@{ VitalServices = @(); EdrExclusions = @() })
    Add-PanopticoDefault $cfg 'Restauracion' ([pscustomobject]@{ ValoresFabrica = [pscustomobject]@{} })
    Add-PanopticoDefault $cfg.Settings 'ModoHibernacion' 'demand'

    $base = Split-Path -Parent $Path
    $script:State.Config = $cfg
    $script:State.ConfigPath = $Path
    $script:State.EstadoPath = Resolve-PanopticoRuta $cfg.Paths.Estado (Join-Path $base 'panoptico_estado.json')
    $script:State.RegistroPath = Resolve-PanopticoRuta $cfg.Paths.Registro (Join-Path $base 'panoptico_cambios.csv')

    return $cfg
}

function Save-PanopticoConfig {
    param([string]$Path = $script:State.ConfigPath)

    if (-not $script:State.Config) { throw "No hay configuración cargada para guardar." }
    if (-not $Path) { $Path = Join-Path $PSScriptRoot 'config.json' }

    try {
        # Respaldo antes de escribir: focalizar edita este archivo y no quiero perder la versión anterior.
        if (Test-Path -LiteralPath $Path) {
            Copy-Item -LiteralPath $Path -Destination "$Path.bak" -Force
        }
        $tmp = "$Path.tmp"
        $script:State.Config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $tmp -Encoding UTF8
        Move-Item -LiteralPath $tmp -Destination $Path -Force
        return $true
    }
    catch {
        throw "Error al guardar config.json: $($_.Exception.Message)"
    }
}

# =============================================================
# ESTADO PERSISTENTE Y REGISTRO
# =============================================================

function Read-PanopticoEstado {
    $tabla = @{}
    $ruta = $script:State.EstadoPath
    if (-not $ruta -or -not (Test-Path -LiteralPath $ruta)) { return $tabla }

    try {
        $json = Get-Content -LiteralPath $ruta -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        # Si el archivo está ilegible no lo piso: lo aparto para revisarlo y sigo con estado vacío.
        $copia = "$ruta.ilegible_$(Get-Date -Format 'yyyyMMdd_HHmmss')"
        Copy-Item -LiteralPath $ruta -Destination $copia -Force
        Write-Warning "PanCore: estado ilegible; lo copié en $copia"
        return $tabla
    }

    if ($json -and $json.Entradas) {
        foreach ($p in $json.Entradas.PSObject.Properties) {
            $tabla[$p.Name] = $p.Value
        }
    }
    return $tabla
}

function Write-PanopticoEstado {
    param([hashtable]$Tabla)

    $ruta = $script:State.EstadoPath
    $dir = Split-Path -Parent $ruta
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $ordenado = [ordered]@{}
    foreach ($k in ($Tabla.Keys | Sort-Object)) { $ordenado[$k] = $Tabla[$k] }
    $doc = [ordered]@{
        Version     = '3.1'
        Actualizado = (Get-Date).ToString('s')
        Entradas    = $ordenado
    }

    # Escribo a un temporal y luego reemplazo: si se corta a mitad, el estado anterior queda intacto.
    $tmp = "$ruta.tmp"
    $doc | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $ruta -Force
}

function Write-PanopticoRegistro {
    param(
        [string]$Accion,
        [string]$Tipo,
        [string]$Objetivo,
        [string]$Antes,
        [string]$Despues,
        [string]$Resultado,
        [string]$Detalle
    )
    try {
        $fila = [pscustomobject]@{
            Fecha     = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            Sesion    = $script:State.SessionID.Substring(0, 8)
            Accion    = $Accion
            Tipo      = $Tipo
            Objetivo  = $Objetivo
            Antes     = $Antes
            Despues   = $Despues
            Resultado = $Resultado
            Detalle   = $Detalle
        }
        $fila | Export-Csv -LiteralPath $script:State.RegistroPath -Delimiter ';' -NoTypeInformation -Append -Encoding $script:CsvEncoding
    }
    catch {
        Write-Warning "PanCore: no pude escribir el registro: $($_.Exception.Message)"
    }
}

function Get-PanopticoSnapshot {
    return Read-PanopticoEstado
}

# =============================================================
# PRIMITIVAS DE SERVICIO
# =============================================================

function Get-ModoInicio {
    param([string]$Nombre)
    # Leo el registro y no $svc.StartType: en 5.1 StartType no distingue el inicio retrasado,
    # y necesito el valor exacto para devolver el servicio a como estaba.
    $p = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$Nombre" -ErrorAction SilentlyContinue
    if (-not $p) { return $null }
    $retrasado = $p.PSObject.Properties['DelayedAutostart'] -and ([int]$p.DelayedAutostart -eq 1)
    switch ([int]$p.Start) {
        0 { return 'boot' }
        1 { return 'system' }
        2 { if ($retrasado) { return 'delayed-auto' } else { return 'auto' } }
        3 { return 'demand' }
        4 { return 'disabled' }
        default { return "desconocido($($p.Start))" }
    }
}

function Set-ModoInicio {
    param([string]$Nombre, [string]$Modo)
    if ($Modo -notin $script:ModosValidos) {
        return [pscustomobject]@{ Ok = $false; Codigo = -1; Salida = "Modo no válido: $Modo" }
    }
    # Uso sc.exe para todo: acepta delayed-auto en 5.1 y 7, y su código de salida es inequívoco (5 = acceso denegado).
    $salida = & sc.exe config $Nombre start= $Modo 2>&1
    $codigo = $LASTEXITCODE
    return [pscustomobject]@{ Ok = ($codigo -eq 0); Codigo = $codigo; Salida = (($salida | Out-String).Trim()) }
}

function Test-PanopticoProtegido {
    param([string]$Nombre)
    $sec = $script:State.Config.Security
    if (-not $sec) { return $null }
    if ($Nombre -in @($sec.VitalServices)) { return 'Servicio vital protegido' }
    foreach ($patron in @($sec.EdrExclusions)) {
        if ($patron -and $Nombre -like "*$patron*") { return "Seguridad/EDR protegido ($patron)" }
    }
    return $null
}

function Get-ModoObjetivo {
    param($Target)
    $modo = $null
    if ($Target.PSObject.Properties['Modo']) { $modo = $Target.Modo }
    if (-not $modo) { $modo = $script:State.Config.Settings.ModoHibernacion }
    # Hibernar nunca debe dejar algo en automático: si el valor es raro, caigo a Manual.
    if ($modo -notin @('demand', 'disabled')) { $modo = 'demand' }
    return $modo
}

function New-PanopticoResultado {
    param([string]$Nombre, [string]$Accion)
    return [pscustomobject]@{
        Name    = $Nombre
        Action  = $Accion
        Status  = 'Pending'
        Message = ''
        Antes   = ''
        Despues = ''
    }
}

function Wait-ServicioDetenido {
    param([string]$Nombre, [int]$Segundos = 5)
    $limite = (Get-Date).AddSeconds($Segundos)
    do {
        $s = Get-Service -Name $Nombre -ErrorAction SilentlyContinue
        if (-not $s -or $s.Status.ToString() -eq 'Stopped') { return 'Stopped' }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $limite)
    return $s.Status.ToString()
}

# =============================================================
# HIBERNAR
# =============================================================

function Invoke-HibernarServicio {
    param($Target, [switch]$Ejecutar)

    $r = New-PanopticoResultado $Target.Name 'Hibernate'

    $svc = Get-Service -Name $Target.Name -ErrorAction SilentlyContinue
    if (-not $svc) {
        $r.Status = 'Skipped'; $r.Message = 'Servicio no encontrado'
        return $r
    }

    $nombre = $svc.Name
    $modoActual = Get-ModoInicio $nombre
    $estadoActual = $svc.Status.ToString()
    $modoObjetivo = Get-ModoObjetivo $Target

    # Si una sesión anterior lo dejó Disabled, no lo "abro" a Manual: hibernar nunca afloja.
    if ($modoActual -eq 'disabled') { $modoObjetivo = 'disabled' }

    $r.Antes = "$modoActual/$estadoActual"
    $r.Despues = "$modoObjetivo/Stopped"

    if ($modoActual -eq $modoObjetivo -and $estadoActual -eq 'Stopped') {
        $r.Status = 'Skipped'; $r.Message = "Ya hibernado ($modoActual)"
        return $r
    }

    if (-not $Ejecutar) {
        $r.Status = 'Simulated'
        $r.Message = if ($modoActual -eq $modoObjetivo) { "detener (sigue en $modoActual)" }
        elseif ($estadoActual -ne 'Stopped') { "$modoActual → $modoObjetivo y detener" }
        else { "$modoActual → $modoObjetivo" }
        return $r
    }

    # Guardo el estado original ANTES de tocar nada y solo la primera vez:
    # si ya hay entrada, esa es la de antes de cualquier intervención y no la piso.
    $estado = Read-PanopticoEstado
    $nuevaEntrada = $false
    if (-not $estado.ContainsKey($nombre)) {
        $estado[$nombre] = [pscustomobject]@{
            Tipo   = 'Service'
            Modo   = $modoActual
            Estado = $estadoActual
            Fecha  = (Get-Date).ToString('s')
        }
        Write-PanopticoEstado $estado
        $nuevaEntrada = $true
    }

    if ($modoActual -ne $modoObjetivo) {
        $cambio = Set-ModoInicio $nombre $modoObjetivo
        if (-not $cambio.Ok) {
            if ($nuevaEntrada) { $estado.Remove($nombre); Write-PanopticoEstado $estado }
            $r.Status = 'Error'
            $r.Message = if ($cambio.Codigo -eq 5) { 'Acceso denegado: Windows protege este servicio' } else { "sc.exe código $($cambio.Codigo): $($cambio.Salida)" }
            Write-PanopticoRegistro 'Hibernar' 'Servicio' $nombre $r.Antes $r.Despues 'Error' $r.Message
            return $r
        }
    }

    $final = 'Stopped'
    if ($estadoActual -ne 'Stopped') {
        try {
            Stop-Service -Name $nombre -Force -NoWait -ErrorAction Stop
            $final = Wait-ServicioDetenido $nombre 5
        }
        catch {
            $final = "no se detuvo: $($_.Exception.Message)"
        }
    }

    $r.Status = 'Success'
    $cambioTxt = if ($modoActual -ne $modoObjetivo) { "$modoActual → $modoObjetivo" } else { "detenido (sigue en $modoActual)" }
    $r.Message = if ($final -eq 'Stopped') { $cambioTxt } else { "$cambioTxt; $final (quedará detenido al reiniciar)" }
    Write-PanopticoRegistro 'Hibernar' 'Servicio' $nombre $r.Antes $r.Despues 'OK' $r.Message
    return $r
}

function Invoke-HibernarTarea {
    param($Target, [switch]$Ejecutar)

    $r = New-PanopticoResultado $Target.Name 'Hibernate'
    $tareas = @(Get-ScheduledTask -TaskName $Target.Name -ErrorAction SilentlyContinue)
    if ($tareas.Count -eq 0) {
        $r.Status = 'Skipped'; $r.Message = 'Tarea no encontrada'
        return $r
    }

    $activas = @($tareas | Where-Object { $_.State.ToString() -ne 'Disabled' })
    if ($activas.Count -eq 0) {
        $r.Status = 'Skipped'; $r.Message = "Ya deshabilitada(s): $($tareas.Count)"
        return $r
    }

    if (-not $Ejecutar) {
        $r.Status = 'Simulated'; $r.Message = "Deshabilitaría $($activas.Count) tarea(s)"
        return $r
    }

    $estado = Read-PanopticoEstado
    $ok = 0; $fallas = 0
    foreach ($t in $activas) {
        $clave = "TASK::$($t.TaskPath)$($t.TaskName)"
        $previo = $t.State.ToString()
        $nueva = $false
        if (-not $estado.ContainsKey($clave)) {
            # Guardo el estado real (Ready, Running...), no un "Enabled" fijo que luego nadie reconoce.
            $estado[$clave] = [pscustomobject]@{
                Tipo     = 'Task'
                TaskPath = $t.TaskPath
                TaskName = $t.TaskName
                Estado   = $previo
                Fecha    = (Get-Date).ToString('s')
            }
            Write-PanopticoEstado $estado
            $nueva = $true
        }
        try {
            Disable-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -ErrorAction Stop | Out-Null
            $ok++
            Write-PanopticoRegistro 'Hibernar' 'Tarea' "$($t.TaskPath)$($t.TaskName)" $previo 'Disabled' 'OK' ''
        }
        catch {
            $fallas++
            if ($nueva) { $estado.Remove($clave); Write-PanopticoEstado $estado }
            Write-PanopticoRegistro 'Hibernar' 'Tarea' "$($t.TaskPath)$($t.TaskName)" $previo 'Disabled' 'Error' $_.Exception.Message
        }
    }

    $r.Status = if ($fallas -eq 0) { 'Success' } elseif ($ok -gt 0) { 'Success' } else { 'Error' }
    $r.Message = "Deshabilitadas: $ok" + $(if ($fallas) { "; fallaron: $fallas" } else { '' })
    return $r
}

function Invoke-ServiceAction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        $Target,

        [Parameter(Mandatory)]
        [ValidateSet('Hibernate', 'Wake')]
        [string]$Action,

        [switch]$Ejecutar
    )

    process {
        # Restaurar nunca se bloquea: la protección existe para impedir apagar, no para impedir reparar.
        if ($Action -eq 'Wake') {
            return Restore-PanopticoSnapshot -Nombre $Target.Name -Fabrica -Ejecutar:$Ejecutar
        }

        $motivo = Test-PanopticoProtegido $Target.Name
        if ($motivo) {
            $r = New-PanopticoResultado $Target.Name $Action
            $r.Status = 'Skipped'; $r.Message = $motivo
            return $r
        }

        $tipo = if ($Target.PSObject.Properties['Type'] -and $Target.Type) { $Target.Type } else { 'Service' }
        if ($tipo -eq 'Task') {
            return Invoke-HibernarTarea -Target $Target -Ejecutar:$Ejecutar
        }
        return Invoke-HibernarServicio -Target $Target -Ejecutar:$Ejecutar
    }
}

# =============================================================
# RESTAURAR
# =============================================================

function Restore-PanopticoSnapshot {
    [CmdletBinding()]
    param(
        [switch]$Ejecutar,
        [switch]$Fabrica,
        [string[]]$Nombre
    )

    $estado = Read-PanopticoEstado
    $plan = New-Object System.Collections.Generic.List[object]

    # 1. Lo que Panóptico registró al hibernar: vuelve exactamente a como estaba.
    foreach ($k in ($estado.Keys | Sort-Object)) {
        $e = $estado[$k]
        if ($e.Tipo -eq 'Task') {
            if ($Nombre -and ($e.TaskName -notin $Nombre) -and ($k -notin $Nombre)) { continue }
            $plan.Add([pscustomobject]@{
                    Clave    = $k
                    Nombre   = "$($e.TaskPath)$($e.TaskName)"
                    Tipo     = 'Task'
                    Origen   = 'Snapshot'
                    Actual   = 'Disabled'
                    Objetivo = $(if ($e.Estado -eq 'Disabled') { 'Disabled' } else { 'Enabled' })
                    Iniciar  = $false
                    Entrada  = $e
                    Status   = 'Pending'
                    Message  = ''
                })
        }
        else {
            if ($Nombre -and ($k -notin $Nombre)) { continue }
            $actual = Get-ModoInicio $k
            $plan.Add([pscustomobject]@{
                    Clave    = $k
                    Nombre   = $k
                    Tipo     = 'Service'
                    Origen   = 'Snapshot'
                    Actual   = $(if ($actual) { $actual } else { 'no instalado' })
                    Objetivo = $e.Modo
                    Iniciar  = ($e.Estado -eq 'Running')
                    Entrada  = $e
                    Status   = 'Pending'
                    Message  = ''
                })
        }
    }

    # 2. Con -Fabrica: servicios que quedaron Disabled en sesiones anteriores a la v3.1,
    #    cuando el snapshot vivía en memoria y se perdió. Solo toco los Disabled:
    #    si alguien los dejó en Manual a propósito, no lo piso.
    if ($Fabrica) {
        $fab = $script:State.Config.Restauracion.ValoresFabrica
        if ($fab) {
            foreach ($p in $fab.PSObject.Properties) {
                if ($estado.ContainsKey($p.Name)) { continue }
                if ($Nombre -and ($p.Name -notin $Nombre)) { continue }
                $actual = Get-ModoInicio $p.Name
                if ($null -eq $actual) { continue }
                if ($actual -ne 'disabled') { continue }
                $plan.Add([pscustomobject]@{
                        Clave    = $p.Name
                        Nombre   = $p.Name
                        Tipo     = 'Service'
                        Origen   = 'Fabrica'
                        Actual   = $actual
                        Objetivo = $p.Value
                        Iniciar  = ($p.Value -in @('auto', 'delayed-auto'))
                        Entrada  = $null
                        Status   = 'Pending'
                        Message  = ''
                    })
            }
        }
    }

    if (-not $Ejecutar) {
        foreach ($item in $plan) {
            $item.Status = 'Simulated'
            $item.Message = "$($item.Actual) → $($item.Objetivo)" + $(if ($item.Iniciar) { ' e iniciar' } else { '' })
        }
        return $plan
    }

    $cambioEstado = $false
    foreach ($item in $plan) {
        if ($item.Tipo -eq 'Task') {
            if ($item.Objetivo -eq 'Enabled') {
                try {
                    Enable-ScheduledTask -TaskName $item.Entrada.TaskName -TaskPath $item.Entrada.TaskPath -ErrorAction Stop | Out-Null
                    $item.Status = 'Success'; $item.Message = 'Rehabilitada'
                }
                catch {
                    $item.Status = 'Error'; $item.Message = $_.Exception.Message
                }
            }
            else {
                $item.Status = 'Success'; $item.Message = 'Ya estaba deshabilitada antes de Panóptico'
            }
            if ($item.Status -eq 'Success') { $estado.Remove($item.Clave); $cambioEstado = $true }
            Write-PanopticoRegistro 'Restaurar' 'Tarea' $item.Nombre $item.Actual $item.Objetivo $item.Status $item.Message
            continue
        }

        if ($item.Actual -eq 'no instalado') {
            # Si el programa se desinstaló, la entrada ya no tiene sentido: la retiro.
            $item.Status = 'Success'; $item.Message = 'Ya no está instalado; retiro la entrada'
            $estado.Remove($item.Clave); $cambioEstado = $true
            Write-PanopticoRegistro 'Restaurar' 'Servicio' $item.Nombre $item.Actual $item.Objetivo 'OK' $item.Message
            continue
        }

        if ($item.Objetivo -notin $script:ModosValidos) {
            $item.Status = 'Error'; $item.Message = "Modo original no restaurable: $($item.Objetivo)"
            Write-PanopticoRegistro 'Restaurar' 'Servicio' $item.Nombre $item.Actual $item.Objetivo 'Error' $item.Message
            continue
        }

        if ($item.Actual -ne $item.Objetivo) {
            $cambio = Set-ModoInicio $item.Nombre $item.Objetivo
            if (-not $cambio.Ok) {
                $item.Status = 'Error'
                $item.Message = if ($cambio.Codigo -eq 5) { 'Acceso denegado' } else { "sc.exe código $($cambio.Codigo): $($cambio.Salida)" }
                Write-PanopticoRegistro 'Restaurar' 'Servicio' $item.Nombre $item.Actual $item.Objetivo 'Error' $item.Message
                continue
            }
        }

        $item.Status = 'Success'
        $item.Message = "$($item.Actual) → $($item.Objetivo)"

        if ($item.Iniciar) {
            $iniciado = $false
            for ($i = 0; $i -lt 3 -and -not $iniciado; $i++) {
                try {
                    Start-Service -Name $item.Nombre -ErrorAction Stop
                    $iniciado = $true
                }
                catch {
                    Start-Sleep -Milliseconds 500
                }
            }
            # La configuración ya quedó correcta; si no arranca ahora, arrancará al reiniciar.
            $item.Message += $(if ($iniciado) { ', iniciado' } else { ', no inició ahora (lo hará al reiniciar)' })
        }

        if ($item.Origen -eq 'Snapshot') { $estado.Remove($item.Clave); $cambioEstado = $true }
        Write-PanopticoRegistro 'Restaurar' 'Servicio' $item.Nombre $item.Actual $item.Objetivo 'OK' "$($item.Origen): $($item.Message)"
    }

    if ($cambioEstado) { Write-PanopticoEstado $estado }
    return $plan
}

# =============================================================
# INVENTARIO (solo lectura)
# =============================================================

function Get-PanopticoServicios {
    $cfg = $script:State.Config
    $estado = Read-PanopticoEstado
    $fab = $cfg.Restauracion.ValoresFabrica

    $lista = [ordered]@{}
    foreach ($nivel in @('Level1_Telemetry', 'Level2_Auxiliary', 'Level3_DeepWork')) {
        foreach ($item in @($cfg.Hibernation.$nivel)) {
            if (-not $item) { continue }
            $tipo = if ($item.PSObject.Properties['Type'] -and $item.Type) { $item.Type } else { 'Service' }
            if ($tipo -ne 'Service') { continue }
            if (-not $lista.Contains($item.Name)) { $lista[$item.Name] = $nivel -replace '_.*$', '' }
        }
    }
    if ($fab) {
        foreach ($p in $fab.PSObject.Properties) {
            if (-not $lista.Contains($p.Name)) { $lista[$p.Name] = '(fuera de listas)' }
        }
    }

    foreach ($n in $lista.Keys) {
        $modo = Get-ModoInicio $n
        if ($null -eq $modo) { continue }
        $svc = Get-Service -Name $n -ErrorAction SilentlyContinue
        $valorFab = if ($fab -and $fab.PSObject.Properties[$n]) { $fab.$n } else { '' }
        [pscustomobject]@{
            Servicio = $n
            Lista    = $lista[$n]
            Actual   = $modo
            Estado   = $(if ($svc) { $svc.Status.ToString() } else { '' })
            Fabrica  = $valorFab
            Snapshot = $(if ($estado.ContainsKey($n)) { "$($estado[$n].Modo)/$($estado[$n].Estado)" } else { '' })
        }
    }
}

# =============================================================
# MEMORIA
# =============================================================

function Get-MemoriaLibreMB {
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        return [math]::Round($os.FreePhysicalMemory / 1KB, 0)
    }
    catch {
        return $null
    }
}

function Get-Ram3Objetivos {
    # Una sola fuente para lo que ram3 cerrará: la usa el aviso y la usa la ejecución.
    $cfg = $script:State.Config
    $vip = @($cfg.Focalizar.VipProcesses)
    foreach ($t in @($cfg.Optimization.Ram3_Aggressive)) {
        if (-not $t -or $t -in $vip) { continue }
        $procs = @(Get-Process -Name $t -ErrorAction SilentlyContinue)
        if ($procs.Count -gt 0) {
            [pscustomobject]@{
                Nombre    = $t
                Procesos  = $procs.Count
                MB        = [math]::Round((($procs | Measure-Object -Property WorkingSet64 -Sum).Sum) / 1MB, 1)
                Ids       = @($procs.Id)
            }
        }
    }
}

function Invoke-RecorteWorkingSet {
    param([string[]]$Protegidos, [long]$UmbralBytes)
    if (-not ([System.Management.Automation.PSTypeName]'WinAPI.Memory').Type) { return 0 }
    $n = 0
    foreach ($proc in Get-Process) {
        if ($proc.Id -in @(0, 4)) { continue }
        if ($proc.ProcessName -in $Protegidos) { continue }
        if ($proc.WorkingSet64 -le $UmbralBytes) { continue }
        try {
            if ([WinAPI.Memory]::EmptyWorkingSet($proc.Handle)) { $n++ }
        }
        catch { }
    }
    return $n
}

function Invoke-MemoryOptimization {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet(1, 2, 3)]
        [int]$Level,

        [switch]$Force
    )

    $cfg = $script:State.Config
    if (-not $cfg) { throw "Configuración no cargada. Ejecute Initialize-PanopticoConfig." }

    $vip = @($cfg.Focalizar.VipProcesses)
    $exclusiones = @($cfg.Optimization.Ram_Exclusions)
    # VIP y exclusiones juntas: lo que el usuario declaró importante no se cierra ni se recorta.
    $protegidos = @($exclusiones + $vip | Where-Object { $_ })
    # ram3 sí recorta explorer y svchost (decisión de diseño original), pero nunca VIP ni antivirus.
    $protegidosRecorte = if ($Level -eq 3) { @($protegidos | Where-Object { $_ -notin @('explorer', 'svchost') }) } else { $protegidos }

    $killed = New-Object System.Collections.Generic.List[string]
    $libreAntes = Get-MemoriaLibreMB
    $startWS = (Get-Process | Measure-Object -Property WorkingSet64 -Sum).Sum

    # NIVEL 1: procesos de fondo de la lista Ram1_Targets
    $targets = @($cfg.Optimization.Ram1_Targets)
    foreach ($p in Get-Process) {
        if ($p.ProcessName -in $protegidos) { continue }
        $coincide = $false
        foreach ($t in $targets) { if ($t -and $p.ProcessName -like $t) { $coincide = $true; break } }
        if (-not $coincide) { continue }
        try {
            Stop-Process -Id $p.Id -Force -ErrorAction Stop
            $killed.Add($p.ProcessName)
        }
        catch { }
    }

    # NIVEL 3: cierre de aplicaciones, siempre menos la lista VIP
    if ($Level -eq 3) {
        foreach ($obj in @(Get-Ram3Objetivos)) {
            foreach ($id in $obj.Ids) {
                try {
                    Stop-Process -Id $id -Force -ErrorAction Stop
                    $killed.Add($obj.Nombre)
                }
                catch { }
            }
        }
    }

    # NIVELES 2 y 3: recorte de working set. Las páginas pasan a la lista de espera o al
    # archivo de paginación: la app las vuelve a cargar al usarse. No es memoria ganada.
    $recortados = 0
    if ($Level -ge 2) {
        $umbral = [long]($cfg.Settings.MemoryThresholds.Ram2_MB) * 1MB
        $recortados = Invoke-RecorteWorkingSet -Protegidos $protegidosRecorte -UmbralBytes $umbral
    }

    $endWS = (Get-Process | Measure-Object -Property WorkingSet64 -Sum).Sum
    $freed = [math]::Max(0, $startWS - $endWS)

    return [pscustomobject]@{
        FreedMB        = [math]::Round($freed / 1MB, 2)
        LibreAntesMB   = $libreAntes
        LibreDespuesMB = Get-MemoriaLibreMB
        Recortados     = $recortados
        Killed         = @($killed | Select-Object -Unique)
    }
}

Export-ModuleMember -Function Initialize-PanopticoConfig, Save-PanopticoConfig, Resolve-PanopticoRuta, Invoke-ServiceAction, Invoke-MemoryOptimization, Get-Ram3Objetivos, Restore-PanopticoSnapshot, Get-PanopticoSnapshot, Get-PanopticoServicios
