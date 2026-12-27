# Loot Rememberer Forever

![Loot Rememberer Forever](logo.jpg)

Port del addon original de 3.3.5a (Bilal Akil) al cliente oficial
**World of Warcraft: Forever** (beta 1.60.1, interfaz `16001`, API moderna 12.x).

**Versión actual:** `0.5.4-forever`

## Qué hace

- **Clic derecho** en un boton de roll (Pasar / Necesidad / Codicia / Transmog)
  guarda esa eleccion para el objeto y aplica el roll en ese momento.
- **Auto-roll**: la proxima vez que ese mismo objeto salga a roll, el addon
  elige automaticamente la opcion guardada.
- **Ventana principal** (`/lr` o clic izquierdo en el icono del minimapa):
  - **Registros**: lista paginada de decisiones guardadas. Cada registro tiene un
    desplegable para cambiar la decision (Necesidad / Codicia / Pasar /
    Desencantar / Transmog) y un boton **X** para eliminarlo. Filtro por nombre
    o ID. Debajo hay una fila para **agregar un registro a mano**: escribe el
    ID del objeto, elige la decision y pulsa **Anadir** (o Enter).
  - **Historial**: solo los objetos que has ganado, separados por
    Mazmorras / Bandas / Mundo. Cada objeto muestra cuantas veces ha caido y
    cuantas has ganado; el tooltip opcional indica en que sitios cayo.
- **Ventana de rolls** (`/lr rolls`): muestra los rolls de la sesion actual.
- **Roll en vivo**: al empezar un roll de grupo aparece una ventana propia con
  el estilo de la captura: borde del color de calidad, icono y nombre del
  objeto, estado de cada jugador, botones Need / Greed / Pass (y Desencantar /
  Transmog si estan disponibles), cuenta atras y barra de tiempo. Sustituye
  visualmente al marco nativo; el clic derecho y el auto-roll siguen
  funcionando. Se activa o desactiva con `/lr live`.
- **Configuracion** (`/lr config`, clic derecho en el icono del minimapa, o la
  pestana **Opciones** de la ventana):
  por personaje o cuenta, icono de minimapa, ventana de chat, historial
  (incluye activar el detalle del tooltip, apagado por defecto),
  estilo de la ventana de rolls y borrado de datos.

## Cambios respecto al original

| Original (3.3.5 / Ascension) | Forever |
|---|---|
| `GetItemInfo`, `GetItemIcon` globales | `C_Item.GetItemInfo`, `C_Item.GetItemIconByID`, `C_Item.GetItemInfoInstant` |
| Registros guardados por enlace `item:123` | Registros por **ID numerico** del objeto (migra claves antiguas) |
| `ConfirmLootRoll` | Solo `RollOnLoot` (ya no hace falta confirmar) |
| `disenchantButton`, `UnitSpecAndIcon`, `ACTIVE_MANASTORM_UPDATED`, dificultad "Ascended", SpecTip, `DEMODAL_DB` | Eliminados. Desencantar se sigue leyendo en el historial si el servidor lo usa, y cae a Codicia/Transmog al auto-rollear |
| ElvUI | Eliminado (no existe ElvUI para Forever) |
| Librerias Ace3 de 2013 | Ace3 master (AceGUI r41), LibDataBroker-1.1 y LibDBIcon-1.0 actuales |
| `## Interface: 30300` | `## Interface: 16001` |
| Funciones que faltaban en el repo 2.0 (`GetHistory`, `InitRollsWindow`, `SelectTab`, ...) | Implementadas |

Tambien se protegen los valores "secretos" de Forever/Midnight con
`issecretvalue()` antes de compararlos o usarlos como clave.

## Cambios de la version 0.5.4-forever

- Corregidos los errores de AceGUI al abrir las pestanas **Registros** y
  **Opciones** (`bad argument #1 to 'SetText'` y `attempt to index field 'list'
  (a nil value)`). El fallo estaba en como Loot Rememberer usaba los
  desplegables compartidos de AceGUI, no en AutoBar:
  - los desplegables de Opciones ahora reciben siempre un mapa
    `{ valor = texto }` con textos de tipo texto (antes se pasaba una lista de
    tablas que AceGUI intentaba pintar como texto);
  - al cambiar de pestana se olvidan las filas de Registros para no seguir
    usando desplegables que AceGUI ya libero y reciclo para otros widgets;
  - cada fila de Registros comprueba que su desplegable conserve la lista de
    decisiones antes de fijar el valor.
- Evitado que un refresco diferido del filtro de calidad del Historial se
  ejecute despues de salir de esa pestana.
- El clic izquierdo en el icono del minimapa abre siempre la pestana Registros
  (antes podia abrir en Opciones si era la ultima pestana usada).

## Cambios de la version 0.5.3-forever

- Nueva ventana de **roll en vivo** (`LiveRolls.lua`), inspirada en el diseno
  de la captura:
  - marcos apilados para los rolls simultaneos;
  - borde e icono con el color de calidad del objeto;
  - nombre, cantidad, etiqueta **BoP** y linea "Looted by ...";
  - lista de estados de los jugadores (Need / Greed / Pass / Desencantar /
    Transmog, con el numero de `/roll` y el ganador marcado en dorado);
  - botones Need / Greed / Pass y, cuando el objeto lo permite, Desencantar y
    Transmog;
  - cuenta atras y barra de tiempo que pasa de verde a amarillo y rojo.
- El clic derecho en los botones de la ventana nueva sigue guardando la
  decision; el auto-roll de `Core.lua` se refleja automaticamente en ella.
- Los marcos nativos `GroupLootFrame1..4` se ocultan mientras la ventana propia
  esta activa. Si la ventana falla, el addon se desactiva sola y devuelve el
  control a los marcos del juego.
- Nuevos ajustes: **Usar ventana de roll en vivo** y **Mantener el resultado
  visible (segundos)** en `/lr config`.
- Nuevo comando `/lr live` para activar o desactivar la ventana.

## Cambios de la version 0.5.2-forever

- La pestana **Opciones** ya no guarda una referencia fija a la tabla de
  ajustes: al cambiar entre perfil por personaje y global, los controles
  escriben en el perfil activo.
- **Transmog** completado: el historial reconoce los mensajes de roll de
  Transmog y la ventana de rolls usa su icono y su prioridad correctos.
- Los valores de `/roll` pendientes caducan a los 60 segundos y se limpian al
  empezar o borrar una sesion, evitando asignar un numero antiguo a un roll
  nuevo.
- La informacion de jugadores del historial se actualiza buscando su token de
  grupo real (antes se llamaba a `UnitName` con un nombre, que no funciona).
- Los filtros de calidad del historial se guardan en la base de datos.
- `OnDisable` desregistra eventos, desengancha hooks y oculta las ventanas.
- La ventana de rolls interpreta `rollsWindowFadeOutEnabled` de forma
  consistente (apagado por defecto).

## Instalacion

Copia la carpeta `LootRememberer` a:

```
C:\Games\World of Warcraft\_forever_\Interface\AddOns\LootRememberer
```

Debe quedar `...\AddOns\LootRememberer\LootRememberer.toc`.

## Pruebas recomendadas en el juego

1. `/lr` abre la ventana y las tres pestanas (Registros, Historial, Opciones) funcionan.
2. `/lr config` abre la configuracion (Interfaz > AddOns > Loot Rememberer).
3. En un grupo, clic derecho en un boton de roll: debe guardar y rollear, y
   avisar en el chat.
4. El mismo objeto en otro roll debe rollearse solo.
5. La pestana Historial debe mostrar la sesion y los rolls, con el contador
   "(N caidas · M ganadas)" en cada objeto.
6. `/lr rolls` muestra la ventana de rolls de la sesion.
7. En un roll de grupo debe aparecer la ventana en vivo con el objeto, los
   botones y la cuenta atras. Comprueba que:
   - clic izquierdo en Need/Greed/Pass rollea;
   - clic derecho guarda la decision y rollea;
   - los estados de los demas jugadores y sus numeros de `/roll` aparecen en la
     lista;
   - al terminar el tiempo la ventana muestra el resultado unos segundos y se
     cierra;
   - `/lr live` desactiva la ventana y vuelve a mostrar el marco del juego.

Si sale un error, abre la ventana de errores (`/console scriptErrors 1`) y
copia el texto: es lo unico que no se puede comprobar sin ejecutar el juego.
