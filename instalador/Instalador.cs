// Ventana del instalador. El mismo .exe instala, abre el programa ya instalado y lo desinstala.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Optimizador para Windows")]
[assembly: AssemblyProduct("Optimizador para Windows")]
[assembly: AssemblyCompany("Metlxero")]
[assembly: AssemblyDescription("Instalador del Optimizador para Windows 10 y 11")]

namespace Optimizador
{
    static class Programa
    {
        static bool Tiene(string[] a, string x) { foreach (string s in a) if (string.Equals(s, x, StringComparison.OrdinalIgnoreCase)) return true; return false; }
        internal static string Version { get { Version v = Assembly.GetExecutingAssembly().GetName().Version; return v.Major + "." + v.Minor + "." + v.Build; } }

        [STAThread]
        static int Main(string[] a)
        {
            bool callado = Tiene(a, "/silencioso");
            Nucleo n = new Nucleo(Nucleo.DestinoNormal());
            string yo = Assembly.GetExecutingAssembly().Location;
            bool instalado = string.Equals(Path.GetFullPath(yo), Path.GetFullPath(Path.Combine(n.Destino, Nucleo.Exe)), StringComparison.OrdinalIgnoreCase);
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            try
            {
                if (Tiene(a, "/desinstalar")) return Desinstalar(n, callado, instalado);
                if (instalado && !Tiene(a, "/instalar"))
                {
                    string m = n.Abrir();
                    if (m == null) return 0;
                    if (!callado) MessageBox.Show(m, Nucleo.Nombre, MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return 1;
                }
                if (callado) { Instalar(n, true, null); return 0; }
                Application.Run(new Ventana(n));
                return 0;
            }
            catch (Exception e)
            {
                if (callado) { try { File.WriteAllText(Path.Combine(Path.GetTempPath(), "optimizador_instalador.log"), e.ToString()); } catch (IOException) { } }
                else MessageBox.Show(e.Message, Nucleo.Nombre, MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }

        internal static void Instalar(Nucleo n, bool escritorio, Aviso aviso)
        {
            if (aviso == null) aviso = delegate { };
            Assembly yo = Assembly.GetExecutingAssembly();
            aviso("Comprobando el equipo…", 2);
            Nucleo.ComprobarWindows();
            n.Copiar(Nucleo.Incluidos(yo), File.ReadAllBytes(yo.Location), aviso);
            aviso("Creando los accesos directos…", 65);
            n.CrearAccesos(escritorio);
            n.Registrar(Version);
            Nucleo.RefrescarIconos();
            aviso("Revisando que todo funcione en este equipo…", 75);
            string m = n.Revisar();
            if (m != null) throw new InvalidOperationException("Los archivos se copiaron, pero la revisión encontró un problema. No uses el programa todavía.\n\n" + m);
            aviso("Instalado y revisado.", 100);
        }

        static int Desinstalar(Nucleo n, bool callado, bool instalado)
        {
            string datos = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "OptimizadorW11");
            if (!callado && MessageBox.Show("¿Quitar el Optimizador?\n\nLos ajustes que hayas aplicado a Windows se quedan como están. Si quieres volver a los de antes, usa primero \"Deshacer ajustes\" en la página Reparar.\n\nTu historial y los valores originales se conservan en:\n" + datos, Nucleo.Nombre, MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return 2;
            n.Quitar(); n.QuitarAccesos();
            if (instalado) n.BorrarExeAlSalir();
            else { string exe = Path.Combine(n.Destino, Nucleo.Exe); if (File.Exists(exe)) File.Delete(exe); if (Directory.Exists(n.Destino) && Directory.GetFileSystemEntries(n.Destino).Length == 0) Directory.Delete(n.Destino); }
            if (!callado) MessageBox.Show("Optimizador desinstalado.", Nucleo.Nombre, MessageBoxButtons.OK, MessageBoxIcon.Information);
            return 0;
        }
    }

    class Ventana : Form
    {
        static readonly Color Oscuro = ColorTranslator.FromHtml("#14343B"), Acento = ColorTranslator.FromHtml("#0B7A7A"), Claro = ColorTranslator.FromHtml("#7FD6CC"), Texto = ColorTranslator.FromHtml("#17262A"), Rojo = ColorTranslator.FromHtml("#B3261E");
        readonly Nucleo n; readonly Label estado = new Label(); readonly Panel pista = new Panel(), barra = new Panel(); readonly CheckBox escritorio = new CheckBox();
        readonly Button si = new Button(), no = new Button(); bool trabajando, listo;

        internal Ventana(Nucleo nucleo)
        {
            n = nucleo;
            Text = Nucleo.Nombre; ClientSize = new Size(560, 400); FormBorderStyle = FormBorderStyle.FixedSingle; MaximizeBox = false; StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.White; ForeColor = Texto; AutoScaleMode = AutoScaleMode.None; Font = new Font("Segoe UI", 14f, FontStyle.Regular, GraphicsUnit.Pixel);
            try { Icon = Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location); } catch (ArgumentException) { }
            Panel cabeza = new Panel(); cabeza.Dock = DockStyle.Top; cabeza.Height = 104; cabeza.BackColor = Oscuro;
            cabeza.Controls.Add(Etiqueta("Optimizador para Windows", 28, 24, 500, 34, 24f, FontStyle.Bold, Color.White));
            cabeza.Controls.Add(Etiqueta("Versión " + Programa.Version, 30, 62, 500, 22, 13f, FontStyle.Regular, Claro));
            Controls.Add(cabeza);
            Controls.Add(Etiqueta("Diagnóstico, limpieza, ajustes y salud de los discos.\n\nSe instala en su propia carpeta y crea un acceso directo. No descarga nada ni cambia ajustes de Windows: el programa arranca siempre en modo simulación.", 28, 124, 504, 100, 14f, FontStyle.Regular, Texto));
            escritorio.Text = "Crear un acceso directo en el escritorio"; escritorio.Checked = true; escritorio.SetBounds(30, 230, 480, 26); Controls.Add(escritorio);
            estado.SetBounds(28, 268, 504, 40); estado.Text = "Listo para instalar."; Controls.Add(estado);
            pista.SetBounds(30, 312, 500, 8); pista.BackColor = ColorTranslator.FromHtml("#E1E8E7"); barra.SetBounds(0, 0, 0, 8); barra.BackColor = Acento; pista.Controls.Add(barra); Controls.Add(pista);
            Boton(si, "Instalar", 262, true); Boton(no, "Cancelar", 400, false);
            si.Click += delegate { if (listo) AbrirPrograma(); else Empezar(); };
            no.Click += delegate { Close(); };
            AcceptButton = si; ActiveControl = si;
            FormClosing += delegate(object o, FormClosingEventArgs e) { if (trabajando) { e.Cancel = true; estado.Text = "Espera a que termine de instalarse."; } };
        }

        static Label Etiqueta(string t, int x, int y, int w, int h, float px, FontStyle f, Color c)
        {
            Label l = new Label(); l.Text = t; l.SetBounds(x, y, w, h); l.ForeColor = c; l.BackColor = Color.Transparent; l.Font = new Font("Segoe UI", px, f, GraphicsUnit.Pixel); return l;
        }
        void Boton(Button b, string t, int x, bool principal)
        {
            b.Text = t; b.SetBounds(x, 344, 130, 36); b.FlatStyle = FlatStyle.Flat; b.Cursor = Cursors.Hand; b.Font = new Font("Segoe UI", 14f, FontStyle.Bold, GraphicsUnit.Pixel);
            if (principal) { b.BackColor = Acento; b.ForeColor = Color.White; b.FlatAppearance.BorderSize = 0; } else { b.BackColor = Color.White; b.FlatAppearance.BorderColor = ColorTranslator.FromHtml("#C9D4D3"); }
            Controls.Add(b);
        }
        void Avance(string t, int p) { BeginInvoke((MethodInvoker)delegate { estado.Text = t; barra.Width = pista.Width * p / 100; }); }

        void Empezar()
        {
            trabajando = true; si.Enabled = false; no.Enabled = false; escritorio.Enabled = false; estado.ForeColor = Texto; bool conAcceso = escritorio.Checked;
            Thread h = new Thread(delegate()
            {
                string error = null;
                try { Programa.Instalar(n, conAcceso, Avance); } catch (Exception e) { error = e.Message; }
                BeginInvoke((MethodInvoker)delegate { Terminar(error); });
            });
            h.SetApartmentState(ApartmentState.STA); h.IsBackground = true; h.Start();
        }
        void Terminar(string error)
        {
            trabajando = false; si.Enabled = true; no.Enabled = true; no.Text = "Cerrar";
            if (error == null) { listo = true; si.Text = "Abrir"; estado.Text = "Instalado y revisado. Ya puedes abrirlo desde aquí o con el acceso directo."; return; }
            si.Text = "Reintentar"; escritorio.Enabled = true; barra.Width = 0; estado.ForeColor = Rojo; estado.Text = "La instalación NO se completó.";
            MessageBox.Show(this, error, Nucleo.Nombre, MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
        void AbrirPrograma()
        {
            string m = n.Abrir();
            if (m == null) Close(); else MessageBox.Show(this, m, Nucleo.Nombre, MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }
}
