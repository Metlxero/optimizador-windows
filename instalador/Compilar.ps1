# Crea Instalar_Optimizador.exe con el compilador que trae Windows (.NET Framework 4). No descarga nada.
param([string]$Version = '1.0.0', [string]$Salida = (Join-Path $PSScriptRoot '..\Instalar_Optimizador.exe'))
$ErrorActionPreference = 'Stop'
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Versión no válida: $Version" }
$csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { throw 'No se encuentra el compilador de .NET Framework.' }
$programa = (Resolve-Path (Join-Path $PSScriptRoot '..\programa')).Path
$incluir = @(Get-ChildItem -LiteralPath $programa -File | Where-Object { $_.Name -match '\.(ps1|ico|txt)$' -and $_.Name -notmatch '^(Pruebas|PruebasPulso|PruebasVentana)\.ps1$|^(pruebas|diagnostico)' -or $_.Name -eq 'Menu_Texto.bat' })
$leeme = Get-Item -LiteralPath (Join-Path $PSScriptRoot '..\LEEME.txt')
$v = Join-Path $env:TEMP "optimizador_version_$PID.cs"
$orden = @('/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', '/codepage:65001', '/warnaserror+', "/out:$Salida",
    "/win32icon:$(Join-Path $programa 'icono.ico')", "/win32manifest:$(Join-Path $PSScriptRoot 'instalador.manifest')",
    '/reference:System.dll', '/reference:System.Drawing.dll', '/reference:System.Windows.Forms.dll')
foreach ($f in $incluir + $leeme) { $orden += "/resource:$($f.FullName),programa/$($f.Name)" }
try {
    [IO.File]::WriteAllText($v, "[assembly: System.Reflection.AssemblyVersion(`"$Version.0`")]`r`n[assembly: System.Reflection.AssemblyFileVersion(`"$Version.0`")]`r`n")
    & $csc $orden (Join-Path $PSScriptRoot 'Nucleo.cs') (Join-Path $PSScriptRoot 'Instalador.cs') $v
    if ($LASTEXITCODE -ne 0) { throw "No se pudo compilar (código $LASTEXITCODE)." }
} finally { if (Test-Path -LiteralPath $v) { Remove-Item -LiteralPath $v } }
Get-Item -LiteralPath $Salida | Select-Object Name, Length, @{ n = 'Archivos'; e = { $incluir.Count + 1 } } | Format-List
