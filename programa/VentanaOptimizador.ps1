# Ventana del optimizador para Windows 10 y Windows 11.
# No repite la lógica: ejecuta en segundo plano las mismas funciones de OptimizadorW11.ps1
# y cambia solo la forma de mostrar mensajes y de preguntar. Arranca en SIMULACIÓN.
#Requires -Version 5.1
param([switch]$SoloVentana)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PulsoDisco.ps1') -SoloFunciones   # tarjetas, botones y colores
$PulsoTitulo = 'Optimizador'
$VentanaCarpeta = $PSScriptRoot

function Anotar-Pulso($Estado, $Texto) {
    if (-not (Test-Path -LiteralPath $PulsoCarpeta)) { New-Item -ItemType Directory -Path $PulsoCarpeta -Force | Out-Null }
    Add-Content -LiteralPath $PulsoRegistro -Encoding UTF8 -Value ('{0:yyyy-MM-dd HH:mm:ss} | {1} | Ventana: {2}' -f (Get-Date), $Estado, $Texto)
}

# ------------------------------------------------------------------- Acciones

# Lista = la acción hace varias preguntas: primero se reúnen, sin cambiar nada, y se muestran como casillas.
$Acciones = [ordered]@{
    'Estado' = @(
        @{ Titulo = 'Diagnóstico'; Texto = 'Busca qué hace lento el equipo. Tarda unos 15 segundos.'; Tarea = 'Diagnostico' },
        @{ Titulo = 'Pulso de Disco'; Texto = 'Salud, temperatura y velocidad de los discos.'; Tarea = 'Abrir-PulsoDisco' },
        @{ Titulo = 'Antes y después'; Texto = 'Compara el equipo con el primer día que lo cambiaste.'; Tarea = 'Comparar-AntesDespues' })
    'Preparar' = @(
        @{ Titulo = 'Respaldar archivos'; Texto = 'Copia tus carpetas personales a otro disco.'; Tarea = 'Respaldar-Archivos' },
        @{ Titulo = 'Punto de restauración'; Texto = 'Guarda el estado de Windows, no tus archivos.'; Tarea = 'Crear-PuntoRestauracion' })
    'Optimizar' = @(
        @{ Titulo = 'Programas de inicio'; Texto = 'Elige cuáles dejan de arrancar con Windows.'; Tarea = 'Administrar-ProgramasInicio'; Lista = $true },
        @{ Titulo = 'Cerrar programas'; Texto = 'Libera memoria hasta que los vuelvas a abrir.'; Tarea = 'Cerrar-SegundoPlano'; Lista = $true },
        @{ Titulo = 'Limpiar temporales'; Texto = 'Borra solo los que tienen más de 2 días.'; Tarea = 'Limpiar-Temporales' },
        @{ Titulo = 'Limpiar caché'; Texto = 'La de Windows. No toca los navegadores.'; Tarea = 'Limpiar-Cache'; Lista = $true },
        @{ Titulo = 'Quitar apps'; Texto = 'Apps que Windows trae y quizá no usas.'; Tarea = 'Quitar-Apps'; Lista = $true },
        @{ Titulo = 'Reducir efectos'; Texto = 'Menos animaciones y transparencias.'; Tarea = 'Reducir-Efectos'; Lista = $true },
        @{ Titulo = 'Quitar extras'; Texto = 'Sugerencias, widgets y resultados web.'; Tarea = 'Quitar-Extras'; Lista = $true },
        @{ Titulo = 'Optimizar el disco'; Texto = 'TRIM si es SSD; desfragmentar si es mecánico.'; Tarea = 'Optimizar-Disco' })
    'Reparar' = @(
        @{ Titulo = 'Reparar Windows'; Texto = 'Revisa archivos del sistema con DISM y SFC. Puede tardar.'; Tarea = 'Reparar-Windows' },
        @{ Titulo = 'Deshacer ajustes'; Texto = 'Vuelve a los valores que se guardaron.'; Tarea = 'Deshacer-Cambios' })
}

# --------------------------------------------- Lo que se ejecuta en segundo plano

# Los nombres empiezan por Ob para no chocar con las variables de OptimizadorW11.ps1.
$Obrero = {
    param($ObRaiz, $ObPuente, $ObTarea, $ObSimular, $ObModo, $ObMarcadas)
    . (Join-Path $ObRaiz 'OptimizadorW11.ps1') -SoloFunciones
    $Simular = $ObSimular
    $ObVistas = @{}
    foreach ($ObClave in $ObPuente.Variables.Keys) { Set-Variable -Name $ObClave -Value $ObPuente.Variables[$ObClave] }

    function Enviar($Texto, $Color) {
        $t = "$Texto" -replace "`0", ''
        # Los mensajes del menú de texto nombran opciones por su número; aquí se llaman de otra forma.
        $t = $t -replace 'la opción 10', '"Deshacer ajustes"' -replace 'opción 12', '"Respaldar archivos"' -replace ', pasa a modo real con S', ', pasa a modo real'
        if ($t -match '^\s*ERROR:') { $ObPuente.Errores++ }
        if ($t -match '^\s*HECHO:') { $ObPuente.Hechos++ }
        $ObPuente.Salida.Enqueue([pscustomobject]@{ Texto = $t; Color = "$Color" })
    }
    function Write-Host {
        param([Parameter(Position = 0, ValueFromPipeline = $true, ValueFromRemainingArguments = $true)]$Object, $Separator, $ForegroundColor, $BackgroundColor, [switch]$NoNewline)
        process { Enviar (@($Object) -join ' ') $ForegroundColor }
    }
    function Out-Host {
        # Aquí llega lo que escriben DISM, SFC y robocopy.
        param([Parameter(ValueFromPipeline = $true)]$InputObject)
        process {
            $t = ("$InputObject" -replace "`0", '').Trim()
            if (-not $t) { return }
            # El avance se ve en una sola línea; no llena la pantalla.
            if ($t -match '\d\s*%' -or ($ObTarea -eq 'Respaldar-Archivos' -and $t -notmatch 'ERROR')) { $ObPuente.Detalle = $t }
            else { Enviar "  $t" '' }
        }
    }
    function Esperar-Respuesta($Tipo, $Texto) {
        [void]$ObPuente.Respuesta.Reset()
        $ObPuente.Valor = $null
        $ObPuente.Pregunta = @{ Tipo = $Tipo; Texto = "$Texto".Trim() }
        [void]$ObPuente.Respuesta.WaitOne()
        if ($ObPuente.Cancelado) { throw 'CANCELADO' }
        return $ObPuente.Valor
    }
    function Confirmar($Pregunta) {
        # La memoria de un programa cambia de un momento a otro: no cuenta para reconocer la pregunta.
        $clave = "$Pregunta" -replace '\s*\(\d+ MB, [^)]*\)', ''
        # Dos preguntas iguales son dos casillas distintas: cada una lleva su número.
        $ObVistas[$clave] = 1 + [int]$ObVistas[$clave]
        if ($ObVistas[$clave] -gt 1) { $clave = "$clave #$($ObVistas[$clave])" }
        if ($ObModo -eq 'listar') { [void]$ObPuente.Preguntas.Add([pscustomobject]@{ Clave = $clave; Texto = "$Pregunta" }); return $false }
        if ($ObMarcadas.ContainsKey($clave)) { return [bool]$ObMarcadas[$clave] }
        return ((Esperar-Respuesta 'sino' $Pregunta) -eq $true)
    }
    function Read-Host($Prompt) { return "$(Esperar-Respuesta 'carpeta' $Prompt)" }
    if ($ObModo -eq 'listar') {
        # Doble seguro: al reunir las preguntas no se puede aplicar nada.
        function Aplicar { throw 'Al preparar la lista no se cambia nada.' }
        function Cerrar-Programa { throw 'Al preparar la lista no se cambia nada.' }
        function Borrar-Archivos { throw 'Al preparar la lista no se cambia nada.' }
        function Borrar-AlReiniciar { throw 'Al preparar la lista no se cambia nada.' }
    }
    if ($ObPuente.Previo) { . ([scriptblock]::Create($ObPuente.Previo)) }   # solo lo usan las pruebas

    try {
        if ($ObTarea -eq 'Resumen') {
            $so = Get-CimInstance Win32_OperatingSystem
            $ObPuente.Resumen = @{
                Usada = ($so.TotalVisibleMemorySize - $so.FreePhysicalMemory) / 1MB; Total = $so.TotalVisibleMemorySize / 1MB
                Procesos = @(Get-Process).Count; Inicio = @(Get-ElementosInicio | Where-Object { $_.Activo }).Count
            }
        } elseif ($ObTarea -eq 'Diagnostico') {
            & (Join-Path $ObRaiz 'Diagnostico.ps1') | Out-Host
        } else {
            # Las herramientas de Windows pueden escribir avisos que no son fallos; Reparar-Windows mira su código de salida.
            if ($ObTarea -eq 'Reparar-Windows') { $ErrorActionPreference = 'Continue' }
            & $ObTarea | Out-Host
        }
    } catch {
        if ($ObPuente.Cancelado) { Enviar 'Cancelado. No se hizo nada más.' 'Yellow' }
        else { Fallo "No terminó: $($_.Exception.Message)" }
    }
}

function New-Puente {
    return [hashtable]::Synchronized(@{
        Salida = (New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'); Detalle = ''; Preguntas = (New-Object System.Collections.ArrayList)
        Pregunta = $null; Valor = $null; Respuesta = (New-Object System.Threading.ManualResetEvent -ArgumentList $false); Cancelado = $false
        Errores = 0; Hechos = 0; Resumen = $null; Variables = $OptVariables; Previo = $OptPrevio
    })
}

$OptVariables = @{}; $OptPrevio = ''

function Lanzar($Tarea, $Modo, $Marcadas) {
    $puente = New-Puente
    $ps = [powershell]::Create()
    [void]$ps.AddScript($Obrero.ToString()).AddArgument($VentanaCarpeta).AddArgument($puente).AddArgument($Tarea).AddArgument([bool]$UI.Simular).AddArgument($Modo).AddArgument($Marcadas)
    return @{ Ps = $ps; Puente = $puente; Modo = $Modo; Tarea = $Tarea; Real = (-not $UI.Simular); Espera = $ps.BeginInvoke() }
}

function Recoger($Trabajo) {
    # Devuelve el error que impidió ejecutar la tarea, si lo hubo.
    try { [void]$Trabajo.Ps.EndInvoke($Trabajo.Espera) }
    catch { return $_.Exception.GetBaseException().Message }
    finally { $Trabajo.Ps.Dispose() }
}

# --------------------------------------------------------------------- Ventana

function New-BotonAccion($Accion) {
    # Tarjeta que se pulsa entera. Es un botón de verdad: funciona con el teclado.
    $b = New-Object Windows.Forms.Button
    $b.Dock = 'Fill'; $b.Margin = New-Object Windows.Forms.Padding -ArgumentList 6
    $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0; $b.Cursor = [Windows.Forms.Cursors]::Hand
    $b.BackColor = $UI.Tema.Fondo; $b.FlatAppearance.MouseOverBackColor = $UI.Tema.Fondo; $b.FlatAppearance.MouseDownBackColor = $UI.Tema.Fondo
    $b.AccessibleName = $Accion.Titulo; $b.AccessibleDescription = $Accion.Texto
    $b.Tag = @{ Accion = $Accion; Encima = $false }
    $b.Add_MouseEnter({ $this.Tag.Encima = $true; $this.Invalidate() })
    $b.Add_MouseLeave({ $this.Tag.Encima = $false; $this.Invalidate() })
    $b.Add_GotFocus({ $this.Invalidate() })
    $b.Add_LostFocus({ $this.Invalidate() })
    $b.Add_Paint({
        try {
            $g = $_.Graphics; $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
            $w = $this.ClientSize.Width; $h = $this.ClientSize.Height
            $borde = $UI.Tema.Borde; $titulo = $UI.Tema.Texto
            if ($this.Enabled -and ($this.Tag.Encima -or $this.Focused)) { $borde = $UI.Tema.Acento; $titulo = $UI.Tema.Acento }
            if (-not $this.Enabled) { $titulo = $UI.Tema.Suave }
            Dibujar-Caja $g 0 0 ($w - 1) ($h - 1) 9 $UI.Tema.Tarjeta $borde
            Dibujar-Texto $g $this.Tag.Accion.Titulo $UI.Tema.Titulo $titulo 14 9 ($w - 46) 23
            Dibujar-Texto $g $this.Tag.Accion.Texto $UI.Tema.Pequena $UI.Tema.Suave 14 33 ($w - 44) 36 'Left, WordBreak, EndEllipsis'
            $l = New-Lapiz $titulo 2
            $g.DrawLines($l, (New-Puntos @(($w - 24), ($h / 2 - 6), ($w - 18), ($h / 2), ($w - 24), ($h / 2 + 6)))); $l.Dispose()
        } catch { Avisar-Error $_ 'Al dibujar una acción' }
    })
    $b.Add_Click({ try { Empezar-Accion $this.Tag.Accion } catch { Avisar-Error $_ 'Al empezar' } })
    $UI.Botones += $b
    return $b
}

function New-PaginaAcciones($Nombre) {
    $lista = $Acciones[$Nombre]
    $filas = @()
    if ($Nombre -eq 'Estado') { $filas += 108 }
    $cuantas = [int][Math]::Ceiling($lista.Count / 3)
    for ($i = 0; $i -lt $cuantas; $i++) { $filas += 86 }
    $r = New-Rejilla $filas @('33%', '34%', '33%')
    $r.Dock = 'Top'; $r.Height = ($filas | Measure-Object -Sum).Sum
    $y = 0
    if ($Nombre -eq 'Estado') { $m = New-Medidores; $r.Controls.Add($m, 0, 0); $r.SetColumnSpan($m, 3); $y = 1 }
    for ($i = 0; $i -lt $lista.Count; $i++) { $r.Controls.Add((New-BotonAccion $lista[$i]), ($i % 3), ($y + [int][Math]::Floor($i / 3))) }
    return $r
}

function New-Medidores {
    $m = New-Rejilla @('100%') @('25%', '25%', '25%', '25%')
    $m.Margin = New-Object Windows.Forms.Padding -ArgumentList 0
    $i = 0
    foreach ($x in 'Memoria en uso', 'Libre en Windows', 'Procesos', 'Arrancan con Windows') {
        $t = New-Tarjeta '' {
            param($g, $c)
            $nombre = $c.Tag.Metrica; $valor = '…'; $nota = ''; $barra = $null; $s = $UI.Resumen
            if ($UI.ResumenFallo) { $valor = $ND; $nota = 'No se pudo leer' }
            if ($nombre -eq 'Libre en Windows') {
                $valor = $ND; $nota = ''
                if ($UI.Libre) { $valor = '{0:N0} GiB' -f ($UI.Libre.Libre / 1GB); $nota = 'de {0:N0} GiB en {1}' -f ($UI.Libre.Total / 1GB), $env:SystemDrive; $barra = 1 - $UI.Libre.Libre / $UI.Libre.Total }
            } elseif ($s) {
                switch ($nombre) {
                    'Memoria en uso' { $valor = '{0:N0} %' -f (100 * $s.Usada / $s.Total); $nota = '{0:N1} de {1:N1} GiB' -f $s.Usada, $s.Total; $barra = $s.Usada / $s.Total }
                    'Procesos' { $valor = '{0:N0}' -f $s.Procesos; $nota = 'En ejecución ahora' }
                    default { $valor = '{0:N0}' -f $s.Inicio; $nota = 'Programas activos' }
                }
            }
            $w = $c.ClientSize.Width
            $fuente = $UI.Tema.Dato
            if ($valor -eq $ND) { $fuente = $UI.Tema.Titulo; $valor = 'No disponible' }
            Dibujar-Texto $g $nombre $UI.Tema.Pequena $UI.Tema.Suave 16 9 ($w - 24) 20
            Dibujar-Texto $g $valor $fuente $UI.Tema.Texto 14 26 ($w - 20) 36 'Left, VerticalCenter, EndEllipsis'
            Dibujar-Texto $g $nota $UI.Tema.Pequena $UI.Tema.Suave 16 62 ($w - 24) 18
            if ($null -ne $barra) {
                $barra = [Math]::Min([double]1, [Math]::Max([double]0, [double]$barra)); $color = $UI.Tema.Acento
                if ($barra -ge 0.9) { $color = $UI.Tema.Estados['Precaución'] }
                Dibujar-Caja $g 18 83 ($w - 36) 5 2 $UI.Tema.Pista $null
                Dibujar-Caja $g 18 83 (($w - 36) * $barra) 5 2 $color $null
            }
        }
        $t.Tag.Metrica = $x; $t.AccessibleName = $x
        $m.Controls.Add($t, $i, 0); $i++
    }
    return $m
}

function New-Actividad {
    $c = New-Tarjeta 'Actividad' {
        param($g, $c)
        $w = $c.ClientSize.Width
        Dibujar-Texto $g $UI.Situacion $UI.Tema.Pequena $UI.SituacionColor 110 15 ($w - 126) 20 'Right, EndEllipsis'
        if ($UI.Trabajo -and -not $UI.Preguntando) {
            # Barra que se mueve: indica que sigue trabajando, no cuánto falta.
            $x = 16 + (($w - 132) * ([Math]::Sin($UI.Vueltas / 5) + 1) / 2)
            Dibujar-Caja $g 16 40 ($w - 32) 3 1 $UI.Tema.Pista $null
            Dibujar-Caja $g $x 40 100 3 1 $UI.Tema.Acento $null
        }
    }
    $c.Padding = New-Object Windows.Forms.Padding -ArgumentList 16, 48, 10, 10
    $UI.Log = New-Object Windows.Forms.RichTextBox
    $UI.Log.Dock = 'Fill'; $UI.Log.ReadOnly = $true; $UI.Log.BorderStyle = 'None'; $UI.Log.BackColor = $UI.Tema.Tarjeta; $UI.Log.WordWrap = $true
    $UI.Log.HideSelection = $false; $UI.Log.AccessibleName = 'Mensajes de la tarea'
    $UI.Lista = New-Object Windows.Forms.CheckedListBox
    $UI.Lista.Dock = 'Fill'; $UI.Lista.BorderStyle = 'None'; $UI.Lista.CheckOnClick = $true; $UI.Lista.IntegralHeight = $false
    $UI.Lista.BackColor = $UI.Tema.Tarjeta; $UI.Lista.ForeColor = $UI.Tema.Texto; $UI.Lista.Font = $UI.Tema.Normal
    $UI.Lista.Visible = $false; $UI.Lista.AccessibleName = 'Marca lo que quieras cambiar'

    $p = New-Object Windows.Forms.Panel
    $p.Dock = 'Bottom'; $p.Height = 124; $p.BackColor = $UI.Tema.Tarjeta; $p.Visible = $false
    $UI.PTexto = New-Object Windows.Forms.Label
    $UI.PTexto.Dock = 'Fill'; $UI.PTexto.Font = $UI.Tema.Negrita; $UI.PTexto.ForeColor = $UI.Tema.Texto; $UI.PTexto.TextAlign = 'MiddleLeft'
    $UI.PRuta = New-Object Windows.Forms.TextBox
    $UI.PRuta.Dock = 'Bottom'; $UI.PRuta.Font = $UI.Tema.Normal; $UI.PRuta.AccessibleName = 'Ruta de la carpeta'
    $f = New-Object Windows.Forms.FlowLayoutPanel
    $f.Dock = 'Bottom'; $f.Height = 46; $f.BackColor = $UI.Tema.Tarjeta; $f.Padding = New-Object Windows.Forms.Padding -ArgumentList 0, 6, 0, 0
    $UI.PSi = New-Boton 'Sí' $true; $UI.PNo = New-Boton 'No' $false; $UI.PElegir = New-Boton 'Elegir carpeta' $false; $UI.PCancelar = New-Boton 'Cancelar' $false
    $UI.PSi.Width = 180; $UI.PNo.Width = 180
    foreach ($b in $UI.PSi, $UI.PNo, $UI.PElegir, $UI.PCancelar) { $b.Height = 34; $f.Controls.Add($b) }
    $UI.PSi.Add_Click({ try { Contestar $true } catch { Avisar-Error $_ 'Al contestar' } })
    $UI.PNo.Add_Click({ try { Contestar $false } catch { Avisar-Error $_ 'Al contestar' } })
    $UI.PCancelar.Add_Click({ try { Cancelar-Pregunta } catch { Avisar-Error $_ 'Al cancelar' } })
    $UI.PElegir.Add_Click({
        try {
            $d = New-Object Windows.Forms.FolderBrowserDialog
            $d.Description = $UI.PTexto.Text
            if ("$($d.ShowDialog($UI.Form))" -eq 'OK') { $UI.PRuta.Text = $d.SelectedPath }
            $d.Dispose()
        } catch { Avisar-Error $_ 'Al elegir la carpeta' }
    })
    $p.Controls.Add($UI.PTexto); $p.Controls.Add($UI.PRuta); $p.Controls.Add($f)
    $UI.Panel = $p
    $c.Controls.Add($UI.Log); $c.Controls.Add($UI.Lista); $c.Controls.Add($p)
    return $c
}

function Escribir-Log($Texto, $Color) {
    $tono = $UI.Tema.Texto; $fuente = $UI.Mono
    switch ($Color) {
        'Red' { $tono = $UI.Tema.Estados['Malo'] }
        'Yellow' { $tono = $UI.Tema.Estados['Precaución'] }
        'Green' { $tono = $UI.Tema.Estados['Bueno'] }
        'Cyan' { $tono = $UI.Tema.Acento }
    }
    if ($Texto -match '^\s*==') { $fuente = $UI.MonoNegrita }
    $l = $UI.Log
    $l.SelectionStart = $l.TextLength; $l.SelectionLength = 0
    $l.SelectionFont = $fuente; $l.SelectionColor = $tono
    $l.AppendText("$Texto`n")
}

function Poner-Situacion($Texto, $Color) {
    $UI.Situacion = $Texto; $UI.SituacionColor = $Color
    $UI.Actividad.Invalidate()
}

function Activar-Botones([bool]$Si) {
    foreach ($b in $UI.Botones) { $b.Enabled = $Si }
    $UI.BotonModo.Enabled = $Si
}

function Mostrar-Panel($Tipo, $Texto) {
    # Tipo: sino, carpeta, lista o vacío para esconderlo.
    $UI.PTipo = $Tipo; $UI.Preguntando = [bool]$Tipo
    $UI.Lista.Visible = ($Tipo -eq 'lista'); $UI.Log.Visible = ($Tipo -ne 'lista')
    $UI.Panel.Visible = [bool]$Tipo
    if (-not $Tipo) { return }
    $UI.PTexto.Text = $Texto; $UI.PRuta.Visible = ($Tipo -eq 'carpeta'); $UI.PElegir.Visible = ($Tipo -eq 'carpeta')
    $UI.PRuta.Text = ''; $UI.PNo.Visible = ($Tipo -ne 'lista')
    switch ($Tipo) {
        'sino' { $UI.PSi.Text = 'Sí'; $UI.PNo.Text = 'No' }
        'carpeta' { $UI.PSi.Text = 'Usar esta carpeta'; $UI.PNo.Text = 'Seguir sin añadir' }
        'lista' { $UI.PSi.Text = 'Aplicar lo marcado' }
    }
    $UI.Panel.Height = 124
    if ($Tipo -eq 'lista') { $UI.Panel.Height = 78 }
    Poner-Situacion 'Esperando tu respuesta' $UI.Tema.Estados['Precaución']
}

function Texto-Casilla($Pregunta) {
    # "¿Quitar Mapas?" pasa a "Quitar Mapas".
    $t = "$Pregunta".Trim() -replace '^¿\s*', '' -replace '\?\s*$', '' -replace '\?\s*\(', ' (' -replace 'di n si', 'no lo marques si'
    if (-not $t) { return $t }
    return $t.Substring(0, 1).ToUpper() + $t.Substring(1)
}

function Empezar-Accion($Accion) {
    if ($UI.Trabajo -or $UI.Preguntando) { return }
    $UI.Accion = $Accion; $UI.Log.Clear(); $UI.Vueltas = 0
    $modo = 'hacer'
    if ($Accion.Lista -and -not $UI.Simular) { $modo = 'listar' }
    Escribir-Log $Accion.Titulo.ToUpper() 'Cyan'
    Poner-Situacion 'Trabajando…' $UI.Tema.Suave
    Activar-Botones $false
    try { $UI.Trabajo = Lanzar $Accion.Tarea $modo @{} } catch { Activar-Botones $true; throw }
}

function Contestar($Si) {
    if ($UI.PTipo -eq 'lista') { Aplicar-Marcado; return }
    if (-not $UI.Trabajo) { return }
    $valor = $Si
    if ($UI.PTipo -eq 'carpeta') {
        $valor = ''
        if ($Si) {
            $valor = $UI.PRuta.Text.Trim()
            if (-not $valor) { [void](Preguntar 'Elige una carpeta o escribe su ruta.'); return }
        }
    }
    if ($UI.PTipo -eq 'sino') { $r = 'No'; if ($Si) { $r = 'Sí' }; Escribir-Log "$($UI.PTexto.Text)  $r" 'Cyan' }
    elseif ($valor) { Escribir-Log "Carpeta: $valor" 'Cyan' }
    Mostrar-Panel '' ''
    Poner-Situacion 'Trabajando…' $UI.Tema.Suave
    $p = $UI.Trabajo.Puente
    $p.Pregunta = $null; $p.Valor = $valor
    [void]$p.Respuesta.Set()
}

function Cancelar-Pregunta {
    $era = $UI.PTipo
    Mostrar-Panel '' ''
    if ($era -eq 'lista') {
        $UI.Opciones = @(); Activar-Botones $true
        Escribir-Log 'Cancelado. No se cambió nada.' 'Yellow'; Poner-Situacion 'Cancelado' $UI.Tema.Suave
    } elseif ($UI.Trabajo) {
        $p = $UI.Trabajo.Puente
        $p.Cancelado = $true; $p.Pregunta = $null
        [void]$p.Respuesta.Set()
    }
}

function Aplicar-Marcado {
    $marcadas = @{}; $n = 0
    for ($i = 0; $i -lt $UI.Opciones.Count; $i++) {
        $si = [bool]$UI.Lista.GetItemChecked($i)
        if ($si) { $n++ }
        $marcadas[$UI.Opciones[$i].Clave] = $si
    }
    if ($n -eq 0) { [void](Preguntar 'No has marcado nada. Marca lo que quieras cambiar o pulsa Cancelar.'); return }
    Mostrar-Panel '' ''
    $UI.Opciones = @()
    $UI.Log.Clear(); Escribir-Log $UI.Accion.Titulo.ToUpper() 'Cyan'
    Poner-Situacion 'Aplicando lo marcado…' $UI.Tema.Suave
    try { $UI.Trabajo = Lanzar $UI.Accion.Tarea 'hacer' $marcadas } catch { Activar-Botones $true; throw }
}

function Vaciar-Mensajes($Puente) {
    $reloj = [Diagnostics.Stopwatch]::StartNew(); $x = $null; $hubo = $false
    while ($reloj.ElapsedMilliseconds -lt 120 -and $Puente.Salida.TryDequeue([ref]$x)) { Escribir-Log $x.Texto $x.Color; $hubo = $true }
    if ($hubo) { $UI.Log.SelectionStart = $UI.Log.TextLength; $UI.Log.ScrollToCaret() }
}

function Seguir-Trabajo {
    $t = $UI.Trabajo; $p = $t.Puente
    $UI.Vueltas++
    Vaciar-Mensajes $p
    if ($p.Pregunta) {
        if (-not $UI.Preguntando -and $p.Salida.IsEmpty) {
            $q = $p.Pregunta
            Mostrar-Panel $q.Tipo ($q.Texto -replace '\s*\(Enter[^)]*\)', '')
            if ($q.Texto -match 'para cancelar') { $UI.PNo.Visible = $false }
        }
        return
    }
    if (-not $t.Espera.IsCompleted) {
        if ($p.Detalle) { $UI.Situacion = $p.Detalle }
        $UI.Actividad.Invalidate()
        return
    }
    if (-not $p.Salida.IsEmpty) { return }   # faltan mensajes por mostrar: siguen en la próxima vuelta
    $UI.Trabajo = $null
    $fallo = Recoger $t
    if ($fallo) { Escribir-Log "ERROR: la tarea no se pudo ejecutar. $fallo" 'Red'; $p.Errores++; Anotar-Pulso 'ERROR' "$($t.Tarea): $fallo" }
    if ($t.Modo -eq 'listar' -and $p.Errores -eq 0 -and $p.Preguntas.Count -gt 0) {
        $UI.Opciones = @($p.Preguntas)
        $UI.Lista.Items.Clear()
        foreach ($o in $UI.Opciones) { [void]$UI.Lista.Items.Add((Texto-Casilla $o.Texto)) }
        Mostrar-Panel 'lista' 'Marca lo que quieras cambiar. Lo que no marques se queda igual.'
        return
    }
    Activar-Botones $true
    if ($p.Errores -gt 0) { Poner-Situacion "Terminó con $($p.Errores) error(es): míralos en rojo" $UI.Tema.Estados['Malo'] }
    elseif ($p.Cancelado) { Poner-Situacion 'Cancelado' $UI.Tema.Suave }
    elseif (-not $t.Real) { Poner-Situacion 'Terminado, sin cambiar nada' $UI.Tema.Estados['Bueno'] }
    else { Poner-Situacion 'Terminado' $UI.Tema.Estados['Bueno'] }
    if ($t.Real -and $p.Hechos -gt 0) { Pedir-Resumen }
}

function Pedir-Resumen {
    try {
        $u = New-Object System.IO.DriveInfo -ArgumentList $env:SystemDrive
        $UI.Libre = @{ Libre = $u.AvailableFreeSpace; Total = $u.TotalSize }
    } catch { $UI.Libre = $null }
    if (-not $UI.Tanteo) { $UI.Tanteo = Lanzar 'Resumen' 'hacer' @{} }
}

function Seguir-Resumen {
    if (-not $UI.Tanteo.Espera.IsCompleted) { return }
    $t = $UI.Tanteo; $UI.Tanteo = $null
    $fallo = Recoger $t
    $UI.Resumen = $t.Puente.Resumen; $UI.ResumenFallo = $null -eq $UI.Resumen
    if ($fallo) { Anotar-Pulso 'ERROR' "resumen del equipo: $fallo" }
    $UI.Paginas['Estado'].Refresh()
}

function Latido-Optimizador {
    if ($UI.EnLatido) { return }
    $UI.EnLatido = $true
    try {
        if ($UI.Tanteo) { Seguir-Resumen }
        if ($UI.Trabajo) { Seguir-Trabajo }
        elseif ($UI.Cerrar) { $UI.Reloj.Stop(); $UI.Form.Close() }
    } catch { Avisar-Error $_ 'En segundo plano' }
    finally { $UI.EnLatido = $false }
}

function Cambiar-Modo {
    if ($UI.Trabajo -or $UI.Preguntando) { return }
    if ($UI.Simular) {
        if (-not (Pedir-Admin (Join-Path $VentanaCarpeta 'VentanaOptimizador.ps1'))) { return }
        $texto = "En modo real los cambios se aplican de verdad, siempre preguntando antes.`n`nHaz primero dos cosas, en la página Preparar:`n  1. Respaldar archivos`n  2. Punto de restauración`n`n¿Pasar a modo real?"
        if ((Preguntar $texto 'YesNo' 'Warning') -ne 'Yes') { return }
        $UI.Simular = $false
    } else { $UI.Simular = $true }
    Mostrar-Modo
}

function Mostrar-Modo {
    $UI.BotonModo.Text = 'Volver a simulación'
    if ($UI.Simular) { $UI.BotonModo.Text = 'Pasar a modo real' }
    $UI.Franja.Refresh()
}

function New-VentanaOptimizador {
    Cargar-Ventanas
    $yo = [Security.Principal.WindowsIdentity]::GetCurrent()
    $script:UI = @{
        Tema = (New-Tema); Paginas = [ordered]@{}; Menu = @{}; Botones = @(); Opciones = @(); UltimoError = ''; Estado = $null
        Simular = $true; EsAdmin = ([Security.Principal.WindowsPrincipal]$yo).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        Trabajo = $null; Tanteo = $null; Resumen = $null; ResumenFallo = $false; Libre = $null; Accion = $null
        Preguntando = $false; PTipo = ''; Cerrar = $false; EnLatido = $false; Vueltas = 0; Situacion = ''; SituacionColor = $null
    }
    $tema = $UI.Tema
    $UI.SituacionColor = $tema.Suave
    $UI.Mono = New-Object Drawing.Font -ArgumentList 'Consolas', ([single]13.5), ([Drawing.FontStyle]::Regular), ([Drawing.GraphicsUnit]::Pixel)
    $UI.MonoNegrita = New-Object Drawing.Font -ArgumentList 'Consolas', ([single]13.5), ([Drawing.FontStyle]::Bold), ([Drawing.GraphicsUnit]::Pixel)
    $f = New-Object Windows.Forms.Form
    $UI.Form = $f
    Poner-Icono $f
    $f.Text = 'Optimizador para Windows 10 y 11'; $f.BackColor = $tema.Fondo; $f.Font = $tema.Normal; $f.StartPosition = 'CenterScreen'
    $f.AutoScaleMode = 'None'; $f.Size = New-Object Drawing.Size -ArgumentList 1080, 720; $f.MinimumSize = New-Object Drawing.Size -ArgumentList 960, 690
    $centro = New-Object Windows.Forms.Panel
    $centro.Dock = 'Fill'; $centro.Padding = New-Object Windows.Forms.Padding -ArgumentList 12, 0, 12, 0

    $abrir = New-Boton 'Ver el registro' $false
    $abrir.Add_Click({
        try {
            if (Test-Path -LiteralPath $PulsoRegistro) { Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$PulsoRegistro`"" }
            else { [void](Preguntar 'Todavía no hay nada en el registro.') }
        } catch { Avisar-Error $_ 'Al abrir el registro' }
    })
    $lado = New-Lateral 'Optimizador' @($Acciones.Keys) $abrir

    # Cabecera: en qué modo está y cómo cambiarlo
    $arriba = New-Rejilla @('100%') @('100%', 186)
    $arriba.Dock = 'Top'; $arriba.Height = 62; $arriba.Padding = New-Object Windows.Forms.Padding -ArgumentList 3, 8, 3, 4
    $UI.Franja = New-Object Windows.Forms.Panel
    $UI.Franja.Dock = 'Fill'; $UI.Franja.BackColor = $tema.Fondo; $UI.Franja.AccessibleName = 'Modo actual'
    Suavizar $UI.Franja
    $UI.Franja.Add_Paint({
        try {
            $g = $_.Graphics; $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
            $w = $this.ClientSize.Width; $h = $this.ClientSize.Height
            $color = $UI.Tema.Estados['Precaución']; $titulo = 'Modo real'; $texto = 'Los cambios se aplican, preguntando antes.'
            if ($UI.Simular) {
                $color = $UI.Tema.Estados['Bueno']; $titulo = 'Simulación'; $texto = 'No se cambia nada: solo ves lo que haría.'
                if (-not $UI.EsAdmin) { $texto = 'Sin permiso de administrador: solo se puede simular.' }
            }
            Dibujar-Caja $g 0 0 ($w - 1) ($h - 1) 9 $color $null
            Dibujar-Texto $g $titulo $UI.Tema.Titulo ([Drawing.Color]::White) 14 0 110 $h 'Left, VerticalCenter'
            Dibujar-Texto $g $texto $UI.Tema.Normal ([Drawing.Color]::White) 126 0 ($w - 136) $h 'Left, VerticalCenter, EndEllipsis'
        } catch { Avisar-Error $_ 'Al dibujar el modo' }
    })
    $UI.BotonModo = New-Boton 'Pasar a modo real' $false
    $UI.BotonModo.Dock = 'Fill'
    $UI.BotonModo.Add_Click({ try { Cambiar-Modo } catch { Avisar-Error $_ 'Al cambiar de modo' } })
    $arriba.Controls.Add($UI.Franja, 0, 0); $arriba.Controls.Add($UI.BotonModo, 1, 0)

    $UI.Estado = New-Object Windows.Forms.Label
    $UI.Estado.Dock = 'Bottom'; $UI.Estado.Height = 26; $UI.Estado.Font = $tema.Pequena; $UI.Estado.ForeColor = $tema.Suave
    $UI.Estado.TextAlign = 'MiddleLeft'; $UI.Estado.AutoEllipsis = $true
    $UI.Estado.Text = $(if ($UI.EsAdmin) { '  Abierto como administrador.' } else { '  Abierto sin permiso de administrador: solo simulación.' }) + ' No toca Defender, el firewall, Windows Update ni los controladores.'

    $UI.Actividad = New-Actividad
    $hueco = New-Object Windows.Forms.Panel      # mismo margen que las tarjetas de arriba
    $hueco.Dock = 'Fill'; $hueco.BackColor = $tema.Fondo; $hueco.Padding = New-Object Windows.Forms.Padding -ArgumentList 6, 6, 6, 4
    $hueco.Controls.Add($UI.Actividad)
    $centro.Controls.Add($hueco)                 # el que rellena va primero
    foreach ($n in $Acciones.Keys) { $UI.Paginas[$n] = New-PaginaAcciones $n; $centro.Controls.Add($UI.Paginas[$n]) }
    $centro.Controls.Add($arriba); $centro.Controls.Add($UI.Estado)
    $f.Controls.Add($centro); $f.Controls.Add($lado)
    Ir-A 'Estado'; Mostrar-Modo
    Escribir-Log 'Pulsa una de las tarjetas de arriba. Los mensajes aparecerán aquí.' ''
    Escribir-Log 'Para empezar: Diagnóstico, y después Respaldar archivos en la página Preparar.' ''

    $UI.Reloj = New-Object Windows.Forms.Timer
    $UI.Reloj.Interval = 150
    $UI.Reloj.Add_Tick({ Latido-Optimizador })
    $f.Add_Shown({ try { $UI.Reloj.Start(); Pedir-Resumen } catch { Avisar-Error $_ 'Al empezar' } })
    $f.Add_FormClosing({
        try {
            if ($UI.Trabajo -and $UI.Preguntando) { $_.Cancel = $true; $UI.Cerrar = $true; Cancelar-Pregunta }
            elseif ($UI.Trabajo -and $UI.Trabajo.Real) {
                if ((Preguntar "Todavía se está trabajando en `"$($UI.Accion.Titulo)`".`n`nSi cierras ahora puede quedar a medias. ¿Cerrar de todos modos?" 'YesNo' 'Warning') -ne 'Yes') { $_.Cancel = $true }
                else { Anotar-Pulso 'AVISO' "se cerró la ventana durante: $($UI.Accion.Titulo)" }
            }
        } catch { Avisar-Error $_ 'Al cerrar' }
    })
}

if ($SoloVentana) { return }

try {
    New-VentanaOptimizador
    [void]$UI.Form.ShowDialog()
    [Environment]::Exit(0)
} catch {
    $m = "No se pudo abrir la ventana: $($_.Exception.GetBaseException().Message) (línea $($_.InvocationInfo.ScriptLineNumber)). Puedes usar Menu_Texto.bat."
    try { Anotar-Pulso 'ERROR' $m } catch { }
    try { [void][Windows.Forms.MessageBox]::Show($m, 'Optimizador') } catch { Write-Host $m -ForegroundColor Red; Start-Sleep -Seconds 15 }
    [Environment]::Exit(1)
}
