LogCam v1.0

Build: push to GitHub, run the "Build IPA" workflow (Actions tab), download the **LogCam-ipa** artifact (kept 30 days).
Install: Sideloadly / AltStore / TrollStore with a free Apple ID (re-sign every 7 days) or paid Developer account (1 year).
Recordings: Photos and Files > On My iPhone > LogCam. Imported LUTs live in Files > LogCam > LUTs.

Log profiles (all recorded as 10-bit HEVC, each with its own gamut):
Apple Log (Rec.2020), Apple Log 2 (Apple Wide Gamut), S-Log3 (S-Gamut3.Cine), V-Log (V-Gamut),
ARRI LogC4 (ARRI Wide Gamut 4), RED Log3G10 (REDWideGamutRGB), Blackmagic Film Gen 5 (BMD Wide Gamut Gen 5),
F-Log2 (F-Gamut, Rec.2020 primaries), N-Log (Rec.2020), DaVinci Intermediate (DaVinci Wide Gamut),
ACEScct (ACES AP1), HLG (no log).
Each clip also gets a .txt note next to it naming the profile to use as input in your grading software.

Monitor: LOG shows the flat image being recorded. REC.709 shows a built-in view transform. LUT applies your 3D .cube file to the log image (monitor only, the file stays flat).

Quality (RES panel) sets the HEVC bitrate. Log output is dithered to avoid banding. INFO panel lists what the camera supports; COPY it to share.

Profile checks: PROFILE_CHECKS.txt shows the shipped curve and gamut numbers compared against the colour-science reference library. tools/verify_profiles.py re-runs the check (pip install colour-science).
Open gate: picks a true 4K-size 4:3 picture (about 4032x3024). If the phone only has an 8-bit source at that size, the app uses it and shows a message. RES panel > "10-bit sources only" turns that off.
Controls: left buttons toggle zebra, peaking, histogram, grid and the monitor view. ALL AUTO under REC resets exposure, white balance and focus. Shutter, ISO and WB panels have one-tap presets.

RAW test: INFO panel > RAW TEST tries three camera setups (current, photo preset, photo preset + ProRAW), and on the first one that offers RAW it takes a burst of RAW frames and reports the format, size, speed and metadata. Run it once for each resolution setting (OG, 4K, HD) and COPY the result.

RAW mode (MODE chip): records 14-bit Bayer RAW frames, develops them on the GPU (gradient-corrected demosaic, camera color matrix from the frame's DNG data, lens-shading fix when provided), applies the selected log profile and writes 10-bit HEVC. Open gate = 4032x3024, 4K = centre crop 3840x2160. Frame rate follows what the phone delivers; the top bar shows captured fps. Frames are placed on a constant frame-rate timeline, duplicating a frame when the phone is slower than the chosen rate.

---

### iPhone 12 Pro Max (and older) support

| Mode | iPhone 12 Pro Max | iPhone 13 Pro+ |
|------|-------------------|----------------|
| **VIDEO** | 8-bit SDR → log conversion (more banding in shadows) | 10-bit HLG → log (clean) |
| **RAW** | 14-bit Bayer → 10-bit HEVC ✓ (12-24 fps) | 14-bit Bayer → 10-bit HEVC ✓ (up to 30 fps) |
| **Apple Log 2** | Works in both modes | Works in both modes |
| **All 12 profiles** | Work in both modes | Work in both modes |

**Auto-detection:** The app detects your device on launch (INFO panel shows "Device: iPhone13,4" and "10-bit HLG: NO"). On pre-13 Pro devices:
- "10-bit sources only" toggle is hidden (not applicable)
- RAW fps defaults to 24 max (12/15/24 options)
- VIDEO mode shows "8-bit SDR source" badge

### GitHub Actions build (no Mac needed)

1. Fork/push this repo to GitHub
2. Go to **Actions** tab → **Build IPA** → **Run workflow**
3. Wait ~5-10 min → download **LogCam-ipa** artifact
4. Install via Sideloadly/AltStore/TrollStore

The workflow builds an **unsigned IPA** (CODE_SIGNING_ALLOWED=NO) — perfect for sideloading with a free Apple ID.
