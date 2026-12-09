# PNG → Commodore 128 multicolor bitmap (VICE x128)

`Convert-PngToC128.ps1` converts a PNG into a Commodore 128 VIC-IIe multicolor
bitmap. It chooses a global background color plus the best three of the other
15 palette colors for every 4×8 cell, then feeds the resulting 11,001-byte
graphic stream to a small C128 BASIC 7.0 receiver. The receiver reads the stream
and draws the image with `COLOR`/`DRAW`.

![Baboon rendered in VICE x128](docs/baboon-c128.png)

*The 512×512 `baboon.png` rendered by `x128` as a 160×200 C128 multicolor bitmap.*

## Requirements

- Windows PowerShell 7+
- VICE 3.10 GTK3 (x64), by default at `E:\Emu\GTK3VICE-3.10-win64`
- VICE's `petcat.exe` and `c1541.exe` (both ship with VICE 3.10)

Use `-ViceRoot` to point at a different VICE installation.

## Usage

```powershell
# Render a PNG. Warp is on by default because the DRAW loop is slow.
.\Convert-PngToC128.ps1 -Png .\baboon.png

# Use another VICE installation
.\Convert-PngToC128.ps1 -Png .\baboon.png -ViceRoot 'D:\Emu\GTK3VICE-3.10-win64'

# Render at normal emulator speed (much slower)
.\Convert-PngToC128.ps1 -Png .\baboon.png -NoWarp

# Check the converter only; launches nothing
.\Convert-PngToC128.ps1 -SelfTest
```

The script launches `x128.exe`, autostarts the receiver, and leaves the emulator
running so the finished image stays on screen.

## How it works

1. The PNG is composited and resized to the emulator's 320×200 raster
   (center-cropped to cover), then each 2×1 device pair is folded into one
   160×200 multicolor logical pixel.
2. For every 4×8 cell, the converter evaluates each of the 16 global background
   candidates and the best three of the other 15 VIC-IIe (Colodore) colors by
   squared RGB error.
3. It emits the stream: one background byte, then 1000 records of
   `c1, c2, c3, bitmap[0..7]` — 11,001 bytes total.
4. `receiver.bas` is tokenized to C128 BASIC 7.0 with `petcat -w70` and placed on
   a generated D64 together with the stream as the SEQ file `IMAGE`.
5. `x128` autostarts the receiver. BASIC opens `IMAGE,S,R`, reads each cell, and
   draws it with `COLOR 1/2/3` and `DRAW`; background pixels are skipped.

## Generated files

All under `c128-build/`:

| File | Purpose |
|---|---|
| `c128pic.d64` | Bootable disk image containing the receiver and the graphic stream |
| `image.bin` | Raw 11,001-byte graphic stream |
| `receiver.bas` | C128 BASIC 7.0 source |
| `receiver.prg` | Tokenized receiver (load address `$1C01`) |
| `preview.png` | Quantized 160×200 result, scaled ×2 horizontally |

`docs/baboon-c128.png` is the screenshot of the completed render in `x128`.

## Transport note

The original design used VICE's emulated user-port RS-232 over TCP/COM. Output
from the emulated C128 worked, but VICE 3.10's user-port RS-232 **input**
consistently garbled PC→C128 bytes at 2400 baud and below. The script therefore
uses a disk-backed SEQ stream, which BASIC can read reliably with `GET#`; the
rendering still happens in BASIC via `COLOR`/`DRAW`. VICE's binary monitor on
TCP 6502 is a debugger protocol and cannot be opened from BASIC.

## Verification

- `.\Convert-PngToC128.ps1 -SelfTest` checks the per-cell quantizer round-trip,
  palette/source encoding, and the 11,001-byte stream layout.
- `docs/baboon-c128.png` shows the completed render running in VICE `x128`.
- `c128-build/preview.png` shows the quantized result before it is transferred.
