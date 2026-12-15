# Instalar AeroGrid en tu Mac

[**Copiar el prompt para un agente**](#instalar-con-un-agente) · [**Resolver un error de Swift**](#resolver-un-error-de-swift) · [Ver la demo](https://raw.githubusercontent.com/fferrioli/aerogrid/main/docs/media/aerogrid.mp4) · [Ver ejemplos](README.md#try-it) · [Solucionar problemas](docs/troubleshooting.md)

**¿Ya lo tenés instalado?** Hacé clic derecho en el ícono de la barra de menú y elegí **Buscar actualizaciones…**. Si aparece **Actualizar AeroGrid…**, pulsalo y dejá que la app se reinicie. [Cómo funciona la actualización](docs/updates.es.md).

## Primera instalación

**Primero comprobá la versión de Swift.** AeroGrid funciona desde macOS 14. Para compilar la app y el motor de ventanas en tu Mac necesitás **Swift 6.2 o posterior** y un SDK de macOS compatible. Abrí Terminal y ejecutá este comando.

```sh
swift --version
```

Buscá el número que sigue a `Apple Swift version`. Si dice **6.2** o superior, podés seguir. Ignorá el número de `swift-driver`. **¿Dice 6.0, 6.1 o te da un error?** [Resolvé el problema antes de descargar AeroGrid](#resolver-un-error-de-swift).

También necesitás **Python 3.9 o posterior**, Git e internet. El mapa funciona con el mouse. Para usar gestos necesitás un trackpad multitáctil.

<details>
<summary>Comprobar macOS, Git, Python y el SDK</summary>

```sh
sw_vers -productVersion
git --version
python3 --version
xcrun --sdk macosx --show-sdk-version
```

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

## Instalar con un agente

Copiá este bloque en un agente de programación que pueda ejecutar comandos **en tu Mac**. Los permisos que pida macOS los aprobás vos.

```text
Instalá AeroGrid en esta Mac desde la rama main publicada en
https://github.com/fferrioli/aerogrid.git siguiendo BUILD-ON-ANOTHER-MAC.md.
Hacé la instalación y verificá el resultado. Conservá mis archivos, mi
configuración, la distribución de mis ventanas y los respaldos.

Comprobá macOS 14+, Git, Python 3.9+, el SDK de macOS y las versiones que muestran
swift --version y xcrun swift --version. Ambos paquetes necesitan Swift 6.2+.
Si falta o es anterior, buscá herramientas compatibles de Apple ya instaladas.
Seleccionalas solo para esta sesión o ayudame a instalar las que correspondan.
Volvé a comprobar la versión antes de compilar. Conservá los Package.swift,
la selección global de Xcode y las protecciones de macOS. Consultame antes
de actualizar macOS. Si no podés seguir, indicame las versiones exactas.

Retomá una copia verificada y sin cambios locales o cloná en una carpeta nueva.
Ejecutá zsh scripts/build.sh. Si termina bien, asegurate de que los otros
gestores de ventanas y las dos apps de AeroGrid se hayan cerrado normalmente.
Ejecutá python3 scripts/install.py y luego open "$HOME/Applications/AeroGrid.app".

Guiame para habilitar AeroGrid y AeroGrid Backend en Accesibilidad y pulsar
Recuperar. Dejá la grabación de pantalla como opcional. Ejecutá
"$HOME/.local/bin/aerogrid" --health y comprobá que accessibilityGranted,
backendReady y gestureInputReady estén en true. Si necesitás que intervenga,
decime el paso exacto y continuá después. Nunca me pidas contraseñas por chat.
```

## Resolver un error de Swift

Si aparece `is using Swift tools version 6.2.0` y el mensaje indica que tenés una versión anterior, conservá la carpeta que descargaste. Elegí el caso que corresponda.

| Qué ves | Qué hacer |
| --- | --- |
| Faltan las herramientas de desarrollo | Ejecutá `xcode-select --install`, completá el [instalador de Apple](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/) y repetí `swift --version`. |
| Swift es anterior a 6.2 o aparece “already installed” | Abrí **Ajustes del Sistema → General → Actualización de software** y buscá **Command Line Tools for Xcode**. Si usás Xcode completo, actualizalo y abrilo una vez para finalizar la instalación. |
| No aparece una actualización compatible | Consultá la [tabla de Apple](https://developer.apple.com/xcode/system-requirements). Por ejemplo, Xcode 26 incluye Swift 6.2 y requiere macOS 15.6 o posterior. Aunque la Mac pueda ejecutar AeroGrid, quizás necesites actualizar macOS para compilarlo. |

**¿Ya instalaste herramientas nuevas y sigue apareciendo una versión vieja?** Si `swift --version` y `xcrun swift --version` difieren, otra copia de Swift puede estar tomando prioridad. Comprobá qué está usando Terminal.

```sh
xcode-select -p
command -v swift
xcrun swift --version
```

Si tu Xcode actualizado está en `/Applications/Xcode.app`, usá este bloque. Si actualizaste las Command Line Tools por separado, reemplazá la ruta de la primera línea por `/Library/Developer/CommandLineTools`. Así [elegís las herramientas solo para esta sesión](https://developer.apple.com/documentation/xcode/configuring-command-line-tools-settings/) y le das prioridad al Swift de Apple.

```sh
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
export PATH="/usr/bin:$PATH"
swift --version
xcrun --sdk macosx --show-sdk-version
```

Cuando veas **Swift 6.2 o posterior** y el SDK muestre una versión, seguí en **la misma ventana de Terminal**. Si todavía no descargaste AeroGrid, [empezá por el paso 1](#1-cerrá-otros-gestores-de-ventanas). Si ya lo descargaste con esta guía y falló la compilación, cerrá los otros gestores y retomá desde tu carpeta.

```sh
cd "$HOME/Developer/aerogrid" &&
zsh scripts/build.sh &&
python3 scripts/install.py &&
open "$HOME/Applications/AeroGrid.app"
```

Después [habilitá Accesibilidad](#3-habilitá-las-dos-apps). El actualizador del menú usa las herramientas predeterminadas de la Mac. Si solo te funciona desde Terminal, revisá **Xcode → Settings → Locations → Command Line Tools** antes de actualizar desde el menú.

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
