#!/usr/bin/env python3
"""WCAG contrast of Clonewell's colour tokens on every surface they can sit on.
Keep the values in step with App/Support/DesignSystem.swift. Run: python3 script/contrast.py"""
def lum(h):
    h = h.lstrip('#'); r, g, b = [int(h[i:i+2], 16) / 255 for i in (0, 2, 4)]
    f = lambda c: c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)
def cr(a, b):
    la, lb = lum(a), lum(b); hi, lo = max(la, lb), min(la, lb); return (hi + 0.05) / (lo + 0.05)
MODES = {
 'Light': dict(surfaces={'paper': '#F4EFE4', 'page': '#FBF8F1', 'shade': '#EAE3D3', 'field': '#FFFDF8', 'selected': '#E6DDCB'},
   text={'ink': '#2B2521', 'ink2': '#574E45', 'ink3': '#665C51', 'accent': '#7A2228'},
   controls={'control': '#7D7264', 'accent/focus': '#7A2228'}, onAccent=('#FBF8F1', '#7A2228')),
 'Dark': dict(surfaces={'paper': '#1A1715', 'page': '#221E1B', 'shade': '#151210', 'field': '#2A2522', 'selected': '#332C27'},
   text={'ink': '#EEE7DA', 'ink2': '#C4BAAB', 'ink3': '#A89E90', 'accent': '#E0918B'},
   controls={'control': '#857B6F', 'accent/focus': '#E0918B'}, onAccent=('#1A1715', '#E0918B')),
 'Light, Increase Contrast': dict(surfaces={'paper': '#F4EFE4', 'page': '#FBF8F1', 'shade': '#EAE3D3', 'field': '#FFFDF8', 'selected': '#E6DDCB'},
   text={'ink': '#1A1512', 'ink2': '#3F372F', 'ink3': '#4C443B', 'accent': '#64161C'},
   controls={'control': '#5E5549', 'accent/focus': '#64161C'}, onAccent=('#FFFFFF', '#64161C')),
 'Dark, Increase Contrast': dict(surfaces={'paper': '#100E0C', 'page': '#181513', 'shade': '#0C0A09', 'field': '#1F1B18', 'selected': '#2A2420'},
   text={'ink': '#FFFFFF', 'ink2': '#DDD4C6', 'ink3': '#C9BFB0', 'accent': '#F2ABA5'},
   controls={'control': '#A0968A', 'accent/focus': '#F2ABA5'}, onAccent=('#100E0C', '#F2ABA5')),
}
ok = True
for mode, d in MODES.items():
    print(f"\n{mode}\n| token | " + " | ".join(d['surfaces']) + " |\n|---|" + "---|" * len(d['surfaces']))
    for kind, need in (('text', 4.5), ('controls', 3.0)):
        for name, colour in d[kind].items():
            values = [cr(colour, s) for s in d['surfaces'].values()]
            ok &= min(values) >= need
            print(f"| {name} ({'text' if kind == 'text' else 'control'}) | " + " | ".join(f"{v:.2f}" for v in values) + " |")
    v = cr(*d['onAccent']); ok &= v >= 4.5
    print(f"| text on accent fill | {v:.2f} |")
print("\nAll pass" if ok else "\nSOMETHING FAILS")
