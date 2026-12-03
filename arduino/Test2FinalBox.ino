#define led1R 2
#define led1L 3

#define led2R 4
#define led2L 5

#define led3R 6
#define led3L 7

#define BT1 8
#define BT2 9
#define BT3 10

void setup() {
  // put your setup code here, to run once:
  pinMode(led1R, OUTPUT);
  pinMode(led1L, OUTPUT);
  pinMode(led2R, OUTPUT);
  pinMode(led2L, OUTPUT);
  pinMode(led3R, OUTPUT);
  pinMode(led3L, OUTPUT);

  pinMode(BT1, INPUT);
  pinMode(BT2, INPUT);
  pinMode(BT3, INPUT);

  Serial.begin(9600);
}

void loop() {
  int bt1 = digitalRead(BT1);
  int bt2 = digitalRead(BT2);
  int bt3 = digitalRead(BT3);
  // put your main code here, to run repeatedly:
  Serial.print("Status: BT1 ");
  Serial.print(bt1);
  Serial.print(" BT2 ");
  Serial.print(bt2);
  Serial.print(" BT3 ");
  Serial.print(bt3);
  Serial.print(" POT ");
  int val = analogRead(A0);
  Serial.println(val);
  delay(1000);
}
