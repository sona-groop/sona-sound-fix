#!/usr/bin/env bash
# Sound fix installer, made 2026-12-18.
#
# What it sets up, for the person running it (no sudo needed):
# 1. Programs stop remembering their own sound output, so speech can
#    no longer get stuck on an HDMI output with nothing plugged in.
# 2. A background helper (headphone-jack-switch) that:
#    - moves sound off any HDMI output that has nothing plugged in,
#    - switches to a headset when you plug one in (round jack, USB or
#      Bluetooth),
#    - goes back to another headset or the speakers when you unplug.
#
# It does not restart the sound system, so the screen reader keeps
# talking. Running it again is safe; it just puts the files back.
#
# To undo:
#   systemctl --user disable --now headphone-jack-switch
#   rm ~/.local/bin/headphone-jack-switch
#   rm ~/.config/systemd/user/headphone-jack-switch.service
#   rm ~/.config/wireplumber/wireplumber.conf.d/70-no-stuck-outputs.conf
#   wpctl settings --save node.stream.restore-target true
#
# Note: the helper knows this laptop's sound card by name. On another
# computer the HDMI guard and USB/Bluetooth switching still work, but the
# round-jack part needs the card names inside it changed.

set -eu

say() {
  echo "$1"
  command -v spd-say >/dev/null 2>&1 && spd-say -w "$1" || true
}

mkdir -p "$HOME/.local/bin" "$HOME/.config/systemd/user" \
         "$HOME/.config/wireplumber/wireplumber.conf.d"

cat > "$HOME/.local/bin/headphone-jack-switch" <<'END_OF_FILE'
#!/usr/bin/env bash
# Switch sound to a wired headset when it is plugged into the round
# 3.5 mm headphone jack, and back to the laptop speaker when it is
# unplugged. On this laptop the speaker and the jack are in two
# different sound card settings ("profiles"), so the computer did not
# switch by itself.
#
# When plugged in: headset profile, headset is the default output,
# headset microphone (Mic2) is the default microphone, and every
# playing sound (Linda, speech, TeamTalk) moves to the headset.
# When unplugged: the same, back to the speaker and built-in mic (Mic1).
# It only acts when the jack changes, so it never fights a choice you
# make by hand, and it leaves the microphone alone while the
# SteelSeries headset's stereo microphone is in use.
#
# Guard (added 2026-12-18): sound kept jumping to an HDMI output with
# nothing plugged in, and Linda went silent. Whenever a sound starts or
# the default output changes, any sound on an HDMI output that has
# nothing plugged in is moved to the headphones or the speaker.
#
# USB and Bluetooth headsets (added 2026-12-18): when one is plugged in
# or connects, it becomes the default and every sound moves to it. When
# it goes away, sound goes to another USB or Bluetooth headset if one
# is still there, else the wired headset in the jack, else the speaker.
# The same rule is used when the round jack is unplugged.

set -u
PATH=/run/current-system/sw/bin:$PATH

CARD=alsa_card.pci-0000_00_1f.3-platform-skl_hda_dsp_generic
BASE=alsa_output.pci-0000_00_1f.3-platform-skl_hda_dsp_generic
IN=alsa_input.pci-0000_00_1f.3-platform-skl_hda_dsp_generic
PROFILE_HEADSET='HiFi (HDMI1, HDMI2, HDMI3, Headphones, Mic1, Mic2)'
PROFILE_SPEAKER='HiFi (HDMI1, HDMI2, HDMI3, Mic1, Mic2, Speaker)'

jack_state() {
  # Prints "in" or "out" from the Headphones port of the card.
  local line
  line="$(pactl list cards 2>/dev/null | grep -m1 -E '\[Out\] Headphones:')"
  [ -z "$line" ] && { echo unknown; return; }
  case "$line" in
    *"not available"*) echo out ;;
    *"available"*) echo in ;;
    *) echo unknown ;;
  esac
}

wait_for_sink() {
  local i
  for i in $(seq 1 20); do
    pactl list short sinks 2>/dev/null | grep -Fq "$1" && return 0
    sleep 0.25
  done
  return 1
}

move_all_to() {
  local s
  for s in $(pactl list short sink-inputs 2>/dev/null | awk '{print $1}'); do
    pactl move-sink-input "$s" "$1" 2>/dev/null || true
  done
}

apply() {
  local sink profile mic
  if [ "$1" = in ]; then
    profile="$PROFILE_HEADSET"; sink="$BASE.HiFi__Headphones__sink"; mic="$IN.HiFi__Mic2__source"
  else
    profile="$PROFILE_SPEAKER"; sink="$BASE.HiFi__Speaker__sink"; mic="$IN.HiFi__Mic1__source"
  fi
  pactl set-card-profile "$CARD" "$profile" 2>/dev/null || true
  wait_for_sink "$sink" || return
  pactl set-default-sink "$sink" 2>/dev/null || true
  move_all_to "$sink"
  if ! pactl list short sources 2>/dev/null | grep -q 'headset_stereo_mic'; then
    pactl set-default-source "$mic" 2>/dev/null || true
  fi
}

dead_hdmi_sinks() {
  # Prints HDMI outputs whose port says nothing is plugged in.
  pactl list sinks 2>/dev/null | awk '
    /^\tName: /{name=$2}
    /\[Out\] HDMI[0-9]*:.*not available/{if (name ~ /HDMI/) print name}'
}

guard_hdmi() {
  local dead good s sink
  dead="$(dead_hdmi_sinks)"
  [ -z "$dead" ] && return
  if [ "$(jack_state)" = in ]; then good="$BASE.HiFi__Headphones__sink"
  else good="$BASE.HiFi__Speaker__sink"; fi
  pactl list short sinks 2>/dev/null | grep -Fq "$good" || return
  if grep -Fxq "$(pactl get-default-sink 2>/dev/null)" <<<"$dead"; then
    pactl set-default-sink "$good" 2>/dev/null || true
  fi
  while read -r s sink _; do
    [ -n "$s" ] || continue
    if grep -Fxq "$sink" <<<"$dead"; then
      pactl move-sink-input "$s" "$good" 2>/dev/null || true
    fi
  done < <(pactl list short sink-inputs 2>/dev/null | awk '{print $1, $2}' | while read -r id idx; do
      echo "$id $(pactl list short sinks | awk -v i="$idx" '$1==i{print $2}')"; done)
}

external_sinks() {
  pactl list short sinks 2>/dev/null | awk '$2 ~ /^(alsa_output\.usb-|bluez_output\.)/{print $2}'
}

# Wait for a new headset's output, make it the default, move all sound.
use_external() {
  wait_for_sink "$1" || return
  sleep 0.5
  pactl set-default-sink "$1" 2>/dev/null || true
  move_all_to "$1"
}

# Something was unplugged: make sure sound is on something real.
fallback_check() {
  local ext def
  sleep 0.7
  def="$(pactl get-default-sink 2>/dev/null)"
  ext="$(external_sinks | tail -n1)"
  if [ -n "$ext" ]; then
    grep -Fxq "$def" <<<"$(external_sinks)" || use_external "$ext"
    return
  fi
  local st; st="$(jack_state)"
  [ "$st" = unknown ] && return
  local want
  if [ "$st" = in ]; then want="$BASE.HiFi__Headphones__sink"
  else want="$BASE.HiFi__Speaker__sink"; fi
  [ "$def" != "$want" ] && apply "$st"
}

last="$(jack_state)"
# At start, make the profile match the jack in case it changed while off.
if [ -n "$(external_sinks)" ]; then
  use_external "$(external_sinks | tail -n1)"
elif [ "$last" != unknown ]; then
  apply "$last"
fi
guard_hdmi

while true; do
  while IFS= read -r ev; do
    case "$ev" in
      *" on card "*)
        now="$(jack_state)"
        if [ "$now" != unknown ] && [ "$now" != "$last" ]; then
          sleep 0.5   # let the plug settle
          now="$(jack_state)"
          if [ "$now" != unknown ] && [ "$now" != "$last" ]; then
            if [ "$now" = out ] && [ -n "$(external_sinks)" ]; then
              pactl set-card-profile "$CARD" "$PROFILE_SPEAKER" 2>/dev/null || true
              use_external "$(external_sinks | tail -n1)"
            else
              apply "$now"
            fi
            last="$now"
          fi
        fi
        ;;
      *"'new' on sink #"*)
        id="${ev##*#}"
        name="$(pactl list short sinks 2>/dev/null | awk -v i="$id" '$1==i{print $2}')"
        case "$name" in
          alsa_output.usb-*|bluez_output.*) use_external "$name" ;;
          *) guard_hdmi ;;
        esac
        ;;
      *"'remove' on sink #"*)
        fallback_check
        guard_hdmi
        ;;
      *" on sink-input "*|*"on server"*)
        guard_hdmi
        ;;
    esac
  done < <(pactl subscribe 2>/dev/null)
  sleep 2   # sound server restarted; reconnect
  last="$(jack_state)"
done
END_OF_FILE
chmod +x "$HOME/.local/bin/headphone-jack-switch"

cat > "$HOME/.config/systemd/user/headphone-jack-switch.service" <<'END_OF_FILE'
# Moves sound to a wired headset when it is plugged into the 3.5 mm
# headphone jack, and back to the laptop speaker when it is unplugged.
# The work is done by ~/.local/bin/headphone-jack-switch. To undo it:
#   systemctl --user disable --now headphone-jack-switch
[Unit]
Description=Keep sound on the right output: headsets when plugged in, speaker otherwise, never a dead HDMI
After=pipewire.service wireplumber.service
BindsTo=pipewire.service

[Service]
ExecStart=%h/.local/bin/headphone-jack-switch
Restart=always
RestartSec=3

[Install]
WantedBy=pipewire.service default.target
END_OF_FILE

cat > "$HOME/.config/wireplumber/wireplumber.conf.d/70-no-stuck-outputs.conf" <<'END_OF_FILE'
# Do not remember which sound output each program used.
# Saved choices kept sending Linda and speech to an HDMI output with
# nothing plugged in, and the screen reader went silent (five times).
# Programs now always follow the default output.
wireplumber.settings = {
  node.stream.restore-target = false
}
END_OF_FILE

# Apply the "do not remember outputs" setting now, without a restart.
wpctl settings --save node.stream.restore-target false >/dev/null 2>&1 || true

systemctl --user daemon-reload
systemctl --user enable headphone-jack-switch.service >/dev/null 2>&1
systemctl --user restart headphone-jack-switch.service

sleep 2
if systemctl --user is-active --quiet headphone-jack-switch.service; then
  say "Sound fix installed and running."
else
  say "Sound fix files are installed, but the helper did not start."
  exit 1
fi
