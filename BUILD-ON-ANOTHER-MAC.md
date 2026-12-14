# Instalar AeroGrid en tu Mac

[Ver la demo de 20 segundos](https://raw.githubusercontent.com/fferrioli/aerogrid/main/docs/media/aerogrid.mp4) · [Ver ejemplos](README.md#try-it) · [Solucionar problemas](docs/troubleshooting.md)

**¿Ya lo tenés instalado?** Hacé clic derecho en el ícono de la barra de menú y elegí **Buscar actualizaciones…**. Si aparece **Actualizar AeroGrid…**, pulsalo y dejá que la app se reinicie. [Cómo funciona la actualización](docs/updates.es.md).

## Primera instalación

Necesitás **macOS 14 o posterior**, **Swift 6.2 o posterior** con un SDK compatible, **Python 3.9 o posterior**, Git e internet. El motor de ventanas viene incluido. Para usar gestos necesitás un trackpad multitáctil.

<details>
<summary>Cómo comprobar si tenés las herramientas</summary>

Abrí Terminal y ejecutá estos comandos.

```sh
sw_vers -productVersion
git --version
swift --version
python3 --version
```

Si faltan las herramientas de desarrollo, ejecutá `xcode-select --install`, completá la instalación de Apple y volvé a comprobar las versiones. Si Swift es anterior a 6.2, actualizá las Command Line Tools o Xcode. Las herramientas pueden requerir una versión de macOS más reciente que la app.

[Instalar las herramientas de Apple](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/) · [Compatibilidad de Xcode](https://developer.apple.com/xcode/system-requirements)

</details>

### 1. Cerrá otros gestores de ventanas

Si usás AeroSpace, cerralo antes de empezar. AeroGrid se instala en `~/Applications` y respalda la configuración existente. Podés compilarlo sin `sudo` y sin membresía paga de Apple Developer.

<details>
<summary>Opcional · Conservar los permisos entre actualizaciones</summary>

Con la firma predeterminada, macOS puede volver a pedirte Accesibilidad después de cada actualización. Para mantener la misma firma, agregá una línea con `python3 scripts/setup-signing.py &&` justo antes de `python3 scripts/install.py` en el bloque siguiente.

El comando crea una identidad autofirmada **AeroGrid Local Code Signing** en tu llavero de inicio de sesión. La primera vez tenés que aprobar las dos apps. El certificado no se marca como confiable ni cambia Gatekeeper. Podés consultar su estado con `python3 scripts/setup-signing.py --status` o eliminarlo con `python3 scripts/setup-signing.py --remove`.

</details>

### 2. Copiá el bloque completo en Terminal

```sh
mkdir -p "$HOME/Developer" &&
cd "$HOME/Developer" &&
git clone https://github.com/fferrioli/aerogrid.git &&
cd aerogrid &&
zsh scripts/build.sh &&
python3 scripts/install.py &&
open "$HOME/Applications/AeroGrid.app"
```

La primera compilación descarga las dependencias. Cuando termine, buscá el ícono de la cuadrícula en la barra de menú.

### 3. Habilitá las dos apps

1. Abrí **Ajustes del Sistema → Privacidad y seguridad → Accesibilidad**.
2. Activá **AeroGrid** y **AeroGrid Backend**. Si falta alguna, pulsá **+**, presioná **⇧⌘G** y escribí `~/Applications` para agregarla.
3. Hacé clic derecho en el ícono de la cuadrícula y elegí **Recuperar**. Después hacé un clic normal. Deberías ver tus ventanas en **Tus espacios**.

**Para ver el contenido de las ventanas**, abrí el menú del ojo en **Tus espacios** y elegí **Activar vistas previas…**. Permití la grabación de pantalla solo para **AeroGrid** y volvé a abrirlo si macOS te lo pide. Si preferís ver íconos, podés omitir este permiso.

## Probá el mapa

- **Buscá una ventana** con **⌘F**. Escribí parte del título, elegí un resultado con las flechas y pulsá **Return** para abrirlo en su pantalla.
- **Dale un espacio propio** arrastrándola a **+**. Si después la movés a otro espacio, la tarjeta temporal vacía desaparece. **⌘Z** deshace el movimiento.
- **Probá el trackpad** en **Ajustes → Gestos → Probar gestos** sin cambiar de espacio. Si se abre Mission Control, revisá **Ajustes del Sistema → Trackpad → Más gestos**. AeroGrid deja esos ajustes a tu criterio.

## Si algo falla

<details>
<summary>No veo ventanas o no funcionan los gestos</summary>

Con AeroGrid abierto, ejecutá lo siguiente en Terminal.

```sh
"$HOME/.local/bin/aerogrid" --health
```

Revisá que `accessibilityGranted`, `backendReady` y `gestureInputReady` estén en `true`. Si alguno sigue en `false`, consultá la [guía de recuperación](docs/recovery.es.md).

</details>

<details>
<summary>Ya tengo el código o recibí un ZIP</summary>

- **Código fuente**. Si ya tenés el repositorio actualizado, abrí su carpeta en Terminal y usá las últimas tres líneas del bloque de instalación. Para transferir el código desde otra Mac podés generar un ZIP con `python3 scripts/package-source.py` y extraerlo en la Mac de destino.
- **Paquete de prueba para Apple Silicon**. Si recibiste `AeroGrid-AppleSilicon.zip`, extraelo completo en una Mac con Apple Silicon, macOS 14+ y Python 3.9+. Cerrá los demás gestores y abrí `Install AeroGrid.command`. Después seguí el paso 3. Las actualizaciones desde el menú requieren las herramientas de compilación.

Si reemplazás una instalación manualmente, elegí **Salir de AeroGrid** y esperá a que también termine **AeroGrid Backend** antes de ejecutar el instalador. Los paquetes locales no están notarizados. Si la Mac está administrada y bloquea la instalación, consultá a IT.

</details>

## Desinstalar

Elegí **Salir de AeroGrid** y esperá a que termine el servicio. Si usaste la instalación de esta guía, ejecutá lo siguiente en Terminal.

```sh
cd "$HOME/Developer/aerogrid" &&
python3 scripts/uninstall.py
```

Se conservan tus datos y copias de seguridad. El desinstalador quita los cambios de AeroGrid de las configuraciones previas y conserva la configuración mínima si la creó el instalador.
