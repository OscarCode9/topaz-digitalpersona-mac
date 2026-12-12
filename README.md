# Topaz + DigitalPersona para macOS

Captura firmas con una tableta Topaz USB HID y previsualiza imágenes de huella de un lector DigitalPersona USB en Apple Silicon. La herramienta usa Swift, un adaptador USB en C, IOKit, AppKit y AVFoundation. Puedes probar cada dispositivo por separado.

[English quick start](#english-quick-start)

## Equipos probados

| Dispositivo | VID:PID | Cómo lo detecta macOS | Resultado observado |
| --- | --- | --- | --- |
| Topaz SigLite T-S460-HSB-R | `06a8:0043` | HID, página de uso `0xffa0` | Trazos del lápiz y confirmación en la vista previa |
| DigitalPersona U.are.U 5300 (rev. USB 0101) | `05ba:000e` | Cámara UVC, normalmente «PC Camera» | Luz azul verificada en el lector y captura confirmada en la vista previa |

Las pruebas físicas se hicieron en una Mac arm64 con macOS 26.5.2. El proyecto es independiente de los fabricantes. La compatibilidad con otras revisiones de hardware queda por comprobar.

## Inicio rápido

Instala las herramientas de línea de comandos de Xcode con `xcode-select --install` si aún las necesitas. Abre Terminal y ejecuta lo siguiente.

```sh
git clone https://github.com/OscarCode9/topaz-digitalpersona-mac.git
cd topaz-digitalpersona-mac
make test
make probe
```

`make test` usa datos sintéticos. `make probe` compila la aplicación con firma local y muestra el estado de los equipos en JSON. Con los dos dispositivos disponibles, el resultado se parece a este ejemplo.

```json
{"topaz":true,"digitalPersona":true,"cameraDenied":false}
```

### Firma

Ejecuta `make signature`. En la [SigLite T-S460](https://www.topazsystems.com/standard/t-s460.html) el trazo se muestra en la pantalla de la Mac. Dibuja una L, levanta el lápiz y añade un trazo separado. Comprueba la orientación y que los trazos queden separados. Pulsa **Repetir** para limpiar la vista o **Validar prueba** para terminar y descartar la imagen.

### Huella

Ejecuta `make fingerprint`. Si macOS solicita permiso de cámara, autorízalo para el proceso que abrió la captura. El programa selecciona únicamente el identificador UVC del DigitalPersona. Espera la luz azul y coloca el dedo centrado y quieto. La luz se apaga al congelar la imagen y vuelve a encenderse al pulsar **Repetir**. Cuando la imagen se congele, revisa que las crestas se distingan. Pulsa **Repetir** o **Validar prueba**.

La reconstrucción de huella es experimental. El filtro comprueba textura y exposición. Su alcance se limita a la captura de imágenes. La identificación de personas, la detección de vida y la evaluación certificada de calidad quedan fuera del proyecto.

### Diagnóstico

- `make check` abre ambos equipos durante cinco segundos e imprime conteos de cuadros y contactos. Requiere los dos dispositivos.
- Si un dispositivo figura como ausente, conecta una sola unidad de ese tipo y comprueba su identificador USB en Información del Sistema.
- Si aparece `cameraDenied`, revisa **Ajustes del Sistema → Privacidad y seguridad → Cámara**. Cierra otras aplicaciones que usen el lector.
- La ventana se cierra a los 90 segundos. Puedes cancelar antes con Esc.

## Integración y privacidad

La captura se procesa en memoria. Los comandos de vista previa descartan la imagen y el programa carece de conexiones de red. Para integrar la herramienta en otra aplicación, ejecuta `make build` y abre el binario como proceso hijo con la salida estándar conectada a una tubería privada.

| Argumentos del binario | Salida |
| --- | --- |
| `probe` | JSON de dispositivos |
| `signature` o `fingerprint` | Vista previa desechable |
| `signature --png` o `fingerprint --png` | PNG binario después de pulsar **Exportar PNG** |

El ejecutable se genera en `.build/USBCapture.app/Contents/MacOS/USBCapture`. Con `--png` rechaza una terminal como destino. Comprueba el código de salida antes de consumir la imagen. Mantén la salida binaria fuera de registros y repositorios.

| Código | Significado |
| --- | --- |
| 0 | Operación completada |
| 1 | Argumentos o destino de salida inválidos |
| 2 | Cancelación |
| 3 | Dispositivo ausente, ambiguo o incompatible |
| 4 | Permiso de cámara denegado |
| 5 | Fallo de lectura o de imagen |
| 6 | Tiempo o límite de puntos agotado |
| 7 | Falló el control de la luz o de la exposición. Cierra las demás capturas y reconecta el lector. |

## Cómo se interpretan los datos

**Topaz.** Cada reporte HID tiene ocho bytes. El primer byte indica la longitud de la carga útil. El siguiente contiene la sincronización y el estado de contacto. Cada coordenada se compone de dos campos de siete bits. La interpretación del lápiz se basa en las observaciones publicadas por [jmarino-it en topaz-sign-mac](https://github.com/jmarino-it/topaz-sign-mac).

**DigitalPersona.** El adaptador usa IOKit para comunicarse con la unidad de extensión UVC 6, selector 7, durante la sesión de vídeo. Comprueba que haya un único 5300 de la revisión probada y que su luz esté apagada. Desactiva temporalmente la exposición automática para evitar saturación, activa la luz principal y verifica la respuesta por USB. Al terminar, apaga la luz y restaura el modo de exposición. Si una terminación forzada interrumpe la limpieza y la luz permanece encendida, reconecta el lector.

El modo observado entrega cuadros YUY2 de 1360 × 540. El decodificador omite el relleno de AVFoundation al final de cada fila, interpreta el flujo como líneas monocromas de 1344 muestras y combina bloques de 2 × 2 para obtener una vista de 672 × 500. Es una interpretación experimental basada en las mediciones del dispositivo conectado. [HID documenta la enumeración como cámara](https://docs.hidglobal.com/digitalpersona-v4.3.0/ad/admin/troubleshoot.htm).

## English quick start

Native Swift capture utility for a Topaz USB HID signature pad (`06a8:0043`) and a DigitalPersona USB fingerprint reader (`05ba:000e`). Tested on Apple Silicon with macOS 26.5.2. Install the Xcode Command Line Tools, clone this repository and run the following commands from its root.

```sh
make test
make probe
make signature
make fingerprint
```

Each preview works independently. The fingerprint reader appears as a UVC camera, so macOS may request camera access. The app selects the matching external reader by model ID. **Repetir** resets the preview, **Validar prueba** discards the sample, and Esc cancels. The fingerprint decoder is experimental and supports image capture only.

For integration, run `make build` and launch `.build/USBCapture.app/Contents/MacOS/USBCapture` with `signature --png` or `fingerprint --png`. Read binary stdout through a private pipe after the user confirms **Exportar PNG**. Check the exit status before processing the result. Keep biometric images out of logs and issue reports.
