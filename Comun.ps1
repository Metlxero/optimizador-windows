# Funciones que comparten el diagnóstico y el optimizador. Solo leen.

# Antivirus, Defender y programas de controladores: nunca se ofrece desactivarlos ni cerrarlos.
$PatronProtegido = 'SecurityHealth|SecHealth|Defender|MsMpEng|avast|\bavg|kaspersky|\bavp\b|\beset\b|\begui\b|mcafee|norton|bitdefender|avira|malwarebytes|mbamtray|sophos|trend ?micro|RtkAud|RtkNGUI|RAVCpl|Realtek|SynTP|Synaptics|ETDCtrl|\bElan|Apoint|\bAlps\b|igfx|HotKeysCmds|Persistence|IAStor|NvBackend|nvtray|NVIDIA|\bAMD\b|DriverStore|\\drivers\\'

function Get-EstadoAprobado($Ruta, $Nombre) {
    if (Test-Path -LiteralPath $Ruta) {
        $v = (Get-Item -LiteralPath $Ruta).GetValue($Nombre)
        # Primer byte impar = desactivado (igual que el Administrador de tareas).
        if ($v -is [byte[]] -and $v.Length -gt 0 -and ($v[0] % 2) -eq 1) { return $false }
    }
    return $true
}

function New-ElementoInicio($Nombre, $Origen, $Raiz, $Sub, $NombreValor, $Comando) {
    $ruta = "${Raiz}:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\$Sub"
    [pscustomobject]@{
        Nombre = $Nombre; Origen = $Origen; Clase = 'Aprobado'
        Ruta = $ruta; NombreValor = $NombreValor; Comando = $Comando
        Activo = (Get-EstadoAprobado $ruta $NombreValor)
    }
}

function Get-ElementosInicio {
    $claves = @(
        @{ Ruta = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Raiz = 'HKCU'; Sub = 'Run' },
        @{ Ruta = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Raiz = 'HKLM'; Sub = 'Run' },
        @{ Ruta = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Raiz = 'HKLM'; Sub = 'Run32' }
    )
    foreach ($c in $claves) {
        if (-not (Test-Path -LiteralPath $c.Ruta)) { continue }
        $clave = Get-Item -LiteralPath $c.Ruta
        foreach ($n in $clave.GetValueNames()) {
            if (-not $n) { continue }
            New-ElementoInicio $n "registro $($c.Raiz)" $c.Raiz $c.Sub $n "$($clave.GetValue($n))"
        }
    }

    $carpetas = @(
        @{ Ruta = [Environment]::GetFolderPath('Startup'); Raiz = 'HKCU' },
        @{ Ruta = [Environment]::GetFolderPath('CommonStartup'); Raiz = 'HKLM' }
    )
    foreach ($c in $carpetas) {
        if (-not $c.Ruta -or -not (Test-Path -LiteralPath $c.Ruta)) { continue }
        foreach ($a in @(Get-ChildItem -LiteralPath $c.Ruta -File | Where-Object { $_.Name -ne 'desktop.ini' })) {
            New-ElementoInicio $a.BaseName 'carpeta Inicio' $c.Raiz 'StartupFolder' $a.Name $a.FullName
        }
    }

    $base = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
    if (-not (Test-Path -LiteralPath $base)) { return }
    foreach ($paquete in @(Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue)) {
        foreach ($tarea in @(Get-ChildItem -LiteralPath $paquete.PSPath -ErrorAction SilentlyContinue)) {
            $s = $tarea.GetValue('State')
            if ($null -eq $s) { continue }
            [pscustomobject]@{
                Nombre = ($paquete.PSChildName -replace '_.*$', ''); Origen = 'app de la Store'; Clase = 'Store'
                Ruta = "$base\$($paquete.PSChildName)\$($tarea.PSChildName)"; NombreValor = 'State'
                Comando = $paquete.PSChildName
                Activo = ($s -eq 2 -or $s -eq 4)
            }
        }
    }
}

function Test-Protegido($Elemento) {
    return "$($Elemento.Nombre) $($Elemento.Comando)" -match $PatronProtegido
}
