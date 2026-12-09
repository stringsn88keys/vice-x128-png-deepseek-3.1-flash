#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Png,

    [string]$ViceRoot = 'E:\Emu\GTK3VICE-3.10-win64',

    [switch]$NoWarp,

    [switch]$SelfTest
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Width = 160
$Height = 200
$CellCount = 1000
$StreamLength = 1 + $CellCount * 11

# VIC-IIe / C128 Colodore palette (index 0-15).
$PaletteHex = @(
    '000000', 'FFFFFF', '96282E', '5BD6CE', '9F2DAD', '41B936', '2724C4', 'EFF347',
    '9F4815', '5E3500', 'DA5F66', '474747', '787878', '91FF84', '6864FF', 'AEAEAE'
)
[byte[]]$Palette = New-Object byte[] 48
for ($i = 0; $i -lt 16; $i++) {
    $h = $PaletteHex[$i]
    $Palette[$i * 3]     = [Convert]::ToByte($h.Substring(0, 2), 16)
    $Palette[$i * 3 + 1] = [Convert]::ToByte($h.Substring(2, 2), 16)
    $Palette[$i * 3 + 2] = [Convert]::ToByte($h.Substring(4, 2), 16)
}

# Per-cell quantizer. Returns the 11,001-byte C128 stream plus a preview.
$csharp = @'
using System;
using System.Threading.Tasks;

public static class C128Quant
{
    public class Result
    {
        public byte Background;
        public byte[] Stream;     // 1 + 1000*11
        public byte[] Sources;    // 160*200 source indices (0=bg, 1..3)
        public byte[] Preview;    // 160*200*3
    }

    public static Result Convert(byte[] rgb, byte[] pal)
    {
        const int W = 160;
        const int H = 200;
        const int CX = 40;
        const int CY = 25;
        const int CELLS = CX * CY;

        int[] dist = new int[W * H * 16];
        Parallel.For(0, W * H, i =>
        {
            int r = rgb[i * 3];
            int g = rgb[i * 3 + 1];
            int b = rgb[i * 3 + 2];
            int o = i * 16;
            for (int c = 0; c < 16; c++)
            {
                int dr = r - pal[c * 3];
                int dg = g - pal[c * 3 + 1];
                int db = b - pal[c * 3 + 2];
                dist[o + c] = dr * dr + dg * dg + db * db;
            }
        });

        int[] curErr = new int[CELLS];
        byte[] curCol = new byte[CELLS * 3];
        byte[] bestCol = new byte[CELLS * 3];
        long bestTotal = long.MaxValue;
        int bestBg = 0;

        for (int bg = 0; bg < 16; bg++)
        {
            int localBg = bg;
            Parallel.For(0, CELLS, cell =>
            {
                int cy = cell / CX;
                int cx = cell % CX;
                int bestE = int.MaxValue;
                int ba = 0, bb = 0, bc = 0;

                for (int a = 0; a < 16; a++)
                {
                    if (a == localBg) continue;
                    for (int b = a + 1; b < 16; b++)
                    {
                        if (b == localBg) continue;
                        for (int c = b + 1; c < 16; c++)
                        {
                            if (c == localBg) continue;

                            int err = 0;
                            for (int yy = 0; yy < 8; yy++)
                            {
                                int row = (cy * 8 + yy) * W + cx * 4;
                                for (int xx = 0; xx < 4; xx++)
                                {
                                    int o = (row + xx) * 16;
                                    int m = dist[o + localBg];
                                    int d = dist[o + a]; if (d < m) m = d;
                                    d = dist[o + b]; if (d < m) m = d;
                                    d = dist[o + c]; if (d < m) m = d;
                                    err += m;
                                }
                                if (err >= bestE) break;
                            }

                            if (err < bestE)
                            {
                                bestE = err;
                                ba = a; bb = b; bc = c;
                            }
                        }
                    }
                }

                curErr[cell] = bestE;
                curCol[cell * 3] = (byte)ba;
                curCol[cell * 3 + 1] = (byte)bb;
                curCol[cell * 3 + 2] = (byte)bc;
            });

            long total = 0;
            for (int i = 0; i < CELLS; i++) total += curErr[i];
            if (total < bestTotal)
            {
                bestTotal = total;
                bestBg = bg;
                Array.Copy(curCol, bestCol, CELLS * 3);
            }
        }

        Result res = new Result();
        res.Background = (byte)bestBg;
        res.Stream = new byte[1 + CELLS * 11];
        res.Sources = new byte[W * H];
        res.Preview = new byte[W * H * 3];
        res.Stream[0] = (byte)bestBg;

        Parallel.For(0, CELLS, cell =>
        {
            int cy = cell / CX;
            int cx = cell % CX;
            int c1 = bestCol[cell * 3];
            int c2 = bestCol[cell * 3 + 1];
            int c3 = bestCol[cell * 3 + 2];
            int off = 1 + cell * 11;
            res.Stream[off] = (byte)c1;
            res.Stream[off + 1] = (byte)c2;
            res.Stream[off + 2] = (byte)c3;

            for (int yy = 0; yy < 8; yy++)
            {
                int y = cy * 8 + yy;
                int bm = 0;
                for (int xx = 0; xx < 4; xx++)
                {
                    int pi = y * W + cx * 4 + xx;
                    int o = pi * 16;
                    int d0 = dist[o + bestBg];
                    int d1 = dist[o + c1];
                    int d2 = dist[o + c2];
                    int d3 = dist[o + c3];

                    int s = 0;
                    int m = d0;
                    if (d1 < m) { m = d1; s = 1; }
                    if (d2 < m) { m = d2; s = 2; }
                    if (d3 < m) { m = d3; s = 3; }

                    res.Sources[pi] = (byte)s;
                    bm = (bm << 2) | s;

                    int col = s == 0 ? bestBg : (s == 1 ? c1 : (s == 2 ? c2 : c3));
                    int po = pi * 3;
                    res.Preview[po]     = pal[col * 3];
                    res.Preview[po + 1] = pal[col * 3 + 1];
                    res.Preview[po + 2] = pal[col * 3 + 2];
                }
                res.Stream[off + 3 + yy] = (byte)bm;
            }
        });

        return res;
    }
}
'@

if (-not ('C128Quant' -as [type])) {
    Add-Type -TypeDefinition $csharp -Language CSharp
}

function Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "SELFTEST FAILED: $Message" }
}

function New-SyntheticRgb {
    [byte[]]$rgb = New-Object byte[] ($Width * $Height * 3)
    for ($cy = 0; $cy -lt 25; $cy++) {
        for ($cx = 0; $cx -lt 40; $cx++) {
            for ($yy = 0; $yy -lt 8; $yy++) {
                for ($xx = 0; $xx -lt 4; $xx++) {
                    # Every cell contains all four palette colors 0..3.
                    $c = 0
                    if ($xx -ge 2) { $c += 1 }
                    if ($yy -ge 4) { $c += 2 }
                    $o = ((($cy * 8 + $yy) * $Width) + ($cx * 4 + $xx)) * 3
                    $rgb[$o]     = $Palette[$c * 3]
                    $rgb[$o + 1] = $Palette[$c * 3 + 1]
                    $rgb[$o + 2] = $Palette[$c * 3 + 2]
                }
            }
        }
    }
    return ,$rgb
}

if ($SelfTest) {
    [byte[]]$rgb = New-SyntheticRgb
    $res = [C128Quant]::Convert($rgb, $Palette)

    Check ($res.Stream.Length -eq $StreamLength) "stream length $($res.Stream.Length)"
    Check ($res.Background -ge 0 -and $res.Background -le 15) "background $($res.Background)"

    for ($cell = 0; $cell -lt $CellCount; $cell++) {
        $o = 1 + $cell * 11
        [int]$c1 = $res.Stream[$o]
        [int]$c2 = $res.Stream[$o + 1]
        [int]$c3 = $res.Stream[$o + 2]
        Check ($c1 -lt 16 -and $c2 -lt 16 -and $c3 -lt 16) "cell $cell color range"
        Check ($c1 -ne $res.Background -and $c2 -ne $res.Background -and $c3 -ne $res.Background) "cell $cell bg collision"
        Check ($c1 -ne $c2 -and $c1 -ne $c3 -and $c2 -ne $c3) "cell $cell duplicate colors"

        $cx = $cell % 40
        $cy = [int][Math]::Floor($cell / 40)
        for ($r = 0; $r -lt 8; $r++) {
            [int]$bm = $res.Stream[$o + 3 + $r]
            for ($p = 0; $p -lt 4; $p++) {
                $s = ($bm -shr (6 - 2 * $p)) -band 3
                $pi = (($cy * 8 + $r) * $Width) + ($cx * 4 + $p)
                if ($pi -lt 0 -or $pi -ge $res.Sources.Length) {
                    throw "pi out of range: pi=$pi len=$($res.Sources.Length) cell=$cell r=$r p=$p cx=$cx cy=$cy"
                }
                Check ($res.Sources[$pi] -eq $s) "bitmap round-trip cell $cell row $r pixel $p"
            }
        }
    }

    for ($i = 0; $i -lt ($Width * $Height); $i++) {
        $o = $i * 3
        Check ($res.Preview[$o] -eq $rgb[$o] -and
               $res.Preview[$o + 1] -eq $rgb[$o + 1] -and
               $res.Preview[$o + 2] -eq $rgb[$o + 2]) "preview mismatch at logical pixel $i"
    }

    Write-Host 'SELFTEST OK'
    return
}

if (-not $Png) { throw 'Specify -Png <path> (or use -SelfTest).' }

$pngPath = (Resolve-Path -LiteralPath $Png -ErrorAction Stop).Path
$ViceRoot = (Resolve-Path -LiteralPath $ViceRoot -ErrorAction Stop).Path
$x128 = Join-Path $ViceRoot 'bin\x128.exe'
$petcat = Join-Path $ViceRoot 'bin\petcat.exe'
$c1541 = Join-Path $ViceRoot 'bin\c1541.exe'
if (-not (Test-Path -LiteralPath $x128)) { throw "x128.exe not found under $ViceRoot." }
if (-not (Test-Path -LiteralPath $petcat)) { throw "petcat.exe not found under $ViceRoot." }
if (-not (Test-Path -LiteralPath $c1541)) { throw "c1541.exe not found under $ViceRoot." }

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = (Get-Location).Path }
$outDir = Join-Path $scriptDir 'c128-build'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$binPath = Join-Path $outDir 'image.bin'
$basPath = Join-Path $outDir 'receiver.bas'
$prgPath = Join-Path $outDir 'receiver.prg'
$d64Path = Join-Path $outDir 'c128pic.d64'
$previewPath = Join-Path $outDir 'preview.png'

Add-Type -AssemblyName System.Drawing

# Resize to the emulator's native 320x200 raster (center-crop to cover), then fold
# each 2x1 device pair into one multicolor logical pixel.
$src = [System.Drawing.Image]::FromFile($pngPath)
try {
    $devW = 320
    $devH = 200
    $targetAspect = $devW / $devH
    $srcAspect = $src.Width / $src.Height
    if ($srcAspect -gt $targetAspect) {
        $cropH = $src.Height
        $cropW = [int][Math]::Round($src.Height * $targetAspect)
        $cropX = [int][Math]::Floor(($src.Width - $cropW) / 2)
        $cropY = 0
    }
    else {
        $cropW = $src.Width
        $cropH = [int][Math]::Round($src.Width / $targetAspect)
        $cropX = 0
        $cropY = [int][Math]::Floor(($src.Height - $cropH) / 2)
    }

    $srcRect = [System.Drawing.Rectangle]::new($cropX, $cropY, $cropW, $cropH)
    $dstRect = [System.Drawing.Rectangle]::new(0, 0, $devW, $devH)
    $devBmp = [System.Drawing.Bitmap]::new($devW, $devH, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $g = [System.Drawing.Graphics]::FromImage($devBmp)
    try {
        $g.CompositingMode = [System.Drawing.Drawing2D.CompositingMode]::SourceOver
        $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
        $g.Clear([System.Drawing.Color]::Black)
        $g.DrawImage($src, $dstRect, $srcRect, [System.Drawing.GraphicsUnit]::Pixel)
    }
    finally {
        $g.Dispose()
    }

    [byte[]]$rgb = New-Object byte[] ($Width * $Height * 3)
    for ($y = 0; $y -lt $Height; $y++) {
        for ($x = 0; $x -lt $Width; $x++) {
            $p0 = $devBmp.GetPixel($x * 2, $y)
            $p1 = $devBmp.GetPixel($x * 2 + 1, $y)
            $o = (($y * $Width) + $x) * 3
            $rgb[$o]     = [byte][Math]::Round(($p0.R + $p1.R) / 2.0)
            $rgb[$o + 1] = [byte][Math]::Round(($p0.G + $p1.G) / 2.0)
            $rgb[$o + 2] = [byte][Math]::Round(($p0.B + $p1.B) / 2.0)
        }
    }
    $devBmp.Dispose()
}
finally {
    $src.Dispose()
}

$res = [C128Quant]::Convert($rgb, $Palette)
[System.IO.File]::WriteAllBytes($binPath, $res.Stream)

# Preview: 160x200 logical pixels, doubled horizontally to 320x200.
$prevBmp = [System.Drawing.Bitmap]::new($Width, $Height, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$prevScaled = [System.Drawing.Bitmap]::new($Width * 2, $Height, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
try {
    for ($y = 0; $y -lt $Height; $y++) {
        for ($x = 0; $x -lt $Width; $x++) {
            $o = (($y * $Width) + $x) * 3
            $col = [System.Drawing.Color]::FromArgb($res.Preview[$o], $res.Preview[$o + 1], $res.Preview[$o + 2])
            $prevBmp.SetPixel($x, $y, $col)
        }
    }
    $pg = [System.Drawing.Graphics]::FromImage($prevScaled)
    try {
        $pg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
        $pg.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
        $pg.DrawImage($prevBmp, 0, 0, $Width * 2, $Height)
    }
    finally {
        $pg.Dispose()
    }
    $prevScaled.Save($previewPath, [System.Drawing.Imaging.ImageFormat]::Png)
}
finally {
    $prevBmp.Dispose()
    $prevScaled.Dispose()
}

# BASIC 7.0 receiver. Keywords must be lowercase for petcat to tokenize them.
# It reads the 11,001-byte graphic stream from a SEQ file on device 8 and draws it.
$receiverText = @'
10 graphic 3,1
20 dim bm(7)
30 open 1,8,2,"image,s,r"
40 gosub 600: color 0,b+1
50 for c=0 to 999
60 gosub 600: c1=b
70 gosub 600: c2=b
80 gosub 600: c3=b
90 for r=0 to 7
100 gosub 600: bm(r)=b
110 next r
120 color 1,c1+1: color 2,c2+1: color 3,c3+1
130 x0=(c-40*int(c/40))*4: y0=int(c/40)*8
140 for r=0 to 7
150 d=bm(r): w=64
160 for p=0 to 3
170 s=int(d/w)-4*int(d/(w*4))
180 if s>0 then draw s,x0+p,y0+r
190 w=w/4
200 next p
210 next r
220 next c
230 close 1
240 end
600 rem read one byte from the seq file
610 get#1,a$: b=0: if a$<>"" then b=asc(a$)
620 return
'@

[System.IO.File]::WriteAllText($basPath, $receiverText, [System.Text.Encoding]::ASCII)
& $petcat -w70 -f -o $prgPath -- $basPath
if ($LASTEXITCODE -ne 0) { throw "petcat failed with exit code $LASTEXITCODE." }

$prg = [System.IO.File]::ReadAllBytes($prgPath)
if ($prg.Length -lt 2 -or $prg[0] -ne 1 -or $prg[1] -ne 0x1C) {
    throw 'petcat output does not start with the C128 BASIC load address $1C01.'
}

Write-Host "Background color index: $($res.Background)"
Write-Host "Payload: $($res.Stream.Length) bytes -> $binPath"
Write-Host "Receiver: $prgPath"
Write-Host "Preview:  $previewPath"

# Build a disk image containing the receiver PRG and the graphic data as a SEQ file.
if (Test-Path -LiteralPath $d64Path) { Remove-Item -LiteralPath $d64Path -Force }

$c1541Out = & $c1541 -format 'c128pic,01' d64 $d64Path 2>&1
if ($LASTEXITCODE -ne 0) { throw "c1541 -format failed (exit $LASTEXITCODE): $c1541Out" }
$c1541Out = & $c1541 -attach $d64Path -write $prgPath receiver 2>&1
if ($LASTEXITCODE -ne 0) { throw "c1541 -write receiver failed (exit $LASTEXITCODE): $c1541Out" }
$c1541Out = & $c1541 -attach $d64Path -write $binPath image,s 2>&1
if ($LASTEXITCODE -ne 0) { throw "c1541 -write image failed (exit $LASTEXITCODE): $c1541Out" }

$argLine = "-autostart `"$d64Path`:receiver`" -trapdevice8"
if (-not $NoWarp) { $argLine = "-warp $argLine" }

Write-Host "Launching: $x128 $argLine"
$proc = Start-Process -FilePath $x128 -ArgumentList $argLine -PassThru
Start-Sleep -Seconds 2
Write-Host "Launched x128 (PID $($proc.Id)). The receiver reads the SEQ stream and draws the image."
Write-Host "Disk image: $d64Path"
