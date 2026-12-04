#include <MFRC522.h>
#include <LiquidCrystal.h>
#include <SPI.h>

LiquidCrystal lcd(2, 3, 4, 5, 6, 7);

#define SS_PIN 10
#define RST_PIN 9

MFRC522 rfid(SS_PIN, RST_PIN); // Instance of the class

MFRC522::MIFARE_Key key;

const byte allowedUID[] = {212, 138, 223, 43}; // Replace with the allowed tag's decimal UID
String uidString;
void setup()
{
  lcd.begin(16, 2);
  Serial.begin(9600);
  SPI.begin();     // Init SPI bus
  rfid.PCD_Init(); // Init MFRC522
  pinMode(8, OUTPUT);
  pinMode(A0, OUTPUT);
}

void loop()
{
  lcd.print("RFID");
  lcd.setCursor(0, 1);
  lcd.print("Locked");
  if (rfid.PICC_IsNewCardPresent())
  {
    readRFID();
  }
  delay(100);
  lcd.clear();
}

void readRFID()
{
  if (!rfid.PICC_ReadCardSerial())
  {
    Serial.println(F("Could not read the tag UID."));
    return;
  }

  Serial.print(F("\nPICC type: "));
  MFRC522::PICC_Type piccType = rfid.PICC_GetType(rfid.uid.sak);
  Serial.println(rfid.PICC_GetTypeName(piccType));

  Serial.print(F("Scanned PICC's UID (decimal):"));
  printDec(rfid.uid.uidByte, rfid.uid.size);
  Serial.println();

  uidString = "";
  for (byte i = 0; i < rfid.uid.size; i++)
  {
    if (i > 0) uidString += ' ';
    uidString += String(rfid.uid.uidByte[i]);
  }

  boolean match = true;
  if (rfid.uid.size != sizeof(allowedUID))
  {
    match = false;
  }
  else
  {
    for (byte i = 0; i < rfid.uid.size; i++)
      if (rfid.uid.uidByte[i] != allowedUID[i]) match = false;
  }

  if (match)
  {
    Serial.println("\nI know this card!");
    lcd.clear();
    lcd.print(uidString);
    printUnlockMessage();
  }
  else
  {
    Serial.println(F("Unknown card: UID does not match the allowed UID."));
    lcd.clear();
    lcd.print(uidString);
    lcd.setCursor(0, 1);
    digitalWrite(8, HIGH);
    lcd.print("Card Not Allowed");
    delay(2000);
    digitalWrite(8, LOW);
    lcd.clear();
    Serial.println("\nUnknown Card");
  }

  // Halt PICC
  rfid.PICC_HaltA();

  // Stop encryption on PCD
  rfid.PCD_StopCrypto1();
}

void printDec(const byte *buffer, byte bufferSize)
{
  for (byte i = 0; i < bufferSize; i++)
  {
    Serial.print(buffer[i] < 0x10 ? " 0" : " ");
    Serial.print(buffer[i], DEC);
  }
}

void printUnlockMessage()
{
  lcd.setCursor(0, 1);
  lcd.print("Unlocked");
  digitalWrite(A0, HIGH);
  delay(2000);
  lcd.clear();
  lcd.print("Locked");
  digitalWrite(A0, LOW);
}
