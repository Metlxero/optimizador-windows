# Diagnóstico de SOLO LECTURA para Windows 10 y 11.
# No cambia ajustes, no borra ni instala nada. Lo único que escribe es el
# informe "diagnostico.txt" junto a este archivo.
#Requires -Version 5.1

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Comun.ps1')
$informe = New-Object 'System.Collections.Generic.List[string]'
$d = @{ Fallos = @(); Activos = 0; Antivirus = @() }   # datos para las conclusiones

function Linea($texto = '') {
    $informe.Add($texto)
    Write-Host $texto
}

function Seccion($titulo, [scriptblock]$bloque) {
    Linea
    Linea "== $titulo =="
    try { & $bloque }
    catch {
        Linea "  NO SE PUDO LEER: $($_.Exception.Message)"
        $d.Fallos += $titulo
    }
}

$identidad = [Security.Principal.WindowsIdentity]::GetCurrent()
$esAdmin = ([Security.Principal.WindowsPrincipal]$identidad).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

Write-Host 'Midiendo CPU y disco durante 10 segundos. No toques nada...'
$p1 = $null; $p2 = $null; $k1 = $null; $k2 = $null
try {
    $p1 = Get-CimInstance Win32_PerfRawData_PerfProc_Process
    $k1 = Get-CimInstance Win32_PerfRawData_PerfDisk_PhysicalDisk
    Start-Sleep -Seconds 10
    $p2 = Get-CimInstance Win32_PerfRawData_PerfProc_Process
    $k2 = Get-CimInstance Win32_PerfRawData_PerfDisk_PhysicalDisk
} catch {
    Write-Host "No se pudieron leer los contadores de rendimiento: $($_.Exception.Message)"
}

Linea 'DIAGNÓSTICO DEL EQUIPO (solo lectura)'
Linea ("Fecha: {0:yyyy-MM-dd HH:mm}   Como administrador: {1}" -f (Get-Date), $(if ($esAdmin) { 'sí' } else { 'no' }))

Seccion 'Windows' {
    $so = Get-CimInstance Win32_OperatingSystem
    $ver = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').DisplayVersion
    $d.Encendido = ((Get-Date) - $so.LastBootUpTime).TotalDays
    $d.Win11 = [int]$so.BuildNumber -ge 22000
    Linea "  $($so.Caption) $ver (compilación $($so.BuildNumber), $($so.OSArchitecture))"
    Linea ("  Días desde el último arranque completo: {0:N1}" -f $d.Encendido)
    $consola = (Get-CimInstance Win32_ComputerSystem).UserName
    if ($consola -and $consola -ne $identidad.Name) {
        Linea '  AVISO: se ejecutó con otra cuenta; los programas de inicio de tu usuario pueden faltar.'
    }
}

Seccion 'Procesador' {
    $cpus = @(Get-CimInstance Win32_Processor)
    $d.Hilos = ($cpus | Measure-Object NumberOfLogicalProcessors -Sum).Sum
    Linea "  $($cpus[0].Name.Trim())"
    Linea "  Núcleos: $(($cpus | Measure-Object NumberOfCores -Sum).Sum)   Hilos: $($d.Hilos)"
    if ($cpus[0].Name -match 'i[357]-2\d{3}') { $d.CpuVieja = $true }
}

Seccion 'Tarjeta gráfica' {
    foreach ($g in @(Get-CimInstance Win32_VideoController)) {
        $fecha = 'desconocida'
        if ($g.DriverDate) { $fecha = '{0:yyyy-MM-dd}' -f $g.DriverDate }
        Linea "  $($g.Name)   controlador $($g.DriverVersion) (fecha $fecha)"
        if ($g.Name -match 'Basic Display|pantalla b.sic') { $d.SinGrafica = $true }
        if ($g.Name -match 'HD Graphics( [23]000)?$') { $d.GraficaVieja = $g.Name }
    }
}

Seccion 'Memoria RAM' {
    $so = Get-CimInstance Win32_OperatingSystem
    $d.RamTotal = $so.TotalVisibleMemorySize / 1MB
    $usada = $d.RamTotal - ($so.FreePhysicalMemory / 1MB)
    $d.RamPct = 100 * $usada / $d.RamTotal
    Linea ("  En uso: {0:N1} de {1:N1} GB ({2:N0} %)" -f $usada, $d.RamTotal, $d.RamPct)
    $mem = Get-CimInstance Win32_PerfRawData_PerfOS_Memory
    Linea ("  Memoria comprometida: {0:N1} de {1:N1} GB" -f ($mem.CommittedBytes / 1GB), ($mem.CommitLimit / 1GB))
    $modulos = @(Get-CimInstance Win32_PhysicalMemory)
    $ranuras = (Get-CimInstance Win32_PhysicalMemoryArray | Measure-Object MemoryDevices -Sum).Sum
    Linea "  Módulos: $($modulos.Count)   Ranuras que informa la placa: $ranuras"
    foreach ($m in $modulos) {
        Linea ("    {0:N0} GB a {1} MHz" -f ($m.Capacity / 1GB), $m.Speed)
    }
}

Seccion 'Discos' {
    $numSistema = $null
    foreach ($k in $k2) {
        if ($k.Name -match "^(\d+)\s.*$env:SystemDrive") { $numSistema = $Matches[1] }
    }
    foreach ($f in @(Get-PhysicalDisk)) {
        $esSistema = "$($f.DeviceId)" -eq "$numSistema"
        $marca = ''
        if ($esSistema) {
            $marca = '  <- Windows está aquí'
            $d.DiscoTipo = "$($f.MediaType)"
        }
        Linea ("  {0}: tipo {1}, {2:N0} GB, conexión {3}, estado {4}{5}" -f $f.FriendlyName, $f.MediaType, ($f.Size / 1GB), $f.BusType, $f.HealthStatus, $marca)
        if ("$($f.HealthStatus)" -ne 'Healthy') { $d.DiscoMal = $f.FriendlyName }
        try {
            $r = $f | Get-StorageReliabilityCounter
            $dato = { param($v, $u) if ("$v" -eq '') { 'no disponible' } else { "$v$u" } }
            $temp = if ($r.Temperature) { "$($r.Temperature) C" } else { 'no disponible' }   # 0 significa que el disco no la da
            Linea "    Desgaste: $(& $dato $r.Wear ' %')   Temperatura: $temp   Horas encendido: $(& $dato $r.PowerOnHours '')   Errores de lectura: $(& $dato $r.ReadErrorsTotal '')"
        } catch {
            Linea '    Desgaste y temperatura: no disponibles (requiere administrador o el disco no los informa).'
        }
    }
}

Seccion 'Espacio libre' {
    foreach ($v in @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3')) {
        if (-not $v.Size) { continue }
        $pct = 100 * $v.FreeSpace / $v.Size
        Linea ("  {0} {1:N0} GB libres de {2:N0} GB ({3:N0} %)" -f $v.DeviceID, ($v.FreeSpace / 1GB), ($v.Size / 1GB), $pct)
        if ($v.DeviceID -eq $env:SystemDrive) { $d.LibreGB = $v.FreeSpace / 1GB; $d.LibrePct = $pct }
    }
}

Seccion 'Actividad medida durante 10 segundos' {
    if (-not $p2 -or -not $k2) { throw 'No hay contadores de rendimiento.' }
    foreach ($k in $k2) {
        if ($k.Name -eq '_Total') { continue }
        $a = $k1 | Where-Object { $_.Name -eq $k.Name }
        $base = [double]$k.PercentIdleTime_Base - [double]$a.PercentIdleTime_Base
        if ($base -le 0) { continue }
        $ocupado = 100 - 100 * ([double]$k.PercentIdleTime - [double]$a.PercentIdleTime) / $base
        $ocupado = [math]::Min(100, [math]::Max(0, $ocupado))
        Linea ("  Disco {0} ocupado: {1:N0} %" -f $k.Name, $ocupado)
        if ($k.Name -match $env:SystemDrive) { $d.DiscoOcupado = $ocupado }
    }

    $hilos = [math]::Max(1, [int]$d.Hilos)
    $antes = @{}
    foreach ($p in $p1) { $antes["$($p.IDProcess)"] = $p }
    $filas = foreach ($p in $p2) {
        if ($p.Name -eq '_Total' -or $p.Name -eq 'Idle' -or $p.IDProcess -eq $PID) { continue }
        $cpu = 0
        $a = $antes["$($p.IDProcess)"]
        if ($a) {
            $tiempo = [double]$p.Timestamp_Sys100NS - [double]$a.Timestamp_Sys100NS
            if ($tiempo -gt 0) {
                $usado = [double]$p.PercentProcessorTime - [double]$a.PercentProcessorTime
                $cpu = [math]::Max(0, 100 * $usado / $tiempo / $hilos)
            }
        }
        [pscustomobject]@{ Nombre = ($p.Name -replace '#\d+$', ''); Cpu = $cpu; Ram = [double]$p.WorkingSetPrivate }
    }
    $grupos = $filas | Group-Object Nombre | ForEach-Object {
        [pscustomobject]@{
            Nombre   = $_.Name
            Procesos = $_.Count
            Cpu      = ($_.Group | Measure-Object Cpu -Sum).Sum
            RamMB    = ($_.Group | Measure-Object Ram -Sum).Sum / 1MB
        }
    }
    $d.CpuTotal = ($grupos | Measure-Object Cpu -Sum).Sum
    $d.TopRam = $grupos | Sort-Object RamMB -Descending | Select-Object -First 1
    $d.TopCpu = $grupos | Sort-Object Cpu -Descending | Select-Object -First 1
    Linea ("  CPU total en uso: {0:N0} %" -f $d.CpuTotal)

    Linea
    Linea '  10 programas que más RAM usan (memoria privada):'
    foreach ($g in ($grupos | Sort-Object RamMB -Descending | Select-Object -First 10)) {
        Linea ("    {0,-32} {1,7:N0} MB  ({2} procesos)" -f $g.Nombre, $g.RamMB, $g.Procesos)
    }
    Linea
    Linea '  10 programas que más CPU usan (WmiPrvSE puede salir por este diagnóstico):'
    foreach ($g in ($grupos | Sort-Object Cpu -Descending | Select-Object -First 10)) {
        Linea ("    {0,-32} {1,6:N1} %" -f $g.Nombre, $g.Cpu)
    }
}

Seccion 'Programas que arrancan con Windows' {
    foreach ($e in @(Get-ElementosInicio)) {
        $estado = 'desactivado'
        if ($e.Activo) { $estado = 'ACTIVO'; $d.Activos++ }
        Linea ("    [{0,-11}] {1}  ({2})" -f $estado, $e.Nombre, $e.Origen)
    }
}

Seccion 'Tareas programadas de terceros que arrancan solas' {
    $tipos = 'MSFT_TaskLogonTrigger', 'MSFT_TaskBootTrigger'
    $tareas = @(Get-ScheduledTask | Where-Object {
        $_.TaskPath -notlike '\Microsoft\*' -and $_.State -ne 'Disabled' -and
        @($_.Triggers | Where-Object { $tipos -contains $_.CimClass.CimClassName }).Count -gt 0
    })
    if ($tareas.Count -eq 0) { Linea '    Ninguna.' }
    foreach ($t in $tareas) { Linea "    $($t.TaskName -replace 'S-1-5-21-[\d-]+', '(usuario)')" }
}

Seccion 'Energía y antivirus' {
    $plan = (powercfg.exe /getactivescheme) -join ' '
    Linea "  $plan"
    if ($plan -match 'a1841308-3541-4fab-bc81-f71556f20b4a') { $d.Ahorro = $true }
    $av = @(Get-CimInstance -Namespace 'root/SecurityCenter2' -ClassName AntiVirusProduct)
    foreach ($a in $av) { Linea "  Antivirus registrado: $($a.displayName)" }
    $d.Antivirus = @($av | Where-Object { $_.displayName -notmatch 'Defender' })
}

# --- Conclusiones, de mayor a menor impacto ---
$causas = New-Object 'System.Collections.Generic.List[string]'
if ($d.DiscoMal) {
    $causas.Add("URGENTE: el disco '$($d.DiscoMal)' no figura como sano. Haz copia de tus archivos antes de tocar nada.")
}
if ($d.DiscoTipo -eq 'HDD') {
    $causas.Add('HARDWARE: Windows está en un disco MECÁNICO. Es la causa principal; ningún ajuste lo compensa. La solución es cambiarlo por un SSD.')
}
if ($d.SinGrafica) {
    $causas.Add('Windows usa el adaptador de pantalla básico: no hay controlador gráfico y todo lo visual va por el procesador.')
}
if ($d.CpuVieja) {
    $texto = 'HARDWARE: procesador de 2ª generación (de 2011); ningún ajuste lo acelera.'
    if ($d.Win11) { $texto += ' Además, Windows 11 no lo admite oficialmente.' }
    $causas.Add($texto)
}
if ($d.GraficaVieja -and $d.Win11) {
    $causas.Add("Gráficos '$($d.GraficaVieja)': no hay controlador oficial para Windows 11; las ventanas y los videos pueden ir lentos.")
}
if ($d.RamTotal -and $d.RamTotal -lt 4.5) {
    $causas.Add('HARDWARE: 4 GB de RAM o menos es muy poco para Windows. Hay que ampliar la memoria.')
} elseif ($d.RamTotal -and $d.RamTotal -lt 8.5 -and $d.RamPct -ge 75) {
    $causas.Add(("HARDWARE: poca RAM para tu uso ({0:N0} % ocupada de {1:N0} GB). Cerrar programas ayuda; ampliar la memoria lo resuelve." -f $d.RamPct, $d.RamTotal))
} elseif ($d.RamPct -ge 80) {
    $causas.Add(("La RAM está al {0:N0} %. El que más usa es '{1}' ({2:N0} MB)." -f $d.RamPct, $d.TopRam.Nombre, $d.TopRam.RamMB))
}
if ($null -ne $d.LibreGB -and ($d.LibrePct -lt 10 -or $d.LibreGB -lt 20)) {
    $causas.Add(("Queda poco espacio en la unidad {0} Solo {1:N0} GB libres." -f $env:SystemDrive, $d.LibreGB))
}
if ($d.CpuTotal -ge 50) {
    $causas.Add(("La CPU estaba al {0:N0} % sin que hicieras nada. El que más usa es '{1}'." -f $d.CpuTotal, $d.TopCpu.Nombre))
}
if ($d.DiscoOcupado -ge 70) {
    $causas.Add(("El disco de Windows estaba ocupado al {0:N0} % durante la medición." -f $d.DiscoOcupado))
}
if ($d.Antivirus.Count -ge 2) {
    $causas.Add('Hay dos o más antivirus de terceros registrados. Se estorban entre sí.')
}
if ($d.Ahorro) {
    $causas.Add('El plan de energía es de ahorro, que limita el rendimiento.')
}
if ($d.Activos -ge 8) {
    $causas.Add("Arrancan $($d.Activos) programas con Windows.")
}
if ($d.Encendido -ge 7) {
    $causas.Add(("El equipo lleva {0:N0} días sin un arranque completo. Usa 'Reiniciar' (no 'Apagar')." -f $d.Encendido))
}

Linea
Linea '== QUÉ LO HACE LENTO, EN ORDEN DE IMPACTO =='
if ($causas.Count -eq 0) {
    Linea '  No se ve una causa clara en esta medición. Repítela justo cuando vaya lento.'
} else {
    for ($i = 0; $i -lt $causas.Count; $i++) { Linea "  $($i + 1). $($causas[$i])" }
}
if (-not $d.DiscoTipo -or $d.DiscoTipo -eq 'Unspecified') {
    Linea '  Nota: no pude determinar si el disco de Windows es SSD o mecánico.'
}
if ($d.Fallos.Count -gt 0) {
    Linea "  Atención: el diagnóstico está incompleto. Fallaron: $($d.Fallos -join ', ')."
}

$destino = Join-Path $PSScriptRoot 'diagnostico.txt'
if ($env:ProgramFiles -and $PSScriptRoot.StartsWith($env:ProgramFiles, [StringComparison]::OrdinalIgnoreCase)) { $destino = Join-Path $env:LOCALAPPDATA 'OptimizadorW11\diagnostico.txt' }   # programa instalado: los datos van aparte
try {
    New-Item -ItemType Directory -Path (Split-Path $destino) -Force | Out-Null
    Set-Content -LiteralPath $destino -Value $informe -Encoding UTF8
    Write-Host "`nInforme guardado en: $destino" -ForegroundColor Green
} catch {
    Write-Host "`nNO se pudo guardar el informe: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Selecciona el texto de esta ventana y cópialo.'
}
