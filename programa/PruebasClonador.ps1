# Prueba el clonador en Windows de verdad con DISCOS VIRTUALES (dos archivos .vhdx propios).
# No borra ni cambia ningún disco físico. Necesita administrador y 4 GB libres. Lo que crea lo borra al final.
#Requires -Version 5.1
param([switch]$Automatico)
$ErrorActionPreference = 'Stop'
$resultados = New-Object 'System.Collections.Generic.List[string]'
$datos = Join-Path $env:LOCALAPPDATA 'OptimizadorW11'; New-Item -ItemType Directory -Path $datos -Force | Out-Null
$salida = Join-Path $datos 'pruebas_clonador.txt'
function Comprobar($Nombre, [bool]$Bien, $Detalle = '') {
    $m = 'OK'; $c = 'Green'; if (-not $Bien) { $m = 'FALLA'; $c = 'Red' }
    $l = "[$m] $Nombre"; if ($Detalle) { $l += "  ($Detalle)" }
    $resultados.Add($l); Write-Host $l -ForegroundColor $c
}
. (Join-Path $PSScriptRoot 'Clonador.ps1')

$yo = New-Object Security.Principal.WindowsPrincipal -ArgumentList ([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $yo.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { Write-Host 'Esta prueba necesita permiso de administrador.' -ForegroundColor Red; if ($Automatico) { exit 1 }; return }
$carpeta = Join-Path $env:LOCALAPPDATA ('OptimizadorW11\prueba_clon_' + [guid]::NewGuid().ToString('N'))
$libre = (New-Object IO.DriveInfo -ArgumentList $carpeta.Substring(0, 1)).AvailableFreeSpace
if ($libre -lt 4GB) { Write-Host 'Hacen falta 4 GB libres para esta prueba.' -ForegroundColor Red; if ($Automatico) { exit 1 }; return }
Write-Host "Se crean dos discos virtuales en $carpeta y se clona uno en otro. No se toca ningún disco físico.`nPueden aparecer unidades nuevas unos segundos: no las abras.`n"
New-Item -ItemType Directory -Path $carpeta -Force | Out-Null
$rutas = @{ Origen = (Join-Path $carpeta 'origen.vhdx'); Destino = (Join-Path $carpeta 'destino.vhdx') }

function Lanzar-Diskpart($Lineas) {
    $f = Join-Path $carpeta 'ordenes.txt'; [IO.File]::WriteAllLines($f, [string[]]$Lineas, [Text.Encoding]::Default)
    $r = Invoke-Orden 'diskpart.exe' @('/s', $f)
    if ($r.Codigo -ne 0) { throw "diskpart: $($r.Texto)" }
}
function Get-Virtual($Ruta) {
    # Solo devuelve un disco si es virtual y su archivo es exactamente el nuestro.
    for ($i = 0; $i -lt 20; $i++) {
        $d = @(Get-Disk | Where-Object { "$($_.BusType)" -eq 'File Backed Virtual' -and "$($_.Location)" -eq $Ruta })
        if ($d.Count -eq 1) { return $d[0] }
        Start-Sleep -Milliseconds 500
    }
    throw "No aparece el disco virtual $Ruta."
}
function Get-Huellas($Raiz) {
    $h = @{}
    # "System Volume Information" es de Windows y no deja entrar: se salta sin callar otros errores.
    $arriba = @(Get-ChildItem -LiteralPath "$Raiz\" -Force | Where-Object { $_.Name -ne 'System Volume Information' })
    $todos = @($arriba | Where-Object { -not $_.PSIsContainer }) + @($arriba | Where-Object { $_.PSIsContainer } | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Recurse -File -Force })
    foreach ($a in @($todos | Where-Object { $_.FullName -notmatch '\\config\\SYSTEM' })) { $h[$a.FullName.Substring($Raiz.Length)] = (Get-FileHash -LiteralPath $a.FullName).Hash }
    return $h
}

$montados = @()
try {
    Lanzar-Diskpart @("create vdisk file=`"$($rutas.Origen)`" maximum=2048 type=expandable", 'attach vdisk'); $montados += $rutas.Origen
    Lanzar-Diskpart @("create vdisk file=`"$($rutas.Destino)`" maximum=3072 type=expandable", 'attach vdisk'); $montados += $rutas.Destino
    $o = (Get-Virtual $rutas.Origen).Number
    Initialize-Disk -Number $o -PartitionStyle MBR
    $a = New-Partition -DiskNumber $o -Size 100MB -MbrType IFS -IsActive; Format-Volume -Partition $a -FileSystem NTFS -Confirm:$false | Out-Null
    $w = New-Partition -DiskNumber $o -Size 1400MB -MbrType IFS; Format-Volume -Partition $w -FileSystem NTFS -NewFileSystemLabel 'PRUEBA' -Confirm:$false | Out-Null
    $lo = Get-LetraLibre @(); Add-PartitionAccessPath -DiskNumber $o -PartitionNumber $w.PartitionNumber -AccessPath "${lo}:"
    $azar = New-Object Random; New-Item -ItemType Directory -Path "${lo}:\Windows\System32\config", "${lo}:\Mis fotos ñ" -Force | Out-Null
    foreach ($i in 1..40) { $b = New-Object byte[] $azar.Next(1, 3000000); $azar.NextBytes($b); [IO.File]::WriteAllBytes("${lo}:\Mis fotos ñ\foto $i.bin", $b) }
    Set-Content -LiteralPath "${lo}:\Mis fotos ñ\foto 1.bin" -Stream 'nota' -Value 'dato oculto'
    New-Item -ItemType HardLink -Path "${lo}:\enlace.bin" -Target "${lo}:\Mis fotos ñ\foto 2.bin" | Out-Null
    $r = Invoke-Orden 'reg.exe' @('save', 'HKLM\SYSTEM', "${lo}:\Windows\System32\config\SYSTEM")
    if ($r.Codigo -ne 0) { throw "reg save: $($r.Texto)" }
    $antes = Get-Huellas "${lo}:"
    $ficha = Get-FichaDisco $o; @($ficha.Particiones | Where-Object { $_.Letra -eq $lo })[0].EsWindows = $true
    Comprobar 'Origen virtual preparado' ($antes.Count -ge 41) "$($antes.Count) archivos"

    foreach ($estilo in 'MBR', 'GPT') {
        Write-Host "`n== Clonar en $estilo =="
        $d = Get-FichaDisco (Get-Virtual $rutas.Destino).Number
        $plan = Get-PlanClon $ficha $d $estilo $true
        $puente = [hashtable]::Synchronized(@{ Cola = (New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'); Motor = $null; Paso = ''; Parada = $false; Resultado = $null; Error = ''; Borrado = $false; Avisos = @() })
        Comprobar "${estilo}: el plan vale" $plan.Vale $plan.Motivo
        if (-not $plan.Vale -or $d.Bus -ne 'File Backed Virtual' -or $d.Ubicacion -ne $rutas.Destino) { continue }
        Invoke-Clonado $plan $puente $env:SystemRoot
        $x = ''; while ($puente.Cola.TryDequeue([ref]$x)) { Write-Host "    $x"; $resultados.Add("    $x") }
        Comprobar "${estilo}: clona y comprueba" ($puente.Resultado -eq 'hecho') "$($puente.Resultado) $($puente.Error)"
        if ($puente.Resultado -ne 'hecho') { continue }
        $win = @($plan.Partes | Where-Object { $_.Clase -eq 'Windows' })[0]; $q = Buscar-Particion $d.Numero $win.Inicio
        $ld = Get-LetraLibre @(); Add-PartitionAccessPath -DiskNumber $d.Numero -PartitionNumber $q.PartitionNumber -AccessPath "${ld}:"
        $luego = Get-Huellas "${ld}:"; $mal = @($antes.Keys | Where-Object { $luego[$_] -ne $antes[$_] })
        Comprobar "${estilo}: todos los archivos son idénticos" ($mal.Count -eq 0 -and $luego.Count -eq $antes.Count) "$($luego.Count) archivos, $($mal.Count) distintos"
        Comprobar "${estilo}: conserva datos ocultos y enlaces" ((Get-Content -LiteralPath "${ld}:\Mis fotos ñ\foto 1.bin" -Stream 'nota') -eq 'dato oculto' -and @((Get-Item -LiteralPath "${ld}:\enlace.bin").Target).Count -ge 1)
        Comprobar "${estilo}: la partición se amplió" ([int64]$q.Size -eq $win.Final) "$($q.Size) de $($win.Final)"
        Comprobar "${estilo}: tabla de particiones correcta" ("$((Get-Disk -Number $d.Numero).PartitionStyle)" -eq $estilo)
        Remove-PartitionAccessPath -DiskNumber $d.Numero -PartitionNumber $q.PartitionNumber -AccessPath "${ld}:"
    }
    Write-Host "`n== Reducir una unidad y crear otra =="
    if ((Get-Virtual $rutas.Origen).Number -eq $o) {
        $f1 = Get-FichaDisco $o; $w1 = @($f1.Particiones | Where-Object { $_.Letra -eq $lo })[0]; $fin = [int64][Math]::Floor($f1.Tamano / 1MB) * 1MB - 1MB
        $foto = { @((Get-FichaDisco $o).Particiones | ForEach-Object { "$($_.Inicio)/$($_.Tamano)" }) -join ',' }; $f0 = & $foto
        # Se pide dejarla 8 MB por debajo del mínimo que admite Windows: debe negarse por eso y no por otra cosa.
        $min = [int64](Get-PartitionSupportedSize -DiskNumber $o -PartitionNumber $w1.Numero).SizeMin
        $i0 = [int64][Math]::Floor(($w1.Inicio + $min) / 1MB) * 1MB - 8MB
        $t = ''; try { [void](Invoke-ReducirYCrear $f1 $w1.Inicio ($i0 - $w1.Inicio) $i0 ($fin - $i0) 'Datos') } catch { $t = $_.Exception.Message }
        Comprobar 'Reducir por debajo del mínimo de Windows: se niega y no cambia nada' ($t -match 'como mucho|casi sin espacio' -and $t -match 'No se hizo nada' -and (& $foto) -eq $f0) "mínimo $min; $t"
        $hueco = [int64]1100MB; $t = ''; $r = $null
        try { $r = Invoke-ReducirYCrear $f1 $w1.Inicio ($fin - $hueco - $w1.Inicio) ($fin - $hueco) $hueco 'Datos' } catch { $t = $_.Exception.Message }
        Comprobar 'Reduce la unidad y crea la partición del tamaño exacto' ($r -and $r.Tamano -eq $hueco -and $r.TamReducida -lt $w1.Tamano) "$t $($r.TamReducida) y $($r.Tamano)"
        $luego = Get-Huellas "${lo}:"; $mal = @($antes.Keys | Where-Object { $luego[$_] -ne $antes[$_] })
        Comprobar 'Los archivos de la unidad reducida siguen idénticos' ($mal.Count -eq 0 -and $luego.Count -eq $antes.Count) "$($luego.Count) archivos, $($mal.Count) distintos"
        Comprobar 'La unidad reducida no tiene errores' ("$(Repair-Volume -DriveLetter $lo -Scan)" -eq 'NoErrorsFound')
        if ($r) { Set-Content -LiteralPath "$($r.Letra):\prueba.txt" -Value 'x'; Comprobar 'La partición nueva se puede usar' (Test-Path -LiteralPath "$($r.Letra):\prueba.txt") }
    }
    $quedan = @(Get-CimInstance Win32_ShadowCopy | Where-Object { "$($_.VolumeName)" -eq "$((Get-Volume -DriveLetter $lo).Path)" })
    Comprobar 'No quedan instantáneas de la prueba' ($quedan.Count -eq 0) "$($quedan.Count)"
} catch { Comprobar 'La prueba termina sin errores' $false "línea $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.GetBaseException().Message)" }
finally {
    foreach ($r in $montados) { try { Lanzar-Diskpart @("select vdisk file=`"$r`"", 'detach vdisk') } catch { Comprobar "Desmontar $r" $false $_.Exception.Message } }
    foreach ($f in @($rutas.Values) + (Join-Path $carpeta 'ordenes.txt')) { try { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } } catch { Comprobar "Borrar $f" $false $_.Exception.Message } }
    try { Remove-Item -LiteralPath $carpeta } catch { Write-Host "Quedó la carpeta $carpeta" }
}
$malas = @($resultados | Where-Object { $_ -like '`[FALLA*' }).Count
$resultados.Add("FALLOS: $malas"); [IO.File]::WriteAllLines($salida, $resultados.ToArray(), (New-Object Text.UTF8Encoding -ArgumentList $true))
Write-Host "`nFALLOS: $malas. Guardado en $salida"
if ($malas) { Write-Host 'No uses Clonar todavía. Envía pruebas_clonador.txt.' -ForegroundColor Red } else { Write-Host 'Falta lo que esta prueba no puede ver: que un disco clonado arranque.' }
if ($Automatico) { exit ([int]($malas -gt 0)) }
Write-Host 'Ya puedes cerrar esta ventana.'
