# Ayuda, DNS Pair Watch

@ Primeros pasos

## Qué es DNS Pair Watch {#what}

DNS Pair Watch es un panel para quienes usan Pi-hole en más de una máquina, para que el DNS siga funcionando cuando una de ellas falla. La mayoría usa una pareja en casa, una Pi principal y otra de respaldo. Algunos usan tres o más, o Pi en varios lugares, como una casa y una oficina. DNS Pair Watch funciona en cada una de ellas y las muestra una junto a otra, así ve de un vistazo si cada una responde, si todas bloquean lo mismo, a qué temperatura trabajan y si tienen actualizaciones pendientes.

También hace el trabajo rutinario, una Pi cada vez y solo mientras otra Pi responde al DNS: actualizar las listas de bloqueo, actualizar Pi-hole, instalar actualizaciones del sistema, reiniciar, hacer copias de seguridad y copiarlas a otro lugar. Y aporta la prueba de que su DNS es resiliente: un simulacro de conmutación que mide el traspaso, un informe mensual de disponibilidad y un registro de auditoría que muestra quién hizo qué.

Es un proyecto independiente. No está creado, respaldado ni soportado por Pi-hole LLC, y funciona junto a Pi-hole sin cambiar nada de Pi-hole.

### Cómo funciona

Cada Pi tiene su propia copia, y cada copia solo se mide a sí misma. La página que abre pide sus mediciones a cada Pi y las reúne. Por eso puede abrir el panel desde cualquier Pi, o desde la dirección compartida, y verlas todas.

| Parte | Qué hace |
|---|---|
| Mediciones | Cada 2 minutos registra temperatura, una consulta de prueba, limitación, actualizaciones pendientes, ventilador, alimentación y si la Pi tiene la dirección compartida. |
| Detalles | Cada 5 minutos registra hardware, versiones, servidores DNS, listas de bloqueo, estado del almacenamiento, keepalived y nebula-sync, y prueba tres servicios DNS públicos (Quad9, Google y Cloudflare). |
| Servidor web | Sirve la página y el historial en el puerto 8099, por IPv4 e IPv6. Funciona con el usuario sin privilegios `nobody`. |
| Ejecutores de tareas | Pequeños servicios del sistema que realizan las tareas iniciadas desde la página, después de que el servidor web compruebe que usted puede hacerlo. |
| Copia nocturna | Una copia Teleporter de la configuración de Pi-hole a las 03:30, guardada en la Pi y copiada a los destinos elegidos. |

El servidor web nunca ejecuta nada como administrador. Deja una solicitud en una carpeta, y un servicio del sistema iniciado solo para eso la recoge. Así la parte expuesta a la red sigue siendo tan pequeña y tan limitada como es posible.

## Qué necesita {#need}

- Dos o más máquinas con Pi-hole versión 6, hasta ocho. Una sola máquina también funciona, pero entonces nada puede sustituirla.
- Raspberry Pi OS, Debian o Ubuntu en una versión que aún reciba actualizaciones, con systemd y Python 3.9 o posterior. Pi-hole también funciona en sistemas como Fedora o Alpine, que DNS Pair Watch no admite.
- Pi-hole instalado directamente o en un contenedor Docker. El instalador encuentra el contenedor, o usted lo indica con `DPW_PIHOLE_CONTAINER`.
- Una dirección fija para cada Pi, IPv4 o IPv6.
- Extras opcionales que el panel muestra cuando los encuentra: una dirección compartida con keepalived, nebula-sync para copiar ajustes entre las Pi, dnscrypt-proxy para DNS cifrado, un SSD NVMe y un ventilador. Una fila de algo que no tiene muestra un guion.

### Hardware

| Parte | Mínimo | Recomendado |
|---|---|---|
| Placa | Raspberry Pi 3 B o Zero 2 W, o cualquier máquina de 64 bits con Debian o Ubuntu | Raspberry Pi 4 con 2 GB o más, o Raspberry Pi 5 |
| Memoria | 1 GB | 2 GB, y 4 GB para la red de una oficina o una vista central de muchas instalaciones |
| Almacenamiento | una tarjeta SD de 8 GB con 4 GB libres | un SSD NVMe o USB, o una tarjeta SD A2 de alta resistencia de 32 GB |
| Red | Wi-Fi | Ethernet por cable |
| Alimentación | la fuente oficial | la fuente oficial, cada Pi en su propio enchufe, y un pequeño SAI para el router y una Pi |

DNS Pair Watch es ligero: su servicio web usa unos 30 MB de memoria, una lectura cuesta unos segundos de procesador cada dos minutos, y el historial, las copias y el registro de auditoría se quedan muy por debajo de 300 MB en un año. Pi-hole por sí solo pide 512 MB de memoria y 2 GB de espacio libre. La parte más pesada es la búsqueda de tráfico sospechoso, que lee un día de consultas cada diez minutos. Con 200.000 consultas al día tardó unos 4 segundos en una pequeña máquina x86: cuente con varias veces más en una Pi 3 y prefiera una Pi 4 o Pi 5 para una red con mucho tráfico.

Algunas lecturas solo existen en cierto hardware. Una Pi 5 mide su tensión de entrada y su consumo, una Pi 4 no puede. Las tarjetas SD no tienen sensor de temperatura.

## Instalar {#install}

Copie `install.sh` en cada Pi y ejecútelo allí. Pide las direcciones de las dos primeras Pi y la dirección compartida. Dé las mismas respuestas y la misma contraseña de admin en cada Pi.

```
sudo DPW_PASSWORD='a-strong-password' bash install.sh
```

Puede indicarlo todo de antemano, útil para un script o una segunda ejecución:

```
sudo DPW_PASSWORD='a-strong-password' \
     DPW_PI1_NAME='pi-hole' DPW_PI1_ROLE='Master' DPW_PI1_IP='192.168.1.10' \
     DPW_PI2_NAME='pi-backup' DPW_PI2_ROLE='Backup' DPW_PI2_IP='192.168.1.11' \
     DPW_SHARED_IP='192.168.1.12' bash install.sh
```

| Opción | Significado |
|---|---|
| `DPW_ADMIN` | El nombre del primer admin, admin si no elige otro. |
| `DPW_PASSWORD` | La contraseña de ese admin, al menos 8 caracteres. Sin ella, la primera instalación la pide. |
| `DPW_PI1_*`, `DPW_PI2_*` | Nombre, función y dirección de la primera y la segunda Pi. Añada más Pi después en Ajustes. |
| `DPW_SHARED_IP` | La dirección compartida de la primera sede, u omítala si no usa ninguna. |
| `DPW_PORT` | El puerto, 8099 si no elige otro. |
| `DPW_HTTPS=1` | Empieza con HTTPS activado. |
| `DPW_CERT`, `DPW_KEY` | Su propio certificado y su clave, en lugar de los que crea la Pi. |
| `DPW_FAILOVER=1` | Configura además la conmutación con keepalived, vea [Conmutación con keepalived](#failover). |
| `DPW_FAILOVER_REPLACE=1` | Sustituye una configuración de keepalived hecha por usted. Se guarda una copia. |
| `DPW_LOG2RAM=1` | Mantiene los registros del sistema en memoria para cuidar una tarjeta SD. Necesita reiniciar después. |
| `DPW_PIHOLE_CONTAINER` | El contenedor Docker donde funciona Pi-hole, cuando el instalador no debe buscarlo. |
| `DPW_PIN` | El PIN compartido de la versión 22 y anteriores, aún aceptado como contraseña de admin. |

Al terminar, el instalador muestra la dirección del panel, por ejemplo `http://192.168.1.10:8099`. Ejecutarlo de nuevo conserva ajustes, usuarios, registro de auditoría, historial y copias.

### Más de dos Pi, y más de un lugar

Instale DNS Pair Watch en cada Pi con la misma contraseña de admin. Después abra **Ajustes**, pulse **Añadir una Pi** para cada Pi adicional, indique su dirección y su sede, y guarde en cada Pi. Cierre sesión y vuelva a iniciarla para tener sesión también en las Pi nuevas, y guarde una vez más para que reciban los mismos ajustes.

Una sede es un lugar cuyas Pi sirven a los mismos dispositivos, normalmente una casa o una oficina. Las Pi de una misma sede se cubren entre sí: una tarea que interrumpe el DNS en una de ellas solo empieza mientras otra Pi de esa sede responde. Cada sede puede tener su propia dirección compartida.

### Instalar desde el repositorio apt

DNS Pair Watch también es un paquete Debian en un repositorio apt firmado. Las actualizaciones llegan entonces con sus actualizaciones normales del sistema, y apt comprueba la firma de cada paquete.

```
curl -fsSL https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt/dnspairwatch-archive-keyring.gpg | sudo tee /usr/share/keyrings/dnspairwatch.gpg > /dev/null
echo "deb [signed-by=/usr/share/keyrings/dnspairwatch.gpg] https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt ./" | sudo tee /etc/apt/sources.list.d/dnspairwatch.list
sudo apt update && sudo apt install dnspairwatch
sudo dnspairwatch-setup
```

`dnspairwatch-setup` hace las mismas preguntas que `install.sh` y acepta las mismas opciones. Una Pi que ya ejecuta DNS Pair Watch se actualiza en el sitio cuando llega el paquete. El repositorio contiene exactamente el instalador firmado por la clave de versiones, así que ambos caminos instalan lo mismo. `sudo apt remove dnspairwatch` lo quita y conserva su historial, `sudo apt purge dnspairwatch` borra también este.

## Primeros pasos tras instalar {#first}

1. Abra el panel y pulse **Iniciar sesión** en el menú de la izquierda. Tras una actualización desde la versión 22 o anterior, inicie sesión como admin con su PIN antiguo y elija una contraseña.
2. Abra **Ajustes**, revise nombres, funciones, direcciones y sedes, y guarde en cada Pi.
3. En **Mi cuenta**, active el inicio de sesión en dos pasos.
4. Si usa HTTPS, confíe una vez en la autoridad de certificación de cada Pi en cada dispositivo, vea [HTTPS](#https).
5. En **Alertas**, configure al menos un canal y envíe una prueba.
6. En **Copias de seguridad**, añada un destino que no sea el propio disco de la Pi.
7. En cada Pi, ejecute el autodiagnóstico: `sudo dnspairwatch-doctor`. Debería terminar sin nada roto.

@ Uso diario

## Leer el panel {#read}

### El menú de la izquierda

Arriba: el nombre, la versión y su fecha, luego cada Pi con su tiempo en marcha, si las listas coinciden y cuándo se ejecutó nebula-sync por última vez. Debajo, las funciones, el idioma y el tema de color. En un teléfono el menú se pliega en el botón **Menú**.

### El panel superior

**Sirve la red** muestra, para cada sede, qué Pi tiene la dirección compartida. Avisa cuando varias Pi la reclaman o cuando ninguna la tiene. **Ajustes en cada Pi** compara listas de bloqueo, reglas de permitir y denegar, grupos, registros DNS locales y servidores DNS de todas las Pi. Cuando difieren, **ver qué** enumera cada entrada que solo tienen algunas Pi. **Sincronización** muestra cuándo nebula-sync copió los ajustes por última vez.

### Las tarjetas

Cada Pi tiene una tarjeta, y todas muestran las mismas filas en el mismo orden, para leer de una a otra. Con más de una sede, las tarjetas se agrupan bajo el nombre de su sede. El punto junto al nombre es verde cuando el DNS responde, rojo cuando no y gris cuando la Pi no responde o no ha enviado nada en 5 minutos.

| Sección | Qué ve |
|---|---|
| Estado | Si el DNS responde, y la parte de comprobaciones respondidas en el periodo § El último simulacro de conmutación y el estado de keepalived § Tiempo de resolución, tiempo en marcha y última medición |
| Actualizaciones | Versiones de Pi-hole y actualizaciones pendientes § nebula-sync, paquetes del sistema y contenedores Docker § La ventana de mantenimiento, la última tarea y los botones de tareas |
| Temperaturas, Alimentación y refrigeración | Temperatura del procesador y del SSD, limitación § Ventilador, tensión de entrada y consumo en una Pi 5, energía usada |
| Red, Servidores DNS | Enlace Ethernet y fuente de alimentación § A dónde envía Pi-hole sus preguntas § dnscrypt-proxy con cada servidor cifrado, su tiempo de respuesta y el más rápido |
| Listas de bloqueo, Consultas | Dominios bloqueados y última actualización de gravity § Consultas y parte bloqueada en el periodo, contadas en directo cada 15 segundos § Dominios más bloqueados y dispositivos más activos |
| Estado del almacenamiento, Copias de seguridad | Escrituras y errores de la tarjeta SD, desgaste y errores del SSD § La última copia de la configuración, a dónde se copió, Descargar y Copiar ahora |
| Hardware, Periféricos | Modelo, placa, procesador, memoria, firmware, almacenamiento y sistema operativo § Dispositivos USB y PCIe, HAT, pantallas, cámaras, Wi-Fi, Bluetooth y puertos de red |

### En el teléfono

En una pantalla estrecha la página empieza con una línea por Pi: el punto, si el DNS responde, la temperatura y si hay actualizaciones pendientes. Toque una línea para ir a su tarjeta. Las secciones de las tarjetas están plegadas bajo sus títulos, toque un título para abrirlo o cerrarlo. La página recuerda qué secciones abrió. Los botones del periodo están en una fila que se desliza de lado.

### Gráficos

Elija un periodo arriba, de 6 horas a un año, o sus propias fechas. Los periodos de más de 8 días muestran medias horarias, y el valor más alto de cada leyenda sigue siendo el pico real. Pase el puntero sobre un gráfico para leer los valores exactos.

- **Consultas en el tiempo** muestra las consultas de todas las Pi juntas por hora, o por día en periodos largos, con la parte bloqueada.
- **Temperatura** muestra cada Pi con las líneas de aviso y de alarma.
- **Respuestas DNS** muestra una franja verde, roja o gris por Pi. Gris significa sin datos, normalmente porque la Pi estaba apagada o reiniciando.
- **Tiempo de resolución** muestra, para cada Pi, cuánto tarda en resolver un nombre que nunca ha visto.
- **Servicios DNS públicos** muestra Quad9, Google y Cloudflare probados desde su línea, cifrados y en el puerto 53 normal. Las marcas rojas de abajo son pruebas sin respuesta. Si las pruebas cifradas responden y las del puerto 53 fallan, algo en su línea bloquea el DNS normal.

### Dispositivos ruidosos, eventos y el icono de la pestaña

**Dispositivos ruidosos en este periodo** enumera cualquier dispositivo que pide el mismo nombre bloqueado cientos de veces al día, y cualquier dispositivo que consulta por nombre cada dirección de su red, como hace un escáner de red. Cada línea dice qué lo causa normalmente y qué hacer. Haga clic en un dispositivo para ver los nombres que más pide.

La tabla de abajo enumera cortes, vacíos, reinicios y conmutaciones del periodo. La pestaña del navegador muestra un punto por Pi con los colores de las tarjetas, y su título cuenta las Pi que necesitan atención.

## Las tareas y sus protecciones {#tasks}

Toda tarea que puede interrumpir el DNS solo empieza cuando otra Pi de la misma sede responde al DNS, y en una sede solo se ejecuta una tarea a la vez. Las Pi que cubren se toman de los ajustes de la propia Pi, así que una página web no puede desviar la comprobación. Los operadores y los admins pueden iniciar tareas, los lectores no.

| Botón | Qué ocurre | Protecciones |
|---|---|---|
| Actualizar | Una medición nueva de esa Pi. | No hace falta iniciar sesión § Como mucho cada 15 segundos |
| Actualizar gravity ahora | Descarga de nuevo las listas de bloqueo. El DNS sigue funcionando. | No en los 5 minutos siguientes a la última actualización § No mientras se ejecuta otra tarea |
| Actualizar Pi-hole | Ejecuta `pihole -up`. El DNS de esa Pi se detiene uno o dos minutos. | Otra Pi de la sede responde al DNS § Vuelve a comprobar el DNS después |
| Buscar actualizaciones | Renueva las listas de paquetes, no instala nada. | Las mismas comprobaciones |
| Instalar actualizaciones del sistema | Una actualización completa que conserva sus archivos de configuración. | Otra Pi de la sede responde al DNS § Indica cuándo hace falta reiniciar |
| Actualizar firmware de arranque | En una Pi 4 o Pi 5, escribe un firmware de arranque más nuevo durante un reinicio. Solo aparece si hay una actualización. | Otra Pi de la sede responde al DNS § No corte la corriente durante ese reinicio |
| Actualizar contenedores | Descarga imágenes más nuevas para cada contenedor de Docker Compose y reinicia los que cambiaron. | Otra Pi de la sede responde al DNS § Vuelve a comprobar el DNS después |
| Sincronizar ahora | En la Pi que ejecuta nebula-sync, copia al momento ajustes, listas y registros DNS locales a las otras Pi. | Espera a que nebula-sync indique el éxito § Comprueba después que cada otra Pi de la sede responde |
| Simulacro de conmutación | En la Pi que tiene la dirección compartida, mide el traspaso, vea [Demostrar la resiliencia](#proof). | keepalived siempre se reanuda |
| Actualizar panel | Instala la última versión de DNS Pair Watch desde GitHub, conservando todo lo que ha configurado. | Solo instala una versión firmada con la clave de publicación § El DNS no se ve afectado |
| Servidores del proxy, Aplicar | Elige qué servidores cifrados puede usar dnscrypt-proxy. | Vuelve a poner la lista anterior si el DNS no responde después |
| Reiniciar | Reinicia la Pi. Queda fuera de la red cerca de un minuto. | Otra Pi de la sede responde al DNS |
| Copiar ahora, Descargar | Hace una copia Teleporter, o descarga una de las 14 últimas. | Las copias solo las puede leer el panel |

Actualice una Pi, espere a que su tarjeta muestre hecho, y solo entonces actualice la siguiente. La página rechaza una segunda tarea mientras una está en marcha. Una Pi sola en su sede puede seguir haciendo copias y actualizando el panel, pero las tareas que interrumpen el DNS esperan a que tenga compañera. El botón **Pi-hole** de cada tarjeta abre la interfaz web de Pi-hole de esa Pi. **Terminal** abre el terminal de su ordenador con `ssh` hacia esa Pi, con el usuario SSH de los ajustes.

Si no ha iniciado sesión cuando pulsa un botón de tarea, se abre el inicio de sesión y dice qué tarea espera. La tarea empieza en cuanto inicia sesión, y un mensaje arriba de la página confirma que ha empezado.

## Consultar, permitir y bloquear un nombre {#lookup}

En **Consultar un nombre**, escriba un nombre como example.com y pulse **Consultar**. Cada Pi responde entonces por sí misma: si bloquea el nombre o lo responde, cuánto tardó, y cuáles de sus listas de bloqueo, listas de permitidos y reglas propias contienen el nombre, reglas regex incluidas. Una diferencia entre las Pi se ve al momento, por ejemplo cuando solo una de ellas tiene una regla.

Un operador o un admin ve botones bajo la respuesta. **Permitir en cada Pi** y **Bloquear en cada Pi** añaden el nombre con las órdenes propias de Pi-hole, `pihole allow` y `pihole deny`, en cada Pi. Cuando una Pi ya tiene esa regla, un botón la quita de nuevo en cada Pi. Pi-hole recarga sus listas sin detener el DNS, así que funciona también en una Pi sola en su sede, y cada cambio figura en el registro de auditoría. En **Dispositivos ruidosos**, **consultar** junto a un nombre bloqueado rellena el nombre por usted.

## Tráfico sospechoso {#threats}

Debajo de los dispositivos ruidosos, **Tráfico sospechoso en este periodo** lista los dispositivos cuyas preguntas DNS se parecen a dos comportamientos de software malicioso.

- **Nombres generados por máquina.** El malware que busca su servidor de control prueba cada día muchos nombres de aspecto aleatorio, la mayoría de los cuales no existen. Un dispositivo aparece cuando en un día pidió al menos diez nombres así y la mayoría resultaron inexistentes.
- **Posible túnel DNS.** Los datos pueden salir de una red escondidos en preguntas DNS, como una serie de nombres largos, aleatorios y siempre distintos bajo un mismo dominio, a menudo pidiendo registros TXT. Un dispositivo aparece cuando envió muchos nombres así bajo un mismo dominio.

Los antivirus, filtros de correo, redes de distribución de contenidos y búsquedas inversas hacen cosas parecidas a propósito y se excluyen. Un hallazgo merece una mirada, no es un veredicto: abra el dispositivo para ver todo lo que pidió y busque el nombre. Cuando sepa que un dominio es inofensivo, un admin pulsa **Ignorar** y desde entonces cada Pi lo deja fuera. **vigilar de nuevo** lo deshace.

Se puede enviar una alerta cuando un dispositivo muestra tráfico sospechoso, una vez al mes por dispositivo y comportamiento. En Home Assistant el número de hallazgos del último día es un sensor.

## Idioma y colores {#language}

El panel y esta ayuda están en inglés, alemán, francés, italiano, español y griego, y cada idioma tiene su propia página de ayuda. Elija el idioma al final del menú, y cada navegador recuerda su elección. La primera vez, la página sigue el idioma de su navegador. Fechas, números y duraciones siguen el idioma. Los nombres, dominios y direcciones que vienen de las Pi quedan tal cual. Claro, Oscuro o Sistema fija los colores.

@ Administración

## Ajustes {#settings}

Abra **Ajustes** en el menú. Guardar requiere un admin. Cada Pi guarda su propia copia de los ajustes, así que guarde en cada Pi.

| Ajuste | Para qué sirve |
|---|---|
| Nombre | Cómo se llama la Pi en su tarjeta y en los gráficos. |
| Función | Una etiqueta corta como Master o Backup, usada en leyendas, botones y la tabla de eventos. |
| Dirección | La dirección IPv4 o IPv6 fija de la Pi. Las direcciones IPv6 se escriben como de costumbre, por ejemplo `fd00::10`. |
| Nombre DNS | Solo para un certificado de Let's Encrypt: un nombre completo como pihole.example.org, vea [HTTPS](#https). |
| Usuario SSH | El usuario para el botón Terminal, por ejemplo `pi`. |
| Sede | El lugar al que pertenece la Pi. Las Pi de una misma sede se cubren entre sí. |
| Dirección compartida | Una por sede: la dirección de keepalived que su router reparte como servidor DNS y que pasa a otra Pi de la sede cuando una falla. Déjela vacía si no usa ninguna. |
| Temperaturas de aviso y de alarma | Desde la temperatura de aviso los valores se ven en rojo. La alarma es una línea en el gráfico y el umbral de las alertas. Una Pi se limita a 80 °C. |
| Puerto y HTTPS | Dónde escucha el panel y si cifra. Cambiarlos reinicia el panel, y la página pasa a la nueva dirección. |
| Todos deben iniciar sesión | Oculta el panel a quien no haya iniciado sesión. |

**Añadir una Pi** añade una Pi, hasta ocho, y **Quitar esta Pi** quita una. Un nombre de sede nuevo recibe al momento su propio campo de dirección compartida.

## Usuarios, funciones e inicio de sesión en dos pasos {#users}

Quien cambia algo inicia sesión con su propio nombre, para que el registro de auditoría muestre quién hizo qué. **Iniciar sesión** inicia sesión en cada Pi durante 12 horas. La sesión se guarda en este navegador y se envía con cada petición, nunca como cookie, así que ningún otro sitio puede actuar en su nombre.

| Función | Puede |
|---|---|
| lector | Ver el panel |
| operador | Todo lo que puede un lector § Ejecutar tareas, reiniciar una Pi, sincronizar, hacer y descargar copias |
| admin | Todo lo que puede un operador § Cambiar ajustes y certificados § Gestionar usuarios, alertas, copias, mantenimiento e integraciones § Leer y exportar el registro de auditoría |

Un admin gestiona los usuarios en **Usuarios**. Cada cambio se guarda en cada Pi. Siempre hay al menos un admin, y nadie puede quitarse a sí mismo. Las contraseñas tienen al menos 8 caracteres y solo se guardan como hashes PBKDF2 con sal. Cinco contraseñas erróneas bloquean a ese usuario 15 minutos, y diez desde una dirección bloquean esa dirección. Un admin puede levantar un bloqueo en **Usuarios**.

### Inicio de sesión en dos pasos

En **Mi cuenta** cualquiera puede añadir a su contraseña un código de una aplicación de autenticación: Microsoft Authenticator, Google Authenticator, 1Password y cualquier aplicación que muestre códigos de seis cifras. Pulse **Configurar el inicio de sesión en dos pasos**, luego en Microsoft Authenticator elija **Agregar cuenta**, **Otra cuenta** y escanee el código, o elija **Escribir el código manualmente** e introduzca la clave. Escriba el código que muestra la aplicación para activarlo.

La página muestra entonces ocho códigos de recuperación, una sola vez. Guárdelos en un lugar seguro: cada uno le permite iniciar sesión una vez en lugar de un código si pierde el teléfono. Un código de la aplicación se acepta una vez y durante cerca de un minuto, así que los relojes de las Pi deben estar bien. Un admin puede desactivar el inicio en dos pasos de alguien en **Usuarios**.

### Contraseña olvidada o acceso bloqueado

En la Pi, ponga una contraseña de admin nueva y levante todos los bloqueos, y haga lo mismo en las otras Pi:

```
sudo DPW_PASSWORD='a-new-password' python3 /usr/local/lib/dnspairwatch/dpw_sec.py set-user admin admin
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py mfa-off admin
```

### Los mismos usuarios en cada Pi

Cada cambio en un usuario se envía a cada Pi en la que haya iniciado sesión. El panel **Usuarios** también compara una huella de los usuarios, contraseñas, roles y ajustes de dos pasos de cada Pi. Si difieren, por ejemplo tras instalar una Pi nueva o sustituida con su propia contraseña de admin, el panel lo dice y ofrece **copiar los usuarios** de la primera Pi **a cada una de las demás**. Inicie sesión primero en la Pi nueva con la contraseña de su instalación y después pulse el botón. La copia incluye las huellas de las contraseñas y los secretos de dos pasos, así que todos entran en todas partes como antes. Los usuarios que solo existían en la otra Pi se eliminan allí y se cierra su sesión. La copia se rechaza si dejara una Pi sin admin o le quitara su propio rol de admin.

## Alertas {#alerts}

Un admin configura las alertas en **Alertas** y las guarda en cada Pi. Cada Pi comprueba una vez por minuto si el DNS responde en ella misma y en cada otra Pi, si supera la línea de alarma, si la dirección compartida pasó a ella, si nebula-sync falló, si su almacenamiento indica desgaste o errores, si una ventana de mantenimiento falló y si un certificado caduca en menos de tres semanas. Como cada Pi vigila a las demás, la alerta llega aunque una Pi esté del todo caída, y solo una Pi la envía: la primera de la lista que aún responde.

Un problema recibe un mensaje, un recordatorio cada pocas horas mientras dura, y un mensaje de vuelta a la normalidad cuando termina. Una pausa y un límite por hora evitan que una mala hora inunde su teléfono. **Enviar una prueba** comprueba los canales guardados.

Dos opciones más: una alerta cuando las listas de bloqueo de Pi-hole no se actualizaron en más de una semana, lo que suele significar que su actualización semanal falla, y un resumen cada lunes por la mañana en el que cada Pi dice cómo fue su semana: DNS respondido, consultas y parte bloqueada, el momento más caluroso, actualizaciones pendientes, su última copia, su registro de auditoría y si las otras Pi responden.

| Canal | Cómo configurarlo |
|---|---|
| ntfy | Instale la aplicación ntfy y suscríbase a un tema difícil de adivinar § Escriba aquí el mismo tema, el servidor sigue siendo https://ntfy.sh si no tiene uno propio |
| Telegram | Escriba a @BotFather, envíe /newbot y copie el token § Envíe un mensaje a su bot, abra https://api.telegram.org/bot<token>/getUpdates y copie el ID del chat |
| Correo electrónico | Cualquier buzón que permita SMTP, por ejemplo smtp.office365.com, puerto 587 con STARTTLS § Muchos proveedores piden una contraseña de aplicación |
| WhatsApp | Usa CallMeBot, una pasarela gratuita para uso personal § Añada +34 644 66 32 62 a sus contactos y envíele: I allow callmebot to send me messages § Escriba la clave API de su respuesta y su número con el prefijo del país |

Tokens, contraseñas y claves se quedan en las Pi y se ven como asteriscos en la página. Cada alerta enviada, y cada fallo al enviarla, figura en el registro de auditoría.

### Más canales

| Canal | Cómo configurarlo |
|---|---|
| Viber | La API de bots de Viber necesita un bot propio, que Viber aprueba bajo solicitud § Viber cobra una cuota mensual por los bots creados desde febrero de 2024 § Introduzca el token del bot y su id de usuario de Viber, que el bot recibe cuando le escribe por primera vez |
| Slack | En Slack, cree una app con Incoming Webhooks para el canal § Pegue la dirección del webhook, que empieza por https://hooks.slack.com |
| Microsoft Teams | En el canal, abra Workflows y añada la plantilla Post to a channel when a webhook request is received § Pegue la dirección que le da § La alerta llega como tarjeta |
| Discord | Ajustes del canal, Integraciones, Webhooks, Nuevo webhook § Pegue su dirección |
| Gotify | Cree una aplicación en su servidor Gotify § Introduzca la dirección del servidor y el token de la aplicación |
| Pushover | Introduzca su clave de usuario y el token de una aplicación creada en pushover.net |
| PagerDuty | Añada a un servicio una integración Events API v2 § Introduzca su clave de integración § Un problema abre un incidente y su mensaje de vuelta a la normalidad resuelve el mismo incidente |
| Webhook | Cualquier cosa que acepte un POST JSON, como n8n, Node-RED o un script propio § El mensaje lleva el título, el texto, la urgencia, el tipo de problema y la hora § Se puede añadir un token Bearer |
| Home Assistant | Envía también cada alerta por MQTT, vea [Home Assistant y otros sistemas](#integrations) |

## Home Assistant y otros sistemas {#integrations}

Un admin los configura en **Integraciones** y los guarda en cada Pi.

### Home Assistant por MQTT

Indique el broker, normalmente el complemento Mosquitto de Home Assistant, con su usuario y contraseña, y pulse **Probar el broker**. Cada Pi aparece entonces sola en Home Assistant como dispositivo, por el descubrimiento MQTT, con estos sensores: DNS responde, tiene la dirección compartida, problema (con los problemas actuales como atributos), temperatura del procesador, tiempo de respuesta DNS, consultas y bloqueadas hoy, parte bloqueada, actualizaciones del sistema pendientes, activa desde, nombres sospechosos hoy y la última alerta. Cada Pi informa cada dos minutos, y sus sensores pasan a no disponibles diez minutos después de su último informe: así aparece allí una Pi caída.

Marque **Enviar las alertas también por MQTT** en **Alertas**, y cada alerta llega también al tema `dnspairwatch/<Pi>/alert` como JSON, lista para una automatización, por ejemplo hacer parpadear una luz o hablar por un altavoz.

### Latido

Una Pi sin corriente o sin línea no puede enviar una alerta. El **latido** cubre eso: cada dos minutos, mientras el DNS responda, cada Pi llama a una dirección que usted le da, por ejemplo una comprobación en healthchecks.io o un monitor push en Uptime Kuma. Cuando las llamadas se detienen, ese servicio le avisa. Dé a cada Pi su propia comprobación para saber cuál se detuvo.

### Monitores de disponibilidad, Prometheus y Grafana

`/api/health` responde 200 en cada Pi mientras responda al DNS y su última lectura sea reciente, y 503 si no, sin iniciar sesión. `/metrics` da las lecturas en formato Prometheus. El repositorio tiene un panel listo para Grafana, `contrib/grafana-dashboard.json`, y reglas de alerta para Prometheus, `contrib/prometheus-rules.yml`. El syslog hacia un SIEM se describe en [El registro de auditoría](#audit).

## Copias en más de un lugar {#backups}

Cada Pi guarda sus últimas 14 copias de la configuración en su propio disco. Esa copia muere con el disco, por eso un admin puede añadir hasta seis destinos en **Copias de seguridad**. Cada copia, la nocturna y **Copiar ahora**, se copia a cada destino activado, y cada copia se comprueba al llegar. **Probar** envía un archivo pequeño, lo comprueba y lo borra. Cada destino conserva las copias más recientes de cada Pi, 30 si no elige otra cosa, así que todas las Pi pueden compartir una carpeta.

| Destino | Cómo configurarlo |
|---|---|
| Carpeta compartida de NAS (SMB) | Cree en el NAS una carpeta compartida y un usuario que pueda escribir en ella § Escriba la dirección del NAS, la carpeta compartida, la carpeta, el usuario y la contraseña |
| Otro equipo (rsync por ssh) | Guarde el destino una vez y vuelva a abrir Copias de seguridad: muestra la clave de cada Pi § Añada esa línea a `~/.ssh/authorized_keys` del usuario en ese equipo y pulse Probar |
| Nube (rclone) | En la Pi: `sudo apt install rclone`, luego `sudo rclone config` y cree un remoto § Para SharePoint u OneDrive elija onedrive, responda No a la configuración automática, ejecute `rclone authorize "onedrive"` en su ordenador y pegue el resultado § Google Drive, Dropbox, S3, Backblaze y muchos más funcionan igual |
| Una carpeta en esta Pi | Una memoria USB o un segundo disco bajo /mnt o /media § Protege de un archivo dañado, no de perder la Pi |

Marque **Cifrar antes de salir de la Pi** para cualquier destino que no controle del todo. La copia se cifra entonces con AES 256 y su frase de contraseña, y solo esa frase la abre:

```
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in backup.zip.enc -out backup.zip
```

Guarde la frase de contraseña en un lugar distinto de las Pi.

## Ventana de mantenimiento {#maint}

En **Mantenimiento** un admin elige un día, una hora y qué actualizaciones se ejecutan entonces: actualizaciones del sistema, Pi-hole, contenedores Docker, firmware de arranque y el propio DNS Pair Watch. Cada ejecución empieza con una copia de la configuración y termina con un reinicio cuando las actualizaciones lo necesitan.

En cada sede las Pi van una tras otra. Primero las Pi que no sirven la red, la que tiene la dirección compartida al final. Cada Pi siguiente empieza tras la espera configurada, 45 minutos de forma predeterminada, y solo cuando cada Pi anterior terminó en buen estado y responde al DNS. Si no, omite esta ventana y una alerta explica el motivo. Un paso fallido detiene la ejecución de esa Pi. Las sedes no se esperan entre sí. Cada tarjeta muestra cómo fue su última ventana, y cada paso figura en el registro de auditoría.

## Historial de ajustes {#history}

Cada cambio guardado en Ajustes, Alertas, Copias de seguridad, Mantenimiento e Integraciones conserva una versión, las últimas 60 en cada Pi. En **Historial de ajustes** ve quién cambió qué y cuándo, compara cualquier versión con ahora y la restaura. Restaurar guarda antes los ajustes actuales como versión, así que siempre puede volver atrás. **Exportar los ajustes** los descarga como archivo, e **Importar un archivo** aplica ese archivo a cada Pi, que es también la forma más rápida de configurar Pi nuevas igual. Contraseñas, tokens y claves nunca salen de las Pi: un archivo exportado lleva asteriscos en su lugar, y restaurar o importar conserva los que están puestos ahora. Los usuarios no forman parte.

## Vista central {#central}

La **Vista central** muestra varias instalaciones una al lado de otra, por ejemplo las casas de su familia o las oficinas que atiende, cada una con sus Pi, si responden al DNS, sus problemas, las consultas al día y la versión.

1. En cada instalación que quiera vigilar, inicie sesión como admin, abra **Integraciones** y pulse **Crear un token para una vista central**. Copie la dirección y el token que aparecen. El token solo lee un resumen y no puede hacer nada más.
2. En su propia instalación, abra **Vista central**, pulse **Añadir una instalación**, dé un nombre, la dirección y el token, y pulse **Guardar en esta Pi**.
3. Pulse **Preguntarles ahora** para verlas enseguida. Desde entonces esta Pi pregunta a cada una cada dos minutos.

Pregunta esta Pi, no su navegador, así que la página funciona desde cualquier lugar donde llegue a su propio panel. La primera vez que llega a una instalación por HTTPS recuerda su certificado, y se niega a enviar el token a una máquina que después muestre otro. Si cambia los certificados allí a propósito, pulse **Olvidar su certificado**. Llegue a las instalaciones de otros lugares por una VPN como WireGuard o Tailscale, nunca abriendo un puerto a internet. Se puede enviar una alerta cuando una instalación no responde o una de sus Pi deja de responder al DNS.

@ Resiliencia y pruebas

## Conmutación con keepalived {#failover}

Con una dirección compartida, su router reparte una sola dirección DNS, y keepalived la mueve a otra Pi cuando la que la tiene falla. DNS Pair Watch puede configurarlo por usted. Ejecute el instalador con `DPW_FAILOVER=1` en cada Pi de la sede:

```
sudo DPW_FAILOVER=1 DPW_PASSWORD='...' bash install.sh
```

Instala keepalived y escribe `/etc/keepalived/keepalived.conf` a partir de los ajustes. La primera Pi de la sede en los ajustes es la principal. Las demás son de respaldo, en el orden de la lista. Las Pi hablan directamente entre sí, sin multicast. Cada pocos segundos keepalived ejecuta una comprobación que solo considera sana una Pi mientras `pihole-FTL` funciona y responde a una pregunta DNS. Así una Pi cuyo DNS se detuvo cede la dirección aunque la Pi en sí siga funcionando. La Pi principal recupera la dirección 60 segundos después de volver a estar sana, para que no oscile.

> La seguridad va primero, porque un error deja sin DNS a toda la casa. La configuración se niega a ejecutarse cuando la dirección compartida ya responde en la red y no es una de sus Pi. Nunca sobrescribe una configuración de keepalived que no escribió, salvo que ponga `DPW_FAILOVER_REPLACE=1`, y entonces guarda una copia al lado. Pruébela en sus Pi y después haga un simulacro de conmutación.

La fila **keepalived** de cada tarjeta muestra si la Pi tiene la dirección compartida, está en espera o en fallo, y si keepalived lo configuró DNS Pair Watch o usted. `install.sh --uninstall` quita una configuración que escribió, devuelve la que tenía antes y deja intacta una configuración que no creó. Para ver qué haría la configuración sin cambiar nada:

```
sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check
```

La conmutación de DHCP no forma parte de esto. nebula-sync copia los ajustes de Pi-hole entre las Pi.

## Demostrar la resiliencia {#proof}

### Simulacro de conmutación

En la Pi que tiene la dirección compartida, **Simulacro de conmutación** pausa allí keepalived y mide cuánto tarda otra Pi en responder al DNS en la dirección compartida. Espera cinco segundos para confirmar que el DNS se mantiene, reanuda keepalived y mide la vuelta. keepalived siempre se reanuda, pase lo que pase. La tarjeta muestra el último simulacro. Hágalo una vez al mes: convierte «debería conmutar» en un resultado medido.

### Informe de disponibilidad

En **Informe** un admin elige un mes y ve, o descarga en PDF, la disponibilidad DNS, cada corte con su duración, el tiempo medio de recuperación, cada movimiento de una dirección compartida, cada simulacro de conmutación y cada tarea de mantenimiento y cambio de todos los registros de auditoría. Una sede cuenta como disponible en un tramo de 2 minutos cuando al menos una de sus Pi respondió a su comprobación DNS. Con varias sedes, el servicio solo cuenta como disponible cuando cada sede que informó estaba disponible, y el informe muestra también cada sede. Una huella SHA-256 de las cifras se escribe en el registro de auditoría al crear el PDF, para poder comprobar una copia más tarde. Para un informe completo cada Pi debe responder y usted debe tener sesión en cada una.

### Supervisión y SIEM

Cada Pi sirve métricas de Prometheus en `/metrics`: DNS activo, tiempo de resolución, temperatura, dirección compartida, consultas de las últimas 24 horas, copias, nebula-sync y si el registro de auditoría está intacto. En **Integraciones** un admin crea un token de métricas que Prometheus envía como token Bearer. Allí cada entrada de auditoría puede ir también por syslog (RFC 5424, UDP o TCP) a Wazuh, Splunk, Graylog u otro SIEM, lo que además guarda una copia del registro de auditoría fuera de las Pi.

Para un monitor de disponibilidad como Uptime Kuma, `/api/health` responde 200 mientras la Pi responde al DNS y su última lectura tiene menos de diez minutos, y 503 si no. No pide iniciar sesión y no dice nada más.

## El registro de auditoría {#audit}

Cada Pi registra cada inicio de sesión, intento fallido y bloqueo, cada tarea con quién la pidió y cómo terminó, cada cambio de ajustes, usuarios y certificados, cada descarga de copia y cada actualización. Cada entrada lleva el hash de la anterior, así que cambiar, quitar o insertar una entrada rompe la cadena desde ese punto. **Registro de auditoría** muestra las entradas más recientes con el resultado de esa comprobación, y exporta el registro completo en CSV o líneas JSON. Guarde exportaciones regulares en otro lugar: alguien con todos los derechos en una Pi podría reescribir su cadena, pero no las copias que usted ya tiene.

Cuando el registro de una Pi supera 10 MB, se comprime en un archivo sellado a su lado y la cadena sigue en un fichero nuevo. La huella de cada archivo y el último eslabón de la cadena se guardan en `anchor.json`, así la comprobación nota un archivo cambiado o borrado. Las exportaciones y el informe PDF siguen leyendo los archivos, y `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` recorre además cada archivo línea por línea.

@ Seguridad

## HTTPS y la autoridad de certificación privada {#https}

Sin HTTPS, el panel y su contraseña viajan sin cifrar por su red. En una red privada de confianza es aceptable, y HTTPS es mejor en cuanto otras personas o dispositivos invitados la comparten.

Marque **Usar HTTPS** en Ajustes y guarde en cada Pi. Cada Pi crea entonces su propia pequeña autoridad de certificación y firma un certificado para sus propias direcciones y la dirección compartida de su sede. La autoridad solo puede avalar direcciones de sus redes domésticas y los nombres propios de esa Pi, así que ni quien la robara podría falsificar otro sitio. La Pi renueva su certificado un mes antes de que caduque, y los dispositivos que confían en la autoridad aceptan el nuevo sin aviso.

### Confiar una vez en cada Pi

Abra cada Pi una vez por HTTPS y acepte el aviso. Luego, en Ajustes, use **Descargar la autoridad de certificación** para cada Pi y confíe en ese archivo en cada dispositivo. Compruebe que la huella SHA-256 mostrada coincide con la que muestra su dispositivo.

| Dispositivo | Pasos |
|---|---|
| Mac | Haga doble clic en el archivo, Acceso a Llaveros lo añade § Haga doble clic en DNS Pair Watch CA, abra Confiar, ponga Al utilizar este certificado en Confiar siempre § Cierre el navegador y vuelva a abrir el panel |
| iPhone o iPad | Abra el enlace en Safari y permita la descarga § Ajustes, General, VPN y gestión de dispositivos, instale el perfil § Ajustes, General, Información, Ajustes de confianza de certificados, active la confianza total |
| Windows | Haga doble clic en el archivo, Instalar certificado, Usuario actual § Colóquelo en Entidades de certificación raíz de confianza § Reinicie el navegador |

Después de cambiar la dirección de una Pi, pulse **Crear certificados nuevos**. Una dirección en la misma red doméstica conserva la misma autoridad. Un certificado solo nombra direcciones que su autoridad puede avalar. Para cubrir direcciones IPv6 con una autoridad creada antes de la versión 30, quite `/var/lib/dnspairwatch/tls/ca.pem` y `ca.key` en esa Pi, pulse **Crear certificados nuevos** y confíe una vez más en la nueva autoridad.

Para usar su propio certificado, instálelo con `DPW_CERT` y `DPW_KEY`. Una Pi que no puede cargar su certificado vuelve al HTTP simple, así que siempre puede llegar a ella.

### Let's Encrypt para un nombre propio

Cuando llega al panel con un nombre propio, como pihole.example.org, cualquier navegador confía en un certificado de Let's Encrypt sin instalar nada. DNS Pair Watch lo obtiene con un registro DNS, así que no hay que abrir ningún puerto a internet. La zona del nombre debe estar en Cloudflare.

1. En Cloudflare, cree un token de API con permiso para editar el DNS de esa zona.
2. En **Ajustes**, dé a cada Pi su **nombre DNS**, active HTTPS y guarde en cada Pi.
3. En **Let's Encrypt**, introduzca el token y, si quiere, un correo para los avisos de caducidad, marque el Subscriber Agreement después de leerlo y pulse **Obtener certificados de Let's Encrypt**. Pruebe antes el servicio de pruebas si quiere comprobar la configuración sin gastar los límites de Let's Encrypt.

Cada Pi instala certbot si hace falta, demuestra su nombre y reinicia su panel. Desde entonces ábralo con su nombre. certbot renueva el certificado por sí solo, y llega una alerta si falla una renovación. Las Pi también se comunican entre sí por esos nombres y comprueban los certificados como en cualquier web.

## Versiones firmadas {#signed}

Cada versión lleva una firma, `install.sh.sig`, hecha con la clave de publicación de DNS Pair Watch. Cada Pi guarda la mitad pública de esa clave, y **Actualizar panel** y la ventana de mantenimiento solo instalan una descarga cuando su firma coincide. Para comprobar a mano un instalador descargado:

```
echo 'dpw-release namespaces="dpw-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICSRm37IbHMNzboOloPXCrnoA+6EruNUqrazcMBeDTli' > allowed_signers
ssh-keygen -Y verify -f allowed_signers -I dpw-release -n dpw-release -s install.sh.sig < install.sh
```

Debe responder Good "dpw-release" signature. La huella de la clave es `SHA256:qLHP0tzHUo9A3j5nvlLgevMJFpdRrHdGDVdZV3z0D3s`.

## Verlo fuera de casa {#remote}

No abra nunca el puerto del panel a Internet en su router. Use en su lugar un enlace de red privado. Tailscale funciona bien: instálelo en una Pi, anuncie su red doméstica como ruta de subred, apruébela e instale Tailscale en su portátil o teléfono. Una VPN WireGuard en su router hace lo mismo. Las Pi de sedes distintas también necesitan un enlace así entre ellas, para verse y vigilarse.

Para abrir el panel como aplicación: en Safari en Mac **Archivo**, **Añadir al Dock**, en Chrome **Enviar, guardar y compartir**, **Crear acceso directo**, **Abrir como ventana**, en Edge **Aplicaciones**, **Instalar este sitio como una aplicación**, y en iPhone **Compartir**, **Añadir a pantalla de inicio**.

## Sus datos {#data}

- Todo se queda en sus Pi, en `/var/lib/dnspairwatch`. No se envía nada al autor ni a ningún otro servicio, salvo lo que usted active: alertas, copias de seguridad en otro lugar, syslog, MQTT, el latido y la vista central.
- Las mediciones se guardan unos 13 meses, menos de 20 MB por Pi.
- Los recuentos de consultas se leen de la base de datos de Pi-hole sin cambiarla. El servicio web puede leer ese único archivo, las listas de bloqueo de Pi-hole para las búsquedas, y nada más de Pi-hole.
- El único tráfico que las Pi crean fuera de su red es una consulta de prueba cada 2 minutos y las pruebas de tres servicios DNS públicos cada 5 minutos. Solo contactan con GitHub cuando actualiza el panel.
- Su navegador pregunta a GitHub, una vez por carga de página, si existe una versión más nueva, sin ninguna información sobre usted o sus Pi.

@ Referencia

## El autodiagnóstico {#doctor}

En cualquier Pi, ejecute:

```
sudo dnspairwatch-doctor
```

Revisa todo aquello de lo que depende DNS Pair Watch y dice para cada comprobación ok, WARN o FAIL, con qué hacer. Comprueba los ajustes y si esta Pi figura en ellos, Pi-hole y el DNS local, los servicios del panel, que el panel responde por IPv4 e IPv6, las mediciones y los detalles, el acceso a la base de datos de consultas, el reloj, el certificado, la clave de publicación, los admins y el registro de auditoría, el espacio en disco, el DNS y la versión de cada otra Pi, keepalived, nebula-sync y las copias. No cambia nada. `--json` da lo mismo para un script, y el código de salida es 1 cuando algo está roto. Ejecútelo tras instalar, tras una actualización y siempre que algo parezca ir mal.

## Solución de problemas {#trouble}

### Una tarjeta dice que una Pi no responde

Compruebe que la Pi está encendida y que su dirección en Ajustes es correcta. Por HTTPS, abra el enlace de la tarjeta y acepte el certificado. En la Pi, `sudo dnspairwatch-doctor` muestra qué falla.

### Una tarea dice que ninguna otra Pi de esta sede responde

Las tareas que interrumpen el DNS necesitan otra Pi de la misma sede que responda al DNS. Compruebe que la otra Pi funciona y que ambas tienen la misma sede en Ajustes.

### Las Pi muestran ajustes o versiones distintos

Ejecute el mismo instalador en cada Pi y luego guarde los ajustes en cada Pi desde una sola página.

### Las mediciones son antiguas o faltan

`sudo /usr/local/bin/dnspairwatch-collect` toma una medición a mano y muestra cualquier error.

### Se rechazan los códigos de dos pasos

Probablemente el reloj de la Pi está mal. `timedatectl` lo muestra, y `sudo timedatectl set-ntp true` activa la sincronización de la hora.

### Chrome no abre el panel

Escriba la dirección completa con `https://`. Con HTTPS, las Pi ya no responden por HTTP simple.

### Una dirección IPv6 no se abre

Escríbala entre corchetes en el navegador, por ejemplo `http://[fd00::10]:8099`. Una dirección de enlace local, que empieza por fe80, no se puede usar.

## Actualizar y quitar {#update}

Para actualizar, pulse **Actualizar panel** en cada tarjeta cuando salga una versión nueva, o ejecute el nuevo `install.sh` en cada Pi, una tras otra. Todo lo que configuró se mantiene. Para quitarlo, ejecute `sudo bash install.sh --uninstall`. Quita los servicios y los programas, y una configuración de keepalived que haya creado. Su historial y sus copias quedan en `/var/lib/dnspairwatch` hasta que borre esa carpeta.

Si DNS Pair Watch vino del repositorio apt, **Actualizar panel** lo actualiza con apt, igual que su habitual `sudo apt upgrade`.

## Sustituir una Pi {#replace}

Cuando una Pi se estropea o falla su tarjeta SD o su SSD, las demás Pi de su sitio siguen respondiendo al DNS y el panel la muestra caída. Para poner una sustituta en su lugar:

1. Instale Raspberry Pi OS en el nuevo equipo y dele la dirección de la Pi antigua, con una reserva en el router o una dirección fija. Si recibe una dirección nueva, cámbiela después en **Ajustes** en las demás Pi.
2. Instale Pi-hole. Si nebula-sync funciona en la Pi principal, trae las listas, las reglas y los ajustes en su siguiente pasada. Si no, restaure la última copia de Teleporter, que está en `/var/lib/dnspairwatch/backups` en las demás Pi y en cada lugar indicado en **Copias de seguridad**.
3. Ejecute el instalador con las mismas respuestas y la misma contraseña de admin que en las demás Pi. Después inicie sesión, abra **Usuarios** y pulse **Copiar los usuarios de** otra Pi **a cada una de las demás**, para que la Pi nueva reciba los usuarios, contraseñas e inicio de sesión en dos pasos de las otras.
4. Si HTTPS está activado, la nueva Pi ha creado una nueva autoridad de certificación. Confíe en ella en sus dispositivos, vea [HTTPS](#https), y ejecute en cada una de las demás Pi `sudo rm /var/lib/dnspairwatch/conf/peer_ca*.pem` para que aprendan la nueva en su siguiente lectura.
5. Si DNS Pair Watch configuró keepalived, ejecute el instalador con `DPW_FAILOVER=1` para que la nueva Pi ocupe su antiguo puesto en el orden.
6. Ejecute `sudo dnspairwatch-doctor` en cada Pi del sitio y después el **Simulacro de conmutación**.

El historial de la Pi antigua se pierde con su tarjeta, salvo que guardara una copia de `/var/lib/dnspairwatch`. Lo mismo ocurre con su registro de auditoría, salvo que se enviara a un SIEM por syslog, lo que es un buen motivo para activar syslog.

## Accesibilidad {#a11y}

El panel y esta ayuda apuntan al nivel AA de las WCAG 2.1 y 2.2, el nivel que se pide a los organismos públicos europeos. Cada cambio se comprueba automáticamente con axe-core, en claro y en oscuro y en cada idioma, y la comprobación falla ante cualquier hallazgo. El texto tiene contraste suficiente en ambos temas, cada campo tiene una etiqueta, un anillo visible muestra dónde está el teclado, un enlace arriba del todo lleva directamente al panel, las secciones plegables en el móvil funcionan con el teclado y con un lector de pantalla, el idioma de la página sigue su elección, y el movimiento se detiene cuando su sistema pide menos animaciones. Los gráficos llevan una breve descripción, y sus valores aparecen escritos en la leyenda.

Una comprobación automática no lo encuentra todo. Si algo le estorba, abra una incidencia en GitHub y diga qué usa, por ejemplo VoiceOver en un iPhone.

## Referencia de órdenes {#commands}

| Orden | Qué hace |
|---|---|
| `sudo dnspairwatch-doctor` | El autodiagnóstico |
| `sudo bash install.sh` | Instala o actualiza |
| `sudo bash install.sh --uninstall` | Quita DNS Pair Watch |
| `sudo /usr/local/bin/dnspairwatch-collect` | Toma una medición ahora |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check` | Muestra qué haría la configuración de la conmutación |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` | Comprueba todo el registro de auditoría, archivos incluidos |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock` | Levanta todos los bloqueos de inicio de sesión |
| `systemctl status dnspairwatch-web` | Muestra si el panel está en marcha |

## Glosario {#glossary}

| Palabra | Significado |
|---|---|
| Sede | Un lugar cuyas Pi sirven a los mismos dispositivos y se cubren entre sí. |
| Dirección compartida | La dirección que el router reparte como servidor DNS, en manos de una sola Pi de la sede cada vez. |
| keepalived | El programa que mueve la dirección compartida entre las Pi. |
| Conmutación | El paso de la dirección compartida a otra Pi cuando la que la tiene falla. |
| nebula-sync | Una herramienta aparte que copia los ajustes de Pi-hole de una Pi a las demás. |
| Gravity | La base de datos de dominios bloqueados de Pi-hole, reconstruida a partir de las listas de bloqueo. |
| Teleporter | La copia de la configuración propia de Pi-hole. |
| Registro de auditoría | El registro de todo lo hecho en una Pi, cada entrada ligada a la anterior. |

## Licencia y apoyo {#licence}

DNS Pair Watch es © 2026 John Zeppos y se publica con licencia MIT. Puede usarlo, copiarlo, cambiarlo y compartirlo, también con fines comerciales, siempre que el aviso de copyright y la licencia lo acompañen. Se ofrece sin ninguna garantía. Se escribió con ayuda de IA según el diseño y bajo la dirección de John Zeppos.

Pi-hole es una marca registrada de Pi-hole LLC. Este proyecto no está afiliado a Pi-hole LLC ni respaldado por ella. Si DNS Pair Watch le resulta útil, piense en apoyar también a Pi-hole.

Las preguntas, ideas e informes de errores son bienvenidos en la [página del proyecto en GitHub](https://github.com/JZep2025/DNS-Pair-Watch). Puede apoyar el trabajo futuro en [buymeacoffee.com/jzeppos](https://buymeacoffee.com/jzeppos).
