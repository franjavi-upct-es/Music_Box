// Text commands from the app's Box terminal, one per line, e.g. "led 1 2",
// "motor cw 10", "play song 3". Parsing only, without Arduino types, so
// test/box_command_test.cpp can check it on a PC; the Wi-Fi firmware runs them.
#pragma once
#include <ctype.h>
#include <stdlib.h>
#include <string.h>

enum class BoxCmd : unsigned char {
  Invalid, Help, Status,
  Leds, LedsAuto,                 // value: bit 0..2 = LED1..LED3 on (0 = all off)
  MotorCw, MotorCcw, MotorStop,   // value: seconds, 0 = default
  NfcOn,
  PlaySong, PlayReminder, PlayMp3, // PlaySong value: 1..5
  StopMusic
};

struct BoxCommand {
  BoxCmd kind = BoxCmd::Invalid;
  int value = 0;
  const char* error = ""; // why it is Invalid, ready to show to the user
};

constexpr size_t BOX_COMMAND_MAX_LEN = 96;
constexpr int BOX_MOTOR_MAX_SECONDS = 300;

namespace box_command_detail {
inline bool is(const char* a, const char* b) { return strcmp(a,b)==0; }
inline bool startsWith(const char* s, const char* prefix) { return strncmp(s,prefix,strlen(prefix))==0; }
// "12" or "12s" -> 12; anything else -> -1.
inline int seconds(const char* s) {
  char* end=nullptr;
  const long v=strtol(s,&end,10);
  if(end==s || (*end && !is(end,"s")) || v<1 || v>BOX_MOTOR_MAX_SECONDS) return -1;
  return (int)v;
}
inline BoxCommand make(BoxCmd kind, int value=0) { BoxCommand c; c.kind=kind; c.value=value; return c; }
inline BoxCommand fail(const char* error) { BoxCommand c; c.error=error; return c; }

constexpr const char* LED_USAGE = "Use: led 1, led 1 2, led 2, led 2 3, led 3, led off or led auto";
constexpr const char* MOTOR_USAGE = "Use: motor cw, motor ccw (add seconds, 1-300, e.g. motor cw 10) or motor stop";
constexpr const char* PLAY_USAGE = "Use: play song 1-5, play reminder or play mp3";

// words[0] starts with "led": "led 1 2", "led1 and led2", "leds 2,3", "led off", "led auto".
inline BoxCommand parseLeds(char** words, int count) {
  int mask=0, numbers=0;
  bool off=false, autoMode=false;
  for(int i=0;i<count;i++) {
    const char* w=words[i];
    if(startsWith(w,"leds")) w+=4;
    else if(startsWith(w,"led")) w+=3;
    else if(i==0) return fail(LED_USAGE);
    if(!*w || is(w,"and")) continue;
    if(is(w,"off")) off=true;
    else if(is(w,"auto")) autoMode=true;
    else if(w[0]>='1' && w[0]<='3' && !w[1]) { mask|=1<<(w[0]-'1'); numbers++; }
    else return fail(LED_USAGE);
  }
  if(off+autoMode+(numbers>0)!=1) return fail(LED_USAGE);
  if(autoMode) return make(BoxCmd::LedsAuto);
  return make(BoxCmd::Leds,mask);
}
}  // namespace box_command_detail

inline BoxCommand parseBoxCommand(const char* line) {
  using namespace box_command_detail;
  const size_t n=strlen(line);
  if(n>BOX_COMMAND_MAX_LEN) return fail("Too long: one short command per line");
  char buf[BOX_COMMAND_MAX_LEN+1];
  for(size_t i=0;i<=n;i++) {
    const char ch=line[i];
    buf[i]=(ch==','||ch=='+'||ch=='\t'||ch=='\r'||ch=='\n') ? ' ' : (char)tolower((unsigned char)ch);
  }
  char* words[8];
  int count=0;
  char* save=nullptr;
  for(char* w=strtok_r(buf," ",&save); w; w=strtok_r(nullptr," ",&save)) {
    if(count==8) return fail("Too many words: type help for the commands");
    words[count++]=w;
  }
  if(!count) return fail("Type a command, or help for the list");
  const char* first=words[0];

  if(startsWith(first,"led")) return parseLeds(words,count);
  if(is(first,"motor")) {
    if(count<2 || count>3) return fail(MOTOR_USAGE);
    const char* how=words[1];
    if(is(how,"stop")) return count==2 ? make(BoxCmd::MotorStop) : fail(MOTOR_USAGE);
    BoxCmd kind;
    if(is(how,"cw") || is(how,"clockwise")) kind=BoxCmd::MotorCw;
    else if(is(how,"ccw") || is(how,"counterclockwise") || is(how,"anticlockwise")) kind=BoxCmd::MotorCcw;
    else return fail(MOTOR_USAGE);
    if(count==2) return make(kind);
    const int s=seconds(words[2]);
    return s>0 ? make(kind,s) : fail(MOTOR_USAGE);
  }
  if(is(first,"play")) {
    // play reminder | play mp3 | play song 3 | play song3 | play 3
    const char* what=count>=2 ? words[1] : "";
    if(count==2 && is(what,"reminder")) return make(BoxCmd::PlayReminder);
    if(count==2 && is(what,"mp3")) return make(BoxCmd::PlayMp3);
    const char* number=nullptr;
    if(count==3 && is(what,"song")) number=words[2];
    else if(count==2 && startsWith(what,"song")) number=what+4;
    else if(count==2) number=what;
    if(number && number[0]>='1' && number[0]<='5' && !number[1]) return make(BoxCmd::PlaySong,number[0]-'0');
    return fail(PLAY_USAGE);
  }
  if(is(first,"stop")) {
    if(count==1 || (count==2 && is(words[1],"music"))) return make(BoxCmd::StopMusic);
    if(count==2 && is(words[1],"motor")) return make(BoxCmd::MotorStop);
    return fail("Use: stop (the music) or motor stop");
  }
  if(is(first,"nfc")) return count==2 && is(words[1],"on") ? make(BoxCmd::NfcOn) : fail("Use: nfc on");
  if(count==1 && is(first,"status")) return make(BoxCmd::Status);
  if(count==1 && is(first,"help")) return make(BoxCmd::Help);
  return fail("Unknown command: type help for the list");
}
