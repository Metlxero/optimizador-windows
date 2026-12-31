# Pruebas de Pulso de Disco. Las llama Pruebas.ps1 (usa sus funciones Comprobar y Titulo).
# La lógica se comprueba con discos simulados. En Windows, además, se mide un archivo
# temporal pequeño, se leen los discos de verdad y se abre la ventana unos segundos.

function New-SmartFalso($Filas) {
    # Cada fila: id, actual, peor, bruto, umbral, prefallo
    $d = New-Object byte[] 512; $u = New-Object byte[] 512
    $i = 2
    foreach ($f in $Filas) {
        $d[$i] = $f[0]; $u[$i] = $f[0]; $u[$i + 1] = $f[4]
        if ($f[5]) { $d[$i + 1] = 1 }
        $d[$i + 3] = $f[1]; $d[$i + 4] = $f[2]
        [Array]::Copy([BitConverter]::GetBytes([uint64]$f[3]), 0, $d, $i + 5, 6)
        $i += 12
    }
    return @{ D = $d; U = $u }
}

function New-CrudoFalso($Cambios) {
    $c = @{
        Numero = 0; Modelo = 'KINGSTON SA400S37240G'; Firmware = 'SBFK71E0'; Tamano = 240057409536; Interfaz = 'SATA'; Tipo = 'SSD'
        Serie = 'SERIE50026B7'; Rpm = $null; SaludWindows = 'Healthy'; Letras = @('C'); PrediceFallo = $false
        Smart = $null; Umbrales = $null; Nvme = $null; Contadores = $null; Notas = @()
    }
    foreach ($k in $Cambios.Keys) { $c[$k] = $Cambios[$k] }
    return $c
}

function New-NvmeFalso($Cambios) {
    $b = New-Object byte[] 512
    [Array]::Copy([BitConverter]::GetBytes([uint16](273 + 41)), 0, $b, 1, 2)
    $b[3] = 100; $b[4] = 10; $b[5] = 7
    foreach ($p in @(@(112, 350), @(128, 4200), @(144, 12))) { [Array]::Copy([BitConverter]::GetBytes([uint64]$p[1]), 0, $b, $p[0], 8) }
    foreach ($k in $Cambios.Keys) { $b[$k] = $Cambios[$k] }
    return , $b
}

$pulsoTrabajo = Join-Path ([IO.Path]::GetTempPath()) "PulsoDisco_pruebas_$PID"
$esWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
try {
    . (Join-Path $PSScriptRoot 'PulsoDisco.ps1') -SoloFunciones
    New-Item -ItemType Directory -Path $pulsoTrabajo -Force | Out-Null
    $PulsoCarpeta = $pulsoTrabajo
    $PulsoHistorial = Join-Path $pulsoTrabajo 'pulso_historial.jsonl'
    $PulsoAjustes = Join-Path $pulsoTrabajo 'pulso_ajustes.json'
    $PulsoRegistro = Join-Path $pulsoTrabajo 'registro.log'
    $aj = Get-AjustesPulso

    # ------------------------------------------------------------- Salud simulada
    Titulo 'Pulso de Disco: salud con discos simulados'
    $sano = New-SmartFalso @(@(1, 100, 100, 0, 50, $true), @(5, 100, 100, 0, 10, $true), @(9, 100, 100, 3282, 0, $false), @(12, 100, 100, 81, 0, $false), @(194, 26, 56, 26, 0, $false), @(231, 67, 67, 67, 10, $false), @(241, 100, 100, 1721355, 0, $false))
    $lSano = New-Lectura (New-CrudoFalso @{ Smart = $sano.D; Umbrales = $sano.U })
    $eSano = Get-EstadoDisco $lSano $aj
    Comprobar 'SSD sano: Bueno y sin alertas' ($eSano.Estado -eq 'Bueno' -and $eSano.Alertas.Count -eq 0) $eSano.Estado
    Comprobar 'SSD sano: temperatura, horas, encendidos y vida' ($lSano.Temperatura -eq 26 -and $lSano.Horas -eq 3282 -and $lSano.Encendidos -eq 81 -and $lSano.Vida -eq 67) "$($lSano.Temperatura) °C, $($lSano.Horas) h, $($lSano.Encendidos), $($lSano.Vida) %"
    $f5 = @($lSano.Atributos | Where-Object { $_.Id -eq 5 })[0]
    Comprobar 'Tabla: nombre, actual, peor, umbral y bruto' ($f5.Nombre -eq 'Sectores reasignados' -and $f5.Actual -eq 100 -and $f5.Peor -eq 100 -and $f5.Umbral -eq 10 -and $f5.Bruto -eq 0 -and $lSano.Atributos.Count -eq 7)
    Comprobar 'El bruto grande se lee entero' (@($lSano.Atributos | Where-Object { $_.Id -eq 241 })[0].Bruto -eq 1721355)

    $malo = New-SmartFalso @(@(5, 98, 98, 12, 10, $true), @(9, 80, 80, 20111, 0, $false), @(190, 40, 30, 60, 45, $false), @(194, 38, 50, (38 + 50 * 65536), 0, $false), @(197, 100, 100, 3, 0, $false), @(198, 100, 100, 0, 0, $false), @(231, 50, 50, 50, 0, $false))
    $hdd = @{ Modelo = 'DISCO MECANICO X'; Tipo = 'HDD'; Rpm = 5400; Smart = $malo.D; Umbrales = $malo.U; Serie = 'HDD-998877' }
    $lHdd = New-Lectura (New-CrudoFalso $hdd)
    $eHdd = Get-EstadoDisco $lHdd $aj
    Comprobar 'Sectores dañados: Precaución, con las dos causas explicadas' ($eHdd.Estado -eq 'Precaución' -and @($eHdd.Alertas).Count -eq 2 -and @($eHdd.Alertas | Where-Object { -not $_.Explica }).Count -eq 0) ((@($eHdd.Alertas) | ForEach-Object { $_.Titulo }) -join '; ')
    Comprobar 'La temperatura ignora los datos extra del bruto' ($lHdd.Temperatura -eq 38) "$($lHdd.Temperatura)"
    Comprobar 'No inventa la vida de un disco que no la informa' ($null -eq $lHdd.Vida)
    Comprobar 'Un umbral de temperatura no marca el disco como Malo' ($eHdd.Estado -ne 'Malo')

    $limite = New-SmartFalso @(@(5, 9, 9, 900, 10, $true), @(9, 80, 80, 100, 0, $false))
    Comprobar 'Atributo en el límite del fabricante: Malo' ((Get-EstadoDisco (New-Lectura (New-CrudoFalso @{ Smart = $limite.D; Umbrales = $limite.U })) $aj).Estado -eq 'Malo')
    $pasado = New-SmartFalso @(, @(1, 100, 40, 0, 50, $true))
    Comprobar 'Estuvo en el límite en el pasado: Precaución' ((Get-EstadoDisco (New-Lectura (New-CrudoFalso @{ Smart = $pasado.D; Umbrales = $pasado.U })) $aj).Estado -eq 'Precaución')
    Comprobar 'El disco predice su fallo: Malo' ((Get-EstadoDisco (New-Lectura (New-CrudoFalso @{ Smart = $sano.D; Umbrales = $sano.U; PrediceFallo = $true })) $aj).Estado -eq 'Malo')
    $calor = New-SmartFalso @(@(5, 100, 100, 0, 10, $true), @(194, 65, 65, 65, 0, $false))
    Comprobar 'Temperatura alta: Precaución' ((Get-EstadoDisco (New-Lectura (New-CrudoFalso @{ Smart = $calor.D; Umbrales = $calor.U })) $aj).Estado -eq 'Precaución')
    $gastado = New-SmartFalso @(@(5, 100, 100, 0, 10, $true), @(231, 8, 8, 8, 0, $false))
    Comprobar 'Poca vida: Precaución' ((Get-EstadoDisco (New-Lectura (New-CrudoFalso @{ Smart = $gastado.D; Umbrales = $gastado.U })) $aj).Estado -eq 'Precaución')

    $lUsb = New-Lectura (New-CrudoFalso @{ Modelo = 'Disco USB'; Interfaz = 'USB'; Tipo = 'Unspecified'; PrediceFallo = $null; Notas = @('Sin S.M.A.R.T.') })
    $eUsb = Get-EstadoDisco $lUsb $aj
    Comprobar 'USB sin datos: No disponible, nunca Bueno' ($eUsb.Estado -eq 'No disponible') $eUsb.Estado
    $faltan = @('Temperatura', 'Horas de encendido', 'Ciclos de encendido', 'Vida restante' | Where-Object { (Get-DatosInforme $lUsb)[$_] -ne 'no disponible' })
    Comprobar 'Los datos que faltan dicen "no disponible"' ($faltan.Count -eq 0) ($faltan -join ', ')
    $lSinU = New-Lectura (New-CrudoFalso @{ Smart = $sano.D; PrediceFallo = $null })
    Comprobar 'Sin umbrales ni predicción: No disponible' ((Get-EstadoDisco $lSinU $aj).Estado -eq 'No disponible')
    Comprobar 'Tabla vacía: No disponible' ((Get-EstadoDisco (New-Lectura (New-CrudoFalso @{ Smart = (New-Object byte[] 512) })) $aj).Estado -eq 'No disponible')
    $ceros = New-Lectura (New-CrudoFalso @{ Contadores = @{ Temperatura = 0; Horas = 0 } })
    Comprobar 'Un 0 de los contadores de Windows no se da por bueno' ($null -eq $ceros.Temperatura -and $null -eq $ceros.Horas)
    $raras = New-SmartFalso @(, @(9, 100, 100, 99999999, 0, $false))
    Comprobar 'Horas imposibles: no disponible' ($null -eq (New-Lectura (New-CrudoFalso @{ Smart = $raras.D })).Horas)

    $nv = @{ Modelo = 'SSD NVMe Y'; Interfaz = 'NVMe'; PrediceFallo = $null; Serie = 'NVME-112233'; Letras = @('D') }
    $nv.Nvme = New-NvmeFalso @{}
    $lNv = New-Lectura (New-CrudoFalso $nv)
    Comprobar 'NVMe sano: Bueno con sus datos' ((Get-EstadoDisco $lNv $aj).Estado -eq 'Bueno' -and $lNv.Temperatura -eq 41 -and $lNv.Vida -eq 93 -and $lNv.Horas -eq 4200 -and $lNv.Encendidos -eq 350)
    $nv.Nvme = New-NvmeFalso @{ 0 = 1; 3 = 5 }
    Comprobar 'NVMe sin reserva: Malo' ((Get-EstadoDisco (New-Lectura (New-CrudoFalso $nv)) $aj).Estado -eq 'Malo')
    $nv.Nvme = New-NvmeFalso @{ 160 = 4 }
    Comprobar 'NVMe con errores de datos: Precaución' ((Get-EstadoDisco (New-Lectura (New-CrudoFalso $nv)) $aj).Estado -eq 'Precaución')
    $nv.Nvme = New-NvmeFalso @{ 1 = 0; 2 = 0; 5 = 130; 136 = 1 }
    $lRaro = New-Lectura (New-CrudoFalso $nv)
    Comprobar 'NVMe: temperatura y horas ilegibles no se inventan' ($null -eq $lRaro.Temperatura -and $null -eq $lRaro.Horas -and $lRaro.Vida -eq 0)
    $corto = $false
    try { [void](ConvertFrom-Nvme (New-Object byte[] 100)) } catch { $corto = $true }
    Comprobar 'NVMe con respuesta incompleta: error, no datos' $corto

    # ----------------------------------------------------- Historial, avisos, informe
    Titulo 'Pulso de Disco: historial, avisos e informes'
    foreach ($t in 25, 26, 27) {
        $x = New-RegistroSalud $lSano 'Bueno'; $x.Temperatura = $t; $x.Fecha = "2026-01-0$($t - 24) 10:00"
        Guardar-Historial $x
    }
    [IO.File]::AppendAllText($PulsoHistorial, "{linea cortada`r`n")
    $hist = @(Leer-Historial)
    Comprobar 'Guarda y recupera, e ignora una línea rota' ($hist.Count -eq 3 -and $hist[2].Temperatura -eq 27) "$($hist.Count)"
    Comprobar 'Sin cambios no hay aviso' (@(Get-Cambios $lSano $hist).Count -eq 0)
    $peor = New-SmartFalso @(@(5, 100, 100, 4, 10, $true), @(194, 40, 40, 40, 0, $false))
    $lPeor = New-Lectura (New-CrudoFalso @{ Smart = $peor.D; Umbrales = $peor.U })
    $cambios = @(Get-Cambios $lPeor $hist)
    Comprobar 'Avisa si aumentan los sectores y la temperatura' ($cambios.Count -eq 2) (($cambios | ForEach-Object { $_.Titulo }) -join '; ')
    Comprobar 'El aumento sube el estado a Precaución' ((Unir-Cambios $eSano $cambios).Estado -eq 'Precaución')
    Comprobar 'No mezcla discos distintos' (@(Get-Cambios $lHdd $hist).Count -eq 0)
    $r1 = New-RegistroSalud $lSano 'Bueno'; $r1.Fecha = '2026-01-03 10:10'; $r1.Temperatura = 27
    $r2 = New-RegistroSalud $lSano 'Bueno'; $r2.Fecha = '2026-01-03 10:40'
    Comprobar 'No llena el historial con lecturas repetidas' (-not (Test-GuardarSalud $r1 $hist) -and (Test-GuardarSalud $r2 $hist))
    Set-Content -LiteralPath $PulsoAjustes -Value '{"TempSSD":55,"TempHDD":9999,"Sectores":"x","Vida":0}' -Encoding UTF8
    $aj2 = Get-AjustesPulso
    Comprobar 'Los ajustes fuera de rango vuelven al valor normal' ($aj2.TempSSD -eq 55 -and $aj2.TempHDD -eq 50 -and $aj2.Sectores -eq 1 -and $aj2.Vida -eq 10)
    Remove-Item -LiteralPath $PulsoAjustes

    $medida = [pscustomobject]@{ Nombre = 'Secuencial 1 MiB, cola 8'; Modo = 'L'; Pasadas = 3; MBs = 250.5; MejorMBs = 260; IOPS = 239; LatenciaUs = 33000 }
    Guardar-Historial (New-RegistroVelocidad $lSano.Huella $lSano.Modelo @($medida) 'C:, 256 MiB')
    $hist = @(Leer-Historial)
    Comprobar 'La velocidad se guarda y sale en la gráfica' (@(Get-Serie $hist $lSano.Huella 'Lectura secuencial (MB/s)')[0].Valor -eq 250.5)
    $lSano.Notas = @('Nota con SERIE50026B7 y <b>etiqueta</b>')
    $dos = @([pscustomobject]@{ Lectura = $lSano; Evaluacion = $eSano }, [pscustomobject]@{ Lectura = $lHdd; Evaluacion = $eHdd })
    $txt = New-InformeTexto $dos $hist; $html = New-InformeHtml $dos $hist
    foreach ($s in 'SERIE50026B7', 'HDD-998877') {
        Comprobar "El informe no contiene la serie $s" (-not $txt.Contains($s) -and -not $html.Contains($s) -and -not ([IO.File]::ReadAllText($PulsoHistorial).Contains($s)))
    }
    Comprobar 'El informe trae estado, tabla y velocidad' ($txt -match 'BUENO' -and $txt -match 'Sectores reasignados' -and $txt -match '260|250' -and $html -match 'Secuencial 1 MiB')
    Comprobar 'El HTML no deja pasar etiquetas de los datos' (-not $html.Contains('<b>etiqueta</b>'))
    $lSano.Notas = @()

    # --------------------------------------------------------------- Seguridad
    Titulo 'Pulso de Disco: seguridad'
    $tk = $null; $er = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'PulsoDisco.ps1'), [ref]$tk, [ref]$er)
    $ordenes = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Select-Object -Unique)
    $malas = @($ordenes | Where-Object { $_ -match '^(Format|Clear|Initialize|Set|Remove|Reset|Update|Repair|Optimize|New|Resize)-(Volume|Disk|Partition|PhysicalDisk|Storage.*|VirtualDisk)$|Firmware|MpPreference|NetFirewall|^(diskpart|format|cipher|Invoke-WebRequest|Invoke-RestMethod|Invoke-Expression|Start-BitsTransfer|Remove-Item|Invoke-CimMethod|Invoke-WmiMethod)$' })
    Comprobar 'No usa órdenes que formateen, borren discos o descarguen' ($malas.Count -eq 0) ($malas -join ', ')
    $abre = [regex]::Matches($PulsoCodigo, 'CreateFileW\((?!string)[^;]+;')
    $fisico = @($abre | Where-Object { $_.Value -match 'PhysicalDrive' })
    Comprobar 'El disco físico solo se abre con acceso 0 (consultas)' ($fisico.Count -eq 1 -and $fisico[0].Value -match 'numero, 0, 3,' -and $abre.Count -eq 2)
    Comprobar 'Sin espacio suficiente no empieza' ([bool](Test-Espacio 1200MB 256MB 'NTFS') -and -not (Test-Espacio 2GB 256MB 'NTFS'))
    Comprobar 'FAT32 no admite 4 GiB' ([bool](Test-Espacio 100GB 4GB 'FAT32'))
    Comprobar 'Calcula lo máximo que escribirá' ((Get-EscrituraMaxima 256MB 3 4 $false) -eq 13 * 256MB)
    $zonaP = Join-Path $pulsoTrabajo 'restos'
    New-Item -ItemType Directory -Path $zonaP | Out-Null
    $propio = Join-Path $zonaP "PulsoDisco_prueba_$('a' * 32).tmp"
    $ajenos = @('PulsoDisco_prueba_mio.tmp', 'documento.txt', "xPulsoDisco_prueba_$('a' * 32).tmp" | ForEach-Object { Join-Path $zonaP $_ })
    foreach ($a in @($propio) + $ajenos) { Set-Content -LiteralPath $a -Value 'x' }
    [void]@(Borrar-Restos $zonaP)
    Comprobar 'Borra solo sus propios restos' (-not (Test-Path -LiteralPath $propio) -and @($ajenos | Where-Object { Test-Path -LiteralPath $_ }).Count -eq 3)

    Cargar-Nativo
    Comprobar 'El motor de velocidad compila' ([bool]('PulsoDisco.Motor' -as [type]))
    $una = [PulsoDisco.Prueba[]]@(New-Object PulsoDisco.Prueba -ArgumentList 'Aleatoria', 4096, 4, $true)
    $rechazos = 0
    foreach ($mala in 'C:\Users\mi documento.txt', '\\.\PhysicalDrive0', 'C:\', "\\.\C:\PulsoDisco_prueba_$('a' * 32).tmp") {
        try { [void](New-Object PulsoDisco.Motor -ArgumentList $mala, ([int64]16MB), 1, ([double]1), $false, $false, $una) } catch { $rechazos++ }
    }
    Comprobar 'El motor rechaza cualquier archivo que no sea el suyo' ($rechazos -eq 4) "$rechazos de 4"

    if ($esWindows) {
        # ------------------------------------------------------------ Velocidad real
        Titulo 'Pulso de Disco: velocidad (archivo de prueba de 16 MiB)'
        $nuevaRuta = { Join-Path $pulsoTrabajo ('PulsoDisco_prueba_{0}.tmp' -f [guid]::NewGuid().ToString('N')) }
        $todas = [PulsoDisco.Prueba[]]@($PulsoPerfiles['Completa'] | ForEach-Object { New-Object PulsoDisco.Prueba -ArgumentList $_[0], $_[1], $_[2], $_[3] })
        $m = New-Object PulsoDisco.Motor -ArgumentList (& $nuevaRuta), ([int64]16MB), 1, ([double]0.5), $false, $true, $todas
        $m.Iniciar(); $aTiempo = $m.Esperar(90000)
        Comprobar 'La prueba termina' ($aTiempo -and $m.Estado -eq 'terminado') "$($m.Estado) $($m.Error)"
        $res = @($m.Resultados)
        Comprobar 'Da 12 medidas, todas mayores que 0' ($res.Count -eq 12 -and @($res | Where-Object { $_.MBs -le 0 -or $_.IOPS -le 0 -or $_.LatenciaUs -le 0 }).Count -eq 0) "$($res.Count)"
        foreach ($x in $res) { Write-Host ('    {0,-28} {1} {2,9:N1} MB/s {3,9:N0} IOPS {4,10:N1} us' -f $x.Nombre, $x.Modo, $x.MBs, $x.IOPS, $x.LatenciaUs) }
        Comprobar 'Borra el archivo temporal' ($m.ArchivoBorrado -and -not (Test-Path -LiteralPath $m.Ruta))
        Comprobar 'No escribe más de lo anunciado' ($m.BytesEscritos -le (Get-EscrituraMaxima 16MB 1 4 $true)) ('{0:N0} MiB' -f ($m.BytesEscritos / 1MB))

        $m = New-Object PulsoDisco.Motor -ArgumentList (& $nuevaRuta), ([int64]256MB), 9, ([double]3), $false, $false, $todas
        $m.Iniciar(); Start-Sleep -Milliseconds 300; $m.Cancelar(); [void]$m.Esperar(60000)
        Comprobar 'Al cancelar para y borra el archivo' ($m.Estado -eq 'cancelado' -and -not (Test-Path -LiteralPath $m.Ruta)) "$($m.Estado) $($m.Error)"

        $ocupada = & $nuevaRuta
        Set-Content -LiteralPath $ocupada -Value 'no tocar'
        $m = New-Object PulsoDisco.Motor -ArgumentList $ocupada, ([int64]16MB), 1, ([double]0.5), $false, $false, $todas
        $m.Iniciar(); [void]$m.Esperar(30000)
        Comprobar 'Si el archivo ya existe, da error y no lo toca' ($m.Estado -eq 'error' -and $m.Error -and (Get-Content -LiteralPath $ocupada) -eq 'no tocar') $m.Error

        # ------------------------------------------------------------------ Ventana
        Titulo 'Pulso de Disco: ventana (se abre sola unos segundos; no la toques)'
        $lecturaReal = ${function:Iniciar-Lectura}
        function Iniciar-Lectura { }
        function Preguntar { param($Texto) $script:pulsoPreguntas += $Texto; 'No' }
        $pulsoPreguntas = @()
        New-Ventana
        $UI.Form.TopMost = $true
        $UI.Form.Show(); $UI.Reloj.Stop()
        Aplicar-Lecturas @($lSano, $lHdd, $lNv, $lUsb)
        $UI.VMedidas = @((New-RegistroVelocidad 'x' 'x' $res 'prueba').Medidas)
        $capturas = Join-Path $PSScriptRoot 'capturas_pulso'
        New-Item -ItemType Directory -Path $capturas -Force | Out-Null
        foreach ($n in @(@('Salud', 0), @('Salud', 1), @('Salud', 3), @('S.M.A.R.T.', 0), @('Velocidad', 0), @('Historial', 0))) {
            $UI.Selector.SelectedIndex = $n[1]
            Ir-A $n[0]; $UI.Form.Refresh()
            foreach ($i in 1..8) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 50 }
            $foto = New-Object Drawing.Bitmap -ArgumentList $UI.Form.Width, $UI.Form.Height
            $gf = [Drawing.Graphics]::FromImage($foto)
            $gf.CopyFromScreen($UI.Form.Location, [Drawing.Point]::Empty, $UI.Form.Size); $gf.Dispose()
            $foto.Save((Join-Path $capturas ('{0}_{1}.png' -f ($n[0] -replace '\.', ''), $n[1])), [Drawing.Imaging.ImageFormat]::Png); $foto.Dispose()
        }
        Comprobar 'Las cuatro páginas se dibujan sin errores' (-not $UI.UltimoError) $UI.UltimoError
        Comprobar 'La tabla S.M.A.R.T. tiene filas' ($UI.TablaSmart.Rows.Count -gt 0) "$($UI.TablaSmart.Rows.Count)"
        $UI.Selector.SelectedIndex = 0; Ir-A 'Velocidad'
        Pulsar-Velocidad
        Comprobar 'La prueba de velocidad pide permiso y, si dices No, no empieza' ($null -eq $UI.Motor -and $pulsoPreguntas.Count -gt 0) "$(@($pulsoPreguntas)[-1])"

        Titulo 'Pulso de Disco: lectura real de tus discos'
        ${function:Iniciar-Lectura} = $lecturaReal
        $UI.UltimoError = ''; $UI.Leido = $false
        Iniciar-Lectura
        $reloj = [Diagnostics.Stopwatch]::StartNew(); $parada = 0
        while ($UI.Lectura -and $reloj.Elapsed.TotalSeconds -lt 90) {
            $t0 = $reloj.ElapsedMilliseconds
            [Windows.Forms.Application]::DoEvents()
            if (-not $UI.Lectura.Espera.IsCompleted) { $parada = [Math]::Max($parada, $reloj.ElapsedMilliseconds - $t0) }
            Latido; Start-Sleep -Milliseconds 20
        }
        Comprobar 'Lee los discos sin errores' (-not $UI.Lectura -and -not $UI.UltimoError -and $UI.Discos.Count -gt 0) $UI.UltimoError
        Comprobar 'La ventana responde mientras lee' ($parada -lt 1000) "pausa máxima $parada ms"
        # Se anota lo leído, sin número de serie. "no disponible" no es un fallo del programa.
        foreach ($linea in ((New-InformeTexto $UI.Discos @()) -split "`r`n")) { $resultados.Add("    $linea"); Write-Host "    $linea" }
        $UI.Form.Close(); $UI.Form.Dispose()
    }
} catch {
    Comprobar 'Las pruebas de Pulso de Disco terminaron sin errores' $false "$($_.Exception.Message) (línea $($_.InvocationInfo.ScriptLineNumber))"
} finally {
    if (Test-Path -LiteralPath $pulsoTrabajo) { Remove-Item -LiteralPath $pulsoTrabajo -Recurse -Force }
}
