# L2 Sur para Linux

Instala, actualiza y abre el cliente de **L2 Sur** en Linux con un solo archivo. No hace falta instalar Wine ni usar `sudo`.

## Instalación

```bash
curl -fL https://l2sur.cl/linux.sh -o l2sur.sh && bash l2sur.sh
```

La primera vez descarga unos 12 GB. Se puede cortar cuando quieras: al volver a ejecutarlo sigue desde donde quedó. Al terminar, el juego se abre solo y queda un acceso directo **L2 Sur** en el menú de aplicaciones.

## Requisitos

- Procesador x86 de 64 bits.
- Placa de video compatible con **Vulkan 1.3**, con su controlador instalado.
- **25 GB** libres en un disco de Linux (ext4, btrfs, xfs). No sirven NTFS ni exFAT.

Si falta algún programa, el script dice cuál es y con qué comando se instala en tu distribución.

Para instalar en otro disco:

```bash
L2SUR_HOME=/ruta/a/otra/carpeta bash l2sur.sh
```

## Actualizaciones

Cada vez que abres el juego, el script busca archivos nuevos y descarga solo los que cambiaron. También se actualiza a sí mismo. Si no hay conexión con el servidor de descargas, abre la versión instalada.

## Opciones

| Opción | Qué hace |
|---|---|
| `--sin-actualizar` | Abre el juego sin buscar actualizaciones |
| `--reparar` | Revisa todos los archivos, repone los dañados y restablece la configuración. Guarda la anterior en `User.ini.bak` |
| `--log` | Guarda un diagnóstico para pedir ayuda |
| `--desinstalar` | Borra el juego y todo lo que instaló el script |

La pantalla y los gráficos se cambian desde las opciones del juego.

## Qué instala

Todo queda en `~/.local/share/l2sur`, salvo el acceso directo. No toca otros programas ni otras instalaciones de Wine.

| Componente | Origen |
|---|---|
| Cliente del juego | `files.l2sur.cl`, el mismo servidor del launcher de Windows |
| Wine 11.22 (staging) | [Kron4ek/Wine-Builds](https://github.com/Kron4ek/Wine-Builds) |
| DXVK 2.4.1 | [doitsujin/dxvk](https://github.com/doitsujin/dxvk) |
| Fuente Tahoma | [corefonts](https://sourceforge.net/projects/corefonts/) |

Cada descarga se verifica antes de usarse. El script cambia una instrucción en la copia propia de Wine, porque sin ese cambio el juego se puede cerrar al iniciar sesión.

## Desarrollo

```bash
tests/run.sh            # todas las pruebas, con un servidor local y un Wine simulado
tests/run.sh update     # solo las que contienen "update" en el nombre
```

Para publicar una versión: subir el número de `VERSION` en `l2sur.sh` y crear un release con ese archivo adjunto. Los jugadores la reciben la próxima vez que abren el juego.

`https://l2sur.cl/linux.sh` es una regla de redirección de Cloudflare (código 302) hacia `https://github.com/southgames-ai/l2sur-linux/releases/latest/download/l2sur.sh`. Tanto el comando de instalación como la actualización automática usan esa dirección.

## Licencia

El script se distribuye bajo la licencia [MIT](LICENSE). Este repositorio no contiene archivos del juego. Lineage II es una marca de NCSOFT; Wine, DXVK y las fuentes tienen sus propias licencias.
