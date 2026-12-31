# Pruebas de la ventana del optimizador. Las llama Pruebas.ps1 (usa Comprobar y Titulo).
# Todo ocurre en simulación, salvo unas tareas de prueba que solo escriben en una carpeta temporal propia.

$ventanaTrabajo = Join-Path ([IO.Path]::GetTempPath()) "OptimizadorVentana_pruebas_$PID"
$ventanaPreguntas = @(); $ventanaRespuesta = 'Yes'

function Esperar-Ventana($Segundos = 60) {
    # Mueve la ventana hasta que la tarea acaba o pregunta algo. Devuelve la mayor pausa en ms.
    $r = [Diagnostics.Stopwatch]::StartNew(); $peor = 0
    while ($UI.Trabajo -and -not $UI.Preguntando -and $r.Elapsed.TotalSeconds -lt $Segundos) {
        $t0 = $r.ElapsedMilliseconds
        [Windows.Forms.Application]::DoEvents(); Latido-Optimizador
        $peor = [Math]::Max($peor, $r.ElapsedMilliseconds - $t0)
        Start-Sleep -Milliseconds 20
    }
    return $peor
}

try {
    . (Join-Path $PSScriptRoot 'VentanaOptimizador.ps1') -SoloVentana
    New-Item -ItemType Directory -Path $ventanaTrabajo -Force | Out-Null
    $PulsoCarpeta = $ventanaTrabajo; $PulsoRegistro = Join-Path $ventanaTrabajo 'registro.log'
    $OptVariables = @{
        Carpeta = $ventanaTrabajo; Respaldo = (Join-Path $ventanaTrabajo 'respaldo.json')
        Registro = $PulsoRegistro; Antes = (Join-Path $ventanaTrabajo 'antes.json'); ZonaPrueba = $ventanaTrabajo
    }
    function Preguntar { param($Texto) $script:ventanaPreguntas += $Texto; return $script:ventanaRespuesta }

    Titulo 'Ventana del optimizador (se abre sola; no la toques)'
    foreach ($a in @($Acciones.Values | ForEach-Object { $_ })) {
        $existe = $a.Tarea -eq 'Diagnostico' -or [bool](Select-String -LiteralPath (Join-Path $PSScriptRoot 'OptimizadorW11.ps1') -Pattern "^function $($a.Tarea)\b" -Quiet)
        if (-not $existe) { Comprobar "Existe la función de $($a.Titulo)" $false $a.Tarea }
    }
    Comprobar 'Hay 15 acciones, todas con su función' (@($Acciones.Values | ForEach-Object { $_ }).Count -eq 15)
    Comprobar 'Las preguntas se leen bien como casillas' ((Texto-Casilla '¿Quitar Mapas?') -ceq 'Quitar Mapas' -and (Texto-Casilla "¿Que 'X' deje de arrancar con Windows?") -ceq "Que 'X' deje de arrancar con Windows" -and (Texto-Casilla '¿Grabar? (di n si juegas)') -ceq 'Grabar (no lo marques si juegas)')

    # "$texto?" busca una variable llamada "texto?" y deja la pregunta vacía: hay que escribir "${texto}?".
    $vacias = @(foreach ($f in Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1') {
        $t = $null; $e = $null
        $arbol = [Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$t, [ref]$e)
        $arbol.FindAll({ param($n) $n -is [Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.UserPath -match '.\?$' }, $true) | ForEach-Object { "$($f.Name):$($_.Extent.StartLineNumber)" }
    })
    Comprobar 'Ninguna pregunta sale con el nombre vacío' ($vacias.Count -eq 0) ($vacias -join ', ')

    New-VentanaOptimizador
    $UI.Form.TopMost = $true; $UI.Form.Show(); [Windows.Forms.Application]::DoEvents(); $UI.Reloj.Stop()
    Comprobar 'Arranca en simulación' ($UI.Simular -eq $true)

    # ------------------------------------------------ Acciones reales, en simulación
    if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
        $capturasV = Join-Path $PSScriptRoot 'capturas_pulso'
        New-Item -ItemType Directory -Path $capturasV -Force | Out-Null
        foreach ($pagina in $Acciones.Keys) {
            Ir-A $pagina
            foreach ($a in $Acciones[$pagina]) {
                if ($a.Tarea -eq 'Abrir-PulsoDisco') { continue }
                Empezar-Accion $a
                $pausa = Esperar-Ventana 180
                Comprobar "Ventana, simulación: $($a.Titulo)" (-not $UI.Trabajo -and -not $UI.Preguntando -and $UI.Situacion -match '^Terminado') "$($UI.Situacion); pausa máxima $pausa ms"
            }
            $UI.Form.Refresh()
            foreach ($i in 1..8) { [Windows.Forms.Application]::DoEvents(); Latido-Optimizador; Start-Sleep -Milliseconds 50 }
            $foto = New-Object Drawing.Bitmap -ArgumentList $UI.Form.Width, $UI.Form.Height
            $gf = [Drawing.Graphics]::FromImage($foto)
            $gf.CopyFromScreen($UI.Form.Location, [Drawing.Point]::Empty, $UI.Form.Size); $gf.Dispose()
            $foto.Save((Join-Path $capturasV "Optimizador_$pagina.png"), [Drawing.Imaging.ImageFormat]::Png); $foto.Dispose()
        }
        Comprobar 'Lee la memoria y los procesos del equipo' ($UI.Resumen -and $UI.Resumen.Total -gt 0)
        Comprobar 'La simulación desde la ventana no creó respaldo' (-not (Test-Path -LiteralPath $OptVariables.Respaldo))
    }

    # ------------------------------------------------- Preguntas, listas y errores
    $OptPrevio = @'
function Prueba-Lista {
    foreach ($n in 'Uno', 'Dos', 'Tres') {
        if (Quiere "¿Cambiar $n (12 MB, prueba)?") { [void](Aplicar "Cambiar $n" { Set-Content -LiteralPath (Join-Path $ZonaPrueba "$n.txt") -Value 'x' }) }
    }
}
function Prueba-Iguales {
    foreach ($n in 'Primero', 'Segundo') {
        if (Quiere '¿Cambiar el repetido?') { [void](Aplicar "Cambiar $n" { Set-Content -LiteralPath (Join-Path $ZonaPrueba "$n.txt") -Value 'x' }) }
    }
}
function Prueba-Pregunta {
    if (Confirmar '¿Seguir?') { Write-Host "Ruta=$(Read-Host 'Carpeta (Enter para seguir)')" -ForegroundColor Green } else { Write-Host 'Dijo que no' }
}
function Prueba-Error { Write-Host 'antes'; throw 'fallo de prueba' }
function Prueba-Traduce { Write-Host 'Usa la opción 10 para volver.' }
'@
    $accion = { param($t, $l) @{ Titulo = $t; Texto = ''; Tarea = $t; Lista = $l } }
    $creados = { @(Get-ChildItem -LiteralPath $ventanaTrabajo -Filter '*.txt' | ForEach-Object { $_.BaseName } | Sort-Object) -join ',' }

    Empezar-Accion (& $accion 'Prueba-Lista' $true); [void](Esperar-Ventana)
    Comprobar 'En simulación no pregunta ni cambia' (-not $UI.Preguntando -and (& $creados) -eq '') (& $creados)

    $lanzadas = @(); function Lanzar-Admin($Ruta, $Extra) { $script:lanzadas += $Ruta }
    $UI.EsAdmin = $false; $script:lanzadas = @(); $ventanaRespuesta = 'No'; Cambiar-Modo
    Comprobar 'Sin administrador no deja pasar a modo real' ($UI.Simular -and -not $script:lanzadas.Count)
    $ventanaRespuesta = 'Yes'; Cambiar-Modo
    Comprobar 'Sin administrador ofrece reabrirse con permiso' ($UI.Simular -and $script:lanzadas.Count -eq 1 -and $script:lanzadas[0] -like '*VentanaOptimizador.ps1' -and $ventanaPreguntas[-1] -match 'Windows te pedirá') "$($script:lanzadas)"
    $UI.EsAdmin = $true; $ventanaRespuesta = 'No'; Cambiar-Modo
    Comprobar 'Si dices No, sigue en simulación' ($UI.Simular)
    $ventanaRespuesta = 'Yes'; Cambiar-Modo
    Comprobar 'Con tu permiso pasa a modo real' (-not $UI.Simular)

    Empezar-Accion (& $accion 'Prueba-Lista' $true); [void](Esperar-Ventana)
    Comprobar 'Reúne las opciones sin cambiar nada' ($UI.PTipo -eq 'lista' -and $UI.Opciones.Count -eq 3 -and (& $creados) -eq '') "$($UI.Opciones.Count) opciones"
    Contestar $true
    Comprobar 'Sin marcar nada no se aplica nada' ($UI.PTipo -eq 'lista' -and -not $UI.Trabajo)
    $UI.Lista.SetItemChecked(1, $true); Contestar $true; [void](Esperar-Ventana)
    Comprobar 'Aplica solo lo marcado' ((& $creados) -eq 'Dos' -and $UI.Situacion -eq 'Terminado') (& $creados)
    Empezar-Accion (& $accion 'Prueba-Lista' $true); [void](Esperar-Ventana); Cancelar-Pregunta
    Comprobar 'Cancelar la lista no cambia nada' ((& $creados) -eq 'Dos' -and -not $UI.Trabajo -and $UI.BotonModo.Enabled)

    Empezar-Accion (& $accion 'Prueba-Iguales' $true); [void](Esperar-Ventana)
    $UI.Lista.SetItemChecked(1, $true); Contestar $true; [void](Esperar-Ventana)
    Comprobar 'Con dos opciones iguales cambia solo la marcada' ((& $creados) -eq 'Dos,Segundo') (& $creados)

    Empezar-Accion (& $accion 'Prueba-Pregunta' $false); [void](Esperar-Ventana)
    $esSi = $UI.PTipo; Contestar $true; [void](Esperar-Ventana)
    $esCarpeta = $UI.PTipo; $UI.PRuta.Text = 'E:\Copias'; Contestar $true; [void](Esperar-Ventana)
    Comprobar 'Pregunta sí o no y después la carpeta' ($esSi -eq 'sino' -and $esCarpeta -eq 'carpeta' -and $UI.Log.Text -match 'Ruta=E:\\Copias')
    Empezar-Accion (& $accion 'Prueba-Pregunta' $false); [void](Esperar-Ventana); Contestar $false; [void](Esperar-Ventana)
    Comprobar 'Responder No se respeta' ($UI.Log.Text -match 'Dijo que no')
    Empezar-Accion (& $accion 'Prueba-Pregunta' $false); [void](Esperar-Ventana); Cancelar-Pregunta; [void](Esperar-Ventana)
    Comprobar 'Cancelar a mitad detiene la tarea' (-not $UI.Trabajo -and $UI.Situacion -eq 'Cancelado' -and $UI.Log.Text -notmatch 'Ruta=')

    Empezar-Accion (& $accion 'Prueba-Error' $false); [void](Esperar-Ventana)
    Comprobar 'Un fallo se muestra y no dice que terminó bien' ($UI.Situacion -match 'error' -and $UI.Log.Text -match 'fallo de prueba') $UI.Situacion
    Empezar-Accion (& $accion 'No-Existe' $false); [void](Esperar-Ventana)
    Comprobar 'Una tarea que no existe se muestra como error' ($UI.Situacion -match 'error') $UI.Situacion
    Empezar-Accion (& $accion 'Prueba-Traduce' $false); [void](Esperar-Ventana)
    Comprobar 'Los mensajes no hablan de números del menú' ($UI.Log.Text -match 'Deshacer ajustes' -and $UI.Log.Text -notmatch 'opción 10')
    Comprobar 'La ventana del optimizador se dibuja sin errores' (-not $UI.UltimoError) $UI.UltimoError
    $UI.Form.Close(); $UI.Form.Dispose()
} catch {
    Comprobar 'Las pruebas de la ventana terminaron sin errores' $false "$($_.Exception.Message) (línea $($_.InvocationInfo.ScriptLineNumber))"
} finally {
    $OptPrevio = ''; $OptVariables = @{}
    if (Test-Path -LiteralPath $ventanaTrabajo) { Remove-Item -LiteralPath $ventanaTrabajo -Recurse -Force }
}
