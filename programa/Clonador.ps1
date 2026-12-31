# Clonador de Pulso de Disco: copia el disco de Windows a otro disco y lo deja listo para arrancar (MBR o GPT).
# BORRA POR COMPLETO el disco de destino. El disco original solo se lee; se le crea una instantánea temporal
# que se quita al final. También crea particiones nuevas y, si hace falta sitio, reduce antes una unidad NTFS.
# No descarga ni instala nada: usa las herramientas de Windows.
#Requires -Version 5.1

$ErrorActionPreference = 'Stop'
$ClonMiB = [int64]1048576
$ClonTipos = @{
    Efi = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'; Msr = '{e3c9e316-0b5c-4db8-817d-f92df00215ae}'
    Datos = '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'; Recuperacion = '{de94bba4-06d1-4d40-a16a-bfd50179d6ac}'
}

$ClonCodigo = @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using Microsoft.Win32.SafeHandles;

namespace PulsoClon
{
    public interface IMedio : IDisposable
    {
        void Leer(long posicion, byte[] datos, int bytes);
        void Escribir(long posicion, byte[] datos, int bytes);
        void Vaciar();
    }

    internal static class Api
    {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        internal static extern SafeFileHandle CreateFileW(string nombre, uint acceso, uint compartir, IntPtr seguridad, uint modo, uint opciones, IntPtr plantilla);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool ReadFile(SafeFileHandle h, byte[] datos, int bytes, out int leidos, IntPtr solapado);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool WriteFile(SafeFileHandle h, byte[] datos, int bytes, out int escritos, IntPtr solapado);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool SetFilePointerEx(SafeFileHandle h, long distancia, IntPtr nueva, uint desde);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool FlushFileBuffers(SafeFileHandle h);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool DeviceIoControl(SafeFileHandle h, uint codigo, byte[] entrada, int tamEntrada, byte[] salida, int tamSalida, out int devueltos, IntPtr solapado);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool GetFirmwareType(out int tipo);
        [DllImport("kernel32.dll")]
        internal static extern uint SetThreadExecutionState(uint estado);
    }

    // Un disco o un volumen de Windows. Solo se abre para escribir si se pide.
    public class MedioWindows : IMedio
    {
        readonly SafeFileHandle h; readonly string ruta;
        public MedioWindows(string ruta, bool escribir)
        {
            this.ruta = ruta;
            h = Api.CreateFileW(ruta, escribir ? 0xC0000000u : 0x80000000u, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            if (h.IsInvalid) throw new IOException("No se pudo abrir " + ruta + ": " + Texto());
            // FSCTL_ALLOW_EXTENDED_DASD_IO: sin esto NTFS no deja leer el último sector del volumen, donde guarda la copia del
            // sector de arranque. En un disco entero no hace falta y falla sin más; si algo falta, Leer da el error.
            int n; Api.DeviceIoControl(h, 0x00090083, null, 0, null, 0, out n, IntPtr.Zero);
        }
        static string Texto() { return new Win32Exception(Marshal.GetLastWin32Error()).Message; }
        void Ir(long p) { if (!Api.SetFilePointerEx(h, p, IntPtr.Zero, 0)) throw new IOException("No se pudo ir a la posición " + p + " de " + ruta + ": " + Texto()); }
        public void Leer(long p, byte[] b, int n)
        {
            int r; Ir(p);
            if (!Api.ReadFile(h, b, n, out r, IntPtr.Zero)) throw new IOException("No se pudo leer en la posición " + p + " de " + ruta + ": " + Texto());
            if (r != n) throw new IOException("Lectura incompleta en la posición " + p + " de " + ruta);
        }
        public void Escribir(long p, byte[] b, int n)
        {
            int r; Ir(p);
            if (!Api.WriteFile(h, b, n, out r, IntPtr.Zero)) throw new IOException("No se pudo escribir en la posición " + p + " de " + ruta + ": " + Texto());
            if (r != n) throw new IOException("Escritura incompleta en la posición " + p + " de " + ruta);
        }
        public void Vaciar() { if (!Api.FlushFileBuffers(h)) throw new IOException("No se pudo terminar de guardar en " + ruta + ": " + Texto()); }
        public void Dispose() { h.Dispose(); }

        // Mapa de zonas ocupadas (un bit por cluster). Null si Windows no lo da: entonces se copia todo.
        public byte[] Mapa(long clusters)
        {
            byte[] salida = new byte[16 + clusters / 8 + 16]; int n;
            if (!Api.DeviceIoControl(h, 0x0009006F, new byte[8], 8, salida, salida.Length, out n, IntPtr.Zero)) return null;
            if (n < 16 || BitConverter.ToInt64(salida, 0) != 0 || BitConverter.ToInt64(salida, 8) < clusters || (n - 16) * 8L < clusters) return null;
            byte[] m = new byte[n - 16]; Buffer.BlockCopy(salida, 16, m, 0, m.Length); return m;
        }
        public bool Desmontar() { int n; return Api.DeviceIoControl(h, 0x00090020, null, 0, null, 0, out n, IntPtr.Zero); }
    }

    public static class Equipo
    {
        // 1 = BIOS, 2 = UEFI, 0 = no se sabe. Es el modo en que arrancó Windows ahora.
        public static int Arranque() { int t; return Api.GetFirmwareType(out t) ? t : 0; }
        public static void Despierto(bool si) { Api.SetThreadExecutionState(si ? 0x80000001u : 0x80000000u); }
    }

    // Copia por bloques de 1 MiB. El primer bloque se escribe el último: hasta entonces Windows no reconoce el volumen.
    public class Copiador
    {
        const int Bloque = 1048576;
        readonly IMedio o, d; readonly long po, pd, largo; readonly byte[] mapa; readonly int cluster;
        readonly Dictionary<long, byte[]> huellas = new Dictionary<long, byte[]>();
        volatile bool parar;
        public long Total, Hechos; public string Fase = "copiando"; public double MBs;

        public Copiador(IMedio origen, long posOrigen, IMedio destino, long posDestino, long largo, byte[] mapa, int cluster)
        {
            o = origen; po = posOrigen; d = destino; pd = posDestino; this.largo = largo; this.mapa = mapa; this.cluster = cluster;
            for (long p = 0; p < largo; p += Bloque) if (Usado(p)) Total += Tam(p);
        }
        int Tam(long p) { return (int)Math.Min((long)Bloque, largo - p); }
        bool Usado(long p)
        {
            if (mapa == null || p == 0) return true;
            long c = p / cluster, fin = (p + Tam(p) - 1) / cluster;
            for (; c <= fin; c++) { if (c / 8 >= mapa.Length) return true; if ((mapa[c / 8] & (1 << (int)(c % 8))) != 0) return true; }
            return p + Tam(p) >= largo;      // el final se copia siempre
        }
        public void Cancelar() { parar = true; }
        void Mirar() { if (parar) throw new OperationCanceledException("Parado por ti."); }

        public void Copiar()
        {
            Stopwatch r = Stopwatch.StartNew(); Fase = "copiando"; Hechos = 0; byte[] b = new byte[Bloque];
            using (SHA1 s = SHA1.Create())
            {
                for (long p = Bloque; p < largo; p += Bloque) if (Usado(p)) Uno(p, b, s, r);
                Uno(0, b, s, r);
            }
            d.Vaciar();
        }
        void Uno(long p, byte[] b, SHA1 s, Stopwatch r)
        {
            Mirar(); int n = Tam(p);
            o.Leer(po + p, b, n); huellas[p] = s.ComputeHash(b, 0, n); d.Escribir(pd + p, b, n); Sumar(n, r);
        }
        void Sumar(int n, Stopwatch r) { Hechos += n; double t = r.Elapsed.TotalSeconds; if (t > 0) MBs = Hechos / 1e6 / t; }

        // Vuelve a leer lo escrito y lo compara. Lanza un error si algo no coincide.
        public void Comprobar()
        {
            Stopwatch r = Stopwatch.StartNew(); Fase = "comprobando"; Hechos = 0; byte[] b = new byte[Bloque];
            using (SHA1 s = SHA1.Create())
                foreach (KeyValuePair<long, byte[]> k in huellas)
                {
                    Mirar(); int n = Tam(k.Key); d.Leer(pd + k.Key, b, n); byte[] h = s.ComputeHash(b, 0, n);
                    for (int i = 0; i < h.Length; i++) if (h[i] != k.Value[i]) throw new IOException("Lo escrito no coincide con el original en la posición " + (pd + k.Key) + " del disco nuevo.");
                    Sumar(n, r);
                }
        }
    }
}
'@

function Cargar-Clon { if (-not ('PulsoClon.Copiador' -as [type])) { Add-Type -TypeDefinition $ClonCodigo -Language CSharp } }

# ------------------------------------------------------------ Lógica (no toca discos)

function Subir-MiB([int64]$Bytes) { return [int64][Math]::Ceiling([decimal]$Bytes / $ClonMiB) * $ClonMiB }

function ConvertFrom-ArranqueNtfs([byte[]]$S) {
    # Datos del primer sector de un volumen NTFS. Nada si no lo es.
    if ($S.Length -lt 512 -or [Text.Encoding]::ASCII.GetString($S, 3, 8) -ne 'NTFS    ') { return }
    $sector = [int][BitConverter]::ToUInt16($S, 11); $por = [int]$S[13]
    if ($por -gt 128) { $por = [int][Math]::Pow(2, 256 - $por) }
    $sectores = [BitConverter]::ToInt64($S, 40)
    if ($sector -lt 512 -or $por -lt 1 -or $sectores -lt 1) { return }
    [pscustomobject]@{ Sector = $sector; Cluster = $sector * $por; Sectores = $sectores; Largo = [int64]$sectores * $sector; Clusters = [int64][Math]::Floor([decimal]$sectores / $por) }
}

function Get-IdMontaje($Estilo, [uint32]$Firma, [int64]$Inicio, $Guid) {
    # Cómo recuerda Windows qué partición tiene cada letra (HKLM\SYSTEM\MountedDevices).
    if ($Estilo -eq 'MBR') { return [byte[]]([BitConverter]::GetBytes($Firma) + [BitConverter]::GetBytes($Inicio)) }
    return [byte[]]([Text.Encoding]::ASCII.GetBytes('DMIO:ID:') + ([guid]"$Guid").ToByteArray())
}

function Get-ClaseParticion($P) {
    # Windows, Datos, Cruda (sin letra o de recuperación), Arranque (se crea nueva) o No (no se sabe copiar).
    if ($P.EsWindows) { return 'Windows' }
    if ($P.GptType -eq $ClonTipos.Msr -or $P.GptType -eq $ClonTipos.Efi -or $P.Extendida) { return 'Arranque' }
    if ($P.GptType -eq $ClonTipos.Recuperacion -or $P.MbrType -eq 39) { return 'Cruda' }
    if ($P.EsSistema -or $P.Activa) { return 'Arranque' }
    if ($P.Sistema -eq 'NTFS') { return 'Datos' }
    if (-not $P.Letra) { return 'Cruda' }
    return 'No'
}

function Test-DestinoClon($Origen, $D) {
    # Motivo por el que ese disco no puede ser el destino, o nada si puede.
    if ($null -eq $D -or $null -eq $D.Numero) { return 'No se encuentra el disco de destino.' }
    if ($D.Numero -eq $Origen.Numero -or $D.EsWindows -or $D.EsArranque) { return 'Ese disco es el que está usando Windows. No se puede borrar.' }
    if ($Origen.Id -and $D.Id -eq $Origen.Id -and $D.Serie -eq $Origen.Serie) { return 'El destino parece ser el mismo disco que el original.' }
    if ($D.Bus -eq 'Spaces' -or $D.Bus -eq 'iSCSI') { return "No se admite un disco de tipo $($D.Bus)." }
    if ($D.Tamano -le 0) { return 'No se pudo saber el tamaño del disco de destino.' }
    if ($D.Paginacion) { return 'Windows usa ese disco para el archivo de paginación. No se puede borrar.' }
    if ($D.TienePrograma) { return 'Este programa o sus datos están en ese disco. No se puede borrar.' }
    if ($D.Sector -ne $Origen.Sector) { return "El original usa sectores de $($Origen.Sector) bytes y el destino de $($D.Sector). No son compatibles para clonar." }
}

function Test-MismoDisco($A, $B) {
    return ($null -ne $B -and $A.Numero -eq $B.Numero -and $A.Tamano -eq $B.Tamano -and $A.Modelo -eq $B.Modelo -and $A.Serie -eq $B.Serie -and $A.Id -eq $B.Id)
}

function Get-PlanClon($Origen, $Destino, $Estilo, [bool]$Ampliar) {
    # Reparto exacto del disco nuevo. No escribe nada.
    $r = [pscustomobject]@{ Vale = $false; Motivo = ''; Estilo = $Estilo; Partes = @(); NoCopia = @(); Necesita = [int64]0; Sobra = [int64]0; Origen = $Origen; Destino = $Destino }
    $m = Test-DestinoClon $Origen $Destino
    if ($m) { $r.Motivo = $m; return $r }
    $copiar = @(); $otras = @()
    foreach ($p in @($Origen.Particiones | Sort-Object { [int64]$_.Inicio })) {
        $c = Get-ClaseParticion $p
        if ($c -eq 'No') { $r.NoCopia += $p } elseif ($c -eq 'Windows') { $copiar += @{ P = $p; Clase = $c } } elseif ($c -ne 'Arranque') { $otras += @{ P = $p; Clase = $c } }
    }
    if ($copiar.Count -ne 1) { $r.Motivo = 'No se encontró la partición de Windows en el disco original.'; return $r }
    $cifradas = @(@($copiar) + @($otras) | Where-Object { $_.P.Cifrada })
    if ($cifradas.Count) { $r.Motivo = 'El disco original está cifrado con BitLocker. Desactívalo en Windows antes de clonar.'; return $r }
    if ($copiar[0].P.Sistema -ne 'NTFS') { $r.Motivo = 'La partición de Windows no es NTFS.'; return $r }
    $partes = @(@{ Clase = 'Arranque'; Tamano = 300 * $ClonMiB; Fuente = $null })
    if ($Estilo -eq 'GPT') { $partes += @{ Clase = 'Msr'; Tamano = 16 * $ClonMiB; Fuente = $null } }
    foreach ($x in @($copiar) + @($otras)) { $partes += @{ Clase = $x.Clase; Tamano = (Subir-MiB $x.P.Tamano); Fuente = $x.P } }
    if ($Estilo -eq 'MBR' -and $partes.Count -gt 4) { $r.Motivo = "MBR admite 4 particiones y harían falta $($partes.Count). Elige GPT, si tu equipo arranca en modo UEFI."; return $r }
    $fin = [int64][Math]::Floor([decimal]($Destino.Tamano - $ClonMiB) / $ClonMiB) * $ClonMiB
    if ($Estilo -eq 'MBR' -and $fin -gt 2199023255552) { $fin = [int64]2199023255552 }
    [int64]$suma = $ClonMiB; foreach ($x in $partes) { $suma += $x.Tamano }
    $r.Necesita = $suma + $ClonMiB
    if ($suma -gt $fin) {
        $r.Motivo = 'El disco nuevo es pequeño: faltan {0:N0} MB. Usa uno mayor, o reduce antes una partición del original con el Administrador de discos de Windows.' -f [Math]::Ceiling(($suma - $fin) / 1MB)
        return $r
    }
    $r.Sobra = $fin - $suma; [int64]$pos = $ClonMiB
    $r.Partes = @(foreach ($x in $partes) {
        $final = $x.Tamano
        if ($x.Clase -eq 'Windows' -and $Ampliar) { $final += $r.Sobra }
        [pscustomobject]@{ Clase = $x.Clase; Inicio = $pos; Tamano = [int64]$x.Tamano; Final = [int64]$final; Fuente = $x.Fuente }
        $pos += $final
    })
    $r.Vale = $true
    return $r
}

function Get-TextoPlan($Plan) {
    foreach ($x in $Plan.Partes) {
        $n = switch ($x.Clase) { 'Arranque' { 'Arranque (nueva)' } 'Msr' { 'Reservada (nueva)' } 'Windows' { "Windows ($($x.Fuente.Letra):)" } 'Datos' { if ($x.Fuente.Letra) { "Datos ($($x.Fuente.Letra):)" } else { 'Datos sin letra' } } default { 'Recuperación u otra sin letra' } }
        '{0}: {1:N2} GB' -f $n, ($x.Final / 1GB)
    }
    foreach ($q in $Plan.NoCopia) { "NO SE COPIA la unidad $($q.Letra): ($($q.Sistema)). Copia sus archivos a mano." }
}

function Get-FormatoRecomendado($Arranque) { if ($Arranque -eq 2) { 'GPT' } else { 'MBR' } }

function Get-AvisoFormato($Estilo, $Arranque) {
    if ($Estilo -eq 'GPT' -and $Arranque -ne 2) { return 'ATENCIÓN: este equipo ha arrancado en modo BIOS y Windows no arranca desde GPT en ese modo. Elige GPT solo si tu placa permite cambiar a UEFI o si el disco es para un equipo con UEFI.' }
    if ($Estilo -eq 'MBR' -and $Arranque -eq 2) { return 'ATENCIÓN: este equipo ha arrancado en modo UEFI. Con MBR puede que no arranque sin activar el modo antiguo (Legacy o CSM). Aquí conviene GPT.' }
}

function Get-FraseClon($Destino) { "BORRAR DISCO $($Destino.Numero)" }

# ------------------------------------------------------------- Lectura de los discos

function Get-FichaDisco($Numero) {
    $k = Get-Disk -Number $Numero
    $pagina = @(Get-CimInstance Win32_PageFileUsage | ForEach-Object { "$($_.Name)".Substring(0, 1) })
    $propias = @(@($PSScriptRoot, $env:LOCALAPPDATA, $env:SystemRoot) | Where-Object { $_ -match '^[A-Za-z]:' } | ForEach-Object { $_.Substring(0, 1) })
    $partes = @()
    if ("$($k.PartitionStyle)" -ne 'RAW') {
        # Un disco sin particiones es normal; cualquier otro fallo al leerlas detiene todo.
        $lista = @(); try { $lista = @(Get-Partition -DiskNumber $Numero -ErrorAction Stop) } catch { if ("$($_.CategoryInfo.Category)" -ne 'ObjectNotFound') { throw } }
        $partes = @(foreach ($q in $lista) {
            $letra = $null; if ("$($q.DriveLetter)" -match '^[A-Za-z]$') { $letra = "$($q.DriveLetter)" }
            $v = $null; try { $v = Get-Volume -Partition $q } catch { }     # sin volumen: se trata como desconocida
            [pscustomobject]@{
                Numero = $q.PartitionNumber; Letra = $letra; Inicio = [int64]$q.Offset; Tamano = [int64]$q.Size; Guid = "$($q.Guid)"
                GptType = "$($q.GptType)".ToLower(); MbrType = [int]$q.MbrType; Extendida = ("$($q.MbrType)" -in '5', '15'); Activa = [bool]$q.IsActive
                EsWindows = [bool]$q.IsBoot; EsSistema = [bool]$q.IsSystem; Sistema = "$($v.FileSystem)"; Etiqueta = "$($v.FileSystemLabel)"
                Usado = [int64]($v.Size - $v.SizeRemaining); Volumen = "$($v.Path)"; Cifrada = $false; Tipo = "$($q.Type)"
            }
        })
    }
    $letras = @($partes | Where-Object { $_.Letra } | ForEach-Object { $_.Letra })
    [pscustomobject]@{
        Numero = [int]$k.Number; Modelo = "$($k.FriendlyName)".Trim(); Serie = "$($k.SerialNumber)".Trim(); Id = "$($k.UniqueId)"; Tamano = [int64]$k.Size
        Bus = "$($k.BusType)"; Ubicacion = "$($k.Location)"; Estilo = "$($k.PartitionStyle)"; Sector = [int]$k.LogicalSectorSize; EsWindows = [bool]$k.IsBoot; EsArranque = [bool]$k.IsSystem
        Paginacion = [bool]@($pagina | Where-Object { $letras -contains $_ }).Count; TienePrograma = [bool]@($propias | Where-Object { $letras -contains $_ }).Count
        Particiones = $partes; Letras = $letras
    }
}

function Get-OrigenClon {
    # El disco desde el que ha arrancado este Windows.
    $k = @(Get-Disk | Where-Object { $_.IsBoot })
    if ($k.Count -ne 1) { throw "No se pudo saber en qué disco está Windows (encontrados: $($k.Count))." }
    $o = Get-FichaDisco $k[0].Number
    $disco = New-MedioDisco $o.Numero $false
    try {
        foreach ($p in $o.Particiones) {
            if ($p.Extendida) { continue }
            $s = New-Object byte[] 4096; $disco.Leer($p.Inicio, $s, 4096)
            $p.Cifrada = [Text.Encoding]::ASCII.GetString($s, 3, 8) -eq '-FVE-FS-'
        }
    } finally { $disco.Dispose() }
    return $o
}

function New-MedioDisco($Numero, [bool]$Escribir) { Cargar-Clon; return (New-Object PulsoClon.MedioWindows -ArgumentList "\\.\PhysicalDrive$Numero", $Escribir) }
function New-MedioVolumen($Ruta) { Cargar-Clon; return (New-Object PulsoClon.MedioWindows -ArgumentList $Ruta.TrimEnd('\'), $false) }

# ------------------------------------------------------------------------ Clonado

function Invoke-Orden($Programa, $Parametros) {
    # Ejecuta una herramienta de Windows y devuelve su código y su texto.
    $ErrorActionPreference = 'Continue'
    $ruta = Join-Path $env:SystemRoot "System32\$Programa"
    if (-not (Test-Path -LiteralPath $ruta)) { return @{ Codigo = -1; Texto = "no existe $ruta" } }
    $t = & $ruta @Parametros 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ }
    return @{ Codigo = $LASTEXITCODE; Texto = (@($t | Select-Object -Last 6) -join ' ') }
}

function New-Instantanea($Volumen) {
    # Copia congelada del volumen, para poder leer Windows mientras está en uso.
    $r = Invoke-CimMethod -ClassName Win32_ShadowCopy -MethodName Create -Arguments @{ Volume = $Volumen; Context = 'ClientAccessible' }
    if ($r.ReturnValue -ne 0) {
        $porque = @{ 1 = 'acceso denegado'; 3 = 'volumen no encontrado'; 4 = 'volumen no compatible'; 6 = 'falta espacio libre en el disco original'; 8 = 'hay demasiadas instantáneas'; 9 = 'hay otra en marcha'; 11 = 'el servicio no está registrado'; 12 = 'falló el servicio' }[[int]$r.ReturnValue]
        throw "Windows no pudo crear la instantánea de ${Volumen} (código $($r.ReturnValue)$(if ($porque) { ": $porque" }))."
    }
    $s = Get-CimInstance Win32_ShadowCopy -Filter "ID='$($r.ShadowID)'"
    if (-not $s) { throw "No aparece la instantánea de $Volumen." }
    return @{ Id = "$($r.ShadowID)"; Ruta = "$($s.DeviceObject)" }
}
function Quitar-Instantanea($Id) { Get-CimInstance Win32_ShadowCopy -Filter "ID='$Id'" | Remove-CimInstance }
function Get-MapaUsado($Medio, [int64]$Clusters) { return , $Medio.Mapa($Clusters) }

function Get-LetraLibre($Evitar) {
    $usadas = @([IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0, 1) }) + @($Evitar)
    foreach ($c in 'ZYXWVUTSRQPONMLKJIHG'.ToCharArray()) { if ($usadas -notcontains "$c") { return "$c" } }
    throw 'No quedan letras de unidad libres.'
}

function Buscar-Particion($Numero, [int64]$Inicio) {
    $p = @(Get-Partition -DiskNumber $Numero | Where-Object { [int64]$_.Offset -eq $Inicio })
    if ($p.Count -ne 1) { throw "No aparece la partición creada en la posición $Inicio del disco nuevo." }
    return $p[0]
}

function Nueva-Particion($Numero, $Parte, $Estilo) {
    $a = @{ DiskNumber = $Numero; Offset = [uint64]$Parte.Inicio; Size = [uint64]$Parte.Tamano }
    if ($Estilo -eq 'GPT') { $a.GptType = $(if ($Parte.Clase -eq 'Msr') { $ClonTipos.Msr } else { $ClonTipos.Datos }) }   # el tipo final se pone al acabar
    elseif ($Parte.Clase -eq 'Arranque') { $a.MbrType = 'FAT32'; $a.IsActive = $true }
    else { $a.MbrType = 'IFS' }
    $p = New-Partition @a
    if ([int64]$p.Offset -ne $Parte.Inicio -or [int64]$p.Size -lt $Parte.Tamano) { throw "Windows creó una partición distinta de la pedida (posición $($p.Offset), tamaño $($p.Size))." }
}

function Esperar-Ntfs($Numero, [int64]$Inicio) {
    # Pide a Windows que vuelva a mirar el volumen ya copiado y espera a que lo reconozca.
    for ($i = 0; $i -lt 30; $i++) {
        $p = Buscar-Particion $Numero $Inicio; $v = $null
        try { $v = Get-Volume -Partition $p } catch { }
        if ("$($v.FileSystem)" -eq 'NTFS') { return $p }
        if ($i % 10 -eq 0) { Remontar-Volumen "$($v.Path)"; Update-HostStorageCache }
        Start-Sleep -Milliseconds 500
    }
    throw 'Windows no reconoce la partición copiada.'
}
function Remontar-Volumen($Ruta) {
    if (-not $Ruta) { return }
    try { $m = New-Object PulsoClon.MedioWindows -ArgumentList $Ruta.TrimEnd('\'), $false; try { [void]$m.Desmontar() } finally { $m.Dispose() } } catch { }   # si no se puede, la espera lo dirá
}

function Escribir-Letras($Unidad, $Mapa) {
    # Cambia, solo en el registro del disco nuevo, qué partición es C: y las demás.
    $r = Invoke-Orden 'reg.exe' @('load', 'HKLM\PULSO_CLON', "${Unidad}:\Windows\System32\config\SYSTEM")
    if ($r.Codigo -ne 0) { throw "No se pudo abrir el registro del disco nuevo: $($r.Texto)" }
    try {
        $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('PULSO_CLON\MountedDevices', $true)
        if (-not $k) { throw 'El registro del disco nuevo no tiene la lista de unidades.' }
        try {
            foreach ($n in @($k.GetValueNames())) { if ($n -like '\DosDevices\*') { $k.DeleteValue($n) } }
            foreach ($l in $Mapa.Keys) { $k.SetValue("\DosDevices\${l}:", [byte[]]$Mapa[$l], [Microsoft.Win32.RegistryValueKind]::Binary) }
        } finally { $k.Close() }
    } finally {
        $k = $null
        for ($i = 0; $i -lt 10; $i++) {
            [GC]::Collect(); [GC]::WaitForPendingFinalizers()
            $r = Invoke-Orden 'reg.exe' @('unload', 'HKLM\PULSO_CLON')
            if ($r.Codigo -eq 0) { break }
            Start-Sleep -Milliseconds 500
        }
    }
    if ($r.Codigo -ne 0) { throw "No se pudo cerrar el registro del disco nuevo: $($r.Texto)" }
}

function Test-CodigoMbr([byte[]]$S) {
    # El sector 0 tiene programa de arranque, firma y una sola partición activa.
    if ($S.Length -lt 512 -or $S[510] -ne 0x55 -or $S[511] -ne 0xAA) { return $false }
    $codigo = 0; for ($i = 0; $i -lt 100; $i++) { if ($S[$i] -ne 0) { $codigo++ } }
    $activas = @(446, 462, 478, 494 | Where-Object { $S[$_] -eq 0x80 }).Count
    return ($codigo -gt 20 -and $activas -eq 1)
}

function Invoke-Clonado($Plan, $Puente, $CarpetaWindows) {
    # Puente: tabla compartida con la ventana (Cola, Motor, Paso, Parada, Resultado, Error, Borrado, Avisos).
    $decir = { param($t) $Puente.Paso = $t; $Puente.Cola.Enqueue($t) }
    $mirar = { if ($Puente.Parada) { throw (New-Object OperationCanceledException -ArgumentList 'Parado por ti.') } }
    $avisar = { param($t) $Puente.Avisos += , $t; $Puente.Cola.Enqueue("AVISO: $t") }
    $n = $Plan.Destino.Numero; $fotos = @{}; $destino = $null; $crudo = $null; $abiertos = @(); $letraW = $null; $letraS = $null
    try {
        if (-not $Plan.Vale) { throw "El plan no es válido: $($Plan.Motivo)" }
        Cargar-Clon; Mantener-Despierto $true

        # 1. Todo lo que puede fallar sin tocar el destino, primero.
        & $decir 'Creando una instantánea de Windows…'
        foreach ($x in @($Plan.Partes | Where-Object { $_.Clase -eq 'Windows' -or $_.Clase -eq 'Datos' })) {
            $vol = $x.Fuente.Volumen; if ($x.Fuente.Letra) { $vol = "$($x.Fuente.Letra):\" }
            $fotos["$($x.Inicio)"] = New-Instantanea $vol
        }
        $tareas = @(foreach ($x in @($Plan.Partes | Where-Object { $_.Fuente })) {
            if ($x.Clase -eq 'Cruda') {
                if (-not $crudo) { $crudo = New-MedioDisco $Plan.Origen.Numero $false; $abiertos += $crudo }
                @{ Parte = $x; Medio = $crudo; Desde = $x.Fuente.Inicio; Largo = $x.Fuente.Tamano; Mapa = $null; Cluster = 4096; Ntfs = $null }
            } else {
                $m = New-MedioVolumen $fotos["$($x.Inicio)"].Ruta; $abiertos += $m
                $s = New-Object byte[] 4096; $m.Leer(0, $s, 4096); $f = ConvertFrom-ArranqueNtfs $s
                if (-not $f) { throw "La unidad $($x.Fuente.Letra): no se lee como NTFS en la instantánea." }
                if ($f.Largo + $f.Sector -gt $x.Tamano) { throw "La unidad $($x.Fuente.Letra): ocupa más que su partición. No se clona." }
                @{ Parte = $x; Medio = $m; Desde = [int64]0; Largo = $f.Largo; Mapa = (Get-MapaUsado $m $f.Clusters); Cluster = $f.Cluster; Ntfs = $f }
            }
        })
        & $mirar
        $ahora = Get-FichaDisco $n
        if (-not (Test-MismoDisco $Plan.Destino $ahora)) { throw 'El disco de destino ya no es el que elegiste. No se ha borrado nada.' }
        $m = Test-DestinoClon $Plan.Origen $ahora
        if ($m) { throw "$m No se ha borrado nada." }

        # 2. A partir de aquí se borra el destino.
        & $decir "Borrando el disco $n ($($Plan.Destino.Modelo))…"
        $Puente.Borrado = $true
        $k = Get-Disk -Number $n
        if ($k.IsOffline) { Set-Disk -Number $n -IsOffline $false }
        if ($k.IsReadOnly) { Set-Disk -Number $n -IsReadOnly $false }
        if ("$($k.PartitionStyle)" -ne 'RAW') { Clear-Disk -Number $n -RemoveData -RemoveOEM -Confirm:$false }
        $destino = New-MedioDisco $n $true
        $cero = New-Object byte[] $ClonMiB       # para que no reaparezca un volumen antiguo en el mismo sitio
        foreach ($x in $Plan.Partes) { $destino.Escribir($x.Inicio, $cero, $ClonMiB) }
        $destino.Vaciar()
        Initialize-Disk -Number $n -PartitionStyle $Plan.Estilo
        foreach ($p in @(Get-Partition -DiskNumber $n -ErrorAction SilentlyContinue)) { Remove-Partition -DiskNumber $n -PartitionNumber $p.PartitionNumber -Confirm:$false }
        foreach ($x in $Plan.Partes) { Nueva-Particion $n $x $Plan.Estilo }

        # 3. Copia y comprobación, bloque a bloque.
        foreach ($t in $tareas) {
            & $mirar
            $nombre = 'la partición sin letra'; if ($t.Parte.Fuente.Letra) { $nombre = "la unidad $($t.Parte.Fuente.Letra):" }
            $c = New-Object PulsoClon.Copiador -ArgumentList $t.Medio, $t.Desde, $destino, $t.Parte.Inicio, $t.Largo, $t.Mapa, $t.Cluster
            $Puente.Motor = $c
            if ($Puente.Parada) { $c.Cancelar() }
            & $decir ('Copiando {0} ({1:N1} GB)…' -f $nombre, ($c.Total / 1GB))
            if ($t.Ntfs) {      # NTFS guarda una copia de su primer sector justo detrás
                $s = New-Object byte[] $t.Ntfs.Sector; $t.Medio.Leer(0, $s, $s.Length); $destino.Escribir($t.Parte.Inicio + $t.Largo, $s, $s.Length)
            }
            $c.Copiar()
            & $decir "Comprobando $nombre…"
            $c.Comprobar()
        }
        $Puente.Motor = $null
        $destino.Dispose(); $destino = $null

        # 4. Arranque.
        & $mirar
        & $decir 'Preparando el arranque…'
        $arr = $Plan.Partes[0]; $win = @($Plan.Partes | Where-Object { $_.Clase -eq 'Windows' })[0]
        $ps = Buscar-Particion $n $arr.Inicio
        Format-Volume -Partition $ps -FileSystem FAT32 -NewFileSystemLabel 'ARRANQUE' -Confirm:$false -Force | Out-Null
        $letraS = Get-LetraLibre @(); Add-PartitionAccessPath -DiskNumber $n -PartitionNumber $ps.PartitionNumber -AccessPath "${letraS}:"
        $pw = Esperar-Ntfs $n $win.Inicio
        foreach ($x in @($Plan.Partes | Where-Object { $_.Clase -eq 'Datos' })) { [void](Esperar-Ntfs $n $x.Inicio) }
        if ("$($pw.DriveLetter)" -match '^[A-Za-z]$') { $letraW = "$($pw.DriveLetter)" }
        else { $letraW = Get-LetraLibre @($letraS); Add-PartitionAccessPath -DiskNumber $n -PartitionNumber $pw.PartitionNumber -AccessPath "${letraW}:" }

        & $decir 'Revisando los archivos del disco nuevo…'
        $r = Invoke-Orden 'chkdsk.exe' @("${letraW}:")
        if ($r.Codigo -eq 2) { & $avisar 'chkdsk recomienda una limpieza menor en el disco nuevo.' }
        elseif ($r.Codigo -ne 0) { throw "La revisión del disco nuevo encontró errores (chkdsk, código $($r.Codigo)): $($r.Texto)" }
        if ($win.Final -gt $win.Tamano) {
            try { Resize-Partition -DiskNumber $n -PartitionNumber $pw.PartitionNumber -Size ([uint64]$win.Final) }
            catch { & $avisar "No se pudo ampliar C:, pero la copia sirve. Queda espacio sin asignar. $($_.Exception.Message)" }
        }

        $k = Get-Disk -Number $n; $mapa = @{}
        foreach ($x in @($Plan.Partes | Where-Object { $_.Fuente -and $_.Fuente.Letra })) {
            $q = Buscar-Particion $n $x.Inicio
            $firma = [uint32]0; if ($Plan.Estilo -eq 'MBR') { $firma = [uint32]$k.Signature }
            $mapa[$x.Fuente.Letra] = Get-IdMontaje $Plan.Estilo $firma $x.Inicio $q.Guid
        }
        Escribir-Letras $letraW $mapa

        $de = "${letraW}:\Windows"; if ($CarpetaWindows) { $de = $CarpetaWindows }     # solo la prueba con discos virtuales usa otra carpeta
        $modo = 'UEFI'; if ($Plan.Estilo -eq 'MBR') { $modo = 'ALL' }
        $r = Invoke-Orden 'bcdboot.exe' @($de, '/s', "${letraS}:", '/f', $modo)
        if ($r.Codigo -ne 0) { throw "No se pudo crear el arranque (bcdboot, código $($r.Codigo)): $($r.Texto)" }
        if ($Plan.Estilo -eq 'MBR') {
            $r = Invoke-Orden 'bootsect.exe' @('/nt60', "${letraS}:", '/mbr')
            if ($r.Codigo -ne 0) { & $avisar "bootsect no se pudo usar ($($r.Texto)); se comprueba el arranque de otra forma." }
        }
        $hacen = @('EFI\Microsoft\Boot\BCD', 'EFI\Boot\boot*.efi')
        if ($Plan.Estilo -eq 'MBR') { $hacen = @('bootmgr', 'Boot\BCD') }
        foreach ($f in $hacen) { if (-not (Test-ArchivoArranque $letraS $f)) { throw "Falta un archivo de arranque en el disco nuevo: $f" } }
        if ($Plan.Estilo -eq 'MBR') {
            $lee = New-MedioDisco $n $false; $s = New-Object byte[] 4096
            try { $lee.Leer(0, $s, 4096) } finally { $lee.Dispose() }
            if (-not (Test-CodigoMbr $s)) { throw 'El disco nuevo no tiene el programa de arranque MBR o la partición activa.' }
        }

        # 5. Tipos definitivos y letras temporales fuera.
        foreach ($x in @($Plan.Partes | Where-Object { $_.Clase -eq 'Cruda' })) {
            try {
                $q = Buscar-Particion $n $x.Inicio
                $rec = $x.Fuente.GptType -eq $ClonTipos.Recuperacion -or $x.Fuente.MbrType -eq 39
                if ($rec -and $Plan.Estilo -eq 'GPT') { Set-Partition -DiskNumber $n -PartitionNumber $q.PartitionNumber -GptType $ClonTipos.Recuperacion }
                elseif ($rec) { Set-Partition -DiskNumber $n -PartitionNumber $q.PartitionNumber -MbrType 39 }
            } catch { & $avisar "La partición de recuperación se copió, pero no quedó marcada como tal. $($_.Exception.Message)" }
        }
        Quitar-Letra $n $win.Inicio $letraW; $letraW = $null
        Quitar-Letra $n $arr.Inicio $letraS; $letraS = $null
        if ($Plan.Estilo -eq 'GPT') {
            Set-Partition -DiskNumber $n -PartitionNumber (Buscar-Particion $n $arr.Inicio).PartitionNumber -GptType $ClonTipos.Efi
            if ("$((Buscar-Particion $n $arr.Inicio).GptType)" -ne $ClonTipos.Efi) { throw 'La partición de arranque no quedó marcada como EFI: el disco no arrancaría.' }
        }
        $Puente.Resultado = 'hecho'
        & $decir 'Clonado terminado y comprobado.'
    } catch {
        $e = $_.Exception.GetBaseException()
        $Puente.Resultado = 'error'; $Puente.Error = "$($e.Message)"
        if ($e -is [OperationCanceledException]) { $Puente.Resultado = 'parado' }
    } finally {
        $Puente.Motor = $null
        foreach ($m in @($abiertos) + @($destino)) { if ($m) { try { $m.Dispose() } catch { } } }
        foreach ($par in @(@($letraW, 'Windows'), @($letraS, 'Arranque'))) {
            if ($par[0]) { try { Quitar-Letra $n (@($Plan.Partes | Where-Object { $_.Clase -eq $par[1] })[0].Inicio) $par[0] } catch { & $avisar "Quedó la letra $($par[0]): en el disco nuevo." } }
        }
        foreach ($f in $fotos.Values) { try { Quitar-Instantanea $f.Id } catch { & $avisar "No se pudo quitar la instantánea temporal $($f.Id): $($_.Exception.Message)" } }
        try { Mantener-Despierto $false } catch { }
    }
}

function Mantener-Despierto([bool]$Si) { [PulsoClon.Equipo]::Despierto($Si) }
function Test-ArchivoArranque($Letra, $Ruta) { return [bool]@(Get-ChildItem -Path "${Letra}:\$Ruta" -Force -ErrorAction SilentlyContinue).Count }
function Quitar-Letra($Numero, [int64]$Inicio, $Letra) { Remove-PartitionAccessPath -DiskNumber $Numero -PartitionNumber (Buscar-Particion $Numero $Inicio).PartitionNumber -AccessPath "${Letra}:" }
function Get-Arranque { try { Cargar-Clon; return [PulsoClon.Equipo]::Arranque() } catch { return 0 } }

# ----------------------------------------------------------------- Crear particiones

function New-ParticionLibre($Ficha, [int64]$Inicio, [int64]$Tamano, $Etiqueta) {
    # Crea y formatea UNA partición NTFS en un hueco sin asignar. Las que ya existen no se tocan.
    $ahora = Get-FichaDisco $Ficha.Numero
    if (-not (Test-MismoDisco $Ficha $ahora)) { throw 'El disco ha cambiado desde que se leyó. Pulsa Actualizar. No se hizo nada.' }
    if ($ahora.Estilo -ne 'GPT' -and $ahora.Estilo -ne 'MBR') { throw 'El disco no tiene tabla de particiones. No se hizo nada.' }
    if ($Tamano -lt 8 * $ClonMiB -or $Inicio % $ClonMiB -ne 0 -or $Tamano % $ClonMiB -ne 0 -or $Inicio -lt $ClonMiB -or $Inicio + $Tamano -gt $ahora.Tamano - $ClonMiB) { throw 'Tamaño o posición no válidos. No se hizo nada.' }
    foreach ($p in $ahora.Particiones) { if ($Inicio -lt $p.Inicio + $p.Tamano -and $p.Inicio -lt $Inicio + $Tamano) { throw "Ese sitio ya lo ocupa la partición $($p.Numero). No se hizo nada." } }
    $antes = @($ahora.Particiones | ForEach-Object { "$($_.Inicio)/$($_.Tamano)" })
    $p = New-Partition -DiskNumber $Ficha.Numero -Offset ([uint64]$Inicio) -Size ([uint64]$Tamano)
    if ([int64]$p.Offset -ne $Inicio) { throw "Windows creó la partición en otro sitio ($($p.Offset)). No se ha formateado: míralo en el Administrador de discos." }
    try { Format-Volume -Partition $p -FileSystem NTFS -NewFileSystemLabel $Etiqueta -Confirm:$false | Out-Null }
    catch { throw "La partición se creó, pero no se pudo formatear: $($_.Exception.Message)" }
    $letra = Get-LetraLibre @()
    Add-PartitionAccessPath -DiskNumber $Ficha.Numero -PartitionNumber $p.PartitionNumber -AccessPath "${letra}:"
    $luego = Get-FichaDisco $Ficha.Numero
    $quedan = @($luego.Particiones | ForEach-Object { "$($_.Inicio)/$($_.Tamano)" })
    if (@($antes | Where-Object { $quedan -notcontains $_ }).Count) { throw 'Se creó la partición, pero la lista de las anteriores ha cambiado. Míralo en el Administrador de discos.' }
    $hecha = @($luego.Particiones | Where-Object { $_.Inicio -eq $Inicio })
    if ($hecha.Count -ne 1 -or $hecha[0].Sistema -ne 'NTFS') { throw 'No se pudo confirmar la partición nueva.' }
    return [pscustomobject]@{ Letra = $letra; Tamano = $hecha[0].Tamano }
}

function Test-Enchufado {
    # Falso solo si Windows dice que el equipo está gastando batería.
    try { return -not @(Get-CimInstance Win32_Battery | Where-Object { $_.BatteryStatus -eq 1 }).Count } catch { return $true }
}

function Invoke-ReducirYCrear($Ficha, [int64]$InicioParte, [int64]$TamNuevo, [int64]$Inicio, [int64]$Bytes, $Etiqueta) {
    # Reduce UNA unidad NTFS y crea la partición nueva en el sitio que deja. Todo se comprueba antes de cambiar nada.
    $n = $Ficha.Numero; $ahora = Get-FichaDisco $n
    if (-not (Test-MismoDisco $Ficha $ahora)) { throw 'El disco ha cambiado desde que se leyó. Pulsa Actualizar. No se hizo nada.' }
    if ($ahora.Estilo -ne 'GPT' -and $ahora.Estilo -ne 'MBR') { throw 'El disco no tiene tabla de particiones. No se hizo nada.' }
    $era = @($Ficha.Particiones | Where-Object { $_.Inicio -eq $InicioParte }); $p = @($ahora.Particiones | Where-Object { $_.Inicio -eq $InicioParte })
    if ($era.Count -ne 1 -or $p.Count -ne 1 -or $era[0].Tamano -ne $p[0].Tamano) { throw 'Las particiones han cambiado desde que se leyeron. Pulsa Actualizar. No se hizo nada.' }
    $p = $p[0]
    if (-not $p.Letra -or $p.Sistema -ne 'NTFS' -or $p.Extendida -or $p.Tipo -eq 'Logical') { throw 'Solo se puede reducir una unidad NTFS con letra. No se hizo nada.' }
    if ($TamNuevo -le 0 -or $TamNuevo -ge $p.Tamano -or $InicioParte + $TamNuevo -gt $Inicio -or $TamNuevo % 4096 -ne 0 -or $Bytes -lt 8 * $ClonMiB -or $Inicio % $ClonMiB -ne 0 -or $Bytes % $ClonMiB -ne 0 -or $Inicio + $Bytes -gt $ahora.Tamano - $ClonMiB) { throw 'Tamaño o posición no válidos. No se hizo nada.' }
    foreach ($q in $ahora.Particiones) { if ($q.Inicio -ne $InicioParte -and $Inicio -lt $q.Inicio + $q.Tamano -and $q.Inicio -lt $Inicio + $Bytes) { throw "Ese sitio ya lo ocupa la partición $($q.Numero). No se hizo nada." } }
    if ($ahora.Estilo -eq 'MBR' -and @($ahora.Particiones | Where-Object { $_.Tipo -ne 'Logical' }).Count -ge 4) { throw 'La tabla MBR de este disco ya tiene 4 particiones. No se hizo nada.' }
    if ($TamNuevo - $p.Usado -lt $TamNuevo / 10) { throw "$($p.Letra): se quedaría casi sin espacio libre. Pide una partición más pequeña. No se hizo nada." }
    $lee = New-MedioDisco $n $false; $s = New-Object byte[] 4096
    try { $lee.Leer($InicioParte, $s, 4096) } finally { $lee.Dispose() }
    if ([Text.Encoding]::ASCII.GetString($s, 3, 8) -eq '-FVE-FS-') { throw "$($p.Letra): está cifrada con BitLocker. No se hizo nada." }
    if (-not (Test-Enchufado)) { throw 'El equipo está usando la batería. Conecta el cargador y vuelve a intentarlo. No se hizo nada.' }

    Mantener-Despierto $true
    try {
        # Repair-Volume -Scan solo busca errores; no repara.
        $sano = "$(Repair-Volume -DriveLetter $p.Letra -Scan)"
        if ($sano -ne 'NoErrorsFound') { throw "Windows encontró errores en $($p.Letra): ($sano). Repáralos antes con chkdsk. No se hizo nada." }
        $min = [int64](Get-PartitionSupportedSize -DiskNumber $n -PartitionNumber $p.Numero).SizeMin
        if ($TamNuevo -lt $min) {
            $max = [int64][Math]::Floor([decimal]($Inicio + $Bytes - $InicioParte - $min) / $ClonMiB) - 1
            throw ("Windows no puede reducir tanto $($p.Letra):, porque hay archivos que no puede mover. La partición nueva puede tener como mucho unos {0:N0} MB. No se hizo nada." -f [Math]::Max([int64]0, $max))
        }
        $otras = @($ahora.Particiones | Where-Object { $_.Inicio -ne $InicioParte } | ForEach-Object { "$($_.Inicio)/$($_.Tamano)" }) -join ','
        $fallo = ''
        try { Resize-Partition -DiskNumber $n -PartitionNumber $p.Numero -Size ([uint64]$TamNuevo) } catch { $fallo = $_.Exception.Message }
        $medio = Get-FichaDisco $n; $m = @($medio.Particiones | Where-Object { $_.Inicio -eq $InicioParte })
        if ($m.Count -ne 1 -or $m[0].Sistema -ne 'NTFS' -or (@($medio.Particiones | Where-Object { $_.Inicio -ne $InicioParte } | ForEach-Object { "$($_.Inicio)/$($_.Tamano)" }) -join ',') -ne $otras) { throw "Las particiones no han quedado como se esperaba. No sigas y míralo en el Administrador de discos. $fallo" }
        if ($fallo) {
            if ($m[0].Tamano -eq $p.Tamano) { throw "Windows no pudo reducir $($p.Letra): y la dejó como estaba. $fallo" }
            throw ("Windows falló al reducir $($p.Letra):, que ahora mide {0:N0} MB. No se creó la partición nueva. $fallo" -f ($m[0].Tamano / $ClonMiB))
        }
        if ($InicioParte + $m[0].Tamano -gt $Inicio) { throw "Windows redujo $($p.Letra): menos de lo pedido. No se creó la partición nueva." }

        try { $r = New-ParticionLibre $medio $Inicio $Bytes $Etiqueta }
        catch {
            $porque = $_.Exception.Message; $hay = Get-FichaDisco $n
            if (@($hay.Particiones | Where-Object { $_.Inicio -ge $Inicio -and $_.Inicio -lt $Inicio + $Bytes }).Count) { throw "$($p.Letra): se redujo bien, pero la partición nueva no se terminó. $porque" }
            try { Resize-Partition -DiskNumber $n -PartitionNumber $m[0].Numero -Size ([uint64]$p.Tamano) }
            catch { throw "$($p.Letra): se redujo, pero no se creó la partición nueva ni se pudo devolver el espacio, que queda sin asignar. $porque" }
            throw "No se pudo crear la partición nueva. $($p.Letra): ha vuelto a su tamaño de antes. $porque"
        }
        return [pscustomobject]@{ Letra = $r.Letra; Tamano = $r.Tamano; Reducida = $p.Letra; TamReducida = $m[0].Tamano }
    } finally { Mantener-Despierto $false }
}
