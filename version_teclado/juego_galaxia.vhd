library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-------------------------------------------------------------------------------
-- GALAXIA - videojuego retro para Basys 3 + VGA 640x480 @ 60 Hz
--
-- Autor: Mohamed Ibrahim Al Zein Al Zein
-- Proyecto de Sistemas Reconfigurables
--
-- Mando: teclado USB (el PIC24 de la Basys 3 lo entrega como PS/2).
--   J1: flechas + L        J2: W A S D + B        ESC: pausa
--   En UNIJUGADOR la nave responde a las dos combinaciones.
--   El joystick del ESP32 (Pmod JA) sigue funcionando como J1.
--   Buzzer pasivo en JA8. No se usa ningun boton de la placa.
--
-- Pantallas:
--   PORTADA : animacion (titulo que cae, nave que despega, meteoritos),
--             musica y menu: UNIJUGADOR / MULTIJUGADOR / NAVE
--             (arriba-abajo elige; L, B o Enter entra)
--   HANGAR  : personalizar la nave. Izquierda-derecha: modelo,
--             arriba-abajo: color, boton: volver
--   JUEGO   : esquivar y destruir meteoritos, recoger estrellas y comodines.
--             MULTIJUGADOR: dos naves aliadas. Cada una tiene su municion,
--             sus 4 balas y su escudo; vidas, puntos y comodines son del
--             equipo. La nave de J2 lleva el color siguiente al de J1.
--             ESC pausa y reanuda la partida.
--   FIN     : GAME OVER, aviso de nuevo record, boton: volver a la portada
--
-- Modelos de nave:
--   CAZA  : velocidad 4, municion 8  (equilibrada)
--   RAYO  : velocidad 6, municion 5  (muy rapida)
--   TITAN : velocidad 3, municion 12 y empieza con escudo (lenta y blindada)
--
-- Disparo (boton del joystick):
--   Cada disparo gasta una bala; se recarga una cada 0,5 s. Si se gastan
--   todas, el arma queda AGOTADA: no dispara hasta recargarse entera,
--   la barra parpadea en rojo, sale "SIN MUNICION" y suena un clic.
--   Hasta 4 balas en pantalla a la vez.
--
-- Comodines (capsulas que caen cada 7-11 s):
--   E ESCUDO   : aguanta un choque
--   I INFINITO : 5 s disparando sin gastar municion (manteniendo el boton)
--   T TURBO    : 5 s con +3 de velocidad
--
-- Puntos: meteorito destruido +10, estrella +10, cada segundo vivo +1.
-- 10 estrellas = nivel siguiente (meteoritos mas rapidos y mas numerosos).
--
-- Placa:
--   Display 7 seg : puntos (en portada y hangar, el record)
--   led(15..13)   : vidas     led(12..10): nivel     led(9..0): progreso
--   En portada y hangar los LEDs hacen el coche fantastico.
--   sw(0)         : silencio (opcional)
--   sw(1)         : MODO DEMOSTRACION. Subido, un piloto automatico juega
--                   solo en bucle: pasa por el hangar y cambia de nave,
--                   alterna partidas de 1 y 2 jugadores, recoge estrellas y
--                   comodines, dispara, usa la pausa, pierde vidas a
--                   proposito y llega al GAME OVER. Bajado, juego normal.
-------------------------------------------------------------------------------

entity juego_galaxia is
    port (
        clk      : in  std_logic;                      -- 100 MHz
        joyU     : in  std_logic;                      -- joystick via ESP32 (Pmod JA)
        joyD     : in  std_logic;
        joyL     : in  std_logic;
        joyR     : in  std_logic;
        joyB     : in  std_logic;                      -- boton del joystick
        ps2_clk  : in  std_logic;                      -- teclado (USB HID, pin C17)
        ps2_dat  : in  std_logic;                      -- teclado (USB HID, pin B17)
        sw0      : in  std_logic;                      -- '1' = silencio
        sw1      : in  std_logic;                      -- '1' = modo demostracion
        buzzer   : out std_logic;                      -- buzzer pasivo (JA8)
        led      : out std_logic_vector(15 downto 0);
        seg      : out std_logic_vector(6 downto 0);   -- g f e d c b a (activo bajo)
        dp       : out std_logic;
        an       : out std_logic_vector(3 downto 0);   -- activo bajo, an(3) = izquierda
        vgaRed   : out std_logic_vector(3 downto 0);
        vgaGreen : out std_logic_vector(3 downto 0);
        vgaBlue  : out std_logic_vector(3 downto 0);
        Hsync    : out std_logic;
        Vsync    : out std_logic
    );
end juego_galaxia;

architecture rtl of juego_galaxia is

    ---------------------------------------------------------------------------
    -- Temporizacion VGA 640x480 @ 60 Hz (Figura 14 del manual de la Basys 3)
    ---------------------------------------------------------------------------
    constant H_VISIBLE  : integer := 640;
    constant H_SYNC_INI : integer := 656;
    constant H_SYNC_FIN : integer := 752;
    constant H_TOTAL    : integer := 800;
    constant V_VISIBLE  : integer := 480;
    constant V_SYNC_INI : integer := 490;
    constant V_SYNC_FIN : integer := 492;
    constant V_TOTAL    : integer := 521;

    ---------------------------------------------------------------------------
    -- Constantes del juego
    ---------------------------------------------------------------------------
    -- Coordenada "y virtual" = y de pantalla + VOFF. Permite que los objetos
    -- empiecen por encima de la pantalla sin usar numeros negativos.
    constant VOFF      : integer := 256;
    constant Y_FONDO   : integer := V_VISIBLE + VOFF;      -- 736: ha salido por abajo
    constant TAM       : integer := 32;                    -- sprites 16x16 dibujados x2
    constant X_MAX     : integer := H_VISIBLE - TAM;       -- 608
    constant Y_MAX     : integer := V_VISIBLE - TAM;       -- 448
    constant TITULO_Y  : integer := 40 + VOFF;             -- y virtual final del titulo
    constant TIEMPO_COMODIN : integer := 300;              -- 5 s

    constant E_PORTADA : std_logic_vector(1 downto 0) := "00";
    constant E_HANGAR  : std_logic_vector(1 downto 0) := "01";
    constant E_JUEGO   : std_logic_vector(1 downto 0) := "10";
    constant E_FIN     : std_logic_vector(1 downto 0) := "11";

    ---------------------------------------------------------------------------
    -- Sprites (bit mas alto = columna izquierda)
    ---------------------------------------------------------------------------
    type sprite_t is array (0 to 15) of std_logic_vector(15 downto 0);
    type naves_t  is array (0 to 47) of std_logic_vector(15 downto 0);
    type explo_t  is array (0 to 63) of std_logic_vector(15 downto 0);
    type escudo_t is array (0 to 23) of std_logic_vector(23 downto 0);

    -- 3 naves de 16 filas cada una: direccion = forma * 16 + fila
    constant NAVES : naves_t := (
        "0000000110000000",   -- CAZA
        "0000000110000000",
        "0000001111000000",
        "0000001111000000",
        "0000011111100000",
        "0000011001100000",
        "0000111001110000",
        "0000111111110000",
        "0001111111111000",
        "0011111111111100",
        "0111111111111110",
        "1111111111111111",
        "1110011111100111",
        "1100001111000011",
        "1000000110000001",
        "0000000000000000",
        "0000000110000000",   -- RAYO
        "0000000110000000",
        "0000001111000000",
        "0000001111000000",
        "0000001111000000",
        "0000011111100000",
        "0000011001100000",
        "0000111001110000",
        "0001111111111000",
        "0011111111111100",
        "0111011111101110",
        "1110011111100111",
        "1100001111000011",
        "1000001111000001",
        "0000000110000000",
        "0000000000000000",
        "0000011111100000",   -- TITAN
        "0000111111110000",
        "0000110000110000",
        "0001110000111000",
        "0001111111111000",
        "1101111111111011",
        "1111111111111111",
        "1111111111111111",
        "1111111001111111",
        "1111110000111111",
        "1101111111111011",
        "1100111111110011",
        "1100011111100011",
        "0000011001100000",
        "0000011001100000",
        "0000000000000000"
    );

    constant METEORO : sprite_t := (
        "0000011111000000",
        "0001111111110000",
        "0011111111111000",
        "0111110011111100",
        "0111100001111100",
        "1111100011111110",
        "1111111111111110",
        "1111111111001111",
        "1111111110000111",
        "1111111110000111",
        "0111111111001110",
        "0111111111111110",
        "0011110011111100",
        "0001111111111000",
        "0000111111100000",
        "0000000000000000"
    );

    constant ESTRELLA : sprite_t := (
        "0000000110000000",
        "0000000110000000",
        "0000001111000000",
        "0000001111000000",
        "1111111111111111",
        "0111111111111110",
        "0011111111111100",
        "0001111111111000",
        "0000111111110000",
        "0001111111111000",
        "0001111001111000",
        "0011110000111100",
        "0011100000011100",
        "0111000000001110",
        "0110000000000110",
        "0000000000000000"
    );

    -- Capsula de comodin: aro exterior y disco interior
    constant CAPSULA_ARO : sprite_t := (
        "0000000110000000",
        "0000111111110000",
        "0001111001111000",
        "0011100000011100",
        "0111000000001110",
        "0110000000000110",
        "0110000000000110",
        "1100000000000011",
        "1100000000000011",
        "0110000000000110",
        "0110000000000110",
        "0111000000001110",
        "0011100000011100",
        "0001111001111000",
        "0000111111110000",
        "0000000110000000"
    );

    constant CAPSULA_DISCO : sprite_t := (
        "0000000000000000",
        "0000000000000000",
        "0000000110000000",
        "0000011111100000",
        "0000111111110000",
        "0001111111111000",
        "0001111111111000",
        "0011111111111100",
        "0011111111111100",
        "0001111111111000",
        "0001111111111000",
        "0000111111110000",
        "0000011111100000",
        "0000000110000000",
        "0000000000000000",
        "0000000000000000"
    );

    -- Explosion: 4 fotogramas de 16 filas, direccion = fotograma * 16 + fila
    constant EXPLOSION : explo_t := (
        "0000000000000000",   -- fotograma 0
        "0000000000000000",
        "0000000000000000",
        "0000000000000000",
        "0000000000000000",
        "0000001111000000",
        "0000011111100000",
        "0000011111100000",
        "0000011111100000",
        "0000011111100000",
        "0000001111000000",
        "0000000000000000",
        "0000000000000000",
        "0000000000000000",
        "0000000000000000",
        "0000000000000000",
        "0000000000000000",   -- fotograma 1
        "0000000000000000",
        "0000000000000000",
        "0000011101100000",
        "0000011110110000",
        "0001101111011000",
        "0001110111101000",
        "0001111111110000",
        "0000111111111000",
        "0001011110111000",
        "0001101111011000",
        "0000110111100000",
        "0000011011100000",
        "0000000000000000",
        "0000000000000000",
        "0000000000000000",
        "0000000000000000",   -- fotograma 2
        "0000000101000000",
        "0000101010100000",
        "0001010101011000",
        "0010101010111000",
        "0001010000110100",
        "0010100000001010",
        "0101000000010100",
        "0010100000001010",
        "0101000000010100",
        "0010110000101000",
        "0001110101010100",
        "0001101010101000",
        "0000010101010000",
        "0000001010000000",
        "0000000000000000",
        "0000000010000000",   -- fotograma 3
        "0000010001000000",
        "0010001000100000",
        "0001000000010000",
        "0000000000001000",
        "0100000000000100",
        "0010000000000010",
        "0000000000000001",
        "1000000000000000",
        "0100000000000100",
        "0010000000000010",
        "0001000000000000",
        "0000100000001000",
        "0000010001000100",
        "0000001000100000",
        "0000000100000000"
    );

    -- Escudo: aro de 24x24 (se dibuja x2 = 48x48 alrededor de la nave)
    constant ARO_ESCUDO : escudo_t := (
        "000000000011110000000000",
        "000000011111111110000000",
        "000001111000000111100000",
        "000011100000000001110000",
        "000110000000000000011000",
        "001100000000000000001100",
        "001100000000000000001100",
        "011000000000000000000110",
        "011000000000000000000110",
        "010000000000000000000010",
        "110000000000000000000011",
        "110000000000000000000011",
        "110000000000000000000011",
        "110000000000000000000011",
        "010000000000000000000010",
        "011000000000000000000110",
        "011000000000000000000110",
        "001100000000000000001100",
        "001100000000000000001100",
        "000110000000000000011000",
        "000011100000000001110000",
        "000001111000000111100000",
        "000000011111111110000000",
        "000000000011110000000000"
    );

    ---------------------------------------------------------------------------
    -- Fuente de 8x8, 32 caracteres. Direccion = codigo * 8 + fila.
    -- Codigos: 0 espacio, 1..26 A..Z, 27 <, 28 >, 29 :, 30 !, 31 -,
    --          32..41 cifras 0..9, 42 +, 43 /
    ---------------------------------------------------------------------------
    type fuente_t is array (0 to 511) of std_logic_vector(7 downto 0);
    constant FUENTE : fuente_t := (
        x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",   -- espacio
        x"3C", x"66", x"66", x"7E", x"66", x"66", x"66", x"00",   -- A
        x"7C", x"66", x"66", x"7C", x"66", x"66", x"7C", x"00",   -- B
        x"3C", x"66", x"60", x"60", x"60", x"66", x"3C", x"00",   -- C
        x"78", x"6C", x"66", x"66", x"66", x"6C", x"78", x"00",   -- D
        x"7E", x"60", x"60", x"7C", x"60", x"60", x"7E", x"00",   -- E
        x"7E", x"60", x"60", x"7C", x"60", x"60", x"60", x"00",   -- F
        x"3C", x"66", x"60", x"6E", x"66", x"66", x"3E", x"00",   -- G
        x"66", x"66", x"66", x"7E", x"66", x"66", x"66", x"00",   -- H
        x"3C", x"18", x"18", x"18", x"18", x"18", x"3C", x"00",   -- I
        x"1E", x"0C", x"0C", x"0C", x"0C", x"6C", x"38", x"00",   -- J
        x"66", x"6C", x"78", x"70", x"78", x"6C", x"66", x"00",   -- K
        x"60", x"60", x"60", x"60", x"60", x"60", x"7E", x"00",   -- L
        x"63", x"77", x"7F", x"6B", x"63", x"63", x"63", x"00",   -- M
        x"66", x"76", x"7E", x"7E", x"6E", x"66", x"66", x"00",   -- N
        x"3C", x"66", x"66", x"66", x"66", x"66", x"3C", x"00",   -- O
        x"7C", x"66", x"66", x"7C", x"60", x"60", x"60", x"00",   -- P
        x"3C", x"66", x"66", x"66", x"6A", x"6C", x"36", x"00",   -- Q
        x"7C", x"66", x"66", x"7C", x"78", x"6C", x"66", x"00",   -- R
        x"3C", x"66", x"60", x"3C", x"06", x"66", x"3C", x"00",   -- S
        x"7E", x"18", x"18", x"18", x"18", x"18", x"18", x"00",   -- T
        x"66", x"66", x"66", x"66", x"66", x"66", x"3C", x"00",   -- U
        x"66", x"66", x"66", x"66", x"66", x"3C", x"18", x"00",   -- V
        x"63", x"63", x"63", x"6B", x"7F", x"77", x"63", x"00",   -- W
        x"66", x"66", x"3C", x"18", x"3C", x"66", x"66", x"00",   -- X
        x"66", x"66", x"66", x"3C", x"18", x"18", x"18", x"00",   -- Y
        x"7E", x"06", x"0C", x"18", x"30", x"60", x"7E", x"00",   -- Z
        x"0C", x"18", x"30", x"60", x"30", x"18", x"0C", x"00",   -- <
        x"30", x"18", x"0C", x"06", x"0C", x"18", x"30", x"00",   -- >
        x"00", x"18", x"18", x"00", x"00", x"18", x"18", x"00",   -- :
        x"18", x"18", x"18", x"18", x"18", x"00", x"18", x"00",   -- !
        x"00", x"00", x"00", x"7E", x"00", x"00", x"00", x"00",   -- -
        x"3C", x"66", x"6E", x"76", x"66", x"66", x"3C", x"00",   -- 0
        x"18", x"38", x"18", x"18", x"18", x"18", x"7E", x"00",   -- 1
        x"3C", x"66", x"06", x"0C", x"30", x"60", x"7E", x"00",   -- 2
        x"3C", x"66", x"06", x"1C", x"06", x"66", x"3C", x"00",   -- 3
        x"0C", x"1C", x"3C", x"6C", x"7E", x"0C", x"0C", x"00",   -- 4
        x"7E", x"60", x"7C", x"06", x"06", x"66", x"3C", x"00",   -- 5
        x"3C", x"66", x"60", x"7C", x"66", x"66", x"3C", x"00",   -- 6
        x"7E", x"06", x"0C", x"18", x"30", x"30", x"30", x"00",   -- 7
        x"3C", x"66", x"66", x"3C", x"66", x"66", x"3C", x"00",   -- 8
        x"3C", x"66", x"66", x"3E", x"06", x"66", x"3C", x"00",   -- 9
        x"00", x"18", x"18", x"7E", x"18", x"18", x"00", x"00",   -- +
        x"02", x"06", x"0C", x"18", x"30", x"60", x"40", x"00",   -- /
        others => x"00"
    );

    ---------------------------------------------------------------------------
    -- Textos (cada numero es el codigo de un caracter de la fuente)
    ---------------------------------------------------------------------------
    type texto9_t is array (0 to 8) of integer range 0 to 63;
    type texto12_t is array (0 to 11) of integer range 0 to 63;
    type texto16_t is array (0 to 15) of integer range 0 to 63;
    type texto32_t is array (0 to 31) of integer range 0 to 63;
    type texto40_t is array (0 to 39) of integer range 0 to 63;
    constant T_GALAXIA : texto9_t := (0, 7, 1, 12, 1, 24, 9, 1, 0);  -- " GALAXIA "
    constant T_NAVES : texto9_t := (0, 0, 14, 1, 22, 5, 19, 0, 0);  -- "  NAVES  "
    constant T_GAMEOVER : texto9_t := (7, 1, 13, 5, 0, 15, 22, 5, 18);  -- "GAME OVER"
    constant T_UNI_SI : texto16_t := (0, 28, 0, 21, 14, 9, 10, 21, 7, 1, 4, 15, 18, 0, 0, 0);  -- " > UNIJUGADOR   "
    constant T_UNI_NO : texto16_t := (0, 0, 0, 21, 14, 9, 10, 21, 7, 1, 4, 15, 18, 0, 0, 0);  -- "   UNIJUGADOR   "
    constant T_MULTI_SI : texto16_t := (0, 28, 0, 13, 21, 12, 20, 9, 10, 21, 7, 1, 4, 15, 18, 0);  -- " > MULTIJUGADOR "
    constant T_MULTI_NO : texto16_t := (0, 0, 0, 13, 21, 12, 20, 9, 10, 21, 7, 1, 4, 15, 18, 0);  -- "   MULTIJUGADOR "
    constant T_NAVE_SI : texto16_t := (0, 28, 0, 14, 1, 22, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0);  -- " > NAVE         "
    constant T_NAVE_NO : texto16_t := (0, 0, 0, 14, 1, 22, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0);  -- "   NAVE         "
    constant T_N_CAZA : texto16_t := (27, 0, 0, 0, 0, 0, 3, 1, 26, 1, 0, 0, 0, 0, 0, 28);  -- "<     CAZA     >"
    constant T_N_RAYO : texto16_t := (27, 0, 0, 0, 0, 0, 18, 1, 25, 15, 0, 0, 0, 0, 0, 28);  -- "<     RAYO     >"
    constant T_N_TITAN : texto16_t := (27, 0, 0, 0, 0, 20, 9, 20, 1, 14, 0, 0, 0, 0, 0, 28);  -- "<    TITAN     >"
    constant T_D_CAZA : texto16_t := (0, 0, 5, 17, 21, 9, 12, 9, 2, 18, 1, 4, 1, 0, 0, 0);  -- "  EQUILIBRADA   "
    constant T_D_RAYO : texto16_t := (0, 0, 0, 13, 21, 25, 0, 18, 1, 16, 9, 4, 1, 0, 0, 0);  -- "   MUY RAPIDA   "
    constant T_D_TITAN : texto16_t := (12, 5, 14, 20, 1, 0, 25, 0, 2, 12, 9, 14, 4, 1, 4, 1);  -- "LENTA Y BLINDADA"
    constant T_PULSA : texto16_t := (0, 0, 16, 21, 12, 19, 1, 0, 12, 0, 15, 0, 2, 0, 0, 0);  -- "  PULSA L O B   "
    constant T_RECORD : texto16_t := (0, 14, 21, 5, 22, 15, 0, 18, 5, 3, 15, 18, 4, 30, 0, 0);  -- " NUEVO RECORD!  "
    constant T_VACIO16 : texto16_t := (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);  -- "                "
    constant T_AYUDA_MENU : texto32_t := (0, 10, 33, 29, 0, 6, 12, 5, 3, 8, 1, 19, 0, 42, 0, 12, 0, 0, 0, 10, 34, 29, 0, 23, 1, 19, 4, 0, 42, 0, 2, 0);  -- " J1: FLECHAS + L   J2: WASD + B "
    constant T_LEMA : texto32_t := (0, 0, 12, 0, 43, 0, 2, 29, 0, 5, 12, 5, 7, 9, 18, 0, 0, 0, 0, 5, 19, 3, 29, 0, 16, 1, 21, 19, 1, 0, 0, 0);  -- "  L / B: ELEGIR    ESC: PAUSA   "
    constant T_AYUDA_HANGAR : texto32_t := (0, 9, 26, 17, 0, 4, 5, 18, 29, 0, 14, 1, 22, 5, 0, 0, 0, 1, 18, 18, 0, 1, 2, 1, 29, 0, 3, 15, 12, 15, 18, 0);  -- " IZQ DER: NAVE   ARR ABA: COLOR "
    constant T_VOLVER : texto32_t := (0, 0, 0, 0, 16, 21, 12, 19, 1, 0, 12, 0, 15, 0, 2, 0, 16, 1, 18, 1, 0, 22, 15, 12, 22, 5, 18, 0, 0, 0, 0, 0);  -- "    PULSA L O B PARA VOLVER     "
    constant T_PAUSA : texto16_t := (0, 0, 0, 0, 0, 16, 1, 21, 19, 1, 0, 0, 0, 0, 0, 0);  -- "     PAUSA      "
    constant T_SEGUIR : texto32_t := (0, 0, 0, 0, 0, 0, 0, 5, 19, 3, 0, 16, 1, 18, 1, 0, 3, 15, 14, 20, 9, 14, 21, 1, 18, 0, 0, 0, 0, 0, 0, 0);  -- "       ESC PARA CONTINUAR       "
    constant T_VACIO32 : texto32_t := (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);  -- "                                "
    constant T_SINMUN : texto12_t := (19, 9, 14, 0, 13, 21, 14, 9, 3, 9, 15, 14);  -- "SIN MUNICION"
    constant T_AUTOR : texto40_t := (0, 0, 0, 0, 13, 15, 8, 1, 13, 5, 4, 0, 9, 2, 18, 1, 8, 9, 13, 0, 1, 12, 0, 26, 5, 9, 14, 0, 1, 12, 0, 26, 5, 9, 14, 0, 0, 0, 0, 0);  -- "    MOHAMED IBRAHIM AL ZEIN AL ZEIN     "
    constant T_PROYECTO : texto40_t := (0, 0, 16, 18, 15, 25, 5, 3, 20, 15, 0, 4, 5, 0, 19, 9, 19, 20, 5, 13, 1, 19, 0, 18, 5, 3, 15, 14, 6, 9, 7, 21, 18, 1, 2, 12, 5, 19, 0, 0);  -- "  PROYECTO DE SISTEMAS RECONFIGURABLES  "
    constant T_ESCUDO : texto9_t := (0, 0, 0, 5, 19, 3, 21, 4, 15);  -- "   ESCUDO"
    constant T_INFINITO : texto9_t := (0, 9, 14, 6, 9, 14, 9, 20, 15);  -- " INFINITO"
    constant T_TURBO : texto9_t := (0, 0, 0, 0, 20, 21, 18, 2, 15);  -- "    TURBO"
    constant T_VACIO9 : texto9_t := (0, 0, 0, 0, 0, 0, 0, 0, 0);  -- "         "

    -- Lineas de texto en pantalla: (x inicial, y inicial, escala)
    --   A: titulos       escala 8 (64 px por letra), 9 letras
    --   B, C: menu       escala 4 (32 px por letra), 16 letras
    --   D, F: ayudas     escala 2 (16 px por letra), 32 letras
    --   E1: aviso        escala 2, 12 letras (arriba en el centro)
    --   E2: comodin      escala 2, 9 letras (arriba a la derecha)
    --   G, H: creditos   escala 2, 40 letras (abajo en la portada)
    constant TA_X  : integer := 32;
    constant TB_X  : integer := 64;   constant TB_Y  : integer := 220;
    constant TC_X  : integer := 64;   constant TC_Y  : integer := 262;
    constant TK_X  : integer := 64;   constant TK_Y  : integer := 304;   -- 3a opcion del menu
    constant TD_X  : integer := 64;   constant TD_Y  : integer := 372;
    constant TF_X  : integer := 64;   constant TF_Y  : integer := 396;
    -- Creditos de la portada (escala 2, 40 letras = todo el ancho)
    constant TG_X  : integer := 0;    constant TG_Y  : integer := 432;
    constant TH_X  : integer := 0;    constant TH_Y  : integer := 456;
    constant TE1_X : integer := 224;  constant TE1_Y : integer := 6;
    constant TE2_X : integer := 480;  constant TE2_Y : integer := 6;
    -- Nave grande del hangar (escala 4: 64x64)
    constant PV_X  : integer := 288;  constant PV_Y  : integer := 136;

    ---------------------------------------------------------------------------
    -- Sonido
    ---------------------------------------------------------------------------
    -- Semiperiodo de cada nota en ciclos de 100 MHz (50e6 / frecuencia)
    -- 0 = silencio, 30 = ruido (explosiones), 31 = fin de secuencia
    type semi_t is array (0 to 31) of integer range 0 to 1048575;
    constant SEMI : semi_t := (
              0,   --  0: silencio
         454545,   --  1: La2 (110 Hz)
         381679,   --  2: Do3 (131 Hz)
         340136,   --  3: Re3 (147 Hz)
         303030,   --  4: Mi3 (165 Hz)
         285714,   --  5: Fa3 (175 Hz)
         255102,   --  6: Sol3 (196 Hz)
         227273,   --  7: La3 (220 Hz)
         202429,   --  8: Si3 (247 Hz)
         190840,   --  9: Do4 (262 Hz)
         170068,   -- 10: Re4 (294 Hz)
         151515,   -- 11: Mi4 (330 Hz)
         143266,   -- 12: Fa4 (349 Hz)
         127551,   -- 13: Sol4 (392 Hz)
         113636,   -- 14: La4 (440 Hz)
         101215,   -- 15: Si4 (494 Hz)
          95602,   -- 16: Do5 (523 Hz)
          85179,   -- 17: Re5 (587 Hz)
          75873,   -- 18: Mi5 (659 Hz)
          71633,   -- 19: Fa5 (698 Hz)
          63776,   -- 20: Sol5 (784 Hz)
          56818,   -- 21: La5 (880 Hz)
          50607,   -- 22: Si5 (988 Hz)
          47755,   -- 23: Do6 (1047 Hz)
          37908,   -- 24: Mi6 (1319 Hz)
          31888,   -- 25: Sol6 (1568 Hz)
          28409,   -- 26: La6 (1760 Hz)
          23889,   -- 27: Do7 (2093 Hz)
         625000,   -- 28: 80 Hz (80 Hz)
         333333,   -- 29: 150 Hz (150 Hz)
              0,   -- 30: ruido
              0   -- 31: fin
    );

    -- Secuencias de notas: (nota, duracion en imagenes de 1/60 s)
    type sec_t is array (0 to 255) of integer range 0 to 31;
    constant SEC_NOTA : sec_t := (
        27, 26, 25, 24, 23, 31, 29,  0, 29, 31, 24, 26, 31, 30, 31, 30,
         6,  2, 28, 31, 25, 22, 18, 31, 23, 24, 25, 27, 31, 16, 18, 20,
        23, 31, 21, 31, 20, 24, 31, 13,  0, 12,  0, 11,  0, 10,  0,  7,
        31,  7, 14, 16, 14, 18, 14, 16, 14,  5, 14, 16, 14, 19, 14, 16,
        14,  9, 13, 16, 13, 18, 13, 16, 13,  6, 15, 17, 15, 20, 17, 15,
        17,  7, 18,  0, 18, 17, 16, 15, 16,  5, 21,  0, 21, 20, 19, 18,
        19,  9, 20,  0, 18, 20, 18, 16, 18,  6, 15, 17, 20,  0, 20,  0,
        20, 31,  1, 18,  7, 18,  1, 17,  7, 18,  1, 16,  7, 17,  1, 18,
         7, 20,  5, 21,  5, 20,  5, 19,  5, 18,  6, 17,  6, 18,  6, 19,
         6, 17,  1, 18,  7, 18,  1, 17,  7, 18,  1, 16,  7, 17,  1, 18,
         7, 21,  5, 23,  5, 21,  6, 22,  6, 20,  1, 21,  7, 18,  1, 14,
         7,  0, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31,
        31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31,
        31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31,
        31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31,
        31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31, 31);
    constant SEC_DUR  : sec_t := (
         1,  1,  1,  1,  1,  1,  3,  2,  3,  1,  4,  6,  1, 10,  1,  4,
         4,  4,  8,  1,  2,  2,  4,  1,  3,  3,  3,  6,  1,  4,  4,  4,
         8,  1,  3,  1,  3,  6,  1, 12,  2, 12,  2, 12,  2, 12,  2, 28,
         1,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,
         6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,
         6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,
         6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,  6,
         6,  1,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,
         5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,
         5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,
         5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,  5,
         5,  5,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,
         1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,
         1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,
         1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,
         1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1,  1);

    constant SFX_DISPARO   : integer := 0;
    constant SFX_VACIO     : integer := 6;
    constant SFX_ESTRELLA  : integer := 10;
    constant SFX_EXPLOSION : integer := 13;
    constant SFX_CHOQUE    : integer := 15;
    constant SFX_ESCUDO    : integer := 20;
    constant SFX_PODER     : integer := 24;
    constant SFX_NIVEL     : integer := 29;
    constant SFX_MENU      : integer := 34;
    constant SFX_OK        : integer := 36;
    constant SFX_FIN       : integer := 39;
    constant MUSICA_MENU   : integer := 49;
    constant MUSICA_JUEGO  : integer := 114;

    ---------------------------------------------------------------------------
    -- Controlador VGA
    ---------------------------------------------------------------------------
    signal div        : unsigned(1 downto 0) := (others => '0');
    signal pix_en     : std_logic := '0';
    signal h_cnt      : unsigned(9 downto 0) := (others => '0');
    signal v_cnt      : unsigned(9 downto 0) := (others => '0');
    signal x, y       : integer range 0 to 1023;
    signal vy         : integer range 0 to 2047;
    signal fin_imagen : std_logic;

    ---------------------------------------------------------------------------
    -- Entradas: ent(0)=arriba (1)=abajo (2)=izquierda (3)=derecha (4)=boton
    ---------------------------------------------------------------------------
    signal ent_s1, ent_s2 : std_logic_vector(4 downto 0) := (others => '0');   -- joystick

    -- Teclado PS/2
    constant MAX_IDLE : unsigned(16 downto 0) := to_unsigned(99_999, 17);
    signal kc_s1, kc_s2, kd_s1, kd_s2 : std_logic := '1';
    signal kfiltro  : std_logic_vector(7 downto 0) := (others => '1');
    signal kc_f, kc_ant : std_logic := '1';
    signal kflanco  : std_logic;
    signal trama    : std_logic_vector(10 downto 0) := (others => '0');
    signal n_bits   : unsigned(3 downto 0)  := (others => '0');
    signal cnt_idle : unsigned(16 downto 0) := (others => '0');
    signal rx_fin   : std_logic := '0';
    signal dato     : std_logic_vector(7 downto 0);
    signal paridad, trama_ok : std_logic;
    signal soltar   : std_logic := '0';
    -- Teclas: 0..4 J1 arr/aba/izq/der/L, 5..9 J2 W/S/A/D/B, 10 ESC, 11 Enter
    signal teclas   : std_logic_vector(11 downto 0) := (others => '0');   -- pulsadas ahora
    signal vistas   : std_logic_vector(11 downto 0) := (others => '0');   -- pulsadas en esta imagen
    signal kb       : std_logic_vector(11 downto 0);

    -- Mandos (bit 0 arriba, 1 abajo, 2 izquierda, 3 derecha, 4 disparo)
    signal j1, j2, jp1, jp2, jm : std_logic_vector(4 downto 0);
    signal jp1_ant, jp2_ant, jm_ant : std_logic_vector(4 downto 0) := (others => '1');
    signal pulso1, pulso2, pulsom : std_logic_vector(4 downto 0);   -- se acaba de activar
    signal esc, esc_ant, pulso_esc : std_logic := '0';

    -- Modo demostracion (piloto automatico)
    signal dem_s1, demo : std_logic := '0';
    signal auto     : std_logic_vector(4 downto 0) := (others => '0');  -- mando simulado
    signal demo_t   : integer range 0 to 4095 := 0;    -- imagenes desde el inicio de la partida
    signal cnt_port : integer range 0 to 255 := 0;     -- espera en la portada
    signal cnt_fin  : integer range 0 to 255 := 0;     -- espera en GAME OVER
    signal kami     : std_logic := '0';                -- '1' = buscar un choque a proposito
    signal vidas_ant : integer range 0 to 3 := 3;
    signal tx       : integer range 0 to 1023;         -- objetivo x de la nave
    signal ty       : integer range 0 to 1023;         -- objetivo y de la nave (pantalla)
    signal a_izq, a_der, a_arr, a_aba : std_logic;     -- hacia el objetivo
    signal am0, am1, am2, am3 : std_logic;             -- meteorito que amenaza a la nave
    signal esq_izq, esq_der, esquiva : std_logic;
    signal ap0, ap1, ap2, ap3, quiere_disparar : std_logic;  -- meteorito encima: disparar
    -- Segundo jugador automatico (rondas multijugador)
    signal auto2    : std_logic_vector(4 downto 0) := (others => '0');
    signal tx2      : integer range 0 to 1023;
    signal ty2      : integer range 0 to 1023;
    signal b_izq, b_der, b_arr, b_aba : std_logic;
    signal bm0, bm1, bm2, bm3 : std_logic;
    signal besq_izq, besq_der, besquiva : std_logic;
    signal bp0, bp1, bp2, bp3, bquiere : std_logic;
    -- Guion de menus
    signal auto_esc : std_logic := '0';                -- ESC simulado (pausa)
    signal cnt_h    : integer range 0 to 511 := 0;     -- tiempo en el hangar
    signal visto_h  : std_logic := '0';                -- ya se ha pasado por el hangar en esta ronda
    signal ronda_1j : std_logic := '0';                -- '0' ronda multijugador, '1' ronda de un jugador
    signal sel_obj  : integer range 0 to 2;            -- opcion del menu que busca el piloto
    signal sil_s1, silencio : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Estado del juego
    ---------------------------------------------------------------------------
    signal estado    : std_logic_vector(1 downto 0) := E_PORTADA;
    signal n_imagen  : unsigned(7 downto 0) := (others => '0');
    signal cnt_seg   : integer range 0 to 59 := 0;
    signal espera    : integer range 0 to 63 := 0;
    signal scroll    : unsigned(9 downto 0) := (others => '0');
    signal sel_menu  : integer range 0 to 2 := 0;                -- 0 UNI, 1 MULTI, 2 NAVE
    signal multi     : std_logic := '0';                         -- '1' = dos jugadores
    signal pausa     : std_logic := '0';
    signal forma     : integer range 0 to 2 := 0;                -- modelo de nave
    signal color     : integer range 0 to 3 := 0;                -- color de nave
    signal ta_yv     : integer range 0 to 2047 := TITULO_Y - 104;-- titulo (animado)

    signal nx        : integer range 0 to 1023 := 304;           -- nave del jugador
    signal ny        : integer range 0 to 1023 := 400;
    signal nyv       : integer range 0 to 2047;
    signal n2x       : integer range 0 to 1023 := 224;           -- nave del jugador 2
    signal n2y       : integer range 0 to 1023 := 400;
    signal n2yv      : integer range 0 to 2047;
    signal ix        : integer range 0 to 1023 := 120;           -- nave de la portada
    signal iyv       : integer range 0 to 2047 := 900;
    signal shx       : integer range 0 to 1023;                  -- nave que se dibuja
    signal shy       : integer range 0 to 2047;

    signal vel_base, vel_n : integer range 0 to 15;
    signal mun_max   : integer range 0 to 15;
    signal mun       : integer range 0 to 15 := 8;
    signal agotada   : std_logic := '0';
    signal rec_cnt   : integer range 0 to 31 := 0;
    signal mun2      : integer range 0 to 15 := 8;               -- municion del jugador 2
    signal agotada2  : std_logic := '0';
    signal rec2      : integer range 0 to 31 := 0;

    signal mx0, mx1, mx2, mx3 : integer range 0 to 1023 := 0;    -- meteoritos
    signal my0, my1, my2, my3 : integer range 0 to 2047 := 0;
    signal ext0, ext1, ext2, ext3 : integer range 0 to 16 := 0;  -- explosiones
    signal exx0, exx1, exx2, exx3 : integer range 0 to 1023 := 0;
    signal exy0, exy1, exy2, exy3 : integer range 0 to 2047 := 0;
    signal xf0, xf1, xf2, xf3     : integer range 0 to 3;        -- fotograma

    signal b0x, b1x, b2x, b3x : integer range 0 to 1023 := 0;    -- balas
    signal b0y, b1y, b2y, b3y : integer range 0 to 2047 := 0;
    signal b0a, b1a, b2a, b3a : std_logic := '0';
    signal b4x, b5x, b6x, b7x : integer range 0 to 1023 := 0;    -- balas del jugador 2
    signal b4y, b5y, b6y, b7y : integer range 0 to 2047 := 0;
    signal b4a, b5a, b6a, b7a : std_logic := '0';

    signal stx       : integer range 0 to 1023 := 300;           -- estrella
    signal sty       : integer range 0 to 2047 := 0;

    signal cpx       : integer range 0 to 1023 := 0;             -- capsula de comodin
    signal cpy       : integer range 0 to 2047 := 0;
    signal cp_act    : std_logic := '0';
    signal cp_tipo   : integer range 0 to 2 := 0;                -- 0 escudo, 1 infinito, 2 turbo
    signal cp_timer  : integer range 0 to 1023 := 400;
    signal cp_letra  : integer range 0 to 31;

    signal escudo    : std_logic := '0';
    signal escudo2   : std_logic := '0';
    signal infinito  : integer range 0 to 511 := 0;
    signal turbo     : integer range 0 to 511 := 0;
    signal comodin   : integer range 0 to 3;                     -- 0 nada, 1 inf, 2 turbo, 3 escudo

    signal vidas     : integer range 0 to 3 := 3;
    signal nivel     : integer range 0 to 7 := 0;
    signal progreso  : integer range 0 to 9 := 0;
    signal invul     : integer range 0 to 127 := 0;
    signal invul2    : integer range 0 to 127 := 0;
    signal c1_0, c1_1, c1_2, c1_3 : std_logic;                   -- nave 1 toca meteorito
    signal c2_0, c2_1, c2_2, c2_3 : std_logic;                   -- nave 2 toca meteorito
    signal hit1, hit2, lose1, lose2 : std_logic;
    signal vel_met   : integer range 0 to 15;

    signal lfsr      : std_logic_vector(15 downto 0) := x"ACE1";
    signal lfsr2     : std_logic_vector(22 downto 0) := "10110011100011110000101";
    signal rnd       : std_logic_vector(15 downto 0) := (others => '0');
    signal rx0, rx1, rx2, rx3 : integer range 0 to 1023 := 300;
    signal ry        : integer range 0 to 255 := 100;

    signal kpos      : integer range 0 to 15 := 0;               -- coche fantastico
    signal kdir      : std_logic := '0';

    -- Colores de la nave elegida
    signal nv_r, nv_g, nv_b : std_logic_vector(3 downto 0);
    signal nv2_r, nv2_g, nv2_b : std_logic_vector(3 downto 0);
    -- Colores de la capsula segun el comodin
    signal cp_r, cp_g, cp_b, cpd_r, cpd_g, cpd_b : std_logic_vector(3 downto 0);

    -- Marcador
    signal juego_ini   : std_logic := '0';
    signal suma_dec    : std_logic := '0';
    signal suma_uni    : std_logic := '0';
    signal suma_uni_d  : std_logic := '0';
    signal d0, d1, d2, d3 : unsigned(3 downto 0) := (others => '0');
    signal record_p    : unsigned(15 downto 0) := (others => '0');
    signal nuevo_rec   : std_logic := '0';

    -- Display
    signal cnt_ref   : unsigned(16 downto 0) := (others => '0');
    signal dsel      : unsigned(1 downto 0)  := (others => '0');
    signal digito    : unsigned(3 downto 0);
    signal mostrar   : unsigned(15 downto 0);

    -- Sonido
    signal sfx_req   : std_logic := '0';
    signal sfx_dir   : integer range 0 to 255 := 0;
    signal sfx_ptr   : integer range 0 to 255 := 0;
    signal sfx_cnt   : integer range 0 to 31  := 0;
    signal sfx_act   : std_logic := '0';
    signal mus_on    : std_logic := '0';
    signal mus_tema, mus_tema_ant : std_logic := '1';           -- 0 menu, 1 partida
    signal mus_ini   : integer range 0 to 255;
    signal mus_ptr   : integer range 0 to 255 := MUSICA_MENU;
    signal mus_cnt   : integer range 0 to 31  := 1;
    signal tempo     : integer range 0 to 31;                    -- 8 = normal
    signal tempo_acc : integer range 0 to 63 := 0;
    signal pasos     : integer range 0 to 2;                     -- pasos de musica en esta imagen
    signal nota_act  : integer range 0 to 31;
    signal semip     : integer range 0 to 1048575 := 0;
    signal ton_cnt   : integer range 0 to 1048575 := 0;
    signal ton_out   : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Pipeline de imagen
    ---------------------------------------------------------------------------
    signal syu  : unsigned(9 downto 0);
    signal hash : unsigned(3 downto 0);

    -- Etapa 1
    signal s1_hs, s1_vs, s1_vis, s1_fondo, s1_brillo, s1_llama, s1_bala : std_logic := '0';
    signal s1_grad : std_logic_vector(1 downto 0) := "00";
    signal s1_n_in, s1_p_in, s1_sh_in, s1_e_in, s1_c_in, s1_cl_in, s1_mun_in : std_logic := '0';
    signal s1_m0_in, s1_m1_in, s1_m2_in, s1_m3_in : std_logic := '0';
    signal s1_x0_in, s1_x1_in, s1_x2_in, s1_x3_in : std_logic := '0';
    signal s1_n_f, s1_n_c, s1_p_f, s1_p_c, s1_e_f, s1_e_c, s1_c_f, s1_c_c : integer range 0 to 15 := 0;
    signal s1_m0_f, s1_m0_c, s1_m1_f, s1_m1_c, s1_m2_f, s1_m2_c, s1_m3_f, s1_m3_c : integer range 0 to 15 := 0;
    signal s1_x0_f, s1_x0_c, s1_x1_f, s1_x1_c, s1_x2_f, s1_x2_c, s1_x3_f, s1_x3_c : integer range 0 to 15 := 0;
    signal s1_sh_f, s1_sh_c : integer range 0 to 23 := 0;
    signal s1_cl_f, s1_cl_c : integer range 0 to 7 := 0;
    signal s1_mun_i : integer range 0 to 15 := 0;
    signal s1_a_in, s1_b_in, s1_c2_in, s1_d_in, s1_f_in, s1_e1_in, s1_e2_in : std_logic := '0';
    signal s1_a_i  : integer range 0 to 8  := 0;
    signal s1_b_i, s1_c2_i : integer range 0 to 15 := 0;
    signal s1_d_i, s1_f_i  : integer range 0 to 31 := 0;
    signal s1_e1_i : integer range 0 to 11 := 0;
    signal s1_e2_i : integer range 0 to 8  := 0;
    signal s1_g_in, s1_h_in : std_logic := '0';
    signal s1_n2_in, s1_llama2, s1_sh2_in, s1_mun2_in, s1_k_in : std_logic := '0';
    signal s1_n2_f, s1_n2_c, s1_mun2_i, s1_k_i : integer range 0 to 15 := 0;
    signal s1_sh2_f, s1_sh2_c : integer range 0 to 23 := 0;
    signal s1_k_c, s1_k_f : integer range 0 to 7 := 0;
    signal s1_g_i, s1_h_i : integer range 0 to 39 := 0;
    signal s1_g_c, s1_g_f, s1_h_c, s1_h_f : integer range 0 to 7 := 0;
    signal s1_a_c, s1_a_f, s1_b_c, s1_b_f, s1_c2_c, s1_c2_f, s1_d_c, s1_d_f : integer range 0 to 7 := 0;
    signal s1_f_c, s1_f_f, s1_e1_c, s1_e1_f, s1_e2_c, s1_e2_f : integer range 0 to 7 := 0;

    -- Etapa 2
    signal s2_hs, s2_vs, s2_vis, s2_fondo, s2_brillo, s2_llama, s2_bala : std_logic := '0';
    signal s2_grad : std_logic_vector(1 downto 0) := "00";
    signal s2_n_in, s2_p_in, s2_sh_in, s2_e_in, s2_c_in, s2_cl_in, s2_mun_in : std_logic := '0';
    signal s2_m0_in, s2_m1_in, s2_m2_in, s2_m3_in : std_logic := '0';
    signal s2_x0_in, s2_x1_in, s2_x2_in, s2_x3_in : std_logic := '0';
    signal s2_n_fila, s2_p_fila, s2_e_fila, s2_ca_fila, s2_cd_fila : std_logic_vector(15 downto 0) := (others => '0');
    signal s2_m0_fila, s2_m1_fila, s2_m2_fila, s2_m3_fila : std_logic_vector(15 downto 0) := (others => '0');
    signal s2_x0_fila, s2_x1_fila, s2_x2_fila, s2_x3_fila : std_logic_vector(15 downto 0) := (others => '0');
    signal s2_sh_fila : std_logic_vector(23 downto 0) := (others => '0');
    signal s2_cl_fila : std_logic_vector(7 downto 0) := (others => '0');
    signal s2_n_c, s2_p_c, s2_e_c, s2_c_c : integer range 0 to 15 := 0;
    signal s2_m0_c, s2_m1_c, s2_m2_c, s2_m3_c : integer range 0 to 15 := 0;
    signal s2_x0_c, s2_x1_c, s2_x2_c, s2_x3_c : integer range 0 to 15 := 0;
    signal s2_x0_fr, s2_x1_fr, s2_x2_fr, s2_x3_fr : integer range 0 to 3 := 0;
    signal s2_sh_c : integer range 0 to 23 := 0;
    signal s2_cl_c : integer range 0 to 7 := 0;
    signal s2_mun_i : integer range 0 to 15 := 0;
    signal s2_a_in, s2_b_in, s2_c2_in, s2_d_in, s2_f_in, s2_e1_in, s2_e2_in : std_logic := '0';
    signal s2_a_cod, s2_b_cod, s2_c2_cod, s2_d_cod, s2_f_cod, s2_e1_cod, s2_e2_cod : integer range 0 to 63 := 0;
    signal s2_a_c, s2_a_f, s2_b_c, s2_b_f, s2_c2_c, s2_c2_f, s2_d_c, s2_d_f : integer range 0 to 7 := 0;
    signal s2_f_c, s2_f_f, s2_e1_c, s2_e1_f, s2_e2_c, s2_e2_f : integer range 0 to 7 := 0;
    signal s2_g_in, s2_h_in : std_logic := '0';
    signal s2_n2_in, s2_llama2, s2_sh2_in, s2_mun2_in, s2_k_in : std_logic := '0';
    signal s2_n2_fila : std_logic_vector(15 downto 0) := (others => '0');
    signal s2_sh2_fila : std_logic_vector(23 downto 0) := (others => '0');
    signal s2_n2_c, s2_mun2_i : integer range 0 to 15 := 0;
    signal s2_sh2_c : integer range 0 to 23 := 0;
    signal s2_k_cod : integer range 0 to 63 := 0;
    signal s2_k_c, s2_k_f : integer range 0 to 7 := 0;
    signal s2_g_cod, s2_h_cod : integer range 0 to 63 := 0;
    signal s2_g_c, s2_g_f, s2_h_c, s2_h_f : integer range 0 to 7 := 0;

    -- Etapa 3
    signal s3_hs, s3_vs, s3_vis, s3_fondo, s3_brillo, s3_llama, s3_bala : std_logic := '0';
    signal s3_grad : std_logic_vector(1 downto 0) := "00";
    signal s3_nave, s3_prev, s3_escudo, s3_met, s3_expl, s3_estr : std_logic := '0';
    signal s3_c_aro, s3_c_disco, s3_c_letra, s3_mun_in : std_logic := '0';
    signal s3_expl_fr : integer range 0 to 3 := 0;
    signal s3_mun_i : integer range 0 to 15 := 0;
    signal s3_a_in, s3_b_in, s3_c2_in, s3_d_in, s3_f_in, s3_e1_in, s3_e2_in : std_logic := '0';
    signal s3_a_fila, s3_b_fila, s3_c2_fila, s3_d_fila, s3_f_fila, s3_e1_fila, s3_e2_fila : std_logic_vector(7 downto 0) := (others => '0');
    signal s3_a_c, s3_a_f, s3_b_c, s3_c2_c, s3_d_c, s3_f_c, s3_e1_c, s3_e2_c : integer range 0 to 7 := 0;
    signal s3_g_in, s3_h_in : std_logic := '0';
    signal s3_nave2, s3_escudo2, s3_llama2, s3_mun2_in, s3_k_in : std_logic := '0';
    signal s3_mun2_i : integer range 0 to 15 := 0;
    signal s3_k_fila : std_logic_vector(7 downto 0) := (others => '0');
    signal s3_k_c : integer range 0 to 7 := 0;
    signal s3_g_fila, s3_h_fila : std_logic_vector(7 downto 0) := (others => '0');
    signal s3_g_c, s3_h_c : integer range 0 to 7 := 0;
    signal px_a, px_b, px_c2, px_d, px_f, px_e1, px_e2, px_g, px_h, px_k : std_logic;
    signal tit_g : unsigned(3 downto 0);

begin

    ---------------------------------------------------------------------------
    -- 1. CONTROLADOR VGA
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            div <= div + 1;
            if div = "11" then
                pix_en <= '1';
            else
                pix_en <= '0';
            end if;
        end if;
    end process;

    process(clk)
    begin
        if rising_edge(clk) then
            if pix_en = '1' then
                if h_cnt = H_TOTAL - 1 then
                    h_cnt <= (others => '0');
                    if v_cnt = V_TOTAL - 1 then
                        v_cnt <= (others => '0');
                    else
                        v_cnt <= v_cnt + 1;
                    end if;
                else
                    h_cnt <= h_cnt + 1;
                end if;
            end if;
        end if;
    end process;

    x  <= to_integer(h_cnt);
    y  <= to_integer(v_cnt);
    vy <= y + VOFF;
    fin_imagen <= '1' when pix_en = '1' and h_cnt = 0 and v_cnt = V_VISIBLE else '0';

    ---------------------------------------------------------------------------
    -- 2. ENTRADAS: teclado PS/2 (y joystick opcional) y deteccion de pulsaciones
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            ent_s1   <= joyB & joyR & joyL & joyD & joyU;
            ent_s2   <= ent_s1;
            sil_s1   <= sw0;
            dem_s1   <= sw1;
            demo     <= dem_s1;
            silencio <= sil_s1;
            kc_s1 <= ps2_clk;  kc_s2 <= kc_s1;
            kd_s1 <= ps2_dat;  kd_s2 <= kd_s1;
        end if;
    end process;

    -- Filtro del reloj PS/2: solo cambia si 8 muestras seguidas coinciden
    process(clk)
    begin
        if rising_edge(clk) then
            kfiltro <= kc_s2 & kfiltro(7 downto 1);
            if kfiltro = x"FF" then
                kc_f <= '1';
            elsif kfiltro = x"00" then
                kc_f <= '0';
            end if;
            kc_ant <= kc_f;
        end if;
    end process;

    kflanco <= '1' when kc_ant = '1' and kc_f = '0' else '0';

    -- Receptor de tramas de 11 bits (start, 8 datos LSB primero, paridad, stop)
    process(clk)
    begin
        if rising_edge(clk) then
            rx_fin <= '0';
            if kflanco = '1' then
                cnt_idle <= (others => '0');
                trama    <= kd_s2 & trama(10 downto 1);
                if n_bits = 10 then
                    n_bits <= (others => '0');
                    rx_fin <= '1';
                else
                    n_bits <= n_bits + 1;
                end if;
            elsif cnt_idle = MAX_IDLE then
                n_bits <= (others => '0');               -- trama a medias: se descarta
            else
                cnt_idle <= cnt_idle + 1;
            end if;
        end if;
    end process;

    dato     <= trama(8 downto 1);
    paridad  <= trama(1) xor trama(2) xor trama(3) xor trama(4) xor
                trama(5) xor trama(6) xor trama(7) xor trama(8) xor trama(9);
    trama_ok <= '1' when trama(0) = '0' and trama(10) = '1' and paridad = '1' else '0';

    -- Estado de cada tecla. Al pulsar llega el codigo (las flechas con E0
    -- delante); al soltar llega F0 + codigo. "vistas" recuerda las teclas
    -- pulsadas durante la imagen, para no perder una pulsacion muy corta.
    process(clk)
    begin
        if rising_edge(clk) then
            if fin_imagen = '1' then
                vistas <= (others => '0');
            end if;
            if rx_fin = '1' and trama_ok = '1' then
                if dato = x"F0" then
                    soltar <= '1';
                elsif dato = x"E0" then
                    null;                                -- prefijo de tecla extendida
                else
                    soltar <= '0';
                    if    dato = x"75" then teclas(0)  <= not soltar;  vistas(0)  <= not soltar;  -- flecha arriba
                    elsif dato = x"72" then teclas(1)  <= not soltar;  vistas(1)  <= not soltar;  -- flecha abajo
                    elsif dato = x"6B" then teclas(2)  <= not soltar;  vistas(2)  <= not soltar;  -- flecha izquierda
                    elsif dato = x"74" then teclas(3)  <= not soltar;  vistas(3)  <= not soltar;  -- flecha derecha
                    elsif dato = x"4B" then teclas(4)  <= not soltar;  vistas(4)  <= not soltar;  -- L
                    elsif dato = x"1D" then teclas(5)  <= not soltar;  vistas(5)  <= not soltar;  -- W
                    elsif dato = x"1B" then teclas(6)  <= not soltar;  vistas(6)  <= not soltar;  -- S
                    elsif dato = x"1C" then teclas(7)  <= not soltar;  vistas(7)  <= not soltar;  -- A
                    elsif dato = x"23" then teclas(8)  <= not soltar;  vistas(8)  <= not soltar;  -- D
                    elsif dato = x"32" then teclas(9)  <= not soltar;  vistas(9)  <= not soltar;  -- B
                    elsif dato = x"76" then teclas(10) <= not soltar;  vistas(10) <= not soltar;  -- ESC
                    elsif dato = x"5A" then teclas(11) <= not soltar;  vistas(11) <= not soltar;  -- Enter
                    end if;
                end if;
            end if;
        end if;
    end process;

    kb  <= teclas or vistas;
    j1  <= ent_s2 or kb(4 downto 0);                 -- flechas + L (o joystick)
    j2  <= kb(9 downto 5);                           -- W S A D + B
    esc <= auto_esc when demo = '1' else kb(10);     -- en demo, la pausa la pulsa el piloto
    -- En UNIJUGADOR la nave responde a los dos juegos de teclas
    jp1 <= auto when demo = '1' else j1 when multi = '1' else (j1 or j2);
    jp2 <= auto2 when demo = '1' else j2;
    -- Menus: cualquiera de los dos jugadores; Enter tambien elige
    jm  <= auto when demo = '1' else j1 or j2 or (kb(11) & "0000");

    -- '1' si la entrada esta activa ahora y no lo estaba en la imagen anterior
    pulso1    <= jp1 and not jp1_ant;
    pulso2    <= jp2 and not jp2_ant;
    pulsom    <= jm and not jm_ant;
    pulso_esc <= esc and not esc_ant;

    ---------------------------------------------------------------------------
    -- 3. NUMEROS ALEATORIOS
    --    Dos LFSR de longitudes distintas (16 y 23 bits) que avanzan en cada
    --    ciclo. En el de 16 bits se mezclan ademas las teclas pulsadas:
    --    los movimientos del jugador son azar real y evitan que el juego caiga
    --    en un ciclo que repita siempre las mismas posiciones.
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if lfsr = x"0000" then
                lfsr <= x"ACE1";                         -- nunca se queda a cero
            else
                lfsr <= lfsr(14 downto 0) & (lfsr(15) xor lfsr(14) xor lfsr(12) xor lfsr(3) xor
                        j1(0) xor j1(1) xor j1(2) xor j1(3) xor j1(4) xor
                        j2(0) xor j2(1) xor j2(2) xor j2(3) xor j2(4));
            end if;
            lfsr2 <= lfsr2(21 downto 0) & (lfsr2(22) xor lfsr2(17));   -- x^23 + x^18 + 1
            rnd   <= lfsr xor lfsr2(22 downto 7);
        end if;
    end process;

    -- Posiciones aleatorias (registradas): x = valor de 10 bits * 19 / 32,
    -- que reparte por igual entre 0 y 607 (todo el ancho util de la pantalla)
    process(clk)
    begin
        if rising_edge(clk) then
            rx0 <= (to_integer(unsigned(rnd(9 downto 0)))  * 19) / 32;
            rx1 <= (to_integer(unsigned(rnd(15 downto 6))) * 19) / 32;
            rx2 <= (to_integer(unsigned(rnd(12 downto 3))) * 19) / 32;
            rx3 <= (to_integer(unsigned(lfsr2(9 downto 0))) * 19) / 32;
            ry  <= 96 + to_integer(unsigned(lfsr2(16 downto 10)));   -- 96..223
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- 4. VALORES DERIVADOS
    ---------------------------------------------------------------------------
    nyv     <= ny + VOFF;
    n2yv    <= n2y + VOFF;
    vel_met <= 2 + nivel;

    -- Caracteristicas de cada modelo de nave
    process(forma, turbo)
    begin
        if forma = 1 then                   -- RAYO
            vel_base <= 6;  mun_max <= 5;
        elsif forma = 2 then                -- TITAN
            vel_base <= 3;  mun_max <= 12;
        else                                -- CAZA
            vel_base <= 4;  mun_max <= 8;
        end if;
        if turbo > 0 then
            vel_n <= vel_base + 3;
        else
            vel_n <= vel_base;
        end if;
    end process;

    -- Paleta de colores de la nave
    process(color)
    begin
        if color = 1 then
            nv_r <= x"F"; nv_g <= x"4"; nv_b <= x"3";   -- rojo
        elsif color = 2 then
            nv_r <= x"4"; nv_g <= x"F"; nv_b <= x"5";   -- verde
        elsif color = 3 then
            nv_r <= x"C"; nv_g <= x"6"; nv_b <= x"F";   -- violeta
        else
            nv_r <= x"2"; nv_g <= x"E"; nv_b <= x"F";   -- cian
        end if;
    end process;

    -- Nave del jugador 2: el color siguiente al de la nave 1
    process(color)
    begin
        if color = 0 then
            nv2_r <= x"F"; nv2_g <= x"4"; nv2_b <= x"3";   -- rojo
        elsif color = 1 then
            nv2_r <= x"4"; nv2_g <= x"F"; nv2_b <= x"5";   -- verde
        elsif color = 2 then
            nv2_r <= x"C"; nv2_g <= x"6"; nv2_b <= x"F";   -- violeta
        else
            nv2_r <= x"2"; nv2_g <= x"E"; nv2_b <= x"F";   -- cian
        end if;
    end process;

    -- Capsula: color y letra segun el comodin
    process(cp_tipo)
    begin
        if cp_tipo = 1 then                 -- INFINITO
            cp_r <= x"F"; cp_g <= x"8"; cp_b <= x"0";  cpd_r <= x"6"; cpd_g <= x"3"; cpd_b <= x"0";
            cp_letra <= 9;                  -- I
        elsif cp_tipo = 2 then              -- TURBO
            cp_r <= x"3"; cp_g <= x"F"; cp_b <= x"5";  cpd_r <= x"1"; cpd_g <= x"6"; cpd_b <= x"2";
            cp_letra <= 20;                 -- T
        else                                -- ESCUDO
            cp_r <= x"4"; cp_g <= x"9"; cp_b <= x"F";  cpd_r <= x"1"; cpd_g <= x"2"; cpd_b <= x"6";
            cp_letra <= 5;                  -- E
        end if;
    end process;

    -- Comodin que se anuncia arriba a la derecha
    process(infinito, turbo, escudo, escudo2, multi)
    begin
        if infinito > 0 then
            comodin <= 1;
        elsif turbo > 0 then
            comodin <= 2;
        elsif escudo = '1' or (multi = '1' and escudo2 = '1') then
            comodin <= 3;
        else
            comodin <= 0;
        end if;
    end process;

    -- En la portada se dibuja la nave que despega; en el juego, la del jugador
    process(estado, nx, nyv, ix, iyv)
    begin
        if estado = E_JUEGO then
            shx <= nx;  shy <= nyv;
        else
            shx <= ix;  shy <= iyv;
        end if;
    end process;

    -- Choques de cada nave con cada meteorito (cajas de 22 px)
    c1_0 <= '1' when nx + 22 > mx0 and mx0 + 22 > nx and nyv + 22 > my0 and my0 + 22 > nyv else '0';
    c1_1 <= '1' when nx + 22 > mx1 and mx1 + 22 > nx and nyv + 22 > my1 and my1 + 22 > nyv else '0';
    c1_2 <= '1' when nx + 22 > mx2 and mx2 + 22 > nx and nyv + 22 > my2 and my2 + 22 > nyv else '0';
    c1_3 <= '1' when nx + 22 > mx3 and mx3 + 22 > nx and nyv + 22 > my3 and my3 + 22 > nyv else '0';
    c2_0 <= '1' when multi = '1' and n2x + 22 > mx0 and mx0 + 22 > n2x and n2yv + 22 > my0 and my0 + 22 > n2yv else '0';
    c2_1 <= '1' when multi = '1' and n2x + 22 > mx1 and mx1 + 22 > n2x and n2yv + 22 > my1 and my1 + 22 > n2yv else '0';
    c2_2 <= '1' when multi = '1' and n2x + 22 > mx2 and mx2 + 22 > n2x and n2yv + 22 > my2 and my2 + 22 > n2yv else '0';
    c2_3 <= '1' when multi = '1' and n2x + 22 > mx3 and mx3 + 22 > n2x and n2yv + 22 > my3 and my3 + 22 > n2yv else '0';

    hit1  <= '1' when invul  = 0 and (c1_0 = '1' or c1_1 = '1' or c1_2 = '1' or c1_3 = '1') else '0';
    hit2  <= '1' when invul2 = 0 and (c2_0 = '1' or c2_1 = '1' or c2_2 = '1' or c2_3 = '1') else '0';
    lose1 <= hit1 and not escudo;                    -- golpe sin escudo: se pierde vida
    lose2 <= hit2 and not escudo2;

    -- Fotograma de cada explosion (dura 16 imagenes: 4 por fotograma)
    process(ext0, ext1, ext2, ext3)
    begin
        if ext0 = 0 then xf0 <= 0; else xf0 <= (16 - ext0) / 4; end if;
        if ext1 = 0 then xf1 <= 0; else xf1 <= (16 - ext1) / 4; end if;
        if ext2 = 0 then xf2 <= 0; else xf2 <= (16 - ext2) / 4; end if;
        if ext3 = 0 then xf3 <= 0; else xf3 <= (16 - ext3) / 4; end if;
    end process;

    ---------------------------------------------------------------------------
    -- 4b. MODO DEMOSTRACION: PILOTO AUTOMATICO
    --     Genera mandos simulados ("auto" para el jugador 1 y "auto2" para el
    --     jugador 2, mismo formato que el joystick) una vez por imagen.
    --     Guion de cada ronda (las posiciones de los objetos son aleatorias):
    --       portada 3 s -> NAVE: en el hangar cambia de modelo dos veces y de
    --       color una vez -> vuelve al menu -> MULTIJUGADOR o UNIJUGADOR
    --       (se alternan en cada ronda) -> juego: esquiva, dispara, recoge
    --       estrellas y capsulas, pausa a los 8 s durante 2 s, pierde una vida
    --       a los 15 s y otra a los 29 s, y desde los 43 s busca el GAME OVER
    --       -> 2,5 s de GAME OVER -> siguiente ronda.
    ---------------------------------------------------------------------------

    -- Opcion del menu que busca el piloto: primero NAVE, despues el modo de la ronda
    sel_obj <= 2 when visto_h = '0' else
               1 when ronda_1j = '0' else
               0;

    ---- Jugador 1 ----
    -- Objetivo: meteorito 0 (choque), capsula, estrella o una posicion de espera
    tx <= mx0 when kami = '1' else
          cpx when cp_act = '1' and cpy >= VOFF + 20 and cpy < Y_FONDO - 80 else
          stx when sty >= VOFF + 20 and sty < Y_FONDO - 80 and multi = '0' else
          440 when multi = '1' else
          304;
    ty <= 200 when kami = '1' and my0 < VOFF + 200 else
          my0 - VOFF when kami = '1' and my0 < VOFF + Y_MAX else
          Y_MAX when kami = '1' else
          300 when (cp_act = '1' and cpy >= VOFF + 20 and cpy < Y_FONDO - 80) or
                   (sty >= VOFF + 20 and sty < Y_FONDO - 80 and multi = '0') else
          380;

    a_der <= '1' when nx + 6 < tx else '0';
    a_izq <= '1' when nx > tx + 6 else '0';
    a_aba <= '1' when ny + 6 < ty else '0';
    a_arr <= '1' when ny > ty + 6 else '0';

    am0 <= '1' when kami = '0' and my0 + 32 > nyv - 90 and my0 < nyv + 20 and mx0 < nx + 44 and mx0 + 44 > nx else '0';
    am1 <= '1' when kami = '0' and my1 + 32 > nyv - 90 and my1 < nyv + 20 and mx1 < nx + 44 and mx1 + 44 > nx else '0';
    am2 <= '1' when kami = '0' and my2 + 32 > nyv - 90 and my2 < nyv + 20 and mx2 < nx + 44 and mx2 + 44 > nx else '0';
    am3 <= '1' when kami = '0' and my3 + 32 > nyv - 90 and my3 < nyv + 20 and mx3 < nx + 44 and mx3 + 44 > nx else '0';
    esquiva <= am0 or am1 or am2 or am3;
    esq_izq <= '1' when esquiva = '1' and nx > 40 and
                        ((am0 = '1' and mx0 >= nx) or (am1 = '1' and mx1 >= nx) or
                         (am2 = '1' and mx2 >= nx) or (am3 = '1' and mx3 >= nx)) else
               '1' when esquiva = '1' and nx >= X_MAX - 40 else '0';
    esq_der <= '1' when esquiva = '1' and esq_izq = '0' else '0';

    ap0 <= '1' when my0 + 32 > VOFF and my0 < nyv and mx0 + 24 > nx and mx0 < nx + 24 else '0';
    ap1 <= '1' when my1 + 32 > VOFF and my1 < nyv and mx1 + 24 > nx and mx1 < nx + 24 else '0';
    ap2 <= '1' when my2 + 32 > VOFF and my2 < nyv and mx2 + 24 > nx and mx2 < nx + 24 else '0';
    ap3 <= '1' when my3 + 32 > VOFF and my3 < nyv and mx3 + 24 > nx and mx3 < nx + 24 else '0';
    quiere_disparar <= '1' when kami = '0' and (agotada = '0' or infinito > 0) and
                                (ap0 = '1' or ap1 = '1' or ap2 = '1' or ap3 = '1') else '0';

    ---- Jugador 2 (solo en multijugador): persigue las estrellas ----
    tx2 <= stx when sty >= VOFF + 20 and sty < Y_FONDO - 80 else 180;
    ty2 <= 300 when sty >= VOFF + 20 and sty < Y_FONDO - 80 else 380;

    b_der <= '1' when n2x + 6 < tx2 else '0';
    b_izq <= '1' when n2x > tx2 + 6 else '0';
    b_aba <= '1' when n2y + 6 < ty2 else '0';
    b_arr <= '1' when n2y > ty2 + 6 else '0';

    bm0 <= '1' when my0 + 32 > n2yv - 90 and my0 < n2yv + 20 and mx0 < n2x + 44 and mx0 + 44 > n2x else '0';
    bm1 <= '1' when my1 + 32 > n2yv - 90 and my1 < n2yv + 20 and mx1 < n2x + 44 and mx1 + 44 > n2x else '0';
    bm2 <= '1' when my2 + 32 > n2yv - 90 and my2 < n2yv + 20 and mx2 < n2x + 44 and mx2 + 44 > n2x else '0';
    bm3 <= '1' when my3 + 32 > n2yv - 90 and my3 < n2yv + 20 and mx3 < n2x + 44 and mx3 + 44 > n2x else '0';
    besquiva <= bm0 or bm1 or bm2 or bm3;
    besq_izq <= '1' when besquiva = '1' and n2x > 40 and
                         ((bm0 = '1' and mx0 >= n2x) or (bm1 = '1' and mx1 >= n2x) or
                          (bm2 = '1' and mx2 >= n2x) or (bm3 = '1' and mx3 >= n2x)) else
                '1' when besquiva = '1' and n2x >= X_MAX - 40 else '0';
    besq_der <= '1' when besquiva = '1' and besq_izq = '0' else '0';

    bp0 <= '1' when my0 + 32 > VOFF and my0 < n2yv and mx0 + 24 > n2x and mx0 < n2x + 24 else '0';
    bp1 <= '1' when my1 + 32 > VOFF and my1 < n2yv and mx1 + 24 > n2x and mx1 < n2x + 24 else '0';
    bp2 <= '1' when my2 + 32 > VOFF and my2 < n2yv and mx2 + 24 > n2x and mx2 < n2x + 24 else '0';
    bp3 <= '1' when my3 + 32 > VOFF and my3 < n2yv and mx3 + 24 > n2x and mx3 < n2x + 24 else '0';
    bquiere <= '1' when (agotada2 = '0' or infinito > 0) and
                        (bp0 = '1' or bp1 = '1' or bp2 = '1' or bp3 = '1') else '0';

    process(clk)
    begin
        if rising_edge(clk) then
            if fin_imagen = '1' then
                vidas_ant <= vidas;
                auto_esc  <= '0';

                if demo = '0' then
                    auto     <= (others => '0');
                    auto2    <= (others => '0');
                    cnt_port <= 0;
                    cnt_fin  <= 0;
                    cnt_h    <= 0;
                    demo_t   <= 0;
                    kami     <= '0';
                    visto_h  <= '0';

                elsif estado = E_PORTADA then
                    cnt_fin <= 0;
                    cnt_h   <= 0;
                    demo_t  <= 0;
                    kami    <= '0';
                    auto2   <= (others => '0');
                    if cnt_port < 255 then
                        cnt_port <= cnt_port + 1;
                    end if;
                    -- 3 s de portada al empezar la ronda; 1 s al volver del hangar
                    if (visto_h = '0' and cnt_port < 180) or (visto_h = '1' and cnt_port < 60) then
                        auto <= (others => '0');
                    elsif auto /= "00000" then
                        auto <= (others => '0');           -- soltar entre pulsaciones
                    elsif sel_menu < sel_obj then
                        auto <= "00010";                   -- abajo
                    elsif sel_menu > sel_obj then
                        auto <= "00001";                   -- arriba
                    else
                        auto <= "10000";                   -- entrar
                    end if;

                elsif estado = E_HANGAR then
                    visto_h  <= '1';
                    cnt_port <= 0;
                    if cnt_h < 511 then
                        cnt_h <= cnt_h + 1;
                    end if;
                    if cnt_h = 60 or cnt_h = 120 then
                        auto <= "01000";                   -- derecha: siguiente modelo
                    elsif cnt_h = 180 then
                        auto <= "00010";                   -- abajo: siguiente color
                    elsif cnt_h = 270 then
                        auto <= "10000";                   -- volver al menu
                    else
                        auto <= (others => '0');
                    end if;

                elsif estado = E_FIN then
                    cnt_port <= 0;
                    auto2    <= (others => '0');
                    if cnt_fin = 1 then
                        ronda_1j <= not ronda_1j;          -- alternar 1 y 2 jugadores
                    end if;
                    if cnt_fin < 150 then                  -- 2,5 s mostrando GAME OVER
                        cnt_fin <= cnt_fin + 1;
                        auto    <= (others => '0');
                    else
                        if auto(4) = '1' then auto <= "00000"; else auto <= "10000"; end if;
                    end if;

                else                                       -- E_JUEGO
                    cnt_port <= 0;
                    cnt_fin  <= 0;
                    cnt_h    <= 0;
                    visto_h  <= '0';                       -- la proxima ronda vuelve al hangar
                    if demo_t < 4095 then
                        demo_t <= demo_t + 1;
                    end if;
                    -- Pausa a los 8 s durante 2 s
                    if demo_t = 480 or demo_t = 600 then
                        auto_esc <= '1';
                    end if;
                    -- Choques a proposito a los 15 y 29 s, y desde los 43 s hasta el GAME OVER
                    if demo_t = 900 or demo_t = 1740 or demo_t >= 2580 then
                        kami <= '1';
                    elsif vidas /= vidas_ant then
                        kami <= '0';
                    end if;
                    -- Jugador 1: esquivar tiene prioridad sobre ir al objetivo
                    auto(0) <= a_arr and not esquiva;
                    auto(1) <= a_aba and not esquiva;
                    auto(2) <= esq_izq or (a_izq and not esquiva);
                    auto(3) <= esq_der or (a_der and not esquiva);
                    if quiere_disparar = '1' and (infinito > 0 or n_imagen(2 downto 0) = "000") then
                        auto(4) <= '1';                    -- con INFINITO, rafaga continua
                    else
                        auto(4) <= '0';
                    end if;
                    -- Jugador 2
                    auto2(0) <= b_arr and not besquiva;
                    auto2(1) <= b_aba and not besquiva;
                    auto2(2) <= besq_izq or (b_izq and not besquiva);
                    auto2(3) <= besq_der or (b_der and not besquiva);
                    if bquiere = '1' and (infinito > 0 or n_imagen(2 downto 0) = "100") then
                        auto2(4) <= '1';
                    else
                        auto2(4) <= '0';
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- 5. LOGICA DEL JUEGO (una vez por imagen, al acabar la zona visible)
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            juego_ini <= '0';
            suma_dec  <= '0';
            suma_uni  <= '0';
            sfx_req   <= '0';

            if fin_imagen = '1' then
                n_imagen <= n_imagen + 1;
                jp1_ant  <= jp1;
                jp2_ant  <= jp2;
                jm_ant   <= jm;
                esc_ant  <= esc;

                -- Coche fantastico (portada y hangar)
                if n_imagen(1 downto 0) = "00" then
                    if kdir = '0' then
                        if kpos = 15 then
                            kdir <= '1';  kpos <= 14;
                        else
                            kpos <= kpos + 1;
                        end if;
                    else
                        if kpos = 0 then
                            kdir <= '0';  kpos <= 1;
                        else
                            kpos <= kpos - 1;
                        end if;
                    end if;
                end if;

                -- Decorado de portada y hangar: meteoritos cruzando en diagonal
                if estado = E_PORTADA or estado = E_HANGAR then
                    scroll <= scroll + 1;
                    if mx0 >= H_VISIBLE then mx0 <= 0; else mx0 <= mx0 + 1; end if;
                    if mx1 >= H_VISIBLE then mx1 <= 0; else mx1 <= mx1 + 2; end if;
                    if mx2 >= H_VISIBLE then mx2 <= 0; else mx2 <= mx2 + 1; end if;
                    if mx3 >= H_VISIBLE then mx3 <= 0; else mx3 <= mx3 + 2; end if;
                    if my0 >= Y_FONDO then my0 <= 200; mx0 <= rx0; else my0 <= my0 + 2; end if;
                    if my1 >= Y_FONDO then my1 <= 200; mx1 <= rx1; else my1 <= my1 + 1; end if;
                    if my2 >= Y_FONDO then my2 <= 200; mx2 <= rx2; else my2 <= my2 + 3; end if;
                    if my3 >= Y_FONDO then my3 <= 200; mx3 <= rx3; else my3 <= my3 + 2; end if;
                end if;

                ---------------------------------------------------------------
                if estado = E_PORTADA then
                ---------------------------------------------------------------
                    -- El titulo cae desde arriba hasta su sitio
                    if ta_yv < TITULO_Y then
                        ta_yv <= ta_yv + 2;
                    end if;

                    -- Nave que despega desde abajo y vuelve a salir en otra x
                    if iyv <= 150 then
                        iyv <= 900;
                        ix  <= rx2;
                    else
                        iyv <= iyv - 5;
                    end if;

                    -- Menu: arriba / abajo recorre las 3 opciones
                    if pulsom(0) = '1' then
                        if sel_menu = 0 then sel_menu <= 2; else sel_menu <= sel_menu - 1; end if;
                        sfx_req <= '1';  sfx_dir <= SFX_MENU;
                    elsif pulsom(1) = '1' then
                        if sel_menu = 2 then sel_menu <= 0; else sel_menu <= sel_menu + 1; end if;
                        sfx_req <= '1';  sfx_dir <= SFX_MENU;
                    end if;

                    if pulsom(4) = '1' then
                        sfx_req <= '1';  sfx_dir <= SFX_OK;
                        if sel_menu = 2 then
                            estado <= E_HANGAR;
                            iyv    <= 900;
                        else
                            -- Empieza la partida (1 o 2 jugadores)
                            estado    <= E_JUEGO;
                            juego_ini <= '1';
                            pausa     <= '0';
                            if sel_menu = 1 then
                                multi <= '1';
                                nx    <= 384;            -- J1 a la derecha
                            else
                                multi <= '0';
                                nx    <= 304;            -- en el centro
                            end if;
                            ny  <= 400;
                            n2x <= 224;  n2y <= 400;     -- J2 a la izquierda
                            vidas     <= 3;
                            nivel     <= 0;
                            progreso  <= 0;
                            invul     <= 90;
                            invul2    <= 90;
                            cnt_seg   <= 0;
                            mun       <= mun_max;
                            mun2      <= mun_max;
                            agotada   <= '0';
                            agotada2  <= '0';
                            rec_cnt   <= 0;
                            rec2      <= 0;
                            b0a <= '0';  b1a <= '0';  b2a <= '0';  b3a <= '0';
                            b4a <= '0';  b5a <= '0';  b6a <= '0';  b7a <= '0';
                            if forma = 2 then
                                escudo  <= '1';
                                escudo2 <= '1';
                            else
                                escudo  <= '0';
                                escudo2 <= '0';
                            end if;
                            infinito <= 0;
                            turbo    <= 0;
                            mx0 <= 64;  my0 <= 0;
                            mx1 <= 400; my1 <= 100;
                            mx2 <= 200; my2 <= 0;
                            mx3 <= 520; my3 <= 0;
                            ext0 <= 0;  ext1 <= 0;  ext2 <= 0;  ext3 <= 0;
                            stx <= 300; sty <= 60;
                            cp_act   <= '0';
                            cp_timer <= 400;
                        end if;
                    end if;

                ---------------------------------------------------------------
                elsif estado = E_HANGAR then
                ---------------------------------------------------------------
                    iyv <= 900;
                    -- Izquierda / derecha: modelo
                    if pulsom(2) = '1' then
                        if forma = 0 then forma <= 2; else forma <= forma - 1; end if;
                        sfx_req <= '1';  sfx_dir <= SFX_MENU;
                    elsif pulsom(3) = '1' then
                        if forma = 2 then forma <= 0; else forma <= forma + 1; end if;
                        sfx_req <= '1';  sfx_dir <= SFX_MENU;
                    end if;
                    -- Arriba / abajo: color
                    if pulsom(0) = '1' then
                        if color = 0 then color <= 3; else color <= color - 1; end if;
                        sfx_req <= '1';  sfx_dir <= SFX_MENU;
                    elsif pulsom(1) = '1' then
                        if color = 3 then color <= 0; else color <= color + 1; end if;
                        sfx_req <= '1';  sfx_dir <= SFX_MENU;
                    end if;
                    -- Boton: volver al menu
                    if pulsom(4) = '1' then
                        estado <= E_PORTADA;
                        ta_yv  <= TITULO_Y;
                        sfx_req <= '1';  sfx_dir <= SFX_OK;
                    end if;

                ---------------------------------------------------------------
                elsif estado = E_JUEGO then
                ---------------------------------------------------------------
                    -- ESC: pausa / continuar
                    if pulso_esc = '1' then
                        pausa   <= not pausa;
                        sfx_req <= '1';  sfx_dir <= SFX_MENU;
                    end if;

                    if pausa = '0' then
                        scroll <= scroll + 2 + nivel;

                        -- Movimiento de la nave 1 (flechas)
                        if jp1(2) = '1' and jp1(3) = '0' then
                            if nx >= vel_n then nx <= nx - vel_n; else nx <= 0; end if;
                        elsif jp1(3) = '1' and jp1(2) = '0' then
                            if nx <= X_MAX - vel_n then nx <= nx + vel_n; else nx <= X_MAX; end if;
                        end if;
                        if jp1(0) = '1' and jp1(1) = '0' then
                            if ny >= vel_n then ny <= ny - vel_n; else ny <= 0; end if;
                        elsif jp1(1) = '1' and jp1(0) = '0' then
                            if ny <= Y_MAX - vel_n then ny <= ny + vel_n; else ny <= Y_MAX; end if;
                        end if;

                        -- Movimiento de la nave 2 (W A S D)
                        if multi = '1' then
                            if jp2(2) = '1' and jp2(3) = '0' then
                                if n2x >= vel_n then n2x <= n2x - vel_n; else n2x <= 0; end if;
                            elsif jp2(3) = '1' and jp2(2) = '0' then
                                if n2x <= X_MAX - vel_n then n2x <= n2x + vel_n; else n2x <= X_MAX; end if;
                            end if;
                            if jp2(0) = '1' and jp2(1) = '0' then
                                if n2y >= vel_n then n2y <= n2y - vel_n; else n2y <= 0; end if;
                            elsif jp2(1) = '1' and jp2(0) = '0' then
                                if n2y <= Y_MAX - vel_n then n2y <= n2y + vel_n; else n2y <= Y_MAX; end if;
                            end if;
                        end if;

                        -- Meteoritos (el 2 aparece en el nivel 1, el 3 en el nivel 2)
                        if my0 >= Y_FONDO then my0 <= ry; mx0 <= rx0; else my0 <= my0 + vel_met; end if;
                        if my1 >= Y_FONDO then my1 <= ry; mx1 <= rx1; else my1 <= my1 + vel_met + 1; end if;
                        if nivel >= 1 then
                            if my2 >= Y_FONDO then my2 <= ry; mx2 <= rx2; else my2 <= my2 + vel_met; end if;
                        end if;
                        if nivel >= 2 then
                            if my3 >= Y_FONDO then my3 <= ry; mx3 <= rx3; else my3 <= my3 + vel_met + 2; end if;
                        end if;

                        -- Estrella
                        if sty >= Y_FONDO then sty <= ry; stx <= rx3; else sty <= sty + 2; end if;

                        -- Capsula de comodin
                        if cp_act = '1' then
                            if cpy >= Y_FONDO then
                                cp_act <= '0';
                            else
                                cpy <= cpy + 2;
                            end if;
                        elsif cp_timer = 0 then
                            cp_act <= '1';
                            cpy    <= ry;
                            cpx    <= rx1;
                            if rnd(9 downto 8) = "01" then
                                cp_tipo <= 1;
                            elsif rnd(9 downto 8) = "10" then
                                cp_tipo <= 2;
                            else
                                cp_tipo <= 0;
                            end if;
                            cp_timer <= 420 + to_integer(unsigned(rnd(7 downto 0)));
                        else
                            cp_timer <= cp_timer - 1;
                        end if;

                        -- Tiempos de comodines y explosiones
                        if infinito > 0 then infinito <= infinito - 1; end if;
                        if turbo > 0 then turbo <= turbo - 1; end if;
                        if ext0 > 0 then ext0 <= ext0 - 1; end if;
                        if ext1 > 0 then ext1 <= ext1 - 1; end if;
                        if ext2 > 0 then ext2 <= ext2 - 1; end if;
                        if ext3 > 0 then ext3 <= ext3 - 1; end if;

                        -- Recarga: una bala cada 30 imagenes (0,5 s), cada jugador la suya
                        if mun < mun_max then
                            if rec_cnt = 29 then
                                rec_cnt <= 0;
                                mun <= mun + 1;
                                if mun + 1 = mun_max then
                                    agotada <= '0';          -- recargada del todo
                                end if;
                            else
                                rec_cnt <= rec_cnt + 1;
                            end if;
                        else
                            rec_cnt <= 0;
                            agotada <= '0';
                        end if;
                        if mun2 < mun_max then
                            if rec2 = 29 then
                                rec2 <= 0;
                                mun2 <= mun2 + 1;
                                if mun2 + 1 = mun_max then
                                    agotada2 <= '0';          -- recargada del todo
                                end if;
                            else
                                rec2 <= rec2 + 1;
                            end if;
                        else
                            rec2 <= 0;
                            agotada2 <= '0';
                        end if;

                        -- Las balas suben 10 px por imagen (0..3 jugador 1, 4..7 jugador 2)
                        if b0a = '1' then if b0y < VOFF then b0a <= '0'; else b0y <= b0y - 10; end if; end if;
                        if b1a = '1' then if b1y < VOFF then b1a <= '0'; else b1y <= b1y - 10; end if; end if;
                        if b2a = '1' then if b2y < VOFF then b2a <= '0'; else b2y <= b2y - 10; end if; end if;
                        if b3a = '1' then if b3y < VOFF then b3a <= '0'; else b3y <= b3y - 10; end if; end if;
                        if b4a = '1' then if b4y < VOFF then b4a <= '0'; else b4y <= b4y - 10; end if; end if;
                        if b5a = '1' then if b5y < VOFF then b5a <= '0'; else b5y <= b5y - 10; end if; end if;
                        if b6a = '1' then if b6y < VOFF then b6a <= '0'; else b6y <= b6y - 10; end if; end if;
                        if b7a = '1' then if b7y < VOFF then b7a <= '0'; else b7y <= b7y - 10; end if; end if;

                        -- Disparo del jugador 1 (L): pulsacion, o rafaga si hay INFINITO
                        if pulso1(4) = '1' or (infinito > 0 and jp1(4) = '1' and n_imagen(2 downto 0) = "000") then
                            if infinito > 0 or (agotada = '0' and mun > 0) then
                                if b0a = '0' or b1a = '0' or b2a = '0' or b3a = '0' then
                                    if b0a = '0' then
                                        b0a <= '1';  b0x <= nx + 14;  b0y <= nyv - 4;
                                    elsif b1a = '0' then
                                        b1a <= '1';  b1x <= nx + 14;  b1y <= nyv - 4;
                                    elsif b2a = '0' then
                                        b2a <= '1';  b2x <= nx + 14;  b2y <= nyv - 4;
                                    else
                                        b3a <= '1';  b3x <= nx + 14;  b3y <= nyv - 4;
                                    end if;
                                    sfx_req <= '1';  sfx_dir <= SFX_DISPARO;
                                    if infinito = 0 then
                                        mun <= mun - 1;
                                        if mun = 1 then
                                            agotada <= '1';          -- se acaba la municion
                                        end if;
                                    end if;
                                end if;
                            else
                                sfx_req <= '1';  sfx_dir <= SFX_VACIO;   -- clic: sin municion
                            end if;
                        end if;

                        -- Disparo del jugador 2 (B)
                        if multi = '1' then
                            if pulso2(4) = '1' or (infinito > 0 and jp2(4) = '1' and n_imagen(2 downto 0) = "100") then
                                if infinito > 0 or (agotada2 = '0' and mun2 > 0) then
                                    if b4a = '0' or b5a = '0' or b6a = '0' or b7a = '0' then
                                        if b4a = '0' then
                                            b4a <= '1';  b4x <= n2x + 14;  b4y <= n2yv - 4;
                                        elsif b5a = '0' then
                                            b5a <= '1';  b5x <= n2x + 14;  b5y <= n2yv - 4;
                                        elsif b6a = '0' then
                                            b6a <= '1';  b6x <= n2x + 14;  b6y <= n2yv - 4;
                                        else
                                            b7a <= '1';  b7x <= n2x + 14;  b7y <= n2yv - 4;
                                        end if;
                                        sfx_req <= '1';  sfx_dir <= SFX_DISPARO;
                                        if infinito = 0 then
                                            mun2 <= mun2 - 1;
                                            if mun2 = 1 then
                                                agotada2 <= '1';          -- se acaba la municion
                                            end if;
                                        end if;
                                    end if;
                                else
                                    sfx_req <= '1';  sfx_dir <= SFX_VACIO;   -- clic: sin municion
                                end if;
                            end if;
                        end if;

                        -- Balas contra meteoritos
                        if b0a = '1' and b0x + 4 > mx0 + 2 and b0x < mx0 + 30 and b0y + 12 > my0 + 2 and b0y < my0 + 30 then
                            b0a  <= '0';
                            ext0 <= 16;  exx0 <= mx0;  exy0 <= my0;
                            my0  <= ry;  mx0  <= rx0;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b0a = '1' and b0x + 4 > mx1 + 2 and b0x < mx1 + 30 and b0y + 12 > my1 + 2 and b0y < my1 + 30 then
                            b0a  <= '0';
                            ext1 <= 16;  exx1 <= mx1;  exy1 <= my1;
                            my1  <= ry;  mx1  <= rx1;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b0a = '1' and b0x + 4 > mx2 + 2 and b0x < mx2 + 30 and b0y + 12 > my2 + 2 and b0y < my2 + 30 then
                            b0a  <= '0';
                            ext2 <= 16;  exx2 <= mx2;  exy2 <= my2;
                            my2  <= ry;  mx2  <= rx2;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b0a = '1' and b0x + 4 > mx3 + 2 and b0x < mx3 + 30 and b0y + 12 > my3 + 2 and b0y < my3 + 30 then
                            b0a  <= '0';
                            ext3 <= 16;  exx3 <= mx3;  exy3 <= my3;
                            my3  <= ry;  mx3  <= rx3;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        end if;
                        if b1a = '1' and b1x + 4 > mx0 + 2 and b1x < mx0 + 30 and b1y + 12 > my0 + 2 and b1y < my0 + 30 then
                            b1a  <= '0';
                            ext0 <= 16;  exx0 <= mx0;  exy0 <= my0;
                            my0  <= ry;  mx0  <= rx0;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b1a = '1' and b1x + 4 > mx1 + 2 and b1x < mx1 + 30 and b1y + 12 > my1 + 2 and b1y < my1 + 30 then
                            b1a  <= '0';
                            ext1 <= 16;  exx1 <= mx1;  exy1 <= my1;
                            my1  <= ry;  mx1  <= rx1;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b1a = '1' and b1x + 4 > mx2 + 2 and b1x < mx2 + 30 and b1y + 12 > my2 + 2 and b1y < my2 + 30 then
                            b1a  <= '0';
                            ext2 <= 16;  exx2 <= mx2;  exy2 <= my2;
                            my2  <= ry;  mx2  <= rx2;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b1a = '1' and b1x + 4 > mx3 + 2 and b1x < mx3 + 30 and b1y + 12 > my3 + 2 and b1y < my3 + 30 then
                            b1a  <= '0';
                            ext3 <= 16;  exx3 <= mx3;  exy3 <= my3;
                            my3  <= ry;  mx3  <= rx3;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        end if;
                        if b2a = '1' and b2x + 4 > mx0 + 2 and b2x < mx0 + 30 and b2y + 12 > my0 + 2 and b2y < my0 + 30 then
                            b2a  <= '0';
                            ext0 <= 16;  exx0 <= mx0;  exy0 <= my0;
                            my0  <= ry;  mx0  <= rx0;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b2a = '1' and b2x + 4 > mx1 + 2 and b2x < mx1 + 30 and b2y + 12 > my1 + 2 and b2y < my1 + 30 then
                            b2a  <= '0';
                            ext1 <= 16;  exx1 <= mx1;  exy1 <= my1;
                            my1  <= ry;  mx1  <= rx1;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b2a = '1' and b2x + 4 > mx2 + 2 and b2x < mx2 + 30 and b2y + 12 > my2 + 2 and b2y < my2 + 30 then
                            b2a  <= '0';
                            ext2 <= 16;  exx2 <= mx2;  exy2 <= my2;
                            my2  <= ry;  mx2  <= rx2;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b2a = '1' and b2x + 4 > mx3 + 2 and b2x < mx3 + 30 and b2y + 12 > my3 + 2 and b2y < my3 + 30 then
                            b2a  <= '0';
                            ext3 <= 16;  exx3 <= mx3;  exy3 <= my3;
                            my3  <= ry;  mx3  <= rx3;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        end if;
                        if b3a = '1' and b3x + 4 > mx0 + 2 and b3x < mx0 + 30 and b3y + 12 > my0 + 2 and b3y < my0 + 30 then
                            b3a  <= '0';
                            ext0 <= 16;  exx0 <= mx0;  exy0 <= my0;
                            my0  <= ry;  mx0  <= rx0;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b3a = '1' and b3x + 4 > mx1 + 2 and b3x < mx1 + 30 and b3y + 12 > my1 + 2 and b3y < my1 + 30 then
                            b3a  <= '0';
                            ext1 <= 16;  exx1 <= mx1;  exy1 <= my1;
                            my1  <= ry;  mx1  <= rx1;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b3a = '1' and b3x + 4 > mx2 + 2 and b3x < mx2 + 30 and b3y + 12 > my2 + 2 and b3y < my2 + 30 then
                            b3a  <= '0';
                            ext2 <= 16;  exx2 <= mx2;  exy2 <= my2;
                            my2  <= ry;  mx2  <= rx2;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b3a = '1' and b3x + 4 > mx3 + 2 and b3x < mx3 + 30 and b3y + 12 > my3 + 2 and b3y < my3 + 30 then
                            b3a  <= '0';
                            ext3 <= 16;  exx3 <= mx3;  exy3 <= my3;
                            my3  <= ry;  mx3  <= rx3;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        end if;
                        if b4a = '1' and b4x + 4 > mx0 + 2 and b4x < mx0 + 30 and b4y + 12 > my0 + 2 and b4y < my0 + 30 then
                            b4a  <= '0';
                            ext0 <= 16;  exx0 <= mx0;  exy0 <= my0;
                            my0  <= ry;  mx0  <= rx0;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b4a = '1' and b4x + 4 > mx1 + 2 and b4x < mx1 + 30 and b4y + 12 > my1 + 2 and b4y < my1 + 30 then
                            b4a  <= '0';
                            ext1 <= 16;  exx1 <= mx1;  exy1 <= my1;
                            my1  <= ry;  mx1  <= rx1;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b4a = '1' and b4x + 4 > mx2 + 2 and b4x < mx2 + 30 and b4y + 12 > my2 + 2 and b4y < my2 + 30 then
                            b4a  <= '0';
                            ext2 <= 16;  exx2 <= mx2;  exy2 <= my2;
                            my2  <= ry;  mx2  <= rx2;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b4a = '1' and b4x + 4 > mx3 + 2 and b4x < mx3 + 30 and b4y + 12 > my3 + 2 and b4y < my3 + 30 then
                            b4a  <= '0';
                            ext3 <= 16;  exx3 <= mx3;  exy3 <= my3;
                            my3  <= ry;  mx3  <= rx3;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        end if;
                        if b5a = '1' and b5x + 4 > mx0 + 2 and b5x < mx0 + 30 and b5y + 12 > my0 + 2 and b5y < my0 + 30 then
                            b5a  <= '0';
                            ext0 <= 16;  exx0 <= mx0;  exy0 <= my0;
                            my0  <= ry;  mx0  <= rx0;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b5a = '1' and b5x + 4 > mx1 + 2 and b5x < mx1 + 30 and b5y + 12 > my1 + 2 and b5y < my1 + 30 then
                            b5a  <= '0';
                            ext1 <= 16;  exx1 <= mx1;  exy1 <= my1;
                            my1  <= ry;  mx1  <= rx1;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b5a = '1' and b5x + 4 > mx2 + 2 and b5x < mx2 + 30 and b5y + 12 > my2 + 2 and b5y < my2 + 30 then
                            b5a  <= '0';
                            ext2 <= 16;  exx2 <= mx2;  exy2 <= my2;
                            my2  <= ry;  mx2  <= rx2;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b5a = '1' and b5x + 4 > mx3 + 2 and b5x < mx3 + 30 and b5y + 12 > my3 + 2 and b5y < my3 + 30 then
                            b5a  <= '0';
                            ext3 <= 16;  exx3 <= mx3;  exy3 <= my3;
                            my3  <= ry;  mx3  <= rx3;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        end if;
                        if b6a = '1' and b6x + 4 > mx0 + 2 and b6x < mx0 + 30 and b6y + 12 > my0 + 2 and b6y < my0 + 30 then
                            b6a  <= '0';
                            ext0 <= 16;  exx0 <= mx0;  exy0 <= my0;
                            my0  <= ry;  mx0  <= rx0;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b6a = '1' and b6x + 4 > mx1 + 2 and b6x < mx1 + 30 and b6y + 12 > my1 + 2 and b6y < my1 + 30 then
                            b6a  <= '0';
                            ext1 <= 16;  exx1 <= mx1;  exy1 <= my1;
                            my1  <= ry;  mx1  <= rx1;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b6a = '1' and b6x + 4 > mx2 + 2 and b6x < mx2 + 30 and b6y + 12 > my2 + 2 and b6y < my2 + 30 then
                            b6a  <= '0';
                            ext2 <= 16;  exx2 <= mx2;  exy2 <= my2;
                            my2  <= ry;  mx2  <= rx2;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b6a = '1' and b6x + 4 > mx3 + 2 and b6x < mx3 + 30 and b6y + 12 > my3 + 2 and b6y < my3 + 30 then
                            b6a  <= '0';
                            ext3 <= 16;  exx3 <= mx3;  exy3 <= my3;
                            my3  <= ry;  mx3  <= rx3;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        end if;
                        if b7a = '1' and b7x + 4 > mx0 + 2 and b7x < mx0 + 30 and b7y + 12 > my0 + 2 and b7y < my0 + 30 then
                            b7a  <= '0';
                            ext0 <= 16;  exx0 <= mx0;  exy0 <= my0;
                            my0  <= ry;  mx0  <= rx0;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b7a = '1' and b7x + 4 > mx1 + 2 and b7x < mx1 + 30 and b7y + 12 > my1 + 2 and b7y < my1 + 30 then
                            b7a  <= '0';
                            ext1 <= 16;  exx1 <= mx1;  exy1 <= my1;
                            my1  <= ry;  mx1  <= rx1;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b7a = '1' and b7x + 4 > mx2 + 2 and b7x < mx2 + 30 and b7y + 12 > my2 + 2 and b7y < my2 + 30 then
                            b7a  <= '0';
                            ext2 <= 16;  exx2 <= mx2;  exy2 <= my2;
                            my2  <= ry;  mx2  <= rx2;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        elsif b7a = '1' and b7x + 4 > mx3 + 2 and b7x < mx3 + 30 and b7y + 12 > my3 + 2 and b7y < my3 + 30 then
                            b7a  <= '0';
                            ext3 <= 16;  exx3 <= mx3;  exy3 <= my3;
                            my3  <= ry;  mx3  <= rx3;
                            suma_dec <= '1';
                            sfx_req <= '1';  sfx_dir <= SFX_EXPLOSION;
                        end if;

                        -- Recoger la estrella (cualquiera de las dos naves)
                        if (nx + 28 > stx and stx + 28 > nx and nyv + 28 > sty and sty + 28 > nyv) or
                           (multi = '1' and n2x + 28 > stx and stx + 28 > n2x and n2yv + 28 > sty and sty + 28 > n2yv) then
                            suma_dec <= '1';
                            sty <= ry;  stx <= rx2;
                            sfx_req <= '1';  sfx_dir <= SFX_ESTRELLA;
                            if progreso = 9 then
                                progreso <= 0;
                                if nivel < 7 then
                                    nivel <= nivel + 1;
                                end if;
                                sfx_dir <= SFX_NIVEL;
                            else
                                progreso <= progreso + 1;
                            end if;
                        end if;

                        -- Recoger la capsula: el comodin es para el equipo
                        if cp_act = '1' and ((nx + 28 > cpx and cpx + 28 > nx and nyv + 28 > cpy and cpy + 28 > nyv) or
                           (multi = '1' and n2x + 28 > cpx and cpx + 28 > n2x and n2yv + 28 > cpy and cpy + 28 > n2yv)) then
                            cp_act <= '0';
                            sfx_req <= '1';  sfx_dir <= SFX_PODER;
                            if cp_tipo = 1 then
                                infinito <= TIEMPO_COMODIN;
                            elsif cp_tipo = 2 then
                                turbo <= TIEMPO_COMODIN;
                            else
                                escudo  <= '1';
                                escudo2 <= '1';
                            end if;
                        end if;

                        -- Choques con meteoritos
                        if invul > 0 then invul <= invul - 1; end if;
                        if invul2 > 0 then invul2 <= invul2 - 1; end if;

                        -- El meteorito que golpea a una nave explota
                        if (hit1 = '1' and c1_0 = '1') or (hit2 = '1' and c2_0 = '1') then
                            ext0 <= 16;  exx0 <= mx0;  exy0 <= my0;  my0 <= ry;  mx0 <= rx0;
                        end if;
                        if (hit1 = '1' and c1_1 = '1') or (hit2 = '1' and c2_1 = '1') then
                            ext1 <= 16;  exx1 <= mx1;  exy1 <= my1;  my1 <= ry;  mx1 <= rx1;
                        end if;
                        if (hit1 = '1' and c1_2 = '1') or (hit2 = '1' and c2_2 = '1') then
                            ext2 <= 16;  exx2 <= mx2;  exy2 <= my2;  my2 <= ry;  mx2 <= rx2;
                        end if;
                        if (hit1 = '1' and c1_3 = '1') or (hit2 = '1' and c2_3 = '1') then
                            ext3 <= 16;  exx3 <= mx3;  exy3 <= my3;  my3 <= ry;  mx3 <= rx3;
                        end if;

                        -- Cada nave pierde su escudo o queda tocada
                        if hit1 = '1' then
                            if escudo = '1' then
                                escudo  <= '0';
                                invul   <= 60;
                                sfx_req <= '1';  sfx_dir <= SFX_ESCUDO;
                            else
                                invul   <= 120;
                            end if;
                        end if;
                        if hit2 = '1' then
                            if escudo2 = '1' then
                                escudo2 <= '0';
                                invul2  <= 60;
                                sfx_req <= '1';  sfx_dir <= SFX_ESCUDO;
                            else
                                invul2  <= 120;
                            end if;
                        end if;

                        -- Vidas del equipo: cada nave tocada sin escudo resta una
                        if lose1 = '1' or lose2 = '1' then
                            sfx_req <= '1';  sfx_dir <= SFX_CHOQUE;
                            if vidas = 1 or (lose1 = '1' and lose2 = '1' and vidas = 2) then
                                vidas   <= 0;
                                estado  <= E_FIN;
                                espera  <= 0;
                                ta_yv   <= TITULO_Y;
                                sfx_dir <= SFX_FIN;
                                if (d3 & d2 & d1 & d0) > record_p then
                                    nuevo_rec <= '1';
                                else
                                    nuevo_rec <= '0';
                                end if;
                            elsif lose1 = '1' and lose2 = '1' then
                                vidas <= vidas - 2;
                            else
                                vidas <= vidas - 1;
                            end if;
                        end if;

                        -- Un punto por segundo vivo
                        if cnt_seg = 59 then
                            cnt_seg  <= 0;
                            suma_uni <= '1';
                        else
                            cnt_seg <= cnt_seg + 1;
                        end if;
                    end if;

                ---------------------------------------------------------------
                else   -- E_FIN
                ---------------------------------------------------------------
                    scroll <= scroll + 1;
                    if espera < 63 then
                        espera <= espera + 1;              -- 1 s antes de aceptar el boton
                    elsif pulsom(4) = '1' then
                        estado   <= E_PORTADA;
                        ta_yv    <= TITULO_Y - 104;        -- el titulo vuelve a caer
                        sel_menu <= 0;
                        iyv      <= 900;
                        sfx_req  <= '1';  sfx_dir <= SFX_OK;
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- 6. MARCADOR EN BCD Y RECORD
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            suma_uni_d <= suma_uni;

            if juego_ini = '1' then
                d0 <= (others => '0'); d1 <= (others => '0');
                d2 <= (others => '0'); d3 <= (others => '0');

            elsif suma_dec = '1' then                    -- +10
                if d1 = 9 then
                    d1 <= (others => '0');
                    if d2 = 9 then
                        d2 <= (others => '0');
                        if d3 /= 9 then
                            d3 <= d3 + 1;
                        end if;
                    else
                        d2 <= d2 + 1;
                    end if;
                else
                    d1 <= d1 + 1;
                end if;

            elsif suma_uni_d = '1' then                  -- +1
                if d0 = 9 then
                    d0 <= (others => '0');
                    if d1 = 9 then
                        d1 <= (others => '0');
                        if d2 = 9 then
                            d2 <= (others => '0');
                            if d3 /= 9 then
                                d3 <= d3 + 1;
                            end if;
                        else
                            d2 <= d2 + 1;
                        end if;
                    else
                        d1 <= d1 + 1;
                    end if;
                else
                    d0 <= d0 + 1;
                end if;
            end if;

            -- En BCD, comparar las 4 cifras como binario da el mismo orden
            if estado = E_FIN and (d3 & d2 & d1 & d0) > record_p then
                record_p <= d3 & d2 & d1 & d0;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- 7. SONIDO
    --    Dos secuenciadores (efectos y musica) recorren la tabla de notas una
    --    vez por imagen. Los efectos tienen prioridad sobre la musica.
    --    Un contador genera la onda cuadrada de la nota que suena.
    ---------------------------------------------------------------------------
    -- Musica: tema del menu en portada y hangar, tema de la partida en el
    -- juego (sin musica en GAME OVER, ahi suena su propia melodia).
    mus_on   <= '0' when estado = E_FIN or (estado = E_JUEGO and pausa = '1') else '1';   -- en pausa se calla
    mus_tema <= '1' when estado = E_JUEGO else '0';
    mus_ini  <= MUSICA_JUEGO when mus_tema = '1' else MUSICA_MENU;

    -- Tempo: en el menu fijo; en la partida sube con el nivel
    -- (nivel 0 = 8, nivel 7 = 15: casi el doble de rapido)
    tempo <= 8 + nivel when estado = E_JUEGO else 8;

    -- Cada imagen se suma el tempo a un acumulador; cada 8 es un paso de musica
    process(tempo_acc, tempo)
    begin
        if tempo_acc + tempo >= 16 then
            pasos <= 2;
        elsif tempo_acc + tempo >= 8 then
            pasos <= 1;
        else
            pasos <= 0;
        end if;
    end process;

    process(clk)
    begin
        if rising_edge(clk) then
            -- Efectos
            if sfx_req = '1' then
                sfx_ptr <= sfx_dir;
                sfx_cnt <= SEC_DUR(sfx_dir);
                sfx_act <= '1';
            elsif fin_imagen = '1' and sfx_act = '1' then
                if sfx_cnt <= 1 then
                    if SEC_NOTA(sfx_ptr + 1) = 31 then
                        sfx_act <= '0';                   -- fin del efecto
                    else
                        sfx_ptr <= sfx_ptr + 1;
                        sfx_cnt <= SEC_DUR(sfx_ptr + 1);
                    end if;
                else
                    sfx_cnt <= sfx_cnt - 1;
                end if;
            end if;

            -- Musica (en bucle). Al cambiar de tema empieza desde el principio.
            if fin_imagen = '1' then
                mus_tema_ant <= mus_tema;
                if mus_tema /= mus_tema_ant then
                    mus_ptr   <= mus_ini;
                    mus_cnt   <= SEC_DUR(mus_ini);
                    tempo_acc <= 0;
                elsif mus_on = '1' then
                    tempo_acc <= tempo_acc + tempo - 8 * pasos;
                    if pasos > 0 then
                        if mus_cnt <= pasos then
                            if SEC_NOTA(mus_ptr + 1) = 31 then
                                mus_ptr <= mus_ini;       -- vuelve a empezar
                                mus_cnt <= SEC_DUR(mus_ini);
                            else
                                mus_ptr <= mus_ptr + 1;
                                mus_cnt <= SEC_DUR(mus_ptr + 1);
                            end if;
                        else
                            mus_cnt <= mus_cnt - pasos;
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    process(sfx_act, sfx_ptr, mus_on, mus_ptr)
    begin
        if sfx_act = '1' then
            nota_act <= SEC_NOTA(sfx_ptr);
        elsif mus_on = '1' then
            nota_act <= SEC_NOTA(mus_ptr);
        else
            nota_act <= 0;
        end if;
    end process;

    -- Onda cuadrada: cambia de nivel cada "semiperiodo" ciclos
    process(clk)
    begin
        if rising_edge(clk) then
            if nota_act = 30 then
                semip <= 1500 + to_integer(unsigned(lfsr(12 downto 0)));   -- ruido
            elsif nota_act = 31 then
                semip <= 0;
            else
                semip <= SEMI(nota_act);
            end if;

            if semip = 0 then
                ton_cnt <= 0;
                ton_out <= '0';                           -- silencio: salida a 0
            elsif ton_cnt >= semip - 1 then
                ton_cnt <= 0;
                ton_out <= not ton_out;
            else
                ton_cnt <= ton_cnt + 1;
            end if;
        end if;
    end process;

    buzzer <= ton_out and not silencio;

    ---------------------------------------------------------------------------
    -- 8. DISPLAY DE 7 SEGMENTOS
    ---------------------------------------------------------------------------
    process(estado, record_p, d3, d2, d1, d0)
    begin
        if estado = E_PORTADA or estado = E_HANGAR then
            mostrar <= record_p;
        else
            mostrar <= d3 & d2 & d1 & d0;
        end if;
    end process;

    process(clk)
    begin
        if rising_edge(clk) then
            if cnt_ref = 99_999 then
                cnt_ref <= (others => '0');
                dsel    <= dsel + 1;
            else
                cnt_ref <= cnt_ref + 1;
            end if;
        end if;
    end process;

    process(dsel, mostrar)
    begin
        if dsel = "11" then
            digito <= mostrar(15 downto 12);
        elsif dsel = "10" then
            digito <= mostrar(11 downto 8);
        elsif dsel = "01" then
            digito <= mostrar(7 downto 4);
        else
            digito <= mostrar(3 downto 0);
        end if;
    end process;

    process(clk)
    begin
        if rising_edge(clk) then
            if dsel = "11" then
                an <= "0111";
            elsif dsel = "10" then
                an <= "1011";
            elsif dsel = "01" then
                an <= "1101";
            else
                an <= "1110";
            end if;

            if    digito = 0 then seg <= "1000000";
            elsif digito = 1 then seg <= "1111001";
            elsif digito = 2 then seg <= "0100100";
            elsif digito = 3 then seg <= "0110000";
            elsif digito = 4 then seg <= "0011001";
            elsif digito = 5 then seg <= "0010010";
            elsif digito = 6 then seg <= "0000010";
            elsif digito = 7 then seg <= "1111000";
            elsif digito = 8 then seg <= "0000000";
            elsif digito = 9 then seg <= "0010000";
            else                  seg <= "0111111";
            end if;
        end if;
    end process;

    dp <= '1';

    ---------------------------------------------------------------------------
    -- 9. LEDS
    ---------------------------------------------------------------------------
    process(estado, kpos, vidas, nivel, progreso)
    begin
        led <= (others => '0');
        if estado = E_PORTADA or estado = E_HANGAR then
            led(kpos) <= '1';
        else
            if vidas = 3 then
                led(15 downto 13) <= "111";
            elsif vidas = 2 then
                led(15 downto 13) <= "011";
            elsif vidas = 1 then
                led(15 downto 13) <= "001";
            end if;
            led(12 downto 10) <= std_logic_vector(to_unsigned(nivel, 3));
            if    progreso = 1 then led(9 downto 0) <= "0000000001";
            elsif progreso = 2 then led(9 downto 0) <= "0000000011";
            elsif progreso = 3 then led(9 downto 0) <= "0000000111";
            elsif progreso = 4 then led(9 downto 0) <= "0000001111";
            elsif progreso = 5 then led(9 downto 0) <= "0000011111";
            elsif progreso = 6 then led(9 downto 0) <= "0000111111";
            elsif progreso = 7 then led(9 downto 0) <= "0001111111";
            elsif progreso = 8 then led(9 downto 0) <= "0011111111";
            elsif progreso = 9 then led(9 downto 0) <= "0111111111";
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- 10. GENERADOR DE IMAGEN (pipeline de 4 etapas)
    ---------------------------------------------------------------------------
    syu  <= v_cnt - scroll;
    hash <= h_cnt(6 downto 3) xor syu(9 downto 6) xor (syu(5 downto 3) & h_cnt(9));

    -- ETAPA 1: en que objeto cae el pixel y en que posicion de su sprite
    process(clk)
    begin
        if rising_edge(clk) then
            if x >= H_SYNC_INI and x < H_SYNC_FIN then s1_hs <= '0'; else s1_hs <= '1'; end if;
            if y >= V_SYNC_INI and y < V_SYNC_FIN then s1_vs <= '0'; else s1_vs <= '1'; end if;
            if x < H_VISIBLE and y < V_VISIBLE then s1_vis <= '1'; else s1_vis <= '0'; end if;
            s1_grad <= std_logic_vector(v_cnt(8 downto 7));

            -- Estrellas del fondo
            if h_cnt(2 downto 0) = "000" and syu(2 downto 0) = "000" and hash = "1010" then
                s1_fondo <= '1';
            else
                s1_fondo <= '0';
            end if;
            s1_brillo <= h_cnt(7) xor syu(8);

            -- Nave (la del jugador o la que despega en la portada)
            if (estado = E_JUEGO or estado = E_PORTADA) and x >= shx and x < shx + TAM and vy >= shy and vy < shy + TAM then
                s1_n_in <= '1';
                s1_n_f  <= (vy - shy) / 2;
                s1_n_c  <= (x - shx) / 2;
            else
                s1_n_in <= '0';
                s1_n_f  <= 0;
                s1_n_c  <= 0;
            end if;

            -- Llama del motor
            if (estado = E_JUEGO or estado = E_PORTADA) and x >= shx + 12 and x < shx + 20 and vy >= shy + 28 and
               (vy < shy + 34 or (n_imagen(2) = '1' and vy < shy + 40)) then
                s1_llama <= '1';
            else
                s1_llama <= '0';
            end if;

            -- Nave grande del hangar (escala 4)
            if estado = E_HANGAR and x >= PV_X and x < PV_X + 64 and y >= PV_Y and y < PV_Y + 64 then
                s1_p_in <= '1';
                s1_p_f  <= (y - PV_Y) / 4;
                s1_p_c  <= (x - PV_X) / 4;
            else
                s1_p_in <= '0';
                s1_p_f  <= 0;
                s1_p_c  <= 0;
            end if;

            -- Escudo: aro de 48x48 centrado en la nave
            if estado = E_JUEGO and x + 8 >= nx and x < nx + 40 and vy + 8 >= nyv and vy < nyv + 40 then
                s1_sh_in <= '1';
                s1_sh_f  <= (vy + 8 - nyv) / 2;
                s1_sh_c  <= (x + 8 - nx) / 2;
            else
                s1_sh_in <= '0';
                s1_sh_f  <= 0;
                s1_sh_c  <= 0;
            end if;

            -- Nave del jugador 2
            if estado = E_JUEGO and multi = '1' and x >= n2x and x < n2x + TAM and vy >= n2yv and vy < n2yv + TAM then
                s1_n2_in <= '1';
                s1_n2_f  <= (vy - n2yv) / 2;
                s1_n2_c  <= (x - n2x) / 2;
            else
                s1_n2_in <= '0';
                s1_n2_f  <= 0;
                s1_n2_c  <= 0;
            end if;

            -- Llama del motor de la nave 2
            if estado = E_JUEGO and multi = '1' and x >= n2x + 12 and x < n2x + 20 and vy >= n2yv + 28 and
               (vy < n2yv + 34 or (n_imagen(2) = '1' and vy < n2yv + 40)) then
                s1_llama2 <= '1';
            else
                s1_llama2 <= '0';
            end if;

            -- Escudo de la nave 2
            if estado = E_JUEGO and multi = '1' and x + 8 >= n2x and x < n2x + 40 and vy + 8 >= n2yv and vy < n2yv + 40 then
                s1_sh2_in <= '1';
                s1_sh2_f  <= (vy + 8 - n2yv) / 2;
                s1_sh2_c  <= (x + 8 - n2x) / 2;
            else
                s1_sh2_in <= '0';
                s1_sh2_f  <= 0;
                s1_sh2_c  <= 0;
            end if;

            -- Meteorito 0
            if estado /= E_FIN and x >= mx0 and x < mx0 + TAM and vy >= my0 and vy < my0 + TAM then
                s1_m0_in <= '1';
                s1_m0_f  <= (vy - my0) / 2;
                s1_m0_c  <= (x - mx0) / 2;
            else
                s1_m0_in <= '0';
                s1_m0_f  <= 0;
                s1_m0_c  <= 0;
            end if;

            -- Meteorito 1
            if estado /= E_FIN and x >= mx1 and x < mx1 + TAM and vy >= my1 and vy < my1 + TAM then
                s1_m1_in <= '1';
                s1_m1_f  <= (vy - my1) / 2;
                s1_m1_c  <= (x - mx1) / 2;
            else
                s1_m1_in <= '0';
                s1_m1_f  <= 0;
                s1_m1_c  <= 0;
            end if;

            -- Meteorito 2
            if estado /= E_FIN and x >= mx2 and x < mx2 + TAM and vy >= my2 and vy < my2 + TAM then
                s1_m2_in <= '1';
                s1_m2_f  <= (vy - my2) / 2;
                s1_m2_c  <= (x - mx2) / 2;
            else
                s1_m2_in <= '0';
                s1_m2_f  <= 0;
                s1_m2_c  <= 0;
            end if;

            -- Meteorito 3
            if estado /= E_FIN and x >= mx3 and x < mx3 + TAM and vy >= my3 and vy < my3 + TAM then
                s1_m3_in <= '1';
                s1_m3_f  <= (vy - my3) / 2;
                s1_m3_c  <= (x - mx3) / 2;
            else
                s1_m3_in <= '0';
                s1_m3_f  <= 0;
                s1_m3_c  <= 0;
            end if;

            -- Explosion 0
            if estado = E_JUEGO and ext0 > 0 and x >= exx0 and x < exx0 + TAM and vy >= exy0 and vy < exy0 + TAM then
                s1_x0_in <= '1';
                s1_x0_f  <= (vy - exy0) / 2;
                s1_x0_c  <= (x - exx0) / 2;
            else
                s1_x0_in <= '0';
                s1_x0_f  <= 0;
                s1_x0_c  <= 0;
            end if;

            -- Explosion 1
            if estado = E_JUEGO and ext1 > 0 and x >= exx1 and x < exx1 + TAM and vy >= exy1 and vy < exy1 + TAM then
                s1_x1_in <= '1';
                s1_x1_f  <= (vy - exy1) / 2;
                s1_x1_c  <= (x - exx1) / 2;
            else
                s1_x1_in <= '0';
                s1_x1_f  <= 0;
                s1_x1_c  <= 0;
            end if;

            -- Explosion 2
            if estado = E_JUEGO and ext2 > 0 and x >= exx2 and x < exx2 + TAM and vy >= exy2 and vy < exy2 + TAM then
                s1_x2_in <= '1';
                s1_x2_f  <= (vy - exy2) / 2;
                s1_x2_c  <= (x - exx2) / 2;
            else
                s1_x2_in <= '0';
                s1_x2_f  <= 0;
                s1_x2_c  <= 0;
            end if;

            -- Explosion 3
            if estado = E_JUEGO and ext3 > 0 and x >= exx3 and x < exx3 + TAM and vy >= exy3 and vy < exy3 + TAM then
                s1_x3_in <= '1';
                s1_x3_f  <= (vy - exy3) / 2;
                s1_x3_c  <= (x - exx3) / 2;
            else
                s1_x3_in <= '0';
                s1_x3_f  <= 0;
                s1_x3_c  <= 0;
            end if;

            -- Estrella
            if estado = E_JUEGO and x >= stx and x < stx + TAM and vy >= sty and vy < sty + TAM then
                s1_e_in <= '1';
                s1_e_f  <= (vy - sty) / 2;
                s1_e_c  <= (x - stx) / 2;
            else
                s1_e_in <= '0';
                s1_e_f  <= 0;
                s1_e_c  <= 0;
            end if;

            -- Capsula de comodin
            if estado = E_JUEGO and cp_act = '1' and x >= cpx and x < cpx + TAM and vy >= cpy and vy < cpy + TAM then
                s1_c_in <= '1';
                s1_c_f  <= (vy - cpy) / 2;
                s1_c_c  <= (x - cpx) / 2;
            else
                s1_c_in <= '0';
                s1_c_f  <= 0;
                s1_c_c  <= 0;
            end if;

            -- Letra de la capsula (fuente x2 en el centro)
            if estado = E_JUEGO and cp_act = '1' and x >= cpx + 8 and x < cpx + 24 and vy >= cpy + 8 and vy < cpy + 24 then
                s1_cl_in <= '1';
                s1_cl_f  <= (vy - cpy - 8) / 2;
                s1_cl_c  <= (x - cpx - 8) / 2;
            else
                s1_cl_in <= '0';
                s1_cl_f  <= 0;
                s1_cl_c  <= 0;
            end if;

            -- Balas (4 x 12 px)
            if estado = E_JUEGO and (
                (b0a = '1' and x >= b0x and x < b0x + 4 and vy >= b0y and vy < b0y + 12) or
                (b1a = '1' and x >= b1x and x < b1x + 4 and vy >= b1y and vy < b1y + 12) or
                (b2a = '1' and x >= b2x and x < b2x + 4 and vy >= b2y and vy < b2y + 12) or
                (b3a = '1' and x >= b3x and x < b3x + 4 and vy >= b3y and vy < b3y + 12) or
                (b4a = '1' and x >= b4x and x < b4x + 4 and vy >= b4y and vy < b4y + 12) or
                (b5a = '1' and x >= b5x and x < b5x + 4 and vy >= b5y and vy < b5y + 12) or
                (b6a = '1' and x >= b6x and x < b6x + 4 and vy >= b6y and vy < b6y + 12) or
                (b7a = '1' and x >= b7x and x < b7x + 4 and vy >= b7y and vy < b7y + 12)) then
                s1_bala <= '1';
            else
                s1_bala <= '0';
            end if;

            -- Barra de municion: un rectangulo de 12x12 por bala, cada 16 px
            if estado = E_JUEGO and y >= 8 and y < 20 and x >= 8 and x < 8 + 16 * mun_max and ((x - 8) mod 16) < 12 then
                s1_mun_in <= '1';
                s1_mun_i  <= (x - 8) / 16;
            else
                s1_mun_in <= '0';
                s1_mun_i  <= 0;
            end if;

            -- Barra de municion del jugador 2 (debajo de la del jugador 1)
            if estado = E_JUEGO and multi = '1' and y >= 24 and y < 36 and x >= 8 and x < 8 + 16 * mun_max and ((x - 8) mod 16) < 12 then
                s1_mun2_in <= '1';
                s1_mun2_i  <= (x - 8) / 16;
            else
                s1_mun2_in <= '0';
                s1_mun2_i  <= 0;
            end if;

            -- Linea A: titulo (escala 8, cae en la portada)
            if estado /= E_JUEGO and x >= TA_X and x < TA_X + 576 and vy >= ta_yv and vy < ta_yv + 64 then
                s1_a_in <= '1';
                s1_a_i  <= (x - TA_X) / 64;
                s1_a_c  <= ((x - TA_X) / 8) mod 8;
                s1_a_f  <= ((vy - ta_yv) / 8) mod 8;
            else
                s1_a_in <= '0';
                s1_a_i  <= 0;
                s1_a_c  <= 0;
                s1_a_f  <= 0;
            end if;

            -- Linea B (escala 4)
            if (estado /= E_JUEGO or pausa = '1') and x >= TB_X and x < TB_X + 512 and y >= TB_Y and y < TB_Y + 32 then
                s1_b_in <= '1';
                s1_b_i  <= (x - TB_X) / 32;
                s1_b_c  <= ((x - TB_X) / 4) mod 8;
                s1_b_f  <= ((y - TB_Y) / 4) mod 8;
            else
                s1_b_in <= '0';
                s1_b_i  <= 0;
                s1_b_c  <= 0;
                s1_b_f  <= 0;
            end if;

            -- Linea C (escala 4)
            if (estado /= E_JUEGO or pausa = '1') and x >= TC_X and x < TC_X + 512 and y >= TC_Y and y < TC_Y + 32 then
                s1_c2_in <= '1';
                s1_c2_i  <= (x - TC_X) / 32;
                s1_c2_c  <= ((x - TC_X) / 4) mod 8;
                s1_c2_f  <= ((y - TC_Y) / 4) mod 8;
            else
                s1_c2_in <= '0';
                s1_c2_i  <= 0;
                s1_c2_c  <= 0;
                s1_c2_f  <= 0;
            end if;

            -- Linea K (escala 4): tercera opcion del menu
            if estado = E_PORTADA and x >= TK_X and x < TK_X + 512 and y >= TK_Y and y < TK_Y + 32 then
                s1_k_in <= '1';
                s1_k_i  <= (x - TK_X) / 32;
                s1_k_c  <= ((x - TK_X) / 4) mod 8;
                s1_k_f  <= ((y - TK_Y) / 4) mod 8;
            else
                s1_k_in <= '0';
                s1_k_i  <= 0;
                s1_k_c  <= 0;
                s1_k_f  <= 0;
            end if;

            -- Linea D (escala 2)
            if (estado /= E_JUEGO or pausa = '1') and x >= TD_X and x < TD_X + 512 and y >= TD_Y and y < TD_Y + 16 then
                s1_d_in <= '1';
                s1_d_i  <= (x - TD_X) / 16;
                s1_d_c  <= ((x - TD_X) / 2) mod 8;
                s1_d_f  <= ((y - TD_Y) / 2) mod 8;
            else
                s1_d_in <= '0';
                s1_d_i  <= 0;
                s1_d_c  <= 0;
                s1_d_f  <= 0;
            end if;

            -- Linea F (escala 2)
            if (estado /= E_JUEGO or pausa = '1') and x >= TF_X and x < TF_X + 512 and y >= TF_Y and y < TF_Y + 16 then
                s1_f_in <= '1';
                s1_f_i  <= (x - TF_X) / 16;
                s1_f_c  <= ((x - TF_X) / 2) mod 8;
                s1_f_f  <= ((y - TF_Y) / 2) mod 8;
            else
                s1_f_in <= '0';
                s1_f_i  <= 0;
                s1_f_c  <= 0;
                s1_f_f  <= 0;
            end if;

            -- Aviso SIN MUNICION (escala 2)
            if estado = E_JUEGO and x >= TE1_X and x < TE1_X + 192 and y >= TE1_Y and y < TE1_Y + 16 then
                s1_e1_in <= '1';
                s1_e1_i  <= (x - TE1_X) / 16;
                s1_e1_c  <= ((x - TE1_X) / 2) mod 8;
                s1_e1_f  <= ((y - TE1_Y) / 2) mod 8;
            else
                s1_e1_in <= '0';
                s1_e1_i  <= 0;
                s1_e1_c  <= 0;
                s1_e1_f  <= 0;
            end if;

            -- Comodin activo (escala 2)
            if estado = E_JUEGO and x >= TE2_X and x < TE2_X + 144 and y >= TE2_Y and y < TE2_Y + 16 then
                s1_e2_in <= '1';
                s1_e2_i  <= (x - TE2_X) / 16;
                s1_e2_c  <= ((x - TE2_X) / 2) mod 8;
                s1_e2_f  <= ((y - TE2_Y) / 2) mod 8;
            else
                s1_e2_in <= '0';
                s1_e2_i  <= 0;
                s1_e2_c  <= 0;
                s1_e2_f  <= 0;
            end if;

            -- Creditos: autor
            if estado = E_PORTADA and x >= TG_X and x < TG_X + 640 and y >= TG_Y and y < TG_Y + 16 then
                s1_g_in <= '1';
                s1_g_i  <= (x - TG_X) / 16;
                s1_g_c  <= ((x - TG_X) / 2) mod 8;
                s1_g_f  <= ((y - TG_Y) / 2) mod 8;
            else
                s1_g_in <= '0';
                s1_g_i  <= 0;
                s1_g_c  <= 0;
                s1_g_f  <= 0;
            end if;

            -- Creditos: asignatura
            if estado = E_PORTADA and x >= TH_X and x < TH_X + 640 and y >= TH_Y and y < TH_Y + 16 then
                s1_h_in <= '1';
                s1_h_i  <= (x - TH_X) / 16;
                s1_h_c  <= ((x - TH_X) / 2) mod 8;
                s1_h_f  <= ((y - TH_Y) / 2) mod 8;
            else
                s1_h_in <= '0';
                s1_h_i  <= 0;
                s1_h_c  <= 0;
                s1_h_f  <= 0;
            end if;
        end if;
    end process;

    -- ETAPA 2: filas de los sprites y codigos de las letras
    process(clk)
    begin
        if rising_edge(clk) then
            s2_hs <= s1_hs;  s2_vs <= s1_vs;  s2_vis <= s1_vis;  s2_grad <= s1_grad;
            s2_fondo <= s1_fondo;  s2_brillo <= s1_brillo;  s2_llama <= s1_llama;  s2_bala <= s1_bala;

            s2_n_in  <= s1_n_in;   s2_n_fila  <= NAVES(forma * 16 + s1_n_f);  s2_n_c <= s1_n_c;
            s2_p_in  <= s1_p_in;   s2_p_fila  <= NAVES(forma * 16 + s1_p_f);  s2_p_c <= s1_p_c;
            s2_sh_in <= s1_sh_in;  s2_sh_fila <= ARO_ESCUDO(s1_sh_f);            s2_sh_c <= s1_sh_c;
            s2_e_in  <= s1_e_in;   s2_e_fila  <= ESTRELLA(s1_e_f);            s2_e_c <= s1_e_c;
            s2_c_in  <= s1_c_in;   s2_ca_fila <= CAPSULA_ARO(s1_c_f);
            s2_cd_fila <= CAPSULA_DISCO(s1_c_f);                              s2_c_c <= s1_c_c;
            s2_cl_in <= s1_cl_in;  s2_cl_fila <= FUENTE(cp_letra * 8 + s1_cl_f); s2_cl_c <= s1_cl_c;
            s2_mun_in <= s1_mun_in;  s2_mun_i <= s1_mun_i;
            s2_m0_in <= s1_m0_in;  s2_m0_fila <= METEORO(s1_m0_f);  s2_m0_c <= s1_m0_c;
            s2_m1_in <= s1_m1_in;  s2_m1_fila <= METEORO(s1_m1_f);  s2_m1_c <= s1_m1_c;
            s2_m2_in <= s1_m2_in;  s2_m2_fila <= METEORO(s1_m2_f);  s2_m2_c <= s1_m2_c;
            s2_m3_in <= s1_m3_in;  s2_m3_fila <= METEORO(s1_m3_f);  s2_m3_c <= s1_m3_c;
            s2_x0_in <= s1_x0_in;  s2_x0_fila <= EXPLOSION(xf0 * 16 + s1_x0_f);  s2_x0_c <= s1_x0_c;  s2_x0_fr <= xf0;
            s2_x1_in <= s1_x1_in;  s2_x1_fila <= EXPLOSION(xf1 * 16 + s1_x1_f);  s2_x1_c <= s1_x1_c;  s2_x1_fr <= xf1;
            s2_x2_in <= s1_x2_in;  s2_x2_fila <= EXPLOSION(xf2 * 16 + s1_x2_f);  s2_x2_c <= s1_x2_c;  s2_x2_fr <= xf2;
            s2_x3_in <= s1_x3_in;  s2_x3_fila <= EXPLOSION(xf3 * 16 + s1_x3_f);  s2_x3_c <= s1_x3_c;  s2_x3_fr <= xf3;

            s2_n2_in  <= s1_n2_in;   s2_n2_fila  <= NAVES(forma * 16 + s1_n2_f);  s2_n2_c <= s1_n2_c;
            s2_sh2_in <= s1_sh2_in;  s2_sh2_fila <= ARO_ESCUDO(s1_sh2_f);         s2_sh2_c <= s1_sh2_c;
            s2_llama2 <= s1_llama2;
            s2_mun2_in <= s1_mun2_in;  s2_mun2_i <= s1_mun2_i;

            -- Codigos de las letras segun la pantalla
            s2_k_in <= s1_k_in;  s2_k_c <= s1_k_c;  s2_k_f <= s1_k_f;
            if sel_menu = 2 then
                s2_k_cod <= T_NAVE_SI(s1_k_i);
            else
                s2_k_cod <= T_NAVE_NO(s1_k_i);
            end if;
            s2_a_in <= s1_a_in;  s2_a_c <= s1_a_c;  s2_a_f <= s1_a_f;
            s2_b_in <= s1_b_in;  s2_b_c <= s1_b_c;  s2_b_f <= s1_b_f;
            s2_c2_in <= s1_c2_in;  s2_c2_c <= s1_c2_c;  s2_c2_f <= s1_c2_f;
            s2_d_in <= s1_d_in;  s2_d_c <= s1_d_c;  s2_d_f <= s1_d_f;
            s2_f_in <= s1_f_in;  s2_f_c <= s1_f_c;  s2_f_f <= s1_f_f;
            s2_e1_in <= s1_e1_in;  s2_e1_c <= s1_e1_c;  s2_e1_f <= s1_e1_f;
            s2_e2_in <= s1_e2_in;  s2_e2_c <= s1_e2_c;  s2_e2_f <= s1_e2_f;
            s2_g_in <= s1_g_in;  s2_g_c <= s1_g_c;  s2_g_f <= s1_g_f;
            s2_h_in <= s1_h_in;  s2_h_c <= s1_h_c;  s2_h_f <= s1_h_f;

            if estado = E_FIN then
                s2_a_cod <= T_GAMEOVER(s1_a_i);
            elsif estado = E_HANGAR then
                s2_a_cod <= T_NAVES(s1_a_i);
            else
                s2_a_cod <= T_GALAXIA(s1_a_i);
            end if;

            if estado = E_PORTADA then
                if sel_menu = 0 then
                    s2_b_cod <= T_UNI_SI(s1_b_i);
                else
                    s2_b_cod <= T_UNI_NO(s1_b_i);
                end if;
                if sel_menu = 1 then
                    s2_c2_cod <= T_MULTI_SI(s1_c2_i);
                else
                    s2_c2_cod <= T_MULTI_NO(s1_c2_i);
                end if;
                s2_d_cod <= T_AYUDA_MENU(s1_d_i);
                s2_f_cod <= T_LEMA(s1_f_i);
            elsif estado = E_HANGAR then
                if forma = 1 then
                    s2_b_cod  <= T_N_RAYO(s1_b_i);
                    s2_c2_cod <= T_D_RAYO(s1_c2_i);
                elsif forma = 2 then
                    s2_b_cod  <= T_N_TITAN(s1_b_i);
                    s2_c2_cod <= T_D_TITAN(s1_c2_i);
                else
                    s2_b_cod  <= T_N_CAZA(s1_b_i);
                    s2_c2_cod <= T_D_CAZA(s1_c2_i);
                end if;
                s2_d_cod <= T_AYUDA_HANGAR(s1_d_i);
                s2_f_cod <= T_VOLVER(s1_f_i);
            elsif estado = E_JUEGO then              -- textos de la pausa
                s2_b_cod  <= T_PAUSA(s1_b_i);
                s2_c2_cod <= T_VACIO16(s1_c2_i);
                s2_d_cod  <= T_SEGUIR(s1_d_i);
                s2_f_cod  <= T_VACIO32(s1_f_i);
            else
                s2_b_cod  <= T_PULSA(s1_b_i);
                s2_c2_cod <= T_RECORD(s1_c2_i);
                s2_d_cod  <= T_VACIO32(s1_d_i);
                s2_f_cod  <= T_VACIO32(s1_f_i);
            end if;

            s2_g_cod  <= T_AUTOR(s1_g_i);
            s2_h_cod  <= T_PROYECTO(s1_h_i);
            s2_e1_cod <= T_SINMUN(s1_e1_i);
            if comodin = 1 then
                s2_e2_cod <= T_INFINITO(s1_e2_i);
            elsif comodin = 2 then
                s2_e2_cod <= T_TURBO(s1_e2_i);
            elsif comodin = 3 then
                s2_e2_cod <= T_ESCUDO(s1_e2_i);
            else
                s2_e2_cod <= T_VACIO9(s1_e2_i);
            end if;
        end if;
    end process;

    -- ETAPA 3: el bit concreto de cada sprite y la fila de cada letra
    process(clk)
    begin
        if rising_edge(clk) then
            s3_hs <= s2_hs;  s3_vs <= s2_vs;  s3_vis <= s2_vis;  s3_grad <= s2_grad;
            s3_fondo <= s2_fondo;  s3_brillo <= s2_brillo;  s3_llama <= s2_llama;  s3_bala <= s2_bala;
            s3_mun_in <= s2_mun_in;  s3_mun_i <= s2_mun_i;

            s3_nave    <= s2_n_in  and s2_n_fila(15 - s2_n_c);
            s3_prev    <= s2_p_in  and s2_p_fila(15 - s2_p_c);
            s3_escudo  <= s2_sh_in and s2_sh_fila(23 - s2_sh_c);
            s3_estr    <= s2_e_in  and s2_e_fila(15 - s2_e_c);
            s3_c_aro   <= s2_c_in  and s2_ca_fila(15 - s2_c_c);
            s3_c_disco <= s2_c_in  and s2_cd_fila(15 - s2_c_c);
            s3_c_letra <= s2_cl_in and s2_cl_fila(7 - s2_cl_c);
            s3_met     <= (s2_m0_in and s2_m0_fila(15 - s2_m0_c)) or
                          (s2_m1_in and s2_m1_fila(15 - s2_m1_c)) or
                          (s2_m2_in and s2_m2_fila(15 - s2_m2_c)) or
                          (s2_m3_in and s2_m3_fila(15 - s2_m3_c));

            s3_nave2   <= s2_n2_in  and s2_n2_fila(15 - s2_n2_c);
            s3_escudo2 <= s2_sh2_in and s2_sh2_fila(23 - s2_sh2_c);
            s3_llama2  <= s2_llama2;
            s3_mun2_in <= s2_mun2_in;  s3_mun2_i <= s2_mun2_i;
            s3_k_in <= s2_k_in;  s3_k_fila <= FUENTE(s2_k_cod * 8 + s2_k_f);  s3_k_c <= s2_k_c;

            -- Explosiones: se guarda tambien el fotograma para elegir el color
            if s2_x0_in = '1' and s2_x0_fila(15 - s2_x0_c) = '1' then
                s3_expl <= '1';  s3_expl_fr <= s2_x0_fr;
            elsif s2_x1_in = '1' and s2_x1_fila(15 - s2_x1_c) = '1' then
                s3_expl <= '1';  s3_expl_fr <= s2_x1_fr;
            elsif s2_x2_in = '1' and s2_x2_fila(15 - s2_x2_c) = '1' then
                s3_expl <= '1';  s3_expl_fr <= s2_x2_fr;
            elsif s2_x3_in = '1' and s2_x3_fila(15 - s2_x3_c) = '1' then
                s3_expl <= '1';  s3_expl_fr <= s2_x3_fr;
            else
                s3_expl <= '0';  s3_expl_fr <= 0;
            end if;

            -- Fila de la letra de cada linea de texto
            s3_a_in <= s2_a_in;  s3_a_fila <= FUENTE(s2_a_cod * 8 + s2_a_f);  s3_a_c <= s2_a_c;
            s3_b_in <= s2_b_in;  s3_b_fila <= FUENTE(s2_b_cod * 8 + s2_b_f);  s3_b_c <= s2_b_c;
            s3_c2_in <= s2_c2_in;  s3_c2_fila <= FUENTE(s2_c2_cod * 8 + s2_c2_f);  s3_c2_c <= s2_c2_c;
            s3_d_in <= s2_d_in;  s3_d_fila <= FUENTE(s2_d_cod * 8 + s2_d_f);  s3_d_c <= s2_d_c;
            s3_f_in <= s2_f_in;  s3_f_fila <= FUENTE(s2_f_cod * 8 + s2_f_f);  s3_f_c <= s2_f_c;
            s3_e1_in <= s2_e1_in;  s3_e1_fila <= FUENTE(s2_e1_cod * 8 + s2_e1_f);  s3_e1_c <= s2_e1_c;
            s3_e2_in <= s2_e2_in;  s3_e2_fila <= FUENTE(s2_e2_cod * 8 + s2_e2_f);  s3_e2_c <= s2_e2_c;
            s3_g_in <= s2_g_in;  s3_g_fila <= FUENTE(s2_g_cod * 8 + s2_g_f);  s3_g_c <= s2_g_c;
            s3_h_in <= s2_h_in;  s3_h_fila <= FUENTE(s2_h_cod * 8 + s2_h_f);  s3_h_c <= s2_h_c;
            s3_a_f <= s2_a_f;
        end if;
    end process;

    -- Pixel de cada linea de texto (bit 7 de la fuente = columna izquierda)
    px_a  <= s3_a_in  and s3_a_fila(7 - s3_a_c);
    px_b  <= s3_b_in  and s3_b_fila(7 - s3_b_c);
    px_c2 <= s3_c2_in and s3_c2_fila(7 - s3_c2_c);
    px_d  <= s3_d_in  and s3_d_fila(7 - s3_d_c);
    px_f  <= s3_f_in  and s3_f_fila(7 - s3_f_c);
    px_e1 <= s3_e1_in and s3_e1_fila(7 - s3_e1_c);
    px_e2 <= s3_e2_in and s3_e2_fila(7 - s3_e2_c);
    px_g  <= s3_g_in  and s3_g_fila(7 - s3_g_c);
    px_h  <= s3_h_in  and s3_h_fila(7 - s3_h_c);
    px_k  <= s3_k_in  and s3_k_fila(7 - s3_k_c);

    -- Degradado animado del titulo: cambia con la fila de la letra y el tiempo
    tit_g <= to_unsigned(15 - 2 * ((s3_a_f + to_integer(n_imagen(5 downto 3))) mod 8), 4);

    -- ETAPA 4: color final
    process(clk)
    begin
        if rising_edge(clk) then
            Hsync <= s3_hs;
            Vsync <= s3_vs;

            if s3_vis = '0' then
                vgaRed <= x"0"; vgaGreen <= x"0"; vgaBlue <= x"0";

            ---------------------------------------------------------------
            elsif estado = E_PORTADA then
            ---------------------------------------------------------------
                if px_a = '1' then
                    vgaRed <= x"F"; vgaGreen <= std_logic_vector(tit_g); vgaBlue <= x"0";
                elsif px_b = '1' then
                    if sel_menu = 0 then
                        vgaRed <= x"F"; vgaGreen <= x"E"; vgaBlue <= x"2";
                    else
                        vgaRed <= x"7"; vgaGreen <= x"8"; vgaBlue <= x"9";
                    end if;
                elsif px_c2 = '1' then
                    if sel_menu = 1 then
                        vgaRed <= x"F"; vgaGreen <= x"E"; vgaBlue <= x"2";
                    else
                        vgaRed <= x"7"; vgaGreen <= x"8"; vgaBlue <= x"9";
                    end if;
                elsif px_k = '1' then
                    if sel_menu = 2 then
                        vgaRed <= x"F"; vgaGreen <= x"E"; vgaBlue <= x"2";
                    else
                        vgaRed <= x"7"; vgaGreen <= x"8"; vgaBlue <= x"9";
                    end if;
                elsif px_d = '1' or px_f = '1' then
                    vgaRed <= x"9"; vgaGreen <= x"A"; vgaBlue <= x"C";
                elsif px_g = '1' then
                    vgaRed <= x"F"; vgaGreen <= x"C"; vgaBlue <= x"4";       -- autor
                elsif px_h = '1' then
                    vgaRed <= x"6"; vgaGreen <= x"8"; vgaBlue <= x"B";       -- asignatura
                elsif s3_nave = '1' then
                    vgaRed <= nv_r; vgaGreen <= nv_g; vgaBlue <= nv_b;
                elsif s3_llama = '1' then
                    if n_imagen(1) = '1' then
                        vgaRed <= x"F"; vgaGreen <= x"8"; vgaBlue <= x"0";
                    else
                        vgaRed <= x"F"; vgaGreen <= x"D"; vgaBlue <= x"0";
                    end if;
                elsif s3_met = '1' then
                    vgaRed <= x"7"; vgaGreen <= x"4"; vgaBlue <= x"2";
                elsif s3_fondo = '1' then
                    if s3_brillo = '1' then
                        vgaRed <= x"F"; vgaGreen <= x"F"; vgaBlue <= x"F";
                    else
                        vgaRed <= x"7"; vgaGreen <= x"7"; vgaBlue <= x"9";
                    end if;
                else
                    vgaRed <= x"0"; vgaGreen <= x"0"; vgaBlue <= "00" & s3_grad;
                end if;

            ---------------------------------------------------------------
            elsif estado = E_HANGAR then
            ---------------------------------------------------------------
                if px_a = '1' then
                    vgaRed <= x"0"; vgaGreen <= x"C"; vgaBlue <= x"F";
                elsif s3_prev = '1' then
                    vgaRed <= nv_r; vgaGreen <= nv_g; vgaBlue <= nv_b;
                elsif px_b = '1' then
                    vgaRed <= nv_r; vgaGreen <= nv_g; vgaBlue <= nv_b;
                elsif px_c2 = '1' then
                    vgaRed <= x"D"; vgaGreen <= x"D"; vgaBlue <= x"D";
                elsif px_d = '1' or px_f = '1' then
                    vgaRed <= x"9"; vgaGreen <= x"A"; vgaBlue <= x"C";
                elsif s3_met = '1' then
                    vgaRed <= x"5"; vgaGreen <= x"3"; vgaBlue <= x"2";
                elsif s3_fondo = '1' then
                    vgaRed <= x"7"; vgaGreen <= x"7"; vgaBlue <= x"9";
                else
                    vgaRed <= x"0"; vgaGreen <= x"0"; vgaBlue <= "00" & s3_grad;
                end if;

            ---------------------------------------------------------------
            elsif estado = E_JUEGO then
            ---------------------------------------------------------------
                if pausa = '1' and px_b = '1' then
                    vgaRed <= x"F"; vgaGreen <= x"E"; vgaBlue <= x"2";       -- PAUSA
                elsif pausa = '1' and px_d = '1' then
                    vgaRed <= x"D"; vgaGreen <= x"D"; vgaBlue <= x"D";
                elsif px_e1 = '1' and (agotada = '1' or (multi = '1' and agotada2 = '1')) and infinito = 0 and n_imagen(3) = '0' then
                    vgaRed <= x"F"; vgaGreen <= x"2"; vgaBlue <= x"2";       -- SIN MUNICION
                elsif px_e2 = '1' and comodin /= 0 then
                    if comodin = 1 then
                        vgaRed <= x"F"; vgaGreen <= x"8"; vgaBlue <= x"0";
                    elsif comodin = 2 then
                        vgaRed <= x"3"; vgaGreen <= x"F"; vgaBlue <= x"5";
                    else
                        vgaRed <= x"4"; vgaGreen <= x"9"; vgaBlue <= x"F";
                    end if;
                elsif s3_mun_in = '1' then                                    -- barra de municion
                    if infinito > 0 then
                        vgaRed <= x"F"; vgaGreen <= x"8"; vgaBlue <= x"0";
                    elsif agotada = '1' then
                        if n_imagen(3) = '0' then
                            vgaRed <= x"F"; vgaGreen <= x"0"; vgaBlue <= x"0";
                        else
                            vgaRed <= x"4"; vgaGreen <= x"0"; vgaBlue <= x"0";
                        end if;
                    elsif s3_mun_i < mun then
                        vgaRed <= nv_r; vgaGreen <= nv_g; vgaBlue <= nv_b;   -- color de su nave
                    else
                        vgaRed <= x"3"; vgaGreen <= x"3"; vgaBlue <= x"4";
                    end if;
                elsif s3_mun2_in = '1' then                                   -- municion jugador 2
                    if infinito > 0 then
                        vgaRed <= x"F"; vgaGreen <= x"8"; vgaBlue <= x"0";
                    elsif agotada2 = '1' then
                        if n_imagen(3) = '0' then
                            vgaRed <= x"F"; vgaGreen <= x"0"; vgaBlue <= x"0";
                        else
                            vgaRed <= x"4"; vgaGreen <= x"0"; vgaBlue <= x"0";
                        end if;
                    elsif s3_mun2_i < mun2 then
                        vgaRed <= nv2_r; vgaGreen <= nv2_g; vgaBlue <= nv2_b;
                    else
                        vgaRed <= x"3"; vgaGreen <= x"3"; vgaBlue <= x"4";
                    end if;
                elsif s3_nave = '1' and (invul = 0 or n_imagen(2) = '0') then
                    vgaRed <= nv_r; vgaGreen <= nv_g; vgaBlue <= nv_b;
                elsif s3_nave2 = '1' and (invul2 = 0 or n_imagen(2) = '0') then
                    vgaRed <= nv2_r; vgaGreen <= nv2_g; vgaBlue <= nv2_b;
                elsif s3_escudo = '1' and escudo = '1' then
                    vgaRed <= x"6"; vgaGreen <= x"C"; vgaBlue <= x"F";
                elsif s3_escudo2 = '1' and escudo2 = '1' then
                    vgaRed <= x"6"; vgaGreen <= x"C"; vgaBlue <= x"F";
                elsif s3_llama = '1' or s3_llama2 = '1' then
                    if turbo > 0 then
                        vgaRed <= x"3"; vgaGreen <= x"F"; vgaBlue <= x"F";   -- llama azul con turbo
                    elsif n_imagen(1) = '1' then
                        vgaRed <= x"F"; vgaGreen <= x"8"; vgaBlue <= x"0";
                    else
                        vgaRed <= x"F"; vgaGreen <= x"D"; vgaBlue <= x"0";
                    end if;
                elsif s3_bala = '1' then
                    vgaRed <= x"F"; vgaGreen <= x"F"; vgaBlue <= x"6";
                elsif s3_expl = '1' then
                    if s3_expl_fr = 0 then
                        vgaRed <= x"F"; vgaGreen <= x"F"; vgaBlue <= x"8";
                    elsif s3_expl_fr = 1 then
                        vgaRed <= x"F"; vgaGreen <= x"C"; vgaBlue <= x"0";
                    elsif s3_expl_fr = 2 then
                        vgaRed <= x"F"; vgaGreen <= x"6"; vgaBlue <= x"0";
                    else
                        vgaRed <= x"A"; vgaGreen <= x"2"; vgaBlue <= x"0";
                    end if;
                elsif s3_c_letra = '1' then
                    vgaRed <= x"F"; vgaGreen <= x"F"; vgaBlue <= x"F";
                elsif s3_c_aro = '1' then
                    vgaRed <= cp_r; vgaGreen <= cp_g; vgaBlue <= cp_b;
                elsif s3_c_disco = '1' then
                    vgaRed <= cpd_r; vgaGreen <= cpd_g; vgaBlue <= cpd_b;
                elsif s3_estr = '1' then
                    if n_imagen(3) = '1' then
                        vgaRed <= x"F"; vgaGreen <= x"F"; vgaBlue <= x"0";
                    else
                        vgaRed <= x"F"; vgaGreen <= x"F"; vgaBlue <= x"A";
                    end if;
                elsif s3_met = '1' then
                    vgaRed <= x"A"; vgaGreen <= x"6"; vgaBlue <= x"3";
                elsif s3_fondo = '1' then
                    if s3_brillo = '1' then
                        vgaRed <= x"F"; vgaGreen <= x"F"; vgaBlue <= x"F";
                    else
                        vgaRed <= x"7"; vgaGreen <= x"7"; vgaBlue <= x"9";
                    end if;
                else
                    vgaRed <= x"0"; vgaGreen <= x"0"; vgaBlue <= "00" & s3_grad;
                end if;

            ---------------------------------------------------------------
            else   -- E_FIN
            ---------------------------------------------------------------
                if px_a = '1' then
                    vgaRed <= x"F"; vgaGreen <= x"2"; vgaBlue <= x"2";
                elsif px_c2 = '1' and nuevo_rec = '1' and n_imagen(4) = '0' then
                    vgaRed <= x"F"; vgaGreen <= x"E"; vgaBlue <= x"2";
                elsif px_b = '1' and n_imagen(5) = '0' then
                    vgaRed <= x"F"; vgaGreen <= x"F"; vgaBlue <= x"F";
                elsif s3_fondo = '1' then
                    vgaRed <= x"7"; vgaGreen <= x"7"; vgaBlue <= x"7";
                else
                    vgaRed <= "00" & s3_grad; vgaGreen <= x"0"; vgaBlue <= x"0";
                end if;
            end if;
        end if;
    end process;

end rtl;
