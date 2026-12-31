# Pulso de Disco: salud y velocidad de los discos, para Windows 10 y Windows 11.
# La salud se consulta en SOLO LECTURA: el disco nunca se abre con permiso de escritura.
# La prueba de velocidad escribe solo en un archivo temporal propio, que se borra al terminar.
# No instala ni descarga nada.
#Requires -Version 5.1
param([switch]$SoloFunciones, [switch]$SinVelocidad)

$ErrorActionPreference = 'Stop'
$PulsoRuta      = $PSCommandPath
$PulsoCarpeta   = Join-Path $env:LOCALAPPDATA 'OptimizadorW11'
$PulsoHistorial = Join-Path $PulsoCarpeta 'pulso_historial.jsonl'
$PulsoAjustes   = Join-Path $PulsoCarpeta 'pulso_ajustes.json'
$PulsoRegistro  = Join-Path $PulsoCarpeta 'registro.log'
$PulsoPatron    = '^PulsoDisco_prueba_[0-9a-f]{32}\.tmp$'
$PulsoTitulo    = 'Pulso de Disco'
$ND = 'no disponible'

# --------------------------------------------------- Código nativo (C# de .NET)

$PulsoCodigo = @'
using System;
using System.ComponentModel;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace PulsoDisco
{
    internal static class Api
    {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        internal static extern SafeFileHandle CreateFileW(string nombre, uint acceso, uint compartir, IntPtr seguridad, uint modo, uint opciones, IntPtr plantilla);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool DeviceIoControl(SafeFileHandle h, uint codigo, byte[] entrada, int tamEntrada, byte[] salida, int tamSalida, out int devueltos, IntPtr solapado);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool ReadFile(SafeFileHandle h, IntPtr datos, uint bytes, IntPtr leidos, IntPtr solapado);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool WriteFile(SafeFileHandle h, IntPtr datos, uint bytes, IntPtr escritos, IntPtr solapado);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool SetFilePointerEx(SafeFileHandle h, long distancia, IntPtr nueva, uint desde);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool SetEndOfFile(SafeFileHandle h);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool CancelIoEx(SafeFileHandle h, IntPtr solapado);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern IntPtr CreateIoCompletionPort(SafeFileHandle h, IntPtr puerto, IntPtr clave, uint hilos);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool GetQueuedCompletionStatus(IntPtr puerto, out uint bytes, out IntPtr clave, out IntPtr solapado, uint ms);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern IntPtr VirtualAlloc(IntPtr dir, UIntPtr tam, uint tipo, uint proteccion);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool VirtualFree(IntPtr dir, UIntPtr tam, uint tipo);
    }

    public static class Consulta
    {
        // Pide al controlador de Windows la página de salud NVMe (02h). El disco se abre con
        // acceso 0 (ni lectura ni escritura de datos): solo se pueden hacer consultas.
        public static byte[] SaludNvme(int numero)
        {
            using (SafeFileHandle h = Api.CreateFileW(@"\\.\PhysicalDrive" + numero, 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero))
            {
                if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
                int ultimo = 0;
                foreach (int propiedad in new int[] { 50, 49 })      // dispositivo, adaptador
                {
                    byte[] b = new byte[8 + 40 + 512];
                    Poner(b, 0, propiedad);
                    Poner(b, 8, 3);                                  // ProtocolTypeNvme
                    Poner(b, 12, 2);                                 // NVMeDataTypeLogPage
                    Poner(b, 16, 2);                                 // página 02h: salud
                    Poner(b, 24, 40);                                // ProtocolDataOffset
                    Poner(b, 28, 512);                               // ProtocolDataLength
                    byte[] s = new byte[b.Length];
                    int n;
                    if (!Api.DeviceIoControl(h, 0x002D1400, b, b.Length, s, s.Length, out n, IntPtr.Zero))
                    {
                        ultimo = Marshal.GetLastWin32Error();
                        continue;
                    }
                    int inicio = 8 + BitConverter.ToInt32(s, 24);
                    if (BitConverter.ToInt32(s, 28) < 512 || inicio < 48 || inicio + 512 > n) continue;
                    byte[] datos = new byte[512];
                    Array.Copy(s, inicio, datos, 0, 512);
                    return datos;
                }
                if (ultimo != 0) throw new Win32Exception(ultimo);
                throw new InvalidDataException("La respuesta NVMe llegó incompleta.");
            }
        }

        private static void Poner(byte[] b, int donde, int valor)
        {
            Array.Copy(BitConverter.GetBytes(valor), 0, b, donde, 4);
        }
    }

    public class Prueba
    {
        public string Nombre;
        public int Bloque;
        public int Cola;
        public bool Aleatoria;
        public Prueba(string nombre, int bloque, int cola, bool aleatoria)
        {
            Nombre = nombre; Bloque = bloque; Cola = cola; Aleatoria = aleatoria;
        }
    }

    public class Resultado
    {
        public string Nombre;
        public string Modo;          // L, E o M
        public int Pasadas;
        public double MBs;           // media de las pasadas (1 MB = 1 000 000 bytes)
        public double MejorMBs;
        public double IOPS;
        public double LatenciaUs;
    }

    public class Motor
    {
        const uint PENDIENTE = 997;
        const int ARENA = 16 * 1024 * 1024;
        readonly string ruta; readonly long tamano; readonly int pasadas; readonly double segundos;
        readonly bool ceros; readonly bool mixta; readonly Prueba[] pruebas;
        readonly List<Resultado> resultados = new List<Resultado>();
        readonly Random azar = new Random();
        SafeFileHandle archivo; IntPtr puerto, bufLeer, bufEscribir, solapados;
        long[] inicios; int pendientes; bool creado;
        volatile bool cancelar; volatile string estado = "preparado"; volatile string paso = ""; volatile int progreso;
        volatile string error = ""; volatile bool borrado;
        Thread hilo; long escritos;

        public Motor(string ruta, long tamano, int pasadas, double segundos, bool ceros, bool mixta, Prueba[] pruebas)
        {
            string nombre = Path.GetFileName(ruta);
            if (!Regex.IsMatch(nombre, @"^PulsoDisco_prueba_[0-9a-f]{32}\.tmp$") || !Regex.IsMatch(ruta, @"^[A-Za-z]:\\"))
                throw new ArgumentException("El archivo de prueba no es uno de los propios de Pulso de Disco.");
            if (tamano < 16L * 1024 * 1024 || tamano > 4L * 1024 * 1024 * 1024 || tamano % (1024 * 1024) != 0)
                throw new ArgumentException("El tamaño de la prueba no es válido.");
            if (pasadas < 1 || pasadas > 9 || segundos <= 0 || pruebas == null || pruebas.Length == 0)
                throw new ArgumentException("Los ajustes de la prueba no son válidos.");
            foreach (Prueba p in pruebas)
                if (p.Cola < 1 || p.Cola > 32 || p.Bloque < 4096 || p.Bloque % 4096 != 0 || (long)p.Bloque * p.Cola > ARENA)
                    throw new ArgumentException("Prueba no válida: " + p.Nombre);
            this.ruta = ruta; this.tamano = tamano; this.pasadas = pasadas; this.segundos = segundos;
            this.ceros = ceros; this.mixta = mixta; this.pruebas = pruebas;
        }

        public string Ruta { get { return ruta; } }
        public string Estado { get { return estado; } }
        public string Paso { get { return paso; } }
        public string Error { get { return error; } }
        public int Progreso { get { return progreso; } }
        public bool ArchivoBorrado { get { return borrado; } }
        public long BytesEscritos { get { return Interlocked.Read(ref escritos); } }
        public Resultado[] Resultados { get { lock (resultados) { return resultados.ToArray(); } } }
        public void Cancelar() { cancelar = true; }
        public bool Esperar(int ms) { return hilo == null || hilo.Join(ms); }

        public void Iniciar()
        {
            if (hilo != null) throw new InvalidOperationException("La prueba ya se inició.");
            estado = "en curso";
            hilo = new Thread(Correr);
            hilo.IsBackground = true;
            hilo.Start();
        }

        void Correr()
        {
            string final;
            try { Preparar(); Medir(); final = "terminado"; }
            catch (OperationCanceledException) { final = "cancelado"; }
            catch (Exception e) { error = e.Message; final = "error"; }
            try { Limpiar(); }
            catch (Exception e) { error = (error + " Al limpiar: " + e.Message).Trim(); final = "error"; }
            estado = final;          // lo último: quien lo lea ya encuentra todo cerrado
        }

        static Win32Exception Fallo(int codigo, string que)
        {
            return new Win32Exception(codigo, que + ": " + new Win32Exception(codigo).Message);
        }

        void Preparar()
        {
            paso = "Creando el archivo temporal";
            // CREATE_NEW: si ya existiera algo con ese nombre, falla en vez de sobrescribir.
            // DELETE_ON_CLOSE: Windows lo borra aunque el programa se cierre de golpe.
            archivo = Api.CreateFileW(ruta, 0xC0000000, 0, IntPtr.Zero, 1, 0x80000000 | 0x40000000 | 0x20000000 | 0x04000000 | 0x80, IntPtr.Zero);
            if (archivo.IsInvalid) throw Fallo(Marshal.GetLastWin32Error(), "No se pudo crear el archivo temporal");
            creado = true;
            puerto = Api.CreateIoCompletionPort(archivo, IntPtr.Zero, IntPtr.Zero, 1);
            if (puerto == IntPtr.Zero) throw Fallo(Marshal.GetLastWin32Error(), "No se pudo preparar la prueba");
            if (!Api.SetFilePointerEx(archivo, tamano, IntPtr.Zero, 0) || !Api.SetEndOfFile(archivo))
                throw Fallo(Marshal.GetLastWin32Error(), "No se pudo reservar el espacio");

            bufLeer = Reservar(ARENA); bufEscribir = Reservar(ARENA); solapados = Reservar(4096);
            inicios = new long[64];
            if (!ceros)
            {
                byte[] datos = new byte[ARENA];
                using (RandomNumberGenerator g = RandomNumberGenerator.Create()) g.GetBytes(datos);
                Marshal.Copy(datos, 0, bufEscribir, ARENA);
            }
            const int mega = 1024 * 1024;
            Pasada(new Prueba("", mega, 1, false), 'E', double.MaxValue, true);
        }

        static IntPtr Reservar(int bytes)
        {
            IntPtr p = Api.VirtualAlloc(IntPtr.Zero, (UIntPtr)(uint)bytes, 0x3000, 4);
            if (p == IntPtr.Zero) throw Fallo(Marshal.GetLastWin32Error(), "No hay memoria para la prueba");
            return p;
        }

        void Medir()
        {
            string modos = mixta ? "LEM" : "LE";
            int total = pruebas.Length * modos.Length * pasadas, hecho = 0;
            foreach (Prueba p in pruebas)
                foreach (char modo in modos)
                {
                    Resultado r = new Resultado();
                    r.Nombre = p.Nombre; r.Modo = modo.ToString(); r.Pasadas = pasadas;
                    for (int i = 1; i <= pasadas; i++)
                    {
                        paso = p.Nombre + " · " + (modo == 'L' ? "lectura" : modo == 'E' ? "escritura" : "mixta") + " · pasada " + i + " de " + pasadas;
                        double[] m = Pasada(p, modo, segundos, false);
                        r.MBs += m[0] / pasadas; r.IOPS += m[1] / pasadas; r.LatenciaUs += m[2] / pasadas;
                        if (m[0] > r.MejorMBs) r.MejorMBs = m[0];
                        hecho++;
                        progreso = 10 + 90 * hecho / total;
                    }
                    lock (resultados) resultados.Add(r);
                }
        }

        bool Emitir(Prueba p, int hueco, long numero, bool leer)
        {
            long bloques = tamano / p.Bloque;
            long bloque = p.Aleatoria ? (long)(azar.NextDouble() * bloques) : numero % bloques;
            long posicion = bloque * p.Bloque;
            IntPtr ov = IntPtr.Add(solapados, hueco * 64);
            Marshal.WriteIntPtr(ov, 0, IntPtr.Zero);
            Marshal.WriteIntPtr(ov, IntPtr.Size, IntPtr.Zero);
            Marshal.WriteInt32(ov, 2 * IntPtr.Size, unchecked((int)(posicion & 0xFFFFFFFF)));
            Marshal.WriteInt32(ov, 2 * IntPtr.Size + 4, (int)(posicion >> 32));
            Marshal.WriteIntPtr(ov, 2 * IntPtr.Size + 8, IntPtr.Zero);
            inicios[hueco] = Stopwatch.GetTimestamp();
            bool bien;
            if (leer) bien = Api.ReadFile(archivo, IntPtr.Add(bufLeer, hueco * p.Bloque), (uint)p.Bloque, IntPtr.Zero, ov);
            else bien = Api.WriteFile(archivo, IntPtr.Add(bufEscribir, (int)((numero * p.Bloque) % ARENA)), (uint)p.Bloque, IntPtr.Zero, ov);
            int codigo = bien ? 0 : Marshal.GetLastWin32Error();
            if (!bien && codigo != PENDIENTE) { falloEmision = codigo; return false; }
            pendientes++;
            if (!leer) Interlocked.Add(ref escritos, p.Bloque);
            return true;
        }
        int falloEmision;

        // Devuelve MB/s, IOPS y latencia media en microsegundos.
        double[] Pasada(Prueba p, char modo, double maximo, bool llenar)
        {
            // Las pasadas que escriben nunca mueven más que el tamaño del archivo.
            long limite = modo == 'L' ? long.MaxValue : tamano / p.Bloque;
            long emitidas = 0, hechas = 0, latencia = 0; int fallo = 0;
            falloEmision = 0;
            long t0 = Stopwatch.GetTimestamp(), ultimo = t0;
            for (int i = 0; i < p.Cola && emitidas < limite; i++)
            {
                if (!Emitir(p, i, emitidas, modo == 'L' || (modo == 'M' && azar.NextDouble() < 0.7))) break;
                emitidas++;
            }
            while (pendientes > 0)
            {
                uint bytes; IntPtr clave, ov;
                bool bien = Api.GetQueuedCompletionStatus(puerto, out bytes, out clave, out ov, 60000);
                int codigo = bien ? 0 : Marshal.GetLastWin32Error();
                if (ov == IntPtr.Zero) throw Fallo(codigo, "El disco no respondió en 60 segundos");
                long ahora = Stopwatch.GetTimestamp();
                int hueco = (int)((ov.ToInt64() - solapados.ToInt64()) / 64);
                pendientes--;
                if (!bien) { if (fallo == 0) fallo = codigo; }
                else if (bytes != p.Bloque) { if (fallo == 0) fallo = 38; }
                else { hechas++; latencia += ahora - inicios[hueco]; ultimo = ahora; }
                if (llenar) progreso = (int)(10 * hechas * p.Bloque / tamano);
                bool sigue = !cancelar && fallo == 0 && falloEmision == 0 && emitidas < limite
                    && (ahora - t0) / (double)Stopwatch.Frequency < maximo;
                if (sigue && Emitir(p, hueco, emitidas, modo == 'L' || (modo == 'M' && azar.NextDouble() < 0.7))) emitidas++;
            }
            if (fallo == 0) fallo = falloEmision;
            if (fallo != 0) throw Fallo(fallo, "El disco devolvió un error durante la prueba");
            if (cancelar) throw new OperationCanceledException();
            double s = (ultimo - t0) / (double)Stopwatch.Frequency;
            if (hechas == 0 || s <= 0) throw new InvalidDataException("La prueba no obtuvo ninguna medida.");
            return new double[] { hechas * (double)p.Bloque / 1e6 / s, hechas / s, latencia * 1e6 / Stopwatch.Frequency / hechas };
        }

        void Limpiar()
        {
            paso = "Borrando el archivo temporal";
            if (pendientes > 0)
            {
                Api.CancelIoEx(archivo, IntPtr.Zero);
                while (pendientes > 0)
                {
                    uint bytes; IntPtr clave, ov;
                    Api.GetQueuedCompletionStatus(puerto, out bytes, out clave, out ov, 5000);
                    if (ov == IntPtr.Zero) break;
                    pendientes--;
                }
            }
            if (archivo != null && !archivo.IsInvalid) archivo.Close();
            if (puerto != IntPtr.Zero) Api.CloseHandle(puerto);
            if (pendientes == 0)     // si Windows aún usa la memoria, no se libera
            {
                if (bufLeer != IntPtr.Zero) Api.VirtualFree(bufLeer, UIntPtr.Zero, 0x8000);
                if (bufEscribir != IntPtr.Zero) Api.VirtualFree(bufEscribir, UIntPtr.Zero, 0x8000);
                if (solapados != IntPtr.Zero) Api.VirtualFree(solapados, UIntPtr.Zero, 0x8000);
            }
            if (creado && File.Exists(ruta)) File.Delete(ruta);
            borrado = !creado || !File.Exists(ruta);
            if (!borrado) throw new IOException("no se pudo borrar " + ruta);
        }
    }
}
'@

function Cargar-Nativo {
    if (-not ('PulsoDisco.Motor' -as [type])) { Add-Type -TypeDefinition $PulsoCodigo -Language CSharp }
}

# ------------------------------------------------------------------- Utilidades

function Anotar-Pulso($Estado, $Texto) {
    if (-not (Test-Path -LiteralPath $PulsoCarpeta)) { New-Item -ItemType Directory -Path $PulsoCarpeta -Force | Out-Null }
    Add-Content -LiteralPath $PulsoRegistro -Encoding UTF8 -Value ('{0:yyyy-MM-dd HH:mm:ss} | {1} | Pulso de Disco: {2}' -f (Get-Date), $Estado, $Texto)
}

function Texto-Dato($Valor, $Formato = '{0}') {
    if ($null -eq $Valor -or "$Valor" -eq '') { return $ND }
    return ($Formato -f $Valor)
}

function Texto-Tamano($Bytes) {
    if (-not $Bytes) { return $ND }
    if ($Bytes -ge 1e12) { return ('{0:N2} TB' -f ($Bytes / 1e12)) }
    return ('{0:N1} GB' -f ($Bytes / 1e9))
}

function Texto-Interfaz($Bus) {
    switch ("$Bus") {
        ''     { return $ND }
        'RAID' { return 'RAID (controlador de almacenamiento)' }
        default { return "$Bus" }
    }
}

function Get-Huella($Modelo, $Serie, $Tamano) {
    # Distingue los discos en el historial sin guardar el número de serie.
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $h = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$Modelo|$Serie|$Tamano")) } finally { $sha.Dispose() }
    return ([BitConverter]::ToString($h, 0, 8) -replace '-', '').ToLowerInvariant()
}

# ------------------------------------------------------------------- S.M.A.R.T.

$PulsoAtributos = @{
    1   = @('Errores de lectura', 'Errores al leer. En muchos discos el número en bruto es enorme y normal: importa el valor actual frente al umbral.')
    2   = @('Rendimiento general', 'Rendimiento medido por el propio disco.')
    3   = @('Tiempo de arranque del motor', 'Lo que tarda un disco mecánico en ponerse a girar.')
    4   = @('Arranques y paradas del motor', 'Veces que el motor arrancó y paró.')
    5   = @('Sectores reasignados', 'Zonas dañadas que el disco sustituyó por otras de reserva. Lo ideal es 0; lo grave es que aumente.')
    7   = @('Errores de búsqueda', 'Fallos al mover el cabezal. En algunos discos el número en bruto es enorme y normal.')
    9   = @('Horas de encendido', 'Tiempo total que el disco ha estado encendido.')
    10  = @('Reintentos de arranque', 'Veces que el motor necesitó más de un intento para girar.')
    12  = @('Ciclos de encendido', 'Veces que el disco se encendió.')
    170 = @('Bloques de reserva', 'Reserva para sustituir bloques gastados (según el fabricante).')
    171 = @('Fallos de escritura', 'Escrituras fallidas en la memoria del SSD.')
    172 = @('Fallos de borrado', 'Borrados fallidos en la memoria del SSD.')
    173 = @('Desgaste de la memoria', 'Ciclos de borrado de la memoria (según el fabricante).')
    174 = @('Apagados inesperados', 'Cortes de corriente sin apagar Windows.')
    177 = @('Nivelación del desgaste', 'Reparto del desgaste entre los bloques del SSD.')
    181 = @('Fallos de escritura (total)', 'Escrituras fallidas en la memoria del SSD.')
    182 = @('Fallos de borrado (total)', 'Borrados fallidos en la memoria del SSD.')
    184 = @('Errores internos', 'Datos que cambiaron dentro del propio disco.')
    187 = @('Errores no corregidos', 'Errores que el disco no pudo arreglar.')
    188 = @('Órdenes sin respuesta', 'Operaciones que caducaron. A veces es el cable o la corriente.')
    189 = @('Escrituras a altura incorrecta', 'El cabezal escribió fuera de la distancia prevista.')
    190 = @('Temperatura (flujo de aire)', 'Temperatura del disco o margen hasta su límite, según el fabricante.')
    191 = @('Golpes detectados', 'Vibraciones o golpes que notó el disco.')
    192 = @('Apagados de emergencia', 'Veces que se cortó la corriente de golpe.')
    193 = @('Aparcados del cabezal', 'Veces que el cabezal se retiró a su posición segura.')
    194 = @('Temperatura', 'Temperatura en grados centígrados.')
    195 = @('Errores corregidos (ECC)', 'Errores que el disco corrigió solo. Suele ser un número alto y normal.')
    196 = @('Intentos de reasignación', 'Veces que intentó sustituir una zona dañada.')
    197 = @('Sectores pendientes', 'Zonas inestables que el disco no pudo leer bien y vigila. Lo ideal es 0.')
    198 = @('Sectores no recuperables', 'Zonas que no se pudieron leer ni corregir. Puede haber datos perdidos.')
    199 = @('Errores del cable (CRC)', 'Errores en la conexión. Suele ser el cable o el conector, no el disco.')
    200 = @('Errores de escritura', 'Errores al escribir (según el fabricante).')
    240 = @('Horas del cabezal', 'Tiempo que el cabezal estuvo trabajando.')
    241 = @('Datos escritos en total', 'La unidad depende del fabricante, por eso no se convierte.')
    242 = @('Datos leídos en total', 'La unidad depende del fabricante, por eso no se convierte.')
    254 = @('Caídas detectadas', 'Veces que el disco notó que se caía.')
}

function Get-AtributoVida($Modelo, $EsSSD) {
    # Solo fabricantes cuyo atributo de vida se conoce: su valor ACTUAL es el porcentaje restante.
    if (-not $EsSSD) { return @() }
    if ($Modelo -match 'KINGSTON') { return @(231, 169) }
    if ($Modelo -match 'Crucial|Micron|^CT\d') { return @(202) }
    if ($Modelo -match 'INTEL') { return @(233) }
    if ($Modelo -match 'SAMSUNG') { return @(177) }
    return @()
}

function Get-TextoAtributo($Id, $Modelo, $EsSSD) {
    if ((Get-AtributoVida $Modelo $EsSSD) -contains $Id) {
        return @('Vida restante del SSD', 'Porcentaje de vida que calcula el fabricante. Empieza en 100 y baja con el uso.')
    }
    if ($PulsoAtributos.ContainsKey([int]$Id)) { return $PulsoAtributos[[int]$Id] }
    return @("Atributo propio del fabricante ($Id)", 'El fabricante no usa aquí un significado común, así que no se interpreta.')
}

function ConvertFrom-Smart([byte[]]$Datos, [byte[]]$Umbrales, $Modelo, $EsSSD) {
    # Tabla ATA: 30 entradas de 12 bytes desde el byte 2.
    $limites = @{}
    if ($Umbrales) {
        for ($i = 2; $i + 12 -le $Umbrales.Length -and $i -lt 362; $i += 12) {
            if ($Umbrales[$i] -ne 0) { $limites[[int]$Umbrales[$i]] = [int]$Umbrales[$i + 1] }
        }
    }
    if (-not $Datos) { return }
    for ($i = 2; $i + 12 -le $Datos.Length -and $i -lt 362; $i += 12) {
        $id = [int]$Datos[$i]
        if ($id -eq 0) { continue }
        $bruto = New-Object byte[] 8
        [Array]::Copy($Datos, $i + 5, $bruto, 0, 6)
        $n = [BitConverter]::ToUInt64($bruto, 0)
        $umbral = $null
        if ($limites.ContainsKey($id)) { $umbral = $limites[$id] }
        $texto = Get-TextoAtributo $id $Modelo $EsSSD
        [pscustomobject]@{
            Id = $id; Nombre = $texto[0]; Explica = $texto[1]
            Actual = [int]$Datos[$i + 3]; Peor = [int]$Datos[$i + 4]; Umbral = $umbral
            Bruto = $n; Hex = $n.ToString('X12'); PreFallo = (($Datos[$i + 1] -band 1) -eq 1)
        }
    }
}

function ConvertFrom-Nvme([byte[]]$B) {
    if (-not $B -or $B.Length -lt 512) { throw 'La página de salud NVMe llegó incompleta.' }
    $grande = {
        param($d)
        # Contadores de 128 bits. Si no cabe en 64, no se muestra un número recortado.
        if ([BitConverter]::ToUInt64($B, $d + 8) -ne 0) { return $null }
        return [BitConverter]::ToUInt64($B, $d)
    }
    $kelvin = [int][BitConverter]::ToUInt16($B, 1)
    $temp = $null
    if ($kelvin -ge 274 -and $kelvin -le 400) { $temp = $kelvin - 273 }
    [pscustomobject]@{
        Aviso = [int]$B[0]; Temperatura = $temp
        Reserva = [int]$B[3]; UmbralReserva = [int]$B[4]; Usado = [int]$B[5]
        Leido = (& $grande 32); Escrito = (& $grande 48)
        Encendidos = (& $grande 112); Horas = (& $grande 128)
        ApagadosBruscos = (& $grande 144); ErroresMedios = (& $grande 160); ErroresRegistro = (& $grande 176)
    }
}

function Get-FilasNvme($N) {
    # NVMe no tiene valor actual, peor ni umbral por atributo (salvo la reserva).
    $fila = {
        param($Nombre, $Valor, $Explica, $Umbral)
        [pscustomobject]@{ Id = $null; Nombre = $Nombre; Explica = $Explica; Actual = $null; Peor = $null; Umbral = $Umbral; Bruto = $Valor; Hex = ''; PreFallo = $false }
    }
    & $fila 'Aviso crítico (0 = ninguno)' $N.Aviso 'Avisos que activa el propio disco. Cualquier valor distinto de 0 es importante.'
    & $fila 'Temperatura (°C)' $N.Temperatura 'Temperatura general del disco.'
    & $fila 'Reserva disponible (%)' $N.Reserva 'Bloques de repuesto que quedan.' $N.UmbralReserva
    & $fila 'Vida gastada (%)' $N.Usado 'Estimación del fabricante. Puede pasar de 100.'
    & $fila 'Datos leídos (unidades de 512 000 bytes)' $N.Leido 'Total leído durante la vida del disco.'
    & $fila 'Datos escritos (unidades de 512 000 bytes)' $N.Escrito 'Total escrito durante la vida del disco.'
    & $fila 'Ciclos de encendido' $N.Encendidos 'Veces que el disco se encendió.'
    & $fila 'Horas de encendido' $N.Horas 'Tiempo total encendido.'
    & $fila 'Apagados bruscos' $N.ApagadosBruscos 'Cortes de corriente sin apagar Windows.'
    & $fila 'Errores de datos' $N.ErroresMedios 'Datos que el disco no pudo recuperar. Lo ideal es 0.'
    & $fila 'Entradas del registro de errores' $N.ErroresRegistro 'Incluye avisos sin importancia; por sí solo no indica un fallo.'
}

function New-Lectura($C) {
    # Convierte los datos crudos en una lectura. No consulta nada: así se puede probar con datos simulados.
    $esSSD = "$($C.Tipo)" -eq 'SSD' -or "$($C.Interfaz)" -eq 'NVMe'
    $modelo = "$($C.Modelo)".Trim()
    $l = [ordered]@{
        Fecha = Get-Date; Numero = $C.Numero; Modelo = $modelo; Firmware = "$($C.Firmware)".Trim(); Tamano = $C.Tamano
        Interfaz = "$($C.Interfaz)"; Tipo = "$($C.Tipo)"; EsSSD = $esSSD; Serie = "$($C.Serie)".Trim(); Rpm = $C.Rpm
        Letras = @($C.Letras); SaludWindows = "$($C.SaludWindows)"; PrediceFallo = $C.PrediceFallo
        Atributos = @(); EsNvme = $false; Nvme = $null; ConUmbrales = $false
        Temperatura = $null; Horas = $null; Encendidos = $null; Vida = $null
        Reasignados = $null; Pendientes = $null; NoRecuperables = $null
        Notas = @($C.Notas | Where-Object { $_ }); Huella = (Get-Huella $modelo $C.Serie $C.Tamano)
    }
    if ($C.Nvme) {
        $n = ConvertFrom-Nvme $C.Nvme
        $l.EsNvme = $true; $l.Nvme = $n; $l.Atributos = @(Get-FilasNvme $n)
        $l.Temperatura = $n.Temperatura; $l.Horas = $n.Horas; $l.Encendidos = $n.Encendidos
        $l.Vida = [Math]::Max(0, 100 - $n.Usado); $l.NoRecuperables = $n.ErroresMedios
    } elseif ($C.Smart) {
        $a = @(ConvertFrom-Smart $C.Smart $C.Umbrales $modelo $esSSD)
        $l.Atributos = $a
        $l.ConUmbrales = @($a | Where-Object { $null -ne $_.Umbral }).Count -gt 0
        $porId = @{}
        foreach ($x in $a) { $porId[$x.Id] = $x }
        foreach ($id in 194, 190) {
            if ($null -eq $l.Temperatura -and $porId.ContainsKey($id)) {
                $t = [int]($porId[$id].Bruto -band 0xFF)
                if ($t -ge 1 -and $t -le 120) { $l.Temperatura = $t }
            }
        }
        if ($porId.ContainsKey(9)) {
            $h = [int64]($porId[9].Bruto -band 0xFFFFFFFFL)
            if ($h -le 200000) { $l.Horas = $h }   # más de 22 años: el disco cuenta en otra unidad
            else { $l.Notas += 'Las horas de encendido vienen en una unidad propia del fabricante; se muestran solo en la tabla.' }
        }
        if ($porId.ContainsKey(12)) { $l.Encendidos = [int64]($porId[12].Bruto -band 0xFFFFFFFFL) }
        if ($porId.ContainsKey(5)) { $l.Reasignados = [int64]($porId[5].Bruto -band 0xFFFFFFFFL) }
        if ($porId.ContainsKey(197)) { $l.Pendientes = [int64]($porId[197].Bruto -band 0xFFFFFFFFL) }
        if ($porId.ContainsKey(198)) { $l.NoRecuperables = [int64]($porId[198].Bruto -band 0xFFFFFFFFL) }
        foreach ($id in (Get-AtributoVida $modelo $esSSD)) {
            if ($null -eq $l.Vida -and $porId.ContainsKey($id) -and $porId[$id].Actual -le 100) { $l.Vida = $porId[$id].Actual }
        }
    }
    # Lo que falte, de los contadores de Windows. Un 0 ahí suele significar "no lo sé": no se usa.
    $k = $C.Contadores
    if ($k) {
        if ($null -eq $l.Temperatura -and $k.Temperatura -gt 0 -and $k.Temperatura -le 120) { $l.Temperatura = [int]$k.Temperatura }
        if ($null -eq $l.Horas -and $k.Horas -gt 0) { $l.Horas = [int64]$k.Horas }
    }
    return [pscustomobject]$l
}

# ---------------------------------------------------------------- Estado y avisos

function Get-AjustesPulso {
    $a = [pscustomobject]@{ TempSSD = 60; TempHDD = 50; Sectores = 1; Vida = 10 }
    if (Test-Path -LiteralPath $PulsoAjustes) {
        $g = Get-Content -LiteralPath $PulsoAjustes -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in @(@('TempSSD', 30, 100), @('TempHDD', 30, 100), @('Sectores', 1, 1000), @('Vida', 1, 99))) {
            $v = 0
            if ([int]::TryParse("$($g.($p[0]))", [ref]$v) -and $v -ge $p[1] -and $v -le $p[2]) { $a.($p[0]) = $v }
        }
    }
    return $a
}

function New-Alerta($Nivel, $Titulo, $Explica) { [pscustomobject]@{ Nivel = $Nivel; Titulo = $Titulo; Explica = $Explica } }

$PulsoCopia = 'Copia ya tus archivos importantes a otro disco ("Respaldar archivos" en el optimizador).'

function Get-EstadoDisco($L, $A) {
    $al = New-Object System.Collections.Generic.List[object]
    if ($L.PrediceFallo -eq $true) {
        $al.Add((New-Alerta 'Malo' 'El disco avisa de que puede fallar pronto' "El propio disco activó su aviso de fallo. $PulsoCopia Después, cámbialo."))
    }
    if ($L.SaludWindows -eq 'Unhealthy') { $al.Add((New-Alerta 'Malo' 'Windows marca el disco como dañado' $PulsoCopia)) }
    elseif ($L.SaludWindows -eq 'Warning') { $al.Add((New-Alerta 'Precaución' 'Windows marca el disco con advertencia' $PulsoCopia)) }

    if ($L.EsNvme) {
        $n = $L.Nvme
        if ($n.Aviso -band 1) { $al.Add((New-Alerta 'Malo' 'Casi no quedan bloques de repuesto' $PulsoCopia)) }
        if ($n.Aviso -band 2) { $al.Add((New-Alerta 'Precaución' 'El disco avisa de su temperatura' 'Está fuera del margen que marca el fabricante. Mejora la ventilación.')) }
        if ($n.Aviso -band 4) { $al.Add((New-Alerta 'Malo' 'El disco perdió fiabilidad' "Tuvo demasiados errores internos. $PulsoCopia")) }
        if ($n.Aviso -band 8) { $al.Add((New-Alerta 'Malo' 'El disco solo permite leer' "Se protegió y ya no acepta escrituras. $PulsoCopia")) }
        if ($n.Aviso -band 16) { $al.Add((New-Alerta 'Precaución' 'Falló la protección ante cortes de luz' 'Un apagón podría estropear lo que se esté guardando.')) }
        if (-not ($n.Aviso -band 1) -and $n.UmbralReserva -gt 0 -and $n.Reserva -lt $n.UmbralReserva) {
            $al.Add((New-Alerta 'Malo' 'La reserva bajó del mínimo del fabricante' "Queda un $($n.Reserva) % y el mínimo es $($n.UmbralReserva) %. $PulsoCopia"))
        }
        if ($n.ErroresMedios -ge $A.Sectores) {
            $al.Add((New-Alerta 'Precaución' "Datos que no se pudieron recuperar: $($n.ErroresMedios)" "Algún archivo puede estar dañado. $PulsoCopia"))
        }
    } else {
        foreach ($x in $L.Atributos) {
            # La temperatura (190 y 194) se evalúa aparte: que un disco se caliente no es que esté roto.
            if ($null -eq $x.Umbral -or $x.Umbral -le 0 -or $x.Id -eq 190 -or $x.Id -eq 194) { continue }
            if ($x.Actual -le $x.Umbral) {
                $al.Add((New-Alerta 'Malo' "$($x.Nombre): llegó al límite del fabricante" "Vale $($x.Actual) y el límite es $($x.Umbral). $PulsoCopia"))
            } elseif ($x.Peor -le $x.Umbral) {
                $al.Add((New-Alerta 'Precaución' "$($x.Nombre): estuvo en el límite" "Ahora vale $($x.Actual), pero llegó a $($x.Peor) y el límite es $($x.Umbral). Vigílalo y ten una copia."))
            }
        }
        if ($null -ne $L.Reasignados -and $L.Reasignados -ge $A.Sectores) {
            $al.Add((New-Alerta 'Precaución' "Sectores reasignados: $($L.Reasignados)" 'El disco sustituyó zonas dañadas por otras de reserva. Unas pocas no significan que falle ya; si el número aumenta, cámbialo. Ten una copia de tus archivos.'))
        }
        if ($null -ne $L.Pendientes -and $L.Pendientes -ge $A.Sectores) {
            $al.Add((New-Alerta 'Precaución' "Sectores pendientes: $($L.Pendientes)" "Hay zonas que el disco no consigue leer bien. $PulsoCopia"))
        }
        if ($null -ne $L.NoRecuperables -and $L.NoRecuperables -ge $A.Sectores) {
            $al.Add((New-Alerta 'Precaución' "Sectores no recuperables: $($L.NoRecuperables)" "Algún archivo puede estar dañado. $PulsoCopia"))
        }
    }
    if ($null -ne $L.Vida -and $L.Vida -le $A.Vida) {
        $al.Add((New-Alerta 'Precaución' "Queda un $($L.Vida) % de vida" 'El SSD está cerca del desgaste previsto por el fabricante. Puede seguir un tiempo, pero planea cambiarlo y ten una copia.'))
    }
    $limite = $A.TempHDD
    if ($L.EsSSD) { $limite = $A.TempSSD }
    if ($null -ne $L.Temperatura -and $L.Temperatura -ge $limite) {
        $al.Add((New-Alerta 'Precaución' "Temperatura alta: $($L.Temperatura) °C" "Tu aviso está puesto en $limite °C. Limpia las rejillas y no uses el portátil sobre tela."))
    }

    $niveles = @($al | ForEach-Object { $_.Nivel })
    $decisivo = $false
    if ($L.EsNvme) { $decisivo = $true }
    elseif ($L.Atributos.Count -gt 0) {
        $limites = $L.ConUmbrales -or $null -ne $L.PrediceFallo
        $dano = $null -ne $L.Reasignados -or $null -ne $L.Pendientes -or $null -ne $L.NoRecuperables -or $null -ne $L.Vida
        $decisivo = $limites -and $dano
    }
    if ($niveles -contains 'Malo') { $estado = 'Malo'; $resumen = 'Hay señales de fallo. Haz una copia de tus archivos antes que nada.' }
    elseif ($niveles -contains 'Precaución') { $estado = 'Precaución'; $resumen = 'Funciona, pero hay algo que vigilar. Asegúrate de tener una copia.' }
    elseif ($decisivo) { $estado = 'Bueno'; $resumen = 'No hay señales de fallo en los datos que da el disco. Aun así, ten siempre una copia.' }
    else {
        $estado = 'No disponible'
        $resumen = 'El disco no dio datos suficientes para decidir. No significa que esté mal ni que esté bien.'
        if ($L.SaludWindows -eq 'Healthy') { $resumen += ' Windows, sin dar detalles, lo marca como sano.' }
    }
    return [pscustomobject]@{ Estado = $estado; Resumen = $resumen; Alertas = $al.ToArray() }
}

function Get-Cambios($L, $Previos) {
    # Compara con lecturas anteriores del mismo disco.
    $p = @($Previos | Where-Object { $_.Clase -eq 'salud' -and $_.Disco -eq $L.Huella })
    if ($p.Count -eq 0) { return }
    foreach ($s in @(@('Reasignados', 'sectores reasignados'), @('Pendientes', 'sectores pendientes'), @('NoRecuperables', 'sectores o datos no recuperables'))) {
        $ahora = $L.($s[0])
        $con = @($p | Where-Object { $null -ne $_.($s[0]) })
        if ($null -eq $ahora -or $con.Count -eq 0) { continue }
        $antes = $con[-1].($s[0])
        if ($ahora -gt $antes) {
            New-Alerta 'Precaución' "Aumentaron los $($s[1]): de $antes a $ahora" "Desde el $($con[-1].Fecha). Que aumenten es peor que el número en sí. $PulsoCopia"
        }
    }
    $temps = @($p | Where-Object { $null -ne $_.Temperatura } | Select-Object -Last 10 | ForEach-Object { [double]$_.Temperatura })
    if ($null -ne $L.Temperatura -and $temps.Count -ge 3) {
        $media = ($temps | Measure-Object -Average).Average
        if ($L.Temperatura -ge $media + 10) {
            New-Alerta 'Aviso' ('Más caliente de lo habitual: {0} °C' -f $L.Temperatura) ('La media de las últimas {0} lecturas es {1:N0} °C. Puede ser por trabajo intenso o por falta de ventilación.' -f $temps.Count, $media)
        }
    }
}

function Unir-Cambios($Evaluacion, $Cambios) {
    # Un aumento de sectores dañados siempre es al menos Precaución. El calor puntual solo avisa.
    $c = @($Cambios | Where-Object { $_ })
    if ($c.Count -eq 0) { return $Evaluacion }
    $estado = $Evaluacion.Estado; $resumen = $Evaluacion.Resumen
    if ($estado -ne 'Malo' -and $estado -ne 'Precaución' -and @($c | Where-Object { $_.Nivel -eq 'Precaución' }).Count) {
        $estado = 'Precaución'; $resumen = 'El disco ha empeorado desde la última vez. Asegúrate de tener una copia.'
    }
    return [pscustomobject]@{ Estado = $estado; Resumen = $resumen; Alertas = @($c) + @($Evaluacion.Alertas) }
}

# -------------------------------------------------------------------- Historial

function Leer-Historial {
    if (-not (Test-Path -LiteralPath $PulsoHistorial)) { return }
    foreach ($linea in [IO.File]::ReadAllLines($PulsoHistorial, [Text.Encoding]::UTF8)) {
        if (-not $linea.Trim()) { continue }
        try { $linea | ConvertFrom-Json } catch { }   # una línea cortada por un apagón no invalida el resto
    }
}

function Guardar-Historial($Registro) {
    if (-not (Test-Path -LiteralPath $PulsoCarpeta)) { New-Item -ItemType Directory -Path $PulsoCarpeta -Force | Out-Null }
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::AppendAllText($PulsoHistorial, (($Registro | ConvertTo-Json -Compress -Depth 5) + "`r`n"), $utf8)
    if ((Get-Item -LiteralPath $PulsoHistorial).Length -gt 2MB) {
        $todas = [IO.File]::ReadAllLines($PulsoHistorial, [Text.Encoding]::UTF8)
        [IO.File]::WriteAllLines($PulsoHistorial, [string[]]($todas | Select-Object -Last ([int]($todas.Count / 2))), $utf8)
    }
}

function New-RegistroSalud($L, $Estado) {
    [pscustomobject]@{
        Clase = 'salud'; Fecha = $L.Fecha.ToString('yyyy-MM-dd HH:mm'); Disco = $L.Huella; Modelo = $L.Modelo; Estado = $Estado
        Temperatura = $L.Temperatura; Vida = $L.Vida; Horas = $L.Horas
        Reasignados = $L.Reasignados; Pendientes = $L.Pendientes; NoRecuperables = $L.NoRecuperables
    }
}

function Test-GuardarSalud($Nuevo, $Previos) {
    # Una lectura cada 30 minutos, o antes si cambió algo importante.
    $p = @($Previos | Where-Object { $_.Clase -eq 'salud' -and $_.Disco -eq $Nuevo.Disco })
    if ($p.Count -eq 0) { return $true }
    $u = $p[-1]
    foreach ($c in 'Estado', 'Vida', 'Reasignados', 'Pendientes', 'NoRecuperables') { if ("$($u.$c)" -ne "$($Nuevo.$c)") { return $true } }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $minutos = ([datetime]::ParseExact($Nuevo.Fecha, 'yyyy-MM-dd HH:mm', $inv) - [datetime]::ParseExact("$($u.Fecha)", 'yyyy-MM-dd HH:mm', $inv)).TotalMinutes
    return ($minutos -ge 30 -or $minutos -lt 0)
}

function New-RegistroVelocidad($Huella, $Modelo, $Resultados, $Ajuste) {
    [pscustomobject]@{
        Clase = 'velocidad'; Fecha = (Get-Date).ToString('yyyy-MM-dd HH:mm'); Disco = $Huella; Modelo = $Modelo; Ajuste = $Ajuste
        Medidas = @($Resultados | ForEach-Object {
            [pscustomobject]@{
                Nombre = $_.Nombre; Modo = $_.Modo; MBs = [Math]::Round($_.MBs, 2); Mejor = [Math]::Round($_.MejorMBs, 2)
                IOPS = [Math]::Round($_.IOPS, 0); Us = [Math]::Round($_.LatenciaUs, 1)
            }
        })
    }
}

# --------------------------------------------------------- Lectura real del disco

function Get-Crudos {
    # Solo consultas. Cada dato que falla queda en Notas y se muestra como "no disponible".
    $unidades = @(Get-CimInstance Win32_DiskDrive)
    $tablas = @{}; $avisoSmart = ''
    foreach ($c in 'FailurePredictData', 'FailurePredictThresholds', 'FailurePredictStatus') {
        try { $tablas[$c] = @(Get-CimInstance -Namespace 'root/wmi' -ClassName "MSStorageDriver_$c") }
        catch { $tablas[$c] = @(); if (-not $avisoSmart) { $avisoSmart = $_.Exception.Message.Trim() } }
    }
    foreach ($f in @(Get-PhysicalDisk | Sort-Object { [int]"0$($_.DeviceId)" })) {
        $notas = New-Object System.Collections.Generic.List[string]
        $n = $null
        if ("$($f.DeviceId)" -match '^\d+$') { $n = [int]"$($f.DeviceId)" }
        $c = @{
            Numero = $n; Modelo = $f.FriendlyName; Firmware = $f.FirmwareVersion; Tamano = [int64]$f.Size
            Interfaz = "$($f.BusType)"; Tipo = "$($f.MediaType)"; Serie = $f.SerialNumber; Rpm = $null
            SaludWindows = "$($f.HealthStatus)"; Letras = @(); PrediceFallo = $null
            Smart = $null; Umbrales = $null; Nvme = $null; Contadores = $null; Notas = $notas
        }
        if ($f.Model) { $c.Modelo = $f.Model }
        if ($f.SpindleSpeed -gt 0 -and $f.SpindleSpeed -lt 100000) { $c.Rpm = [int]$f.SpindleSpeed }
        if ($null -ne $n) {
            try {
                $c.Letras = @(Get-Partition -DiskNumber $n | Where-Object { "$($_.DriveLetter)" -match '^[A-Za-z]$' } | ForEach-Object { "$($_.DriveLetter)" })
            } catch { $notas.Add("Letras de unidad: $($_.Exception.Message.Trim())") }
        }
        try {
            $r = $f | Get-StorageReliabilityCounter
            if ($r) { $c.Contadores = @{ Temperatura = $r.Temperature; Horas = $r.PowerOnHours } }
        } catch { $notas.Add("Contadores de Windows: $($_.Exception.Message.Trim())") }

        if ($c.Interfaz -eq 'NVMe' -and $null -ne $n) {
            try { $c.Nvme = [PulsoDisco.Consulta]::SaludNvme($n) }
            catch { $notas.Add("Salud NVMe: $($_.Exception.GetBaseException().Message)") }
        } else {
            $pnp = ''
            $u = @($unidades | Where-Object { $_.Index -eq $n -and $null -ne $n })
            if ($u.Count -eq 1) { $pnp = "$($u[0].PNPDeviceID)" }
            $mio = { param($clase) if ($pnp) { @($tablas[$clase] | Where-Object { ("$($_.InstanceName)" -replace '_\d+$', '') -eq $pnp }) | Select-Object -First 1 } }
            $d = & $mio 'FailurePredictData'
            if ($d) { $c.Smart = [byte[]]$d.VendorSpecific }
            $t = & $mio 'FailurePredictThresholds'
            if ($t) { $c.Umbrales = [byte[]]$t.VendorSpecific }
            $s = & $mio 'FailurePredictStatus'
            if ($s) { $c.PrediceFallo = [bool]$s.PredictFailure }
            if (-not $d) {
                $nota = 'Este disco o su controlador no entrega la tabla S.M.A.R.T. a Windows.'
                if ($c.Interfaz -eq 'USB') { $nota = 'Los adaptadores USB casi nunca entregan S.M.A.R.T. sin abrir el disco con permiso de escritura, y este programa no lo hace.' }
                if ($avisoSmart) { $nota += " Windows respondió: $avisoSmart" }
                $notas.Add($nota)
            } elseif (-not $t) { $notas.Add('Los umbrales del fabricante no están disponibles.') }
        }
        $c
    }
}

function Leer-Discos {
    foreach ($c in @(Get-Crudos)) { New-Lectura $c }
}

# -------------------------------------------------------------------- Velocidad

$PulsoPerfiles = [ordered]@{
    'Completa'       = @(@('Secuencial 1 MiB, cola 8', 1048576, 8, $false), @('Secuencial 1 MiB, cola 1', 1048576, 1, $false), @('Aleatoria 4 KiB, cola 32', 4096, 32, $true), @('Aleatoria 4 KiB, cola 1', 4096, 1, $true))
    'Uso diario'     = @(@('Secuencial 1 MiB, cola 1', 1048576, 1, $false), @('Aleatoria 4 KiB, cola 1', 4096, 1, $true))
    'Máximo (NVMe)'  = @(@('Secuencial 1 MiB, cola 8', 1048576, 8, $false), @('Secuencial 128 KiB, cola 32', 131072, 32, $false), @('Aleatoria 4 KiB, cola 32', 4096, 32, $true))
}

function Get-EscrituraMaxima([int64]$Tamano, [int]$Pasadas, [int]$Pruebas, [bool]$Mixta) {
    $modos = 1
    if ($Mixta) { $modos = 2 }
    return $Tamano * (1 + $Pasadas * $Pruebas * $modos)
}

function Test-Espacio([int64]$Libre, [int64]$Tamano, $Formato) {
    # Devuelve el motivo si NO se puede hacer la prueba.
    if ($Libre -lt $Tamano + 1GB) {
        return ('No hay espacio suficiente: hay {0:N1} GiB libres y hacen falta {1:N1} (el archivo y 1 GiB de margen).' -f ($Libre / 1GB), (($Tamano + 1GB) / 1GB))
    }
    if ($Formato -match '^FAT' -and $Tamano -ge 4GB) { return 'Esta unidad usa FAT32, que no admite archivos de 4 GiB. Elige un tamaño menor.' }
}

function Get-CarpetaPrueba($Letra) {
    if ($env:LOCALAPPDATA -like "$Letra`:\*") { return (Join-Path $PulsoCarpeta 'pulso_temporal') }
    return "$Letra`:\PulsoDisco_temporal"
}

function Borrar-Restos($Carpeta) {
    # Solo archivos con el nombre propio, dentro de la carpeta propia. Nunca sigue enlaces.
    if (-not (Test-Path -LiteralPath $Carpeta -PathType Container)) { return }
    $d = Get-Item -LiteralPath $Carpeta -Force
    if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
    foreach ($a in @(Get-ChildItem -LiteralPath $Carpeta -File -Force | Where-Object { $_.Name -cmatch $PulsoPatron })) {
        try { [IO.File]::Delete($a.FullName); "Se borró un archivo de prueba que quedó de otra vez: $($a.FullName)" }
        catch { "No se pudo borrar $($a.FullName): $($_.Exception.GetBaseException().Message)" }
    }
    if (@(Get-ChildItem -LiteralPath $Carpeta -Force).Count -eq 0) { [IO.Directory]::Delete($Carpeta) }
}

function Get-Unidades {
    [IO.DriveInfo]::GetDrives() | Where-Object { ($_.DriveType -eq 'Fixed' -or $_.DriveType -eq 'Removable') -and $_.IsReady }
}

function New-Motor($Letra, [int64]$Tamano, [int]$Pasadas, $Perfil, [bool]$Ceros, [bool]$Mixta, [double]$Segundos = 3) {
    Cargar-Nativo
    $carpeta = Get-CarpetaPrueba $Letra
    if (-not (Test-Path -LiteralPath $carpeta)) { New-Item -ItemType Directory -Path $carpeta -Force | Out-Null }
    if ((Get-Item -LiteralPath $carpeta -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "La carpeta $carpeta es un enlace a otro sitio; no se usa." }
    $ruta = Join-Path $carpeta ('PulsoDisco_prueba_{0}.tmp' -f [guid]::NewGuid().ToString('N'))
    $pruebas = [PulsoDisco.Prueba[]]@($PulsoPerfiles[$Perfil] | ForEach-Object { New-Object PulsoDisco.Prueba -ArgumentList $_[0], $_[1], $_[2], $_[3] })
    return (New-Object PulsoDisco.Motor -ArgumentList $ruta, $Tamano, $Pasadas, $Segundos, $Ceros, $Mixta, $pruebas)
}

function Texto-Medida($M, $Unidad) {
    if ($null -eq $M) { return '' }
    switch ($Unidad) {
        'GB/s' { return ('{0:N3}' -f ($M.MBs / 1000)) }
        'IOPS' { return ('{0:N0}' -f $M.IOPS) }
        'Latencia (µs)' { return ('{0:N1}' -f $M.Us) }
        default { return ('{0:N1}' -f $M.MBs) }
    }
}

# --------------------------------------------------------------------- Informes

function Get-DatosInforme($L) {
    # A propósito, sin número de serie.
    $rpm = 'no aplica (SSD)'
    if (-not $L.EsSSD) { $rpm = Texto-Dato $L.Rpm '{0} rpm' }
    $letras = $ND
    if ($L.Letras.Count) { $letras = ($L.Letras | ForEach-Object { "${_}:" }) -join ' ' }
    [ordered]@{
        'Modelo' = Texto-Dato $L.Modelo; 'Firmware' = Texto-Dato $L.Firmware; 'Capacidad' = Texto-Tamano $L.Tamano
        'Interfaz' = Texto-Interfaz $L.Interfaz; 'Unidades' = $letras; 'Giro' = $rpm
        'Temperatura' = Texto-Dato $L.Temperatura '{0} °C'; 'Horas de encendido' = Texto-Dato $L.Horas '{0:N0}'
        'Ciclos de encendido' = Texto-Dato $L.Encendidos '{0:N0}'; 'Vida restante' = Texto-Dato $L.Vida '{0} %'
    }
}

function Ocultar-Serie($Texto, $Series) {
    foreach ($s in $Series) {
        if ("$s".Trim().Length -ge 4) { $Texto = [regex]::Replace($Texto, [regex]::Escape("$s".Trim()), '(oculto)', 'IgnoreCase') }
    }
    return $Texto
}

function New-InformeTexto($Discos, $Historial) {
    # $Discos: objetos con Lectura y Evaluacion.
    $s = New-Object System.Collections.Generic.List[string]
    $s.Add('PULSO DE DISCO - INFORME'); $s.Add((Get-Date).ToString('yyyy-MM-dd HH:mm')); $s.Add('Los números de serie no se incluyen.')
    foreach ($d in $Discos) {
        $l = $d.Lectura; $e = $d.Evaluacion
        $s.Add(''); $s.Add("=== Disco $($l.Numero): $(Texto-Dato $l.Modelo) ===")
        $s.Add("Estado: $($e.Estado.ToUpper())"); $s.Add($e.Resumen)
        foreach ($a in $e.Alertas) { $s.Add("  [$($a.Nivel)] $($a.Titulo)"); $s.Add("      $($a.Explica)") }
        $datos = Get-DatosInforme $l
        foreach ($k in $datos.Keys) { $s.Add(('{0,-20} {1}' -f $k, $datos[$k])) }
        foreach ($n in $l.Notas) { $s.Add("Nota: $n") }
        if ($l.Atributos.Count) {
            $s.Add(''); $s.Add(('{0,-4} {1,-42} {2,7} {3,6} {4,7}  {5}' -f 'ID', 'S.M.A.R.T.', 'Actual', 'Peor', 'Umbral', 'Bruto'))
            foreach ($x in $l.Atributos) {
                $s.Add(('{0,-4} {1,-42} {2,7} {3,6} {4,7}  {5}' -f (Texto-Id $x), $x.Nombre, (Texto-Celda $x.Actual), (Texto-Celda $x.Peor), (Texto-Celda $x.Umbral), (Texto-Dato $x.Bruto)))
            }
        }
        $v = @($Historial | Where-Object { $_.Clase -eq 'velocidad' -and $_.Disco -eq $l.Huella }) | Select-Object -Last 1
        if ($v) {
            $s.Add(''); $s.Add("Última prueba de velocidad: $($v.Fecha) ($($v.Ajuste))")
            foreach ($m in $v.Medidas) { $s.Add(('  {0,-28} {1,-10} {2,9:N1} MB/s {3,10:N0} IOPS {4,10:N1} µs' -f $m.Nombre, (Texto-Modo $m.Modo), $m.MBs, $m.IOPS, $m.Us)) }
        }
        $h = @($Historial | Where-Object { $_.Clase -eq 'salud' -and $_.Disco -eq $l.Huella } | Select-Object -Last 20)
        if ($h.Count) {
            $s.Add(''); $s.Add('Últimas lecturas:')
            foreach ($r in $h) { $s.Add("  $($r.Fecha)  $($r.Estado), $(Texto-Dato $r.Temperatura '{0} °C'), vida $(Texto-Dato $r.Vida '{0} %'), reasignados $(Texto-Dato $r.Reasignados), pendientes $(Texto-Dato $r.Pendientes)") }
        }
    }
    return (Ocultar-Serie ($s -join "`r`n") @($Discos | ForEach-Object { $_.Lectura.Serie }))
}

function Texto-Celda($V) { if ($null -eq $V) { '-' } else { "$V" } }
function Texto-Id($X) { if ($null -eq $X.Id) { '-' } else { $X.Id.ToString('X2') } }
function Texto-Modo($M) { switch ($M) { 'L' { 'lectura' } 'E' { 'escritura' } default { 'mixta' } } }

function New-InformeHtml($Discos, $Historial) {
    $h = { param($t) [Net.WebUtility]::HtmlEncode("$t") }
    $color = @{ 'Bueno' = '#2E7D4F'; 'Precaución' = '#A85F00'; 'Malo' = '#B3261E'; 'No disponible' = '#5B6770' }
    $s = New-Object System.Text.StringBuilder
    [void]$s.Append('<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Pulso de Disco</title><style>body{font:15px/1.5 "Segoe UI",sans-serif;color:#1C2B30;background:#F4F7F6;margin:0}header{background:#14343B;color:#fff;padding:20px 28px}h1{margin:0;font-size:24px}main{max-width:960px;margin:0 auto;padding:20px}section{background:#fff;border:1px solid #D5DEDC;border-radius:6px;padding:20px;margin-bottom:20px}h2{margin:0 0 10px;font-size:19px}h3{margin:22px 0 6px;font-size:16px}.e{display:inline-block;color:#fff;padding:3px 12px;border-radius:4px;font-weight:600}.t{overflow-x:auto}table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:5px 10px;border-bottom:1px solid #E4EAE8}.n{text-align:right;font-variant-numeric:tabular-nums}</style></head><body>')
    [void]$s.Append("<header><h1>Pulso de Disco</h1>Informe del $((Get-Date).ToString('yyyy-MM-dd HH:mm')). Los números de serie no se incluyen.</header><main>")
    foreach ($d in $Discos) {
        $l = $d.Lectura; $e = $d.Evaluacion
        [void]$s.Append("<section><h2>Disco $(& $h $l.Numero): $(& $h (Texto-Dato $l.Modelo))</h2><span class=`"e`" style=`"background:$($color[$e.Estado])`">$(& $h $e.Estado)</span><p>$(& $h $e.Resumen)</p>")
        if ($e.Alertas.Count) {
            [void]$s.Append('<h3>Avisos</h3><ul>')
            foreach ($a in $e.Alertas) { [void]$s.Append("<li><strong>$(& $h $a.Titulo)</strong> ($(& $h $a.Nivel)). $(& $h $a.Explica)</li>") }
            [void]$s.Append('</ul>')
        }
        [void]$s.Append('<h3>Datos</h3><div class="t"><table>')
        $datos = Get-DatosInforme $l
        foreach ($k in $datos.Keys) { [void]$s.Append("<tr><th scope=`"row`">$(& $h $k)</th><td>$(& $h $datos[$k])</td></tr>") }
        [void]$s.Append('</table></div>')
        foreach ($n in $l.Notas) { [void]$s.Append("<p>Nota: $(& $h $n)</p>") }
        if ($l.Atributos.Count) {
            [void]$s.Append('<h3>S.M.A.R.T.</h3><div class="t"><table><tr><th>ID</th><th>Nombre</th><th class="n">Actual</th><th class="n">Peor</th><th class="n">Umbral</th><th class="n">Bruto</th></tr>')
            foreach ($x in $l.Atributos) {
                [void]$s.Append("<tr><td>$(Texto-Id $x)</td><td>$(& $h $x.Nombre)</td><td class=`"n`">$(Texto-Celda $x.Actual)</td><td class=`"n`">$(Texto-Celda $x.Peor)</td><td class=`"n`">$(Texto-Celda $x.Umbral)</td><td class=`"n`">$(Texto-Dato $x.Bruto)</td></tr>")
            }
            [void]$s.Append('</table></div>')
        }
        $v = @($Historial | Where-Object { $_.Clase -eq 'velocidad' -and $_.Disco -eq $l.Huella }) | Select-Object -Last 1
        if ($v) {
            [void]$s.Append("<h3>Velocidad ($(& $h $v.Fecha), $(& $h $v.Ajuste))</h3><div class=`"t`"><table><tr><th>Prueba</th><th>Modo</th><th class=`"n`">MB/s</th><th class=`"n`">IOPS</th><th class=`"n`">Latencia (µs)</th></tr>")
            foreach ($m in $v.Medidas) { [void]$s.Append(('<tr><td>{0}</td><td>{1}</td><td class="n">{2:N1}</td><td class="n">{3:N0}</td><td class="n">{4:N1}</td></tr>' -f (& $h $m.Nombre), (Texto-Modo $m.Modo), $m.MBs, $m.IOPS, $m.Us)) }
            [void]$s.Append('</table></div>')
        }
        $hs = @($Historial | Where-Object { $_.Clase -eq 'salud' -and $_.Disco -eq $l.Huella } | Select-Object -Last 20)
        if ($hs.Count) {
            [void]$s.Append('<h3>Últimas lecturas</h3><div class="t"><table><tr><th>Fecha</th><th>Estado</th><th class="n">Temperatura</th><th class="n">Vida</th><th class="n">Reasignados</th><th class="n">Pendientes</th></tr>')
            foreach ($r in $hs) { [void]$s.Append("<tr><td>$(& $h $r.Fecha)</td><td>$(& $h $r.Estado)</td><td class=`"n`">$(Texto-Dato $r.Temperatura '{0} °C')</td><td class=`"n`">$(Texto-Dato $r.Vida '{0} %')</td><td class=`"n`">$(Texto-Dato $r.Reasignados)</td><td class=`"n`">$(Texto-Dato $r.Pendientes)</td></tr>") }
            [void]$s.Append('</table></div>')
        }
        [void]$s.Append('</section>')
    }
    [void]$s.Append('</main></body></html>')
    return (Ocultar-Serie $s.ToString() @($Discos | ForEach-Object { $_.Lectura.Serie } | ForEach-Object { & $h $_ }))
}

# ---------------------------------------------------------------------- Ventana

$UI = $null

function Cargar-Ventanas {
    Add-Type -AssemblyName System.Drawing, System.Windows.Forms
    [Windows.Forms.Application]::EnableVisualStyles()
}

function New-Tema {
    $c = { param($h) [Drawing.ColorTranslator]::FromHtml($h) }
    $f = { param($px, $estilo = 'Regular') New-Object Drawing.Font -ArgumentList 'Segoe UI', ([single]$px), ([Drawing.FontStyle]$estilo), ([Drawing.GraphicsUnit]::Pixel) }
    return @{
        Fondo = (& $c '#EEF3F2'); Tarjeta = (& $c '#FFFFFF'); Borde = (& $c '#D5DFDD'); Lateral = (& $c '#14343B'); LateralActivo = (& $c '#22505A')
        TextoLateral = (& $c '#D6E6E6'); Texto = (& $c '#1B2B30'); Suave = (& $c '#566970'); Acento = (& $c '#0B7A7C'); AcentoClaro = (& $c '#7FD1C7')
        Escritura = (& $c '#C4622D'); Mixta = (& $c '#6A5A9E'); Pista = (& $c '#E3EAE8')
        Estados = @{ 'Bueno' = (& $c '#2E7D4F'); 'Precaución' = (& $c '#A85F00'); 'Malo' = (& $c '#B3261E'); 'No disponible' = (& $c '#5B6770') }
        Pequena = (& $f 12.5); Normal = (& $f 14); Negrita = (& $f 14 'Bold'); Titulo = (& $f 16 'Bold'); Dato = (& $f 27 'Bold'); Estado = (& $f 32 'Bold'); Marca = (& $f 20 'Bold')
    }
}

function Avisar-Error($Registro, $Que) {
    $m = $Registro.Exception.GetBaseException().Message
    $UI.UltimoError = "${Que}: $m"
    if ($UI.Estado) { $UI.Estado.Text = "ERROR. ${Que}: $m" }
    try { Anotar-Pulso 'ERROR' "${Que}: $m" } catch { }
}

function Preguntar($Texto, $Botones = 'OK', $Icono = 'Information') {
    return "$([Windows.Forms.MessageBox]::Show($UI.Form, $Texto, $PulsoTitulo, [Windows.Forms.MessageBoxButtons]$Botones, [Windows.Forms.MessageBoxIcon]$Icono, [Windows.Forms.MessageBoxDefaultButton]::Button2))"
}

function Suavizar($Control) {
    # Evita el parpadeo y repinta al cambiar de tamaño (propiedades protegidas de Control).
    $marcas = [Reflection.BindingFlags]'NonPublic,Instance'
    foreach ($p in 'DoubleBuffered', 'ResizeRedraw') { [Windows.Forms.Control].GetProperty($p, $marcas).SetValue($Control, $true, $null) }
}

function Dibujar-Texto($G, $Texto, $Fuente, $Color, $X, $Y, $Ancho, $Alto, $Marcas = 'Left, EndEllipsis') {
    $r = New-Object Drawing.Rectangle -ArgumentList ([int]$X), ([int]$Y), ([int][Math]::Max(1, $Ancho)), ([int][Math]::Max(1, $Alto))
    [Windows.Forms.TextRenderer]::DrawText($G, "$Texto", $Fuente, $r, $Color, [Windows.Forms.TextFormatFlags]"$Marcas, NoPrefix")
}

function Dibujar-Caja($G, $X, $Y, $Ancho, $Alto, $Radio, $Relleno, $Borde) {
    if ($Ancho -lt 1 -or $Alto -lt 1) { return }
    $d = [single][Math]::Max(1, [Math]::Min(2 * $Radio, [Math]::Min($Ancho, $Alto)))
    $x1 = [single]$X; $y1 = [single]$Y; $x2 = [single]($X + $Ancho - $d); $y2 = [single]($Y + $Alto - $d)
    $camino = New-Object Drawing.Drawing2D.GraphicsPath
    $camino.AddArc($x1, $y1, $d, $d, [single]180, [single]90)
    $camino.AddArc($x2, $y1, $d, $d, [single]270, [single]90)
    $camino.AddArc($x2, $y2, $d, $d, [single]0, [single]90)
    $camino.AddArc($x1, $y2, $d, $d, [single]90, [single]90)
    $camino.CloseFigure()
    $brocha = New-Object Drawing.SolidBrush -ArgumentList $Relleno
    $G.FillPath($brocha, $camino); $brocha.Dispose()
    if ($Borde) { $lapiz = New-Object Drawing.Pen -ArgumentList $Borde, ([single]1); $G.DrawPath($lapiz, $camino); $lapiz.Dispose() }
    $camino.Dispose()
}

function New-Lapiz($Color, $Grosor) {
    $l = New-Object Drawing.Pen -ArgumentList $Color, ([single]$Grosor)
    $l.StartCap = [Drawing.Drawing2D.LineCap]::Round; $l.EndCap = [Drawing.Drawing2D.LineCap]::Round
    return $l
}

function New-Puntos([double[]]$XY) {
    $p = New-Object 'Drawing.PointF[]' ($XY.Length / 2)
    for ($i = 0; $i -lt $p.Length; $i++) { $p[$i] = New-Object Drawing.PointF -ArgumentList ([single]$XY[2 * $i]), ([single]$XY[2 * $i + 1]) }
    return , $p
}

function New-Tarjeta($Titulo, [scriptblock]$Pintar) {
    # Panel blanco de esquinas redondeadas. $Pintar recibe ($G, $Control).
    $p = New-Object Windows.Forms.Panel
    $p.Dock = 'Fill'; $p.Margin = New-Object Windows.Forms.Padding -ArgumentList 6
    $p.BackColor = $UI.Tema.Fondo
    $p.Tag = @{ Titulo = $Titulo; Pintar = $Pintar }
    $p.AccessibleName = "$Titulo"
    Suavizar $p
    $p.Add_Paint({
        try {
            $g = $_.Graphics
            $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
            Dibujar-Caja $g 0 0 ($this.ClientSize.Width - 1) ($this.ClientSize.Height - 1) 9 $UI.Tema.Tarjeta $UI.Tema.Borde
            if ($this.Tag.Titulo) { Dibujar-Texto $g $this.Tag.Titulo $UI.Tema.Titulo $UI.Tema.Texto 16 12 ($this.ClientSize.Width - 32) 24 }
            if ($this.Tag.Pintar) { & $this.Tag.Pintar $g $this }
        } catch { Avisar-Error $_ 'Al dibujar la ventana' }
    })
    return $p
}

function New-Boton($Texto, [bool]$Principal) {
    $b = New-Object Windows.Forms.Button
    $b.Text = $Texto; $b.Font = $UI.Tema.Negrita; $b.FlatStyle = 'Flat'; $b.Cursor = [Windows.Forms.Cursors]::Hand
    $b.Size = New-Object Drawing.Size -ArgumentList 150, 36
    if ($Principal) {
        $b.BackColor = $UI.Tema.Acento; $b.ForeColor = [Drawing.Color]::White; $b.FlatAppearance.BorderSize = 0
    } else {
        $b.BackColor = $UI.Tema.Tarjeta; $b.ForeColor = $UI.Tema.Texto; $b.FlatAppearance.BorderColor = $UI.Tema.Borde
    }
    return $b
}

function New-Lista($Opciones, $Ancho) {
    $c = New-Object Windows.Forms.ComboBox
    $c.DropDownStyle = 'DropDownList'; $c.FlatStyle = 'Flat'; $c.Font = $UI.Tema.Normal; $c.Width = $Ancho; $c.BackColor = [Drawing.Color]::White
    foreach ($o in $Opciones) { [void]$c.Items.Add($o) }
    if ($c.Items.Count) { $c.SelectedIndex = 0 }
    return $c
}

function New-Numero($Valor, $Min, $Max) {
    $n = New-Object Windows.Forms.NumericUpDown
    $n.Minimum = $Min; $n.Maximum = $Max; $n.Value = $Valor; $n.Width = 70; $n.Font = $UI.Tema.Normal
    return $n
}

function Add-Campo($Fila, $Titulo, $Control) {
    # Etiqueta encima del control, dentro de una fila que se adapta al ancho.
    $p = New-Object Windows.Forms.Panel
    $p.Size = New-Object Drawing.Size -ArgumentList ([Math]::Max($Control.Width, 90) + 6), 52
    $p.Margin = New-Object Windows.Forms.Padding -ArgumentList 0, 0, 10, 4
    $e = New-Object Windows.Forms.Label
    $e.Text = $Titulo; $e.Font = $UI.Tema.Pequena; $e.ForeColor = $UI.Tema.Suave; $e.AutoSize = $true
    $e.Location = New-Object Drawing.Point -ArgumentList 0, 0
    $Control.Location = New-Object Drawing.Point -ArgumentList 2, 21
    $Control.AccessibleName = $Titulo
    $p.Controls.Add($e); $p.Controls.Add($Control)
    $Fila.Controls.Add($p)
}

function New-Fila {
    $f = New-Object Windows.Forms.FlowLayoutPanel
    $f.Dock = 'Fill'; $f.WrapContents = $true; $f.BackColor = $UI.Tema.Tarjeta
    return $f
}

function New-Rejilla($Filas, $Columnas) {
    # Medidas: número > 0 = píxeles; texto '50%' = proporción.
    $t = New-Object Windows.Forms.TableLayoutPanel
    $t.Dock = 'Fill'; $t.BackColor = $UI.Tema.Fondo; $t.RowCount = @($Filas).Count; $t.ColumnCount = @($Columnas).Count
    foreach ($m in $Filas) {
        if ("$m" -match '^(\d+)%$') { $e = New-Object Windows.Forms.RowStyle -ArgumentList ([Windows.Forms.SizeType]::Percent), ([single]$Matches[1]) }
        else { $e = New-Object Windows.Forms.RowStyle -ArgumentList ([Windows.Forms.SizeType]::Absolute), ([single]$m) }
        [void]$t.RowStyles.Add($e)
    }
    foreach ($m in $Columnas) {
        if ("$m" -match '^(\d+)%$') { $e = New-Object Windows.Forms.ColumnStyle -ArgumentList ([Windows.Forms.SizeType]::Percent), ([single]$Matches[1]) }
        else { $e = New-Object Windows.Forms.ColumnStyle -ArgumentList ([Windows.Forms.SizeType]::Absolute), ([single]$m) }
        [void]$t.ColumnStyles.Add($e)
    }
    return $t
}

function New-Tabla($Columnas) {
    # Columnas: nombre, peso, alineada a la derecha.
    $t = New-Object Windows.Forms.DataGridView
    $t.Dock = 'Fill'; $t.ReadOnly = $true; $t.AllowUserToAddRows = $false; $t.AllowUserToDeleteRows = $false; $t.AllowUserToResizeRows = $false
    $t.RowHeadersVisible = $false; $t.MultiSelect = $false; $t.SelectionMode = 'FullRowSelect'; $t.AutoSizeColumnsMode = 'Fill'
    $t.BackgroundColor = $UI.Tema.Tarjeta; $t.BorderStyle = 'None'; $t.CellBorderStyle = 'SingleHorizontal'; $t.GridColor = $UI.Tema.Pista
    $t.EnableHeadersVisualStyles = $false; $t.ColumnHeadersBorderStyle = 'None'; $t.ColumnHeadersHeightSizeMode = 'DisableResizing'; $t.ColumnHeadersHeight = 34
    $t.ColumnHeadersDefaultCellStyle.BackColor = $UI.Tema.Tarjeta; $t.ColumnHeadersDefaultCellStyle.ForeColor = $UI.Tema.Suave
    $t.ColumnHeadersDefaultCellStyle.SelectionBackColor = $UI.Tema.Tarjeta; $t.ColumnHeadersDefaultCellStyle.Font = $UI.Tema.Negrita
    $t.DefaultCellStyle.Font = $UI.Tema.Normal; $t.DefaultCellStyle.ForeColor = $UI.Tema.Texto; $t.DefaultCellStyle.BackColor = $UI.Tema.Tarjeta
    $t.DefaultCellStyle.SelectionBackColor = $UI.Tema.Pista; $t.DefaultCellStyle.SelectionForeColor = $UI.Tema.Texto
    $t.RowTemplate.Height = 28
    Suavizar $t
    foreach ($c in $Columnas) {
        $k = New-Object Windows.Forms.DataGridViewTextBoxColumn
        $k.HeaderText = $c[0]; $k.FillWeight = $c[1]; $k.SortMode = 'NotSortable'
        if ($c[2]) { $k.DefaultCellStyle.Alignment = 'MiddleRight'; $k.HeaderCell.Style.Alignment = 'MiddleRight' }
        [void]$t.Columns.Add($k)
    }
    return $t
}

function Get-DiscoActual {
    $i = $UI.Selector.SelectedIndex
    if ($i -lt 0 -or $i -ge $UI.Discos.Count) { return $null }
    return $UI.Discos[$i]
}

# ------------------------------------------------------------- Página: Salud

function New-PaginaSalud {
    $r = New-Rejilla @(132, 108, '100%') @('100%')
    $r.Controls.Add((New-Tarjeta '' {
        param($g, $c)
        $d = Get-DiscoActual
        $estado = 'No disponible'; $texto = 'Leyendo los discos…'; $resumen = 'La primera lectura puede tardar unos segundos.'; $vida = $null
        if ($d) { $estado = $d.Evaluacion.Estado; $texto = $estado; $resumen = $d.Evaluacion.Resumen; $vida = $d.Lectura.Vida }
        elseif ($UI.Leido) { $texto = 'Sin datos'; $resumen = 'No se pudo leer ningún disco. Abajo está el motivo.' }
        $color = $UI.Tema.Estados[$estado]
        # Anillo: arco lleno según la vida restante, o completo si el disco no la informa.
        $pista = New-Lapiz $UI.Tema.Pista 9; $g.DrawEllipse($pista, [single]24, [single]18, [single]84, [single]84); $pista.Dispose()
        $arco = 360
        if ($null -ne $vida) { $arco = [Math]::Max(4, 3.6 * $vida) }
        $l = New-Lapiz $color 9; $g.DrawArc($l, [single]24, [single]18, [single]84, [single]84, [single]-90, [single]$arco); $l.Dispose()
        $s = New-Lapiz $color 6
        switch ($estado) {
            'Bueno' { $g.DrawLines($s, (New-Puntos @(50, 61, 62, 73, 83, 48))) }
            'Malo' { $g.DrawLines($s, (New-Puntos @(53, 47, 79, 73))); $g.DrawLines($s, (New-Puntos @(79, 47, 53, 73))) }
            'Precaución' { $g.DrawLines($s, (New-Puntos @(66, 40, 66, 64))); $g.DrawLines($s, (New-Puntos @(66, 78, 66, 79))) }
            default { $g.DrawLines($s, (New-Puntos @(54, 60, 78, 60))) }
        }
        $s.Dispose()
        Dibujar-Texto $g $texto $UI.Tema.Estado $color 132 18 ($c.ClientSize.Width - 150) 42
        Dibujar-Texto $g $resumen $UI.Tema.Normal $UI.Tema.Texto 134 62 ($c.ClientSize.Width - 152) 46 'Left, WordBreak, EndEllipsis'
    }), 0, 0)

    $m = New-Rejilla @('100%') @('25%', '25%', '25%', '25%')
    $m.Margin = New-Object Windows.Forms.Padding -ArgumentList 0
    $i = 0
    foreach ($x in @('Temperatura', 'Vida restante', 'Horas de encendido', 'Ciclos de encendido')) {
        $t = New-Tarjeta '' {
            param($g, $c)
            $nombre = $c.Tag.Metrica; $valor = '…'; $nota = ''; $color = $UI.Tema.Texto
            $d = Get-DiscoActual
            if ($d) {
                $l = $d.Lectura; $a = $UI.Ajustes
                switch ($nombre) {
                    'Temperatura' {
                        $limite = $a.TempHDD
                        if ($l.EsSSD) { $limite = $a.TempSSD }
                        $valor = Texto-Dato $l.Temperatura '{0} °C'; $nota = "Avisa desde $limite °C"
                        if ($null -ne $l.Temperatura -and $l.Temperatura -ge $limite) { $color = $UI.Tema.Estados['Precaución'] }
                    }
                    'Vida restante' {
                        $valor = Texto-Dato $l.Vida '{0} %'; $nota = 'Según el fabricante'
                        if ($null -eq $l.Vida) { $nota = 'El disco no la informa' }
                        elseif ($l.Vida -le $a.Vida) { $color = $UI.Tema.Estados['Precaución'] }
                    }
                    'Horas de encendido' {
                        $valor = Texto-Dato $l.Horas '{0:N0} h'
                        if ($null -ne $l.Horas) { $nota = 'Unos {0:N0} días en total' -f ($l.Horas / 24) }
                    }
                    default { $valor = Texto-Dato $l.Encendidos '{0:N0}'; $nota = 'Veces que se encendió' }
                }
            }
            $fuente = $UI.Tema.Dato
            if ($valor -eq $ND) { $fuente = $UI.Tema.Titulo; $color = $UI.Tema.Suave; $valor = 'No disponible' }
            Dibujar-Texto $g $nombre $UI.Tema.Pequena $UI.Tema.Suave 16 10 ($c.ClientSize.Width - 24) 20
            Dibujar-Texto $g $valor $fuente $color 14 29 ($c.ClientSize.Width - 20) 38 'Left, VerticalCenter, EndEllipsis'
            Dibujar-Texto $g $nota $UI.Tema.Pequena $UI.Tema.Suave 16 69 ($c.ClientSize.Width - 24) 20
        }
        $t.Tag.Metrica = $x; $t.AccessibleName = $x
        $m.Controls.Add($t, $i, 0); $i++
    }
    $r.Controls.Add($m, 0, 1)

    $b = New-Rejilla @('100%') @('56%', '44%')
    $b.Margin = New-Object Windows.Forms.Padding -ArgumentList 0
    $avisos = New-Tarjeta 'Qué significa' $null
    $avisos.Padding = New-Object Windows.Forms.Padding -ArgumentList 16, 42, 12, 12
    $UI.Avisos = New-Object Windows.Forms.RichTextBox
    $UI.Avisos.Dock = 'Fill'; $UI.Avisos.ReadOnly = $true; $UI.Avisos.BorderStyle = 'None'; $UI.Avisos.BackColor = $UI.Tema.Tarjeta
    $UI.Avisos.Font = $UI.Tema.Normal; $UI.Avisos.ForeColor = $UI.Tema.Texto; $UI.Avisos.AccessibleName = 'Explicación del estado'
    $avisos.Controls.Add($UI.Avisos)
    $b.Controls.Add($avisos, 0, 0)

    $ficha = New-Tarjeta 'Ficha del disco' {
        param($g, $c)
        $d = Get-DiscoActual
        if (-not $d) { return }
        $datos = Get-DatosInforme $d.Lectura
        $filas = [ordered]@{}
        foreach ($k in 'Modelo', 'Firmware', 'Capacidad', 'Interfaz', 'Unidades', 'Giro') { $filas[$k] = $datos[$k] }
        $serie = Texto-Dato $d.Lectura.Serie
        if ($d.Lectura.Serie -and -not $UI.VerSerie.Checked) { $serie = '••••••••' }
        $filas['Número de serie'] = $serie
        $y = 42
        foreach ($k in $filas.Keys) {
            Dibujar-Texto $g $k $UI.Tema.Pequena $UI.Tema.Suave 16 $y 116 21
            Dibujar-Texto $g $filas[$k] $UI.Tema.Normal $UI.Tema.Texto 134 ($y - 1) ($c.ClientSize.Width - 146) 21
            $y += 24
        }
    }
    $UI.VerSerie = New-Object Windows.Forms.CheckBox
    $UI.VerSerie.Text = 'Mostrar el número de serie'; $UI.VerSerie.Font = $UI.Tema.Pequena; $UI.VerSerie.BackColor = $UI.Tema.Tarjeta
    $UI.VerSerie.Dock = 'Bottom'; $UI.VerSerie.Height = 26
    $ficha.Padding = New-Object Windows.Forms.Padding -ArgumentList 16, 0, 8, 6
    $UI.VerSerie.Add_CheckedChanged({ try { $UI.Paginas['Salud'].Refresh() } catch { Avisar-Error $_ 'Al mostrar la serie' } })
    $ficha.Controls.Add($UI.VerSerie)
    $b.Controls.Add($ficha, 1, 0)
    $r.Controls.Add($b, 0, 2)
    return $r
}

function Mostrar-Avisos {
    $t = $UI.Avisos; $t.Clear()
    $poner = { param($Texto, $Fuente, $Color) $t.SelectionStart = $t.TextLength; $t.SelectionFont = $Fuente; $t.SelectionColor = $Color; $t.AppendText($Texto) }
    foreach ($e in $UI.ErroresLectura) { & $poner "$e`n`n" $UI.Tema.Normal $UI.Tema.Estados['Malo'] }
    $d = Get-DiscoActual
    if (-not $d) { return }
    foreach ($a in $d.Evaluacion.Alertas) {
        $color = $UI.Tema.Estados['Precaución']
        if ($a.Nivel -eq 'Malo') { $color = $UI.Tema.Estados['Malo'] }
        & $poner "$($a.Titulo)`n" $UI.Tema.Negrita $color
        & $poner "$($a.Explica)`n`n" $UI.Tema.Normal $UI.Tema.Texto
    }
    if (@($d.Evaluacion.Alertas).Count -eq 0) {
        if ($d.Evaluacion.Estado -eq 'Bueno') {
            & $poner "Sin avisos`n" $UI.Tema.Negrita $UI.Tema.Estados['Bueno']
            & $poner "El fabricante no marca ningún límite superado y no hay zonas dañadas. Un disco puede fallar sin avisar, así que guarda siempre una copia de lo importante.`n`n" $UI.Tema.Normal $UI.Tema.Texto
        } else {
            & $poner "Faltan datos del disco`n" $UI.Tema.Negrita $UI.Tema.Suave
            & $poner "$($d.Evaluacion.Resumen)`n`n" $UI.Tema.Normal $UI.Tema.Texto
        }
    }
    foreach ($n in $d.Lectura.Notas) { & $poner "$n`n`n" $UI.Tema.Pequena $UI.Tema.Suave }
    $t.SelectionStart = 0; $t.ScrollToCaret()
}

# ---------------------------------------------------------- Página: S.M.A.R.T.

function New-PaginaSmart {
    $r = New-Rejilla @('100%', 92) @('100%')
    $c = New-Tarjeta 'Tabla S.M.A.R.T.' $null
    $c.Padding = New-Object Windows.Forms.Padding -ArgumentList 12, 42, 12, 12
    $UI.TablaSmart = New-Tabla @(@('ID', 32, $false), @('Nombre', 170, $false), @('Actual', 45, $true), @('Peor', 45, $true), @('Umbral', 48, $true), @('Valor en bruto', 95, $true), @('Hexadecimal', 85, $true))
    $UI.TablaSmart.AccessibleName = 'Tabla S.M.A.R.T.'
    $UI.TablaSmart.Add_SelectionChanged({ try { $UI.ExplicaSmart.Refresh() } catch { Avisar-Error $_ 'Al elegir un atributo' } })
    $c.Controls.Add($UI.TablaSmart)
    $r.Controls.Add($c, 0, 0)
    $UI.ExplicaSmart = New-Tarjeta '' {
        param($g, $c)
        $titulo = 'Elige una fila para ver qué significa'; $texto = 'En "Actual", cuanto más alto mejor: si baja hasta el umbral, el fabricante da el disco por gastado o averiado.'
        $d = Get-DiscoActual
        if ($d -and $d.Lectura.Atributos.Count -eq 0) { $titulo = 'Tabla no disponible'; $texto = @($d.Lectura.Notas) -join ' ' }
        elseif ($d -and $UI.TablaSmart.CurrentRow -and $UI.TablaSmart.CurrentRow.Index -lt $d.Lectura.Atributos.Count) {
            $x = $d.Lectura.Atributos[$UI.TablaSmart.CurrentRow.Index]; $titulo = $x.Nombre; $texto = $x.Explica
        }
        Dibujar-Texto $g $titulo $UI.Tema.Negrita $UI.Tema.Texto 16 10 ($c.ClientSize.Width - 32) 22
        Dibujar-Texto $g $texto $UI.Tema.Normal $UI.Tema.Suave 16 32 ($c.ClientSize.Width - 32) 44 'Left, WordBreak, EndEllipsis'
    }
    $r.Controls.Add($UI.ExplicaSmart, 0, 1)
    return $r
}

function Mostrar-Smart {
    $t = $UI.TablaSmart; $t.Rows.Clear()
    $d = Get-DiscoActual
    if (-not $d) { return }
    $marcar = @(5, 197, 198)
    foreach ($x in $d.Lectura.Atributos) {
        $i = $t.Rows.Add([object[]]@((Texto-Id $x), $x.Nombre, (Texto-Celda $x.Actual), (Texto-Celda $x.Peor), (Texto-Celda $x.Umbral), (Texto-Dato $x.Bruto), (Texto-Dato $x.Hex)))
        $enLimite = $null -ne $x.Umbral -and $x.Umbral -gt 0 -and $null -ne $x.Actual -and $x.Actual -le $x.Umbral
        if ($enLimite -and $x.Id -ne 190 -and $x.Id -ne 194) { $t.Rows[$i].DefaultCellStyle.ForeColor = $UI.Tema.Estados['Malo'] }
        elseif ($marcar -contains $x.Id -and $x.Bruto -gt 0) { $t.Rows[$i].DefaultCellStyle.ForeColor = $UI.Tema.Estados['Precaución'] }
    }
}

# ----------------------------------------------------------- Página: Velocidad

function New-PaginaVelocidad {
    $r = New-Rejilla @(238, '100%') @('100%')
    $c = New-Tarjeta 'Prueba de velocidad' $null
    $c.Padding = New-Object Windows.Forms.Padding -ArgumentList 16, 44, 12, 10
    $dentro = New-Rejilla @('100%', 42) @(166, '100%')
    $dentro.BackColor = $UI.Tema.Tarjeta
    $fila = New-Fila; $fila.Margin = New-Object Windows.Forms.Padding -ArgumentList 0
    $UI.VUnidad = New-Lista @() 200
    $UI.VTamano = New-Lista @('16 MiB', '64 MiB', '128 MiB', '256 MiB', '512 MiB', '1024 MiB', '2048 MiB', '4096 MiB') 100; $UI.VTamano.SelectedIndex = 3
    $UI.VPasadas = New-Numero 3 1 9
    $UI.VPerfil = New-Lista @($PulsoPerfiles.Keys) 140
    $UI.VDatos = New-Lista @('Aleatorios', 'Ceros') 110
    $UI.VMedida = New-Lista @('MB/s', 'GB/s', 'IOPS', 'Latencia (µs)') 120
    $UI.VMixta = New-Object Windows.Forms.CheckBox
    $UI.VMixta.Text = '70 % lectura'; $UI.VMixta.Font = $UI.Tema.Normal; $UI.VMixta.Width = 120
    Add-Campo $fila 'Unidad' $UI.VUnidad; Add-Campo $fila 'Tamaño' $UI.VTamano; Add-Campo $fila 'Pasadas' $UI.VPasadas
    Add-Campo $fila 'Pruebas' $UI.VPerfil; Add-Campo $fila 'Datos' $UI.VDatos; Add-Campo $fila 'Añadir mixta' $UI.VMixta; Add-Campo $fila 'Ver en' $UI.VMedida
    $dentro.Controls.Add($fila, 0, 0); $dentro.SetColumnSpan($fila, 2)
    $UI.VBoton = New-Boton 'Empezar prueba' $true
    $UI.VBoton.Add_Click({ try { Pulsar-Velocidad } catch { Avisar-Error $_ 'Prueba de velocidad'; [void](Preguntar "No se pudo hacer la prueba.`n`n$($UI.UltimoError)" 'OK' 'Error') } })
    $dentro.Controls.Add($UI.VBoton, 0, 1)
    $UI.VAvance = New-Object Windows.Forms.Panel
    $UI.VAvance.Dock = 'Fill'; $UI.VAvance.BackColor = $UI.Tema.Tarjeta; $UI.VAvance.AccessibleName = 'Avance de la prueba'
    Suavizar $UI.VAvance
    $UI.VAvance.Add_Paint({
        try {
            $g = $_.Graphics; $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
            $w = $this.ClientSize.Width - 12
            Dibujar-Texto $g $UI.VTexto $UI.Tema.Pequena $UI.Tema.Suave 0 0 $w 20
            Dibujar-Caja $g 2 24 $w 7 3 $UI.Tema.Pista $null
            if ($UI.VProgreso -gt 0) { Dibujar-Caja $g 2 24 ($w * $UI.VProgreso / 100) 7 3 $UI.Tema.Acento $null }
        } catch { Avisar-Error $_ 'Al dibujar el avance' }
    })
    $dentro.Controls.Add($UI.VAvance, 1, 1)
    $c.Controls.Add($dentro)
    $r.Controls.Add($c, 0, 0)

    $UI.VResultados = New-Tarjeta 'Resultados' {
        param($g, $c)
        $medidas = @($UI.VMedidas); $unidad = "$($UI.VMedida.SelectedItem)"
        if ($medidas.Count -eq 0) {
            Dibujar-Texto $g 'Aún no hay medidas de esta sesión. Los resultados solo son comparables con otras pruebas de este mismo programa.' $UI.Tema.Normal $UI.Tema.Suave 16 44 ($c.ClientSize.Width - 32) 60 'Left, WordBreak'
            return
        }
        $pie = "Media de las pasadas, en $unidad"
        if ($unidad -eq 'Latencia (µs)') { $pie += ' (menos es mejor)' }
        Dibujar-Texto $g $pie $UI.Tema.Pequena $UI.Tema.Suave 130 15 ($c.ClientSize.Width - 146) 20 'Right, EndEllipsis'
        $nombres = @($medidas | ForEach-Object { $_.Nombre } | Select-Object -Unique)
        $modos = @('L', 'E', 'M' | Where-Object { $m = $_; @($medidas | Where-Object { $_.Modo -eq $m }).Count })
        $valor = { param($x) switch ($unidad) { 'IOPS' { $x.IOPS } 'Latencia (µs)' { $x.Us } default { $x.MBs } } }
        $alto = [Math]::Min(86, ($c.ClientSize.Height - 52) / $nombres.Count)
        $barra = [Math]::Min(22, ($alto - 24) / $modos.Count)
        $y = 44
        # Las barras secuenciales y las aleatorias son de órdenes distintos: cada prueba usa su propia escala.
        foreach ($n in $nombres) {
            Dibujar-Texto $g $n $UI.Tema.Negrita $UI.Tema.Texto 16 $y ($c.ClientSize.Width - 32) 20
            $suyas = @($medidas | Where-Object { $_.Nombre -eq $n })
            $maximo = [Math]::Max(0.001, ($suyas | ForEach-Object { & $valor $_ } | Measure-Object -Maximum).Maximum)
            $yb = $y + 21
            foreach ($m in $suyas) {
                $color = $UI.Tema.Acento
                if ($m.Modo -eq 'E') { $color = $UI.Tema.Escritura } elseif ($m.Modo -eq 'M') { $color = $UI.Tema.Mixta }
                $etiqueta = Texto-Modo $m.Modo
                Dibujar-Texto $g ($etiqueta.Substring(0, 1).ToUpper() + $etiqueta.Substring(1)) $UI.Tema.Pequena $UI.Tema.Suave 16 $yb 70 $barra 'Left, VerticalCenter'
                $w = $c.ClientSize.Width - 86 - 116
                Dibujar-Caja $g 88 ($yb + 3) $w ($barra - 7) 4 $UI.Tema.Pista $null
                Dibujar-Caja $g 88 ($yb + 3) ([Math]::Max(4, $w * (& $valor $m) / $maximo)) ($barra - 7) 4 $color $null
                Dibujar-Texto $g (Texto-Medida $m $unidad) $UI.Tema.Negrita $UI.Tema.Texto ($c.ClientSize.Width - 110) $yb 94 $barra 'Right, VerticalCenter'
                $yb += $barra
            }
            $y += $alto
        }
    }
    $UI.VMedida.Add_SelectedIndexChanged({ try { $UI.VResultados.Refresh() } catch { Avisar-Error $_ 'Al cambiar la medida' } })
    $r.Controls.Add($UI.VResultados, 0, 1)
    return $r
}

function Poner-Avance($Texto, $Progreso) { $UI.VTexto = $Texto; $UI.VProgreso = $Progreso; $UI.VAvance.Refresh() }

function Mostrar-Unidades {
    $antes = "$($UI.VUnidad.SelectedItem)"
    $UI.VUnidad.Items.Clear(); $UI.Unidades = @(Get-Unidades)
    foreach ($u in $UI.Unidades) { [void]$UI.VUnidad.Items.Add(('{0}  ({1:N1} GiB libres)' -f $u.Name.Substring(0, 2), ($u.AvailableFreeSpace / 1GB))) }
    if ($UI.VUnidad.Items.Count) {
        $UI.VUnidad.SelectedIndex = 0
        for ($i = 0; $i -lt $UI.Unidades.Count; $i++) {
            $n = $UI.Unidades[$i].Name.Substring(0, 2)
            if (($antes -and $antes.StartsWith($n)) -or (-not $antes -and $n -eq $env:SystemDrive)) { $UI.VUnidad.SelectedIndex = $i }
        }
    }
}

function Pulsar-Velocidad {
    if ($UI.Motor) { $UI.Motor.Cancelar(); $UI.VBoton.Enabled = $false; Poner-Avance 'Cancelando y borrando el archivo temporal…' $UI.VProgreso; return }
    if ($SinVelocidad) { [void](Preguntar 'En modo simulación no se hace la prueba, porque escribe un archivo temporal. Pasa a modo real en el optimizador y vuelve a abrir esta ventana.'); return }
    if ($UI.Lectura) { [void](Preguntar 'Espera a que termine la lectura de los discos.'); return }
    if ($UI.VUnidad.SelectedIndex -lt 0) { throw 'No hay ninguna unidad disponible.' }
    $u = $UI.Unidades[$UI.VUnidad.SelectedIndex]
    $letra = $u.Name.Substring(0, 1)
    $tam = [int64]("$($UI.VTamano.SelectedItem)" -replace '\D', '') * 1MB
    $pasadas = [int]$UI.VPasadas.Value; $perfil = "$($UI.VPerfil.SelectedItem)"; $mixta = [bool]$UI.VMixta.Checked
    $motivo = Test-Espacio $u.AvailableFreeSpace $tam $u.DriveFormat
    if ($motivo) { [void](Preguntar $motivo 'OK' 'Warning'); return }
    $maximo = Get-EscrituraMaxima $tam $pasadas $PulsoPerfiles[$perfil].Count $mixta
    $texto = "Esta prueba SÍ escribe en ${letra}:, solo en un archivo temporal propio que se borra al terminar.`n`nArchivo: {0:N0} MiB en {1}`nEscritura total: {2:N1} GiB como máximo`n`nRepetirla muchas veces gasta un poco el SSD. Cierra otros programas para medir bien.`n`n¿Empezar?" -f ($tam / 1MB), (Get-CarpetaPrueba $letra), ($maximo / 1GB)
    if ((Preguntar $texto 'YesNo' 'Warning') -ne 'Yes') { return }
    $motor = New-Motor $letra $tam $pasadas $perfil ("$($UI.VDatos.SelectedItem)" -eq 'Ceros') $mixta
    $UI.VContexto = @{ Letra = $letra; Ajuste = "${letra}:, $($UI.VTamano.SelectedItem), $pasadas pasadas, datos $("$($UI.VDatos.SelectedItem)".ToLower())" }
    $UI.VMedidas = @(); $UI.VResultados.Refresh()
    Anotar-Pulso 'INICIO' "prueba de velocidad en $($UI.VContexto.Ajuste)"
    $motor.Iniciar()
    $UI.Motor = $motor; $UI.VBoton.Text = 'Cancelar'
}

function Seguir-Velocidad {
    $m = $UI.Motor
    $estado = $m.Estado
    if ($estado -eq 'en curso') { if ($UI.VBoton.Enabled) { Poner-Avance $m.Paso $m.Progreso }; return }
    $UI.Motor = $null; $UI.VBoton.Text = 'Empezar prueba'; $UI.VBoton.Enabled = $true
    $carpeta = Split-Path -Parent $m.Ruta
    $restos = @(Borrar-Restos $carpeta)
    $borrado = 'El archivo temporal se borró.'
    if (-not $m.ArchivoBorrado -and (Test-Path -LiteralPath $m.Ruta)) { $borrado = "ATENCIÓN: no se pudo borrar $($m.Ruta). Bórralo a mano." }
    $contexto = $UI.VContexto
    if ($estado -eq 'terminado') {
        $registro = New-RegistroVelocidad '' '' $m.Resultados $contexto.Ajuste
        $UI.VMedidas = @($registro.Medidas)
        $d = @($UI.Discos | Where-Object { $_.Lectura.Letras -contains $contexto.Letra })
        $extra = ''
        if ($d.Count -eq 1) {
            $registro.Disco = $d[0].Lectura.Huella; $registro.Modelo = $d[0].Lectura.Modelo
            Guardar-Historial $registro; $UI.Historial = @(Leer-Historial)
        } else { $extra = ' No se guardó en el historial porque no se sabe a qué disco pertenece la unidad.' }
        Poner-Avance "Prueba terminada en $($contexto.Letra):. $borrado$extra" 100
        Anotar-Pulso 'HECHO' "prueba de velocidad en $($contexto.Ajuste). $borrado"
        Mostrar-Historial
    } elseif ($estado -eq 'cancelado') {
        Poner-Avance "Prueba cancelada; no hay resultados. $borrado" 0
        Anotar-Pulso 'CANCELADO' "prueba de velocidad. $borrado"
    } else {
        Poner-Avance "La prueba FALLÓ: $($m.Error) $borrado" 0
        Anotar-Pulso 'ERROR' "prueba de velocidad: $($m.Error) $borrado"
        if (-not $UI.Cerrar) { [void](Preguntar "La prueba falló y no hay resultados.`n`n$($m.Error)`n`n$borrado" 'OK' 'Error') }
    }
    $UI.VResultados.Refresh(); Mostrar-Unidades
}

# ----------------------------------------------------------- Página: Historial

$PulsoSeries = [ordered]@{
    'Temperatura (°C)' = { param($r) if ($r.Clase -eq 'salud') { $r.Temperatura } }
    'Vida restante (%)' = { param($r) if ($r.Clase -eq 'salud') { $r.Vida } }
    'Sectores reasignados' = { param($r) if ($r.Clase -eq 'salud') { $r.Reasignados } }
    'Sectores pendientes' = { param($r) if ($r.Clase -eq 'salud') { $r.Pendientes } }
    'Lectura secuencial (MB/s)' = { param($r) Get-Medida $r '^Secuencial 1 MiB' 'L' }
    'Escritura secuencial (MB/s)' = { param($r) Get-Medida $r '^Secuencial 1 MiB' 'E' }
    'Lectura aleatoria 4K, cola 1 (MB/s)' = { param($r) Get-Medida $r '^Aleatoria 4 KiB, cola 1$' 'L' }
    'Escritura aleatoria 4K, cola 1 (MB/s)' = { param($r) Get-Medida $r '^Aleatoria 4 KiB, cola 1$' 'E' }
}

function Get-Medida($R, $Patron, $Modo) {
    if ($R.Clase -ne 'velocidad') { return }
    $m = @($R.Medidas | Where-Object { $_.Nombre -match $Patron -and $_.Modo -eq $Modo })
    if ($m.Count) { $m[0].MBs }
}

function Get-Serie($Historial, $Huella, $Nombre) {
    $f = $PulsoSeries[$Nombre]
    foreach ($r in @($Historial | Where-Object { $_.Disco -eq $Huella })) {
        $v = & $f $r
        if ($null -ne $v) { [pscustomobject]@{ Fecha = "$($r.Fecha)"; Valor = [double]$v } }
    }
}

function New-PaginaHistorial {
    $r = New-Rejilla @('52%', '48%', 118) @('100%')
    $c = New-Tarjeta 'Evolución' {
        param($g, $c)
        $w = $c.ClientSize.Width; $h = $c.ClientSize.Height
        $p = @($UI.HPuntos)
        if ($p.Count -eq 0) { Dibujar-Texto $g 'Todavía no hay datos de esto para el disco elegido.' $UI.Tema.Normal $UI.Tema.Suave 16 60 ($w - 32) 24; return }
        $min = ($p | Measure-Object Valor -Minimum).Minimum; $max = ($p | Measure-Object Valor -Maximum).Maximum
        $aire = [Math]::Max(1, ($max - $min) * 0.15); $max += $aire; $min = [Math]::Max(0, $min - $aire)
        $x0 = 64; $x1 = $w - 24; $y0 = 56; $y1 = $h - 34
        $linea = New-Object Drawing.Pen -ArgumentList $UI.Tema.Pista, ([single]1)
        foreach ($k in 0, 1, 2) {
            $y = $y0 + ($y1 - $y0) * $k / 2
            $g.DrawLine($linea, [single]$x0, [single]$y, [single]$x1, [single]$y)
            Dibujar-Texto $g ('{0:N0}' -f ($max - ($max - $min) * $k / 2)) $UI.Tema.Pequena $UI.Tema.Suave 4 ($y - 9) 54 18 'Right, VerticalCenter'
        }
        $linea.Dispose()
        $xy = New-Object System.Collections.Generic.List[double]
        for ($i = 0; $i -lt $p.Count; $i++) {
            $fx = 0.5
            if ($p.Count -gt 1) { $fx = $i / ($p.Count - 1) }
            $xy.Add($x0 + 6 + ($x1 - $x0 - 12) * $fx); $xy.Add($y1 - ($y1 - $y0) * ($p[$i].Valor - $min) / ($max - $min))
        }
        if ($p.Count -gt 1) { $l = New-Lapiz $UI.Tema.Acento 2.5; $g.DrawLines($l, (New-Puntos $xy.ToArray())); $l.Dispose() }
        if ($p.Count -le 60) {
            $b = New-Object Drawing.SolidBrush -ArgumentList $UI.Tema.Acento
            for ($i = 0; $i -lt $xy.Count; $i += 2) { $g.FillEllipse($b, [single]($xy[$i] - 3.5), [single]($xy[$i + 1] - 3.5), [single]7, [single]7) }
            $b.Dispose()
        }
        Dibujar-Texto $g $p[0].Fecha $UI.Tema.Pequena $UI.Tema.Suave $x0 ($h - 28) 150 18
        if ($p.Count -gt 1) { Dibujar-Texto $g $p[-1].Fecha $UI.Tema.Pequena $UI.Tema.Suave ($x1 - 150) ($h - 28) 150 18 'Right' }
    }
    $UI.HSerie = New-Lista @($PulsoSeries.Keys) 270
    $UI.HSerie.Location = New-Object Drawing.Point -ArgumentList 120, 11
    $UI.HSerie.AccessibleName = 'Qué ver en la gráfica'
    $UI.HSerie.Add_SelectedIndexChanged({ try { Mostrar-Historial } catch { Avisar-Error $_ 'Al cambiar la gráfica' } })
    $c.Controls.Add($UI.HSerie)
    $UI.HGrafica = $c
    $r.Controls.Add($c, 0, 0)

    $t = New-Tarjeta 'Registros' $null
    $t.Padding = New-Object Windows.Forms.Padding -ArgumentList 12, 40, 12, 10
    $UI.HTabla = New-Tabla @(@('Fecha', 40, $false), @('Tipo', 28, $false), @('Resultado', 180, $false))
    $UI.HTabla.AccessibleName = 'Registros del historial'
    $t.Controls.Add($UI.HTabla)
    $r.Controls.Add($t, 0, 1)

    $a = New-Tarjeta 'Cuándo avisar' $null
    $a.Padding = New-Object Windows.Forms.Padding -ArgumentList 16, 40, 8, 4
    $f = New-Fila
    $UI.ATempSSD = New-Numero $UI.Ajustes.TempSSD 30 100; $UI.ATempHDD = New-Numero $UI.Ajustes.TempHDD 30 100
    $UI.ASectores = New-Numero $UI.Ajustes.Sectores 1 1000; $UI.AVida = New-Numero $UI.Ajustes.Vida 1 99
    foreach ($n in $UI.ATempSSD, $UI.ATempHDD, $UI.ASectores, $UI.AVida) { $n.Width = 96 }
    Add-Campo $f 'SSD (°C)' $UI.ATempSSD; Add-Campo $f 'Mecánico (°C)' $UI.ATempHDD
    Add-Campo $f 'Sectores' $UI.ASectores; Add-Campo $f 'Vida (%)' $UI.AVida
    $b = New-Boton 'Guardar avisos' $false
    $b.Height = 28
    $b.Add_Click({ try { Guardar-Avisos } catch { Avisar-Error $_ 'Al guardar los avisos' } })
    Add-Campo $f '' $b
    $a.Controls.Add($f)
    $r.Controls.Add($a, 0, 2)
    return $r
}

function Guardar-Avisos {
    $n = [pscustomobject]@{ TempSSD = [int]$UI.ATempSSD.Value; TempHDD = [int]$UI.ATempHDD.Value; Sectores = [int]$UI.ASectores.Value; Vida = [int]$UI.AVida.Value }
    if (-not (Test-Path -LiteralPath $PulsoCarpeta)) { New-Item -ItemType Directory -Path $PulsoCarpeta -Force | Out-Null }
    Set-Content -LiteralPath $PulsoAjustes -Value ($n | ConvertTo-Json) -Encoding UTF8
    $UI.Ajustes = $n
    foreach ($d in $UI.Discos) { $d.Evaluacion = Unir-Cambios (Get-EstadoDisco $d.Lectura $n) $UI.Cambios[$d.Lectura.Huella] }
    Mostrar-Todo
    $UI.Estado.Text = 'Avisos guardados.'
}

function Mostrar-Historial {
    $d = Get-DiscoActual
    $UI.HTabla.Rows.Clear(); $UI.HPuntos = @()
    if ($d) {
        $UI.HPuntos = @(Get-Serie $UI.Historial $d.Lectura.Huella "$($UI.HSerie.SelectedItem)" | Select-Object -Last 200)
        $propios = @($UI.Historial | Where-Object { $_.Disco -eq $d.Lectura.Huella } | Select-Object -Last 100)
        [array]::Reverse($propios)
        foreach ($r in $propios) {
            if ($r.Clase -eq 'salud') { $tipo = 'Salud'; $texto = "$($r.Estado). $(Texto-Dato $r.Temperatura '{0} °C'), vida $(Texto-Dato $r.Vida '{0} %'), reasignados $(Texto-Dato $r.Reasignados), pendientes $(Texto-Dato $r.Pendientes)" }
            else {
                $tipo = 'Velocidad'; $m = @($r.Medidas)
                $texto = "$($r.Ajuste): " + ((@($m | Select-Object -First 2) | ForEach-Object { '{0} {1:N0} MB/s' -f (Texto-Modo $_.Modo), $_.MBs }) -join ', ')
            }
            [void]$UI.HTabla.Rows.Add([object[]]@("$($r.Fecha)", $tipo, $texto))
        }
    }
    $UI.HGrafica.Refresh()
}

# --------------------------------------------------------------- Lectura y cuadro

function Iniciar-Lectura {
    # En otro hilo: consultar los discos puede tardar y la ventana no debe congelarse.
    if ($UI.Lectura -or $UI.Motor) { return }
    $ps = [powershell]::Create()
    [void]$ps.AddScript({
        param($Ruta, $Primera)
        . $Ruta -SoloFunciones
        Cargar-Nativo
        $restos = @()
        if ($Primera) { $restos = @(Get-Unidades | ForEach-Object { Borrar-Restos (Get-CarpetaPrueba $_.Name.Substring(0, 1)) }) }
        [pscustomobject]@{ Restos = $restos; Lecturas = @(Leer-Discos) }
    }.ToString()).AddArgument($PulsoRuta).AddArgument(-not $UI.Leido)
    $UI.Lectura = @{ Ps = $ps; Espera = $ps.BeginInvoke() }
    $UI.Estado.Text = 'Leyendo los discos…'; $UI.Actualizar.Enabled = $false
}

function Terminar-Lectura {
    $l = $UI.Lectura; $UI.Lectura = $null; $UI.Actualizar.Enabled = $true; $UI.Proxima = (Get-Date).AddMinutes(5)
    $UI.ErroresLectura = @()
    try {
        $r = @($l.Ps.EndInvoke($l.Espera))
        if ($r.Count -eq 0) { throw 'La lectura terminó sin datos.' }
        foreach ($t in $r[-1].Restos) { Anotar-Pulso 'LIMPIEZA' $t; $UI.ErroresLectura += $t }
        Aplicar-Lecturas @($r[-1].Lecturas)
    } catch {
        $UI.Leido = $true
        $UI.ErroresLectura += "No se pudieron leer los discos: $($_.Exception.GetBaseException().Message)"
        Avisar-Error $_ 'Al leer los discos'
        Mostrar-Todo
    } finally { $l.Ps.Dispose() }
}

function Aplicar-Lecturas($Lecturas) {
    $UI.Leido = $true
    $elegido = Get-DiscoActual
    $UI.Historial = @(Leer-Historial)
    $graves = @()
    $discos = New-Object System.Collections.Generic.List[object]
    foreach ($l in $Lecturas) {
        $nuevos = @(Get-Cambios $l $UI.Historial)
        $previos = @($UI.Cambios[$l.Huella] | Where-Object { $_ })
        $ineditos = @($nuevos | Where-Object { $t = $_.Titulo; -not @($previos | Where-Object { $_.Titulo -eq $t }).Count })
        # El calor se olvida cuando pasa; los sectores que aumentaron se siguen mostrando.
        $UI.Cambios[$l.Huella] = @($previos | Where-Object { $_.Nivel -ne 'Aviso' }) + @($nuevos | Where-Object { $_.Nivel -eq 'Aviso' }) + @($ineditos | Where-Object { $_.Nivel -ne 'Aviso' })
        foreach ($x in $ineditos) { $graves += [pscustomobject]@{ Disco = $l.Modelo; Alerta = $x } }
        $e = Unir-Cambios (Get-EstadoDisco $l $UI.Ajustes) $UI.Cambios[$l.Huella]
        $discos.Add([pscustomobject]@{ Lectura = $l; Evaluacion = $e })
        $reg = New-RegistroSalud $l $e.Estado
        if (Test-GuardarSalud $reg $UI.Historial) { Guardar-Historial $reg; $UI.Historial = @($UI.Historial) + $reg }
    }
    $UI.Discos = $discos.ToArray()
    $UI.Cargando = $true
    $UI.Selector.Items.Clear()
    foreach ($d in $UI.Discos) {
        $letras = ($d.Lectura.Letras | ForEach-Object { "${_}:" }) -join ' '
        [void]$UI.Selector.Items.Add("$($d.Lectura.Modelo)  $letras  -  $($d.Evaluacion.Estado)")
    }
    if ($UI.Discos.Count) {
        $UI.Selector.SelectedIndex = 0
        for ($i = 0; $i -lt $UI.Discos.Count; $i++) {
            if ($elegido) { if ($UI.Discos[$i].Lectura.Huella -eq $elegido.Lectura.Huella) { $UI.Selector.SelectedIndex = $i } }
            elseif ("$($UI.Discos[$i].Lectura.Letras | ForEach-Object { "${_}:" })" -match [regex]::Escape("$env:SystemDrive") -and $env:SystemDrive) { $UI.Selector.SelectedIndex = $i }
        }
    } else { $UI.ErroresLectura += 'Windows no informó de ningún disco.' }
    $UI.Cargando = $false
    $UI.Estado.Text = 'Última lectura: {0:HH:mm}. Se repite cada 5 minutos mientras la ventana esté abierta.' -f (Get-Date)
    Mostrar-Todo
    foreach ($x in $graves) {
        try { [Media.SystemSounds]::Exclamation.Play() } catch { }   # sin sonido, el aviso se ve igual
        $UI.Estado.Text = "AVISO en $($x.Disco): $($x.Alerta.Titulo)"
        Anotar-Pulso 'AVISO' "$($x.Disco): $($x.Alerta.Titulo)"
    }
    $serios = @($graves | Where-Object { $_.Alerta.Nivel -ne 'Aviso' })
    if ($serios.Count) { [void](Preguntar ((@($serios | ForEach-Object { "$($_.Disco)`n$($_.Alerta.Titulo)`n$($_.Alerta.Explica)" })) -join "`n`n") 'OK' 'Warning') }
}

function Mostrar-Todo {
    Mostrar-Avisos; Mostrar-Smart; Mostrar-Historial
    $UI.Form.Refresh()
}

function Ir-A($Pagina) {
    foreach ($n in @($UI.Paginas.Keys)) {
        $UI.Paginas[$n].Visible = ($n -eq $Pagina)
        $b = $UI.Menu[$n]
        if ($n -eq $Pagina) { $b.BackColor = $UI.Tema.LateralActivo; $b.ForeColor = [Drawing.Color]::White; $b.Font = $UI.Tema.Negrita }
        else { $b.BackColor = $UI.Tema.Lateral; $b.ForeColor = $UI.Tema.TextoLateral; $b.Font = $UI.Tema.Normal }
    }
    $UI.Pagina = $Pagina
}

function Guardar-Informe {
    if ($UI.Discos.Count -eq 0) { [void](Preguntar 'Todavía no hay datos para guardar.'); return }
    $d = New-Object Windows.Forms.SaveFileDialog
    try {
        $d.Title = 'Guardar informe (sin número de serie)'; $d.Filter = 'Página web (*.html)|*.html|Texto (*.txt)|*.txt'
        $d.FileName = 'Pulso_de_Disco_{0:yyyy-MM-dd}' -f (Get-Date); $d.OverwritePrompt = $true
        if ("$($d.ShowDialog($UI.Form))" -ne 'OK') { return }
        Escribir-Informe $d.FileName
        $UI.Estado.Text = "Informe guardado en $($d.FileName)"
    } finally { $d.Dispose() }
}

function Escribir-Informe($Ruta) {
    if ($Ruta -match '\.html?$') { $texto = New-InformeHtml $UI.Discos $UI.Historial } else { $texto = New-InformeTexto $UI.Discos $UI.Historial }
    [IO.File]::WriteAllText($Ruta, $texto, (New-Object Text.UTF8Encoding($true)))
}

function Latido {
    # Se ejecuta cada 250 ms en el hilo de la ventana.
    if ($UI.EnLatido) { return }
    $UI.EnLatido = $true
    try {
        if ($UI.Lectura -and $UI.Lectura.Espera.IsCompleted) { Terminar-Lectura }
        if ($UI.Motor) { Seguir-Velocidad }
        elseif ($UI.Cerrar) { $UI.Reloj.Stop(); $UI.Form.Close() }
        elseif (-not $UI.Lectura -and $UI.Proxima -and (Get-Date) -ge $UI.Proxima) { Iniciar-Lectura }
    } catch { Avisar-Error $_ 'En segundo plano' }
    finally { $UI.EnLatido = $false }
}

function New-Lateral($Marca, $Paginas, $BotonInferior) {
    # Barra lateral con la marca, las páginas y un botón abajo.
    $tema = $UI.Tema
    $lado = New-Object Windows.Forms.Panel
    $lado.Dock = 'Left'; $lado.Width = 200; $lado.BackColor = $tema.Lateral
    $cabeza = New-Object Windows.Forms.Panel
    $cabeza.Dock = 'Top'; $cabeza.Height = 104; $cabeza.BackColor = $tema.Lateral; $cabeza.Tag = $Marca
    Suavizar $cabeza
    $cabeza.Add_Paint({
        try {
            $g = $_.Graphics; $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
            Dibujar-Texto $g $this.Tag $UI.Tema.Marca ([Drawing.Color]::White) 17 18 176 30
            $l = New-Lapiz $UI.Tema.AcentoClaro 2.5
            $g.DrawLines($l, (New-Puntos @(21, 70, 62, 70, 70, 58, 82, 84, 93, 52, 102, 70, 178, 70)))
            $l.Dispose()
        } catch { Avisar-Error $_ 'Al dibujar la marca' }
    })
    $menu = New-Object Windows.Forms.FlowLayoutPanel
    $menu.Dock = 'Fill'; $menu.FlowDirection = 'TopDown'; $menu.WrapContents = $false; $menu.BackColor = $tema.Lateral
    $menu.Padding = New-Object Windows.Forms.Padding -ArgumentList 8, 4, 8, 0
    foreach ($n in $Paginas) {
        $b = New-Object Windows.Forms.Button
        $b.Text = $n; $b.Tag = $n; $b.TextAlign = 'MiddleLeft'; $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0
        $b.FlatAppearance.MouseOverBackColor = $tema.LateralActivo; $b.Cursor = [Windows.Forms.Cursors]::Hand
        $b.Size = New-Object Drawing.Size -ArgumentList 184, 42; $b.Margin = New-Object Windows.Forms.Padding -ArgumentList 0, 0, 0, 4
        $b.Padding = New-Object Windows.Forms.Padding -ArgumentList 10, 0, 0, 0
        $b.Add_Click({ try { Ir-A $this.Tag } catch { Avisar-Error $_ 'Al cambiar de página' } })
        $UI.Menu[$n] = $b
        $menu.Controls.Add($b)
    }
    $BotonInferior.Dock = 'Bottom'; $BotonInferior.Height = 46; $BotonInferior.BackColor = $tema.LateralActivo
    $BotonInferior.ForeColor = [Drawing.Color]::White; $BotonInferior.FlatAppearance.BorderSize = 0
    $lado.Controls.Add($menu); $lado.Controls.Add($cabeza); $lado.Controls.Add($BotonInferior)   # el último se acopla primero
    return $lado
}

function New-Ventana {
    Cargar-Ventanas
    $script:UI = @{
        Tema = (New-Tema); Ajustes = (Get-AjustesPulso); Discos = @(); Historial = @(); Cambios = @{}; ErroresLectura = @(); UltimoError = ''
        Paginas = [ordered]@{}; Menu = @{}; Unidades = @(); VMedidas = @(); VTexto = 'Elige las opciones y pulsa Empezar. Se avisa antes de escribir.'; VProgreso = 0; HPuntos = @()
        Motor = $null; Lectura = $null; Leido = $false; Cargando = $false; Cerrar = $false; EnLatido = $false; Proxima = $null; Estado = $null
    }
    $tema = $UI.Tema
    $f = New-Object Windows.Forms.Form
    $UI.Form = $f
    $f.Text = 'Pulso de Disco'; $f.BackColor = $tema.Fondo; $f.Font = $tema.Normal; $f.StartPosition = 'CenterScreen'
    $f.AutoScaleMode = 'None'; $f.Size = New-Object Drawing.Size -ArgumentList 1080, 720; $f.MinimumSize = New-Object Drawing.Size -ArgumentList 960, 690

    $centro = New-Object Windows.Forms.Panel
    $centro.Dock = 'Fill'; $centro.Padding = New-Object Windows.Forms.Padding -ArgumentList 12, 0, 12, 0

    $informe = New-Boton 'Guardar informe' $false
    $informe.Add_Click({ try { Guardar-Informe } catch { Avisar-Error $_ 'Al guardar el informe'; [void](Preguntar "No se guardó el informe.`n`n$($UI.UltimoError)" 'OK' 'Error') } })
    $lado = New-Lateral 'Pulso de Disco' @('Salud', 'S.M.A.R.T.', 'Velocidad', 'Historial') $informe

    # Cabecera: disco elegido y actualizar
    $arriba = New-Rejilla @('100%') @('100%', 130)
    $arriba.Dock = 'Top'; $arriba.Height = 56; $arriba.Padding = New-Object Windows.Forms.Padding -ArgumentList 4, 10, 2, 4
    $UI.Selector = New-Lista @() 300
    $UI.Selector.Dock = 'Fill'; $UI.Selector.Font = $tema.Titulo; $UI.Selector.AccessibleName = 'Disco'
    $UI.Selector.Add_SelectedIndexChanged({ try { if (-not $UI.Cargando) { Mostrar-Todo } } catch { Avisar-Error $_ 'Al cambiar de disco' } })
    $UI.Actualizar = New-Boton 'Actualizar' $false
    $UI.Actualizar.Dock = 'Fill'
    $UI.Actualizar.Add_Click({ try { Iniciar-Lectura } catch { Avisar-Error $_ 'Al actualizar' } })
    $arriba.Controls.Add($UI.Selector, 0, 0); $arriba.Controls.Add($UI.Actualizar, 1, 0)

    $UI.Estado = New-Object Windows.Forms.Label
    $UI.Estado.Dock = 'Bottom'; $UI.Estado.Height = 28; $UI.Estado.Font = $tema.Pequena; $UI.Estado.ForeColor = $tema.Suave
    $UI.Estado.TextAlign = 'MiddleLeft'; $UI.Estado.AutoEllipsis = $true; $UI.Estado.Padding = New-Object Windows.Forms.Padding -ArgumentList 6, 0, 0, 0

    $UI.Paginas['Salud'] = New-PaginaSalud
    $UI.Paginas['S.M.A.R.T.'] = New-PaginaSmart
    $UI.Paginas['Velocidad'] = New-PaginaVelocidad
    $UI.Paginas['Historial'] = New-PaginaHistorial
    foreach ($n in @($UI.Paginas.Keys)) { $centro.Controls.Add($UI.Paginas[$n]) }
    $centro.Controls.Add($arriba); $centro.Controls.Add($UI.Estado)
    $f.Controls.Add($centro); $f.Controls.Add($lado)
    Ir-A 'Salud'
    Mostrar-Unidades
    if ($SinVelocidad) { $UI.VTexto = 'Modo simulación: la prueba está desactivada porque escribe un archivo temporal.' }

    $UI.Reloj = New-Object Windows.Forms.Timer
    $UI.Reloj.Interval = 250
    $UI.Reloj.Add_Tick({ Latido })
    $f.Add_Shown({ try { $UI.Reloj.Start(); Iniciar-Lectura } catch { Avisar-Error $_ 'Al empezar' } })
    $f.Add_FormClosing({
        # Con una prueba en marcha: cancela, borra el archivo y entonces se cierra.
        if ($UI.Motor) {
            $_.Cancel = $true; $UI.Cerrar = $true; $UI.Motor.Cancelar()
            $UI.VBoton.Enabled = $false; $UI.Estado.Text = 'Cancelando la prueba y borrando el archivo temporal antes de cerrar…'
        }
    })
}

if ($SoloFunciones) { return }

try {
    New-Ventana
    [void]$UI.Form.ShowDialog()
    [Environment]::Exit(0)
} catch {
    $m = "No se pudo abrir Pulso de Disco: $($_.Exception.GetBaseException().Message) (línea $($_.InvocationInfo.ScriptLineNumber))"
    try { Anotar-Pulso 'ERROR' $m } catch { }
    try { [void][Windows.Forms.MessageBox]::Show($m, 'Pulso de Disco') } catch { Write-Host $m -ForegroundColor Red; Start-Sleep -Seconds 15 }
    [Environment]::Exit(1)
}
