# Optimizador para Windows 10 y Windows 11.
# No toca Defender, firewall, Windows Update, controladores, servicios ni archivos personales.
# No descarga scripts. Arranca en modo SIMULACIÓN.
#Requires -Version 5.1
param([switch]$SoloFunciones)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Comun.ps1')

$Carpeta  = Join-Path $env:LOCALAPPDATA 'OptimizadorW11'
$Respaldo = Join-Path $Carpeta 'respaldo.json'
$Registro = Join-Path $Carpeta 'registro.log'
$Antes    = Join-Path $Carpeta 'antes.json'
$Simular  = $true

$identidad = [Security.Principal.WindowsIdentity]::GetCurrent()
$EsAdmin = ([Security.Principal.WindowsPrincipal]$identidad).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$EsWin11 = [Environment]::OSVersion.Version.Build -ge 22000
$OtraCuenta = $false
try {
    $consola = (Get-CimInstance Win32_ComputerSystem).UserName
    if ($consola -and $consola -ne $identidad.Name) { $OtraCuenta = $true }
} catch { Write-Host "No se pudo comprobar el usuario de la sesión: $($_.Exception.Message)" -ForegroundColor Yellow }

# ---------------------------------------------------------------- Utilidades

function Confirmar($Pregunta) {
    return ((Read-Host "$Pregunta (s/n)") -match '^\s*(s|si|sí)\s*$')
}

function Anotar($Estado, $Texto) {
    try {
        if (-not (Test-Path -LiteralPath $Carpeta)) { New-Item -ItemType Directory -Path $Carpeta -Force | Out-Null }
        Add-Content -LiteralPath $Registro -Encoding UTF8 -Value ("{0:yyyy-MM-dd HH:mm:ss} | {1} | {2}" -f (Get-Date), $Estado, $Texto)
    } catch {
        Write-Host "  Aviso: no se pudo escribir en el registro: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

function Simulado($Texto) {
    Write-Host "  [SIMULACIÓN] $Texto" -ForegroundColor Cyan
    Anotar 'SIMULADO' $Texto
}

function Fallo($Texto) {
    Write-Host "  ERROR: $Texto" -ForegroundColor Red
    Anotar 'ERROR' $Texto
}

function Hecho($Texto) {
    Write-Host "  HECHO: $Texto" -ForegroundColor Green
    Anotar 'HECHO' $Texto
}

function Medir {
    $so = Get-CimInstance Win32_OperatingSystem
    [pscustomobject]@{
        Fecha        = (Get-Date).ToString('yyyy-MM-dd HH:mm')
        RamUsadaGB   = [math]::Round(($so.TotalVisibleMemorySize - $so.FreePhysicalMemory) / 1MB, 2)
        Procesos     = @(Get-Process).Count
        Inicio       = @(Get-ElementosInicio | Where-Object { $_.Activo }).Count
        MinEncendido = [int]((Get-Date) - $so.LastBootUpTime).TotalMinutes
    }
}

# Guarda la medición "antes" justo antes del primer cambio real.
function Guardar-Antes {
    if (Test-Path -LiteralPath $Antes) { return }
    try {
        if (-not (Test-Path -LiteralPath $Carpeta)) { New-Item -ItemType Directory -Path $Carpeta -Force | Out-Null }
        Medir | ConvertTo-Json | Set-Content -LiteralPath $Antes -Encoding UTF8
    } catch {
        Write-Host "  Aviso: no se pudo guardar la medición inicial: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# Ejecuta un cambio (o lo simula). Devuelve $true solo si se hizo de verdad.
function Aplicar([string]$Descripcion, [scriptblock]$Accion) {
    if ($Simular) { Simulado $Descripcion; return $false }
    try {
        Guardar-Antes
        & $Accion | Out-Null
        Hecho $Descripcion
        return $true
    } catch {
        Fallo "$Descripcion -> $($_.Exception.Message)"
        return $false
    }
}

# En simulación no pregunta nada; en modo real pide confirmación.
function Quiere($Pregunta) {
    if ($Simular) { return $true }
    return (Confirmar $Pregunta)
}

# ---------------------------------------------------------- Registro y respaldo

function Get-Raiz($Ruta) {
    if ($Ruta -like 'HKCU:\*') { return [Microsoft.Win32.Registry]::CurrentUser }
    if ($Ruta -like 'HKLM:\*') { return [Microsoft.Win32.Registry]::LocalMachine }
    throw "Ruta de registro no admitida: $Ruta"
}

function Leer-Valor($Ruta, $Nombre) {
    $clave = (Get-Raiz $Ruta).OpenSubKey($Ruta.Substring(6))
    if ($null -eq $clave) { return @{ Existe = $false } }
    try {
        if ($clave.GetValueNames() -notcontains $Nombre) { return @{ Existe = $false } }
        return @{
            Existe = $true
            Valor  = $clave.GetValue($Nombre, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            Tipo   = "$($clave.GetValueKind($Nombre))"
        }
    } finally { $clave.Close() }
}

function Texto-Valor($Valor) {
    if ($Valor -is [array]) { return ($Valor -join ',') }
    return "$Valor"
}

function Convertir-Valor($Valor, $Tipo) {
    switch ($Tipo) {
        'Binary'       { return , ([byte[]]@($Valor)) }
        'MultiString'  { return , ([string[]]@($Valor)) }
        'DWord'        { return [int]$Valor }
        'QWord'        { return [long]$Valor }
        'String'       { return [string]$Valor }
        'ExpandString' { return [string]$Valor }
        default        { throw "Tipo de valor no admitido: $Tipo" }
    }
}

# Escribe y comprueba leyendo de nuevo.
function Escribir-Valor($Ruta, $Nombre, $Valor, $Tipo) {
    $dato = Convertir-Valor $Valor $Tipo
    $clave = (Get-Raiz $Ruta).CreateSubKey($Ruta.Substring(6))
    try { $clave.SetValue($Nombre, $dato, [Microsoft.Win32.RegistryValueKind]$Tipo) }
    finally { $clave.Close() }
    $ahora = Leer-Valor $Ruta $Nombre
    if (-not $ahora.Existe -or (Texto-Valor $ahora.Valor) -cne (Texto-Valor $dato)) {
        throw 'Windows no conservó el valor escrito.'
    }
}

function Borrar-Valor($Ruta, $Nombre) {
    $clave = (Get-Raiz $Ruta).OpenSubKey($Ruta.Substring(6), $true)
    if ($null -eq $clave) { return }
    try { $clave.DeleteValue($Nombre, $false) } finally { $clave.Close() }
    if ((Leer-Valor $Ruta $Nombre).Existe) { throw 'El valor sigue existiendo.' }
}

function Leer-Respaldo {
    if (-not (Test-Path -LiteralPath $Respaldo)) { return }
    try { $datos = Get-Content -LiteralPath $Respaldo -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { throw "El respaldo está dañado ($Respaldo). No se cambia nada. $($_.Exception.Message)" }
    foreach ($x in $datos) { $x }
}

function Guardar-Respaldo($Lista) {
    if (-not (Test-Path -LiteralPath $Carpeta)) { New-Item -ItemType Directory -Path $Carpeta -Force | Out-Null }
    $temporal = "$Respaldo.tmp"
    ConvertTo-Json -InputObject @($Lista) -Depth 4 | Set-Content -LiteralPath $temporal -Encoding UTF8
    Move-Item -LiteralPath $temporal -Destination $Respaldo -Force
}

# Guarda el valor original solo la primera vez que se toca.
function Guardar-Original($Ruta, $Nombre) {
    $lista = @(Leer-Respaldo)
    if ($lista | Where-Object { $_.Clase -eq 'Registro' -and $_.Ruta -eq $Ruta -and $_.Nombre -eq $Nombre }) { return }
    $o = Leer-Valor $Ruta $Nombre
    $lista += [pscustomobject]@{
        Clase = 'Registro'; Ruta = $Ruta; Nombre = $Nombre
        Existia = $o.Existe; Valor = $o.Valor; Tipo = $o.Tipo
    }
    Guardar-Respaldo $lista
}

function Cambiar-Registro($Ruta, $Nombre, $Valor, $Tipo = 'DWord', $Texto = '') {
    if (-not $Texto) { $Texto = "Registro $Ruta\$Nombre = $(Texto-Valor $Valor)" }
    return Aplicar $Texto {
        if ($OtraCuenta -and $Ruta -like 'HKCU:\*') { throw 'El programa se abrió con otra cuenta; este ajuste es de tu usuario.' }
        Guardar-Original $Ruta $Nombre
        Escribir-Valor $Ruta $Nombre $Valor $Tipo
    }
}

# Al deshacer, en HKLM solo se aceptan las claves que este programa cambia.
function Test-RutaPermitida($Ruta, $Nombre) {
    if ($Ruta -like 'HKCU:\*') { return $true }
    if ($Ruta -match '^HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved\\(Run|Run32|StartupFolder)$') { return $true }
    if ($Ruta -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' -and $Nombre -eq 'AllowNewsAndInterests') { return $true }
    if ($Ruta -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' -and $Nombre -eq 'EnableFeeds') { return $true }
    return $false
}

# ------------------------------------------------- Animaciones de las ventanas

function Iniciar-Nativo {
    if ('Opt.Nativo' -as [type]) { return }
    Add-Type -Namespace Opt -Name Nativo -MemberDefinition @'
[DllImport("user32.dll", EntryPoint = "SystemParametersInfo", SetLastError = true)]
public static extern bool Leer(uint accion, uint p, ref bool valor, uint f);
[DllImport("user32.dll", EntryPoint = "SystemParametersInfo", SetLastError = true)]
public static extern bool Poner(uint accion, uint p, IntPtr valor, uint f);
'@
}

function Leer-Animaciones {
    Iniciar-Nativo
    $v = $true
    if (-not [Opt.Nativo]::Leer(0x1042, 0, [ref]$v, 0)) { throw 'Windows no dejó leer el ajuste de animaciones.' }
    return $v
}

function Poner-Animaciones([bool]$Activar) {
    Iniciar-Nativo
    if (-not [Opt.Nativo]::Poner(0x1043, 0, [IntPtr][int]$Activar, 3)) { throw 'Windows rechazó el cambio de animaciones.' }
    if ((Leer-Animaciones) -ne $Activar) { throw 'El ajuste de animaciones no cambió.' }
}

# ------------------------------------------------------ 2. Punto de restauración

function Get-UltimoPunto {
    @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue) | Sort-Object SequenceNumber | Select-Object -Last 1
}

function Crear-PuntoRestauracion {
    if ($Simular) {
        Simulado "Activaría la protección del sistema en $env:SystemDrive si está apagada, crearía un punto y comprobaría que existe."
        return
    }
    if (-not $EsAdmin) { Fallo 'Hace falta abrir el programa como administrador.'; return }
    if (-not (Confirmar "¿Activar la protección del sistema en $env:SystemDrive (si está apagada) y crear un punto?")) { return }
    $anterior = Get-UltimoPunto
    $numero = 0
    if ($anterior) { $numero = $anterior.SequenceNumber }
    $avisos = @()
    try {
        Enable-ComputerRestore -Drive "$env:SystemDrive\"
        Checkpoint-Computer -Description 'Antes de OptimizadorW11' -RestorePointType MODIFY_SETTINGS -WarningVariable avisos -WarningAction SilentlyContinue
    } catch {
        Fallo "No se creó el punto: $($_.Exception.Message)"
        return
    }
    for ($i = 0; $i -lt 10; $i++) {
        $ultimo = Get-UltimoPunto
        if ($ultimo -and $ultimo.SequenceNumber -gt $numero) {
            Hecho "Punto de restauración n.º $($ultimo.SequenceNumber) creado y comprobado."
            return
        }
        Start-Sleep -Seconds 2
    }
    Fallo 'NO se ha creado un punto nuevo.'
    foreach ($a in $avisos) { Write-Host "  Windows dijo: $a" -ForegroundColor Yellow }
    if ($anterior) {
        $fecha = [Management.ManagementDateTimeConverter]::ToDateTime($anterior.CreationTime)
        Write-Host "  El más reciente que existe es del $($fecha.ToString('yyyy-MM-dd HH:mm')). Windows suele permitir uno cada 24 horas."
    }
}

# ------------------------------------------- 3. Inicio y segundo plano

function Mostrar-Inicio($Elementos) {
    foreach ($e in $Elementos) {
        $estado = 'desactivado'
        if ($e.Activo) { $estado = 'ACTIVO' }
        $nota = ''
        if (Test-Protegido $e) { $nota = '  - antivirus/controlador: no se toca' }
        Write-Host ("  [{0,-11}] {1}  ({2}){3}" -f $estado, $e.Nombre, $e.Origen, $nota)
    }
}

function Desactivar-Inicio($Elemento) {
    $texto = "Quitar del inicio: $($Elemento.Nombre) ($($Elemento.Origen))"
    if ($Elemento.Clase -eq 'Store') {
        [void](Cambiar-Registro $Elemento.Ruta 'State' 1 'DWord' $texto)
    } else {
        $bytes = New-Object byte[] 12
        $bytes[0] = 3
        [BitConverter]::GetBytes([DateTime]::Now.ToFileTime()).CopyTo($bytes, 4)
        [void](Cambiar-Registro $Elemento.Ruta $Elemento.NombreValor $bytes 'Binary' $texto)
    }
}

function Administrar-ProgramasInicio {
    $elementos = @(Get-ElementosInicio)
    Write-Host "`nProgramas que arrancan con Windows:"
    Mostrar-Inicio $elementos
    $candidatos = @($elementos | Where-Object { $_.Activo -and -not (Test-Protegido $_) })
    if ($candidatos.Count -eq 0) { Write-Host 'No hay ninguno que se pueda desactivar.'; return }
    Write-Host "`nDesactivar no desinstala nada, y la opción 10 lo vuelve a activar."
    foreach ($e in $candidatos) {
        if (Quiere "¿Que '$($e.Nombre)' ($($e.Origen)) deje de arrancar con Windows?") { Desactivar-Inicio $e }
    }
}

function Get-SegundoPlano {
    $sesion = (Get-Process -Id $PID).SessionId
    Get-Process | Where-Object {
        $_.SessionId -eq $sesion -and $_.Id -ne $PID -and $_.Path -and
        -not $_.Path.StartsWith("$env:SystemRoot\", [StringComparison]::OrdinalIgnoreCase) -and
        $_.ProcessName -notmatch '^(explorer|powershell|cmd|conhost|WindowsTerminal|OpenConsole)$' -and
        "$($_.ProcessName) $($_.Path)" -notmatch $PatronProtegido
    } | Group-Object ProcessName | ForEach-Object {
        [pscustomobject]@{
            Nombre   = $_.Name
            Ids      = @($_.Group | ForEach-Object { $_.Id })
            RamMB    = [math]::Round(($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1MB)
            Ventana  = @($_.Group | Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero }).Count -gt 0
        }
    } | Where-Object { $_.RamMB -ge 30 } | Sort-Object RamMB -Descending | Select-Object -First 20
}

function Cerrar-Programa($Programa) {
    foreach ($p in @(Get-Process -Id $Programa.Ids -ErrorAction SilentlyContinue)) {
        try { [void]$p.CloseMainWindow() } catch { }   # sin ventana o ya cerrado: se comprueba abajo
    }
    Start-Sleep -Seconds 5
    $quedan = @(Get-Process -Id $Programa.Ids -ErrorAction SilentlyContinue)
    if ($quedan.Count -gt 0) {
        Write-Host "  '$($Programa.Nombre)' sigue en ejecución (puede estar en segundo plano o pidiendo guardar)."
        if (-not (Confirmar '  ¿Forzar el cierre? Se pierde lo que no esté guardado')) { return }
        foreach ($p in $quedan) {
            try { Stop-Process -Id $p.Id -Force }
            catch { Write-Host "  No se pudo detener el proceso $($p.Id): $($_.Exception.Message)" -ForegroundColor Yellow }
        }
        Start-Sleep -Seconds 1
    }
    if (@(Get-Process -Id $Programa.Ids -ErrorAction SilentlyContinue).Count -eq 0) {
        Hecho "Cerrado: $($Programa.Nombre)"
    } else {
        Fallo "'$($Programa.Nombre)' no se pudo cerrar."
    }
}

function Cerrar-SegundoPlano {
    $programas = @(Get-SegundoPlano)
    if ($programas.Count -eq 0) { Write-Host 'No hay programas que ofrecer.'; return }
    Write-Host "`nCerrar libera memoria solo hasta que se vuelva a abrir. Guarda tu trabajo antes."
    foreach ($g in $programas) {
        $tipo = 'en segundo plano'
        if ($g.Ventana) { $tipo = 'con ventana abierta' }
        $texto = "$($g.Nombre) ($($g.RamMB) MB, $tipo)"
        if ($Simular) { Simulado "Preguntaría si cerrar $texto"; continue }
        if (Confirmar "¿Cerrar ${texto}?") {
            Guardar-Antes
            Cerrar-Programa $g
        }
    }
}

function Administrar-Inicio {
    if ($Simular) {
        Administrar-ProgramasInicio
        Cerrar-SegundoPlano
        return
    }
    Write-Host ' a. Programas que arrancan con Windows'
    Write-Host ' b. Cerrar programas que están en ejecución ahora'
    switch ((Read-Host 'Elige a o b').Trim()) {
        'a' { Administrar-ProgramasInicio }
        'b' { Cerrar-SegundoPlano }
        default { Write-Host 'Opción no válida.' }
    }
}

# --------------------------------------------------------------- 4. Temporales

function Get-CarpetasTemporales {
    @($env:TEMP, (Join-Path $env:SystemRoot 'Temp')) | Where-Object {
        # Solo carpetas llamadas Temp, por si la variable TEMP apunta a otro sitio.
        $_ -and $_ -match '\\Temp(\\\d+)?\\?$' -and (Test-Path -LiteralPath $_)
    } | Select-Object -Unique
}

# Recorre sin entrar en accesos directos ni uniones que apunten a otras carpetas.
function Get-TemporalesViejos($Raiz, $Limite) {
    $enlace = [IO.FileAttributes]::ReparsePoint
    $inicio = New-Object System.IO.DirectoryInfo($Raiz)
    if ($inicio.Attributes -band $enlace) { return }
    $pila = New-Object System.Collections.Stack
    $pila.Push($inicio)
    while ($pila.Count -gt 0) {
        $dir = $pila.Pop()
        try { $hijos = $dir.GetFileSystemInfos() } catch { continue }   # sin permiso: se deja
        foreach ($h in $hijos) {
            if ($h.Attributes -band $enlace) { continue }
            if ($h -is [IO.DirectoryInfo]) { $pila.Push($h); continue }
            if ($h.FullName.StartsWith("$PSScriptRoot\", [StringComparison]::OrdinalIgnoreCase)) { continue }
            if ($h.LastWriteTime -lt $Limite -and $h.CreationTime -lt $Limite) { $h }
        }
    }
}

function Borrar-Archivos($Archivos) {
    $r = @{ Borrados = 0; Bytes = [int64]0; Quedan = @() }
    foreach ($a in $Archivos) {
        $peso = $a.Length
        try {
            Remove-Item -LiteralPath $a.FullName -Force
            $r.Bytes += $peso
            $r.Borrados++
        } catch { $r.Quedan += $a }
    }
    return $r
}

function Limpiar-Temporales {
    $limite = (Get-Date).AddDays(-2)
    $archivos = @()
    foreach ($ruta in @(Get-CarpetasTemporales)) {
        $deAqui = @(Get-TemporalesViejos $ruta $limite)
        $mb = ($deAqui | Measure-Object Length -Sum).Sum / 1MB
        Write-Host ("  {0}: {1} archivos, {2:N1} MB" -f $ruta, $deAqui.Count, $mb)
        $archivos += $deAqui
    }
    if ($archivos.Count -eq 0) { Write-Host 'No hay temporales de más de 2 días.'; return }
    $total = ($archivos | Measure-Object Length -Sum).Sum / 1MB
    $texto = "Borrar {0} temporales de más de 2 días ({1:N1} MB como máximo)" -f $archivos.Count, $total
    if ($Simular) { Simulado $texto; return }
    if (-not (Confirmar "¿${texto}? No se pueden recuperar")) { return }
    Guardar-Antes
    $r = Borrar-Archivos $archivos
    $fallidos = $r.Quedan.Count
    $resumen = "Temporales: {0} borrados, {1:N1} MB liberados" -f $r.Borrados, ($r.Bytes / 1MB)
    if ($r.Borrados -gt 0) { Hecho $resumen } else { Fallo $resumen }
    if ($fallidos -gt 0) {
        Write-Host "  $fallidos archivos NO se borraron (normalmente porque están en uso)." -ForegroundColor Yellow
        Anotar 'AVISO' "$fallidos temporales no se pudieron borrar"
    }
}

# --------------------------------------------------------- 14. Caché de Windows

function Get-CachesWindows {
    # Solo cachés que Windows vuelve a crear. Fuera a propósito: Windows Update, controladores, navegadores,
    # iconos (pueden quedar en blanco) y Prefetch (vaciarlo hace más lento el arranque de los programas).
    $local = $env:LOCALAPPDATA; $comun = $env:ProgramData
    if (-not $local -or -not $comun) { throw 'Windows no dice dónde están sus carpetas de datos.' }
    @{ Nombre = 'las miniaturas de fotos y videos'; Rutas = @("$local\Microsoft\Windows\Explorer"); Patron = '^thumbcache_.+\.db$'; AlReiniciar = $true; Nota = 'se crean solas al abrir carpetas' }
    @{ Nombre = 'la caché de gráficos DirectX'; Rutas = @("$local\D3DSCache"); Patron = '.'; AlReiniciar = $false; Nota = 'se crea sola al abrir juegos y programas' }
    @{ Nombre = 'los informes de errores guardados'; Patron = '.'; AlReiniciar = $false; Nota = 'no los marques si estás investigando un fallo'
        Rutas = @("$local\Microsoft\Windows\WER\ReportArchive", "$local\Microsoft\Windows\WER\ReportQueue", "$comun\Microsoft\Windows\WER\ReportArchive", "$comun\Microsoft\Windows\WER\ReportQueue") }
}

function Borrar-AlReiniciar($Ruta) {
    # Windows guarda la orden y borra el archivo en el próximo arranque.
    if (-not ('Opt.Mover' -as [type])) {
        Add-Type -Namespace Opt -Name Mover -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool MoveFileExW(string origen, IntPtr destino, uint modo);
'@
    }
    return [Opt.Mover]::MoveFileExW($Ruta, [IntPtr]::Zero, 4)
}

function Limpiar-Cache {
    Write-Host 'Vacía cachés que Windows vuelve a crear solo. No toca los navegadores, Windows Update ni tus archivos.'
    Write-Host 'Libera espacio y arregla miniaturas estropeadas; no hace el equipo más rápido. Lo que vacíes puede tardar más la primera vez.'
    if ($OtraCuenta) { Fallo 'El programa se abrió con otra cuenta; vaciaría la caché equivocada.'; return }
    foreach ($c in @(Get-CachesWindows)) {
        $archivos = @(foreach ($ruta in $c.Rutas) {
            if (Test-Path -LiteralPath $ruta) { Get-TemporalesViejos $ruta ([datetime]::MaxValue) | Where-Object { $_.Name -match $c.Patron } }
        })
        if ($archivos.Count -eq 0) { Write-Host "  No hay nada que vaciar en $($c.Nombre)."; continue }
        $mb = [math]::Ceiling(($archivos | Measure-Object Length -Sum).Sum / 1MB)
        if ($Simular) { Simulado "Vaciaría $($c.Nombre) ($($archivos.Count) archivos, $mb MB)"; continue }
        if (-not (Confirmar "¿Vaciar $($c.Nombre) ($mb MB, $($c.Nota))?")) { continue }
        Guardar-Antes
        $r = Borrar-Archivos $archivos
        # Las carpetas que se han quedado vacías. Delete no borra ninguna que tenga algo dentro.
        foreach ($d in @($archivos | ForEach-Object { $_.DirectoryName } | Select-Object -Unique | Where-Object { $c.Rutas -notcontains $_ })) {
            try { [IO.Directory]::Delete($d) } catch { }
        }
        $luego = 0
        if ($c.AlReiniciar) { foreach ($a in $r.Quedan) { if (Borrar-AlReiniciar $a.FullName) { $luego++ } } }
        $resumen = "Vaciar $($c.Nombre): {0} borrados, {1:N1} MB liberados" -f $r.Borrados, ($r.Bytes / 1MB)
        if ($luego -gt 0) { $resumen += "; $luego en uso se borrarán al reiniciar" }
        if ($r.Borrados + $luego -gt 0) { Hecho $resumen } else { Fallo "$resumen. Están en uso." }
        $quedan = $r.Quedan.Count - $luego
        if ($quedan -gt 0) {
            Write-Host "  $quedan archivos NO se borraron (normalmente porque están en uso)." -ForegroundColor Yellow
            Anotar 'AVISO' "$quedan archivos de caché no se pudieron borrar"
        }
    }
    if (Quiere '¿Vaciar la caché DNS (direcciones de internet guardadas)?') { [void](Aplicar 'Vaciar la caché DNS' { Clear-DnsClientCache }) }
}

# --------------------------------------------------------- 5. Apps preinstaladas

$AppsOpcionales = [ordered]@{
    'Microsoft.BingNews'                     = 'Noticias'
    'Microsoft.BingWeather'                  = 'El tiempo'
    'Microsoft.GetHelp'                      = 'Obtener ayuda'
    'Microsoft.Getstarted'                   = 'Consejos'
    'Microsoft.MicrosoftSolitaireCollection' = 'Solitario'
    'Microsoft.WindowsFeedbackHub'           = 'Centro de opiniones'
    'Microsoft.WindowsMaps'                  = 'Mapas'
    'Microsoft.PowerAutomateDesktop'         = 'Power Automate'
    'Microsoft.Todos'                        = 'Microsoft To Do'
    'Clipchamp.Clipchamp'                    = 'Clipchamp (editor de video)'
    'MicrosoftTeams'                         = 'Teams personal (versión antigua)'
    'Microsoft.MicrosoftOfficeHub'           = 'Acceso a Microsoft 365 (no desinstala Office)'
    'Microsoft.People'                       = 'Contactos'
    'Microsoft.Microsoft3DViewer'            = 'Visor 3D'
    'Microsoft.MixedReality.Portal'          = 'Portal de realidad mixta'
    'Microsoft.SkypeApp'                     = 'Skype'
    'Microsoft.ZuneVideo'                    = 'Películas y TV'
    'Microsoft.GamingApp'                    = 'Xbox (di n si juegas)'
    'Microsoft.549981C3F5F10'                = 'Cortana'
    'Microsoft.Copilot'                      = 'Copilot'
}

function Quitar-Apps {
    Write-Host 'Se quitan solo para tu usuario. La opción 10 no las recupera: se reinstalan desde Microsoft Store.'
    if ($OtraCuenta) { Fallo 'El programa se abrió con otra cuenta; no se quitan apps.'; return }
    $encontradas = 0
    foreach ($id in $AppsOpcionales.Keys) {
        $paquete = Get-AppxPackage -Name $id
        if (-not $paquete) { continue }
        $encontradas++
        $nombre = $AppsOpcionales[$id]
        if (Quiere "¿Quitar ${nombre}?") {
            [void](Aplicar "Quitar la app $nombre ($id)" {
                $paquete | Remove-AppxPackage
                if (Get-AppxPackage -Name $id) { throw 'La app sigue instalada.' }
            })
        }
    }
    if ($encontradas -eq 0) { Write-Host 'No hay ninguna de las apps de la lista.' }
}

# ----------------------------------------------- 6. Animaciones y transparencias

function Reducir-Efectos {
    if (Quiere '¿Desactivar las transparencias?') {
        [void](Cambiar-Registro 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0)
    }
    if (Quiere '¿Desactivar las animaciones de ventanas y barra de tareas?') {
        [void](Cambiar-Registro 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'String')
        [void](Cambiar-Registro 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 0)
        [void](Aplicar 'Desactivar las animaciones de Windows (menús y contenido)' {
            if ($OtraCuenta) { throw 'El programa se abrió con otra cuenta.' }
            $lista = @(Leer-Respaldo)
            if (-not ($lista | Where-Object { $_.Clase -eq 'Animaciones' })) {
                $lista += [pscustomobject]@{ Clase = 'Animaciones'; Valor = (Leer-Animaciones) }
                Guardar-Respaldo $lista
            }
            Poner-Animaciones $false
        })
    }
    if (-not $Simular) { Write-Host 'Cierra sesión y vuelve a entrar para verlo todo aplicado.' }
}

# ------------------------------------------ 7. Sugerencias, widgets, búsqueda

function Quitar-Extras {
    $actual = 'HKCU:\Software\Microsoft\Windows\CurrentVersion'
    if (Quiere '¿Quitar sugerencias y apps promocionadas?') {
        $cdm = "$actual\ContentDeliveryManager"
        foreach ($n in 'SilentInstalledAppsEnabled', 'SystemPaneSuggestionsEnabled', 'SoftLandingEnabled',
                       'SubscribedContent-338388Enabled', 'SubscribedContent-338389Enabled',
                       'SubscribedContent-353694Enabled', 'SubscribedContent-353696Enabled') {
            [void](Cambiar-Registro $cdm $n 0)
        }
        if ($EsWin11) { [void](Cambiar-Registro "$actual\Explorer\Advanced" 'Start_IrisRecommendations' 0) }
    }
    if (Quiere '¿Quitar los resultados web de la búsqueda de Inicio?') {
        [void](Cambiar-Registro 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1)
        if (-not $EsWin11) { [void](Cambiar-Registro "$actual\Search" 'BingSearchEnabled' 0) }
    }
    if ($EsWin11) {
        if (Quiere '¿Desactivar los widgets?') {
            [void](Cambiar-Registro 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0)
        }
    } else {
        if (Quiere '¿Quitar "Noticias e intereses" de la barra de tareas?') {
            [void](Cambiar-Registro 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' 'EnableFeeds' 0)
        }
    }
    if (Quiere '¿Desactivar la grabación de juegos de Xbox? (di n si grabas partidas)') {
        [void](Cambiar-Registro 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0)
        [void](Cambiar-Registro "$actual\GameDVR" 'AppCaptureEnabled' 0)
    }
    if (-not $Simular) { Write-Host 'Reinicia para aplicarlo todo.' }
}

# -------------------------------------------------------------------- 8. Disco

function Get-TipoDiscoSistema {
    $numero = (Get-Partition -DriveLetter $env:SystemDrive.Substring(0, 1)).DiskNumber
    $fisico = Get-PhysicalDisk | Where-Object { "$($_.DeviceId)" -eq "$numero" }
    return "$($fisico.MediaType)"
}

function Optimizar-Disco {
    $letra = $env:SystemDrive.Substring(0, 1)
    try { $tipo = Get-TipoDiscoSistema }
    catch { Fallo "No se pudo leer el tipo de disco: $($_.Exception.Message)"; return }
    if ($tipo -eq 'SSD') {
        Write-Host "El disco $env:SystemDrive es SSD: se hace TRIM. No se desfragmenta."
        if (Quiere '¿Ejecutar TRIM?') {
            [void](Aplicar "TRIM en $env:SystemDrive" { Optimize-Volume -DriveLetter $letra -ReTrim -Verbose })
        }
    } elseif ($tipo -eq 'HDD') {
        Write-Host "El disco $env:SystemDrive es mecánico: se desfragmenta. Puede tardar horas."
        if (Quiere '¿Desfragmentar ahora?') {
            [void](Aplicar "Desfragmentar $env:SystemDrive" { Optimize-Volume -DriveLetter $letra -Defrag -Verbose })
        }
    } else {
        Write-Host "No se pudo saber si es SSD o mecánico (Windows informa '$tipo'), así que no se hace nada." -ForegroundColor Yellow
        Write-Host "Usa la herramienta de Windows 'Desfragmentar y optimizar unidades'."
    }
}

# ------------------------------------------------------------------ 9. Reparar

function Reparar-Windows {
    if ($Simular) { Simulado 'Ejecutaría DISM /RestoreHealth y después SFC /scannow.'; return }
    if (-not $EsAdmin) { Fallo 'Hace falta abrir el programa como administrador.'; return }
    Write-Host 'DISM puede descargar archivos de reparación de Microsoft. Puede tardar bastante; no apagues el equipo.'
    if (-not (Confirmar '¿Continuar?')) { return }
    Guardar-Antes
    & "$env:SystemRoot\System32\Dism.exe" /Online /Cleanup-Image /RestoreHealth
    $codigo = $LASTEXITCODE
    if ($codigo -eq 0) { Hecho 'DISM terminó correctamente.' }
    elseif ($codigo -eq 3010) { Hecho 'DISM terminó; hay que reiniciar.' }
    else { Fallo "DISM falló (código $codigo). Detalles en $env:SystemRoot\Logs\DISM\dism.log" }
    & "$env:SystemRoot\System32\sfc.exe" /scannow
    $codigo = $LASTEXITCODE
    if ($codigo -eq 0) {
        Write-Host 'SFC terminó. Lee su mensaje de arriba: ahí dice si encontró o reparó daños.'
        Anotar 'HECHO' 'SFC terminó (código 0)'
    } else {
        Fallo "SFC terminó con error (código $codigo). Lee su mensaje de arriba."
    }
}

# ----------------------------------------------------------------- 10. Deshacer

function Deshacer-Cambios {
    $lista = @(Leer-Respaldo)
    if ($lista.Count -eq 0) { Write-Host 'No hay ajustes que deshacer.'; return }
    Write-Host 'Ajustes que se restaurarán:'
    foreach ($c in $lista) {
        if ($c.Clase -eq 'Animaciones') { Write-Host '  Animaciones de Windows' }
        else { Write-Host "  $($c.Ruta)\$($c.Nombre)" }
    }
    if ($Simular) { Simulado "Restauraría $($lista.Count) ajustes a su valor original."; return }
    if (-not (Confirmar "¿Restaurar estos $($lista.Count) ajustes?")) { return }
    $pendientes = @()
    foreach ($c in $lista) {
        $que = 'Animaciones de Windows'
        try {
            if ($c.Clase -eq 'Animaciones') {
                Poner-Animaciones ([bool]$c.Valor)
            } else {
                $que = "$($c.Ruta)\$($c.Nombre)"
                if (-not (Test-RutaPermitida $c.Ruta $c.Nombre)) { throw 'No es una clave que cambie este programa.' }
                if ($c.Existia) { Escribir-Valor $c.Ruta $c.Nombre $c.Valor $c.Tipo }
                else { Borrar-Valor $c.Ruta $c.Nombre }
            }
            Anotar 'RESTAURADO' $que
        } catch {
            $pendientes += $c
            Fallo "No se restauró $que -> $($_.Exception.Message)"
        }
    }
    Guardar-Respaldo $pendientes
    if ($pendientes.Count -eq 0) { Write-Host 'Todos los ajustes restaurados. Reinicia el equipo.' -ForegroundColor Green }
    else { Write-Host "$($pendientes.Count) ajustes NO se restauraron. Siguen guardados para reintentar." -ForegroundColor Red }
}

# ----------------------------------------------------------- 11. Antes y después

function Comparar-AntesDespues {
    if (-not (Test-Path -LiteralPath $Antes)) { Write-Host 'Todavía no has aplicado ningún cambio: no hay nada que comparar.'; return }
    $a = Get-Content -LiteralPath $Antes -Raw -Encoding UTF8 | ConvertFrom-Json
    $b = Medir
    Write-Host ("`n{0,-32}{1,18}{2,18}" -f '', 'Antes', 'Ahora')
    Write-Host ("{0,-32}{1,18}{2,18}" -f 'Fecha', $a.Fecha, $b.Fecha)
    Write-Host ("{0,-32}{1,18:N2}{2,18:N2}" -f 'RAM en uso (GB)', $a.RamUsadaGB, $b.RamUsadaGB)
    Write-Host ("{0,-32}{1,18}{2,18}" -f 'Procesos en ejecución', $a.Procesos, $b.Procesos)
    Write-Host ("{0,-32}{1,18}{2,18}" -f 'Programas de inicio activos', $a.Inicio, $b.Inicio)
    Write-Host ("{0,-32}{1,18}{2,18}" -f 'Minutos desde el arranque', $a.MinEncendido, $b.MinEncendido)
    Write-Host "`nPara comparar con justicia: reinicia, espera 5 minutos y abre los mismos programas."
}

# ------------------------------------------------- 12. Respaldo de archivos

function Get-CarpetasPersonales {
    $descargas = Join-Path $env:USERPROFILE 'Downloads'
    try {
        $v = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders').'{374DE290-123F-4565-9164-39C4925E467B}'
        if ($v) { $descargas = [Environment]::ExpandEnvironmentVariables($v) }
    } catch { }   # sin valor propio: se usa la carpeta Downloads del perfil
    $todas = [ordered]@{
        'Escritorio' = [Environment]::GetFolderPath('Desktop')
        'Documentos' = [Environment]::GetFolderPath('MyDocuments')
        'Descargas'  = $descargas
        'Imagenes'   = [Environment]::GetFolderPath('MyPictures')
        'Videos'     = [Environment]::GetFolderPath('MyVideos')
        'Musica'     = [Environment]::GetFolderPath('MyMusic')
    }
    foreach ($n in $todas.Keys) {
        if ($todas[$n] -and (Test-Path -LiteralPath $todas[$n])) {
            [pscustomobject]@{ Nombre = $n; Ruta = $todas[$n] }
        }
    }
}

function Test-Dentro($Hija, $Madre) {
    $s = [IO.Path]::DirectorySeparatorChar
    return ($Hija.TrimEnd($s) + $s).StartsWith($Madre.TrimEnd($s) + $s, [StringComparison]::OrdinalIgnoreCase)
}

# Junciones y enlaces simbólicos. Los archivos en la nube (OneDrive) no cuentan como enlace.
function Test-Enlace($Elemento) {
    if (-not ($Elemento.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
    # La clase se lee del listado de la carpeta, sin entrar. Los accesos antiguos de Windows ("My Music" dentro de
    # Documentos) no dejan entrar, y sin esto parecerían carpetas ilegibles. Los archivos de OneDrive no son enlaces.
    try {
        if (-not ('Opt.Enlace' -as [type])) {
            Add-Type -Namespace Opt -Name Enlace -MemberDefinition @'
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 4)] public struct Datos {
    public uint Atributos; public long Creado, Usado, Escrito; public uint TamAlto, TamBajo, Etiqueta, Otro;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Nombre;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string Corto; }
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr FindFirstFileW(string ruta, out Datos datos);
[DllImport("kernel32.dll")] static extern bool FindClose(IntPtr h);
public static bool Es(string ruta) {
    if (ruta.Length > 1 && ruta[1] == ':') ruta = @"\\?\" + ruta;
    Datos d; IntPtr h = FindFirstFileW(ruta, out d);
    if (h == new IntPtr(-1)) throw new System.ComponentModel.Win32Exception();
    FindClose(h);
    return (d.Atributos & 0x400) != 0 && (d.Etiqueta & 0x20000000) != 0; }
'@
        }
        return [Opt.Enlace]::Es($Elemento.FullName)
    } catch { }   # si no se puede, se pregunta de la otra forma
    try { $tipo = (Get-Item -LiteralPath $Elemento.FullName -Force).LinkType } catch { return $false }
    return ($tipo -eq 'Junction' -or $tipo -eq 'SymbolicLink')
}

function Get-ArchivosRespaldo($Raiz) {
    $pila = New-Object System.Collections.Stack
    $pila.Push((New-Object System.IO.DirectoryInfo($Raiz)))
    while ($pila.Count -gt 0) {
        $dir = $pila.Pop()
        try { $hijos = $dir.GetFileSystemInfos() }
        catch {
            [pscustomobject]@{ Ruta = $dir.FullName; Bytes = 0; Ilegible = $true }
            continue
        }
        foreach ($h in $hijos) {
            if (Test-Enlace $h) { continue }
            if ($h -is [IO.DirectoryInfo]) { $pila.Push($h) }
            else { [pscustomobject]@{ Ruta = $h.FullName; Bytes = $h.Length; Ilegible = $false } }
        }
    }
}

# Devuelve el motivo por el que el destino no sirve, o nada si sirve.
function Test-Destino($Destino, $Carpetas) {
    if ($Destino -notmatch '^[A-Za-z]:\\') { return 'Escribe una ruta con letra de unidad, por ejemplo E:\Respaldos' }
    if ($Destino.Substring(0, 2) -eq $env:SystemDrive) { return "No sirve $env:SystemDrive, el disco de Windows: una reinstalación lo borraría. Usa otro disco." }
    if (-not (Test-Path -LiteralPath $Destino.Substring(0, 3))) { return 'Esa unidad no está conectada.' }
    foreach ($c in $Carpetas) {
        if (Test-Dentro $Destino $c.Ruta) { return "El destino está dentro de '$($c.Ruta)', que es una de las carpetas a copiar." }
    }
}

function Test-MismoDisco($Letra) {
    try {
        $destino = (Get-Partition -DriveLetter $Letra).DiskNumber
        $sistema = (Get-Partition -DriveLetter $env:SystemDrive.Substring(0, 1)).DiskNumber
        return ($destino -eq $sistema)
    } catch { return $false }   # unidades de red o algunas USB no informan partición
}

function Get-DatosUnidad($Letra) {
    $u = New-Object System.IO.DriveInfo($Letra)
    return @{ Libre = $u.AvailableFreeSpace; Formato = $u.DriveFormat }
}

# Solo copia: nunca usa /MIR, /PURGE ni /MOVE.
function Copiar-Carpeta($Desde, $Hacia, $Detalle) {
    & "$env:SystemRoot\System32\robocopy.exe" $Desde $Hacia /E /XJ /R:1 /W:1 /FFT /NP /NDL /TEE "/LOG+:$Detalle" | Out-Host
    return $LASTEXITCODE
}

function Respaldar-Archivos {
    Write-Host 'Copia tus carpetas personales a otro disco. No borra ni cambia los originales.'
    Write-Host 'NO incluye programas, contraseñas, favoritos del navegador ni carpetas que no aparezcan abajo.'
    if ($OtraCuenta) { Fallo 'El programa se abrió con otra cuenta; copiaría los archivos equivocados.'; return }
    $separador = [IO.Path]::DirectorySeparatorChar

    $pedidas = @(Get-CarpetasPersonales)
    if (-not $Simular) {
        $n = 1
        while ($true) {
            $extra = (Read-Host 'Otra carpeta que quieras incluir (Enter para seguir)').Trim().Trim('"')
            if (-not $extra) { break }
            if ($extra -match '^[A-Za-z]:\\?$' -or -not (Test-Path -LiteralPath $extra -PathType Container)) {
                Write-Host '  Escribe la ruta de una carpeta que exista (no una unidad entera).' -ForegroundColor Yellow
                continue
            }
            $pedidas += [pscustomobject]@{ Nombre = "Otra$n"; Ruta = (Get-Item -LiteralPath $extra).FullName }
            $n++
        }
    }

    # Sin repetir carpetas que ya estén dentro de otra.
    $carpetas = @()
    foreach ($p in ($pedidas | Sort-Object { $_.Ruta.TrimEnd($separador).Length })) {
        if (-not ($carpetas | Where-Object { Test-Dentro $p.Ruta $_.Ruta })) {
            $carpetas += [pscustomobject]@{ Nombre = $p.Nombre; Ruta = (New-Object System.IO.DirectoryInfo($p.Ruta)).FullName.TrimEnd($separador); Archivos = @() }
        }
    }

    Write-Host 'Calculando el tamaño...'
    $cuantos = 0; $total = 0; $grandes = 0; $ilegibles = @()
    foreach ($c in $carpetas) {
        $todo = @(Get-ArchivosRespaldo $c.Ruta)
        $c.Archivos = @($todo | Where-Object { -not $_.Ilegible })
        $ilegibles += @($todo | Where-Object { $_.Ilegible } | ForEach-Object { $_.Ruta })
        $bytes = ($c.Archivos | Measure-Object Bytes -Sum).Sum
        $cuantos += $c.Archivos.Count
        $total += $bytes
        $grandes += @($c.Archivos | Where-Object { $_.Bytes -ge 4GB }).Count
        Write-Host ("  {0,-11} {1,8} archivos {2,9:N2} GB   {3}" -f $c.Nombre, $c.Archivos.Count, ($bytes / 1GB), $c.Ruta)
    }
    foreach ($r in $ilegibles) { Write-Host "  No se puede leer, quedaría fuera: $r" -ForegroundColor Yellow }
    if ($cuantos -eq 0) { Write-Host 'No hay archivos que copiar.'; return }
    $resumen = "{0} archivos ({1:N2} GB)" -f $cuantos, ($total / 1GB)
    if ($Simular) { Simulado "Copiaría $resumen al disco que indiques. Para hacerlo, pasa a modo real con S."; return }

    $base = (Read-Host 'Carpeta de destino en OTRO disco, por ejemplo E:\Respaldos (Enter para cancelar)').Trim().Trim('"')
    if (-not $base) { return }
    $problema = Test-Destino $base $carpetas
    if ($problema) { Fallo $problema; return }
    $letra = $base.Substring(0, 1)
    if (Test-MismoDisco $letra) {
        Write-Host 'AVISO: es otra partición del MISMO disco. Si el disco falla o se reinstala, puedes perder la copia.' -ForegroundColor Yellow
        if (-not (Confirmar '¿Seguir de todos modos?')) { return }
    }
    $unidad = Get-DatosUnidad $letra
    if ($unidad.Libre -lt $total * 1.02) {
        Fallo ("No cabe: hacen falta {0:N2} GB y hay {1:N2} GB libres." -f ($total / 1GB), ($unidad.Libre / 1GB))
        return
    }
    if ($unidad.Formato -eq 'FAT32' -and $grandes -gt 0) {
        Write-Host "AVISO: el disco es FAT32 y $grandes archivos de 4 GB o más NO se podrán copiar." -ForegroundColor Yellow
    }
    $destino = Join-Path $base ("Respaldo_{0:yyyy-MM-dd_HHmmss}" -f (Get-Date))
    if (-not (Confirmar "¿Copiar $resumen a ${destino}?")) { return }

    try { New-Item -ItemType Directory -Path $destino -Force | Out-Null }
    catch { Fallo "No se pudo crear la carpeta de destino: $($_.Exception.Message)"; return }
    $detalle = Join-Path $destino 'respaldo_detalle.log'
    $errorCopia = $false
    foreach ($c in $carpetas) {
        $codigo = Copiar-Carpeta $c.Ruta (Join-Path $destino $c.Nombre) $detalle
        if ($codigo -ge 8) { $errorCopia = $true }
    }

    Write-Host 'Comprobando la copia...'
    $faltan = New-Object 'System.Collections.Generic.List[string]'
    foreach ($c in $carpetas) {
        foreach ($a in $c.Archivos) {
            $bien = $false
            try {
                $relativa = $a.Ruta.Substring($c.Ruta.Length).TrimStart($separador)
                $copia = New-Object System.IO.FileInfo([IO.Path]::Combine($destino, $c.Nombre, $relativa))
                $bien = $copia.Exists -and $copia.Length -eq $a.Bytes
            } catch { }   # no se pudo comprobar: cuenta como fallo
            if (-not $bien) { $faltan.Add($a.Ruta) }
        }
    }

    if ($faltan.Count -eq 0 -and $ilegibles.Count -eq 0 -and -not $errorCopia) {
        Hecho "Respaldo completo: $resumen en $destino (comprobado por nombre y tamaño)."
        return
    }
    Fallo "El respaldo está INCOMPLETO: $($faltan.Count) archivos sin copiar o sin comprobar y $($ilegibles.Count) carpetas ilegibles. Destino: $destino"
    $faltan | Select-Object -First 10 | ForEach-Object { Write-Host "    $_" -ForegroundColor Yellow }
    Write-Host "  Detalle en $detalle. No borres los originales ni reinstales todavía."
}

# ------------------------------------------------------------ 13. Pulso de Disco

function Abrir-PulsoDisco {
    $ruta = Join-Path $PSScriptRoot 'PulsoDisco.ps1'
    if (-not (Test-Path -LiteralPath $ruta)) { Fallo 'Falta PulsoDisco.ps1. Copia toda la carpeta del programa.'; return }
    $argumentos = "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ruta`""
    if ($Simular) {
        $argumentos += ' -SinVelocidad'
        Write-Host 'En simulación puedes ver la salud, pero no la prueba de velocidad (escribe un archivo temporal).'
    }
    # Ventana aparte: el menú sigue disponible y nada se bloquea.
    $proceso = Start-Process -FilePath 'powershell.exe' -ArgumentList $argumentos -PassThru
    [void]$proceso.Handle   # sin esto, Windows no conserva el código de salida
    Write-Host 'Abriendo Pulso de Disco en otra ventana...'
    if ($proceso.WaitForExit(4000) -and $proceso.ExitCode -ne 0) { Fallo "Pulso de Disco se cerró al abrir (código $($proceso.ExitCode)). Mira $Registro" }
}

# --------------------------------------------------------------------- Menú

if ($SoloFunciones) { return }

$Menu = @(
    @('VER CÓMO ESTÁ EL EQUIPO', @(
        @('1', 'Diagnóstico', 'qué lo hace lento'),
        @('13', 'Pulso de Disco', 'salud y velocidad de los discos'),
        @('11', 'Comparar', 'antes y después de los cambios'))),
    @('ANTES DE CAMBIAR NADA', @(
        @('12', 'Respaldar mis archivos', 'copia en otro disco'),
        @('2', 'Punto de restauración', 'guarda el estado de Windows'))),
    @('OPTIMIZAR', @(
        @('3', 'Programas de inicio', 'y en segundo plano'),
        @('4', 'Limpiar temporales', 'solo los de más de 2 días'),
        @('14', 'Limpiar caché', 'la de Windows, no los navegadores'),
        @('5', 'Quitar apps', 'las que vienen preinstaladas'),
        @('6', 'Reducir efectos', 'animaciones y transparencias'),
        @('7', 'Quitar extras', 'sugerencias, widgets y resultados web'),
        @('8', 'Optimizar el disco', 'TRIM o desfragmentar'))),
    @('REPARAR Y VOLVER ATRÁS', @(
        @('9', 'Reparar Windows', 'DISM y SFC'),
        @('10', 'Deshacer los ajustes', 'vuelve a los valores guardados')))
)

function Mostrar-Menu {
    Clear-Host
    $linea = '─' * 64
    Write-Host ''
    Write-Host '   OPTIMIZADOR' -ForegroundColor Cyan -NoNewline
    Write-Host '  para Windows 10 y 11' -ForegroundColor Gray
    Write-Host "   $linea" -ForegroundColor DarkCyan
    if ($Simular) {
        Write-Host '   SIMULACIÓN ' -ForegroundColor Black -BackgroundColor Green -NoNewline
        Write-Host '  No se cambia nada. Pulsa S para aplicar de verdad.' -ForegroundColor Green
    } else {
        Write-Host '   MODO REAL ' -ForegroundColor Black -BackgroundColor Yellow -NoNewline
        Write-Host '  Se aplican los cambios, preguntando antes. S vuelve a simular.' -ForegroundColor Yellow
    }
    if (-not $EsAdmin) { Write-Host '   Sin permisos de administrador: solo se permite la simulación.' -ForegroundColor Yellow }
    if ($OtraCuenta) { Write-Host '   AVISO: se abrió con una cuenta distinta a la de tu sesión. Los ajustes de tu usuario no se cambiarán.' -ForegroundColor Yellow }
    foreach ($grupo in $Menu) {
        Write-Host ''
        Write-Host "   $($grupo[0])" -ForegroundColor DarkCyan
        foreach ($o in $grupo[1]) {
            Write-Host ('   {0,3}  ' -f $o[0]) -ForegroundColor Cyan -NoNewline
            Write-Host ('{0,-24}' -f $o[1]) -ForegroundColor White -NoNewline
            Write-Host $o[2] -ForegroundColor Gray
        }
    }
    Write-Host ''
    Write-Host "   $linea" -ForegroundColor DarkCyan
    Write-Host '     S  ' -ForegroundColor Cyan -NoNewline; Write-Host 'Cambiar entre simulación y modo real' -ForegroundColor White
    Write-Host '     0  ' -ForegroundColor Cyan -NoNewline; Write-Host 'Salir' -ForegroundColor White
}

# La consola normal tiene 30 líneas y el menú ocupa algunas más: se agranda si cabe en la pantalla.
try {
    $consola = $Host.UI.RawUI
    $alto = [Math]::Min(39, $consola.MaxPhysicalWindowSize.Height)
    if ($consola.WindowSize.Height -lt $alto) {
        $medida = $consola.WindowSize; $medida.Height = $alto
        $consola.WindowSize = $medida
    }
} catch { }   # otras consolas no lo permiten; el menú funciona igual

do {
    Mostrar-Menu
    $opcion = (Read-Host "`n   Elige una opción").Trim()
    try {
        switch ($opcion) {
            '1'  { & (Join-Path $PSScriptRoot 'Diagnostico.ps1') }
            '2'  { Crear-PuntoRestauracion }
            '3'  { Administrar-Inicio }
            '4'  { Limpiar-Temporales }
            '5'  { Quitar-Apps }
            '6'  { Reducir-Efectos }
            '7'  { Quitar-Extras }
            '8'  { Optimizar-Disco }
            '9'  { Reparar-Windows }
            '10' { Deshacer-Cambios }
            '11' { Comparar-AntesDespues }
            '12' { Respaldar-Archivos }
            '13' { Abrir-PulsoDisco }
            '14' { Limpiar-Cache }
            's'  {
                if (-not $EsAdmin) { Write-Host 'Hace falta abrir el programa como administrador.' }
                else {
                    $Simular = -not $Simular
                    if (-not $Simular) { Write-Host 'Antes de cambiar nada: usa 12 (respaldar archivos) y 2 (punto de restauración).' -ForegroundColor Yellow }
                }
            }
            '0'  { }
            default { Write-Host 'Opción no válida.' }
        }
    } catch {
        Fallo "La opción $opcion no terminó: $($_.Exception.Message)"
    }
    # Pausa para leer el resultado: el menú limpia la pantalla.
    if ($opcion -ne '0' -and -not ($opcion -eq 's' -and $Simular -and $EsAdmin)) { Read-Host "`nPresiona Enter para volver al menú" | Out-Null }
} while ($opcion -ne '0')

Write-Host "Registro de cambios: $Registro"
Read-Host 'Presiona Enter para cerrar' | Out-Null
[Environment]::Exit(0)
