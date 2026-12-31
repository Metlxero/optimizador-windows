# Optimizador para Windows 10 y 11

Diagnóstico, limpieza, ajustes y salud de los discos, con ventana en español. No descarga nada más.

### [⬇ Descargar Instalar_Optimizador.exe](https://github.com/Metlxero/optimizador-windows/releases/latest/download/Instalar_Optimizador.exe)

1. Abre el archivo con doble clic y acepta el permiso de administrador.
2. Pulsa **Instalar**. Guarda todo en su carpeta, crea un acceso directo y revisa que funcione en tu equipo.
3. Abre **Optimizador para Windows**. Arranca en modo simulación: muestra qué haría sin cambiar nada.

> **Windows puede avisar de que no conoce el programa**, porque no lleva una firma digital de pago. Continúa solo si lo
> descargaste de esta página: **Más información** > **Ejecutar de todas formas**. Cada versión indica su huella SHA-256.

> **Qué está probado:** GitHub prueba cada cambio en Windows Server 2022 y 2025, y solo publica una versión si las partes
> afectadas pasaron sus pruebas; cada versión dice cuáles fueron. No se ha comprobado en un equipo real que un disco clonado arranque.

## Qué hace

Diagnóstico, punto de restauración, programas de inicio y en segundo plano, limpieza de
temporales y de la caché de Windows (no la de los navegadores), apps preinstaladas, efectos visuales, sugerencias y widgets, optimización del
disco, reparación con DISM y SFC, deshacer ajustes, comparación antes y después, y
respaldo de tus archivos en otro disco.

**Pulso de Disco** (opción 13) muestra en una ventana la salud de los discos (S.M.A.R.T. y NVMe),
temperatura, vida restante, riesgos explicados, mapa de zonas dañadas, características, tamaños exactos
de las particiones, prueba de velocidad, historial e informes sin número de serie. Consulta los discos
en solo lectura; la prueba de velocidad usa un archivo temporal propio y lo borra. También puede guardar
una imagen completa del disco en otro disco, sin borrar lo que tenga.

**Clonar** copia Windows, programas y archivos a otro disco y prepara el arranque en **MBR** o **GPT**, a elegir.
**Borra por completo el disco de destino**, tras escribir una frase de confirmación. También se pueden crear
particiones del tamaño exacto; si no hay sitio, reduce antes una unidad NTFS como C:, con confirmación. Antes de clonar, pulsa
**Probar sin riesgo**: clona entre dos discos virtuales sin tocar los tuyos.

No toca Defender, el firewall, Windows Update, los controladores ni los servicios.

Los detalles, lo que **no** se puede deshacer y cómo probarlo están en [LEEME.txt](LEEME.txt).

## Para desarrollar

- `programa/`: el programa y sus pruebas (`Pruebas.bat`, `Pruebas_Clonador.bat`).
- `instalador/`: el instalador. `Compilar.ps1` lo crea con el compilador que ya trae Windows.
- Cada cambio en `main` se prueba solo. Una etiqueta `vX.Y.Z` publica esa versión si el código ya pasó las pruebas.
