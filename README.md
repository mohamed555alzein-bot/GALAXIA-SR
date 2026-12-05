# GALAXIA

Videojuego arcade de naves implementado íntegramente en hardware (VHDL) sobre la FPGA de la **Basys 3** (Artix-7 XC7A35T). No usa procesador ni software: el vídeo VGA 640×480 a 60 Hz, la lógica del juego, el sonido, el marcador y los LEDs son circuitos que funcionan en paralelo con un único reloj de 100 MHz.

Proyecto de la asignatura Sistemas Reconfigurables · Universidad de Córdoba.
Autor: Mohamed Ibrahim Al Zein Al Zein.

## Versiones

| Carpeta | Control | Jugadores | Extras |
| --- | --- | --- | --- |
| `version_joystick/` | Joystick analógico leído por un ESP32 (Pmod JA) | 1 | Sonido por zumbador en JA8 |
| `version_teclado/` | Teclado USB de la placa (PS/2 vía PIC24) | 1 o 2 | Pausa con ESC, modo demo con SW1 |

Cada carpeta contiene el fuente VHDL (`juego_galaxia.vhd`) y sus restricciones (`juego_galaxia.xdc`). La versión joystick incluye además el programa del ESP32 en `esp32/joystick_esp32.ino`.

## Cómo generarlo

1. En Vivado, crea un proyecto RTL para la pieza `xc7a35tcpg236-1`.
2. Añade el `.vhd` como fuente y el `.xdc` como restricción de la versión que quieras.
3. Genera el bitstream y prográmalo en la placa (Hardware Manager).
4. Para que arranque solo al encender: genera también el `.bin` (`-bin_file`), graba la memoria de configuración `mx25l3273f-spi-x1_x2_x4` y pon el jumper JP1 en **QSPI**.

En la versión joystick, carga `joystick_esp32.ino` en el ESP32 con el IDE de Arduino y conecta las señales según el esquema del manual técnico (masa común entre ESP32 y FPGA, todo a 3,3 V).

## Controles

- **Joystick:** mover la nave y disparar con el botón.
- **Teclado:** J1 con flechas + L, J2 con W A S D + B, ESC pausa. SW1 arriba activa el modo demo.

## Documentación

En `docs/`:

- `GALAXIA_Manual_de_usuario.pdf`
- `GALAXIA_Manual_tecnico.pdf`
- `GALAXIA_Presentacion.pdf`

Norma de codificación del VHDL: solo `signal` e `if`, sin `variable` ni bucles `for`.
