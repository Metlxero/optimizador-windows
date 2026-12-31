# Instala el programa y usa cada botón EN MODO REAL. Cambia ajustes, borra temporales y quita apps:
# solo se ejecuta en los equipos desechables de GitHub.
param([Parameter(Mandatory = $true)][string]$Exe, [Parameter(Mandatory = $true)][ValidateSet('botones', 'pulso', 'menu', 'reparar')][string]$Parte)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'Esta prueba cambia Windows de verdad: solo se ejecuta en los equipos desechables de GitHub.' }
$script:fallosReal = 0; $script:Preguntas = @()
function Comprobar($n, [bool]$b, $d = '') { if (-not $b) { $script:fallosReal++ }; Write-Host ('[{0}] {1}  ({2})' -f $(if ($b) { 'OK' } else { 'FALLA' }), $n, ("$d" -replace '\s+', ' ')) }
function Probar($Nombre, [scriptblock]$Que) { try { . $Que } catch { Comprobar $Nombre $false "$($_.Exception.Message) (línea $($_.InvocationInfo.ScriptLineNumber))" } }
function Girar([scriptblock]$Hasta, [scriptblock]$Paso, $Segundos) {
    $girarReloj = [Diagnostics.Stopwatch]::StartNew()     # nombre propio: los bloques ven las variables de aquí
    while (-not (& $Hasta) -and $girarReloj.Elapsed.TotalSeconds -lt $Segundos) { [Windows.Forms.Application]::DoEvents(); & $Paso; Start-Sleep -Milliseconds 20 }
    return [bool](& $Hasta)
}
function New-Virtual($Ruta, $MB, $Letra, $Nombre) {
    $f = Join-Path $zona 'ordenes.txt'; Set-Content -LiteralPath $f -Encoding ASCII -Value "create vdisk file=`"$Ruta`" maximum=$MB type=expandable", 'attach vdisk'
    & diskpart.exe /s $f | Out-Null; if ($LASTEXITCODE) { throw "diskpart: $LASTEXITCODE" }
    $d = $null; foreach ($i in 1..40) { $d = @(Get-Disk | Where-Object { "$($_.Location)" -eq $Ruta }); if ($d.Count -eq 1) { break }; Start-Sleep -Milliseconds 500 }
    if ($d.Count -ne 1) { throw "No aparece $Ruta" }
    if ($Letra) {
        Initialize-Disk -Number $d[0].Number -PartitionStyle GPT
        $p = New-Partition -DiskNumber $d[0].Number -UseMaximumSize -DriveLetter $Letra
        Format-Volume -Partition $p -FileSystem NTFS -NewFileSystemLabel $Nombre -Confirm:$false | Out-Null
    }
    return $d[0].Number
}
function New-Archivos($Donde, $Cuantos) {
    New-Item -ItemType Directory -Path "$Donde\Mis fotos ñ\sub" -Force | Out-Null; $azar = New-Object Random -ArgumentList 7
    foreach ($i in 1..$Cuantos) { $b = New-Object byte[] $azar.Next(1, 2000000); $azar.NextBytes($b); [IO.File]::WriteAllBytes("$Donde\Mis fotos ñ\sub\foto [$i].bin", $b) }
}
function Get-Sumas($Donde) { return (@(Get-ChildItem -LiteralPath $Donde -Recurse -File | Sort-Object FullName | ForEach-Object { $_.Name + (Get-FileHash -LiteralPath $_.FullName).Hash }) -join '|') }
function Get-Ajuste($Ruta, $Nombre) { $k = Get-Item -LiteralPath $Ruta -ErrorAction SilentlyContinue; if ($k -and $k.GetValueNames() -contains $Nombre) { return "$($k.GetValue($Nombre))" }; return '(no existe)' }

$zona = 'C:\prueba_real'; New-Item -ItemType Directory -Path $zona -Force | Out-Null
$p = Start-Process -FilePath $Exe -ArgumentList '/instalar /silencioso' -PassThru -Wait; if ($p.ExitCode) { throw "No se instaló: $($p.ExitCode)" }
$programa = Join-Path $env:ProgramFiles 'Optimizador para Windows\programa'
Write-Host "Instalado en $programa"
$datos = Join-Path $env:LOCALAPPDATA 'OptimizadorW11'

if ($Parte -eq 'pulso') {
    . (Join-Path $programa 'PulsoDisco.ps1') -SoloFunciones
    function Preguntar($Texto, $Botones, $Icono) { $script:Preguntas += "$Texto"; if ("$Botones" -eq 'YesNo') { return 'Yes' }; return 'OK' }
    Install-WindowsFeature Windows-Server-Backup | Out-Null       # Windows 10 y 11 ya traen wbadmin; Windows Server no
    $na = New-Virtual "$zona\a.vhdx" 3072 'X' 'ORIGEN'; $nb = New-Virtual "$zona\b.vhdx" 8192 'Y' 'DESTINO'; $nc = New-Virtual "$zona\c.vhdx" 400000 $null $null
    New-Archivos 'X:' 40; $sumas = Get-Sumas 'X:\Mis fotos ñ'
    New-Ventana; $UI.Form.Show(); $UI.Reloj.Stop()
    $leer = { Iniciar-Lectura; Girar { -not $UI.Lectura } { Latido } 180 }
    $elegir = { param($n) for ($i = 0; $i -lt $UI.Discos.Count; $i++) { if ("$($UI.Discos[$i].Lectura.Numero)" -eq "$n") { $UI.Selector.SelectedIndex = $i; return $true } }; return $false }
    Probar 'Lee los discos' { $ok = & $leer; Comprobar 'Lee los discos' ($ok -and $UI.Discos.Count -ge 4 -and -not $UI.UltimoError) "$($UI.Discos.Count) discos. $($UI.UltimoError) $($UI.ErroresLectura -join '; ')" }
    Probar 'Todas las páginas se abren' { foreach ($d in 0..($UI.Selector.Items.Count - 1)) { $UI.Selector.SelectedIndex = $d; foreach ($n in @($UI.Paginas.Keys)) { Ir-A $n; $UI.Form.Refresh(); [Windows.Forms.Application]::DoEvents() } }; Comprobar 'Todas las páginas se abren con cada disco' (-not $UI.UltimoError) $UI.UltimoError }
    Probar 'Superficie' {
        foreach ($caso in @(@($na, 1, 'completa'), @(0, 0, 'rápida'))) {
            Ir-A 'Superficie'; [void](& $elegir $caso[0]); $UI.STipo.SelectedIndex = $caso[1]; Pulsar-Superficie
            $empezo = [bool]$UI.Escaner; $fin = Girar { -not $UI.Escaner -and -not $UI.Archivos } { Latido } 300; $m = $UI.SResultado
            Comprobar "Superficie $($caso[2])" ($empezo -and $fin -and $m.Estado -eq 'terminado' -and $m.Ilegibles -eq 0) "$($m.Estado), $($m.Hechos) de $($m.Total). $($m.Error) $(@($script:Preguntas)[-1])"
        }
    }
    Probar 'Velocidad' {
        foreach ($l in 'C', 'X') {
            Ir-A 'Velocidad'; for ($i = 0; $i -lt $UI.VUnidad.Items.Count; $i++) { if ("$($UI.VUnidad.Items[$i])" -like "$l*") { $UI.VUnidad.SelectedIndex = $i } }
            $UI.VTamano.SelectedIndex = 1; $UI.VPasadas.Value = 1; Pulsar-Velocidad; $empezo = [bool]$UI.Motor; $fin = Girar { -not $UI.Motor } { Latido } 240
            $restos = @(Get-ChildItem -LiteralPath (Get-CarpetaPrueba $l) -Recurse -File -ErrorAction SilentlyContinue)
            Comprobar "Prueba de velocidad en ${l}: con medidas y sin dejar archivos" ($empezo -and $fin -and @($UI.VMedidas).Count -gt 0 -and -not $restos.Count) "$(@($UI.VMedidas).Count) medidas. $($UI.VTexto)"
        }
        Comprobar 'La velocidad queda en el historial' (@($UI.Historial | Where-Object { $_.Medidas }).Count -ge 1)
    }
    Probar 'Avisos e informes' {
        Ir-A 'Historial'; $UI.ATempSSD.Value = 61; Guardar-Avisos; Comprobar 'Guarda los avisos' ((Get-Content -LiteralPath $PulsoAjustes -Raw | ConvertFrom-Json).TempSSD -eq 61)
        $series = @($UI.Discos | ForEach-Object { "$($_.Lectura.Serie)".Trim() } | Where-Object { $_.Length -ge 5 })
        foreach ($e in 'html', 'txt') { Escribir-Informe "$zona\informe.$e"; $t = [IO.File]::ReadAllText("$zona\informe.$e"); Comprobar "Informe $e sin número de serie" ($t.Length -gt 500 -and -not @($series | Where-Object { $t.Contains($_) }).Count) "$($t.Length) letras, $($series.Count) series" }
    }
    Probar 'Copia' {
        [void](& $leer); [void](& $elegir $na); Ir-A 'Copia'
        for ($i = 0; $i -lt $UI.CDestino.Items.Count; $i++) { if ("$($UI.CDestino.Items[$i])" -like 'Y:*') { $UI.CDestino.SelectedIndex = $i } }
        Pulsar-Copia; $empezo = [bool]$UI.Copia; $fin = Girar { -not $UI.Copia } { Latido } 420
        $img = @(Get-ChildItem -LiteralPath 'Y:\WindowsImageBackup' -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.vhdx?$' })
        Comprobar 'Copia completa de un disco a otro' ($empezo -and $fin -and $img.Count -and $UI.CLog.Text -match 'Copia terminada' -and (Get-Sumas 'X:\Mis fotos ñ') -eq $sumas) "$($UI.CLog.Text) $(@($script:Preguntas)[-1])"
    }
    Probar 'Partición' {
        [void](& $leer); [void](& $elegir $na); Ir-A 'Particiones'; $UI.PUnidad.SelectedIndex = 0; $UI.PCantidad.Value = [decimal]0.75
        $plan = $UI.PPlan; Comprobar 'Ofrece reducir y crear' ($plan.Reducir -and $UI.PBoton.Text -match 'Reducir X') "$($UI.PBoton.Text). $($plan.Motivo)"
        Pulsar-Crear; $empezo = [bool]$UI.Crea; $fin = Girar { -not $UI.Crea } { Latido } 300; [void](Girar { -not $UI.Lectura } { Latido } 120)
        $partes = @(Get-Partition -DiskNumber $na | Where-Object { [int64]$_.Size -eq [int64]$plan.Bytes })
        Comprobar 'Reduce y crea la partición exacta sin perder archivos' ($empezo -and $fin -and $partes.Count -eq 1 -and (Get-Sumas 'X:\Mis fotos ñ') -eq $sumas) "$($UI.Estado.Text) $(@($script:Preguntas)[-1])"
    }
    Probar 'Clonar' {
        [void](& $leer); Ir-A 'Clonar'; $script:SinVelocidad = $true
        for ($i = 0; $i -lt $UI.KDiscos.Count; $i++) { if ("$($UI.KDiscos[$i].Lectura.Numero)" -eq "$nc") { $UI.KDestino.SelectedIndex = $i } }
        foreach ($e in 0, 1) { $UI.KEstilo.SelectedIndex = $e; $script:Preguntas = @(); Pulsar-Clon; Comprobar "Clonar, formato $e`: enseña el resumen del disco de Windows" (-not $UI.Clon -and @($script:Preguntas)[-1] -match '^SIMULACIÓN' -and @($script:Preguntas)[-1] -match 'SE BORRARÁ TODO') "$(@($script:Preguntas)[-1])" }
        $script:SinVelocidad = $false
    }
    Probar 'Probar sin riesgo' {
        $r = Join-Path $datos 'pruebas_clonador.txt'; if (Test-Path -LiteralPath $r) { Remove-Item -LiteralPath $r }
        Pulsar-ProbarClon; $bien = Girar { (Test-Path -LiteralPath $r) -and (Get-Content -LiteralPath $r -Raw -Encoding UTF8) -match 'FALLOS: \d+' } { Latido } 420
        Comprobar 'Probar sin riesgo clona los discos virtuales con 0 fallos' ($bien -and (Get-Content -LiteralPath $r -Raw -Encoding UTF8) -match 'FALLOS: 0\b') $(if ($bien) { (Get-Content -LiteralPath $r -Encoding UTF8)[-1] })
        Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*PruebasClonador.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    }
    Comprobar 'Pulso de Disco no dio ningún error interno' (-not $UI.UltimoError) $UI.UltimoError
}

if ($Parte -ne 'pulso') {
    . (Join-Path $programa 'VentanaOptimizador.ps1') -SoloVentana
    function Preguntar($Texto, $Botones, $Icono) { $script:Preguntas += "$Texto"; if ("$Botones" -eq 'YesNo') { return 'Yes' }; return 'OK' }
    $todas = @{}; foreach ($v in $Acciones.Values) { foreach ($a in $v) { $todas[$a.Tarea] = $a } }
    $mueve = { param($s = 240) Girar { -not $UI.Trabajo -or $UI.Preguntando } { Latido-Optimizador } $s }
    $marca = { param($re) $n = 0; for ($i = 0; $i -lt $UI.Opciones.Count; $i++) { $si = "$($UI.Lista.Items[$i])" -match $re; if ($si) { $n++ }; $UI.Lista.SetItemChecked($i, $si) }; return $n }
    $bien = { $UI.Situacion -match '^Terminado(, sin cambiar nada)?$' -and $UI.Log.Text -cnotmatch 'ERROR:' }
    New-VentanaOptimizador; $UI.Form.Show(); $UI.Reloj.Stop()
    Cambiar-Modo; Comprobar 'Pasa a modo real' (-not $UI.Simular) "$(@($script:Preguntas)[-1])"
}

if ($Parte -eq 'botones') {
    $cv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion'
    $vigilados = @(@("$cv\Themes\Personalize", 'EnableTransparency'), @('HKCU:\Control Panel\Desktop\WindowMetrics', 'MinAnimate'), @("$cv\Explorer\Advanced", 'TaskbarAnimations'),
        @("$cv\ContentDeliveryManager", 'SilentInstalledAppsEnabled'), @("$cv\ContentDeliveryManager", 'SubscribedContent-338389Enabled'), @('HKCU:\Software\Policies\Microsoft\Windows\Explorer', 'DisableSearchBoxSuggestions'),
        @('HKCU:\System\GameConfigStore', 'GameDVR_Enabled'), @("$cv\GameDVR", 'AppCaptureEnabled'), @('HKLM:\SOFTWARE\Policies\Microsoft\Dsh', 'AllowNewsAndInterests'), @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds', 'EnableFeeds'),
        @("$cv\Explorer\StartupApproved\Run", 'PruebaOptimizador'))
    $foto = { @($vigilados | ForEach-Object { "$($_[1])=$(Get-Ajuste $_[0] $_[1])" }) -join '; ' }
    if (-not (Test-Path -LiteralPath "$cv\Run")) { New-Item -Path "$cv\Run" -Force | Out-Null }
    Set-ItemProperty -LiteralPath "$cv\Run" -Name 'PruebaOptimizador' -Value "$zona\nada.exe"
    $original = & $foto

    Probar 'Diagnóstico' { Empezar-Accion $todas['Diagnostico']; [void](& $mueve); Comprobar 'Diagnóstico' ((& $bien) -and $UI.Log.Text -match 'EN ORDEN DE IMPACTO') "$($UI.Situacion) $($UI.UltimoError)" }
    Probar 'Punto de restauración' {
        Empezar-Accion $todas['Crear-PuntoRestauracion']; [void](& $mueve); $pregunta = $UI.PTipo; Contestar $true; [void](& $mueve)
        # Windows Server no tiene puntos de restauración: ahí se exige que lo diga y no lo dé por hecho.
        Comprobar 'Punto de restauración: lo crea, o dice claramente que no' ($pregunta -eq 'sino' -and ($UI.Log.Text -match 'creado y comprobado' -or ($UI.Situacion -match 'error' -and $UI.Log.Text -match 'No se creó el punto|NO se ha creado'))) $UI.Log.Text
    }
    Probar 'Programas de inicio' {
        Empezar-Accion $todas['Administrar-ProgramasInicio']; [void](& $mueve); $n = & $marca 'PruebaOptimizador'; Contestar $true; [void](& $mueve)
        $v = (Get-ItemProperty -LiteralPath "$cv\Explorer\StartupApproved\Run" -ErrorAction SilentlyContinue).PruebaOptimizador
        Comprobar 'Programas de inicio: desactiva solo el marcado' ($n -eq 1 -and (& $bien) -and $v -and ($v[0] -band 1) -eq 1) "$n marcado; $($UI.Situacion) $($UI.Log.Text)"
    }
    Probar 'Cerrar programas' {
        Add-Type -OutputType WindowsApplication -OutputAssembly "$zona\PruebaCerrar.exe" -ReferencedAssemblies System.Windows.Forms -TypeDefinition 'using System; using System.Windows.Forms; static class P { static byte[] m; [STAThread] static void Main() { m = new byte[90000000]; for (int i = 0; i < m.Length; i += 1024) m[i] = 1; Application.Run(new Form()); GC.KeepAlive(m); } }'
        $x = Start-Process -FilePath "$zona\PruebaCerrar.exe" -PassThru; Start-Sleep -Seconds 4
        Empezar-Accion $todas['Cerrar-SegundoPlano']; [void](& $mueve); $n = & $marca 'PruebaCerrar'; Contestar $true; [void](& $mueve); if ($UI.PTipo -eq 'sino') { Contestar $true; [void](& $mueve) }
        Comprobar 'Cerrar programas: cierra solo el marcado' ($n -eq 1 -and $x.HasExited -and (& $bien)) "$n marcado; $($UI.Situacion) $($UI.Log.Text)"
    }
    Probar 'Limpiar temporales' {
        $viejo = Join-Path $env:TEMP 'opt_viejo [1].tmp'; $nuevo = Join-Path $env:TEMP 'opt_nuevo.tmp'
        foreach ($f in $viejo, $nuevo) { [IO.File]::WriteAllText($f, 'x') }; foreach ($q in 'CreationTime', 'LastWriteTime', 'LastAccessTime') { (Get-Item -LiteralPath $viejo).$q = (Get-Date).AddDays(-9) }
        Empezar-Accion $todas['Limpiar-Temporales']; [void](& $mueve); $pregunta = $UI.PTipo; Contestar $true; [void](& $mueve)
        Comprobar 'Limpiar temporales: borra el viejo y respeta el reciente' ($pregunta -eq 'sino' -and -not (Test-Path -LiteralPath $viejo) -and (Test-Path -LiteralPath $nuevo)) "$env:TEMP $($UI.Situacion) $($UI.Log.Text)"
    }
    Probar 'Limpiar caché' {
        $l = $env:LOCALAPPDATA; $explorador = "$l\Microsoft\Windows\Explorer"
        $si = @("$explorador\thumbcache_prueba.db", "$l\D3DSCache\prueba\a [1].bin", "$l\Microsoft\Windows\WER\ReportArchive\prueba\Report.wer", "$env:ProgramData\Microsoft\Windows\WER\ReportQueue\prueba\Report.wer")
        $no = @("$explorador\iconcache_prueba.db", "$l\Microsoft\Edge\User Data\Default\Cache\prueba.bin", "$l\Google\Chrome\User Data\Default\Cache\prueba.bin", "$l\Microsoft\Windows\INetCache\prueba.bin", "$env:SystemRoot\SoftwareDistribution\Download\prueba.bin", "$env:SystemRoot\Prefetch\prueba.pf")
        foreach ($f in $si + $no) { New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($f)) -Force | Out-Null; [IO.File]::WriteAllBytes($f, (New-Object byte[] 300000)) }
        $enUso = "$explorador\thumbcache_enuso.db"; $a = [IO.File]::Open($enUso, 'Create', 'ReadWrite', 'Read')
        try {
            Empezar-Accion $todas['Limpiar-Cache']; [void](& $mueve); $lista = @($UI.Lista.Items | ForEach-Object { "$_" }); $intactos = @($si | Where-Object { Test-Path -LiteralPath $_ }).Count; $marcadas = $UI.Lista.CheckedItems.Count
            Comprobar 'Limpiar caché: enseña la lista sin borrar ni marcar nada' ($lista.Count -eq 4 -and $intactos -eq 4 -and $marcadas -eq 0) "$marcadas marcadas; $($lista -join '; ')"
            [void](& $marca '.'); Contestar $true; [void](& $mueve)
        } finally { $a.Close() }
        $pendiente = @((Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager').PendingFileRenameOperations) -join '|'
        Comprobar 'Limpiar caché: vacía lo marcado, y sus carpetas' ((& $bien) -and -not @($si | Where-Object { Test-Path -LiteralPath $_ }).Count -and -not (Test-Path -LiteralPath "$l\D3DSCache\prueba")) "$($UI.Situacion) $($UI.Log.Text)"
        Comprobar 'Limpiar caché: lo que está en uso queda para el reinicio' ((Test-Path -LiteralPath $enUso) -and $pendiente -like "*$enUso*" -and $UI.Log.Text -match 'al reiniciar')
        Comprobar 'Limpiar caché: no toca navegadores, Windows Update, iconos ni Prefetch' (@($no | Where-Object { Test-Path -LiteralPath $_ }).Count -eq $no.Count -and $pendiente -notmatch 'iconcache|Edge|Chrome|SoftwareDistribution|Prefetch') "$(@($no | Where-Object { -not (Test-Path -LiteralPath $_) }) -join '; ')"
    }
    Probar 'Quitar apps' {
        Empezar-Accion $todas['Quitar-Apps']; [void](& $mueve)
        if ($UI.PTipo -eq 'lista') { $q = "$($UI.Lista.Items[0])"; [void](& $marca ('^' + [regex]::Escape($q) + '$')); Contestar $true; [void](& $mueve); Comprobar 'Quitar apps: quita la marcada' ((& $bien) -and $UI.Log.Text -match 'HECHO') "$q $($UI.Log.Text)" }
        else { Comprobar 'Quitar apps: dice que no hay ninguna de la lista' ($UI.Situacion -match '^Terminado' -and $UI.Log.Text -match 'No hay ninguna') $UI.Log.Text }
    }
    foreach ($t in 'Reducir-Efectos', 'Quitar-Extras') { Probar $t { Empezar-Accion $todas[$t]; [void](& $mueve); $n = & $marca '.'; Contestar $true; [void](& $mueve); Comprobar "$($todas[$t].Titulo): aplica todo lo marcado" ($n -ge 2 -and (& $bien) -and $UI.Log.Text -match 'HECHO') "$n marcados; $($UI.Situacion) $($UI.Log.Text)" } }
    $cambiado = & $foto; Comprobar 'Los ajustes cambiaron de verdad' ($cambiado -ne $original -and $cambiado -match 'EnableTransparency=0; MinAnimate=0; TaskbarAnimations=0') $cambiado
    Probar 'Optimizar el disco' {
        Empezar-Accion $todas['Optimizar-Disco']; [void](& $mueve); $pregunta = "$($UI.PTexto.Text)"; $esLista = $UI.PTipo
        if ($esLista) { Contestar ($pregunta -match 'TRIM'); [void](& $mueve 400) }
        Comprobar 'Optimizar el disco' ((& $bien)) "$pregunta | $($UI.Situacion) $($UI.Log.Text)"
    }
    Probar 'Antes y después' { Empezar-Accion $todas['Comparar-AntesDespues']; [void](& $mueve); Comprobar 'Antes y después' ((& $bien) -and $UI.Log.Text -match 'Procesos en ejecución') $UI.Log.Text }
    Probar 'Respaldar' {
        [void](New-Virtual "$zona\r.vhdx" 4096 'X' 'RESPALDO'); New-Archivos "$zona\mias" 30; $antes = Get-Sumas "$zona\mias"
        $doc = [Environment]::GetFolderPath('MyDocuments'); New-Item -ItemType Directory -Path $doc -Force | Out-Null; Set-Content -LiteralPath "$doc\carta ñ.txt" -Value 'hola'
        Empezar-Accion $todas['Respaldar-Archivos']; [void](& $mueve); $UI.PRuta.Text = "$zona\mias"; Contestar $true; [void](& $mueve); Contestar $false; [void](& $mueve)
        $UI.PRuta.Text = 'X:\Respaldos'; Contestar $true; [void](& $mueve); $pregunta = "$($UI.PTexto.Text)"; Contestar $true; [void](& $mueve 400)
        $copia = @(Get-ChildItem -LiteralPath 'X:\Respaldos' -Directory)[0].FullName
        Comprobar 'Respaldar archivos: copia completa e idéntica' ((& $bien) -and $UI.Log.Text -match 'Respaldo completo' -and (Get-Sumas (Join-Path $copia 'Otra1')) -eq $antes -and (Test-Path -LiteralPath "$copia\Documentos\carta ñ.txt") -and (Get-Sumas "$zona\mias") -eq $antes) "$pregunta | $($UI.Situacion) $($UI.Log.Text)"
    }
    Probar 'Deshacer' {
        Empezar-Accion $todas['Deshacer-Cambios']; [void](& $mueve); Contestar $true; [void](& $mueve); $ahora = & $foto
        Comprobar 'Deshacer ajustes: todo vuelve como estaba' ((& $bien) -and $ahora -eq $original) "antes: $original || ahora: $ahora || $($UI.Log.Text)"
    }
    Probar 'Abrir Pulso' {
        foreach ($sim in $false, $true) {
            $UI.Simular = $sim; Empezar-Accion $todas['Abrir-PulsoDisco']; [void](& $mueve)
            $hijo = $null; foreach ($i in 1..60) { $hijo = Get-Process powershell | Where-Object { $_.MainWindowTitle -eq 'Pulso de Disco' } | Select-Object -First 1; if ($hijo) { break }; Start-Sleep -Milliseconds 500 }
            $orden = "$((Get-CimInstance Win32_Process -Filter "ProcessId=$($hijo.Id)").CommandLine)"
            Comprobar "Abre Pulso de Disco (simulación: $sim)" ((& $bien) -and $hijo -and ($orden -match 'SinVelocidad') -eq $sim) "$($UI.Situacion) $($UI.Log.Text)"
            if ($hijo) { [void]$hijo.Handle; Start-Sleep -Seconds 8; [void]$hijo.CloseMainWindow(); $sale = $hijo.WaitForExit(30000); Comprobar 'Y se cierra bien' ($sale -and $hijo.ExitCode -eq 0) "código $($hijo.ExitCode)" }
        }
    }
    Probar 'Ver el registro' {
        $cola = New-Object System.Collections.Queue; $cola.Enqueue($UI.Form); $boton = $null
        while ($cola.Count) { $c = $cola.Dequeue(); if ($c.Text -eq 'Ver el registro') { $boton = $c }; foreach ($h in $c.Controls) { $cola.Enqueue($h) } }
        $previos = @(Get-Process notepad -ErrorAction SilentlyContinue | ForEach-Object { $_.Id }); $boton.PerformClick(); Start-Sleep -Seconds 4
        $n = @(Get-Process notepad -ErrorAction SilentlyContinue | Where-Object { $previos -notcontains $_.Id }); Comprobar 'Ver el registro lo abre' ($n.Count -ge 1 -and -not $UI.UltimoError) $UI.UltimoError; $n | Stop-Process -Force
    }
    Comprobar 'La ventana no dio ningún error interno' (-not $UI.UltimoError) $UI.UltimoError
}

if ($Parte -eq 'menu') {
    Probar 'Menú de texto' {
        # Recorre todas las opciones en simulación, con el teclado escrito de antemano.
        $teclas = @(); foreach ($o in @(1..12) + 14) { $teclas += "$o", '' }; $teclas += '0', '', ''
        Set-Content -LiteralPath "$zona\teclas.txt" -Value $teclas -Encoding ASCII
        $m = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$programa\OptimizadorW11.ps1`"" -RedirectStandardInput "$zona\teclas.txt" -RedirectStandardOutput "$zona\menu.txt" -RedirectStandardError "$zona\menu_error.txt" -PassThru -WindowStyle Hidden
        [void]$m.Handle; $fin = $m.WaitForExit(240000); if (-not $fin) { $m.Kill() }
        $t = [IO.File]::ReadAllText("$zona\menu.txt", [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)); $e = "$(Get-Content -LiteralPath "$zona\menu_error.txt" -Raw)"
        Comprobar 'Menú de texto: las 13 opciones funcionan en simulación' ($fin -and $m.ExitCode -eq 0 -and $t -cnotmatch 'ERROR:|no termin' -and $t -match 'IMPACTO' -and ([regex]::Matches($t, 'SIMULACI')).Count -ge 13 -and $t -match 'miniaturas') "código $($m.ExitCode); $(@($t -split "`n" | Where-Object { $_ -cmatch 'ERROR:|no termin' }) -join ' / ') $e"
        Start-Process -FilePath 'cmd.exe' -ArgumentList "/c `"`"$programa\Menu_Texto.bat`"`"" -WindowStyle Hidden; $h = $null
        foreach ($i in 1..40) { $h = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*-NoExit*OptimizadorW11.ps1*' } | Select-Object -First 1; if ($h) { break }; Start-Sleep -Milliseconds 500 }
        Comprobar 'Menu_Texto.bat encuentra sus archivos y abre el menú' ([bool]$h) "$($h.CommandLine)"; if ($h) { Stop-Process -Id $h.ProcessId -Force }
    }
}

if ($Parte -eq 'reparar') {
    Probar 'Reparar Windows' {
        Empezar-Accion $todas['Reparar-Windows']; [void](& $mueve); $pregunta = $UI.PTipo; Contestar $true; $fin = & $mueve 1500
        Comprobar 'Reparar Windows: DISM y SFC terminan y se lee su mensaje' ($pregunta -eq 'sino' -and $fin -and -not $UI.Trabajo -and $UI.Log.Text -match 'DISM (terminó|falló)' -and $UI.Log.Text -match 'SFC terminó') "$($UI.Situacion) $($UI.Log.Text)"
    }
}
$UI.Form.Close(); $UI.Form.Dispose()      # como hace el programa: primero se cierra la ventana
Write-Host "FALLOS: $script:fallosReal"; [Environment]::Exit([int]($script:fallosReal -gt 0))
