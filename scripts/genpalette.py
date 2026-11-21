#!/usr/bin/env python3
# Regenerates Sources/ForkhandCore/Palette.swift (the GitHub themes; the forkhand ones are written by hand in ForkhandThemes.swift) from the colour JSON of @primer/primitives 7.10.0 (the source of primer/github-vscode-theme).
# 1. Download dist/json/colors/{light,light_high_contrast,light_colorblind,dark,dark_high_contrast,dark_colorblind,dark_dimmed}.json
#    from https://cdn.jsdelivr.net/npm/@primer/primitives@7.10.0/dist/json/colors/ into a folder.
# 2. python3 scripts/genpalette.py <that folder> > Sources/ForkhandCore/Palette.swift
import json,sys,re,os,colorsys
D=sys.argv[1]
def col(v):
    v=v.strip()
    if v.startswith('#'):
        h=v[1:]
        if len(h)==3: h=''.join(c*2 for c in h)
        return (int(h[:6],16),1.0)
    m=re.match(r'rgba\((\d+),\s*(\d+),\s*(\d+),\s*([\d.]+)\)',v)
    if m:
        r,g,b,a=m.groups(); return ((int(r)<<16)|(int(g)<<8)|int(b), float(a))
    m=re.match(r'hsla\(([\d.]+),\s*([\d.]+)%,\s*([\d.]+)%,\s*([\d.]+)\)',v)
    if m:
        h,s,l,a=map(float,m.groups()); r,g,b=colorsys.hls_to_rgb(h/360,l/100,s/100)
        return ((round(r*255)<<16)|(round(g*255)<<8)|round(b*255), a)
    raise SystemExit('cannot read '+v)
def sw(c): return 'RGBA(0x%06X%s)'%(c[0], '' if c[1]==1 else ', %g'%c[1])
themes=[('darkDefault','GitHub Dark Default','dark',True),('darkHighContrast','GitHub Dark High Contrast','dark_high_contrast',True),
 ('darkColorblind','GitHub Dark Colorblind','dark_colorblind',True),('darkDimmed','GitHub Dark Dimmed','dark_dimmed',True),
 ('lightDefault','GitHub Light Default','light',False),('lightHighContrast','GitHub Light High Contrast','light_high_contrast',False),
 ('lightColorblind','GitHub Light Colorblind','light_colorblind',False)]
def build(name,dark):
    d=json.load(open(os.path.join(D,name+'.json')))
    if name=='light':
        d['success']['emphasis']='#1f883d'; d['btn']['primary']['bg']='#1f883d'; d['btn']['primary']['hoverBg']=d['scale']['green'][5]; d['fg']['default']='#1f2328'; d['fg']['muted']='#656d76'
    if name=='dark':
        d['fg']['default']='#e6edf3'; d['fg']['muted']='#7d8590'; d['accent']['fg']='#2f81f7'
    i=3 if dark else 5
    sc=d['scale']; syn=d['prettylights']['syntax']; db=d['diffBlob']; bp=d['btn']['primary']
    cb='colorblind' in name
    f={}
    f['background']=col(d['canvas']['default']); f['sidebar']=col(d['canvas']['inset']); f['inset']=col(d['canvas']['inset'])
    f['card']=col(d['canvas']['subtle']); f['popover']=col(d['canvas']['overlay']); f['secondary']=col(d['btn']['bg']); f['secondaryHover']=col(d['btn']['hoverBg'])
    f['hover']=col(d['neutral']['muted'])
    f['foreground']=col(d['fg']['default']); f['muted']=col(d['fg']['muted']); f['faint']=col(d['fg']['subtle']); f['onEmphasis']=col(d['fg']['onEmphasis'])
    f['border']=col(d['border']['default']); f['borderMuted']=col(d['border']['muted']); f['borderStrong']=col(d['neutral']['emphasis'])
    f['accent']=col(d['accent']['fg']); f['accentEmphasis']=col(d['accent']['emphasis'])
    f['success']=col(d['success']['fg']); f['warning']=col(d['attention']['fg']); f['danger']=col(d['danger']['fg']); f['dangerEmphasis']=col(d['danger']['emphasis']); f['done']=col(d['done']['fg'])
    f['agent']=col(d['sponsors']['fg'] if cb else d['severe']['fg'])
    f['cta']=col(bp['bg']); f['ctaHover']=col(bp['hoverBg']); f['ctaPressed']=col(bp['selectedBg']); f['ctaText']=col(bp['text'])
    # Light Colorblind's button blue gives white text only 3.4:1; its hover blue gives 5.2:1, so that is used at rest.
    if name=='light_colorblind': f['cta']=col(bp['hoverBg']); f['ctaHover']=col(bp['selectedBg'])
    f['addRow']=col(db['addition']['lineBg']); f['addGutter']=col(db['addition']['numBg']); f['addWord']=col(db['addition']['wordBg'])
    f['delRow']=col(db['deletion']['lineBg']); f['delGutter']=col(db['deletion']['numBg']); f['delWord']=col(db['deletion']['wordBg']); f['hunk']=col(db['hunk']['numBg'])
    for k,s in [('synKeyword','keyword'),('synString','string'),('synConstant','constant'),('synComment','comment'),('synEntity','entity'),('synVariable','variable')]: f[k]=col(syn[s])
    lanes=[col(sc[h][i]) for h in ['blue','pink','purple','orange','yellow','green']]
    return f,lanes
names=['background','sidebar','inset','card','popover','secondary','secondaryHover','hover','foreground','muted','faint','onEmphasis','border','borderMuted','borderStrong','accent','accentEmphasis','success','warning','danger','dangerEmphasis','done','agent','cta','ctaHover','ctaPressed','ctaText','addRow','addGutter','addWord','delRow','delGutter','delWord','hunk','synKeyword','synString','synConstant','synComment','synEntity','synVariable']
classic={'background':(0x24292E,1),'sidebar':(0x1F2428,1),'inset':(0x1F2428,1),'card':(0x2B3036,1),'popover':(0x2F363D,1),'secondary':(0x39414A,1),'secondaryHover':(0x444D56,1),'hover':(0x39414A,1),
 'foreground':(0xE1E4E8,1),'muted':(0x959DA5,1),'faint':(0x7D858E,1),'onEmphasis':(0xFFFFFF,1),'border':(0x1B1F23,1),'borderMuted':(0x1F2428,1),'borderStrong':(0x444D56,1),
 'accent':(0x79B8FF,1),'accentEmphasis':(0x0366D6,1),'success':(0x34D058,1),'warning':(0xF9C513,1),'danger':(0xEA4A5A,1),'dangerEmphasis':(0xD73A49,1),'done':(0xB392F0,1),'agent':(0xF9826C,1),
 'cta':(0x176F2C,1),'ctaHover':(0x22863A,1),'ctaPressed':(0x165C26,1),'ctaText':(0xDCFFE4,1),
 'addRow':(0x28A745,0.16),'addGutter':(0x34D058,0.26),'addWord':(0x34D058,0.38),'delRow':(0xD73A49,0.17),'delGutter':(0xEA4A5A,0.28),'delWord':(0xEA4A5A,0.4),'hunk':(0x2188FF,0.12),
 'synKeyword':(0xF97583,1),'synString':(0x9ECBFF,1),'synConstant':(0x79B8FF,1),'synComment':(0x6A737D,1),'synEntity':(0xB392F0,1),'synVariable':(0xFFAB70,1)}
classicLanes=[(0x79B8FF,1),(0xF692CE,1),(0xB392F0,1),(0xFFAB70,1),(0xFFEA7F,1),(0x85E89D,1)]
out=[]
out.append('''import Foundation

// Generated from @primer/primitives 7.10.0, the source of primer/github-vscode-theme (MIT License), with the same overrides that theme applies.
// GitHub Dark Classic is primer/github-vscode-theme-dark-classic, kept from before. To change a colour, regenerate; don't edit a value here.

/// A colour as sRGB hex and an opacity, so the palettes can live outside the UI and be tested.
public struct RGBA: Sendable, Hashable {
    public let hex: UInt32
    public let alpha: Double
    public init(_ hex: UInt32, _ alpha: Double = 1) { self.hex = hex; self.alpha = alpha }
    public var red: Double { Double((hex >> 16) & 0xFF) / 255 }
    public var green: Double { Double((hex >> 8) & 0xFF) / 255 }
    public var blue: Double { Double(hex & 0xFF) / 255 }
    public var css: String { String(format: "#%06x", hex) }

    /// Relative luminance, as WCAG defines it.
    public var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(red) + 0.7152 * lin(green) + 0.0722 * lin(blue)
    }
    /// WCAG contrast ratio against another opaque colour, from 1 to 21.
    public func contrast(with other: RGBA) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// Every colour the app uses, by role.
public struct Palette: Sendable, Hashable {
''')
for n in names: out.append('    public let %s: RGBA\n'%n)
out.append('    public let lanes: [RGBA]\n}\n\n')
out.append('''public enum AppTheme: String, CaseIterable, Sendable, Identifiable {
    case forkhandDark, forkhandLight, darkDefault, darkHighContrast, darkColorblind, darkDimmed, lightDefault, lightHighContrast, lightColorblind, darkClassic
    public var id: String { rawValue }
    public static let standard = AppTheme.forkhandDark

    public var title: String {
        switch self {
        case .forkhandDark: "forkhand Dark"
        case .forkhandLight: "forkhand Light"
''')
for e,t,_,_ in themes: out.append('        case .%s: "%s"\n'%(e,t))
out.append('        case .darkClassic: "GitHub Dark Classic"\n        }\n    }\n\n    public var isDark: Bool {\n        switch self { case .forkhandLight, .lightDefault, .lightHighContrast, .lightColorblind: false; default: true }\n    }\n\n    public var palette: Palette {\n        switch self {\n        case .forkhandDark: .forkhandDark\n        case .forkhandLight: .forkhandLight\n')
def emit(e,f,lanes):
    out.append('        case .%s: Palette(\n'%e)
    for n in names: out.append('            %s: %s,\n'%(n,sw(f[n])))
    out.append('            lanes: [%s])\n'%', '.join(sw(c) for c in lanes))
built=[(e,)+build(file,dark) for e,t,file,dark in themes]
for e,f,l in built: emit(e,f,l)
emit('darkClassic',classic,classicLanes)
out.append('        }\n    }\n}\n')
sys.stdout.write(''.join(out))
