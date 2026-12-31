// Instalador del Optimizador para Windows: qué se copia, dónde y cómo se quita. C# 5, .NET Framework 4 (incluido en Windows).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32;

namespace Optimizador
{
    public delegate void Aviso(string texto, int porcentaje);

    public class Nucleo
    {
        public const string Nombre = "Optimizador para Windows";
        public const string Exe = "Optimizador.exe";
        const string Prefijo = "programa/";
        const string ClaveQuitar = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\OptimizadorParaWindows";

        public readonly string Destino;
        public string CarpetaPrograma { get { return Path.Combine(Destino, "programa"); } }
        string Lista { get { return Path.Combine(CarpetaPrograma, "archivos.txt"); } }

        public Nucleo(string destino) { Destino = destino; }
        public static string DestinoNormal() { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), Nombre); }

        // Archivos que lleva dentro el instalador.
        public static Dictionary<string, byte[]> Incluidos(Assembly a)
        {
            Dictionary<string, byte[]> r = new Dictionary<string, byte[]>(StringComparer.OrdinalIgnoreCase);
            foreach (string n in a.GetManifestResourceNames())
            {
                if (!n.StartsWith(Prefijo, StringComparison.Ordinal)) continue;
                using (Stream s = a.GetManifestResourceStream(n))
                using (MemoryStream m = new MemoryStream()) { s.CopyTo(m); r[n.Substring(Prefijo.Length)] = m.ToArray(); }
            }
            return r;
        }

        // Solo nombres simples: nunca una ruta que pueda salir de la carpeta.
        public static bool NombreValido(string n)
        {
            return !string.IsNullOrEmpty(n) && n.IndexOfAny(new char[] { '/', '\\', ':' }) < 0 && n.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 && n != "." && n != "..";
        }

        public void Copiar(Dictionary<string, byte[]> archivos, byte[] exe, Aviso aviso)
        {
            if (archivos.Count == 0) throw new InvalidOperationException("El instalador está incompleto. Descárgalo otra vez.");
            foreach (string n in archivos.Keys) if (!NombreValido(n)) throw new InvalidOperationException("Nombre de archivo no válido: " + n);
            Directory.CreateDirectory(CarpetaPrograma);
            List<string> viejos = Instalados();
            int k = 0;
            foreach (KeyValuePair<string, byte[]> p in archivos)
            {
                Guardar(Path.Combine(CarpetaPrograma, p.Key), p.Value);
                k++; if (aviso != null) aviso("Copiando archivos…", 60 * k / archivos.Count);
            }
            foreach (string n in viejos)      // restos de una versión anterior, solo los que puso este instalador
                if (!archivos.ContainsKey(n)) { string r = Path.Combine(CarpetaPrograma, n); if (File.Exists(r)) File.Delete(r); }
            File.WriteAllLines(Lista, new List<string>(archivos.Keys).ToArray(), new UTF8Encoding(false));
            if (exe != null) Guardar(Path.Combine(Destino, Exe), exe);
        }

        // Escribe aparte, comprueba lo escrito y entonces sustituye.
        static void Guardar(string ruta, byte[] datos)
        {
            string nuevo = ruta + ".nuevo";
            File.WriteAllBytes(nuevo, datos);
            byte[] leido = File.ReadAllBytes(nuevo);
            bool igual = leido.Length == datos.Length;
            for (int i = 0; igual && i < datos.Length; i++) igual = leido[i] == datos[i];
            if (!igual) { File.Delete(nuevo); throw new IOException("No se guardó bien " + Path.GetFileName(ruta)); }
            if (File.Exists(ruta)) File.Delete(ruta);
            File.Move(nuevo, ruta);
        }

        public List<string> Instalados()
        {
            List<string> r = new List<string>();
            if (File.Exists(Lista)) foreach (string n in File.ReadAllLines(Lista)) if (NombreValido(n)) r.Add(n);
            return r;
        }

        // Quita solo lo que puso el instalador. Si hay algo más en la carpeta, se queda.
        public void Quitar()
        {
            foreach (string n in Instalados()) { string r = Path.Combine(CarpetaPrograma, n); if (File.Exists(r)) File.Delete(r); }
            if (File.Exists(Lista)) File.Delete(Lista);
            if (Directory.Exists(CarpetaPrograma) && Directory.GetFileSystemEntries(CarpetaPrograma).Length == 0) Directory.Delete(CarpetaPrograma);
        }

        // ------------------------------------------------------------ Solo en Windows

        public static string PowerShell() { return Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"); }

        public static void ComprobarWindows()
        {
            object v = Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion", "CurrentMajorVersionNumber", 0);
            if (!(v is int) || (int)v < 10) throw new InvalidOperationException("Hace falta Windows 10 u 11.");
            if (!File.Exists(PowerShell())) throw new InvalidOperationException("Falta Windows PowerShell 5.1 en este equipo.");
        }

        static string[] Accesos()
        {
            return new string[] {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms), Nombre + ".lnk"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory), Nombre + ".lnk") };
        }

        public void CrearAccesos(bool escritorio)
        {
            string[] a = Accesos(); object shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
            for (int i = 0; i < (escritorio ? 2 : 1); i++)
            {
                object l = shell.GetType().InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, shell, new object[] { a[i] });
                Poner(l, "TargetPath", Path.Combine(Destino, Exe)); Poner(l, "WorkingDirectory", Destino);
                Poner(l, "Description", "Diagnóstico, optimización y salud de los discos");
                l.GetType().InvokeMember("Save", BindingFlags.InvokeMethod, null, l, null);
                if (!File.Exists(a[i])) throw new IOException("No se pudo crear el acceso directo.");
            }
        }
        // Pide a Windows que vuelva a leer los iconos: si no, al actualizar puede seguir mostrando el anterior.
        [DllImport("shell32.dll")] static extern void SHChangeNotify(int suceso, uint marcas, IntPtr a, IntPtr b);
        public static void RefrescarIconos() { SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero); }
        static void Poner(object o, string n, string v) { o.GetType().InvokeMember(n, BindingFlags.SetProperty, null, o, new object[] { v }); }

        public void Registrar(string version)
        {
            long bytes = 0; foreach (string f in Directory.GetFiles(Destino, "*", SearchOption.AllDirectories)) bytes += new FileInfo(f).Length;
            string exe = Path.Combine(Destino, Exe);
            using (RegistryKey k = Registry.LocalMachine.CreateSubKey(ClaveQuitar))
            {
                k.SetValue("DisplayName", Nombre); k.SetValue("DisplayVersion", version); k.SetValue("Publisher", "Metlxero");
                k.SetValue("DisplayIcon", exe); k.SetValue("InstallLocation", Destino); k.SetValue("UninstallString", "\"" + exe + "\" /desinstalar");
                k.SetValue("QuietUninstallString", "\"" + exe + "\" /desinstalar /silencioso");
                k.SetValue("EstimatedSize", (int)(bytes / 1024), RegistryValueKind.DWord); k.SetValue("NoModify", 1, RegistryValueKind.DWord); k.SetValue("NoRepair", 1, RegistryValueKind.DWord);
            }
        }

        public void QuitarAccesos() { foreach (string a in Accesos()) if (File.Exists(a)) File.Delete(a); Registry.LocalMachine.DeleteSubKeyTree(ClaveQuitar, false); }

        // Un programa no puede borrarse a sí mismo mientras corre: lo hace cmd un momento después. rmdir solo quita la carpeta si está vacía.
        public void BorrarExeAlSalir()
        {
            string exe = Path.Combine(Destino, Exe);
            ProcessStartInfo i = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "cmd.exe"), "/d /c \"ping -n 4 127.0.0.1 >nul & del /f /q \"" + exe + "\" & rmdir \"" + Destino + "\"\"");
            i.UseShellExecute = false; i.CreateNoWindow = true; i.WorkingDirectory = Environment.SystemDirectory; Process.Start(i);
        }

        // Revisión rápida en este equipo. Devuelve el motivo si algo no está bien, o nada.
        public string Revisar()
        {
            ProcessStartInfo i = new ProcessStartInfo(PowerShell(), "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + Path.Combine(CarpetaPrograma, "Comprobar.ps1") + "\"");
            i.UseShellExecute = false; i.CreateNoWindow = true; i.RedirectStandardOutput = true; i.StandardOutputEncoding = Encoding.UTF8;
            using (Process p = Process.Start(i))
            {
                System.Threading.Tasks.Task<string> t = p.StandardOutput.ReadToEndAsync();
                if (!p.WaitForExit(180000)) { p.Kill(); return "La revisión tardó demasiado."; }
                string s = t.Result.Trim();
                return p.ExitCode == 0 ? null : (s.Length > 0 ? s : "La revisión falló (código " + p.ExitCode + ").");
            }
        }

        // Abre la ventana del optimizador. Devuelve el motivo si se cierra con error al empezar.
        public string Abrir()
        {
            string ps = Path.Combine(CarpetaPrograma, "VentanaOptimizador.ps1");
            if (!File.Exists(ps)) return "Faltan archivos del programa. Vuelve a instalarlo.";
            ProcessStartInfo i = new ProcessStartInfo(PowerShell(), "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + ps + "\"");
            i.UseShellExecute = false; i.CreateNoWindow = true; i.WorkingDirectory = CarpetaPrograma;
            using (Process p = Process.Start(i))
                if (p.WaitForExit(6000) && p.ExitCode != 0) return "El programa se cerró al abrir (código " + p.ExitCode + ").";
            return null;
        }
    }
}
