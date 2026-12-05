// Joystick analogico -> 5 lineas digitales hacia la FPGA (Basys 3, Pmod JA)
//
// Conexiones del joystick al ESP32:
//   +5V -> 3V3 del ESP32 (NO a 5V: asi VRx/VRy no pasan de 3,3 V)
//   GND -> GND
//   VRx -> GPIO34   (ADC1; no usar ADC2 si algun dia activas el WiFi)
//   VRy -> GPIO35
//   SW  -> GPIO32   (pull-up interno; al pulsar va a GND)
//
// Conexiones del ESP32 a la FPGA (Pmod JA, lado de la fila de arriba):
//   GPIO16 -> JA1 (joyU)    GPIO17 -> JA2 (joyD)
//   GPIO25 -> JA3 (joyL)    GPIO26 -> JA4 (joyR)   (GPIO18/19 no funcionaron)
//   GPIO21 -> JA7 (joyB)
//   GND    -> GND del Pmod JA   (obligatorio: masa comun)

const int PIN_VRX = 34;
const int PIN_VRY = 35;
const int PIN_SW  = 32;

const int OUT_U = 16;
const int OUT_D = 17;
const int OUT_L = 25;
const int OUT_R = 26;
const int OUT_B = 21;

// Zona muerta alrededor del centro (el ADC del ESP32 va de 0 a 4095)
const int ZONA_MUERTA = 600;

int centroX, centroY;

// Si un eje va al reves (arriba baja la G), cambia su valor a true
const bool INVERTIR_X = false;
const bool INVERTIR_Y = false;

int leerMedia(int pin) {
  long suma = 0;
  for (int i = 0; i < 8; i++) suma += analogRead(pin);
  return suma / 8;
}

void setup() {
  Serial.begin(115200);
  pinMode(PIN_SW, INPUT_PULLUP);
  pinMode(OUT_U, OUTPUT); pinMode(OUT_D, OUTPUT);
  pinMode(OUT_L, OUTPUT); pinMode(OUT_R, OUTPUT);
  pinMode(OUT_B, OUTPUT);

  // Calibracion: el joystick tiene que estar SUELTO al arrancar
  delay(200);
  centroX = leerMedia(PIN_VRX);
  centroY = leerMedia(PIN_VRY);
  Serial.printf("Centro: X=%d Y=%d\n", centroX, centroY);
}

void loop() {
  int dx = leerMedia(PIN_VRX) - centroX;
  int dy = leerMedia(PIN_VRY) - centroY;
  if (INVERTIR_X) dx = -dx;
  if (INVERTIR_Y) dy = -dy;

  bool der = dx >  ZONA_MUERTA;
  bool izq = dx < -ZONA_MUERTA;
  bool aba = dy >  ZONA_MUERTA;
  bool arr = dy < -ZONA_MUERTA;
  bool boton = digitalRead(PIN_SW) == LOW;

  digitalWrite(OUT_U, arr);
  digitalWrite(OUT_D, aba);
  digitalWrite(OUT_L, izq);
  digitalWrite(OUT_R, der);
  digitalWrite(OUT_B, boton);

  // Depuracion por el monitor serie (115200 baudios)
  Serial.printf("dx=%5d dy=%5d  U%d D%d L%d R%d B%d\n",
                dx, dy, arr, aba, izq, der, boton);
  delay(10);
}
