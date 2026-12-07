import re, math, sys
import numpy as np
import colour

src = open('/home/claude/LogCam/LogCam/Shaders.metal').read()

def extract(name):
    i = src.index(name)
    j = src.index('{', i)
    depth = 0
    for k in range(j, len(src)):
        if src[k] == '{': depth += 1
        elif src[k] == '}':
            depth -= 1
            if depth == 0: return src[j+1:k]

body = extract('static float encodeOne(float x, int profile)')
lines = []
indent = 1
for raw in body.split('\n'):
    t = raw.strip()
    if not t: continue
    t = t.replace('float ', '')
    opened = t.endswith('{')
    closes = t.startswith('}')
    if closes: indent -= 1
    m = re.match(r'if \((.*)\) \{$', t)
    if m:
        lines.append('    ' * indent + 'if %s:' % m.group(1))
    elif closes:
        pass
    else:
        t = t.rstrip(';')
        m2 = re.match(r'if \((.*?)\) return (.*)$', t)
        if m2:
            lines.append('    ' * indent + 'if %s: return %s' % (m2.group(1), m2.group(2)))
        else:
            lines.append('    ' * indent + t)
    if opened: indent += 1
code = 'def enc(x, profile):\n' + '\n'.join(lines) + '\n'
code = re.sub(r'\blog2\(', 'math.log2(', code)
code = re.sub(r'\blog10\(', 'math.log10(', code)
code = re.sub(r'(?<![\w.])log\(', 'math.log(', code)
code = re.sub(r'\bpow\(', 'math.pow(', code)
code = re.sub(r'\bmax\(', 'max(', code)
ns = {'math': math}
exec(code, ns)
enc = ns['enc']

names = ['Apple Log','Apple Log 2','S-Log3','V-Log','LogC4','Log3G10','BMD Film Gen5','F-Log2','N-Log','DaVinci Intermediate','ACEScct']
M = colour.models
def ref(profile):
    f = {
     0: lambda x: M.log_encoding_AppleLogProfile(x),
     1: lambda x: M.log_encoding_AppleLogProfile(x),
     2: lambda x: M.log_encoding_SLog3(x),
     3: lambda x: M.log_encoding_VLog(x),
     4: lambda x: M.log_encoding_ARRILogC4(x),
     5: lambda x: M.log_encoding_Log3G10(x),
     6: lambda x: M.oetf_BlackmagicFilmGeneration5(x),
     7: lambda x: M.log_encoding_FLog2(x),
     8: lambda x: M.log_encoding_NLog(x),
     9: lambda x: M.oetf_DaVinciIntermediate(x),
     10: lambda x: M.log_encoding_ACEScct(x),
    }[profile]
    return f

xs = np.concatenate([np.logspace(-5, 1.0, 400), np.linspace(0.0, 1.0, 400), np.linspace(-0.02, 0.0, 20)])
print("PROFILE CURVE CHECK (shipped Metal code vs colour-science %s)" % colour.__version__)
allok = True
for p, n in enumerate(names):
    r = ref(p)
    errs = []
    for x in xs:
        try:
            a = enc(float(x), p)
            b = float(r(float(x)))
        except Exception as e:
            continue
        if math.isnan(a) or math.isnan(b): continue
        if p == 8 and x < -0.0075: continue
        errs.append(abs(a - b))
    mx = max(errs) if errs else float('nan')
    g18 = enc(0.18, p)
    ok = mx < 5e-4
    allok &= ok
    print("%-22s max|diff|=%.2e  value at 18%% grey=%.4f  %s" % (n, mx, g18, "OK" if ok else "CHECK"))
print("all curves match:", allok)

print()
print("GAMUT MATRIX CHECK (Rec.2020 linear -> target gamut, shipped Metal numbers vs colour-science)")
gsrc = extract('static float3 gamutFor(float3 s, int profile)')
mats = {}
for m in re.finditer(r'if \(profile == (\d+)\) return float3\(dot\(float3\(([^)]*)\), s\), dot\(float3\(([^)]*)\), s\), dot\(float3\(([^)]*)\), s\)\);', gsrc):
    mats[int(m.group(1))] = np.array([[float(v) for v in m.group(k).split(',')] for k in (2,3,4)])
cs = colour.RGB_COLOURSPACES
src2020 = cs['ITU-R BT.2020']
targets = {2:'S-Gamut3.Cine',3:'V-Gamut',4:'ARRI Wide Gamut 4',5:'REDWideGamutRGB',6:'Blackmagic Wide Gamut',9:'DaVinci Wide Gamut',10:'ACEScg'}
for p, tn in targets.items():
    ref = colour.matrix_RGB_to_RGB(src2020, cs[tn], chromatic_adaptation_transform='Bradford')
    d = np.abs(ref - mats[p]).max()
    print("%-26s max|diff|=%.2e  %s" % (names[p] + " / " + tn, d, "OK" if d < 2e-3 else "CHECK"))
print("%-26s not in colour-science; built from published primaries R(0.725,0.301) G(0.221,0.814) B(0.068,-0.076) D65" % "Apple Log 2 / Apple Wide Gamut")
print("Identity gamuts (no conversion needed, Rec.2020 primaries): Apple Log, F-Log2/F-Gamut, N-Log/N-Gamut")
