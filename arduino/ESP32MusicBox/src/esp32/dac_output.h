// Music Box · audio out of the ESP32's internal 8-bit DAC, to an analog amplifier
//
// The amplifier's input (RIN on a PAM8403-style board) goes to GPIO26, which
// is DAC channel 1 (GPIO25 is channel 0). ESP8266Audio's own internal-DAC
// output only uses channel 0 for mono, hence this small class: it mixes to
// mono, applies the volume (never above max_volume: the core caps it) and
// feeds the DAC through DMA (dac_continuous driver).
//
// Wiring tip: GPIO26 -> 1 uF capacitor -> RIN (most amplifier boards already
// have the capacitor), GND -> amplifier GND. The DAC idles at 1.65 V.
#pragma once

#if defined(ARDUINO_ARCH_ESP32)

#include <Arduino.h>
#include <AudioOutput.h>
#include <driver/dac_continuous.h>

#include <atomic>

namespace mb {

class DacOutput : public AudioOutput {
 public:
  explicit DacOutput(int gpio) : mask_(gpio == 25 ? DAC_CHANNEL_MASK_CH0 : DAC_CHANNEL_MASK_CH1), gpio_(gpio) {
    hertz = 22050;
    channels = 1;
    idle();
  }
  ~DacOutput() override { shutdown(); }

  void setVolume(uint8_t percent) { volume_ = percent > 100 ? 100 : percent; }

  bool SetRate(int hz) override {
    if (hz == hertz && handle_) return true;
    hertz = (uint16_t)hz;
    if (handle_) { shutdown(); }
    return true;
  }
  bool SetChannels(int ch) override { channels = (uint8_t)ch; return true; }
  bool begin() override { return true; }

  bool ConsumeSample(int16_t sample[2]) override {
    if (!handle_ && !start()) return false;
    int32_t s = channels == 2 ? ((int32_t)sample[0] + sample[1]) / 2 : sample[0];
    int32_t v = volume_;
    s = s * v * v / 10000;                          // gentle curve: half the knob is a quarter of the power
    buf_[fill_++] = (uint8_t)((s + 32768) >> 8);    // 16-bit signed -> 8-bit unsigned
    if (fill_ == sizeof(buf_)) {
      dac_continuous_write(handle_, buf_, sizeof(buf_), nullptr, -1);
      fill_ = 0;
    }
    return true;
  }

  bool stop() override {
    shutdown();
    return true;
  }

 private:
  dac_channel_mask_t mask_;
  int gpio_;
  dac_continuous_handle_t handle_ = nullptr;
  uint8_t buf_[512];
  size_t fill_ = 0;
  std::atomic<uint8_t> volume_{50};

  bool start() {
    dac_continuous_config_t cfg = {};
    cfg.chan_mask = mask_;
    cfg.desc_num = 4;
    cfg.buf_size = sizeof(buf_);
    cfg.freq_hz = hertz;
    cfg.offset = 0;
    cfg.clk_src = DAC_DIGI_CLK_SRC_APLL;  // reaches low rates like 16 kHz voice recordings
    cfg.chan_mode = DAC_CHANNEL_MODE_SIMUL;
    if (dac_continuous_new_channels(&cfg, &handle_) != ESP_OK) { handle_ = nullptr; return false; }
    dac_continuous_enable(handle_);
    fill_ = 0;
    return true;
  }

  void shutdown() {
    if (handle_) {
      if (fill_) {  // the last bit of sound
        dac_continuous_write(handle_, buf_, fill_, nullptr, -1);
        fill_ = 0;
      }
      dac_continuous_disable(handle_);
      dac_continuous_del_channels(handle_);
      handle_ = nullptr;
    }
    idle();
  }

  // Between sounds the pin is held low, so the amplifier doesn't hum.
  void idle() {
    pinMode(gpio_, OUTPUT);
    digitalWrite(gpio_, LOW);
  }
};

}  // namespace mb

#endif
