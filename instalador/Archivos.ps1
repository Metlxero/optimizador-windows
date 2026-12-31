# Qué archivos lleva el instalador. Se nombran los que NO van; uno nuevo entra solo.
function Get-ArchivosPrograma($Carpeta) {
    $fuera = 'Pruebas.ps1', 'PruebasPulso.ps1', 'PruebasVentana.ps1'
    $van = @(Get-ChildItem -LiteralPath $Carpeta -File | Where-Object { ($_.Extension -in '.ps1', '.ico' -and $fuera -notcontains $_.Name) -or $_.Name -eq 'Menu_Texto.bat' })
    # Ningún archivo incluido puede necesitar otro que se haya quedado fuera.
    foreach ($f in $van) {
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($f.FullName), "['\\0](\w+\.(?:ps1|ico))\b")) {
            $n = $m.Groups[1].Value; if ($f.Extension -eq '.bat') { $n = $n -replace '^dp0', '' }
            if (@($van | ForEach-Object { $_.Name }) -notcontains $n) { throw "El instalador quedaría incompleto: $($f.Name) necesita $n." }
        }
    }
    return $van
}
