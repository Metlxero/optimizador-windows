# Optimizador para Windows 10 y 11

Programa en PowerShell 5.1, con ventana y menú de texto en español. No instala nada.

> **Aviso:** las pruebas automáticas del optimizador pasaron en un equipo con Windows 10. Los cambios
> en modo real, Windows 11 y **Pulso de Disco** todavía no se han probado en un Windows real.
> La **ventana del optimizador** (`VentanaOptimizador.ps1`) es nueva: se probó con un Windows simulado, **no en uno real**.
> Si falla, usa `Menu_Texto.bat`.
> Ejecuta primero `Pruebas.bat`.

## Descargar y usar

1. Descarga el ZIP: botón verde **Code** > **Download ZIP**.
2. Antes de extraerlo: clic derecho en el ZIP > **Propiedades** > marca **Desbloquear** > Aceptar.
3. Extrae la carpeta entera (no ejecutes nada desde dentro del ZIP).
4. Ejecuta `Pruebas.bat`. Si algo sale como FALLA, no sigas.
5. Ejecuta `Abrir_Optimizador.bat`. Arranca en modo simulación: muestra qué haría sin cambiar nada.

## Qué hace

Diagnóstico, punto de restauración, programas de inicio y en segundo plano, limpieza de
temporales, apps preinstaladas, efectos visuales, sugerencias y widgets, optimización del
disco, reparación con DISM y SFC, deshacer ajustes, comparación antes y después, y
respaldo de tus archivos en otro disco.

**Pulso de Disco** (opción 13) muestra en una ventana la salud de los discos (S.M.A.R.T. y NVMe),
temperatura, vida restante, riesgos explicados, mapa de zonas dañadas, características, tamaños exactos
de las particiones, prueba de velocidad, historial e informes sin número de serie. Consulta los discos
en solo lectura; la prueba de velocidad usa un archivo temporal propio y lo borra. También puede guardar
una imagen completa del disco en otro disco, sin borrar lo que tenga.

**Clonar** copia Windows, programas y archivos a otro disco y prepara el arranque en **MBR** o **GPT**, a elegir.
**Borra por completo el disco de destino**, tras escribir una frase de confirmación. También se pueden crear
particiones, solo en espacio sin asignar. Ninguna de las dos se ha probado aún en un Windows real: ejecuta antes
`Pruebas_Clonador.bat`, que clona entre dos discos virtuales sin tocar los tuyos.

No toca Defender, el firewall, Windows Update, los controladores ni los servicios.

Los detalles, lo que **no** se puede deshacer y cómo probarlo están en [LEEME.txt](LEEME.txt).
