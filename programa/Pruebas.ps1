# Pruebas del optimizador. Se ejecuta SIN administrador.
# Solo escribe en carpetas temporales propias y en una clave de registro de prueba,
# y lo borra todo al terminar (salvo pruebas.txt y las imágenes de capturas_pulso).
#Requires -Version 5.1
param([switch]$Automatico)   # sin preguntas y con código de salida: lo usa GitHub

$ErrorActionPreference = 'Stop'
$resultados = New-Object 'System.Collections.Generic.List[string]'

function Comprobar($Nombre, [bool]$Bien, $Detalle = '') {
    $estado = 'FALLA'; $color = 'Red'
    if ($Bien) { $estado = 'OK'; $color = 'Green' }
    $linea = "[$estado] $Nombre"
    if ($Detalle) { $linea += "  ($Detalle)" }
    $resultados.Add($linea)
    Write-Host $linea -ForegroundColor $color
}

function Titulo($Texto) { $resultados.Add(''); $resultados.Add("== $Texto =="); Write-Host "`n== $Texto ==" }

# ------------------------------------------------------------------- Sintaxis
Titulo 'Sintaxis'
Comprobar 'Se usa PowerShell 5.1' ($PSVersionTable.PSVersion.Major -eq 5) "$($PSVersionTable.PSVersion)"
$sintaxisBien = $true
foreach ($f in 'Comun.ps1', 'OptimizadorW11.ps1', 'Diagnostico.ps1', 'PulsoDisco.ps1', 'Clonador.ps1', 'PruebasClonador.ps1', 'VentanaOptimizador.ps1', 'Comprobar.ps1', 'Pruebas.ps1', 'PruebasPulso.ps1', 'PruebasVentana.ps1') {
    $tokens = $null; $errores = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot $f), [ref]$tokens, [ref]$errores)
    $detalle = ''
    if ($errores.Count) {
        $sintaxisBien = $false
        $detalle = "línea $($errores[0].Extent.StartLineNumber): $($errores[0].Message)"
    }
    Comprobar "Sintaxis de $f" ($errores.Count -eq 0) $detalle
}

$trabajo = Join-Path $env:TEMP "OptimizadorW11_pruebas_$PID"
$claveP = 'HKCU:\Software\OptimizadorW11_Prueba'

if ($sintaxisBien) {
    try {
        . (Join-Path $PSScriptRoot 'OptimizadorW11.ps1') -SoloFunciones
        New-Item -ItemType Directory -Path $trabajo -Force | Out-Null
        $Carpeta  = $trabajo
        $Respaldo = Join-Path $trabajo 'respaldo.json'
        $Registro = Join-Path $trabajo 'registro.log'
        $Antes    = Join-Path $trabajo 'antes.json'

        # ----------------------------------------------------------- Diagnóstico
        Titulo 'Diagnóstico'
        & (Join-Path $PSScriptRoot 'Diagnostico.ps1')
        $informeRuta = Join-Path $PSScriptRoot 'diagnostico.txt'
        $texto = Get-Content -LiteralPath $informeRuta -Raw -Encoding UTF8
        Comprobar 'El diagnóstico genera el informe' ($texto -match 'EN ORDEN DE IMPACTO')
        $sinLeer = @($texto -split "`r?`n" | Where-Object { $_ -match 'NO SE PUDO LEER' })
        # Windows Server no tiene Centro de seguridad; en Windows 10 y 11 sí debe leerse todo.
        if ((Get-CimInstance Win32_OperatingSystem).ProductType -ne 1 -and $texto -match 'Fallaron: Energía y antivirus\.' -and $sinLeer.Count -eq 1) { Comprobar 'Se leyó todo menos el antivirus, que Windows Server no informa' $true }
        else { Comprobar 'Todas las secciones se pudieron leer (sin administrador puede fallar alguna)' ($sinLeer.Count -eq 0) ($sinLeer -join ' / ') }

        # ------------------------------------------------------------ Simulación
        Titulo 'Modo simulación'
        $Simular = $true
        function Confirmar($Pregunta) { throw "La simulación no debe preguntar: $Pregunta" }
        $vigilados = @(
            'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize|EnableTransparency',
            'HKCU:\Control Panel\Desktop\WindowMetrics|MinAnimate',
            'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced|TaskbarAnimations',
            'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager|SilentInstalledAppsEnabled',
            'HKCU:\Software\Policies\Microsoft\Windows\Explorer|DisableSearchBoxSuggestions',
            'HKLM:\SOFTWARE\Policies\Microsoft\Dsh|AllowNewsAndInterests',
            'HKCU:\System\GameConfigStore|GameDVR_Enabled'
        )
        function Foto {
            foreach ($v in $vigilados) {
                $r, $n = $v -split '\|'
                $x = Leer-Valor $r $n
                "$v=$($x.Existe):$(Texto-Valor $x.Valor)"
            }
            foreach ($e in @(Get-ElementosInicio)) { "$($e.Nombre)|$($e.Origen)|$($e.Activo)" }
        }
        $centinela = Join-Path $env:TEMP "optimizador_centinela_$PID.tmp"
        Set-Content -LiteralPath $centinela -Value 'prueba'
        (Get-Item -LiteralPath $centinela).CreationTime = (Get-Date).AddDays(-3)
        (Get-Item -LiteralPath $centinela).LastWriteTime = (Get-Date).AddDays(-3)
        $antesFoto = @(Foto) -join "`n"
        foreach ($funcion in 'Crear-PuntoRestauracion', 'Administrar-Inicio', 'Limpiar-Temporales', 'Limpiar-Cache', 'Quitar-Apps',
                             'Reducir-Efectos', 'Quitar-Extras', 'Optimizar-Disco', 'Reparar-Windows', 'Deshacer-Cambios', 'Respaldar-Archivos') {
            try { & $funcion | Out-Host; Comprobar "Simulación de $funcion" $true }
            catch { Comprobar "Simulación de $funcion" $false $_.Exception.Message }
        }
        $errores = @(Get-Content -LiteralPath $Registro -Encoding UTF8 | Where-Object { $_ -like '*| ERROR |*' })
        Comprobar 'La simulación no registró errores' ($errores.Count -eq 0) ($errores -join ' / ')
        Comprobar 'La simulación no cambió el registro ni el inicio' ($antesFoto -ceq (@(Foto) -join "`n"))
        Comprobar 'La simulación no borró temporales' (Test-Path -LiteralPath $centinela)
        Comprobar 'La simulación no creó respaldo' (-not (Test-Path -LiteralPath $Respaldo))
        Remove-Item -LiteralPath $centinela -Force

        # ------------------------------------------------------ Guardar y deshacer
        Titulo 'Guardar y deshacer (clave de prueba)'
        $Simular = $false
        function Confirmar($Pregunta) { return $true }
        function Guardar-Antes { }
        $originales = @(
            @{ N = 'Numero'; V = 5; T = 'DWord'; Nuevo = 0 },
            @{ N = 'Texto'; V = 'hola'; T = 'String'; Nuevo = 'adios' },
            @{ N = 'Bytes'; V = [byte[]](2, 0, 255); T = 'Binary'; Nuevo = [byte[]](3, 0, 0) },
            @{ N = 'Ruta'; V = '%TEMP%\x'; T = 'ExpandString'; Nuevo = 'y' },
            @{ N = 'Lista'; V = [string[]]('a', 'b'); T = 'MultiString'; Nuevo = [string[]]('c') }
        )
        foreach ($o in $originales) { Escribir-Valor $claveP $o.N $o.V $o.T }
        foreach ($o in $originales) {
            Comprobar "Cambia $($o.T)" (Cambiar-Registro $claveP $o.N $o.Nuevo $o.T)
        }
        Comprobar 'Crea un valor que no existía' (Cambiar-Registro $claveP 'Inventado' 1)
        [void](Cambiar-Registro $claveP 'Numero' 7)   # segundo cambio: debe conservar el primer original
        Deshacer-Cambios | Out-Host
        foreach ($o in $originales) {
            $x = Leer-Valor $claveP $o.N
            $bien = $x.Existe -and $x.Tipo -eq $o.T -and (Texto-Valor $x.Valor) -ceq (Texto-Valor $o.V)
            Comprobar "Restaura $($o.T) con su valor y tipo" $bien "$(Texto-Valor $x.Valor)"
        }
        Comprobar 'Borra el valor que no existía' (-not (Leer-Valor $claveP 'Inventado').Existe)
        Comprobar 'No quedan ajustes pendientes' (@(Leer-Respaldo).Count -eq 0)

        # ------------------------------------------------------- Limpieza real
        Titulo 'Borrado de temporales (en una carpeta de prueba)'
        $zona = Join-Path $trabajo 'zona con espacios'
        $fuera = Join-Path $trabajo 'fuera'
        New-Item -ItemType Directory -Path $zona, $fuera -Force | Out-Null
        $viejo = Join-Path $zona 'viejo.tmp'
        $nuevo = Join-Path $zona 'nuevo.tmp'
        $ajeno = Join-Path $fuera 'mi documento.txt'
        foreach ($f in $viejo, $nuevo, $ajeno) { Set-Content -LiteralPath $f -Value 'x' }
        foreach ($f in $viejo, $ajeno) {
            (Get-Item -LiteralPath $f).CreationTime = (Get-Date).AddDays(-5)
            (Get-Item -LiteralPath $f).LastWriteTime = (Get-Date).AddDays(-5)
        }
        $union = Join-Path $zona 'enlace'
        New-Item -ItemType Junction -Path $union -Target $fuera | Out-Null
        function Get-CarpetasTemporales { $zona }
        Limpiar-Temporales | Out-Host
        Comprobar 'Borra el archivo de más de 2 días' (-not (Test-Path -LiteralPath $viejo))
        Comprobar 'Conserva el archivo reciente' (Test-Path -LiteralPath $nuevo)
        Comprobar 'No entra en enlaces a otras carpetas' (Test-Path -LiteralPath $ajeno)
        # ------------------------------------------------- Caché (en una carpeta de prueba)
        Titulo 'Vaciado de la caché de Windows (en una carpeta de prueba)'
        $reales = @(Get-CachesWindows | ForEach-Object { $_.Rutas })
        Comprobar 'Solo mira carpetas de caché de Windows' ($reales.Count -eq 6 -and -not @($reales | Where-Object { $_ -notmatch '\\(Microsoft\\Windows\\(Explorer|WER\\Report(Archive|Queue))|D3DSCache)$' }).Count) ($reales -join '; ')
        $cache = Join-Path $trabajo 'cache'; New-Item -ItemType Directory -Path "$cache\mini", "$cache\graficos\juego", "$cache\graficos\mezcla" -Force | Out-Null
        foreach ($f in 'mini\thumbcache_96.db', 'mini\thumbcache_usada.db', 'mini\iconcache_16.db', 'graficos\juego\a [1].bin', 'graficos\mezcla\b.bin') { Set-Content -LiteralPath "$cache\$f" -Value 'x' }
        New-Item -ItemType Junction -Path "$cache\graficos\enlace" -Target $fuera | Out-Null
        function Get-CachesWindows {
            @{ Nombre = 'las miniaturas de prueba'; Rutas = @("$cache\mini"); Patron = '^thumbcache_.+\.db$'; AlReiniciar = $true; Nota = 'x' }
            @{ Nombre = 'los gráficos de prueba'; Rutas = @("$cache\graficos", "$cache\no existe"); Patron = '.'; AlReiniciar = $false; Nota = 'x' }
        }
        $pedidos = @(); function Borrar-AlReiniciar($Ruta) { $script:pedidos += $Ruta; return $true }   # aquí no se programa nada de verdad
        $script:pedidos = @(); function Clear-DnsClientCache { }
        $abierto = [IO.File]::Open("$cache\mini\thumbcache_usada.db", 'Open', 'Read', 'Read')
        try { Limpiar-Cache | Out-Host } finally { $abierto.Close() }
        Comprobar 'Vacía las miniaturas y respeta los iconos' (-not (Test-Path -LiteralPath "$cache\mini\thumbcache_96.db") -and (Test-Path -LiteralPath "$cache\mini\iconcache_16.db"))
        Comprobar 'Lo que está en uso queda para el reinicio, y nada más' ($script:pedidos.Count -eq 1 -and $script:pedidos[0] -like '*thumbcache_usada.db') ($script:pedidos -join '; ')
        Comprobar 'Vacía los gráficos y sus carpetas, sin entrar en enlaces' (-not (Test-Path -LiteralPath "$cache\graficos\juego") -and (Test-Path -LiteralPath "$cache\graficos") -and (Test-Path -LiteralPath $ajeno))
        [System.IO.Directory]::Delete("$cache\graficos\enlace")
        # --------------------------------------------- Respaldo (en carpetas de prueba)
        Titulo 'Respaldo de archivos (en una carpeta de prueba)'
        $copias = Join-Path $trabajo 'destino con espacios'
        New-Item -ItemType Directory -Path $copias, (Join-Path $zona 'sub carpeta') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $zona 'sub carpeta\foto [1].jpg') -Value 'foto'
        # Como "My Music" en Documentos: un acceso que no deja entrar. No es un archivo perdido.
        $cerrado = Join-Path $zona 'My Music'
        New-Item -ItemType Junction -Path $cerrado -Target $fuera | Out-Null
        & "$env:SystemRoot\System32\icacls.exe" $cerrado /deny '*S-1-1-0:(RD)' /L /Q | Out-Null
        function Get-CarpetasPersonales { [pscustomobject]@{ Nombre = 'Documentos'; Ruta = $zona } }
        function Test-Destino($Destino, $Carpetas) { }   # la prueba copia dentro del disco de Windows
        function Test-MismoDisco($Letra) { $false }
        $teclas = New-Object System.Collections.Queue
        $teclas.Enqueue(''); $teclas.Enqueue($copias)
        function Read-Host { param($Prompt) $teclas.Dequeue() }
        Respaldar-Archivos | Out-Host
        Remove-Item -Path Function:\Read-Host
        $hecho = @(Get-ChildItem -LiteralPath $copias -Directory)[0].FullName
        Comprobar 'Copia los archivos y subcarpetas' (Test-Path -LiteralPath (Join-Path $hecho 'Documentos\sub carpeta\foto [1].jpg'))
        Comprobar 'No copia lo que hay tras un enlace' (-not (Test-Path -LiteralPath (Join-Path $hecho 'Documentos\enlace')))
        Comprobar 'Los originales siguen ahí' (Test-Path -LiteralPath $nuevo)
        Comprobar 'Declara el respaldo completo' ([bool](Select-String -LiteralPath $Registro -SimpleMatch 'Respaldo completo' -Quiet))

        Comprobar 'Un acceso antiguo de Windows no se toma por carpeta ilegible' ((Test-Enlace (Get-Item -LiteralPath $cerrado -Force)) -and @(Get-ArchivosRespaldo $zona | Where-Object { $_.Ilegible }).Count -eq 0)

        [System.IO.Directory]::Delete($union)   # quita solo el enlace
    } catch {
        Comprobar 'Las pruebas terminaron sin errores' $false "$($_.Exception.Message) (línea $($_.InvocationInfo.ScriptLineNumber))"
    } finally {
        if (Test-Path -Path Function:\Read-Host) { Remove-Item -Path Function:\Read-Host }
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree('Software\OptimizadorW11_Prueba', $false)
        Comprobar 'Clave de prueba borrada' (-not (Test-Path -LiteralPath $claveP))
        if (Test-Path -LiteralPath $trabajo) {
            foreach ($e in 'enlace', 'My Music') {
                $e = Join-Path $trabajo "zona con espacios\$e"
                if (Test-Path -LiteralPath $e) { [System.IO.Directory]::Delete($e) }
            }
            Remove-Item -LiteralPath $trabajo -Recurse -Force
        }
    }

    # --------------------------------------------------------- Pulso de Disco
    . (Join-Path $PSScriptRoot 'PruebasPulso.ps1')

    # ---------------------------------------------- Ventana del optimizador
    . (Join-Path $PSScriptRoot 'PruebasVentana.ps1')

    # ------------------------------------------- El .bat en una carpeta con espacios
    if (-not $Automatico) {
    Titulo 'El .bat en una carpeta con espacios (necesita que mires)'
    $destino = Join-Path $env:TEMP "Prueba con espacios $PID"
    New-Item -ItemType Directory -Path $destino -Force | Out-Null
    foreach ($f in 'Abrir_Optimizador.bat', 'OptimizadorW11.ps1', 'Comun.ps1', 'Diagnostico.ps1', 'PulsoDisco.ps1', 'Clonador.ps1', 'PruebasClonador.ps1', 'VentanaOptimizador.ps1') {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $f) -Destination $destino
    }
    Write-Host 'Se va a abrir el optimizador desde una carpeta con espacios. Acepta el permiso,'
    Write-Host 'comprueba que aparece la ventana del optimizador, ciérrala y vuelve aquí.'
    Read-Host 'Presiona Enter para abrirlo' | Out-Null
    Start-Process -FilePath (Join-Path $destino 'Abrir_Optimizador.bat') -WorkingDirectory $destino
    $vio = (Read-Host '¿Apareció la ventana sin errores? (s/n)') -match '^\s*s'
    Comprobar 'El .bat funciona en una carpeta con espacios (según tu respuesta)' $vio
    Remove-Item -LiteralPath $destino -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$fallos = @($resultados | Where-Object { $_ -like '`[FALLA`]*' }).Count
Titulo "Fallos: $fallos"
Set-Content -LiteralPath (Join-Path $PSScriptRoot 'pruebas.txt') -Value $resultados -Encoding UTF8
Write-Host "Resultado guardado en pruebas.txt"
if ($Automatico) { exit ([int]($fallos -gt 0)) }
