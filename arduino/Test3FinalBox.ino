#include <OneButton.h>

// Button pins
#define BT1 8
#define BT2 9
#define BT3 10

// LED pins
#define led1R 2
#define led1L 3
#define led2R 4
#define led2L 5
#define led3R 6
#define led3L 7

#define POT_PIN A0

// activeLOW = false because buttons have pull-down resistors (HIGH when pressed)
OneButton btn1(BT1, false);
OneButton btn2(BT2, false);
OneButton btn3(BT3, false);

enum ActiveSequence
{
  SEQ_NONE = 0,
  SEQ_BT1 = 1,
  SEQ_BT2 = 2,
  SEQ_BT3 = 3
};

const unsigned long STEP_MS = 1000;
const int TOTAL_CYCLES = 2;
const int STEPS_PER_CYCLE = 3;
const unsigned long STATUS_INTERVAL_MS = 1000;

ActiveSequence activeSeq = SEQ_NONE;
int cycleCount = 0;
int stepIndex = 0;
unsigned long stepStartTime = 0;
unsigned long lastStatusTime = 0;

void turnAllLedsOff()
{
  digitalWrite(led1R, LOW);
  digitalWrite(led1L, LOW);
  digitalWrite(led2R, LOW);
  digitalWrite(led2L, LOW);
  digitalWrite(led3R, LOW);
  digitalWrite(led3L, LOW);
}

void printStatus(const char *eventMsg = nullptr)
{
  int b1 = digitalRead(BT1);
  int b2 = digitalRead(BT2);
  int b3 = digitalRead(BT3);
  int potVal = analogRead(POT_PIN);

  Serial.print("Status: BT1 ");
  Serial.print(b1);
  Serial.print(" BT2 ");
  Serial.print(b2);
  Serial.print(" BT3 ");
  Serial.print(b3);
  Serial.print(" POT ");
  Serial.print(potVal);
  Serial.print(" | Seq: ");
  Serial.print((int)activeSeq);
  Serial.print(" Cycle: ");
  Serial.print(cycleCount);
  Serial.print("/");
  Serial.print(TOTAL_CYCLES);
  Serial.print(" Step: ");
  Serial.print(stepIndex + 1);

  if (eventMsg != nullptr)
  {
    Serial.print(" | ");
    Serial.print(eventMsg);
  }
  Serial.println();
}

void applyStepOutputs()
{
  turnAllLedsOff();

  if (activeSeq == SEQ_BT1)
  {
    // 1s led1L, 1s led1R, 1s both
    if (stepIndex == 0)
    {
      digitalWrite(led1L, HIGH);
    }
    else if (stepIndex == 1)
    {
      digitalWrite(led1R, HIGH);
    }
    else if (stepIndex == 2)
    {
      digitalWrite(led1L, HIGH);
      digitalWrite(led1R, HIGH);
    }
  }
  else if (activeSeq == SEQ_BT2)
  {
    // Starts with led2R, then led2L, then both
    if (stepIndex == 0)
    {
      digitalWrite(led2R, HIGH);
    }
    else if (stepIndex == 1)
    {
      digitalWrite(led2L, HIGH);
    }
    else if (stepIndex == 2)
    {
      digitalWrite(led2R, HIGH);
      digitalWrite(led2L, HIGH);
    }
  }
  else if (activeSeq == SEQ_BT3)
  {
    // Starts with both led3R & led3L, then led3L, then led3R
    if (stepIndex == 0)
    {
      digitalWrite(led3R, HIGH);
      digitalWrite(led3L, HIGH);
    }
    else if (stepIndex == 1)
    {
      digitalWrite(led3L, HIGH);
    }
    else if (stepIndex == 2)
    {
      digitalWrite(led3R, HIGH);
    }
  }
}

void startSequence(ActiveSequence seq, const char *label)
{
  activeSeq = seq;
  cycleCount = 0;
  stepIndex = 0;
  stepStartTime = millis();
  applyStepOutputs();
  printStatus(label);
}

void stopSequence(const char *reason)
{
  activeSeq = SEQ_NONE;
  cycleCount = 0;
  stepIndex = 0;
  turnAllLedsOff();
  printStatus(reason);
}

void handleButtonPress(ActiveSequence pressedSeq, const char *startLabel, const char *interruptLabel)
{
  if (activeSeq != SEQ_NONE)
  {
    // Any button press while a sequence is running interrupts and stops it
    stopSequence(interruptLabel);
  }
  else
  {
    startSequence(pressedSeq, startLabel);
  }
}

void onBt1Click()
{
  handleButtonPress(SEQ_BT1, "BT1 started", "Interrupted by BT1 - stopped");
}

void onBt2Click()
{
  handleButtonPress(SEQ_BT2, "BT2 started", "Interrupted by BT2 - stopped");
}

void onBt3Click()
{
  handleButtonPress(SEQ_BT3, "BT3 started", "Interrupted by BT3 - stopped");
}

void updateSequence()
{
  if (activeSeq == SEQ_NONE)
  {
    return;
  }

  unsigned long now = millis();
  if (now - stepStartTime >= STEP_MS)
  {
    stepStartTime = now;
    stepIndex++;

    if (stepIndex >= STEPS_PER_CYCLE)
    {
      stepIndex = 0;
      cycleCount++;

      if (cycleCount >= TOTAL_CYCLES)
      {
        stopSequence("Sequence completed (2 cycles)");
        return;
      }
    }

    applyStepOutputs();
    printStatus("Step changed");
  }
}

void setup()
{
  pinMode(led1R, OUTPUT);
  pinMode(led1L, OUTPUT);
  pinMode(led2R, OUTPUT);
  pinMode(led2L, OUTPUT);
  pinMode(led3R, OUTPUT);
  pinMode(led3L, OUTPUT);

  pinMode(BT1, INPUT);
  pinMode(BT2, INPUT);
  pinMode(BT3, INPUT);

  btn1.attachClick(onBt1Click);
  btn2.attachClick(onBt2Click);
  btn3.attachClick(onBt3Click);

  turnAllLedsOff();
  Serial.begin(9600);
  printStatus("Ready");
}

void loop()
{
  btn1.tick();
  btn2.tick();
  btn3.tick();

  updateSequence();

  unsigned long now = millis();
  if (now - lastStatusTime >= STATUS_INTERVAL_MS)
  {
    lastStatusTime = now;
    printStatus();
  }
}