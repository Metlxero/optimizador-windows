# Prueba el instalador de principio a fin en un Windows DE PRUEBAS (lo usa GitHub): instala, abre, actualiza y desinstala.
param([Parameter(Mandatory = $true)][string]$Exe, [string]$Capturas = (Join-Path $PSScriptRoot '..\programa\capturas_pulso'))
$ErrorActionPreference = 'Stop'; $script:mal = 0
function Comprobar($n, [bool]$b, $d = '') { if (-not $b) { $script:mal++ }; Write-Host ('[{0}] {1}  ({2})' -f $(if ($b) { 'OK' } else { 'FALLA' }), $n, $d) }
function Lanzar($Ruta, $Que) { $extra = @{}; if ($Que) { $extra.ArgumentList = $Que }; $p = Start-Process -FilePath $Ruta @extra -PassThru; if (-not $p.WaitForExit(240000)) { $p.Kill(); return -99 }; return $p.ExitCode }
$destino = Join-Path $env:ProgramFiles 'Optimizador para Windows'; $programa = Join-Path $destino 'programa'; $app = Join-Path $destino 'Optimizador.exe'
$accesos = @([Environment]::GetFolderPath('CommonPrograms'), [Environment]::GetFolderPath('CommonDesktopDirectory') | ForEach-Object { Join-Path $_ 'Optimizador para Windows.lnk' })
$clave = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\OptimizadorParaWindows'
$log = Join-Path $env:TEMP 'optimizador_instalador.log'
if (Test-Path -LiteralPath $destino) { throw 'Ya está instalado en este equipo: esta prueba es solo para un Windows limpio.' }

$c = Lanzar $Exe '/instalar /silencioso'
Comprobar 'Instala sin errores' ($c -eq 0) "código $c $(if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Raw })"
Comprobar 'Están el programa y sus archivos' ((Test-Path -LiteralPath $app) -and (Test-Path -LiteralPath (Join-Path $programa 'VentanaOptimizador.ps1')) -and (Test-Path -LiteralPath (Join-Path $programa 'LEEME.txt'))) "$(@(Get-ChildItem -LiteralPath $programa).Count) archivos"
$distintos = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot '..\programa') -Filter '*.ps1' | Where-Object { $i = Join-Path $programa $_.Name; (Test-Path -LiteralPath $i) -and (Get-FileHash -LiteralPath $i).Hash -ne (Get-FileHash -LiteralPath $_.FullName).Hash })
$noEstan = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot '..\programa') -Filter '*.ps1' | Where-Object { $_.Name -notin 'Pruebas.ps1', 'PruebasPulso.ps1', 'PruebasVentana.ps1' -and -not (Test-Path -LiteralPath (Join-Path $programa $_.Name)) } | ForEach-Object { $_.Name })
Comprobar 'No falta ningún archivo del programa' ($noEstan.Count -eq 0) ($noEstan -join ', ')
$informe = Join-Path $env:LOCALAPPDATA 'OptimizadorW11\diagnostico.txt'; if (Test-Path -LiteralPath $informe) { Remove-Item -LiteralPath $informe }
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $programa 'Diagnostico.ps1') | Out-Null
Comprobar 'El diagnóstico instalado funciona y guarda su informe' ((Test-Path -LiteralPath $informe) -and (Get-Content -LiteralPath $informe -Raw -Encoding UTF8) -match 'EN ORDEN DE IMPACTO') "código $LASTEXITCODE"
# Lo mismo que pulsar cada tarjeta, en simulación y con los archivos instalados.
$guion = Join-Path $env:TEMP 'optimizador_tarjetas.ps1'
[IO.File]::WriteAllText($guion, @'
param($Programa)
. (Join-Path $Programa 'VentanaOptimizador.ps1') -SoloVentana
New-VentanaOptimizador; $UI.Form.Show(); $UI.Reloj.Stop(); $mal = @()
foreach ($a in @($Acciones.Values | ForEach-Object { $_ })) {
    if ($a.Tarea -eq 'Abrir-PulsoDisco') { continue }
    Empezar-Accion $a; $r = [Diagnostics.Stopwatch]::StartNew()
    while ($UI.Trabajo -and -not $UI.Preguntando -and $r.Elapsed.TotalSeconds -lt 120) { [Windows.Forms.Application]::DoEvents(); Latido-Optimizador; Start-Sleep -Milliseconds 20 }
    if ($UI.Trabajo -or $UI.Preguntando -or $UI.Situacion -notmatch '^Terminado') { $mal += "$($a.Titulo): $($UI.Situacion)" }
}
$UI.Form.Close(); $UI.Form.Dispose()
[Console]::Out.WriteLine('Fin. ' + ($mal -join '; ')); [Environment]::Exit([int]($mal.Count -gt 0))
'@, (New-Object Text.UTF8Encoding -ArgumentList $true))
$sale = & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $guion $programa; $c = $LASTEXITCODE; Remove-Item -LiteralPath $guion
Comprobar 'Todas las tarjetas funcionan con el programa instalado' ($c -eq 0) "código $c $($sale | Select-Object -Last 1)"
Comprobar 'Los archivos instalados son idénticos a los originales' ($distintos.Count -eq 0) ($distintos -join ', ')
Comprobar 'Crea los dos accesos directos' (@($accesos | Where-Object { Test-Path -LiteralPath $_ }).Count -eq 2)
Comprobar 'Aparece en Aplicaciones instaladas' ((Test-Path -LiteralPath $clave) -and (Get-ItemProperty -LiteralPath $clave).UninstallString -like '*Optimizador.exe*')

$c = Lanzar $app ''
$ventana = $null
foreach ($i in 1..60) { $ventana = Get-Process powershell -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq 'Optimizador para Windows 10 y 11' } | Select-Object -First 1; if ($ventana) { break }; Start-Sleep -Milliseconds 500 }
Comprobar 'El acceso directo abre la ventana del optimizador' ($c -eq 0 -and $ventana) "código $c"
if ($ventana) {
    Start-Sleep -Seconds 4
    try {
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing; New-Item -ItemType Directory -Path $Capturas -Force | Out-Null
        $z = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $f = New-Object Drawing.Bitmap -ArgumentList $z.Width, $z.Height; $g = [Drawing.Graphics]::FromImage($f)
        $g.CopyFromScreen($z.Location, [Drawing.Point]::Empty, $z.Size); $f.Save((Join-Path $Capturas 'Instalado.png')); $g.Dispose(); $f.Dispose()
    } catch { Write-Host "Sin captura: $($_.Exception.Message)" }
    [void]$ventana.Handle; [void]$ventana.CloseMainWindow(); $sale = $ventana.WaitForExit(15000); Comprobar 'La ventana se cierra bien' ($sale -and $ventana.ExitCode -eq 0) "código $($ventana.ExitCode)"
}

Set-Content -LiteralPath (Join-Path $programa 'mio.txt') -Value 'x'
$c = Lanzar $Exe '/instalar /silencioso'
Comprobar 'Se puede instalar encima (actualizar)' ($c -eq 0 -and (Test-Path -LiteralPath (Join-Path $programa 'mio.txt'))) "código $c"
$c = Lanzar $app '/desinstalar /silencioso'; Start-Sleep -Seconds 8
Comprobar 'Desinstala y respeta un archivo ajeno' ($c -eq 0 -and -not (Test-Path -LiteralPath $app) -and -not (Test-Path -LiteralPath $clave) -and -not @($accesos | Where-Object { Test-Path -LiteralPath $_ }).Count -and ((Get-ChildItem -LiteralPath $destino -Recurse -File).Name -join ',') -eq 'mio.txt') "código $c; queda: $((Get-ChildItem -LiteralPath $destino -Recurse -File -ErrorAction SilentlyContinue).Name -join ', ')"
Remove-Item -LiteralPath (Join-Path $programa 'mio.txt')
[void](Lanzar $Exe '/instalar /silencioso'); $c = Lanzar $app '/desinstalar /silencioso'; Start-Sleep -Seconds 8
Comprobar 'Al desinstalar no queda la carpeta' ($c -eq 0 -and -not (Test-Path -LiteralPath $destino))
Write-Host "FALLOS: $script:mal"; exit ([int]($script:mal -gt 0))
