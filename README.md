<p align="center">
  <img src="docs/hero.png" alt="Offscreen: control every Mac display from the menu bar" width="100%">
</p>

<p align="center">
  <a href="https://github.com/rafaello166/offscreen/releases/latest"><img alt="Download" src="https://img.shields.io/github/v/release/rafaello166/offscreen?label=download&color=5b5bf7"></a>
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-1f8ff0">
  <img alt="Apple Silicon and Intel" src="https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-6e6e73">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-2ea44f"></a>
</p>

# Offscreen

**A tiny, free menu bar app that controls your Mac's displays: on and off, brightness, contrast, volume, resolution, mirroring and more.**

Plugged your MacBook into a monitor but only want to use one screen right now?
macOS has no button for that, and it cannot change the brightness of most external
monitors either. You reach for the buttons under the monitor, or pay for a big display
utility. Offscreen puts it all in one small menu: no trial, no account, no subscription,
no tracking.

<p align="center">
  <img src="docs/screenshot-light.png" alt="Offscreen in light mode" width="45%">
  &nbsp;
  <img src="docs/screenshot-dark.png" alt="Offscreen in dark mode" width="45%">
</p>

## Features

- **One switch per display.** The monitor goes dark for macOS, windows move to the screens you keep.
- **Works on the built-in screen too.** Use only the external monitor with the lid open.
- **Never leaves you in the dark.** Offscreen refuses to turn off your last working screen.
- **Safe by design.** Changes last for the current session only. A restart, log out, or re-plugging the cable brings every display back.
- **Real monitor brightness, contrast and volume.** Offscreen talks to the monitor over the cable (DDC/CI), so the sliders move the monitor's own settings. Apple Silicon only, and the monitor has to support it.
- **Switch the monitor's input** (HDMI, DisplayPort, USB-C) from the menu, without reaching for the buttons under the screen.
- **Extra dim** makes any screen darker than its lowest brightness, for late nights, plus a **warmth** slider that takes out the blue.
- **XDR brightness boost** on the built-in Liquid Retina XDR screen: push past the usual limit for HDR photos and video. (Uses more battery while it is on.)
- **Resolution and refresh rate**, including sharp HiDPI sizes and the hidden ones System Settings does not show. Type in any size the display supports. A new resolution goes back by itself after 15 seconds unless you click **Keep**, so a black screen is never permanent.
- **Mirror** the main display, **make another display the main one**, or **use only this one**, each with one click.
- **Presets.** Save a full setup (which screens are on, brightness, warmth, inputs) and switch to it in one click or one command.
- **Keyboard shortcuts** for the things you do most, like turning the externals off and everything back on.
- **Keep displays awake** during a film, a presentation or a long download.
- **Turn all on** button, plus **Open at login**.
- **Real monitor names**, even for displays that are switched off (read from the monitor itself).
- **Command line** included, for Shortcuts, scripts, and keyboard launchers.
- **Universal app**, about 1 MB, native Swift and SwiftUI. No account, no tracking, no network.

## Install

1. Download `Offscreen-x.y.z.zip` from the [latest release](https://github.com/rafaello166/offscreen/releases/latest).
2. Unzip it and drag **Offscreen.app** to **Applications**.
3. Open it. The first time, macOS will say it cannot check the developer, because this free app is not notarized by Apple. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.

   Or, in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Offscreen.app
   ```

Look for the two-screens icon in the menu bar. On a MacBook with a notch and many menu bar icons, it may hide behind the notch: quit another menu bar app or hold <kbd>⌘</kbd> and drag icons to make room.

## Command line

The app doubles as a command line tool:

```bash
alias offscreen=/Applications/Offscreen.app/Contents/MacOS/Offscreen

offscreen list            # on   1  Built-in Retina Display  1512 × 982  (built-in, main)
                          # off  5  BenQ PD2706QN            Off
offscreen off BenQ        # turn a display off (name, part of a name, or ID)
offscreen on BenQ         # turn it back on
offscreen on all          # turn every display back on
offscreen toggle BenQ     # flip it
offscreen only BenQ       # keep this one on, turn the others off
offscreen main BenQ       # move the menu bar and Dock to it
offscreen mirror BenQ on  # show the main display's picture on it (or: off)

offscreen brightness BenQ 60        # 0 to 100; leave the number out to read it
offscreen contrast BenQ 50
offscreen volume BenQ 30
offscreen input BenQ hdmi 1         # switch the monitor's input (or usb-c, displayport)

offscreen modes BenQ                # every resolution and refresh rate, hidden ones too
offscreen mode BenQ 1920x1080@60    # switch to one; add "hidpi" for the sharp version
offscreen mode BenQ 3008x1692       # any size the display supports, not just the listed ones

offscreen dim BenQ 30               # extra dim, warmth and XDR boost (0 to 100)
offscreen warmth BenQ 40            # these need the menu bar app to be open
offscreen xdr 1 80                  # XDR boost on the built-in screen

offscreen preset                    # list saved setups
offscreen preset Night              # switch to one
offscreen preset save Night         # save the current setup under a name
```

Handy with the Shortcuts app: add a **Run Shell Script** action with `offscreen toggle BenQ` and give it a keyboard shortcut.

## How it works

macOS can disable a connected display internally (it does this itself, for example in mirroring and clamshell mode),
but there is no public button for it. Offscreen calls that same CoreGraphics switch (`CGSConfigureDisplayEnabled`)
inside a standard display configuration transaction, applied with `kCGConfigureForSession`. The off state is never
written to your system display settings, which is why a restart always brings every display back. (A resolution you
keep, and your choice of main display, are saved, the same as in System Settings.)

Monitor sliders and input switching use DDC/CI, the standard control channel inside HDMI, DisplayPort and USB-C cables.
After each change Offscreen reads the value back, and tells you if the monitor ignored it. **Extra dim** and **warmth**
scale the colour table of the screen and end when you quit the app. The **XDR boost** asks macOS for extra brightness
headroom on the built-in screen and holds it with a tiny hidden HDR layer, so it also ends when you quit.

Resolutions, including the hidden and scaled ones System Settings hides, come from CoreGraphics; a size you type in is
matched against the ones the display actually reports.

Displays that are switched off disappear from the normal display list, so Offscreen finds them again through
CoreGraphics and reads their real names from the hardware registry (EDID).

Because some of this uses private macOS functions, a future macOS update could change them. If that happens,
Offscreen shows a clear message instead of doing anything unexpected.

## Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`), no full Xcode required.

```bash
git clone https://github.com/rafaello166/offscreen.git
cd offscreen
./scripts/build-app.sh        # creates dist/Offscreen.app and a release zip
open dist/Offscreen.app
```

With an external display connected, `swift run Offscreen --self-test` checks the sliders, dimming and
resolution safety timer on your hardware and then restores your settings. `--self-test-menu` clicks through the real menu.

The README pictures come from the real interface: `dist/Offscreen.app/Contents/MacOS/Offscreen --render-screenshots docs`.

## Tested on

- MacBook Pro (Apple M5 Pro), macOS 27.3, with a BenQ PD2706QN monitor over USB-C.
  Everything above works there, except that this BenQ keeps contrast locked in its current picture mode. Extra features are not tested on Intel Macs, and DDC sliders do not work there.

Tried it on another setup? Open an issue and tell us how it went.

## FAQ

**Why are there no brightness, contrast or volume sliders for my monitor?**
The monitor did not answer over DDC/CI. Look for a "DDC/CI" option in the monitor's own menu and turn it on. Some hubs, docks and adapters block it too. Two identical monitors are also skipped, because Offscreen could not tell which one it is changing. **Extra dim** works in every case.

**A slider jumped back. Why?**
The monitor refused the change. Many monitors lock contrast or brightness in certain picture modes (HDR, sRGB, M-book and so on).

**I switched the input but nothing happened.**
Some monitors ignore an input change over the cable, or only accept it for an input that already has a live signal. If it does not take, use the monitor's own input button.

**What is the XDR boost, and does it cost battery?**
On a MacBook with a Liquid Retina XDR screen it pushes brightness past the normal cap, so HDR photos and video look their best. It is brighter than usual, so it uses more battery while it is on. Turn it back to zero, or quit Offscreen, to stop.

**Is the monitor physically powered off?**
No. macOS stops sending it a picture, so most monitors go to standby after a few seconds. Use the monitor's own power button if you want it fully off.

**My screen did not come back. What now?**
Click **Turn all on**, run `offscreen on all`, re-plug the cable, or restart. Any one of these restores it.

**Does it collect any data?**
No. It makes no network connections at all.

---

## Po polsku

**Offscreen to mała, darmowa aplikacja na pasek menu do sterowania ekranami w Macu: włączanie i wyłączanie, jasność, kontrast, głośność, rozdzielczość, klonowanie obrazu i więcej.**

Podłączasz MacBooka do monitora, a chcesz w tej chwili pracować tylko na jednym ekranie? macOS nie ma do tego przycisku.
Offscreen daje osobny przełącznik dla każdego ekranu, za darmo, bez wersji próbnej i bez konta.

- **Wyłączasz dowolny ekran**, także wbudowany, a okna przenoszą się na ekrany, które zostają.
- **Ostatni działający ekran zawsze zostaje włączony.**
- **Restart, wylogowanie albo ponowne podłączenie kabla** przywraca wszystkie ekrany.
- **Jasność, kontrast i głośność monitora** prosto z paska menu, bez szukania przycisków pod ekranem (Mac z procesorem Apple i monitor z obsługą DDC/CI).
- **Zmiana wejścia monitora** (HDMI, DisplayPort, USB-C) z menu.
- **Extra dim**: dodatkowe przyciemnienie poniżej najniższej jasności, plus suwak ciepła, który zbija niebieski.
- **Podbicie jasności XDR** na wbudowanym ekranie Liquid Retina XDR, dla zdjęć i filmów HDR (zużywa więcej baterii, gdy włączone).
- **Rozdzielczość i odświeżanie**, także ukryte rozmiary, których nie pokazują Ustawienia systemowe, oraz dowolny rozmiar wpisany ręcznie. Jeśli nie klikniesz „Keep”, po 15 sekundach wraca poprzedni obraz.
- **Klonowanie obrazu, wybór głównego ekranu** i „Use only this”, czyli tylko ten jeden ekran.
- **Presety**: zapisujesz cały układ (które ekrany włączone, jasność, ciepło, wejścia) i wracasz do niego jednym kliknięciem.
- **Skróty klawiszowe** do najczęstszych rzeczy, np. wyłączenia monitorów zewnętrznych i włączenia wszystkiego z powrotem.
- **Keep displays awake**: ekrany nie gasną podczas filmu czy prezentacji.
- **Przycisk „Turn all on”** i start razem z systemem.
- **Polecenia w Terminalu**, np. `offscreen off BenQ`, `offscreen brightness BenQ 60` i `offscreen on all`.

Instalacja: pobierz plik zip z [najnowszego wydania](https://github.com/rafaello166/offscreen/releases/latest),
przeciągnij aplikację do folderu Aplikacje, a przy pierwszym uruchomieniu kliknij
**Ustawienia systemowe → Prywatność i ochrona → Otwórz mimo to**.

## License

[MIT](LICENSE). Free for everyone, forever.
