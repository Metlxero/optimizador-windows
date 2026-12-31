# Pulso de Disco: salud y velocidad de los discos, para Windows 10 y Windows 11.
# La salud y la superficie son de SOLO LECTURA: el disco nunca se abre con permiso de escritura.
# La prueba de velocidad escribe solo en un archivo temporal propio, que se borra al terminar.
# La copia del disco crea una carpeta nueva en otro disco y se niega a empezar si ya hay una imagen.
# Clonar y crear particiones sí cambian discos: están en Clonador.ps1 y piden confirmación.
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
. (Join-Path $PSScriptRoot 'Clonador.ps1')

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
        // El disco se abre con acceso 0 (ni lectura ni escritura de datos): solo se pueden hacer consultas.
        static SafeFileHandle Abrir(int numero)
        {
            SafeFileHandle h = Api.CreateFileW(@"\\.\PhysicalDrive" + numero, 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
            return h;
        }

        public static byte[] SaludNvme(int numero) { return Protocolo(numero, 3, 2, 2, 512); }        // página 02h: salud
        public static byte[] IdentificarNvme(int numero) { return Protocolo(numero, 3, 1, 1, 4096); } // ficha del controlador
        public static byte[] IdentificarAta(int numero) { return Protocolo(numero, 2, 1, 0, 512); }   // IDENTIFY DEVICE

        // Pide a Windows que consulte al disco (IOCTL_STORAGE_QUERY_PROPERTY con datos del protocolo).
        static byte[] Protocolo(int numero, int protocolo, int dato, int valor, int largo)
        {
            using (SafeFileHandle h = Abrir(numero))
            {
                int ultimo = 0;
                foreach (int propiedad in new int[] { 50, 49 })      // dispositivo, adaptador
                {
                    byte[] b = new byte[8 + 40 + largo];
                    Poner(b, 0, propiedad);
                    Poner(b, 8, protocolo);
                    Poner(b, 12, dato);
                    Poner(b, 16, valor);
                    Poner(b, 24, 40);                                // ProtocolDataOffset
                    Poner(b, 28, largo);                             // ProtocolDataLength
                    byte[] s = new byte[b.Length];
                    int n;
                    if (!Api.DeviceIoControl(h, 0x002D1400, b, b.Length, s, s.Length, out n, IntPtr.Zero))
                    {
                        ultimo = Marshal.GetLastWin32Error();
                        continue;
                    }
                    int inicio = 8 + BitConverter.ToInt32(s, 24);
                    if (BitConverter.ToInt32(s, 28) < largo || inicio < 48 || inicio + largo > n) continue;
                    byte[] datos = new byte[largo];
                    Array.Copy(s, inicio, datos, 0, largo);
                    return datos;
                }
                if (ultimo != 0) throw new Win32Exception(ultimo);
                throw new InvalidDataException("La respuesta del disco llegó incompleta.");
            }
        }

        // Propiedades que Windows ya conoce del disco: 4 caché, 6 sectores, 7 cabezal, 8 TRIM.
        public static byte[] Propiedad(int numero, int propiedad)
        {
            using (SafeFileHandle h = Abrir(numero))
            {
                byte[] b = new byte[12];
                Poner(b, 0, propiedad);
                byte[] s = new byte[64];
                int n;
                if (!Api.DeviceIoControl(h, 0x002D1400, b, b.Length, s, s.Length, out n, IntPtr.Zero)) throw new Win32Exception(Marshal.GetLastWin32Error());
                byte[] datos = new byte[n];
                Array.Copy(s, datos, n);
                return datos;
            }
        }

        private static void Poner(byte[] b, int donde, int valor)
        {
            Array.Copy(BitConverter.GetBytes(valor), 0, b, donde, 4);
        }
    }

    public class Zona
    {
        public long Desde;       // posición en el disco, en bytes
        public long Bytes;
        public int Clase;        // 2 lenta, 3 muy lenta o inestable, 4 ilegible
        public double Ms;
        public bool Exacta;      // falso: se conoce el bloque, no el sector
    }

    // Devuelve 0 si la lectura fue bien, o el código de error de Windows.
    public delegate int Lectora(long posicion, int bytes);

    // Lee la superficie del disco. El disco se abre SOLO para leer: aquí no hay ninguna función que escriba en él.
    public class Escaner
    {
        public const int BLOQUE = 1048576;
        public const int MAX_ZONAS = 100;
        const uint LEER = 0x80000000;
        readonly object cierre = new object();
        readonly int numero; readonly bool completa; readonly int celdas;
        readonly List<Zona> zonas = new List<Zona>();
        Lectora lector; SafeFileHandle disco; IntPtr bufer = IntPtr.Zero;
        long tamano; int sector = 512; byte[] mapa = new byte[0];
        volatile bool cancelar; volatile string estado = "nuevo"; volatile string error = "";
        long hechos, total, bien, lentos, inestables, ilegibles; double segundos, peor;

        public Escaner(int numero, bool completa, int celdas) { this.numero = numero; this.completa = completa; this.celdas = celdas; }
        public Escaner(Lectora lector, long tamano, bool completa, int celdas) { this.lector = lector; this.tamano = tamano; this.completa = completa; this.celdas = celdas; }

        public string Estado { get { return estado; } }
        public string Error { get { return error; } }
        public int Sector { get { return sector; } }
        public long Tamano { get { return tamano; } }
        public long Hechos { get { return Interlocked.Read(ref hechos); } }
        public long Total { get { return Interlocked.Read(ref total); } }
        public long Bien { get { return Interlocked.Read(ref bien); } }
        public long Lentos { get { return Interlocked.Read(ref lentos); } }
        public long Inestables { get { return Interlocked.Read(ref inestables); } }
        public long Ilegibles { get { return Interlocked.Read(ref ilegibles); } }
        public double PeorMs { get { lock (cierre) return peor; } }
        public double MBs { get { lock (cierre) return segundos > 0 ? hechos * (double)BLOQUE / 1e6 / segundos : 0; } }
        public byte[] Mapa { get { lock (cierre) return (byte[])mapa.Clone(); } }
        public Zona[] Zonas { get { lock (cierre) return zonas.ToArray(); } }

        public void Cancelar() { cancelar = true; }
        public void Iniciar()
        {
            estado = "en curso";
            Thread t = new Thread(Recorrer);
            t.IsBackground = true; t.Priority = ThreadPriority.BelowNormal;
            t.Start();
        }

        // Errores que significan "esta zona no se puede leer". Cualquier otro detiene la revisión.
        static bool EsZonaMala(int codigo) { return codigo == 23 || codigo == 27 || codigo == 30 || codigo == 1117; }

        void Abrir()
        {
            disco = Api.CreateFileW(@"\\.\PhysicalDrive" + numero, LEER, 3, IntPtr.Zero, 3, 0x20000000, IntPtr.Zero);
            if (disco.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
            byte[] g = new byte[256];
            int n;
            if (!Api.DeviceIoControl(disco, 0x000700A0, null, 0, g, g.Length, out n, IntPtr.Zero)) throw new Win32Exception(Marshal.GetLastWin32Error());
            sector = BitConverter.ToInt32(g, 20);
            tamano = BitConverter.ToInt64(g, 24);
            if (sector < 512 || sector > 65536 || tamano <= 0) throw new InvalidDataException("Windows no informó del tamaño del disco.");
            bufer = Api.VirtualAlloc(IntPtr.Zero, new UIntPtr((uint)BLOQUE + 4096), 0x3000, 4);
            if (bufer == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
            lector = LeerDisco;
        }

        int LeerDisco(long posicion, int bytes)
        {
            IntPtr leidos = IntPtr.Add(bufer, BLOQUE);
            Marshal.WriteInt32(leidos, 0);
            if (!Api.SetFilePointerEx(disco, posicion, IntPtr.Zero, 0)) return Marshal.GetLastWin32Error();
            if (!Api.ReadFile(disco, bufer, (uint)bytes, leidos, IntPtr.Zero)) return Marshal.GetLastWin32Error();
            return Marshal.ReadInt32(leidos) == bytes ? 0 : 38;
        }

        public void Recorrer()
        {
            estado = "en curso";
            string final = "terminado";
            try
            {
                if (lector == null) Abrir();
                long bloques = (tamano + BLOQUE - 1) / BLOQUE;
                long muestras = completa ? bloques : Math.Min(bloques, celdas * 4L);
                lock (cierre) mapa = new byte[(int)Math.Min(celdas, bloques)];
                Interlocked.Exchange(ref total, muestras);
                for (long k = 0; k < muestras; k++)
                {
                    if (cancelar) { final = "cancelado"; break; }
                    long i = completa ? k : (long)((decimal)k * bloques / muestras);
                    long desde = i * BLOQUE;
                    int bytes = (int)(Math.Min(BLOQUE, tamano - desde) / sector * sector);
                    if (bytes > 0) Revisar(desde, bytes, (int)((decimal)i * mapa.Length / bloques));
                    Interlocked.Increment(ref hechos);
                    int malas = 0;
                    lock (cierre) foreach (Zona z in zonas) if (z.Clase == 4) malas++;
                    if (malas >= MAX_ZONAS) { final = "detenido"; break; }
                }
            }
            catch (Exception e) { error = e.Message; final = "error"; }
            finally
            {
                if (disco != null && !disco.IsInvalid) disco.Close();
                if (bufer != IntPtr.Zero) { Api.VirtualFree(bufer, UIntPtr.Zero, 0x8000); bufer = IntPtr.Zero; }
            }
            estado = final;
        }

        void Revisar(long desde, int bytes, int celda)
        {
            Stopwatch r = Stopwatch.StartNew();
            int codigo = lector(desde, bytes);
            double ms = r.Elapsed.TotalMilliseconds;
            int clase = 1;
            if (codigo == 0)
            {
                if (ms >= 500) clase = 3; else if (ms >= 150) clase = 2;
                if (clase > 1) Anotar(desde, bytes, clase, ms, true);
            }
            else if (EsZonaMala(codigo)) clase = Precisar(desde, bytes, ms);
            else throw new Win32Exception(codigo);
            lock (cierre)
            {
                segundos += r.Elapsed.TotalSeconds;
                if (ms > peor) peor = ms;
                if (mapa[celda] < clase) mapa[celda] = (byte)clase;
            }
            if (clase == 1) Interlocked.Increment(ref bien);
            else if (clase == 2) Interlocked.Increment(ref lentos);
            else if (clase == 3) Interlocked.Increment(ref inestables);
            else Interlocked.Increment(ref ilegibles);
        }

        // Un bloque falló: se lee por trozos de 4 KiB para saber dónde. Como mucho 30 segundos por bloque.
        int Precisar(long desde, int bytes, double ms)
        {
            Stopwatch r = Stopwatch.StartNew();
            int paso = Math.Max(4096, sector);
            long inicio = -1; bool alguna = false;
            for (int d = 0; d < bytes; d += paso)
            {
                if (cancelar || r.Elapsed.TotalSeconds > 30)
                {
                    long resto = inicio >= 0 ? inicio : desde + d;
                    Anotar(resto, desde + bytes - resto, 4, ms, false);
                    return 4;
                }
                int codigo = lector(desde + d, Math.Min(paso, bytes - d));
                if (codigo != 0 && !EsZonaMala(codigo)) throw new Win32Exception(codigo);
                if (codigo != 0) { alguna = true; if (inicio < 0) inicio = desde + d; }
                else if (inicio >= 0) { Anotar(inicio, desde + d - inicio, 4, ms, true); inicio = -1; }
            }
            if (inicio >= 0) Anotar(inicio, desde + bytes - inicio, 4, ms, true);
            if (alguna) return 4;
            Anotar(desde, bytes, 3, ms, false);      // falló y después se dejó leer: zona inestable
            return 3;
        }

        void Anotar(long desde, long bytes, int clase, double ms, bool exacta)
        {
            Zona z = new Zona();
            z.Desde = desde; z.Bytes = bytes; z.Clase = clase; z.Ms = ms; z.Exacta = exacta;
            lock (cierre) { if (clase == 4 || zonas.Count < 400) zonas.Add(z); }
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
        Reasignados = $null; Pendientes = $null; NoRecuperables = $null; Autoprueba = $null; Ficha = $C.Ficha; Eventos = $C.Eventos
        Notas = @($C.Notas | Where-Object { $_ }); Huella = (Get-Huella $modelo $C.Serie $C.Tamano)
    }
    if ($C.Nvme) {
        $n = ConvertFrom-Nvme $C.Nvme
        $l.EsNvme = $true; $l.Nvme = $n; $l.Atributos = @(Get-FilasNvme $n)
        $l.Temperatura = $n.Temperatura; $l.Horas = $n.Horas; $l.Encendidos = $n.Encendidos
        $l.Vida = [Math]::Max(0, 100 - $n.Usado); $l.NoRecuperables = $n.ErroresMedios
    } elseif ($C.Smart) {
        $a = @(ConvertFrom-Smart $C.Smart $C.Umbrales $modelo $esSSD)
        $l.Atributos = $a; $l.Autoprueba = Get-Autoprueba $C.Smart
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

function Get-EstadoDisco($L, $A, $Sup) {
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

    if ($L.Autoprueba -and $L.Autoprueba.Fallo) { $al.Add((New-Alerta 'Malo' 'El disco no superó su propia autoprueba' "Resultado: $($L.Autoprueba.Texto). $PulsoCopia")) }
    if ($L.Eventos) {
        if ($L.Eventos.Fallo -gt 0) { $al.Add((New-Alerta 'Malo' 'Windows anotó que el disco anuncia un fallo' "Ocurrió $($L.Eventos.Fallo) veces en los últimos 30 días. $PulsoCopia")) }
        if ($L.Eventos.Danados -gt 0) { $al.Add((New-Alerta 'Precaución' "Windows encontró bloques dañados: $($L.Eventos.Danados)" "Está en el registro de Windows de los últimos 30 días. $PulsoCopia")) }
    }
    if ($Sup -and $Sup.Ilegibles -gt 0) {
        $al.Add((New-Alerta 'Precaución' "Zonas que no se pueden leer: $($Sup.Ilegibles)" "Las encontró la revisión de superficie del $($Sup.Fecha). $PulsoCopia"))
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

# ---------------------------------------------------------- Ficha técnica del disco

function ConvertFrom-Identify([byte[]]$B) {
    # Respuesta IDENTIFY DEVICE de un disco SATA: 256 palabras de 16 bits. Lo que no venga queda vacío.
    if (-not $B -or $B.Length -lt 512 -or -not @($B | Where-Object { $_ -ne 0 } | Select-Object -First 1).Count) { return $null }
    $w = { param($n) [int][BitConverter]::ToUInt16($B, 2 * $n) }
    $gen = @{ 1 = '1,5 Gb/s'; 2 = '3 Gb/s'; 3 = '6 Gb/s' }
    $r = @{ Maxima = $null; Actual = $null; GenMaxima = 0; GenActual = 0; Rpm = $null; Formato = $null; Trim = $null; Smart = $null; Cola = $null; Norma = $null; Bloqueo = $null }
    $cap = & $w 76
    if ($cap -ne 0 -and $cap -ne 0xFFFF) {
        foreach ($g in 1, 2, 3) { if ($cap -band (1 -shl $g)) { $r.GenMaxima = $g; $r.Maxima = $gen[$g] } }
        $r.GenActual = ((& $w 77) -shr 1) -band 7
        if ($gen.ContainsKey($r.GenActual)) { $r.Actual = $gen[$r.GenActual] } else { $r.GenActual = 0 }
        if ($cap -band 0x100) { $r.Cola = ((& $w 75) -band 31) + 1 }
    }
    $giro = & $w 217
    if ($giro -ge 0x401 -and $giro -lt 0xFFFF) { $r.Rpm = $giro }
    $formas = @{ 1 = '5,25 pulgadas'; 2 = '3,5 pulgadas'; 3 = '2,5 pulgadas'; 4 = '1,8 pulgadas'; 5 = 'menos de 1,8 pulgadas'; 6 = 'mSATA'; 7 = 'M.2' }
    $forma = (& $w 168) -band 15
    if ($formas.ContainsKey($forma)) { $r.Formato = $formas[$forma] }
    $r.Trim = ((& $w 169) -band 1) -eq 1
    if ((& $w 82) -band 1) { $r.Smart = 'apagado'; if ((& $w 85) -band 1) { $r.Smart = 'encendido' } }
    $normas = @{ 8 = 'ATA8-ACS'; 9 = 'ACS-2'; 10 = 'ACS-3'; 11 = 'ACS-4'; 12 = 'ACS-5' }
    $v = & $w 80
    if ($v -ne 0xFFFF) { foreach ($n in 8..12) { if ($v -band (1 -shl $n)) { $r.Norma = $normas[$n] } } }
    $seg = & $w 128
    if ($seg -band 1) {
        $r.Bloqueo = 'sin contraseña'
        if ($seg -band 2) { $r.Bloqueo = 'con contraseña de disco' }
        if ($seg -band 4) { $r.Bloqueo += ', bloqueado ahora' }
    }
    return $r
}

function ConvertFrom-IdentifyNvme([byte[]]$B) {
    if (-not $B -or $B.Length -lt 4096) { return $null }
    $r = @{ Version = $null; Aviso = $null; Critica = $null }
    $v = [BitConverter]::ToUInt32($B, 80)
    if ($v -ne 0) { $r.Version = '{0}.{1}' -f ($v -shr 16), (($v -shr 8) -band 255) }
    foreach ($x in @(@('Aviso', 266), @('Critica', 268))) {
        $k = [int][BitConverter]::ToUInt16($B, $x[1])
        if ($k -ge 300 -and $k -le 420) { $r[$x[0]] = $k - 273 }
    }
    return $r
}

function Get-Autoprueba([byte[]]$Datos) {
    # Byte 363 de los datos S.M.A.R.T.: cómo acabó la última autoprueba que hizo el propio disco.
    if (-not $Datos -or $Datos.Length -lt 364) { return $null }
    $c = [int]$Datos[363] -shr 4
    $textos = @{ 0 = 'Sin errores, o nunca se ha hecho'; 1 = 'La cancelaron'; 2 = 'La interrumpió un reinicio'; 3 = 'Falló: error grave'; 4 = 'Falló: pieza desconocida'
        5 = 'Falló: parte eléctrica'; 6 = 'Falló: parte mecánica'; 7 = 'Falló al leer'; 8 = 'Falló: posible golpe'; 15 = 'En marcha' }
    if (-not $textos.ContainsKey($c)) { return $null }
    return [pscustomobject]@{ Codigo = $c; Texto = $textos[$c]; Fallo = ($c -ge 3 -and $c -le 8) }
}

function Get-ResumenEventos($Eventos, $Numero, $Letras) {
    # Cuenta los avisos de disco que Windows anotó. Cada evento: Id, Proveedor, Textos.
    $r = @{ Danados = 0; Fallo = 0; Conexion = 0; Archivos = 0; SinDisco = 0 }
    foreach ($e in $Eventos) {
        $t = @($e.Textos) -join ' '
        $mio = $t -match "Harddisk$Numero(\D|$)"
        if ($e.Id -eq 55) {
            if (@($Letras | Where-Object { $t -match "(^|[^A-Za-z])${_}:" }).Count) { $r.Archivos++ }
            elseif ($t -notmatch '(^|[^A-Za-z])[A-Za-z]:') { $r.SinDisco++ }
            continue
        }
        if (-not $mio) { if ($t -notmatch 'Harddisk\d') { $r.SinDisco++ }; continue }
        switch ($e.Id) {
            7 { $r.Danados++ }
            52 { $r.Fallo++ }
            default { $r.Conexion++ }
        }
    }
    return $r
}

function Get-Caracteristicas($L) {
    # Filas de la página Características: grupo, nombre, valor y explicación. Sin número de serie.
    $f = $L.Ficha
    if (-not $f) { $f = @{} }
    $fila = { param($Grupo, $Nombre, $Valor, $Explica) [pscustomobject]@{ Grupo = $Grupo; Nombre = $Nombre; Valor = (Texto-Dato $Valor); Explica = $Explica } }
    $sino = { param($v, $si, $no) if ($null -eq $v) { $null } elseif ($v) { $si } else { $no } }
    $ata = $f.Ata; $nv = $f.IdNvme
    $tipo = $null
    if ($L.EsSSD) { $tipo = 'SSD (memoria, sin piezas móviles)' } elseif ($L.Tipo -eq 'HDD') { $tipo = 'Disco duro mecánico' }
    & $fila 'Disco' 'Modelo' $L.Modelo 'Nombre que da el fabricante.'
    & $fila 'Disco' 'Tipo' $tipo 'Un SSD es más rápido y aguanta mejor los golpes; un disco mecánico tiene piezas que giran.'
    & $fila 'Disco' 'Firmware' $L.Firmware 'Programa interno del disco. Este optimizador nunca lo actualiza.'
    & $fila 'Disco' 'Capacidad' (Texto-Tamano $L.Tamano) 'En GB de fabricante (1 GB = 1 000 000 000 de bytes). Windows cuenta de otra forma y muestra un número menor.'
    if ($ata) {
        & $fila 'Disco' 'Formato' $ata.Formato 'Tamaño físico: sirve para saber qué repuesto comprar.'
        if (-not $L.EsSSD) { & $fila 'Disco' 'Giro' (Texto-Dato $ata.Rpm '{0} rpm') 'A más vueltas por minuto, menos espera.' }
    }
    & $fila 'Conexión' 'Interfaz' (Texto-Interfaz $L.Interfaz) 'Forma en que el disco se conecta al equipo.'
    if ($L.Interfaz -eq 'SATA' -or $L.Interfaz -eq 'RAID') {
        $max = $null; $act = $null; $norma = $null; $cola = $null
        if ($ata) { $max = $ata.Maxima; $act = $ata.Actual; $norma = $ata.Norma; $cola = $ata.Cola }
        $nota = 'Velocidad acordada entre el disco y el equipo.'
        if ($ata -and $ata.GenActual -gt 0 -and $ata.GenActual -lt $ata.GenMaxima) { $nota = "El disco puede ir a $max, pero el equipo lo conecta a $act. Suele ser el límite del puerto; no es una avería." }
        & $fila 'Conexión' 'Velocidad del enlace' $act $nota
        & $fila 'Conexión' 'Velocidad máxima del disco' $max 'La que admite el disco si el puerto también puede.'
        & $fila 'Conexión' 'Norma' $norma 'Versión del lenguaje que habla el disco.'
        & $fila 'Conexión' 'Órdenes a la vez (NCQ)' $cola 'Peticiones que el disco puede tener en espera y ordenar.'
    }
    if ($nv) {
        & $fila 'Conexión' 'Versión NVMe' $nv.Version 'Versión del lenguaje que habla el disco.'
        & $fila 'Temperatura' 'Aviso del fabricante' (Texto-Dato $nv.Aviso '{0} °C') 'Desde aquí el fabricante lo considera demasiado caliente.'
        & $fila 'Temperatura' 'Límite crítico' (Texto-Dato $nv.Critica '{0} °C') 'A esta temperatura puede dejar de funcionar para protegerse.'
    }
    if ($L.EsNvme -and $null -ne $L.Nvme.Escrito) {
        & $fila 'Uso' 'Escrito en total' ('{0:N1} TB' -f ($L.Nvme.Escrito * 512000 / 1e12)) 'Compáralo con los TBW que promete el fabricante en su garantía.'
        & $fila 'Uso' 'Leído en total' (Texto-Dato $(if ($null -ne $L.Nvme.Leido) { '{0:N1} TB' -f ($L.Nvme.Leido * 512000 / 1e12) })) 'Leer no desgasta el SSD de forma apreciable.'
    }
    & $fila 'Uso' 'Horas de encendido' (Texto-Dato $L.Horas '{0:N0}') 'Tiempo total encendido.'
    & $fila 'Uso' 'Ciclos de encendido' (Texto-Dato $L.Encendidos '{0:N0}') 'Veces que se encendió.'
    $auto = $null
    if ($L.Autoprueba) { $auto = $L.Autoprueba.Texto }
    if (-not $L.EsNvme) { & $fila 'Uso' 'Última autoprueba del disco' $auto 'Prueba que hace el propio disco. Este programa solo lee el resultado; no la inicia.' }
    & $fila 'Funciones' 'S.M.A.R.T.' $(if ($ata) { $ata.Smart }) 'Vigilancia interna del disco.'
    & $fila 'Funciones' 'TRIM en el disco' (& $sino $f.Trim 'sí' 'no') 'Permite que el SSD limpie lo borrado y conserve su velocidad.'
    & $fila 'Funciones' 'TRIM en Windows' (& $sino $f.TrimWindows 'activado' 'desactivado') 'Si Windows avisa al SSD de lo que se borra.'
    & $fila 'Funciones' 'Caché de escritura' $f.Cache 'Acelera el guardado. Si se corta la luz, puede perderse lo último que se escribía.'
    if ($ata) { & $fila 'Funciones' 'Contraseña del disco' $ata.Bloqueo 'Bloqueo que guarda el propio disco. No es la contraseña de Windows.' }
    & $fila 'Organización' 'Sector lógico' (Texto-Dato $f.SectorLogico '{0} bytes') 'Unidad mínima que ve Windows.'
    & $fila 'Organización' 'Sector físico' (Texto-Dato $f.SectorFisico '{0} bytes') 'Unidad mínima real que declara el disco.'
    & $fila 'Organización' 'Tabla de particiones' $f.Estilo 'GPT es la moderna; MBR, la antigua, no pasa de 2 TB.'
    foreach ($q in @($f.Particiones | Where-Object { $_ })) {
        $nombre = "Partición $($q.Numero)"
        if ($q.Letra) { $nombre = "Unidad $($q.Letra):" }
        $partes = @((Texto-Tamano $q.Tamano))
        if ($q.Sistema) { $partes += $q.Sistema } elseif ($q.Tipo) { $partes += $q.Tipo }
        if ($q.Total -gt 0) { $partes += ('{0:N0} % libre' -f (100 * $q.Libre / $q.Total)) }
        if ($q.Cifrado) { $partes += $q.Cifrado }
        $nota = 'Bien alineada con el disco.'
        if ($q.Inicio % 4096 -ne 0) { $nota = 'No está alineada a 4 KiB: el disco trabaja de más y va más lento.' }
        & $fila 'Organización' $nombre ($partes -join ', ') $nota
    }
    foreach ($e in @($f.Errores | Where-Object { $_ })) { & $fila 'No se pudo leer' $e[0] $e[1] 'Windows o el disco no dieron este dato.' }
}

# ------------------------------------------------------------------------- Riesgos

$PulsoRiesgos = @{ 'Alto' = 'Malo'; 'Atención' = 'Precaución'; 'Bajo' = 'Bueno'; 'Sin datos' = 'No disponible' }

function Get-BrutoAtributo($L, $Id) {
    if ($L.EsNvme) { return $null }
    $x = @($L.Atributos | Where-Object { $_.Id -eq $Id })
    if ($x.Count) { return [int64]($x[0].Bruto -band 0xFFFFFFFFL) }
    return $null
}

function Get-UltimaSuperficie($Historial, $Huella) {
    return (@($Historial | Where-Object { $_.Clase -eq 'superficie' -and $_.Disco -eq $Huella }) | Select-Object -Last 1)
}

function Get-Riesgos($L, $A, $E, $Sup) {
    # Qué puede pasar, con qué dato se sabe y qué hacer. Sin dato no se supone nada: "Sin datos".
    $lista = New-Object System.Collections.Generic.List[object]
    $poner = { param($Nivel, $Nombre, $Medido, $Explica, $Hacer) $lista.Add([pscustomobject]@{ Nivel = $Nivel; Nombre = $Nombre; Medido = $Medido; Explica = $Explica; Hacer = $Hacer }) }
    $ev = $L.Eventos; $f = $L.Ficha
    if (-not $f) { $f = @{} }

    $malos = @($E.Alertas | Where-Object { $_.Nivel -eq 'Malo' })
    $nivel = 'Bajo'; $medido = 'El disco no anuncia ningún fallo'
    if ($malos.Count) { $nivel = 'Alto'; $medido = ($malos | ForEach-Object { $_.Titulo }) -join '; ' }
    elseif ($E.Estado -eq 'No disponible') { $nivel = 'Sin datos'; $medido = 'El disco no dio datos suficientes' }
    & $poner $nivel 'Avería del disco' $medido 'El propio disco vigila sus límites y avisa cuando los supera. Muchos discos fallan sin avisar.' 'Si es Alto, copia tus archivos hoy y cambia el disco. Si es Bajo, mantén igualmente una copia.'

    $partes = @(); $nivel = 'Sin datos'
    foreach ($x in @(@($L.Reasignados, 'reasignados'), @($L.Pendientes, 'pendientes'), @($L.NoRecuperables, 'no recuperables'))) {
        if ($null -ne $x[0]) { $partes += "$($x[0]) $($x[1])"; if ($nivel -eq 'Sin datos') { $nivel = 'Bajo' } }
    }
    if ($L.Reasignados -gt 0) { $nivel = 'Atención' }
    if ($Sup) {
        $partes += "superficie del $($Sup.Fecha) ($($Sup.Porcentaje) % leído): $($Sup.Ilegibles) ilegibles, $($Sup.Inestables) inestables"
        if ($nivel -eq 'Sin datos') { $nivel = 'Bajo' }
        if ($Sup.Inestables -gt 0) { $nivel = 'Atención' }
    }
    if ($L.Pendientes -gt 0 -or $L.NoRecuperables -gt 0 -or ($Sup -and $Sup.Ilegibles -gt 0)) { $nivel = 'Alto' }
    if (-not $partes.Count) { $partes = @('El disco no lo informa y no se ha revisado la superficie') }
    & $poner $nivel 'Sectores dañados o débiles' ($partes -join '; ') 'Reasignado: zona dañada ya sustituida. Pendiente: zona débil que el disco no lee bien y puede perder datos. No recuperable: lo que había allí se perdió.' 'Revisa la página Superficie para ver dónde están. Si aparecen más con el tiempo, cambia el disco.'

    $partes = @(); $hay = $false; $suma = 0
    foreach ($x in @(@(187, 'no corregidos'), @(184, 'internos'), @(181, 'al escribir'), @(171, 'al escribir'), @(182, 'al borrar'), @(172, 'al borrar'))) {
        $v = Get-BrutoAtributo $L $x[0]
        if ($null -ne $v) { $hay = $true; $suma += $v; if ($v -gt 0) { $partes += "$v $($x[1])" } }
    }
    $nivel = 'Sin datos'
    if ($hay -or $ev) { $nivel = 'Bajo' }
    if ($suma -gt 0) { $nivel = 'Atención' }
    if ($ev -and $ev.Danados -gt 0) { $nivel = 'Alto'; $partes += "Windows encontró bloques dañados $($ev.Danados) veces en 30 días" }
    if (-not $partes.Count) { $partes = @('Ningún error anotado'); if ($nivel -eq 'Sin datos') { $partes = @('Ni el disco ni Windows lo informan') } }
    & $poner $nivel 'Errores al leer o guardar' ($partes -join '; ') 'Operaciones que el disco no pudo completar. Un archivo puede quedar dañado aunque el equipo parezca normal.' 'Con errores, copia lo importante y vuelve a mirar en unos días si el número sube.'

    if ($L.EsSSD) {
        $nivel = 'Sin datos'; $medido = 'El disco no informa de su vida restante'
        if ($null -ne $L.Vida) {
            $nivel = 'Bajo'; $medido = "Queda un $($L.Vida) % según el fabricante"
            if ($L.Vida -le $A.Vida) { $nivel = 'Alto' } elseif ($L.Vida -le 30) { $nivel = 'Atención' }
        }
        & $poner $nivel 'Desgaste del SSD' $medido 'La memoria admite un número limitado de escrituras. Llegar a 0 % no lo apaga, pero deja de estar garantizado.' 'Cuando quede poco, planea el cambio con calma.'
        $nivel = 'Sin datos'; $medido = 'No se pudo consultar'
        if ($null -ne $f.TrimWindows) { $nivel = 'Bajo'; $medido = 'Windows tiene TRIM activado'; if (-not $f.TrimWindows) { $nivel = 'Atención'; $medido = 'Windows tiene TRIM desactivado' } }
        & $poner $nivel 'Pérdida de velocidad' $medido 'Sin TRIM, el SSD no sabe qué está borrado y se vuelve más lento con el tiempo.' 'Usa "Optimizar el disco" en el optimizador de vez en cuando.'
    } elseif ($L.Tipo -eq 'HDD') {
        $a10 = Get-BrutoAtributo $L 10; $a191 = Get-BrutoAtributo $L 191; $nivel = 'Sin datos'; $medido = 'El disco no lo informa'
        if ($null -ne $a10 -or $null -ne $a191) { $nivel = 'Bajo'; $medido = "Reintentos de arranque: $(Texto-Dato $a10); golpes: $(Texto-Dato $a191)" }
        if ($a191 -gt 0) { $nivel = 'Atención' }
        if ($a10 -gt 0) { $nivel = 'Alto' }
        & $poner $nivel 'Parte mecánica' $medido 'Un motor que necesita varios intentos para girar está cerca de fallar. Los golpes dañan el cabezal.' 'No muevas el equipo encendido. Si suena raro, copia tus archivos cuanto antes.'
    }

    $limite = $A.TempHDD
    if ($L.EsSSD) { $limite = $A.TempSSD }
    $nivel = 'Sin datos'; $medido = 'El disco no informa de su temperatura'
    if ($null -ne $L.Temperatura) {
        $nivel = 'Bajo'; $medido = "$($L.Temperatura) °C ahora; tu aviso está en $limite °C"
        if ($L.Temperatura -ge $limite) { $nivel = 'Atención' }
        if ($L.Temperatura -ge $limite + 10) { $nivel = 'Alto' }
    }
    & $poner $nivel 'Calor' $medido 'El calor continuo acorta la vida del disco y puede frenarlo.' 'Limpia las rejillas y usa el portátil sobre una superficie dura.'

    $cortes = $null
    if ($L.EsNvme) { $cortes = $L.Nvme.ApagadosBruscos } else { foreach ($id in 174, 192) { if ($null -eq $cortes) { $cortes = Get-BrutoAtributo $L $id } } }
    $nivel = 'Sin datos'; $medido = 'El disco no lo informa'
    if ($null -ne $cortes -and $L.Encendidos -gt 0) {
        if ($cortes -le $L.Encendidos) {
            $nivel = 'Bajo'; $medido = "$cortes de $($L.Encendidos) encendidos acabaron de golpe"
            if ($cortes -ge 10 -and $cortes / $L.Encendidos -ge 0.2) { $nivel = 'Atención' }
        } else { $medido = "$cortes, más que encendidos: el fabricante cuenta otra cosa" }
    }
    & $poner $nivel 'Apagones y apagados bruscos' $medido 'Si se corta la corriente mientras guarda, puede perderse un archivo o dañarse Windows.' 'Apaga siempre desde Windows. Si la batería del portátil está agotada, cualquier tirón del cable lo apaga.'

    $crc = Get-BrutoAtributo $L 199; $partes = @(); $nivel = 'Sin datos'
    if ($null -ne $crc) { $nivel = 'Bajo'; if ($crc -gt 0) { $nivel = 'Atención'; $partes += "$crc errores de cable en toda su vida" } }
    if ($ev) { if ($nivel -eq 'Sin datos') { $nivel = 'Bajo' }; if ($ev.Conexion -gt 0) { $nivel = 'Atención'; $partes += "Windows tuvo que repetir o esperar $($ev.Conexion) operaciones en 30 días" } }
    if (-not $partes.Count) { $partes = @('Sin errores de conexión'); if ($nivel -eq 'Sin datos') { $partes = @('Ni el disco ni Windows lo informan') } }
    & $poner $nivel 'Cable o conexión' ($partes -join '; ') 'Suele ser el cable o el conector, no el disco. El contador del disco no baja nunca: importa si aumenta.' 'Si aumenta, revisa que el disco esté bien encajado o cambia el cable.'

    $vol = @($f.Particiones | Where-Object { $_ -and $_.Letra -and $_.Total -gt 0 })
    $nivel = 'Sin datos'; $medido = 'No hay unidades con letra que medir'
    if ($vol.Count) {
        $nivel = 'Bajo'; $partes = @()
        foreach ($q in $vol) {
            $pc = 100 * $q.Libre / $q.Total
            $partes += ('{0}: {1:N0} % libre' -f $q.Letra, $pc)
            if ($pc -lt 5) { $nivel = 'Alto' } elseif ($pc -lt 10 -and $nivel -ne 'Alto') { $nivel = 'Atención' }
        }
        $medido = $partes -join '; '
    }
    & $poner $nivel 'Falta de espacio' $medido 'Con el disco casi lleno Windows va lento, no se actualiza bien y un SSD se desgasta más.' 'Intenta dejar libre al menos un 10 %.'

    $nivel = 'Sin datos'; $partes = @()
    if ($vol.Count -or $ev) { $nivel = 'Bajo' }
    foreach ($q in $vol) { if ($q.Salud -and $q.Salud -ne 'Healthy') { $nivel = 'Alto'; $partes += "Windows marca $($q.Letra): con problemas" } }
    if ($ev -and $ev.Archivos -gt 0) { $nivel = 'Alto'; $partes += "Windows encontró daños en la organización de los archivos $($ev.Archivos) veces en 30 días" }
    if (-not $partes.Count) { $partes = @('Windows no ve daños'); if ($nivel -eq 'Sin datos') { $partes = @('No se pudo consultar') } }
    & $poner $nivel 'Organización de los archivos' ($partes -join '; ') 'Es el índice que dice dónde está cada archivo. Si se daña, pueden dejar de abrirse carpetas enteras.' 'Copia lo importante y después usa la comprobación de errores de Windows (Propiedades de la unidad > Herramientas).'

    $orden = @('Alto', 'Atención', 'Sin datos', 'Bajo')
    foreach ($n in $orden) { $lista | Where-Object { $_.Nivel -eq $n } }
}

# --------------------------------------------------------------------- Particiones
# Solo cálculo y lectura: este programa no crea, cambia ni borra particiones.

$PulsoUnidades = [ordered]@{
    'GB como los muestra Windows' = [decimal]1073741824
    'GB de fabricante'            = [decimal]1000000000
    'TB como los muestra Windows' = [decimal]1099511627776
    'TB de fabricante'            = [decimal]1000000000000
}

function Get-Huecos($Particiones, [int64]$Tamano) {
    # Espacio sin asignar, en tramos alineados a 1 MiB. Se reserva 1 MiB al principio y al final del disco.
    $mib = [int64]1048576
    $pos = $mib; $fin = [int64]([Math]::Floor([decimal]($Tamano - $mib) / $mib)) * $mib
    foreach ($q in @($Particiones | Where-Object { $_ } | Sort-Object { [int64]$_.Inicio })) {
        $tope = [int64]([Math]::Floor([decimal]$q.Inicio / $mib)) * $mib
        if ($tope -gt $fin) { $tope = $fin }
        if ($tope - $pos -ge $mib) { [pscustomobject]@{ Inicio = $pos; Tamano = [int64]($tope - $pos) } }
        $sigue = [int64]([Math]::Ceiling([decimal]([int64]$q.Inicio + [int64]$q.Tamano) / $mib)) * $mib
        if ($sigue -gt $pos) { $pos = $sigue }     # las lógicas van dentro de una extendida: no se retrocede
    }
    if ($fin - $pos -ge $mib) { [pscustomobject]@{ Inicio = $pos; Tamano = [int64]($fin - $pos) } }
}

function Get-PlanReduccion($Particiones, [int64]$Tamano, [int64]$Bytes, $DeWindows = 'C') {
    # Qué unidad NTFS conviene reducir para que quepan $Bytes justo detrás. Le deja libre al menos el 10 % (y 15 GB a la de Windows).
    $mib = [int64]1048576; $fin = [int64]([Math]::Floor([decimal]($Tamano - $mib) / $mib)) * $mib
    $orden = @($Particiones | Where-Object { $_ } | Sort-Object { [int64]$_.Inicio }); $mejor = $null; $tope = [int64]0; $de = ''
    foreach ($p in $orden) {
        if (-not $p.Letra -or $p.Sistema -ne 'NTFS' -or $p.Tipo -in 'Logical', 'Extended' -or $null -eq $p.Libre -or $p.Cifrado -like 'cifrada*' -or [int64]$p.Inicio % 4096 -ne 0) { continue }
        $fuera = [int64]$p.Inicio + [int64]$p.Tamano     # las que están dentro de una extendida no se tocan
        if (@($orden | Where-Object { [int64]$_.Inicio -lt [int64]$p.Inicio -and [int64]$_.Inicio + [int64]$_.Tamano -ge $fuera }).Count) { continue }
        $sigue = @($orden | Where-Object { [int64]$_.Inicio -gt [int64]$p.Inicio })[0]
        $limite = $fin; if ($sigue) { $limite = [Math]::Min($fin, [int64]([Math]::Floor([decimal]$sigue.Inicio / $mib)) * $mib) }
        $usado = [int64]$p.Tamano - [int64]$p.Libre
        $minimo = [Math]::Ceiling([decimal]$usado / 0.9); if ("$($p.Letra)" -eq "$DeWindows") { $minimo = [Math]::Max([decimal]$minimo, [decimal]($usado + 15GB)) }
        $cabe = [int64]([Math]::Floor(([decimal]$limite - [int64]$p.Inicio - $minimo) / $mib)) * $mib
        if ($cabe -gt $tope) { $tope = $cabe; $de = "$($p.Letra)" }
        $inicio = $limite - $Bytes; $nuevo = $inicio - [int64]$p.Inicio
        if ($cabe -lt $Bytes -or $nuevo -ge [int64]$p.Tamano) { continue }
        $libre = $nuevo - $usado
        if (-not $mejor -or $libre -gt $mejor.LibreLuego) { $mejor = [pscustomobject]@{ Letra = "$($p.Letra)"; InicioParte = [int64]$p.Inicio; TamActual = [int64]$p.Tamano; TamNuevo = [int64]$nuevo; Inicio = [int64]$inicio; Bytes = $Bytes; LibreLuego = [int64]$libre } }
    }
    return [pscustomobject]@{ Plan = $mejor; Maximo = $tope; De = $de }
}

function Get-PlanParticion([decimal]$Cantidad, $Unidad, $Particiones, [int64]$Tamano, $Estilo) {
    # Qué cifra escribir en Windows para obtener ese tamaño, y si cabe. Windows trabaja en MB de 1 048 576 bytes.
    $mib = [decimal]1048576
    $pedidos = [Math]::Ceiling($Cantidad * $PulsoUnidades[$Unidad])
    $mb = [int64][Math]::Ceiling($pedidos / $mib)
    if ($Unidad -like '*Windows') { $mb++ }       # NTFS se queda un poco: sin este MB se vería, por ejemplo, 99,9 en vez de 100
    $bytes = [int64]($mb * $mib)
    $r = [ordered]@{ MB = $mb; Bytes = $bytes; Pedidos = [int64]$pedidos; Sobra = [int64]($bytes - $pedidos); GiB = $bytes / 1GB; GB = $bytes / 1e9; Cabe = $false; Inicio = $null; Motivo = ''; MayorHueco = [int64]0; Reducir = $null }
    $huecos = @(Get-Huecos $Particiones $Tamano)
    if ($huecos.Count) { $r.MayorHueco = [int64]($huecos | Measure-Object Tamano -Maximum).Maximum }
    $sirven = @($huecos | Where-Object { $_.Tamano -ge $bytes } | Sort-Object Tamano)
    $primarias = @($Particiones | Where-Object { $_ -and $_.Tipo -ne 'Logical' }).Count
    if ($Cantidad -le 0) { $r.Motivo = 'Escribe un tamaño mayor que 0.' }
    elseif ($Estilo -eq 'MBR' -and $primarias -ge 4) { $r.Motivo = 'La tabla MBR de este disco ya tiene el máximo de 4 particiones.' }
    elseif (-not $sirven.Count) {
        $r.Motivo = 'No cabe: no hay espacio sin asignar.'
        if ($huecos.Count) { $r.Motivo = 'No cabe: el mayor hueco sin asignar tiene {0:N0} MB.' -f [Math]::Floor($r.MayorHueco / 1MB) }
        $windows = 'C'; if ($env:SystemDrive) { $windows = $env:SystemDrive.Substring(0, 1) }
        $x = Get-PlanReduccion $Particiones $Tamano $bytes $windows
        if ($x.Plan -and $Estilo -eq 'MBR' -and $x.Plan.Inicio + $bytes -gt 2199023255552) { $r.Motivo = 'La tabla MBR no puede pasar de 2 TB.' }
        elseif ($x.Plan) { $r.Reducir = $x.Plan; $r.Motivo = 'Se reducirá {0}: de {1:N2} a {2:N2} GB para hacer sitio.' -f $x.Plan.Letra, ($x.Plan.TamActual / 1GB), ($x.Plan.TamNuevo / 1GB) }
        elseif ($x.Maximo -ge 8 * 1MB -and $x.Maximo -gt $r.MayorHueco) { $r.Motivo = 'No cabe. Reduciendo {0}: se pueden sacar como mucho unos {1:N0} MB.' -f $x.De, ($x.Maximo / 1MB) }
    }
    elseif ($Estilo -eq 'MBR' -and ($sirven[0].Inicio + $bytes) -gt 2199023255552) { $r.Motivo = 'La tabla MBR no puede pasar de 2 TB.' }
    else { $r.Cabe = $true; $r.Inicio = [int64]$sirven[0].Inicio; $r.Motivo = 'Cabe en el espacio sin asignar.' }
    return [pscustomobject]$r
}

# ------------------------------------------------------------- Copia completa del disco
# Usa la herramienta de Windows (wbadmin): guarda una imagen en otro disco, en la carpeta WindowsImageBackup.
# No formatea ni borra el destino. Un clon directo de disco a disco sí lo borraría: por eso no se ofrece.

function Get-TamanoCopia($L) {
    # Lo ocupado en las unidades con letra más las particiones sin letra enteras. Vacío si falta algún dato.
    if (-not $L.Ficha) { return $null }
    $p = @($L.Ficha.Particiones | Where-Object { $_ })
    if (-not $p.Count) { return $null }
    [int64]$t = 0
    foreach ($q in $p) {
        if ($q.Letra) { if ($q.Total -le 0) { return $null }; $t += $q.Total - $q.Libre } else { $t += $q.Tamano }
    }
    return $t
}

function Test-DestinoCopia($L, $Letra, $Formato, [int64]$Libre, [bool]$YaHayImagen) {
    # Devuelve el motivo por el que no se puede copiar ahí, o nada si se puede.
    if (@($L.Letras) -contains $Letra) { return 'Esa unidad está en el mismo disco que quieres copiar. Si el disco falla, perderías también la copia.' }
    if ($Formato -ne 'NTFS') { return "La unidad ${Letra}: usa $Formato y hace falta NTFS. Este programa no la formatea." }
    if ($YaHayImagen) { return "En ${Letra}: ya hay una imagen anterior (carpeta WindowsImageBackup) y podría sustituirse. Para no borrar nada, cambia antes el nombre de esa carpeta o usa otro disco." }
    if (-not @($L.Letras).Count) { return 'Este disco no tiene ninguna unidad con letra que copiar.' }
    foreach ($q in @($L.Ficha.Particiones | Where-Object { $_ -and $_.Letra })) { if ($q.Sistema -ne 'NTFS') { return "La unidad $($q.Letra): no es NTFS y la herramienta de Windows no puede copiarla." } }
    $t = Get-TamanoCopia $L
    if ($null -eq $t) { return 'No se pudo saber cuánto ocupa el disco, así que no se empieza.' }
    $hace = [int64]($t * 1.1) + 1GB
    if ($Libre -lt $hace) { return ('No cabe: hacen falta unos {0:N1} GB libres y hay {1:N1} GB.' -f ($hace / 1GB), ($Libre / 1GB)) }
}

function Get-OrdenCopia($L, $Letra, $Sistema) {
    $o = @('start', 'backup', "-backupTarget:${Letra}:", "-include:$((@($L.Letras) | ForEach-Object { "${_}:" }) -join ',')")
    if (@($L.Letras) -contains "$Sistema".TrimEnd(':')) { $o += '-allCritical' }   # incluye el arranque, para poder restaurar Windows
    return $o + '-quiet'
}

# ---------------------------------------------------------------------- Superficie

$PulsoClases = @{ 2 = 'Lenta'; 3 = 'Inestable'; 4 = 'Ilegible' }

function Get-UbicacionZona($Desde, $Particiones) {
    # A qué partición y a qué grupo (cluster) corresponde una posición del disco.
    foreach ($q in @($Particiones | Where-Object { $_ })) {
        if ($Desde -ge $q.Inicio -and $Desde -lt $q.Inicio + $q.Tamano) {
            $nombre = "Partición $($q.Numero)"; $cluster = $null
            if ($q.Letra) { $nombre = "$($q.Letra):" }
            if ($q.Letra -and $q.Sistema -eq 'NTFS' -and $q.Cluster -gt 0) { $cluster = [int64][Math]::Floor(($Desde - $q.Inicio) / $q.Cluster) }
            return [pscustomobject]@{ Nombre = $nombre; Letra = $q.Letra; Cluster = $cluster }
        }
    }
    return [pscustomobject]@{ Nombre = 'Sin partición'; Letra = $null; Cluster = $null }
}

function Get-TextoCluster($Lineas) {
    # fsutil responde "Cluster 0x... used by ----D \carpeta\archivo". El texto cambia con el idioma; la ruta no.
    foreach ($x in $Lineas) { if ("$x" -match '\s(\\.+)$') { return ($Matches[1].Trim() -replace '::\$DATA$', '') } }
    $t = (@($Lineas | ForEach-Object { "$_".Trim() } | Where-Object { $_ }) -join ' ').Trim()
    if ($t) { return $t }
    return 'Ningún archivo'
}

function Buscar-ArchivosDanados($Zonas, $Particiones) {
    # Solo pregunta a Windows quién usa cada grupo; no abre ni cambia los archivos.
    foreach ($z in @($Zonas | Select-Object -First 40)) {
        $u = Get-UbicacionZona $z.Desde $Particiones
        $texto = 'no disponible (solo se puede saber en NTFS)'
        if (-not $u.Letra) { $texto = 'Fuera de tus unidades' }
        elseif ($null -ne $u.Cluster) {
            try { $texto = Get-TextoCluster @(& "$env:SystemRoot\System32\fsutil.exe" volume querycluster "$($u.Letra):" $u.Cluster) }
            catch { $texto = "no disponible: $($_.Exception.Message.Trim())" }
        }
        [pscustomobject]@{ Desde = $z.Desde; Texto = $texto }
    }
}

function New-RegistroSuperficie($L, $M, $Completa) {
    $pc = 0
    if ($M.Tamano -gt 0) { $pc = [Math]::Round([Math]::Min([double]100, 100.0 * $M.Hechos * 1MB / $M.Tamano), 1) }
    [pscustomobject]@{
        Clase = 'superficie'; Fecha = (Get-Date).ToString('yyyy-MM-dd HH:mm'); Disco = $L.Huella; Modelo = $L.Modelo
        Completa = [bool]$Completa; Porcentaje = $pc; Ilegibles = $M.Ilegibles; Inestables = $M.Inestables; Lentos = $M.Lentos
        MBs = [Math]::Round($M.MBs, 1); PeorMs = [Math]::Round($M.PeorMs, 0); Final = $M.Estado
        Sectores = @($M.Zonas | Where-Object { $_.Clase -ge 3 } | Select-Object -First 50 | ForEach-Object { [pscustomobject]@{ Sector = [int64]($_.Desde / $M.Sector); Bytes = $_.Bytes; Clase = $_.Clase } })
    }
}

function Texto-Superficie($S) {
    $que = 'revisión completa'
    if (-not $S.Completa) { $que = 'muestra repartida' }
    if ($S.Final -ne 'terminado') { $que += ' sin terminar' }
    return ('{0}, {1} % del disco leído. Bloques ilegibles: {2}; inestables: {3}; lentos: {4}. Media: {5:N0} MB/s' -f $que, $S.Porcentaje, $S.Ilegibles, $S.Inestables, $S.Lentos, $S.MBs)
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

function Get-EventosDisco {
    # Avisos de disco del registro de Windows, últimos 30 días. 7 bloque dañado, 52 fallo anunciado,
    # 11, 51, 129 y 153 problemas de conexión o espera, 55 daños en la organización de los archivos.
    try { $lista = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 7, 11, 51, 52, 55, 129, 153; StartTime = (Get-Date).AddDays(-30) } -MaxEvents 1000) }
    catch { if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return }; throw }
    foreach ($e in $lista) {
        if ($e.ProviderName -notmatch '^(disk|(Microsoft-Windows-)?Ntfs|stor\w+|iaStor\w*|amd\w+|nvme\w*|usbstor|uaspstor)$') { continue }
        [pscustomobject]@{ Id = [int]$e.Id; Proveedor = $e.ProviderName; Textos = @($e.Properties | ForEach-Object { "$($_.Value)" }) }
    }
}

function Get-TrimWindows {
    # Solo consulta. DisableDeleteNotify = 0 significa que TRIM está activado.
    $t = @(& "$env:SystemRoot\System32\fsutil.exe" behavior query DisableDeleteNotify) -join "`n"
    if ($t -match 'NTFS\s+DisableDeleteNotify\s*=\s*(\d)' -or $t -match 'DisableDeleteNotify\s*=\s*(\d)') { return ($Matches[1] -eq '0') }
    return $null
}

function Get-Ficha($F, $N, $Cifrado) {
    # Cada dato por separado: si uno falla, se anota y se sigue con los demás.
    $r = @{ SectorLogico = $null; SectorFisico = $null; Estilo = $null; Particiones = @(); Trim = $null; Cache = $null; Ata = $null; IdNvme = $null; TrimWindows = $null; Errores = @() }
    if ($F.LogicalSectorSize -gt 0) { $r.SectorLogico = [int]$F.LogicalSectorSize }
    if ($F.PhysicalSectorSize -gt 0) { $r.SectorFisico = [int]$F.PhysicalSectorSize }
    if ($null -eq $N) { return $r }
    $probar = { param($Que, $Accion) try { & $Accion } catch { $r.Errores += , @($Que, $_.Exception.GetBaseException().Message.Trim()) } }
    & $probar 'Tabla de particiones' { $r.Estilo = "$((Get-Disk -Number $N).PartitionStyle)" }
    & $probar 'Particiones' {
        $r.Particiones = @(foreach ($q in @(Get-Partition -DiskNumber $N)) {
            $x = @{ Numero = $q.PartitionNumber; Letra = $null; Tipo = "$($q.Type)"; Inicio = [int64]$q.Offset; Tamano = [int64]$q.Size; Sistema = ''; Total = 0; Libre = 0; Cluster = 0; Salud = ''; Cifrado = '' }
            if ("$($q.DriveLetter)" -match '^[A-Za-z]$') {
                $x.Letra = "$($q.DriveLetter)"
                $v = Get-Volume -DriveLetter $x.Letra -ErrorAction SilentlyContinue
                if ($v) { $x.Sistema = "$($v.FileSystem)"; $x.Total = [int64]$v.Size; $x.Libre = [int64]$v.SizeRemaining; $x.Cluster = [int64]$v.AllocationUnitSize; $x.Salud = "$($v.HealthStatus)" }
                if ($Cifrado.ContainsKey($x.Letra)) { $x.Cifrado = $Cifrado[$x.Letra] }
            }
            $x
        })
    }
    & $probar 'TRIM' { $b = [PulsoDisco.Consulta]::Propiedad($N, 8); if ($b.Length -ge 9) { $r.Trim = $b[8] -ne 0 } }
    & $probar 'Caché de escritura' {
        $b = [PulsoDisco.Consulta]::Propiedad($N, 4)
        if ($b.Length -ge 16) { switch ([BitConverter]::ToInt32($b, 12)) { 1 { $r.Cache = 'desactivada' } 2 { $r.Cache = 'activada' } } }
    }
    if ("$($F.BusType)" -eq 'NVMe') { & $probar 'Ficha NVMe' { $r.IdNvme = ConvertFrom-IdentifyNvme ([PulsoDisco.Consulta]::IdentificarNvme($N)) } }
    elseif ("$($F.BusType)" -ne 'USB') { & $probar 'Ficha SATA' { $r.Ata = ConvertFrom-Identify ([PulsoDisco.Consulta]::IdentificarAta($N)) } }
    return $r
}

function Get-Crudos {
    # Solo consultas. Cada dato que falla queda en Notas y se muestra como "no disponible".
    $unidades = @(Get-CimInstance Win32_DiskDrive)
    $tablas = @{}; $avisoSmart = ''
    foreach ($c in 'FailurePredictData', 'FailurePredictThresholds', 'FailurePredictStatus') {
        try { $tablas[$c] = @(Get-CimInstance -Namespace 'root/wmi' -ClassName "MSStorageDriver_$c") }
        catch { $tablas[$c] = @(); if (-not $avisoSmart) { $avisoSmart = $_.Exception.Message.Trim() } }
    }
    $eventos = $null; $falloEventos = ''
    try { $eventos = @(Get-EventosDisco) } catch { $falloEventos = $_.Exception.Message.Trim() }
    $trim = $null; $falloTrim = ''
    try { $trim = Get-TrimWindows } catch { $falloTrim = $_.Exception.Message.Trim() }
    $cifrado = @{}
    try {
        foreach ($v in @(Get-CimInstance -Namespace 'root/cimv2/Security/MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume)) {
            if ("$($v.DriveLetter)" -match '^([A-Za-z]):') { $l = $Matches[1]; if ($v.ProtectionStatus -eq 1) { $cifrado[$l] = 'cifrada con BitLocker' } elseif ($v.ProtectionStatus -eq 0) { $cifrado[$l] = 'sin cifrar' } }
        }
    } catch { }   # sin administrador o sin BitLocker: no se dice nada del cifrado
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

        $c.Ficha = Get-Ficha $f $n $cifrado
        $c.Ficha.TrimWindows = $trim
        if ($falloTrim) { $c.Ficha.Errores += , @('TRIM en Windows', $falloTrim) }
        if ($null -ne $eventos -and $null -ne $n) { $c.Eventos = Get-ResumenEventos $eventos $n $c.Letras }
        elseif ($falloEventos) { $c.Ficha.Errores += , @('Registro de Windows', $falloEventos) }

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
        $sup = Get-UltimaSuperficie $Historial $l.Huella
        $s.Add(''); $s.Add('Riesgos:')
        foreach ($x in @(Get-Riesgos $l (Get-AjustesPulso) $e $sup)) { $s.Add(('  [{0}] {1}: {2}' -f $x.Nivel, $x.Nombre, $x.Medido)) }
        $s.Add(''); $s.Add('Superficie:')
        if ($sup) {
            $s.Add("  $($sup.Fecha), $(Texto-Superficie $sup)")
            foreach ($z in @($sup.Sectores | Where-Object { $_ })) { $s.Add("    Sector $($z.Sector), $($z.Bytes) bytes: $($PulsoClases[[int]$z.Clase])") }
        } else { $s.Add('  Sin revisar.') }
        $s.Add(''); $s.Add('Características:')
        foreach ($x in @(Get-Caracteristicas $l)) { $s.Add(('  {0,-30} {1}' -f $x.Nombre, $x.Valor)) }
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
        $sup = Get-UltimaSuperficie $Historial $l.Huella
        [void]$s.Append('<h3>Riesgos</h3><div class="t"><table><tr><th>Nivel</th><th>Riesgo</th><th>Lo que se ve</th><th>Qué hacer</th></tr>')
        foreach ($x in @(Get-Riesgos $l (Get-AjustesPulso) $e $sup)) {
            [void]$s.Append("<tr><td style=`"color:$($color[$PulsoRiesgos[$x.Nivel]]);font-weight:600`">$(& $h $x.Nivel)</td><td>$(& $h $x.Nombre)</td><td>$(& $h $x.Medido)</td><td>$(& $h $x.Hacer)</td></tr>")
        }
        [void]$s.Append('</table></div><h3>Superficie</h3>')
        if ($sup) {
            [void]$s.Append("<p>$(& $h $sup.Fecha), $(& $h (Texto-Superficie $sup)).</p>")
            $zs = @($sup.Sectores | Where-Object { $_ })
            if ($zs.Count) { [void]$s.Append('<ul>'); foreach ($z in $zs) { [void]$s.Append("<li>Sector $(& $h $z.Sector), $(& $h $z.Bytes) bytes: $(& $h $PulsoClases[[int]$z.Clase])</li>") }; [void]$s.Append('</ul>') }
        } else { [void]$s.Append('<p>Sin revisar.</p>') }
        [void]$s.Append('<h3>Características</h3><div class="t"><table>')
        foreach ($x in @(Get-Caracteristicas $l)) { [void]$s.Append("<tr><th scope=`"row`">$(& $h $x.Nombre)</th><td>$(& $h $x.Valor)</td><td>$(& $h $x.Explica)</td></tr>") }
        [void]$s.Append('</table></div>')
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

function Test-Admin {
    try { return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { return $false }
}
function Lanzar-Admin($Ruta, $Extra) {
    # Windows muestra su aviso de siempre: el permiso lo das tú, nunca se salta.
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$Ruta`"$Extra"
    $UI.Form.Close()
}
function Pedir-Admin($Ruta = $PulsoRuta, $Extra = '') {
    # Verdadero si ya hay permiso. Si no, ofrece cerrar y volver a abrir con él.
    if ($UI.EsAdmin) { return $true }
    if ((Preguntar "Para esto hace falta permiso de administrador, y esta ventana se abrió sin él.`n`n¿Volver a abrirla con permiso? Windows te pedirá que lo aceptes." 'YesNo' 'Warning') -eq 'Yes') {
        try { Lanzar-Admin $Ruta $Extra } catch { [void](Preguntar 'No se dio el permiso de administrador. No se ha cambiado nada.' 'OK' 'Warning') }
    }
    return $false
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

# ------------------------------------------------------------- Página: Riesgos

function New-Explicacion($Tabla, $Vacio, $Textos) {
    # Tarjeta que explica la fila elegida. $Textos guarda, por fila, un título y un texto.
    $c = New-Tarjeta '' {
        param($g, $c)
        $titulo = $c.Tag.Vacio; $texto = ''
        $t = $UI[$c.Tag.Tabla]; $x = @($UI[$c.Tag.Textos])
        if ($t.CurrentRow -and $t.CurrentRow.Index -lt $x.Count) { $titulo = $x[$t.CurrentRow.Index][0]; $texto = $x[$t.CurrentRow.Index][1] }
        Dibujar-Texto $g $titulo $UI.Tema.Negrita $UI.Tema.Texto 16 10 ($c.ClientSize.Width - 32) 22
        Dibujar-Texto $g $texto $UI.Tema.Normal $UI.Tema.Suave 16 33 ($c.ClientSize.Width - 32) ($c.ClientSize.Height - 40) 'Left, WordBreak, EndEllipsis'
    }
    $c.Tag.Tabla = $Tabla; $c.Tag.Vacio = $Vacio; $c.Tag.Textos = $Textos
    $UI[$Tabla].Tag = $c
    $UI[$Tabla].Add_SelectionChanged({ try { $this.Tag.Refresh() } catch { Avisar-Error $_ 'Al elegir una fila' } })
    return $c
}

function New-PaginaRiesgos {
    $r = New-Rejilla @('100%', 122) @('100%')
    $c = New-Tarjeta 'Qué puede pasar con este disco' $null
    $c.Padding = New-Object Windows.Forms.Padding -ArgumentList 12, 42, 12, 12
    $UI.TablaRiesgos = New-Tabla @(@('Nivel', 38, $false), @('Riesgo', 95, $false), @('Lo que se ve', 230, $false))
    $UI.TablaRiesgos.AccessibleName = 'Riesgos del disco'
    $c.Controls.Add($UI.TablaRiesgos)
    $r.Controls.Add($c, 0, 0)
    $UI.TextosRiesgos = @()
    $r.Controls.Add((New-Explicacion 'TablaRiesgos' 'Elige una fila para ver qué significa y qué hacer' 'TextosRiesgos'), 0, 1)
    return $r
}

function Mostrar-Riesgos {
    $t = $UI.TablaRiesgos; $UI.TextosRiesgos = @(); $t.Rows.Clear()
    $d = Get-DiscoActual
    if (-not $d) { return }
    $lista = @(Get-Riesgos $d.Lectura $UI.Ajustes $d.Evaluacion (Get-UltimaSuperficie $UI.Historial $d.Lectura.Huella))
    $UI.TextosRiesgos = @($lista | ForEach-Object { , @($_.Nombre, "$($_.Explica) Qué hacer: $($_.Hacer)") })
    foreach ($x in $lista) {
        $i = $t.Rows.Add([object[]]@($x.Nivel, $x.Nombre, $x.Medido))
        if ($x.Nivel -ne 'Bajo') { $t.Rows[$i].DefaultCellStyle.ForeColor = $UI.Tema.Estados[$PulsoRiesgos[$x.Nivel]] }
    }
}

# ------------------------------------------------------ Página: Características

function New-PaginaCaracteristicas {
    $r = New-Rejilla @('100%', 92) @('100%')
    $c = New-Tarjeta 'Características' $null
    $c.Padding = New-Object Windows.Forms.Padding -ArgumentList 12, 42, 12, 12
    $UI.TablaFicha = New-Tabla @(@('Grupo', 70, $false), @('Característica', 120, $false), @('Valor', 190, $false))
    $UI.TablaFicha.AccessibleName = 'Características del disco'
    $c.Controls.Add($UI.TablaFicha)
    $r.Controls.Add($c, 0, 0)
    $UI.TextosFicha = @()
    $r.Controls.Add((New-Explicacion 'TablaFicha' 'Elige una fila para ver qué significa' 'TextosFicha'), 0, 1)
    return $r
}

function Mostrar-Caracteristicas {
    $t = $UI.TablaFicha; $UI.TextosFicha = @(); $t.Rows.Clear()
    $d = Get-DiscoActual
    if (-not $d) { return }
    $lista = @(Get-Caracteristicas $d.Lectura)
    $UI.TextosFicha = @($lista | ForEach-Object { , @($_.Nombre, $_.Explica) })
    $grupo = ''
    foreach ($x in $lista) {
        $g = ''
        if ($x.Grupo -ne $grupo) { $g = $x.Grupo; $grupo = $x.Grupo }
        $i = $t.Rows.Add([object[]]@($g, $x.Nombre, $x.Valor))
        if ($x.Valor -eq $ND) { $t.Rows[$i].DefaultCellStyle.ForeColor = $UI.Tema.Suave }
    }
}

# --------------------------------------------------------- Página: Particiones

function New-PaginaParticiones {
    $r = New-Rejilla @(104, '100%', 186) @('100%')
    $UI.PBarra = New-Tarjeta 'Cómo está repartido el disco' {
        param($g, $c)
        $d = Get-DiscoActual
        if (-not $d -or -not $d.Lectura.Ficha -or -not $d.Lectura.Tamano) { return }
        $w = $c.ClientSize.Width - 32; $k = 0
        Dibujar-Caja $g 16 46 $w 38 4 $UI.Tema.Pista $null
        foreach ($q in @($d.Lectura.Ficha.Particiones | Where-Object { $_ })) {
            $x = 16 + $w * ($q.Inicio / $d.Lectura.Tamano); $a = [Math]::Max([double]3, $w * ($q.Tamano / $d.Lectura.Tamano) - 2)
            $color = @($UI.Tema.Acento, $UI.Tema.Mixta, $UI.Tema.Lateral)[$k % 3]; $k++
            Dibujar-Caja $g $x 46 $a 38 4 $color $null
            $n = "$($q.Numero)"
            if ($q.Letra) { $n = "$($q.Letra):" }
            if ($a -ge 34) { Dibujar-Texto $g $n $UI.Tema.Negrita ([Drawing.Color]::White) ($x + 6) 46 ($a - 10) 38 'Left, VerticalCenter, EndEllipsis' }
        }
    }
    $r.Controls.Add($UI.PBarra, 0, 0)

    $c = New-Tarjeta 'Tamaños exactos' $null
    $c.Padding = New-Object Windows.Forms.Padding -ArgumentList 12, 42, 12, 10
    $UI.TablaPart = New-Tabla @(@('Partición', 85, $false), @('Contenido', 80, $false), @('En Windows', 78, $true), @('Fabricante', 75, $true), @('MB en Windows', 105, $true), @('Bytes exactos', 105, $true))
    $UI.TablaPart.AccessibleName = 'Particiones del disco'
    $c.Controls.Add($UI.TablaPart)
    $r.Controls.Add($c, 0, 1)

    $k = New-Tarjeta 'Partición del tamaño exacto' {
        param($g, $c)
        $x = 404; $w = $c.ClientSize.Width - $x - 16; $p = $UI.PPlan
        if (-not $p) { return }
        $color = $UI.Tema.Estados['Precaución']
        if ($p.Cabe) { $color = $UI.Tema.Estados['Bueno'] }
        Dibujar-Texto $g ('{0} MB en Windows' -f $p.MB) $UI.Tema.Dato $UI.Tema.Acento $x 38 $w 38
        Dibujar-Texto $g ('Son {0:N0} bytes: {1:N2} GB de fabricante. Windows mostrará unos {2:N2} GB.' -f $p.Bytes, $p.GB, $p.GiB) $UI.Tema.Normal $UI.Tema.Texto $x 80 $w 42 'Left, WordBreak, EndEllipsis'
        Dibujar-Texto $g $p.Motivo $UI.Tema.Negrita $color $x 124 $w 42 'Left, WordBreak, EndEllipsis'
    }
    $k.Padding = New-Object Windows.Forms.Padding -ArgumentList 14, 46, 0, 8
    $f = New-Fila
    $f.Dock = 'Left'; $f.Width = 380
    $UI.PCantidad = New-Numero 100 0 100000
    $UI.PCantidad.DecimalPlaces = 2; $UI.PCantidad.Width = 110
    $UI.PUnidad = New-Lista @($PulsoUnidades.Keys) 226
    Add-Campo $f 'Quiero' $UI.PCantidad
    Add-Campo $f 'Medido en' $UI.PUnidad
    $UI.PBoton = New-Boton 'Crear la partición' $true
    $UI.PBoton.Width = 190; $UI.PBoton.Margin = New-Object Windows.Forms.Padding -ArgumentList 2, 8, 0, 0
    $UI.PBoton.Add_Click({ try { Pulsar-Crear } catch { Avisar-Error $_ 'Al crear la partición'; [void](Preguntar "No se pudo crear.`n`n$($UI.UltimoError)" 'OK' 'Error') } })
    $f.Controls.Add($UI.PBoton)
    $UI.PCantidad.Add_ValueChanged({ try { Calcular-Particion } catch { Avisar-Error $_ 'Al calcular' } })
    $UI.PUnidad.Add_SelectedIndexChanged({ try { Calcular-Particion } catch { Avisar-Error $_ 'Al calcular' } })
    $k.Controls.Add($f)
    $UI.PCalculo = $k
    $r.Controls.Add($k, 0, 2)
    return $r
}

function Calcular-Particion {
    $d = Get-DiscoActual; $UI.PPlan = $null
    if ($d -and $d.Lectura.Ficha -and $d.Lectura.Tamano) {
        $f = $d.Lectura.Ficha
        $UI.PPlan = Get-PlanParticion ([decimal]$UI.PCantidad.Value) "$($UI.PUnidad.SelectedItem)" $f.Particiones $d.Lectura.Tamano $f.Estilo
        if (@($f.Errores | Where-Object { $_ -and $_[0] -eq 'Particiones' }).Count) { $UI.PPlan.Cabe = $false; $UI.PPlan.Reducir = $null; $UI.PPlan.Motivo = 'No se pudieron leer las particiones: no se sabe si cabe.' }
    }
    $UI.PBoton.Text = 'Crear la partición'
    if ($UI.PPlan -and $UI.PPlan.Reducir) { $UI.PBoton.Text = "Reducir $($UI.PPlan.Reducir.Letra): y crear" }
    $UI.PCalculo.Refresh()
}

function Mostrar-Particiones {
    $t = $UI.TablaPart; $t.Rows.Clear()
    $d = Get-DiscoActual
    if ($d -and $d.Lectura.Ficha -and $d.Lectura.Tamano) {
        $l = $d.Lectura
        $medidas = { param($b) @(('{0:N2} GB' -f ($b / 1GB)), ('{0:N2} GB' -f ($b / 1e9)), ('{0:N0}' -f [Math]::Floor($b / 1MB)), ('{0:N0}' -f $b)) }
        $filas = @($l.Ficha.Particiones | Where-Object { $_ } | ForEach-Object {
            $n = "Partición $($_.Numero)"
            if ($_.Letra) { $n = "Unidad $($_.Letra):" }
            $que = $_.Sistema
            if (-not $que) { $que = $_.Tipo }
            [pscustomobject]@{ Inicio = $_.Inicio; Celdas = @($n, (Texto-Dato $que)) + (& $medidas $_.Tamano) }
        })
        if (-not @($l.Ficha.Errores | Where-Object { $_ -and $_[0] -eq 'Particiones' }).Count) {
            $filas += @(Get-Huecos $l.Ficha.Particiones $l.Tamano | ForEach-Object { [pscustomobject]@{ Inicio = $_.Inicio; Celdas = @('Sin asignar', 'Libre') + (& $medidas $_.Tamano) } })
        }
        foreach ($x in @($filas | Sort-Object { [int64]$_.Inicio })) { [void]$t.Rows.Add([object[]]$x.Celdas) }
        [void]$t.Rows.Add([object[]](@('Disco entero', '') + (& $medidas $l.Tamano)))
    }
    Calcular-Particion
}

# --------------------------------------------------------------- Página: Copia

function New-PaginaCopia {
    $r = New-Rejilla @(176, '100%') @('100%')
    $c = New-Tarjeta 'Copiar el disco entero a otro disco' {
        param($g, $c)
        $t = 'Guarda una imagen completa del disco elegido arriba dentro de otro disco, sin borrar lo que ya tenga. Con ella puedes recuperar Windows, programas y archivos. Para un disco que arranque al enchufarlo, usa Clonar.'
        Dibujar-Texto $g $t $UI.Tema.Normal $UI.Tema.Texto 16 40 ($c.ClientSize.Width - 32) 62 'Left, WordBreak, EndEllipsis'
    }
    $c.Padding = New-Object Windows.Forms.Padding -ArgumentList 14, 104, 12, 8
    $f = New-Fila
    $UI.CDestino = New-Lista @() 340
    Add-Campo $f 'Guardar en' $UI.CDestino
    $UI.CBoton = New-Boton 'Hacer la copia' $true
    $UI.CBoton.Width = 160; $UI.CBoton.Margin = New-Object Windows.Forms.Padding -ArgumentList 0, 18, 0, 0
    $UI.CBoton.Add_Click({ try { Pulsar-Copia } catch { Avisar-Error $_ 'Al copiar el disco'; [void](Preguntar "No se pudo empezar.`n`n$($UI.UltimoError)" 'OK' 'Error') } })
    $f.Controls.Add($UI.CBoton)
    $c.Controls.Add($f)
    $r.Controls.Add($c, 0, 0)
    $m = New-Tarjeta 'Avance' $null
    $m.Padding = New-Object Windows.Forms.Padding -ArgumentList 16, 42, 12, 12
    $UI.CLog = New-Object Windows.Forms.RichTextBox
    $UI.CLog.Dock = 'Fill'; $UI.CLog.ReadOnly = $true; $UI.CLog.BorderStyle = 'None'; $UI.CLog.BackColor = $UI.Tema.Tarjeta
    $UI.CLog.Font = $UI.Tema.Normal; $UI.CLog.AccessibleName = 'Avance de la copia'
    $m.Controls.Add($UI.CLog)
    $r.Controls.Add($m, 0, 1)
    return $r
}

function Escribir-Copia($Texto, $Nivel, $Caja = $UI.CLog) {
    $color = $UI.Tema.Texto
    if ($Nivel) { $color = $UI.Tema.Estados[$Nivel] }
    $l = $Caja
    $l.SelectionStart = $l.TextLength; $l.SelectionFont = $UI.Tema.Normal; $l.SelectionColor = $color; $l.AppendText("$Texto`n")
    $l.SelectionStart = $l.TextLength; $l.ScrollToCaret()
}

function Mostrar-Copia {
    if ($UI.Copia) { return }
    $antes = "$($UI.CDestino.SelectedItem)"; $d = Get-DiscoActual
    $UI.CDestino.Items.Clear(); $UI.CUnidades = @()
    if (-not $d) { return }
    $UI.CUnidades = @(Get-Unidades | Where-Object { @($d.Lectura.Letras) -notcontains $_.Name.Substring(0, 1) })
    foreach ($u in $UI.CUnidades) { [void]$UI.CDestino.Items.Add(('{0}  ({1:N1} GB libres, {2})' -f $u.Name.Substring(0, 2), ($u.AvailableFreeSpace / 1GB), $u.DriveFormat)) }
    if ($UI.CDestino.Items.Count) { $UI.CDestino.SelectedIndex = 0; for ($i = 0; $i -lt $UI.CDestino.Items.Count; $i++) { if ("$($UI.CDestino.Items[$i])" -eq $antes) { $UI.CDestino.SelectedIndex = $i } } }
}

function Pulsar-Copia {
    if ($UI.Copia) {
        if ((Preguntar 'La copia está en marcha. Si la paras, la imagen quedará incompleta y no servirá. ¿Parar?' 'YesNo' 'Warning') -ne 'Yes') { return }
        $UI.Copia.Puente.Parada = $true; $UI.CBoton.Enabled = $false; Escribir-Copia 'Parando…'
        & "$env:SystemRoot\System32\wbadmin.exe" stop job -quiet | Out-Null
        return
    }
    if ($SinVelocidad) { [void](Preguntar 'En modo simulación no se copia nada. Pasa a modo real en el optimizador y vuelve a abrir esta ventana.'); return }
    $o = Get-Ocupado
    if ($o) { [void](Preguntar "Espera a que termine $o."); return }
    $d = Get-DiscoActual
    if (-not $d) { [void](Preguntar 'No hay ningún disco elegido.'); return }
    if ($UI.CDestino.SelectedIndex -lt 0) { [void](Preguntar 'Conecta otro disco con formato NTFS y pulsa Actualizar.'); return }
    if (-not (Pedir-Admin)) { return }
    $programa = "$env:SystemRoot\System32\wbadmin.exe"
    if (-not (Test-Path -LiteralPath $programa)) { [void](Preguntar 'Este Windows no trae la herramienta de copia (wbadmin). No se hizo nada.' 'OK' 'Warning'); return }
    $u = $UI.CUnidades[$UI.CDestino.SelectedIndex]; $letra = $u.Name.Substring(0, 1)
    $motivo = Test-DestinoCopia $d.Lectura $letra $u.DriveFormat $u.AvailableFreeSpace (Test-Path -LiteralPath "${letra}:\WindowsImageBackup")
    if ($motivo) { [void](Preguntar $motivo 'OK' 'Warning'); return }
    $texto = "Se va a guardar en ${letra}: una imagen completa de $($d.Lectura.Modelo).`n`nOcupará unos {0:N1} GB y puede tardar bastante. No se borra ni se formatea ${letra}:, y el disco original no cambia.`n`nNo apagues el equipo ni desconectes el disco. ¿Empezar?" -f ((Get-TamanoCopia $d.Lectura) / 1GB)
    if ((Preguntar $texto 'YesNo' 'Warning') -ne 'Yes') { return }
    $orden = @(Get-OrdenCopia $d.Lectura $letra $env:SystemDrive)
    $puente = [hashtable]::Synchronized(@{ Salida = (New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'); Codigo = $null; Parada = $false })
    $ps = [powershell]::Create()
    [void]$ps.AddScript({
        param($Programa, $Orden, $Puente)
        & $Programa @Orden | ForEach-Object { if ("$_".Trim()) { $Puente.Salida.Enqueue("$_".Trim()) } }
        $Puente.Codigo = $LASTEXITCODE
    }.ToString()).AddArgument($programa).AddArgument($orden).AddArgument($puente)
    $UI.CLog.Clear(); Escribir-Copia "Copiando $($d.Lectura.Modelo) a ${letra}:"
    Anotar-Pulso 'INICIO' "copia completa de $($d.Lectura.Modelo) a ${letra}:"
    $UI.Copia = @{ Ps = $ps; Puente = $puente; Letra = $letra; Modelo = $d.Lectura.Modelo; Espera = $ps.BeginInvoke() }
    $UI.CBoton.Text = 'Parar la copia'
}

function Seguir-Copia {
    $c = $UI.Copia; $x = ''; $acabo = $c.Espera.IsCompleted; $n = 0
    while ($n -lt 50 -and $c.Puente.Salida.TryDequeue([ref]$x)) { Escribir-Copia $x; $n++ }
    if (-not $acabo -or -not $c.Puente.Salida.IsEmpty) { return }
    $UI.Copia = $null; $UI.CBoton.Text = 'Hacer la copia'; $UI.CBoton.Enabled = $true
    $fallo = ''
    try { [void]$c.Ps.EndInvoke($c.Espera) } catch { $fallo = $_.Exception.GetBaseException().Message } finally { $c.Ps.Dispose() }
    # Solo se da por buena si Windows dice que terminó bien Y la imagen está en el destino.
    $imagen = @()
    try { $imagen = @(Get-ChildItem -LiteralPath "$($c.Letra):\WindowsImageBackup" -Recurse -File -Force | Where-Object { $_.Extension -match '^\.vhdx?$' }) } catch { if (-not $fallo) { $fallo = $_.Exception.Message } }
    if ($c.Puente.Parada) { Escribir-Copia 'Copia parada. La imagen está incompleta y no sirve para recuperar.' 'Precaución'; Anotar-Pulso 'CANCELADO' 'copia completa del disco' }
    elseif ($c.Puente.Codigo -eq 0 -and $imagen.Count) {
        Escribir-Copia "Copia terminada en $($c.Letra):\WindowsImageBackup. No cambies el nombre de esa carpeta si quieres recuperarla." 'Bueno'
        Escribir-Copia 'Para recuperar: arranca con un USB de Windows > Reparar el equipo > Recuperación de imagen del sistema. Recuperar SÍ borra el disco donde se restaura.'
        Anotar-Pulso 'HECHO' "copia completa de $($c.Modelo) en $($c.Letra):"
    } else {
        $m = "La copia FALLÓ (código $(Texto-Dato $c.Puente.Codigo)). $fallo Lee los mensajes de arriba; no cuentes con esa imagen."
        Escribir-Copia $m 'Malo'; Anotar-Pulso 'ERROR' "copia completa: $m"
    }
    Mostrar-Copia
}

# -------------------------------------------------------------- Página: Clonar

function New-PaginaClonar {
    $r = New-Rejilla @(222, 84, '100%') @('100%')
    $c = New-Tarjeta 'Clonar Windows a otro disco' {
        param($g, $c)
        $t = 'Copia Windows, programas y archivos a otro disco y lo prepara para arrancar. BORRA TODO lo que tenga el disco nuevo. El original no se borra.'
        Dibujar-Texto $g $t $UI.Tema.Normal $UI.Tema.Texto 16 40 ($c.ClientSize.Width - 32) 44 'Left, WordBreak, EndEllipsis'
    }
    $c.Padding = New-Object Windows.Forms.Padding -ArgumentList 14, 90, 12, 8
    $f = New-Fila
    $UI.KDestino = New-Lista @() 400
    Add-Campo $f 'Disco nuevo (se borrará entero)' $UI.KDestino
    $UI.KEstilo = New-Lista @('MBR (equipos con BIOS)', 'GPT (equipos con UEFI)') 330
    Add-Campo $f 'Formato de arranque' $UI.KEstilo
    $UI.KBoton = New-Boton 'Clonar' $true
    $UI.KBoton.Width = 150; $UI.KBoton.Margin = New-Object Windows.Forms.Padding -ArgumentList 2, 10, 16, 0
    $UI.KBoton.Add_Click({ try { Pulsar-Clon } catch { Avisar-Error $_ 'Al clonar'; [void](Preguntar "No se pudo empezar. No se ha borrado nada.`n`n$($UI.UltimoError)" 'OK' 'Error') } })
    $UI.KAmpliar = New-Object Windows.Forms.CheckBox
    $UI.KAmpliar.Text = 'Dar a C: todo el espacio que sobre en el disco nuevo'; $UI.KAmpliar.Checked = $true; $UI.KAmpliar.Font = $UI.Tema.Normal
    $UI.KAmpliar.Size = New-Object Drawing.Size -ArgumentList 400, 28; $UI.KAmpliar.Margin = New-Object Windows.Forms.Padding -ArgumentList 0, 16, 0, 0
    $UI.KProbar = New-Boton 'Probar sin riesgo' $false
    $UI.KProbar.Margin = New-Object Windows.Forms.Padding -ArgumentList 0, 10, 16, 0
    $UI.KProbar.Add_Click({ try { Pulsar-ProbarClon } catch { Avisar-Error $_ 'Al probar el clonador'; [void](Preguntar "No se pudo empezar.`n`n$($UI.UltimoError)" 'OK' 'Error') } })
    $f.Controls.Add($UI.KBoton); $f.Controls.Add($UI.KProbar); $f.Controls.Add($UI.KAmpliar)
    $c.Controls.Add($f)
    $r.Controls.Add($c, 0, 0)
    $UI.KAvance = New-Tarjeta '' {
        param($g, $c)
        $w = $c.ClientSize.Width - 32
        Dibujar-Texto $g $UI.KTexto $UI.Tema.Normal $UI.Tema.Texto 16 14 $w 24
        Dibujar-Caja $g 16 48 $w 8 4 $UI.Tema.Pista $null
        if ($UI.KProgreso -gt 0) { Dibujar-Caja $g 16 48 ($w * $UI.KProgreso / 100) 8 4 $UI.Tema.Acento $null }
    }
    $r.Controls.Add($UI.KAvance, 0, 1)
    $m = New-Tarjeta 'Avance' $null
    $m.Padding = New-Object Windows.Forms.Padding -ArgumentList 16, 42, 12, 12
    $UI.KLog = New-Object Windows.Forms.RichTextBox
    $UI.KLog.Dock = 'Fill'; $UI.KLog.ReadOnly = $true; $UI.KLog.BorderStyle = 'None'; $UI.KLog.BackColor = $UI.Tema.Tarjeta
    $UI.KLog.Font = $UI.Tema.Normal; $UI.KLog.AccessibleName = 'Avance del clonado'
    $m.Controls.Add($UI.KLog)
    $r.Controls.Add($m, 0, 2)
    $UI.KArranque = Get-Arranque
    if ((Get-FormatoRecomendado $UI.KArranque) -eq 'GPT') { $UI.KEstilo.SelectedIndex = 1 }
    if ($UI.KArranque -eq 0) { $UI.KTexto = 'No se pudo saber si este equipo arranca en modo BIOS o UEFI. Compruébalo antes de elegir.' }
    else { $UI.KTexto = "Este equipo ha arrancado en modo $(@('', 'BIOS', 'UEFI')[$UI.KArranque]). Formato recomendado: $(Get-FormatoRecomendado $UI.KArranque)." }
    return $r
}

function Poner-Clon($Texto, $Progreso) { $UI.KTexto = $Texto; $UI.KProgreso = $Progreso; $UI.KAvance.Refresh() }

function Mostrar-Clonar {
    if ($UI.Clon) { return }
    $antes = "$($UI.KDestino.SelectedItem)"
    $UI.KDiscos = @($UI.Discos | Where-Object { $null -ne $_.Lectura.Numero -and @($_.Lectura.Letras) -notcontains "$env:SystemDrive".TrimEnd(':') })
    $UI.KDestino.Items.Clear(); $k = -1
    foreach ($d in $UI.KDiscos) {
        $t = "Disco $($d.Lectura.Numero): $($d.Lectura.Modelo), $(Texto-Tamano $d.Lectura.Tamano)"
        [void]$UI.KDestino.Items.Add($t); if ($t -eq $antes) { $k = $UI.KDestino.Items.Count - 1 }
    }
    $UI.KDestino.SelectedIndex = $k        # nunca se elige solo un disco que se va a borrar
}

function Pedir-Frase($Texto, $Frase) {
    # Ventana que obliga a escribir la frase exacta. Devuelve verdadero solo si coincide.
    $v = New-Object Windows.Forms.Form
    $v.Text = 'Confirmar el borrado'; $v.StartPosition = 'CenterParent'; $v.FormBorderStyle = 'FixedDialog'; $v.MaximizeBox = $false; $v.MinimizeBox = $false
    $v.ClientSize = New-Object Drawing.Size -ArgumentList 600, 470; $v.BackColor = $UI.Tema.Tarjeta; $v.Font = $UI.Tema.Normal
    $e = New-Object Windows.Forms.TextBox
    $e.Multiline = $true; $e.ReadOnly = $true; $e.ScrollBars = 'Vertical'; $e.BorderStyle = 'None'; $e.BackColor = $UI.Tema.Tarjeta; $e.TabStop = $false
    $e.Text = $Texto.Replace("`n", "`r`n"); $e.Location = New-Object Drawing.Point -ArgumentList 18, 16; $e.Size = New-Object Drawing.Size -ArgumentList 564, 330
    $p = New-Object Windows.Forms.Label
    $p.Text = "Para borrar el disco nuevo y clonar, escribe: $Frase"; $p.Font = $UI.Tema.Negrita; $p.Location = New-Object Drawing.Point -ArgumentList 18, 356; $p.Size = New-Object Drawing.Size -ArgumentList 564, 22
    $x = New-Object Windows.Forms.TextBox
    $x.Location = New-Object Drawing.Point -ArgumentList 18, 382; $x.Width = 300; $x.AccessibleName = 'Frase de confirmación'
    $si = New-Boton 'Borrar y clonar' $true; $si.Location = New-Object Drawing.Point -ArgumentList 270, 420; $si.DialogResult = 'OK'
    $no = New-Boton 'Cancelar' $false; $no.Location = New-Object Drawing.Point -ArgumentList 432, 420; $no.DialogResult = 'Cancel'
    foreach ($c in $e, $p, $x, $si, $no) { $v.Controls.Add($c) }
    $v.CancelButton = $no; $v.ActiveControl = $x
    try { return ("$($v.ShowDialog($UI.Form))" -eq 'OK' -and $x.Text.Trim() -ceq $Frase) } finally { $v.Dispose() }
}

function Get-Ocupado {
    # Qué trabajo está en marcha, para no mezclar dos.
    if ($UI.Clon) { return 'el clonado' }
    if ($UI.Crea) { return 'la creación de la partición' }
    if ($UI.Copia) { return 'la copia del disco' }
    if ($UI.Motor) { return 'la prueba de velocidad' }
    if ($UI.Escaner) { return 'la revisión de superficie' }
    if ($UI.Lectura -or $UI.Archivos) { return 'la lectura en curso' }
}

function Pulsar-ProbarClon {
    # Clona entre dos discos virtuales propios, en otra ventana. No toca los discos de verdad.
    $o = Get-Ocupado
    if ($o) { [void](Preguntar "Espera a que termine $o."); return }
    if ($SinVelocidad) { [void](Preguntar 'En modo simulación no se crean archivos. Pasa a modo real en el optimizador y vuelve a abrir esta ventana.'); return }
    if (-not (Pedir-Admin)) { return }
    if ((Preguntar "Se crearán dos discos virtuales (archivos) y se clonará uno en otro, en MBR y en GPT. Tus discos no se tocan.`n`nHacen falta 4 GB libres y se borra todo al acabar. ¿Empezar?" 'YesNo') -ne 'Yes') { return }
    Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -NoExit -ExecutionPolicy Bypass -File `"$(Join-Path (Split-Path $PulsoRuta) 'PruebasClonador.ps1')`""
    Anotar-Pulso 'INICIO' 'prueba del clonador con discos virtuales'
}

function Pulsar-Clon {
    if ($UI.Clon) {
        if ((Preguntar 'Si paras ahora, el disco nuevo quedará incompleto y no arrancará. El original no se ha tocado. ¿Parar?' 'YesNo' 'Warning') -ne 'Yes') { return }
        if (-not $UI.Clon) { return }
        $UI.Clon.Puente.Parada = $true; $m = $UI.Clon.Puente.Motor; if ($m) { $m.Cancelar() }
        $UI.KBoton.Enabled = $false; Poner-Clon 'Parando…' $UI.KProgreso
        return
    }
    $o = Get-Ocupado
    if ($o) { [void](Preguntar "Espera a que termine $o."); return }
    if ($UI.KDestino.SelectedIndex -lt 0) { [void](Preguntar 'Conecta el disco nuevo, pulsa Actualizar y elígelo en la lista.'); return }
    $estilo = @('MBR', 'GPT')[$UI.KEstilo.SelectedIndex]
    $origen = Get-OrigenClon; $destino = Get-FichaDisco $UI.KDiscos[$UI.KDestino.SelectedIndex].Lectura.Numero
    $plan = Get-PlanClon $origen $destino $estilo ([bool]$UI.KAmpliar.Checked)
    if (-not $plan.Vale) { [void](Preguntar "$($plan.Motivo)`n`nNo se ha borrado nada." 'OK' 'Warning'); return }
    $tiene = @($destino.Particiones | Where-Object { $_.Letra } | ForEach-Object { '  {0}: {1} {2}, {3:N1} GB ocupados' -f $_.Letra, $_.Etiqueta, $_.Sistema, ($_.Usado / 1GB) })
    if (-not $tiene.Count) { $tiene = @("  No tiene unidades con letra ($(@($destino.Particiones).Count) particiones).") }
    $texto = "ORIGINAL (solo se lee)`n  Disco $($origen.Numero): $($origen.Modelo), $(Texto-Tamano $origen.Tamano)`n`nSE BORRARÁ TODO, SIN VUELTA ATRÁS`n  Disco $($destino.Numero): $($destino.Modelo), $(Texto-Tamano $destino.Tamano)`n$($tiene -join "`n")`n`nQUEDARÁ ASÍ, EN FORMATO $estilo`n  $(@(Get-TextoPlan $plan) -join "`n  ")"
    $aviso = Get-AvisoFormato $estilo $UI.KArranque
    if ($aviso) { $texto += "`n`n$aviso" }
    $texto += "`n`nPuede tardar horas. Deja el cargador puesto, cierra los programas y no desconectes ningún disco."
    if ($SinVelocidad) { [void](Preguntar "SIMULACIÓN: no se hace nada. En modo real pasaría esto:`n`n$texto"); return }
    if (-not (Pedir-Admin)) { return }
    if (-not (Pedir-Frase $texto (Get-FraseClon $destino))) { [void](Preguntar 'No se escribió la frase exacta. No se ha borrado nada.'); return }
    $puente = [hashtable]::Synchronized(@{ Cola = (New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'); Motor = $null; Paso = 'Empezando…'; Parada = $false; Resultado = $null; Error = ''; Borrado = $false; Avisos = @() })
    $ps = [powershell]::Create()
    [void]$ps.AddScript({ param($Ruta, $Plan, $Puente) . $Ruta; Invoke-Clonado $Plan $Puente }.ToString()).AddArgument((Join-Path (Split-Path $PulsoRuta) 'Clonador.ps1')).AddArgument($plan).AddArgument($puente)
    $UI.KLog.Clear(); Escribir-Copia "De $($origen.Modelo) a $($destino.Modelo), formato $estilo" $null $UI.KLog
    Anotar-Pulso 'INICIO' "clonado de $($origen.Modelo) a $($destino.Modelo) (disco $($destino.Numero)), $estilo"
    $UI.KReloj = [Diagnostics.Stopwatch]::StartNew(); $UI.KBoton.Text = 'Parar'
    $UI.Clon = @{ Ps = $ps; Puente = $puente; Modelo = $destino.Modelo; Espera = $ps.BeginInvoke() }
}

function Seguir-Clon {
    $k = $UI.Clon; $p = $k.Puente; $x = ''; $acabo = $k.Espera.IsCompleted
    while ($p.Cola.TryDequeue([ref]$x)) { Escribir-Copia $x $(if ($x -like 'AVISO*') { 'Precaución' }) $UI.KLog }
    if (-not $acabo) {
        if (-not $UI.KBoton.Enabled) { return }
        $m = $p.Motor
        if ($m -and $m.Total -gt 0) {
            $queda = ''
            if ($m.MBs -gt 0 -and $m.Hechos -gt 200MB) { $queda = ', faltan unos {0:N0} minutos de este paso' -f [Math]::Ceiling(($m.Total - $m.Hechos) / 1e6 / $m.MBs / 60) }
            Poner-Clon ('{0} {1:N1} de {2:N1} GB, {3:N0} MB/s{4}' -f $(if ($m.Fase -eq 'comprobando') { 'Comprobando' } else { 'Copiando' }), ($m.Hechos / 1GB), ($m.Total / 1GB), $m.MBs, $queda) (100.0 * $m.Hechos / $m.Total)
        } elseif ($UI.KTexto -ne $p.Paso) { Poner-Clon $p.Paso 0 }
        return
    }
    $UI.Clon = $null; $UI.KBoton.Text = 'Clonar'; $UI.KBoton.Enabled = $true; $fallo = "$($p.Error)"
    try { [void]$k.Ps.EndInvoke($k.Espera) } catch { if (-not $fallo) { $fallo = $_.Exception.GetBaseException().Message } } finally { $k.Ps.Dispose() }
    $como = 'El disco nuevo no se llegó a borrar.'
    if ($p.Borrado) { $como = 'El disco nuevo ha quedado incompleto: no lo uses. Puedes volver a clonar encima. El original no se ha borrado.' }
    if ($p.Resultado -eq 'hecho') {
        Poner-Clon ('Clonado. Tiempo: {0:N0} min. Falta comprobar que arranca.' -f [Math]::Ceiling($UI.KReloj.Elapsed.TotalMinutes)) 100
        Escribir-Copia 'Los datos copiados coinciden con el original y el arranque está preparado.' 'Bueno' $UI.KLog
        Escribir-Copia 'Ahora apaga el equipo, deja conectado solo el disco nuevo y comprueba que arranca. No borres el original hasta verlo funcionar.' $null $UI.KLog
        Anotar-Pulso 'HECHO' "clonado en $($k.Modelo)"
    } elseif ($p.Resultado -eq 'parado') {
        Poner-Clon 'Parado por ti.' 0; Escribir-Copia "Parado por ti. $como" 'Precaución' $UI.KLog; Anotar-Pulso 'CANCELADO' "clonado en $($k.Modelo). $como"
    } else {
        Poner-Clon 'El clonado FALLÓ.' 0; Escribir-Copia "El clonado FALLÓ: $(Texto-Dato $fallo) $como" 'Malo' $UI.KLog; Anotar-Pulso 'ERROR' "clonado: $fallo $como"
    }
    if ($p.Borrado) { Iniciar-Lectura }
}

function Pulsar-Crear {
    $o = Get-Ocupado; $d = Get-DiscoActual; $p = $UI.PPlan
    if ($o) { [void](Preguntar "Espera a que termine $o."); return }
    if (-not $d -or -not $p -or $null -eq $d.Lectura.Numero) { [void](Preguntar 'No hay ningún disco elegido.'); return }
    $m = $p.Reducir
    if (-not $p.Cabe -and -not $m) { [void](Preguntar "$($p.Motivo)`n`nNo se ha cambiado nada." 'OK' 'Warning'); return }
    $texto = "Se va a crear en el disco $($d.Lectura.Numero), $($d.Lectura.Modelo), una partición NTFS vacía de {0:N0} MB ({1:N0} bytes exactos).`n`nSolo usa espacio sin asignar; las particiones que ya tienes no se tocan." -f $p.MB, $p.Bytes
    $final = '¿Crearla?'
    if ($m) {
        $texto = "Se reducirá {0}: de {1:N2} a {2:N2} GB y detrás se creará una partición NTFS vacía de {3:N0} MB, en el disco $($d.Lectura.Numero), $($d.Lectura.Modelo).`n`nTus archivos se quedan en {0}:, pero Windows puede moverlos dentro del disco. Si el equipo se apaga a mitad, puedes perder datos: guarda antes una copia de lo importante y conecta el cargador.`n`nPrimero se revisa {0}: y, si algo no está bien, no se cambia nada. Puede tardar varios minutos." -f $m.Letra, ($m.TamActual / 1GB), ($m.TamNuevo / 1GB), $p.MB
        $final = "¿Reducir $($m.Letra): y crear la partición?"
    }
    if ($SinVelocidad) { [void](Preguntar "SIMULACIÓN: no se hace nada. Para hacerlo, pasa a modo real en el optimizador y vuelve a abrir esta ventana.`n`n$texto"); return }
    if (-not (Pedir-Admin)) { return }
    if ((Preguntar "$texto`n`n$final" 'YesNo' 'Warning') -ne 'Yes') { return }
    $ficha = Get-FichaDisco $d.Lectura.Numero
    if ($ficha.Tamano -ne $d.Lectura.Tamano) { [void](Preguntar 'El disco ha cambiado. Pulsa Actualizar. No se hizo nada.' 'OK' 'Warning'); return }
    $ps = [powershell]::Create()
    if ($m) {
        [void]$ps.AddScript({ param($Ruta, $Ficha, $Parte, $Nuevo, $Inicio, $Bytes) . $Ruta; Invoke-ReducirYCrear $Ficha $Parte $Nuevo $Inicio $Bytes 'Datos' }.ToString()).AddArgument((Join-Path (Split-Path $PulsoRuta) 'Clonador.ps1')).AddArgument($ficha).AddArgument($m.InicioParte).AddArgument($m.TamNuevo).AddArgument($m.Inicio).AddArgument($m.Bytes)
        Anotar-Pulso 'INICIO' "reducir $($m.Letra): y crear partición de $($p.MB) MB en $($d.Lectura.Modelo)"
        $UI.PBoton.Enabled = $false; $UI.Estado.Text = "Revisando y reduciendo $($m.Letra):… Puede tardar varios minutos. No apagues el equipo."
        $UI.Crea = @{ Ps = $ps; Espera = $ps.BeginInvoke() }
        return
    }
    [void]$ps.AddScript({ param($Ruta, $Ficha, $Inicio, $Bytes) . $Ruta; New-ParticionLibre $Ficha $Inicio $Bytes 'Datos' }.ToString()).AddArgument((Join-Path (Split-Path $PulsoRuta) 'Clonador.ps1')).AddArgument($ficha).AddArgument($p.Inicio).AddArgument($p.Bytes)
    Anotar-Pulso 'INICIO' "crear partición de $($p.MB) MB en $($d.Lectura.Modelo)"
    $UI.PBoton.Enabled = $false; $UI.Estado.Text = 'Creando la partición…'
    $UI.Crea = @{ Ps = $ps; Espera = $ps.BeginInvoke() }
}

function Terminar-Crear {
    $k = $UI.Crea; $UI.Crea = $null; $UI.PBoton.Enabled = $true; $r = $null; $m = ''
    try { $r = @($k.Ps.EndInvoke($k.Espera))[0] } catch { $m = $_.Exception.GetBaseException().Message } finally { $k.Ps.Dispose() }
    if ($r -and -not $m) {
        $UI.Estado.Text = 'Partición creada: {0}: con {1:N0} bytes.' -f $r.Letra, $r.Tamano
        if ($r.Reducida) { $UI.Estado.Text += ' {0}: mide ahora {1:N2} GB.' -f $r.Reducida, ($r.TamReducida / 1GB) }
        Anotar-Pulso 'HECHO' $UI.Estado.Text; [void](Preguntar $UI.Estado.Text)
    } else {
        $UI.Estado.Text = 'No se completó la partición.'
        Anotar-Pulso 'ERROR' "crear partición: $m"; [void](Preguntar "No se completó.`n`n$m" 'OK' 'Error')
    }
    Iniciar-Lectura
}

# ---------------------------------------------------------- Página: Superficie

$PulsoColumnas = 48; $PulsoFilas = 12

function New-PaginaSuperficie {
    $r = New-Rejilla @(96, '56%', '44%') @('100%')
    $c = New-Tarjeta '' {
        param($g, $c)
        $x = 366; $w = $c.ClientSize.Width - $x - 16
        Dibujar-Texto $g $UI.STexto $UI.Tema.Normal $UI.Tema.Texto $x 12 $w 42 'Left, WordBreak, EndEllipsis'
        Dibujar-Caja $g $x 62 $w 8 4 $UI.Tema.Pista $null
        if ($UI.SProgreso -gt 0) { Dibujar-Caja $g $x 62 ($w * $UI.SProgreso / 100) 8 4 $UI.Tema.Acento $null }
    }
    $c.Padding = New-Object Windows.Forms.Padding -ArgumentList 14, 14, 0, 0
    $f = New-Fila
    $f.Dock = 'Left'; $f.Width = 345; $f.WrapContents = $false
    $UI.STipo = New-Lista @('Rápida (una muestra)', 'Completa (todo el disco)') 184
    Add-Campo $f 'Revisión' $UI.STipo
    $UI.SBoton = New-Boton 'Revisar' $true
    $UI.SBoton.Width = 130; $UI.SBoton.Margin = New-Object Windows.Forms.Padding -ArgumentList 0, 18, 0, 0
    $UI.SBoton.Add_Click({ try { Pulsar-Superficie } catch { Avisar-Error $_ 'Al revisar la superficie'; [void](Preguntar "No se pudo empezar.`n`n$($UI.UltimoError)" 'OK' 'Error') } })
    $f.Controls.Add($UI.SBoton)
    $c.Controls.Add($f)
    $UI.SAvance = $c
    $r.Controls.Add($c, 0, 0)

    $UI.SCuadro = New-Tarjeta 'Mapa del disco' {
        param($g, $c)
        $s = Get-Superficie; $mapa = @(); $cuenta = @(0, 0, 0, 0)
        if ($s) { $mapa = $s.Mapa; $cuenta = @($s.Bien, $s.Lentos, $s.Inestables, $s.Ilegibles) }
        $w = [Math]::Floor(($c.ClientSize.Width - 32) / $PulsoColumnas); $h = [Math]::Floor(($c.ClientSize.Height - 82) / $PulsoFilas)
        if ($w -lt 3 -or $h -lt 3) { return }
        $brochas = @($UI.Tema.Pista) + $UI.SColores | ForEach-Object { New-Object Drawing.SolidBrush -ArgumentList $_ }
        # Se pintan tramos seguidos del mismo color: mucho más rápido que cuadro a cuadro.
        for ($y = 0; $y -lt $PulsoFilas; $y++) {
            $desde = 0; $color = -1
            for ($x = 0; $x -le $PulsoColumnas; $x++) {
                $n = -2; $i = $y * $PulsoColumnas + $x
                if ($x -lt $PulsoColumnas) { $n = 0; if ($i -lt $mapa.Length) { $n = [int]$mapa[$i] } }
                if ($n -ne $color) {
                    if ($color -ge 0) { $g.FillRectangle($brochas[$color], [int](16 + $desde * $w), [int](44 + $y * $h), [int](($x - $desde) * $w), [int]$h) }
                    $desde = $x; $color = $n
                }
            }
        }
        $l = New-Object Drawing.Pen -ArgumentList $UI.Tema.Tarjeta, ([single]2)
        for ($x = 1; $x -lt $PulsoColumnas; $x++) { $g.DrawLine($l, [single](16 + $x * $w), [single]44, [single](16 + $x * $w), [single](44 + $PulsoFilas * $h)) }
        for ($y = 1; $y -lt $PulsoFilas; $y++) { $g.DrawLine($l, [single]16, [single](44 + $y * $h), [single](16 + $PulsoColumnas * $w), [single](44 + $y * $h)) }
        $l.Dispose()
        $x = 16; $y = $c.ClientSize.Height - 30; $k = 1
        foreach ($n in 'Bien', 'Lentos', 'Inestables', 'Ilegibles') {
            $g.FillRectangle($brochas[$k], [int]$x, [int]($y + 4), 12, 12)
            Dibujar-Texto $g ('{0}: {1:N0}' -f $n, $cuenta[$k - 1]) $UI.Tema.Pequena $UI.Tema.Texto ($x + 17) $y 135 20
            $x += 155; $k++
        }
        foreach ($b in $brochas) { $b.Dispose() }
    }
    $r.Controls.Add($UI.SCuadro, 0, 1)

    $z = New-Tarjeta 'Zonas vulnerables' $null
    $z.Padding = New-Object Windows.Forms.Padding -ArgumentList 12, 42, 12, 10
    $UI.TablaZonas = New-Tabla @(@('Estado', 48, $false), @('Sector', 70, $true), @('Posición', 60, $true), @('Tamaño', 50, $true), @('Unidad', 55, $false), @('Archivo afectado', 190, $false))
    $UI.TablaZonas.AccessibleName = 'Zonas vulnerables'
    $z.Controls.Add($UI.TablaZonas)
    $r.Controls.Add($z, 0, 2)
    return $r
}

function Get-Superficie {
    # El mapa solo se muestra con el disco al que pertenece.
    $d = Get-DiscoActual
    if ($UI.SResultado -and $d -and $d.Lectura.Huella -eq $UI.SHuella) { return $UI.SResultado }
    return $null
}

function Poner-Superficie($Texto, $Progreso) { $UI.STexto = $Texto; $UI.SProgreso = $Progreso; $UI.SAvance.Refresh() }

function New-Escaner($Numero, [bool]$Completa) { Cargar-Nativo; return (New-Object PulsoDisco.Escaner -ArgumentList $Numero, $Completa, ($PulsoColumnas * $PulsoFilas)) }

function Pulsar-Superficie {
    if ($UI.Escaner) { $UI.Escaner.Cancelar(); $UI.SBoton.Enabled = $false; Poner-Superficie 'Parando…' $UI.SProgreso; return }
    $o = Get-Ocupado
    if ($o) { [void](Preguntar "Espera a que termine $o."); return }
    $d = Get-DiscoActual
    if (-not $d -or $null -eq $d.Lectura.Numero) { [void](Preguntar 'No hay ningún disco que se pueda revisar.'); return }
    if (-not (Pedir-Admin $PulsoRuta $(if ($SinVelocidad) { ' -SinVelocidad' }))) { return }
    $completa = $UI.STipo.SelectedIndex -eq 1
    $texto = "Se va a LEER el disco $($d.Lectura.Modelo). No se escribe ni se cambia nada en él.`n`n"
    if ($completa) { $texto += "La revisión completa lee todo el disco. Puede tardar desde varios minutos hasta horas; puedes pararla cuando quieras.`n`n" }
    else { $texto += "La rápida lee solo una muestra repartida: si no encuentra nada, no demuestra que todo esté bien.`n`n" }
    if ($d.Evaluacion.Estado -eq 'Malo') { $texto += "ATENCIÓN: este disco ya muestra señales de fallo. Leerlo entero lo fuerza más. Copia antes tus archivos.`n`n" }
    if ((Preguntar ($texto + '¿Empezar?') 'YesNo' $(if ($d.Evaluacion.Estado -eq 'Malo') { 'Warning' } else { 'Information' })) -ne 'Yes') { return }
    $m = New-Escaner $d.Lectura.Numero $completa
    $UI.SContexto = @{ Lectura = $d.Lectura; Completa = $completa }
    $UI.SReloj = [Diagnostics.Stopwatch]::StartNew(); $UI.SVuelta = 0
    $UI.SArchivos = @{}; $UI.SHuella = $d.Lectura.Huella
    Anotar-Pulso 'INICIO' "revisión de superficie (solo lectura) de $($d.Lectura.Modelo)"
    $m.Iniciar()
    $UI.Escaner = $m; $UI.SResultado = $m; $UI.SBoton.Text = 'Parar'
    Mostrar-Zonas
}

function Seguir-Superficie {
    $m = $UI.Escaner; $estado = $m.Estado
    if ($estado -eq 'en curso' -or $estado -eq 'nuevo') {
        $UI.SVuelta++
        if ($UI.SVuelta % 4 -ne 0 -or -not $UI.SBoton.Enabled) { return }   # una vez por segundo
        $pc = 0; $queda = ''
        if ($m.Total -gt 0) { $pc = 100.0 * $m.Hechos / $m.Total }
        if ($pc -ge 2) {
            $s = $UI.SReloj.Elapsed.TotalSeconds * (100 - $pc) / $pc
            if ($s -ge 90) { $queda = ', faltan unos {0:N0} minutos' -f ($s / 60) } else { $queda = ', falta poco' }
        }
        Poner-Superficie ('Leyendo: {0:N0} %{1}. {2:N0} MB/s de media.' -f $pc, $queda, $m.MBs) $pc
        $UI.SCuadro.Refresh()
        return
    }
    $UI.Escaner = $null; $UI.SBoton.Text = 'Revisar'; $UI.SBoton.Enabled = $true
    $l = $UI.SContexto.Lectura; $zonas = @($m.Zonas); $malas = @($zonas | Where-Object { $_.Clase -eq 4 })
    if ($estado -eq 'error') {
        $motivo = $m.Error
        Poner-Superficie "La revisión FALLÓ: $motivo" 0
        Anotar-Pulso 'ERROR' "revisión de superficie: $motivo"
        if (-not $UI.Cerrar) { [void](Preguntar "La revisión no se pudo terminar.`n`n$motivo`n`nPara leer el disco entero hace falta abrir el programa como administrador." 'OK' 'Error') }
        $UI.SCuadro.Refresh(); Mostrar-Zonas
        return
    }
    $registro = New-RegistroSuperficie $l $m $UI.SContexto.Completa
    if ($estado -eq 'cancelado' -and $malas.Count -eq 0) { Poner-Superficie ("Parada por ti: " + (Texto-Superficie $registro) + '. No se guarda.') $registro.Porcentaje }
    else {
        Guardar-Historial $registro; $UI.Historial = @(Leer-Historial)
        $inicio = 'Terminada'
        if ($estado -eq 'cancelado') { $inicio = 'Parada por ti' }
        if ($estado -eq 'detenido') { $inicio = 'Se paró sola: hay demasiadas zonas ilegibles y seguir forzaría el disco. Copia ya tus archivos' }
        Poner-Superficie "${inicio}: $(Texto-Superficie $registro)." $registro.Porcentaje
        Anotar-Pulso 'HECHO' "revisión de superficie: $(Texto-Superficie $registro)"
        foreach ($d in $UI.Discos) { if ($d.Lectura.Huella -eq $l.Huella) { $d.Evaluacion = Evaluar-Disco $d.Lectura } }
        Poner-Selector
        Mostrar-Todo
    }
    $UI.SCuadro.Refresh(); Mostrar-Zonas
    if ($malas.Count -and -not $UI.Cerrar) { Iniciar-Archivos $malas $l }
}

function Iniciar-Archivos($Malas, $L) {
    # Averigua qué archivos ocupan las zonas ilegibles. En otro hilo: puede tardar.
    $ps = [powershell]::Create()
    [void]$ps.AddScript({ param($Ruta, $Zonas, $Particiones) . $Ruta -SoloFunciones; Buscar-ArchivosDanados $Zonas $Particiones }.ToString()).AddArgument($PulsoRuta).AddArgument(@($Malas | ForEach-Object { [pscustomobject]@{ Desde = $_.Desde } })).AddArgument(@($L.Ficha.Particiones))
    $UI.Archivos = @{ Ps = $ps; Espera = $ps.BeginInvoke() }
    $UI.Estado.Text = 'Buscando qué archivos están en las zonas ilegibles…'
}

function Terminar-Archivos {
    $a = $UI.Archivos; $UI.Archivos = $null
    try {
        foreach ($x in @($a.Ps.EndInvoke($a.Espera))) { $UI.SArchivos["$($x.Desde)"] = $x.Texto }
        $UI.Estado.Text = 'Búsqueda de archivos terminada. Mira la lista de zonas vulnerables.'
    } finally { $a.Ps.Dispose() }
    Mostrar-Zonas
}

function Mostrar-Zonas {
    $t = $UI.TablaZonas; $t.Rows.Clear()
    $m = Get-Superficie
    if (-not $m) { return }
    $l = $UI.SContexto.Lectura; $parts = @()
    if ($l.Ficha) { $parts = @($l.Ficha.Particiones) }
    foreach ($z in @($m.Zonas | Sort-Object @{ Expression = 'Clase'; Descending = $true }, Desde | Select-Object -First 200)) {
        $archivo = '-'
        if ($z.Clase -eq 4) { $archivo = 'Buscando…'; if ($UI.SArchivos.ContainsKey("$($z.Desde)")) { $archivo = $UI.SArchivos["$($z.Desde)"] } elseif (-not $UI.Archivos -and -not $UI.Escaner -and $UI.SArchivos.Count) { $archivo = 'sin consultar' } }
        $i = $t.Rows.Add([object[]]@($PulsoClases[[int]$z.Clase], ('{0:N0}' -f [Math]::Floor($z.Desde / $m.Sector)), ('{0:N2} GB' -f ($z.Desde / 1e9)), ('{0:N0} KiB' -f ($z.Bytes / 1KB)), (Get-UbicacionZona $z.Desde $parts).Nombre, $archivo))
        if ($z.Clase -eq 4) { $t.Rows[$i].DefaultCellStyle.ForeColor = $UI.Tema.Estados['Malo'] }
        elseif ($z.Clase -eq 3) { $t.Rows[$i].DefaultCellStyle.ForeColor = $UI.Tema.Estados['Precaución'] }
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
    if ($UI.Clon -or $UI.Crea -or $UI.Copia) { [void](Preguntar "Espera a que termine $(Get-Ocupado)."); return }
    if ($UI.Escaner) { [void](Preguntar 'Espera a que termine la revisión de superficie, o párala.'); return }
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
    foreach ($d in $UI.Discos) { $d.Evaluacion = Evaluar-Disco $d.Lectura }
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
            elseif ($r.Clase -eq 'superficie') { $tipo = 'Superficie'; $texto = Texto-Superficie $r }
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
    if ($UI.Lectura -or $UI.Motor -or $UI.Escaner -or $UI.Clon -or $UI.Crea) { return }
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

function Evaluar-Disco($L) {
    return (Unir-Cambios (Get-EstadoDisco $L $UI.Ajustes (Get-UltimaSuperficie $UI.Historial $L.Huella)) $UI.Cambios[$L.Huella])
}

function Poner-Selector {
    # Vuelve a escribir el estado de cada disco en la lista de arriba, sin cambiar el elegido.
    $antes = $UI.Cargando; $i = $UI.Selector.SelectedIndex; $UI.Cargando = $true
    try {
        $UI.Selector.Items.Clear()
        foreach ($d in $UI.Discos) {
            $letras = ($d.Lectura.Letras | ForEach-Object { "${_}:" }) -join ' '
            [void]$UI.Selector.Items.Add("$($d.Lectura.Modelo)  $letras  -  $($d.Evaluacion.Estado)")
        }
        if ($i -lt $UI.Selector.Items.Count) { $UI.Selector.SelectedIndex = $i }
    } finally { $UI.Cargando = $antes }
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
        $e = Evaluar-Disco $l
        $discos.Add([pscustomobject]@{ Lectura = $l; Evaluacion = $e })
        $reg = New-RegistroSalud $l $e.Estado
        if (Test-GuardarSalud $reg $UI.Historial) { Guardar-Historial $reg; $UI.Historial = @($UI.Historial) + $reg }
    }
    $UI.Discos = $discos.ToArray()
    $UI.Cargando = $true
    $UI.Selector.SelectedIndex = -1
    Poner-Selector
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
    Mostrar-Avisos; Mostrar-Riesgos; Mostrar-Zonas; Mostrar-Smart; Mostrar-Caracteristicas; Mostrar-Particiones; Mostrar-Copia; Mostrar-Clonar; Mostrar-Historial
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
        if ($UI.Archivos -and $UI.Archivos.Espera.IsCompleted) { Terminar-Archivos }
        if ($UI.Clon) { Seguir-Clon }
        if ($UI.Crea -and $UI.Crea.Espera.IsCompleted) { Terminar-Crear }
        if ($UI.Copia) { Seguir-Copia }
        if ($UI.Escaner) { Seguir-Superficie }
        if ($UI.Motor) { Seguir-Velocidad }
        elseif ($UI.Cerrar) { $UI.Reloj.Stop(); $UI.Form.Close() }
        elseif (-not $UI.Lectura -and -not $UI.Clon -and -not $UI.Crea -and $UI.Proxima -and (Get-Date) -ge $UI.Proxima) { Iniciar-Lectura }
    } catch { Avisar-Error $_ 'En segundo plano' }
    finally { $UI.EnLatido = $false }
}

function Poner-Icono($Ventana) {
    try {   # sin nombre propio, la barra de tareas mostraría el icono de PowerShell
        if (-not ('PulsoBarra.Nombre' -as [type])) { Add-Type -Namespace PulsoBarra -Name Nombre -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);' }
        [void][PulsoBarra.Nombre]::SetCurrentProcessExplicitAppUserModelID('Metlxero.Optimizador')
    } catch { }
    try { $Ventana.Icon = New-Object Drawing.Icon -ArgumentList (Join-Path (Split-Path $PulsoRuta) 'icono.ico') } catch { }   # solo es un adorno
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
        EsAdmin = (Test-Admin); Tema = (New-Tema); Ajustes = (Get-AjustesPulso); Discos = @(); Historial = @(); Cambios = @{}; ErroresLectura = @(); UltimoError = ''
        Paginas = [ordered]@{}; Menu = @{}; Unidades = @(); VMedidas = @(); VTexto = 'Elige las opciones y pulsa Empezar. Se avisa antes de escribir.'; VProgreso = 0; HPuntos = @()
        Escaner = $null; SResultado = $null; SContexto = $null; SArchivos = @{}; Archivos = $null; Clon = $null; Crea = $null; KDiscos = @(); KTexto = ''; KProgreso = 0; Copia = $null; CUnidades = @(); SHuella = ''; PPlan = $null; SProgreso = 0; STexto = 'Lee el disco sin escribir nada y señala las zonas que fallan o tardan demasiado.'
        Motor = $null; Lectura = $null; Leido = $false; Cargando = $false; Cerrar = $false; EnLatido = $false; Proxima = $null; Estado = $null
    }
    $tema = $UI.Tema
    $UI.SColores = @($tema.Acento, [Drawing.ColorTranslator]::FromHtml('#E0A63A'), $tema.Escritura, $tema.Estados['Malo'])
    $f = New-Object Windows.Forms.Form
    $UI.Form = $f
    Poner-Icono $f
    $f.Text = 'Pulso de Disco'; $f.BackColor = $tema.Fondo; $f.Font = $tema.Normal; $f.StartPosition = 'CenterScreen'
    $f.AutoScaleMode = 'None'; $f.Size = New-Object Drawing.Size -ArgumentList 1080, 720; $f.MinimumSize = New-Object Drawing.Size -ArgumentList 960, 690

    $centro = New-Object Windows.Forms.Panel
    $centro.Dock = 'Fill'; $centro.Padding = New-Object Windows.Forms.Padding -ArgumentList 12, 0, 12, 0

    $informe = New-Boton 'Guardar informe' $false
    $informe.Add_Click({ try { Guardar-Informe } catch { Avisar-Error $_ 'Al guardar el informe'; [void](Preguntar "No se guardó el informe.`n`n$($UI.UltimoError)" 'OK' 'Error') } })
    $lado = New-Lateral 'Pulso de Disco' @('Salud', 'Riesgos', 'Superficie', 'S.M.A.R.T.', 'Características', 'Particiones', 'Clonar', 'Copia', 'Velocidad', 'Historial') $informe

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
    $UI.Paginas['Riesgos'] = New-PaginaRiesgos
    $UI.Paginas['Superficie'] = New-PaginaSuperficie
    $UI.Paginas['S.M.A.R.T.'] = New-PaginaSmart
    $UI.Paginas['Características'] = New-PaginaCaracteristicas
    $UI.Paginas['Particiones'] = New-PaginaParticiones
    $UI.Paginas['Clonar'] = New-PaginaClonar
    $UI.Paginas['Copia'] = New-PaginaCopia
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
        if ($UI.Clon -or $UI.Crea) { $_.Cancel = $true; [void](Preguntar "Espera a que termine $(Get-Ocupado), o páralo antes de cerrar." 'OK' 'Warning'); return }
        if ($UI.Copia) { $_.Cancel = $true; [void](Preguntar 'Se está copiando el disco. Espera a que termine o para la copia antes de cerrar.' 'OK' 'Warning'); return }
        if ($UI.Escaner) { $UI.Escaner.Cancelar() }   # solo lee: se puede cerrar sin esperar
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
