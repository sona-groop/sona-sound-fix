Sona Sound Fix

Keeps your sound, and your screen reader, on the right speaker or headset.

What it does:
- Stops sound getting stuck on an HDMI output with nothing plugged in.
  If that happens anyway, the sound is moved back within a second.
- When you plug in a headset (round jack, USB or Bluetooth), sound
  switches to it.
- When you unplug it, sound goes to another headset that is still
  connected, or else back to the speakers.

It does not restart the sound system, so the screen reader keeps
talking while it installs. No sudo needed.

How to install:
  chmod +x install-sound-fix.sh
  ./install-sound-fix.sh

It says "Sound fix installed and running" when done. Running it again
is safe. How to undo it is written at the top of the script.

Note: the round-jack part is set up for one laptop's sound card
(Intel skl_hda_dsp_generic). On other computers the HDMI guard and the
USB and Bluetooth switching still work.

Tested: HDMI guard, round-jack unplug to speakers and plug back in.
Not yet tested: USB and Bluetooth headsets.
