// Music Box · the three mood buttons: debouncing and gestures
//
// Portable (no Arduino calls): feed it the raw button levels and the time,
// get gestures back. Gestures, chosen for an older person with no screen:
//
//   press one button, for any length of time (fires on release) -> Press(i)
//   hold BT1 + BT3 together    (PAIR_MS)                         -> PairCombo
//   hold all three together    (RESET_MS)                        -> ResetCombo
//
// Once two buttons are down together, nothing fires for the single buttons
// until all are released, so a combo never also records a mood.
#pragma once

#include <cstdint>

namespace mb
{

  class Buttons
  {
  public:
    static constexpr int COUNT = 3;
    static constexpr uint32_t DEBOUNCE_MS = 30;
    static constexpr uint32_t PAIR_MS = 3000;
    static constexpr uint32_t RESET_MS = 10000;

    enum class Kind : uint8_t
    {
      None,
      Press,
      PairCombo,
      ResetCombo
    };
    struct Gesture
    {
      Kind kind = Kind::None;
      int button = -1;
    };

    // raw[i] = true while button i is pressed (after any inversion).
    Gesture update(const bool raw[COUNT], uint32_t now)
    {
      Gesture g;
      int down = 0;
      for (int i = 0; i < COUNT; i++)
      {
        Btn &b = btn_[i];
        if (raw[i] != b.raw)
        {
          b.raw = raw[i];
          b.changedAt = now;
        }
        if (now - b.changedAt >= DEBOUNCE_MS && b.raw != b.down)
        {
          b.down = b.raw;
          if (!b.down && !comboSeen_ && g.kind == Kind::None)
            g = {Kind::Press, i};  // however long it was held
        }
        if (b.down)
          down++;
      }

      if (down >= 2 && !comboSeen_)
      {
        comboSeen_ = true;
        comboStart_ = now;
        comboFired_ = 0;
      }
      if (comboSeen_)
      {
        if (down == 0)
        {
          comboSeen_ = false;
          return g;
        }
        bool all = btn_[0].down && btn_[1].down && btn_[2].down;
        bool pair = btn_[0].down && btn_[2].down && !btn_[1].down;
        uint32_t held = now - comboStart_;
        if (all && held >= RESET_MS && comboFired_ < 2)
        {
          comboFired_ = 2;
          return {Kind::ResetCombo, -1};
        }
        if (pair && held >= PAIR_MS && comboFired_ < 1)
        {
          comboFired_ = 1;
          return {Kind::PairCombo, -1};
        }
        if (!all && !pair)
          comboStart_ = now; // a different pair: restart the count
        return {};
      }
      return g;
    }

    bool isDown(int i) const { return btn_[i].down; }
    bool comboHeld() const { return comboSeen_; }

  private:
    struct Btn
    {
      bool raw = false, down = false;
      uint32_t changedAt = 0;
    };
    Btn btn_[COUNT];
    bool comboSeen_ = false;
    uint32_t comboStart_ = 0;
    uint8_t comboFired_ = 0;
  };

} // namespace mb
