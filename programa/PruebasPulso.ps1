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

    # ------------------------------------------- Riesgos, características y registro
    Titulo 'Pulso de Disco: riesgos y características'
    $nivelDe = { param($r, $n) @($r | Where-Object { $_.Nombre -eq $n })[0].Nivel }
    $gib = [int64]1073741824
    $partes = @(
        @{ Numero = 1; Letra = $null; Tipo = 'Recovery'; Inicio = 1048576; Tamano = 500MB; Sistema = ''; Total = 0; Libre = 0; Cluster = 0; Salud = ''; Cifrado = '' },
        @{ Numero = 2; Letra = 'C'; Tipo = 'IFS'; Inicio = 501MB; Tamano = 200 * $gib; Sistema = 'NTFS'; Total = 200 * $gib - 4096; Libre = 90 * $gib; Cluster = 4096; Salud = 'Healthy'; Cifrado = '' })
    $id = New-Object byte[] 512
    foreach ($p in @(@(76, 0x10E), @(77, 4), @(75, 31), @(80, 0x7F0), @(82, 1), @(85, 1), @(128, 1), @(168, 3), @(169, 1), @(217, 1))) { [Array]::Copy([BitConverter]::GetBytes([uint16]$p[1]), 0, $id, 2 * $p[0], 2) }
    $ata = ConvertFrom-Identify $id
    Comprobar 'Ficha SATA: velocidad, formato, norma y TRIM' ($ata.Maxima -eq '6 Gb/s' -and $ata.Actual -eq '3 Gb/s' -and $ata.Formato -eq '2,5 pulgadas' -and $ata.Norma -eq 'ACS-3' -and $ata.Trim -and $ata.Cola -eq 32 -and $ata.Smart -eq 'encendido') "$($ata.Maxima), $($ata.Actual), $($ata.Norma)"
    Comprobar 'Ficha SATA vacía o cortada: sin datos, no inventa' ($null -eq (ConvertFrom-Identify (New-Object byte[] 512)) -and $null -eq (ConvertFrom-Identify (New-Object byte[] 40)))
    $ficha = @{ SectorLogico = 512; SectorFisico = 512; Estilo = 'MBR'; Particiones = $partes; Trim = $true; Cache = 'activada'; Ata = $ata; IdNvme = $null; TrimWindows = $true; Errores = @() }
    $sinEventos = Get-ResumenEventos @() 0 @('C')
    $lOk = New-Lectura (New-CrudoFalso @{ Smart = $sano.D; Umbrales = $sano.U; Ficha = $ficha; Eventos = $sinEventos })
    $eOk = Get-EstadoDisco $lOk $aj
    $rOk = @(Get-Riesgos $lOk $aj $eOk $null)
    Comprobar 'Disco sano: ningún riesgo alto ni de atención' (@($rOk | Where-Object { $_.Nivel -eq 'Alto' -or $_.Nivel -eq 'Atención' }).Count -eq 0 -and $eOk.Estado -eq 'Bueno') (($rOk | ForEach-Object { "$($_.Nombre)=$($_.Nivel)" }) -join '; ')
    $rUsb = @(Get-Riesgos $lUsb $aj $eUsb $null)
    Comprobar 'Sin datos dice "Sin datos", nunca "Bajo"' (@($rUsb | Where-Object { $_.Nivel -ne 'Sin datos' }).Count -eq 0) (($rUsb | ForEach-Object { $_.Nivel }) -join ', ')
    $rHdd = @(Get-Riesgos $lHdd $aj $eHdd $null)
    Comprobar 'Sectores pendientes: riesgo alto y sale el primero' ((& $nivelDe $rHdd 'Sectores dañados o débiles') -eq 'Alto' -and $rHdd[0].Nivel -eq 'Alto')
    Comprobar 'Todos los riesgos explican y dicen qué hacer' (@($rOk + $rHdd + $rUsb | Where-Object { -not $_.Explica -or -not $_.Hacer -or -not $_.Medido }).Count -eq 0)
    $ev = Get-ResumenEventos @(
        [pscustomobject]@{ Id = 7; Proveedor = 'disk'; Textos = @('\Device\Harddisk0\DR0') }, [pscustomobject]@{ Id = 7; Proveedor = 'disk'; Textos = @('\Device\Harddisk10\DR10') },
        [pscustomobject]@{ Id = 153; Proveedor = 'disk'; Textos = @('\Device\Harddisk0\DR0', '0x1000', '0') }, [pscustomobject]@{ Id = 55; Proveedor = 'Ntfs'; Textos = @('C:', 'x') },
        [pscustomobject]@{ Id = 55; Proveedor = 'Ntfs'; Textos = @('D:') }, [pscustomobject]@{ Id = 129; Proveedor = 'storahci'; Textos = @('\Device\RaidPort0') }) 0 @('C')
    Comprobar 'Registro de Windows: cuenta solo los avisos de este disco' ($ev.Danados -eq 1 -and $ev.Conexion -eq 1 -and $ev.Archivos -eq 1 -and $ev.SinDisco -eq 1) "$($ev.Danados), $($ev.Conexion), $($ev.Archivos), $($ev.SinDisco)"
    $lEv = New-Lectura (New-CrudoFalso @{ Smart = $sano.D; Umbrales = $sano.U; Ficha = $ficha; Eventos = $ev })
    Comprobar 'Un bloque dañado visto por Windows baja el estado a Precaución' ((Get-EstadoDisco $lEv $aj).Estado -eq 'Precaución')
    $mala = [byte[]]$sano.D.Clone(); $mala[363] = 0x70
    Comprobar 'Autoprueba fallida: Malo' ((Get-EstadoDisco (New-Lectura (New-CrudoFalso @{ Smart = $mala; Umbrales = $sano.U })) $aj).Estado -eq 'Malo')
    $car = @(Get-Caracteristicas $lOk)
    Comprobar 'Características completas y sin número de serie' ($car.Count -ge 20 -and (($car | ForEach-Object { $_.Valor }) -join ' ') -notmatch 'SERIE50026B7') "$($car.Count)"
    Comprobar 'Sin ficha, las características no dan error' (@(Get-Caracteristicas $lUsb | Where-Object { $_.Valor -eq 'no disponible' }).Count -gt 5)

    # ------------------------------------------------------------------ Superficie
    Titulo 'Pulso de Disco: superficie con un disco simulado'
    Cargar-Nativo
    $mapaMalo = { param($p, $b) if ($p -lt 5MB + 12288 -and $p + $b -gt 5MB + 4096) { 23 } else { 0 } }
    $m = New-Object PulsoDisco.Escaner -ArgumentList ([PulsoDisco.Lectora]$mapaMalo), ([int64](40MB + 512)), $true, 20
    $m.Recorrer(); $z = @($m.Zonas)
    Comprobar 'Encuentra el sitio exacto de los sectores ilegibles' ($m.Estado -eq 'terminado' -and $z.Count -eq 1 -and $z[0].Desde -eq (5MB + 4096) -and $z[0].Bytes -eq 8192 -and $z[0].Clase -eq 4 -and $z[0].Exacta) "$($m.Estado) $($m.Error); $($z.Count) zona(s)"
    Comprobar 'Lee todo el disco, también el final' ($m.Hechos -eq 41 -and $m.Bien -eq 40 -and $m.Ilegibles -eq 1 -and @($m.Mapa | Where-Object { $_ -eq 0 }).Count -eq 0) "$($m.Hechos) de $($m.Total)"
    $veces = @{ n = 0 }
    $m = New-Object PulsoDisco.Escaner -ArgumentList ([PulsoDisco.Lectora]{ param($p, $b) if ($p -eq 3MB -and $b -eq 1MB) { 1117 } else { 0 } }), ([int64]10MB), $true, 10
    $m.Recorrer()
    Comprobar 'Si falla y luego se deja leer, lo marca como inestable' ($m.Inestables -eq 1 -and $m.Ilegibles -eq 0 -and $m.Mapa[3] -eq 3)
    $m = New-Object PulsoDisco.Escaner -ArgumentList ([PulsoDisco.Lectora]{ param($p, $b) if ($p -eq 2MB) { Start-Sleep -Milliseconds 200 }; 0 }), ([int64]5MB), $true, 5
    $m.Recorrer()
    Comprobar 'Señala una zona lenta' ($m.Lentos -eq 1 -and @($m.Zonas)[0].Desde -eq 2MB)
    $m = New-Object PulsoDisco.Escaner -ArgumentList ([PulsoDisco.Lectora]{ param($p, $b) if ($p -ge 2MB) { 1167 } else { 0 } }), ([int64]5MB), $true, 5
    $m.Recorrer()
    Comprobar 'Si se desconecta el disco, da error y no dice que terminó' ($m.Estado -eq 'error' -and $m.Error) $m.Error
    $m = New-Object PulsoDisco.Escaner -ArgumentList ([PulsoDisco.Lectora]{ param($p, $b) 23 }), ([int64]200MB), $true, 100
    $m.Recorrer()
    Comprobar 'Con demasiadas zonas malas se para sola' ($m.Estado -eq 'detenido' -and $m.Ilegibles -eq 100) "$($m.Estado), $($m.Ilegibles)"
    $m = New-Object PulsoDisco.Escaner -ArgumentList ([PulsoDisco.Lectora]{ param($p, $b) 0 }), ([int64]1000MB), $false, 50
    $m.Recorrer(); $reg = New-RegistroSuperficie $lOk $m $false
    Comprobar 'La rápida dice cuánto leyó de verdad' ($m.Total -eq 200 -and $reg.Porcentaje -eq 20 -and @($m.Mapa | Where-Object { $_ -ne 1 }).Count -eq 0) "$($reg.Porcentaje) %"
    $m = New-Object PulsoDisco.Escaner -ArgumentList ([PulsoDisco.Lectora]$mapaMalo), ([int64]40MB), $true, 20
    $m.Recorrer(); Guardar-Historial (New-RegistroSuperficie $lOk $m $true)
    $sup = Get-UltimaSuperficie @(Leer-Historial) $lOk.Huella
    Comprobar 'Una zona ilegible sube el riesgo y el estado' ($sup.Ilegibles -eq 1 -and @($sup.Sectores)[0].Sector -eq 10248 -and (& $nivelDe @(Get-Riesgos $lOk $aj $eOk $sup) 'Sectores dañados o débiles') -eq 'Alto' -and (Get-EstadoDisco $lOk $aj $sup).Estado -eq 'Precaución')
    $u1 = Get-UbicacionZona (501MB + 40960) $partes; $u2 = Get-UbicacionZona (230 * $gib) $partes
    Comprobar 'Sabe en qué unidad cae una zona' ($u1.Letra -eq 'C' -and $u1.Cluster -eq 10 -and $u2.Nombre -eq 'Sin partición')
    Comprobar 'Lee la ruta que da fsutil, en cualquier idioma' ((Get-TextoCluster @('Cluster 0x0000000000002000 used by ----D \Users\Ana\Mis fotos\a b.jpg::$DATA')) -eq '\Users\Ana\Mis fotos\a b.jpg' -and (Get-TextoCluster @('')) -eq 'Ningún archivo')

    # ----------------------------------------------------------------- Particiones
    Titulo 'Pulso de Disco: particiones simuladas (no toca ningún disco)'
    $pl = Get-PlanParticion 100 'GB de fabricante' @() (500 * $gib) 'GPT'
    Comprobar 'Calcula 100 GB de fabricante' ($pl.MB -eq 95368 -and $pl.Bytes -eq 100000595968 -and $pl.Cabe) "$($pl.MB) MB"
    $pl = Get-PlanParticion 100 'GB como los muestra Windows' @() (500 * $gib) 'GPT'
    Comprobar 'Calcula 100 GB como los muestra Windows' ($pl.MB -eq 102401) "$($pl.MB) MB"
    Comprobar 'Disco lleno: no cabe y dice por qué' (-not (Get-PlanParticion 100 'GB de fabricante' $partes 240057409536 'MBR').Cabe)
    Comprobar 'Tamaño 0: no se acepta' (-not (Get-PlanParticion 0 'GB de fabricante' @() (500 * $gib) 'GPT').Cabe)
    $cuatro = @(1..4 | ForEach-Object { @{ Numero = $_; Letra = $null; Tipo = 'IFS'; Inicio = $_ * $gib; Tamano = $gib } })
    Comprobar 'MBR con 4 particiones: no deja crear otra' (-not (Get-PlanParticion 10 'GB de fabricante' $cuatro (500 * $gib) 'MBR').Cabe -and (Get-PlanParticion 10 'GB de fabricante' $cuatro (500 * $gib) 'GPT').Cabe)
    Comprobar 'MBR no pasa de 2 TB' (-not (Get-PlanParticion 3 'TB de fabricante' @() 4000000000000 'MBR').Cabe -and (Get-PlanParticion 3 'TB de fabricante' @() 4000000000000 'GPT').Cabe)
    # Discos al azar: se "crean" particiones hasta llenarlos y se comprueba que ninguna pisa a otra.
    $azar = New-Object Random -ArgumentList 2011; $malos = @(); $creadas = 0; $unidades = @($PulsoUnidades.Keys)
    foreach ($k in 1..$(if ($pulsoCasos) { $pulsoCasos } else { 60 })) {
        [int64]$tam = $azar.Next(20, 4000) * [int64]1000000000 + $azar.Next(0, 2000) * 512
        $lista = @(); [int64]$pos = 1048576
        foreach ($j in 1..$azar.Next(1, 5)) {     # particiones previas, algunas sin alinear
            [int64]$ini = $pos + $azar.Next(0, 3000000) * 512; [int64]$largo = [int64]($azar.NextDouble() * $tam / 5 / 512) * 512 + 512
            if ($ini + $largo -lt $tam - 1048576) { $lista += @{ Numero = $j; Letra = $null; Tipo = 'IFS'; Inicio = $ini; Tamano = $largo }; $pos = $ini + $largo }
        }
        foreach ($j in 1..12) {
            $un = $unidades[$azar.Next(0, 4)]; $cant = [decimal]([Math]::Round($azar.NextDouble() * $(if ($un -like 'TB*') { 1 } else { 400 }) + 0.01, 2))
            $p = Get-PlanParticion $cant $un $lista $tam 'GPT'
            if (-not $p.Cabe) { continue }
            $creadas++
            if ($p.Inicio % 1048576 -ne 0 -or $p.Bytes -lt $p.Pedidos -or $p.Sobra -gt 2097152 -or $p.Inicio -lt 1048576 -or $p.Inicio + $p.Bytes -gt $tam - 1048576) { $malos += "tamaño o sitio: $cant $un" }
            foreach ($q in $lista) { if ($p.Inicio -lt $q.Inicio + $q.Tamano -and $q.Inicio -lt $p.Inicio + $p.Bytes) { $malos += "pisa otra: $cant $un" } }
            $lista += @{ Numero = 100 + $j; Letra = $null; Tipo = 'IFS'; Inicio = $p.Inicio; Tamano = $p.Bytes }
        }
    }
    Comprobar 'Particiones al azar: ninguna pisa a otra ni se sale del disco' ($malos.Count -eq 0 -and $creadas -gt 50) "$creadas creadas en simulación; $(@($malos | Select-Object -First 3) -join '; ')"
    # -------------------------------------------------- Reducir una unidad para hacer sitio
    $hp = @(@{ Numero = 1; Letra = $null; Tipo = 'FAT32 XINT13'; Inicio = [int64]1048576; Tamano = [int64]104857600; Sistema = 'FAT32'; Libre = [int64]0; Cifrado = '' }, @{ Numero = 2; Letra = 'C'; Tipo = 'IFS'; Inicio = [int64]105906176; Tamano = [int64]239948791808; Sistema = 'NTFS'; Libre = [int64](150 * $gib); Cifrado = '' })
    $pl = Get-PlanParticion 70 'GB como los muestra Windows' $hp 240057409536 'MBR'; $re = $pl.Reducir
    Comprobar 'Disco lleno como el del HP: propone reducir C: lo justo' (-not $pl.Cabe -and $re.Letra -eq 'C' -and $re.Bytes -eq 71681 * 1MB -and $re.InicioParte + $re.TamNuevo -eq $re.Inicio -and $re.Inicio % 1MB -eq 0 -and $re.Inicio + $re.Bytes -le 240057409536 - 1MB) $pl.Motivo
    $x = Get-PlanReduccion $hp 240057409536 (140 * 1GB) 'C'; Comprobar 'No deja a Windows con menos de 15 GB libres' (-not $x.Plan -and $x.De -eq 'C' -and $x.Maximo -gt 130 * 1GB -and $x.Maximo -lt 136 * 1GB) "máximo $($x.Maximo / 1GB) GB"
    $hp[1].Cifrado = 'cifrada con BitLocker'; Comprobar 'No propone reducir una unidad con BitLocker' (-not (Get-PlanParticion 70 'GB de fabricante' $hp 240057409536 'MBR').Reducir); $hp[1].Cifrado = ''
    $hp[1].Sistema = 'FAT32'; Comprobar 'No propone reducir si no es NTFS' (-not (Get-PlanParticion 70 'GB de fabricante' $hp 240057409536 'MBR').Reducir); $hp[1].Sistema = 'NTFS'
    $malos = @(); $reducidas = 0
    foreach ($k in 1..$(if ($pulsoCasos) { $pulsoCasos } else { 60 })) {
        [int64]$tam = $azar.Next(100, 2000) * [int64]1000000000; $lista = @(); [int64]$pos = 1048576
        foreach ($j in 1..$azar.Next(1, 5)) {
            [int64]$ini = $pos + $azar.Next(0, 3000) * 4096; [int64]$largo = [int64]($azar.NextDouble() * $tam / 3 / 4096) * 4096 + 1GB
            if ($ini + $largo -lt $tam - 1048576) { $lista += @{ Numero = $j; Letra = "$('CDEF'[$j - 1])"; Tipo = 'IFS'; Sistema = 'NTFS'; Inicio = $ini; Tamano = $largo; Libre = [int64]($azar.NextDouble() * $largo); Cifrado = '' }; $pos = $ini + $largo }
        }
        foreach ($j in 1..12) {
            [int64]$pide = $azar.Next(8, 400000) * [int64]1048576; $x = (Get-PlanReduccion $lista $tam $pide).Plan
            if (-not $x) { continue }
            $reducidas++; $una = @($lista | Where-Object { $_.Inicio -eq $x.InicioParte })[0]
            if ($x.InicioParte + $x.TamNuevo -gt $x.Inicio -or $x.TamNuevo -ge $una.Tamano -or $x.TamNuevo % 4096 -ne 0 -or $x.Inicio % 1048576 -ne 0 -or $x.Inicio + $pide -gt $tam - 1048576) { $malos += 'medidas' }
            if ($x.TamNuevo - ($una.Tamano - $una.Libre) -lt $x.TamNuevo / 10 - 1) { $malos += 'deja sin espacio' }
            foreach ($q in $lista) { if ($q.Inicio -ne $x.InicioParte -and $x.Inicio -lt $q.Inicio + $q.Tamano -and $q.Inicio -lt $x.Inicio + $pide) { $malos += 'pisa otra' } }
        }
    }
    Comprobar 'Reducciones al azar: ni pisan otra partición ni quitan espacio ocupado' ($malos.Count -eq 0 -and $reducidas -gt 50) "$reducidas en simulación; $(@($malos | Select-Object -First 3) -join '; ')"
    $crea = @([regex]::Matches([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'PulsoDisco.ps1')), '(?i)\b(New|Remove|Resize|Set)-Partition\b|\bFormat-Volume\b|\bdiskpart\b|\bClear-Disk\b|\bInitialize-Disk\b'))
    Comprobar 'El programa no contiene órdenes que cambien particiones' ($crea.Count -eq 0)

    # ----------------------------------------------------------------------- Copia
    Titulo 'Pulso de Disco: copia completa (solo las comprobaciones previas)'
    $des = { param($letra, $formato, $libre, $hay) Test-DestinoCopia $lOk $letra $formato $libre $hay }
    Comprobar 'Acepta otro disco NTFS con espacio' (-not (& $des 'E' 'NTFS' (400 * $gib) $false))
    Comprobar 'Rechaza el mismo disco, FAT32, poco espacio y una imagen anterior' ([bool](& $des 'C' 'NTFS' (400 * $gib) $false) -and [bool](& $des 'E' 'FAT32' (400 * $gib) $false) -and [bool](& $des 'E' 'NTFS' (100 * $gib) $false) -and [bool](& $des 'E' 'NTFS' (400 * $gib) $true))
    Comprobar 'Sin saber cuánto ocupa, no empieza' ([bool](Test-DestinoCopia (New-Lectura (New-CrudoFalso @{ Ficha = @{ Particiones = @() } })) 'E' 'NTFS' (400 * $gib) $false))
    Comprobar 'La orden incluye el arranque solo si es el disco de Windows' (((Get-OrdenCopia $lOk 'E' 'C:') -join ' ') -eq 'start backup -backupTarget:E: -include:C: -allCritical -quiet' -and ((Get-OrdenCopia $lOk 'E' 'D:') -join ' ') -notmatch 'allCritical')

    # ------------------------------------------------- Clonador (no toca ningún disco)
    Titulo 'Clonador: solo cálculos y comprobaciones, no toca ningún disco'
    Cargar-Clon
    Comprobar 'El clonador compila' ([bool]('PulsoClon.Copiador' -as [type]))
    $kp = { param($n, $i, $t, $l, $c) $o = @{ Numero = $n; Letra = $l; Inicio = [int64]$i; Tamano = [int64]$t; Guid = ''; GptType = ''; MbrType = 7; Extendida = $false; Activa = $false; EsWindows = $false; EsSistema = $false; Sistema = 'NTFS'; Etiqueta = ''; Usado = 0; Volumen = ''; Cifrada = $false; Tipo = 'IFS' }; foreach ($q in $c.Keys) { $o[$q] = $c[$q] }; [pscustomobject]$o }
    $kd = { param($c) $o = @{ Numero = 1; Modelo = 'NUEVO'; Serie = 'B'; Id = 'B'; Tamano = [int64]500GB; Bus = 'USB'; Ubicacion = ''; Estilo = 'RAW'; Sector = 512; EsWindows = $false; EsArranque = $false; Paginacion = $false; TienePrograma = $false; Particiones = @(); Letras = @() }; foreach ($q in $c.Keys) { $o[$q] = $c[$q] }; [pscustomobject]$o }
    $kPartes = @((& $kp 1 1MB 50MB $null @{ Activa = $true; EsSistema = $true }), (& $kp 2 51MB (200GB + 512) 'C' @{ EsWindows = $true }), (& $kp 3 201GB 500MB $null @{ MbrType = 39 }))
    $kO = & $kd @{ Numero = 0; Modelo = 'ORIGINAL'; Serie = 'A'; Id = 'A'; Tamano = [int64]240GB; EsWindows = $true; EsArranque = $true; Particiones = $kPartes }
    foreach ($e in 'MBR', 'GPT') {
        foreach ($am in $true, $false) {
            $pl = Get-PlanClon $kO (& $kd @{}) $e $am; $mal = 0; [int64]$pos = 1MB
            foreach ($x in $pl.Partes) { if ($x.Inicio -lt $pos -or $x.Inicio % 1MB -or $x.Tamano % 1MB -or ($x.Fuente -and $x.Tamano -lt $x.Fuente.Tamano)) { $mal++ }; $pos = $x.Inicio + $x.Final }
            Comprobar "Plan $e, ampliar=${am}: sin solapes y dentro del disco" ($pl.Vale -and -not $mal -and $pos -le 500GB - 1MB -and $pl.Partes[-1].Clase -eq 'Cruda') $pl.Motivo
        }
    }
    $rechaza = [ordered]@{
        'el disco de Windows' = @{ EsWindows = $true }; 'el mismo número' = @{ Numero = 0 }; 'el mismo identificador' = @{ Id = 'A'; Serie = 'A' }; 'el archivo de paginación' = @{ Paginacion = $true }
        'el programa' = @{ TienePrograma = $true }; 'otro tamaño de sector' = @{ Sector = 4096 }; 'un disco pequeño' = @{ Tamano = [int64]200GB }; 'espacios de almacenamiento' = @{ Bus = 'Spaces' }
    }
    foreach ($q in $rechaza.Keys) { $pl = Get-PlanClon $kO (& $kd $rechaza[$q]) 'GPT' $true; Comprobar "No acepta como destino: $q" (-not $pl.Vale -and $pl.Motivo -and -not @($pl.Partes).Count) $pl.Motivo }
    $kPartes[1].Cifrada = $true; Comprobar 'Con BitLocker no clona' ((Get-PlanClon $kO (& $kd @{}) 'GPT' $true).Motivo -match 'BitLocker'); $kPartes[1].Cifrada = $false
    $kO.Particiones = $kPartes + @((& $kp 4 202GB 1GB 'D' @{}), (& $kp 5 204GB 1GB 'F' @{ Sistema = 'FAT32' }), (& $kp 6 206GB 1GB 'G' @{}))
    Comprobar 'MBR con demasiadas particiones: lo dice; GPT sí puede' (-not (Get-PlanClon $kO (& $kd @{}) 'MBR' $true).Vale -and (Get-PlanClon $kO (& $kd @{}) 'GPT' $true).Vale)
    Comprobar 'Avisa de la unidad que no sabe copiar' ((@(Get-TextoPlan (Get-PlanClon $kO (& $kd @{}) 'GPT' $true)) -join ' ') -match 'NO SE COPIA la unidad F:')
    Comprobar 'Avisa si el formato no encaja con el equipo' ((Get-AvisoFormato 'GPT' 1) -and (Get-AvisoFormato 'MBR' 2) -and -not (Get-AvisoFormato 'MBR' 1) -and -not (Get-AvisoFormato 'GPT' 2))
    $gu = [guid]'01234567-89ab-cdef-0123-456789abcdef'
    Comprobar 'Identificadores de C: en MBR y GPT' (((Get-IdMontaje 'MBR' ([uint32]3735928559) 1048576 '') -join ',') -eq '239,190,173,222,0,0,16,0,0,0,0,0' -and (Get-IdMontaje 'GPT' 0 0 "{$gu}").Length -eq 24)
    $clonAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'Clonador.ps1'), [ref]$null, [ref]$null)
    $borran = @($clonAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -match '^(Clear-Disk|Initialize-Disk|Remove-Partition)$' }, $true))
    $mira = @($clonAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Test-MismoDisco' }, $true) | Where-Object { $_.Extent.StartOffset -lt $borran[0].Extent.StartOffset })
    Comprobar 'Antes de borrar vuelve a comprobar que es el disco elegido' ($borran.Count -eq 3 -and $mira.Count -ge 1)
    $fr = @($clonAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-ReducirYCrear' }, $true))[0]
    $orden = @($fr.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
    $corta = [array]::IndexOf($orden, 'Resize-Partition')
    Comprobar 'Antes de reducir revisa el disco, la unidad, el cargador y el mínimo de Windows' ($corta -gt 0 -and -not @('Test-MismoDisco', 'Test-Enchufado', 'Repair-Volume', 'Get-PartitionSupportedSize' | Where-Object { $i = [array]::IndexOf($orden, $_); $i -lt 0 -or $i -gt $corta }).Count)

    # --------------------------------------------------------------- Seguridad
    Titulo 'Pulso de Disco: seguridad'
    $tk = $null; $er = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'PulsoDisco.ps1'), [ref]$tk, [ref]$er)
    $ordenes = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Select-Object -Unique)
    $malas = @($ordenes | Where-Object { $_ -match '^(Format|Clear|Initialize|Set|Remove|Reset|Update|Repair|Optimize|New|Resize)-(Volume|Disk|Partition|PhysicalDisk|Storage.*|VirtualDisk)$|Firmware|MpPreference|NetFirewall|^(diskpart|format|cipher|Invoke-WebRequest|Invoke-RestMethod|Invoke-Expression|Start-BitsTransfer|Remove-Item|Invoke-CimMethod|Invoke-WmiMethod)$' })
    Comprobar 'No usa órdenes que formateen, borren discos o descarguen' ($malas.Count -eq 0) ($malas -join ', ')
    $abre = [regex]::Matches($PulsoCodigo, 'CreateFileW\((?!string)[^;]+;')
    $fisico = @($abre | Where-Object { $_.Value -match 'PhysicalDrive' })
    # Dos aperturas del disco: una sin acceso a datos (consultas) y otra SOLO de lectura (superficie).
    $sinDatos = @($fisico | Where-Object { $_.Value -match 'numero, 0, 3,' }); $soloLeer = @($fisico | Where-Object { $_.Value -match 'numero, LEER, 3,' })
    Comprobar 'El disco físico nunca se abre para escribir' ($abre.Count -eq 3 -and $fisico.Count -eq 2 -and $sinDatos.Count -eq 1 -and $soloLeer.Count -eq 1 -and [regex]::Matches($PulsoCodigo, 'const uint LEER = 0x80000000;').Count -eq 1)
    $escaner = [regex]::Match($PulsoCodigo, '(?s)public class Escaner.+?public class Prueba').Value
    Comprobar 'La revisión de superficie no tiene ninguna orden de escritura' ($escaner -and $escaner -notmatch 'WriteFile|SetEndOfFile|FSCTL|IOCTL_DISK_SET')
    $fsutil = @([regex]::Matches([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'PulsoDisco.ps1')), 'fsutil\.exe" (\w+ \w+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
    Comprobar 'fsutil solo se usa para consultar' (($fsutil -join ',') -eq 'behavior query,volume querycluster') ($fsutil -join ',')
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
        $escaneado = $m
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
        $UI.SResultado = $escaneado; $UI.SHuella = $lOk.Huella; $UI.SContexto = @{ Lectura = $lOk; Completa = $true }
        Aplicar-Lecturas @($lOk, $lHdd, $lNv, $lUsb)
        $UI.VMedidas = @((New-RegistroVelocidad 'x' 'x' $res 'prueba').Medidas)
        $capturas = Join-Path $PSScriptRoot 'capturas_pulso'
        New-Item -ItemType Directory -Path $capturas -Force | Out-Null
        foreach ($n in @(@('Salud', 0), @('Salud', 1), @('Salud', 3), @('Riesgos', 0), @('Riesgos', 1), @('Superficie', 0), @('S.M.A.R.T.', 0), @('Características', 0), @('Particiones', 0), @('Clonar', 0), @('Copia', 0), @('Velocidad', 0), @('Historial', 0))) {
            $UI.Selector.SelectedIndex = $n[1]
            Ir-A $n[0]; $UI.Form.Refresh()
            foreach ($i in 1..8) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 50 }
            $foto = New-Object Drawing.Bitmap -ArgumentList $UI.Form.Width, $UI.Form.Height
            $gf = [Drawing.Graphics]::FromImage($foto)
            $gf.CopyFromScreen($UI.Form.Location, [Drawing.Point]::Empty, $UI.Form.Size); $gf.Dispose()
            $foto.Save((Join-Path $capturas ('{0}_{1}.png' -f ($n[0] -replace '\.', ''), $n[1])), [Drawing.Imaging.ImageFormat]::Png); $foto.Dispose()
        }
        Comprobar 'Todas las páginas se dibujan sin errores' (-not $UI.UltimoError) $UI.UltimoError
        Comprobar 'La tabla S.M.A.R.T. tiene filas' ($UI.TablaSmart.Rows.Count -gt 0) "$($UI.TablaSmart.Rows.Count)"
        $UI.Selector.SelectedIndex = 0; Ir-A 'Velocidad'
        Pulsar-Velocidad
        Comprobar 'La prueba de velocidad pide permiso y, si dices No, no empieza' ($null -eq $UI.Motor -and $pulsoPreguntas.Count -gt 0) "$(@($pulsoPreguntas)[-1])"

        Pulsar-Superficie; Pulsar-Copia
        Comprobar 'Si dices No, ni la superficie ni la copia empiezan' ($null -eq $UI.Escaner -and $null -eq $UI.Copia)
        $e0 = New-Escaner 0 $false
        $e0.Iniciar(); $reloj = [Diagnostics.Stopwatch]::StartNew()
        while ($e0.Estado -eq 'en curso' -and $reloj.Elapsed.TotalSeconds -lt 15) { Start-Sleep -Milliseconds 100 }
        $e0.Cancelar()
        # Sin administrador Windows no deja leer el disco entero: tiene que decirlo, no fingir que terminó.
        Comprobar 'La lectura real de superficie responde con claridad' (($e0.Estado -eq 'error' -and $e0.Error) -or ($e0.Hechos -gt 0 -and $e0.Estado -ne 'error')) "$($e0.Estado) $($e0.Error); $($e0.Hechos) bloques"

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
