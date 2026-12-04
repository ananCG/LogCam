LogCam v0.8

Build: push to GitHub, run the "Build IPA" workflow, download the LogCam-ipa artifact.
Install: Sideloadly or AltStore with a free Apple ID, re-sign every 7 days.
Recordings: Photos and Files > On My iPhone > LogCam. Imported LUTs live in Files > LogCam > LUTs.

Log profiles (all recorded as 10-bit HEVC, each with its own gamut):
Apple Log (Rec.2020), Apple Log 2 (Apple Wide Gamut), S-Log3 (S-Gamut3.Cine), V-Log (V-Gamut),
ARRI LogC4 (ARRI Wide Gamut 4), RED Log3G10 (REDWideGamutRGB), Blackmagic Film Gen 5 (BMD Wide Gamut Gen 5),
F-Log2 (F-Gamut, Rec.2020 primaries), N-Log (Rec.2020), DaVinci Intermediate (DaVinci Wide Gamut),
ACEScct (ACES AP1), HLG (no log).
Each clip also gets a .txt note next to it naming the profile to use as input in your grading software.

Monitor: LOG shows the flat image being recorded. REC.709 shows a built-in view transform. LUT applies your 3D .cube file to the log image (monitor only, the file stays flat).

Quality (RES panel) sets the HEVC bitrate. Log output is dithered to avoid banding. INFO panel lists what the camera supports; COPY it to share.
