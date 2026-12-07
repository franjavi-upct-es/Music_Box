// Copy to box_secrets.h (git-ignored) and fill in. Only the Wi-Fi firmware uses these.
// The phone and the box must join the same private 2.4 GHz Wi-Fi, without client isolation.
#pragma once
#define BOX_WIFI_SSID ""
#define BOX_WIFI_PASSWORD ""
// LAN API key, at least 12 characters (e.g. `openssl rand -hex 8`). The app and the
// box's browser page ask for it. Empty disables the music endpoints.
#define BOX_LAN_API_KEY ""
