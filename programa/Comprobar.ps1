# Revisión rápida que hace el instalador. No cambia nada: mira que este equipo pueda ejecutar el programa.
# Escribe solo los problemas. Código de salida: 0 bien, 1 mal.
$ErrorActionPreference = 'Stop'
$mal = @()
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }     # sin consola, da igual
try {
    if ($PSVersionTable.PSVersion -lt [version]'5.1') { $mal += "Hace falta PowerShell 5.1 y hay $($PSVersionTable.PSVersion)." }
    if ("$($ExecutionContext.SessionState.LanguageMode)" -ne 'FullLanguage') { $mal += 'Una directiva de este equipo limita PowerShell y el programa no puede funcionar.' }
    else {
        foreach ($f in @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1')) {
            $t = $null; $e = $null
            [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$t, [ref]$e)
            foreach ($m in [regex]::Matches([IO.File]::ReadAllText($f.FullName), "'(\w+\.(?:ps1|ico))'")) {
                if ($f.Name -notlike 'Pruebas*' -and -not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $m.Groups[1].Value))) { $mal += "Falta $($m.Groups[1].Value), que necesita $($f.Name)." }
            }
            if ($e.Count) { $mal += "$($f.Name), línea $($e[0].Extent.StartLineNumber): $($e[0].Message)" }
        }
        if (-not $mal.Count) {
            . (Join-Path $PSScriptRoot 'VentanaOptimizador.ps1') -SoloVentana
            Cargar-Nativo; Cargar-Clon; Cargar-Ventanas
        }
    }
} catch { $mal += "$($_.Exception.GetBaseException().Message) (línea $($_.InvocationInfo.ScriptLineNumber))" }
if ($mal.Count) { [Console]::Out.WriteLine($mal -join "`n"); exit 1 }
exit 0
